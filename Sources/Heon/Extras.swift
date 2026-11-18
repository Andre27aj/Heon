// Héon — petites fonctions de navigateur : liste de lecture (avec copie hors ligne), notes par site,
// QR code de la page, son coupé pour toujours sur un site, « Ouvrir dans… » un autre navigateur,
// chargement des fichiers locaux.
import AppKit
import SwiftUI
import WebKit
import CoreImage
import CoreImage.CIFilterBuiltins
import HeonCore

// MARK: - Fichiers locaux
extension WKWebView {
    /// Charge une adresse ; un fichier local passe par loadFileURL (sinon WebKit refuse de le lire).
    func heonLoad(_ u: URL) {
        if u.isFileURL { loadFileURL(u, allowingReadAccessTo: u.deletingLastPathComponent()) }
        else { load(URLRequest(url: u)) }
    }
}

// MARK: - Liste de lecture
struct ReadingItem: Codable, Identifiable, Equatable {
    var id: String
    var url: String
    var title: String
    var favicon: String
    var added: Double
    var read: Bool
    var offline: String?   // nom du fichier .webarchive dans reading/
}

@Observable
final class ReadingList {
    static let shared = ReadingList()
    private(set) var items: [ReadingItem] = JSONFile.read([ReadingItem].self, "reading-list.json") ?? []
    static var dir: URL { Paths.file("reading") }

    private func save() { JSONFile.write(items, "reading-list.json") }

    func contains(_ url: String) -> Bool { items.contains { $0.url == url } }

    /// Ajoute la page affichée, avec une copie hors ligne (archive web).
    func add(_ v: WKWebView, favicon: String) {
        guard let u = v.url?.absoluteString, u.hasPrefix("http") else { return }
        let id = uid("r_")
        items.removeAll { $0.url == u }
        items.insert(ReadingItem(id: id, url: u, title: v.title ?? u, favicon: favicon, added: nowMs(), read: false, offline: nil), at: 0)
        save()
        v.createWebArchiveData { [weak self] r in
            guard let self, case .success(let d) = r else { return }
            try? FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true)
            let name = id + ".webarchive"
            guard (try? d.write(to: Self.dir.appendingPathComponent(name), options: .atomic)) != nil,
                  let i = self.items.firstIndex(where: { $0.id == id }) else { return }
            self.items[i].offline = name
            self.save()
        }
    }
    func setRead(_ id: String, _ read: Bool) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].read = read
        save()
    }
    func remove(_ id: String) {
        if let name = items.first(where: { $0.id == id })?.offline { try? FileManager.default.removeItem(at: Self.dir.appendingPathComponent(name)) }
        items.removeAll { $0.id == id }
        save()
    }
    func offlineURL(_ it: ReadingItem) -> URL? {
        guard let n = it.offline else { return nil }
        let u = Self.dir.appendingPathComponent(n)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }
    func open(_ it: ReadingItem, offline: Bool) {
        setRead(it.id, true)
        let c = AppDelegate.shared.main
        if offline, let u = offlineURL(it) { c.open(u.absoluteString) } else { c.open(it.url) }
        c.window?.makeKeyAndOrderFront(nil)
    }
}

struct ReadingListView: View {
    @State private var list = ReadingList.shared
    let query: String
    var body: some View {
        let items = list.items.filter { query.isEmpty || ($0.title + $0.url).localizedCaseInsensitiveContains(query) }
        if items.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "eyeglasses").font(.system(size: 28)).foregroundStyle(.secondary)
                Text(T("Liste de lecture vide")).font(.headline)
                Text(T("⇧⌘D sur une page pour la garder à lire plus tard (avec une copie lisible hors ligne).")).font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(items) { it in
                HStack(spacing: 10) {
                    Circle().fill(it.read ? Color.clear : Color.accentColor).frame(width: 7, height: 7)
                    URLFavicon(url: it.favicon.isEmpty ? URLs.faviconFor(it.url) : it.favicon)
                    VStack(alignment: .leading) {
                        Text(it.title.nilIfEmpty ?? it.url).lineLimit(1)
                        Text(URLs.hostOf(it.url) + " · " + Date(timeIntervalSince1970: it.added / 1000).formatted(.relative(presentation: .named).locale(I18n.locale)))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if it.offline != nil { Image(systemName: "arrow.down.circle").foregroundStyle(.secondary).help(T("Copie hors ligne disponible")) }
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { list.open(it, offline: false) }
                .contextMenu {
                    Button(T("Ouvrir")) { list.open(it, offline: false) }
                    if it.offline != nil { Button(T("Ouvrir la copie hors ligne")) { list.open(it, offline: true) } }
                    Button(it.read ? T("Marquer comme non lu") : T("Marquer comme lu")) { list.setRead(it.id, !it.read) }
                    Divider()
                    Button(T("Retirer de la liste")) { list.remove(it.id) }
                }
                .help(T("Double-clic pour ouvrir"))
            }
        }
    }
}

// MARK: - Notes par site
enum SiteNotes {
    static var notes: [String: String] = JSONFile.read([String: String].self, "site-notes.json") ?? [:]
    static var windows: [String: NSWindow] = [:]
    static func save() { JSONFile.write(notes.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }, "site-notes.json") }
    static func has(_ host: String) -> Bool { !(notes[host] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Petite fenêtre flottante, enregistrée à chaque frappe.
    static func show(host: String) {
        guard !host.isEmpty else { return }
        if let w = windows[host] { w.makeKeyAndOrderFront(nil); return }
        let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 280), styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        w.title = T("Note — {0}", host)
        w.isFloatingPanel = true
        w.hidesOnDeactivate = false
        w.isReleasedWhenClosed = false
        let scroll = NSTextView.scrollableTextView()
        let tv = scroll.documentView as! NSTextView
        tv.isRichText = false
        tv.font = .systemFont(ofSize: 13)
        tv.textContainerInset = NSSize(width: 8, height: 8)
        tv.string = notes[host] ?? ""
        tv.allowsUndo = true
        let d = NoteDelegate(host: host)
        tv.delegate = d
        delegates[host] = d
        w.contentView = scroll
        if let m = AppDelegate.shared.focused?.window { w.setFrameTopLeftPoint(NSPoint(x: m.frame.maxX - 360, y: m.frame.maxY - 60)) } else { w.center() }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            windows[host] = nil; delegates[host] = nil; save()
        }
        windows[host] = w
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(tv)
    }
    private static var delegates: [String: NoteDelegate] = [:]
    final class NoteDelegate: NSObject, NSTextViewDelegate {
        let host: String
        let later = Debouncer(0.5)
        init(host: String) { self.host = host }
        func textDidChange(_ n: Notification) {
            guard let tv = n.object as? NSTextView else { return }
            SiteNotes.notes[host] = tv.string
            later.call { SiteNotes.save() }
        }
    }
}

// MARK: - QR code de la page
enum QRCode {
    static func image(_ text: String, size: CGFloat = 260) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage else { return nil }
        let s = size / out.extent.width
        let rep = NSCIImageRep(ciImage: out.transformed(by: CGAffineTransform(scaleX: s, y: s)))
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }
    static var window: NSWindow?
    static func show(url: String, title: String) {
        guard let img = image(url) else { return }
        window?.close()
        let view = VStack(spacing: 12) {
            Image(nsImage: img).interpolation(.none).resizable().frame(width: 240, height: 240)
                .padding(12).background(RoundedRectangle(cornerRadius: 12).fill(.white))
            Text(title).font(.headline).lineLimit(2).multilineTextAlignment(.center)
            Text(T("Scanne avec l’appareil photo de l’iPhone")).font(.caption).foregroundStyle(.secondary)
            Button(T("Copier l’image")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([img])
            }
        }.padding(20).frame(width: 320)
        let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 400), styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
        w.title = T("QR code de la page")
        w.isReleasedWhenClosed = false
        w.contentViewController = NSHostingController(rootView: view)
        w.center()
        window = w
        w.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Son coupé pour toujours sur certains sites (addons.json › mutedSites)
extension AddonsConfig {
    var mutedSites: [String] {
        get { raw["mutedSites"] as? [String] ?? [] }
        set { raw["mutedSites"] = newValue }
    }
    func isMuted(_ host: String) -> Bool { !host.isEmpty && mutedSites.contains { URLs.hostMatches(host, $0) } }
}

// MARK: - Ouvrir dans un autre navigateur
enum OpenWith {
    /// Navigateurs installés (sauf Héon), Safari et Chrome en premier.
    static func browsers() -> [URL] {
        guard let probe = URL(string: "https://example.com") else { return [] }
        let myId = Bundle.main.bundleIdentifier
        let all = NSWorkspace.shared.urlsForApplications(toOpen: probe).filter {
            let id = Bundle(url: $0)?.bundleIdentifier
            return id != myId && $0.deletingPathExtension().lastPathComponent != "Heon"
        }
        var seen = Set<String>()
        let unique = all.filter { seen.insert(Bundle(url: $0)?.bundleIdentifier ?? $0.path).inserted }
        let rank = ["com.apple.Safari": 0, "com.google.Chrome": 1, "company.thebrowser.Browser": 2, "org.mozilla.firefox": 3]
        return unique.sorted {
            let a = rank[Bundle(url: $0)?.bundleIdentifier ?? ""] ?? 9, b = rank[Bundle(url: $1)?.bundleIdentifier ?? ""] ?? 9
            return a != b ? a < b : $0.lastPathComponent < $1.lastPathComponent
        }
    }
    static func name(_ app: URL) -> String { FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "") }
    static func open(_ url: URL, in app: URL) {
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
    }
}

/// Sous-menu « Ouvrir dans » reconstruit à chaque ouverture (navigateurs installés).
final class OpenWithMenuDelegate: NSObject, NSMenuDelegate {
    static let shared = OpenWithMenuDelegate()
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let page = AppDelegate.shared.focused?.activeWebView?.url
        for app in OpenWith.browsers() {
            let it = ClosureMenuItem(title: OpenWith.name(app)) { if let page { OpenWith.open(page, in: app) } }
            let icon = NSWorkspace.shared.icon(forFile: app.path)
            icon.size = NSSize(width: 16, height: 16)
            it.image = icon
            menu.addItem(it)
        }
        if menu.items.isEmpty { menu.addItem(NSMenuItem(title: T("Aucun autre navigateur"), action: nil, keyEquivalent: "")) }
    }
}

extension Notification.Name {
    /// Bibliothèque : ouvrir sur un onglet donné (4 = liste de lecture).
    static let heonLibraryTab = Notification.Name("heonLibraryTab")
}
