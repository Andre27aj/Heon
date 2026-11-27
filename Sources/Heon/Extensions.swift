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
    var missing: [String] = []        // fonctions propres à Chrome demandées (absentes de Héon)
    var sidePanelOnly = false         // interface dans le panneau latéral de Chrome : l'icône ne peut rien ouvrir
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
        // chaque profil a ses extensions et leurs données
        let cfg = Profiles.currentId.isEmpty ? WKWebExtensionController.Configuration.default()
            : WKWebExtensionController.Configuration(identifier: stableUUID("heon-profile-ext-" + Profiles.currentId))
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
            let manifest = (try? JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("manifest.json")))) as? [String: Any] ?? [:]
            items.append(ExtensionItem(id: dir.lastPathComponent, name: ext.displayName ?? dir.lastPathComponent, version: ext.version ?? "", icon: icon,
                                       missing: ExtensionCompat.missing(manifest), sidePanelOnly: ExtensionCompat.sidePanelOnly(manifest)))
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
        // interface prévue pour le panneau latéral de Chrome : rien ne peut s'ouvrir, on le dit
        if let it = items.first(where: { $0.id == id }), it.sidePanelOnly {
            AppDelegate.shared.focused?.model.show(T("« {0} » s’ouvre dans le panneau latéral de Chrome, que Héon (comme Safari) n’a pas : elle ne peut pas fonctionner ici.", it.name), seconds: 6)
        }
        ctx.performAction(for: AppDelegate.shared.focused?.model.activeId.map { ExtTab.of($0) })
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
        let missing = ExtensionCompat.missing(manifest)
        if !missing.isEmpty {
            a.alertStyle = .warning
            a.informativeText += "\n\n" + T("⚠︎ Elle utilise des fonctions propres à Chrome que Héon (comme Safari) n’a pas : {0}. Elle risque de ne pas marcher, ou seulement en partie.", missing.joined(separator: ", "))
        }
        a.addButton(withTitle: missing.isEmpty ? T("Ajouter") : T("Ajouter quand même")); a.addButton(withTitle: T("Annuler"))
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
    func webExtensionController(_ controller: WKWebExtensionController, openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        AppDelegate.shared.windows.map { ExtWindow.of($0) }
    }
    func webExtensionController(_ controller: WKWebExtensionController, focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        AppDelegate.shared.focused.map { ExtWindow.of($0) }
    }

    func webExtensionController(_ controller: WKWebExtensionController, openNewTabUsing configuration: WKWebExtension.TabConfiguration,
                                for extensionContext: WKWebExtensionContext, completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        guard let u = configuration.url else { return completionHandler(nil, nil) }
        let c = AppDelegate.shared.main
        let id = Store.shared.createTab(url: u.absoluteString, spaceId: c.model.spaceId, after: c.activeTab)
        if configuration.shouldBeActive { c.select(id) } else { WebEngine.shared.view(for: id, hold: true) }
        completionHandler(ExtTab.of(id), nil)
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
                Text(T("Extensions au format WebExtension. Beaucoup d’extensions Chrome marchent ; celles qui dépendent de fonctions propres à Chrome (panneau latéral, débogueur…) ne peuvent pas marcher, Héon te le signale.")).foregroundStyle(.secondary)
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
                        VStack(alignment: .leading) {
                            Text(e.name); Text(e.version).font(.caption).foregroundStyle(.secondary)
                            if !e.missing.isEmpty {
                                Text(T("Fonctions de Chrome absentes de Héon : {0}", e.missing.joined(separator: ", "))).font(.caption).foregroundStyle(.orange)
                            }
                        }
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

// MARK: - Onglets et fenêtres vus par les extensions (chrome.tabs / chrome.windows)
// Sans eux, une extension ne voit aucun onglet : tabs.query vide, popup sans onglet actif.

@available(macOS 15.4, *)
final class ExtTab: NSObject, WKWebExtensionTab {
    let id: String
    init(_ id: String) { self.id = id }
    private var ctl: BrowserWindowController? { AppDelegate.shared.controller(forTab: id) }
    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { ctl.map { ExtWindow.of($0) } }
    func webView(for context: WKWebExtensionContext) -> WKWebView? { WebEngine.shared.existing(id) }
    func title(for context: WKWebExtensionContext) -> String? { Store.shared.label(id) }
    func url(for context: WKWebExtensionContext) -> URL? { WebEngine.shared.existing(id)?.url ?? Store.shared.tab(id).flatMap { URL(string: $0.url) } }
    func isSelected(for context: WKWebExtensionContext) -> Bool { ctl?.model.activeId == id }
    func isPinned(for context: WKWebExtensionContext) -> Bool { Store.shared.state.isPinnedLike(id) }
    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { !(WebEngine.shared.existing(id)?.isLoading ?? false) }
    func activate(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        (ctl ?? AppDelegate.shared.main).select(id); completionHandler(nil)
    }
    func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        (ctl ?? AppDelegate.shared.main).close(id); completionHandler(nil)
    }
    func reload(fromOrigin: Bool, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        if fromOrigin { WebEngine.shared.existing(id)?.reloadFromOrigin() } else { WebEngine.shared.existing(id)?.reload() }
        completionHandler(nil)
    }
    func loadURL(_ url: URL, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        WebEngine.shared.existing(id)?.load(URLRequest(url: url)); completionHandler(nil)
    }

    private static var cache: [String: ExtTab] = [:]
    static func of(_ id: String) -> ExtTab {
        if let t = cache[id] { return t }
        let t = ExtTab(id); cache[id] = t; return t
    }
    static func forget(_ id: String) { cache[id] = nil }
}

@available(macOS 15.4, *)
final class ExtWindow: NSObject, WKWebExtensionWindow {
    weak var ctl: BrowserWindowController?
    init(_ c: BrowserWindowController) { ctl = c }
    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] {
        guard let c = ctl else { return [] }
        // onglets ouverts (page chargée) de l'espace affiché, plus les favoris
        let ids = (Store.shared.state.favorites + Store.shared.state.spaceTabIds(c.model.spaceId)).filter { WebEngine.shared.existing($0) != nil }
        return ids.map { ExtTab.of($0) }
    }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { ctl?.model.activeId.map { ExtTab.of($0) } }
    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }
    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState {
        guard let w = ctl?.window else { return .normal }
        return w.styleMask.contains(.fullScreen) ? .fullscreen : w.isMiniaturized ? .minimized : w.isZoomed ? .maximized : .normal
    }
    func isPrivate(for context: WKWebExtensionContext) -> Bool { ctl?.model.lockedPrivate ?? false }
    func frame(for context: WKWebExtensionContext) -> CGRect { ctl?.window?.frame ?? .null }
    func focus(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        ctl?.window?.makeKeyAndOrderFront(nil); completionHandler(nil)
    }

    private static var cache: [ObjectIdentifier: ExtWindow] = [:]
    static func of(_ c: BrowserWindowController) -> ExtWindow {
        if let w = cache[ObjectIdentifier(c)] { return w }
        let w = ExtWindow(c); cache[ObjectIdentifier(c)] = w; return w
    }
}

/// Héon prévient les extensions : onglet ouvert, fermé, affiché ; fenêtre au premier plan.
enum ExtEvents {
    static func opened(_ id: String) {
        if #available(macOS 15.4, *) { Extensions.shared.controller.didOpenTab(ExtTab.of(id)) }
    }
    static func closed(_ id: String) {
        if #available(macOS 15.4, *) { Extensions.shared.controller.didCloseTab(ExtTab.of(id), windowIsClosing: false); ExtTab.forget(id) }
    }
    static func activated(_ id: String?, previous: String?) {
        guard let id else { return }
        if #available(macOS 15.4, *) { Extensions.shared.controller.didActivateTab(ExtTab.of(id), previousActiveTab: previous.map { ExtTab.of($0) }) }
    }
    static func focused(_ c: BrowserWindowController) {
        if #available(macOS 15.4, *) { Extensions.shared.controller.didFocusWindow(ExtWindow.of(c)) }
    }
}
