// Héon — extensions web (WKWebExtension, macOS 15.4+) : format WebExtension, compatible avec la plupart
// des extensions Chrome (Manifest V3). Installation depuis le Chrome Web Store (lien collé ou bouton
// « Ajouter à Héon » sur la page de l'extension) ou depuis un dossier.
import AppKit
import SwiftUI
import WebKit
import Observation
import HeonCore

struct ExtensionItem: Identifiable, Hashable {
    let id: String          // dossier dans userData/Extensions
    var name: String
    var version: String
    var icon: NSImage?
    static func == (a: ExtensionItem, b: ExtensionItem) -> Bool { a.id == b.id && a.name == b.name }
    func hash(into h: inout Hasher) { h.combine(id) }
}

@available(macOS 15.4, *)
@Observable
final class Extensions: NSObject, WKWebExtensionControllerDelegate {
    nonisolated(unsafe) static let shared = Extensions()
    var items: [ExtensionItem] = []
    @ObservationIgnored let controller: WKWebExtensionController
    @ObservationIgnored private var contexts: [String: WKWebExtensionContext] = [:]

    override init() {
        let cfg = WKWebExtensionController.Configuration.default()
        controller = WKWebExtensionController(configuration: cfg)
        super.init()
        controller.delegate = self
    }

    func attach(to c: WKWebViewConfiguration) { c.webExtensionController = controller }

    func loadAll() {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: Paths.extensions, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for d in dirs where FileManager.default.fileExists(atPath: d.appendingPathComponent("manifest.json").path) {
            Task { @MainActor in await self.load(d) }
        }
    }

    @MainActor
    @discardableResult
    func load(_ dir: URL) async -> String? {
        do {
            let ext = try await WKWebExtension(resourceBaseURL: dir)
            let ctx = WKWebExtensionContext(for: ext)
            ctx.uniqueIdentifier = dir.lastPathComponent
            // permissions demandées : accordées (l'utilisateur les a vues à l'installation)
            for p in ext.requestedPermissions { ctx.setPermissionStatus(.grantedExplicitly, for: p) }
            for m in ext.requestedPermissionMatchPatterns { ctx.setPermissionStatus(.grantedExplicitly, for: m) }
            for m in ext.optionalPermissionMatchPatterns where m.matchesAllHosts { _ = m }
            try controller.load(ctx)
            contexts[dir.lastPathComponent] = ctx
            let icon = ext.icon(for: NSSize(width: 32, height: 32))
            items.removeAll { $0.id == dir.lastPathComponent }
            items.append(ExtensionItem(id: dir.lastPathComponent, name: ext.displayName ?? dir.lastPathComponent, version: ext.version ?? "", icon: icon))
            return nil
        } catch {
            Log.w("extension \(dir.lastPathComponent) : \(error.localizedDescription)")
            return error.localizedDescription
        }
    }

    func remove(_ id: String) {
        if let c = contexts.removeValue(forKey: id) { try? controller.unload(c) }
        try? FileManager.default.removeItem(at: Paths.extensions.appendingPathComponent(id))
        items.removeAll { $0.id == id }
    }

    func context(_ id: String) -> WKWebExtensionContext? { contexts[id] }

    /// Clic sur l'icône d'une extension : son action (fenêtre surgissante ou événement).
    func performAction(_ id: String) {
        guard let ctx = contexts[id] else { return }
        ctx.performAction(for: nil)
    }

    // ---------- Chrome Web Store ----------
    static func storeId(from s: String) -> String? {
        guard let r = s.range(of: "[a-p]{32}", options: .regularExpression) else { return nil }
        return String(s[r])
    }

    @MainActor
    func installFromStore(id: String, window: NSWindow?) async -> [String: Any] {
        let crx = "https://clients2.google.com/service/update2/crx?response=redirect&prodversion=130.0&acceptformat=crx2,crx3&x=id%3D\(id)%26uc"
        guard let (data, resp) = try? await URLSession.shared.data(from: URL(string: crx)!), (resp as? HTTPURLResponse)?.statusCode == 200 else {
            return ["error": T("téléchargement impossible")]
        }
        guard let zip = Self.zipFromCRX(data) else { return ["error": T("format inattendu")] }
        let dest = Paths.extensions.appendingPathComponent(id)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("heon-ext-\(id).zip")
        try? zip.write(to: tmp)
        try? FileManager.default.removeItem(at: dest)
        try? FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        guard Updater.run("/usr/bin/ditto", ["-x", "-k", tmp.path, dest.path]).ok else { return ["error": T("décompression impossible")] }
        try? FileManager.default.removeItem(at: tmp)
        // permissions demandées : montrées avant d'installer
        let manifest = (try? JSONSerialization.jsonObject(with: Data(contentsOf: dest.appendingPathComponent("manifest.json")))) as? [String: Any] ?? [:]
        let perms = ((manifest["permissions"] as? [String] ?? []) + (manifest["host_permissions"] as? [String] ?? [])).joined(separator: ", ")
        var name = manifest["name"] as? String ?? id
        if name.hasPrefix("__MSG_") { name = id }
        let a = NSAlert()
        a.messageText = T("Ajouter « {0} » à Héon ?", name)
        a.informativeText = perms.isEmpty ? T("Cette extension ne demande aucune permission particulière.") : T("Elle demande : {0}", perms)
        a.addButton(withTitle: T("Ajouter")); a.addButton(withTitle: T("Annuler"))
        guard a.runModal() == .alertFirstButtonReturn else { try? FileManager.default.removeItem(at: dest); return ["error": "cancel"] }
        if let err = await load(dest) { try? FileManager.default.removeItem(at: dest); return ["error": err] }
        return ["path": dest.path]
    }

    /// CRX2 / CRX3 → archive zip.
    static func zipFromCRX(_ d: Data) -> Data? {
        guard d.count > 16, d.prefix(4) == Data("Cr24".utf8) else { return d.prefix(2) == Data("PK".utf8) ? d : nil }
        func u32(_ o: Int) -> Int { Int(d[o]) | Int(d[o + 1]) << 8 | Int(d[o + 2]) << 16 | Int(d[o + 3]) << 24 }
        let version = u32(4)
        let start = version == 3 ? 12 + u32(8) : 16 + u32(8) + u32(12)
        return start < d.count ? d.subdata(in: start..<d.count) : nil
    }

    // ---------- délégué : fenêtres et onglets vus par les extensions ----------
    func webExtensionController(_ controller: WKWebExtensionController, openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] { [] }
    func webExtensionController(_ controller: WKWebExtensionController, focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { nil }

    func webExtensionController(_ controller: WKWebExtensionController, openNewTabUsing configuration: WKWebExtension.TabConfiguration,
                                for extensionContext: WKWebExtensionContext, completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        if let u = configuration.url { AppDelegate.shared.main.open(u.absoluteString, background: !configuration.shouldBeActive) }
        completionHandler(nil, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action,
                                for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard let pop = action.popupPopover, let anchor = ExtensionsButtonAnchor.view else { return completionHandler(nil) }
        pop.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        completionHandler(nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissions permissions: Set<WKWebExtension.Permission>, in tab: (any WKWebExtensionTab)?,
                                for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void) {
        completionHandler(permissions, nil)
    }
    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionToAccess urls: Set<URL>, in tab: (any WKWebExtensionTab)?,
                                for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Set<URL>, Date?) -> Void) {
        completionHandler(urls, nil)
    }
}

/// Vue d'ancrage des fenêtres surgissantes d'extensions (le bouton 🧩).
enum ExtensionsButtonAnchor { static weak var view: NSView? }

struct AnchorView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { let v = NSView(); ExtensionsButtonAnchor.view = v; return v }
    func updateNSView(_ nsView: NSView, context: Context) { ExtensionsButtonAnchor.view = nsView }
}

@available(macOS 15.4, *)
struct ExtensionsButton: View {
    var theme: SpaceTheme? = nil
    var body: some View {
        Menu {
            ForEach(Extensions.shared.items) { e in
                Button { Extensions.shared.performAction(e.id) } label: {
                    if let i = e.icon { Image(nsImage: i) }
                    Text(e.name)
                }
            }
            Divider()
            Button(T("Gérer les extensions…")) { Panels.show(.extensions) }
        } label: {
            Image(systemName: "puzzlepiece.extension").font(.system(size: 13, weight: .medium)).foregroundStyle(theme?.dim ?? .secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 28, height: 28)
        .focusable(false)
        .background(AnchorView())
        .help(T("Extensions"))
    }
}

struct ExtensionsView: View {
    @State private var link = ""
    @State private var message = ""
    @State private var tick = 0
    var body: some View {
        if #available(macOS 15.4, *) {
            VStack(alignment: .leading, spacing: 12) {
                Text(T("Extensions au format WebExtension (la plupart des extensions Chrome récentes fonctionnent).")).foregroundStyle(.secondary)
                HStack {
                    TextField(T("Lien de l’extension sur le Chrome Web Store"), text: $link).textFieldStyle(.roundedBorder)
                    Button(T("Installer")) {
                        guard let id = Extensions.storeId(from: link) else { message = T("Lien non reconnu"); return }
                        message = T("Installation…")
                        Task { @MainActor in
                            let r = await Extensions.shared.installFromStore(id: id, window: nil)
                            message = r["path"] != nil ? T("Installée ✓") : (r["error"] as? String == "cancel" ? "" : T("Échec : {0}", r["error"] as? String ?? ""))
                            link = ""; tick += 1
                        }
                    }
                    Button(T("Depuis un dossier…")) {
                        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
                        guard p.runModal() == .OK, let u = p.url else { return }
                        let dest = Paths.extensions.appendingPathComponent(u.lastPathComponent)
                        try? FileManager.default.copyItem(at: u, to: dest)
                        Task { @MainActor in let e = await Extensions.shared.load(dest); message = e ?? T("Installée ✓"); tick += 1 }
                    }
                }
                if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
                List(Extensions.shared.items) { e in
                    HStack {
                        if let i = e.icon { Image(nsImage: i).resizable().frame(width: 24, height: 24) }
                        VStack(alignment: .leading) { Text(e.name); Text(e.version).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Button(T("Retirer"), role: .destructive) { Extensions.shared.remove(e.id); tick += 1 }
                    }
                }.id(tick)
            }
            .padding(16)
        } else {
            Text(T("Les extensions demandent macOS 15.4 ou plus récent.")).padding(30)
        }
    }
}
