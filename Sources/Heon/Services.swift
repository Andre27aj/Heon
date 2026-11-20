// Héon — services : import (Arc, Chrome & co, Safari), reprise des cookies de la version Electron,
// dossiers vivants, agenda en direct, synchro iCloud chiffrée, IA (facultative), mises à jour.
import AppKit
import WebKit
import CryptoKit
import CommonCrypto
import Observation
import SQLite3
import HeonCore

// MARK: - Import
enum Importers {
    static let arcFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Arc/StorableSidebar.json")

    static func importArc(window: NSWindow?) {
        guard let d = try? Data(contentsOf: arcFile) else { return alert(T("Arc introuvable"), T("Pas de fichier {0}.", arcFile.path)) }
        do {
            let r = try Importer.parseArcSidebar(d)
            var res = (spaces: 0, tabs: 0)
            Store.shared.mutate { s in res = s.applyArcImport(r); s.importedArc = true }
            try? d.write(to: Paths.file("arc-backup-StorableSidebar.json"))
            alert(T("Import d’Arc terminé"), T("{0} espaces et {1} onglets importés.", res.spaces, res.tabs))
            AppDelegate.shared.focused?.refresh()
        } catch { alert(T("Import impossible"), error.localizedDescription) }
    }

    /// `key` / `account` : secret « Safe Storage » du navigateur dans le trousseau (mots de passe et cookies chiffrés).
    struct Browser { let name: String; let dir: String; var key = ""; var account = "" }
    static let chromium: [Browser] = [
        Browser(name: "Chrome", dir: "Google/Chrome", key: "Chrome Safe Storage", account: "Chrome"),
        Browser(name: "Brave", dir: "BraveSoftware/Brave-Browser", key: "Brave Safe Storage", account: "Brave"),
        Browser(name: "Edge", dir: "Microsoft Edge", key: "Microsoft Edge Safe Storage", account: "Microsoft Edge"),
        Browser(name: "Vivaldi", dir: "Vivaldi", key: "Vivaldi Safe Storage", account: "Vivaldi"),
        Browser(name: "Arc", dir: "Arc/User Data", key: "Arc Safe Storage", account: "Arc"),
    ]

    static func chooseBrowser(window: NSWindow?) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var options: [(String, () -> Void)] = []
        for b in chromium {
            let prof = support.appendingPathComponent(b.dir).appendingPathComponent("Default")
            if FileManager.default.fileExists(atPath: prof.appendingPathComponent("Bookmarks").path) || FileManager.default.fileExists(atPath: prof.appendingPathComponent("History").path) {
                options.append((b.name, { importChromium(b.name, prof, browser: b) }))
            }
        }
        options.append(("Safari", { importSafari() }))
        let a = NSAlert()
        a.messageText = T("Importer depuis quel navigateur ?")
        a.informativeText = T("Les favoris arrivent dans un dossier épinglé de l’espace actuel, l’historique dans ⌘T.")
        for o in options { a.addButton(withTitle: o.0) }
        a.addButton(withTitle: T("Annuler"))
        let r = a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        if r >= 0 && r < options.count { options[r].1() }
    }

    static func importChromium(_ name: String, _ prof: URL, browser: Browser? = nil) {
        let spaceId = AppDelegate.shared.main.model.spaceId
        var tabs = 0
        if let d = try? Data(contentsOf: prof.appendingPathComponent("Bookmarks")) {
            let tree = Importer.parseChromeBookmarks(d)
            Store.shared.mutate { tabs = $0.applyBookmarksImport(spaceId: spaceId, name: T("Favoris {0}", name), tree: tree) }
        }
        let h = readHistory(db: prof.appendingPathComponent("History"),
                            sql: "SELECT url, title, visit_count, last_visit_time FROM urls ORDER BY last_visit_time DESC LIMIT 5000") { url, title, visits, t in
            HistoryEntry(url: url, title: title, visits: visits, last: (t / 1000) - 11_644_473_600_000)
        }
        mergeHistory(h)
        guard let b = browser, !b.key.isEmpty else {
            return alert(T("Import de {0} terminé", name), T("{0} favoris, {1} pages d’historique.", tabs, h.count))
        }
        // mots de passe et connexions : chiffrés avec la clé du navigateur, que macOS demande d'autoriser
        let ask = NSAlert()
        ask.messageText = T("Importer aussi les mots de passe et les connexions de {0} ?", name)
        ask.informativeText = T("{0} favoris et {1} pages d’historique sont importés. Pour les mots de passe et les connexions (rester connecté aux sites), macOS va demander d’autoriser Héon à utiliser « {2} » : choisis « Autoriser ».", tabs, h.count, b.key)
        ask.addButton(withTitle: T("Importer"))
        ask.addButton(withTitle: T("Pas maintenant"))
        guard ask.runModal() == .alertFirstButtonReturn else { return }
        let key = SafeStorage.foreign(service: b.key, account: b.account)
        guard key.aesKey() != nil else {
            return alert(T("Accès refusé"), T("Sans l’autorisation du trousseau, les mots de passe de {0} ne peuvent pas être lus.", name))
        }
        let pw = importChromiumPasswords(prof.appendingPathComponent("Login Data"), key: key)
        Task {
            let n = await Migration.importCookies(db: prof.appendingPathComponent("Cookies"), into: .default(), storage: key)
            await MainActor.run { alert(T("Import de {0} terminé", name), T("{0} mots de passe, {1} connexions reprises.", pw, n)) }
        }
    }

    /// Mots de passe d'un navigateur Chromium (base « Login Data ») → coffre de Héon (trousseau).
    static func importChromiumPasswords(_ db: URL, key: SafeStorage) -> Int {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("heon-logins-\(UUID().uuidString).db")
        guard (try? FileManager.default.copyItem(at: db, to: tmp)) != nil else { return 0 }
        defer { try? FileManager.default.removeItem(at: tmp) }
        var h: OpaquePointer?
        guard sqlite3_open_v2(tmp.path, &h, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_close(h) }
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(h, "SELECT origin_url, username_value, password_value FROM logins WHERE blacklisted_by_user = 0", -1, &st, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(st) }
        var n = 0
        while sqlite3_step(st) == SQLITE_ROW {
            let url = sqlite3_column_text(st, 0).map { String(cString: $0) } ?? ""
            let user = sqlite3_column_text(st, 1).map { String(cString: $0) } ?? ""
            guard let b = sqlite3_column_blob(st, 2), let c = URLComponents(string: url), let scheme = c.scheme, let host = c.host,
                  scheme.hasPrefix("http") else { continue }
            let enc = Data(bytes: b, count: Int(sqlite3_column_bytes(st, 2)))
            guard enc.prefix(3) == Data("v10".utf8), let pw = key.decrypt(enc), !pw.isEmpty else { continue }
            let origin = c.port.map { "\(scheme)://\(host):\($0)" } ?? "\(scheme)://\(host)"
            Passwords.shared.upsert(origin: origin, username: user, password: pw)
            n += 1
        }
        return n
    }

    /// macOS protège les données de Safari : aide pas à pas pour l'accès complet au disque, puis « Réessayer ».
    static func fullDiskAccessHelp(_ name: String, retry: @escaping () -> Void) {
        let a = NSAlert()
        a.messageText = T("Héon n’a pas accès à {0}", name)
        a.informativeText = [
            T("macOS protège les données de {0}. Pour les importer :", name),
            T("1. Ouvre Réglages Système › Confidentialité et sécurité › Accès complet au disque."),
            T("2. Active Héon (ou ajoute-le avec « + » depuis le dossier Applications)."),
            T("3. Reviens ici et clique sur « Réessayer » (si macOS le demande, quitte et relance Héon)."),
        ].joined(separator: "\n")
        a.addButton(withTitle: T("Ouvrir Réglages Système"))
        a.addButton(withTitle: T("Réessayer"))
        a.addButton(withTitle: T("Annuler"))
        switch a.runModal() {
        case .alertFirstButtonReturn:
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { fullDiskAccessHelp(name, retry: retry) }
        case .alertSecondButtonReturn: retry()
        default: break
        }
    }

    static func importSafari() {
        let lib = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Safari")
        guard let d = try? Data(contentsOf: lib.appendingPathComponent("Bookmarks.plist")) else {
            fullDiskAccessHelp("Safari") { importSafari() }
            return
        }
        let spaceId = AppDelegate.shared.main.model.spaceId
        var tabs = 0
        Store.shared.mutate { tabs = $0.applyBookmarksImport(spaceId: spaceId, name: T("Favoris Safari"), tree: Importer.parseSafariBookmarks(d)) }
        let h = readHistory(db: lib.appendingPathComponent("History.db"),
                            sql: "SELECT i.url, COALESCE(v.title, ''), i.visit_count, MAX(v.visit_time) FROM history_items i JOIN history_visits v ON v.history_item = i.id GROUP BY i.id ORDER BY 4 DESC LIMIT 5000") { url, title, visits, t in
            HistoryEntry(url: url, title: title, visits: visits, last: (t + 978_307_200) * 1000)
        }
        mergeHistory(h)
        alert(T("Import de Safari terminé"), T("{0} favoris, {1} pages d’historique.", tabs, h.count))
    }

    /// Lit une base SQLite (copiée d'abord : le navigateur peut la tenir verrouillée).
    static func readHistory(db: URL, sql: String, _ make: (String, String, Int, Double) -> HistoryEntry) -> [HistoryEntry] {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("heon-import-\(UUID().uuidString).db")
        guard (try? FileManager.default.copyItem(at: db, to: tmp)) != nil else { return [] }
        defer { try? FileManager.default.removeItem(at: tmp) }
        var h: OpaquePointer?
        guard sqlite3_open_v2(tmp.path, &h, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_close(h) }
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(h, sql, -1, &st, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(st) }
        var out: [HistoryEntry] = []
        while sqlite3_step(st) == SQLITE_ROW {
            let u = sqlite3_column_text(st, 0).map { String(cString: $0) } ?? ""
            guard u.hasPrefix("http") else { continue }
            let t = sqlite3_column_text(st, 1).map { String(cString: $0) } ?? ""
            out.append(make(u, t, Int(sqlite3_column_int(st, 2)), sqlite3_column_double(st, 3)))
        }
        return out
    }
    static func mergeHistory(_ h: [HistoryEntry]) {
        let s = Store.shared
        var known = Set(s.history.map(\.url))
        for e in h where known.insert(e.url).inserted { s.history.append(e) }
        s.history.sort { $0.last > $1.last }
        if s.history.count > 6000 { s.history.removeLast(s.history.count - 6000) }
        s.saveHistory()
    }
    static func alert(_ t: String, _ m: String) {
        let a = NSAlert(); a.messageText = t; a.informativeText = m; a.runModal()
    }
}

// MARK: - Passage de la version Electron à la version native (une seule fois)
// Les espaces, onglets, mots de passe, historique sont dans les mêmes fichiers. Les cookies de Chromium
// sont repris dans WebKit : tu restes connecté à tes sites.
enum Migration {
    static func runIfNeeded() {
        let marker = Paths.file("native-migrated.json")
        guard !FileManager.default.fileExists(atPath: marker.path) else { return }
        JSONFile.writeAny(["at": nowMs(), "version": appVersion()], "native-migrated.json")
        let cookies = Paths.file("Cookies")
        guard FileManager.default.fileExists(atPath: cookies.path) else { return }
        Task.detached(priority: .utility) {
            var n = await importCookies(db: cookies, into: .default())
            for sp in Store.shared.state.spaces where sp.isolated {
                let db = Paths.file("Partitions/space-\(sp.id)/Cookies")
                if FileManager.default.fileExists(atPath: db.path) {
                    n += await importCookies(db: db, into: await MainActor.run { WKWebsiteDataStore(forIdentifier: stableUUID("heon-space-" + sp.id)) })
                }
            }
            let total = n
            await MainActor.run {
                if total > 0 {
                    AppDelegate.shared.focused?.model.toast = T("Bienvenue dans la version native : {0} connexions reprises", total)
                    AppDelegate.shared.clearToastLater(4)
                }
            }
        }
    }

    static func importCookies(db: URL, into store: WKWebsiteDataStore, storage: SafeStorage = .shared) async -> Int {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("heon-cookies-\(UUID().uuidString).db")
        guard (try? FileManager.default.copyItem(at: db, to: tmp)) != nil else { return 0 }
        defer { try? FileManager.default.removeItem(at: tmp) }
        var h: OpaquePointer?
        guard sqlite3_open_v2(tmp.path, &h, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_close(h) }
        var meta = 0
        var st: OpaquePointer?
        if sqlite3_prepare_v2(h, "SELECT value FROM meta WHERE key='version'", -1, &st, nil) == SQLITE_OK, sqlite3_step(st) == SQLITE_ROW {
            meta = Int(sqlite3_column_int(st, 0))
        }
        sqlite3_finalize(st)
        guard sqlite3_prepare_v2(h, "SELECT host_key, name, value, encrypted_value, path, expires_utc, is_secure, is_httponly, has_expires, samesite FROM cookies", -1, &st, nil) == SQLITE_OK else { return 0 }
        var cookies: [HTTPCookie] = []
        let now = Date()
        while sqlite3_step(st) == SQLITE_ROW {
            func text(_ i: Int32) -> String { sqlite3_column_text(st, i).map { String(cString: $0) } ?? "" }
            var value = text(2)
            if value.isEmpty, let b = sqlite3_column_blob(st, 3) {
                let d = Data(bytes: b, count: Int(sqlite3_column_bytes(st, 3)))
                value = storage.decryptCookie(d, metaVersion: meta) ?? ""
            }
            guard !value.isEmpty else { continue }
            var p: [HTTPCookiePropertyKey: Any] = [.domain: text(0), .name: text(1), .value: value, .path: text(4).nilIfEmpty ?? "/"]
            if sqlite3_column_int(st, 8) != 0 {
                let exp = Date(timeIntervalSince1970: Double(sqlite3_column_int64(st, 5)) / 1_000_000 - 11_644_473_600)
                if exp < now { continue }
                p[.expires] = exp
            }
            if sqlite3_column_int(st, 6) != 0 { p[.secure] = "TRUE" }
            if sqlite3_column_int(st, 7) != 0 { p[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            switch sqlite3_column_int(st, 9) {
            case 1: p[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteLax
            case 2: p[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteStrict
            default: break
            }
            if let c = HTTPCookie(properties: p) { cookies.append(c) }
        }
        sqlite3_finalize(st)
        let jar = await MainActor.run { store.httpCookieStore }
        for c in cookies { await jar.setCookie(c) }
        return cookies.count
    }
}

// MARK: - Dossiers vivants : pull requests GitHub, flux RSS, chaîne YouTube
final class LiveFolders {
    static let shared = LiveFolders()
    private var timer: Timer?

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in self?.refreshAll(force: false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.refreshAll(force: false) }
    }
    func refreshAll(force: Bool) {
        for sp in Store.shared.state.spaces {
            walkNodes(sp.pinned) { n, _ in if case .folder(let f) = n, f.live != nil { self.refresh(f.id, force: force) } }
        }
    }

    func create(kind: String, spaceId: String, window: NSWindow?) {
        let title: String, info: String
        switch kind {
        case "github": title = T("Pull requests GitHub"); info = T("« owner/dépôt » pour les PR ouvertes d’un dépôt, ou vide pour les tiennes (jeton GitHub demandé ensuite).")
        case "youtube": title = T("Chaîne YouTube"); info = T("Lien de la chaîne (youtube.com/@nom) ou son identifiant UC…")
        default: title = T("Flux RSS"); info = T("Adresse du flux RSS ou Atom (ou du site : Héon cherche son flux).")
        }
        guard let src = AppDelegate.prompt(title, value: "", info: info) else { return }
        if kind == "github", Keychain.get("Heon GitHub") == nil {
            if let tok = AppDelegate.prompt(T("Jeton GitHub (lecture seule suffit)"), value: "", info: T("github.com › Settings › Developer settings › Fine-grained tokens. Gardé dans le trousseau, envoyé seulement à api.github.com."), secure: true), !tok.isEmpty {
                Keychain.set("Heon GitHub", tok)
            } else if src.isEmpty { return }
        }
        let name = kind == "github" ? (src.isEmpty ? T("Mes pull requests") : src) : kind == "youtube" ? T("YouTube") : (URLs.hostOf(src.contains("://") ? src : "https://" + src).nilIfEmpty ?? "RSS")
        let f = Folder(name: name, open: true, children: [], live: LiveSource(kind: kind, source: src))
        Store.shared.mutate { s in if let i = s.spaceIndex(spaceId) { s.spaces[i].pinned.append(.folder(f)) } }
        refresh(f.id, force: true)
    }

    func refresh(_ folderId: String, force: Bool) {
        guard let sid = Store.shared.state.folderSpace(folderId), let si = Store.shared.state.spaceIndex(sid),
              let f = findFolder(Store.shared.state.spaces[si].pinned, id: folderId), let live = f.live else { return }
        if !force && nowMs() - live.refreshedAt < 15 * 60_000 { return }
        Task {
            do {
                let items = try await fetch(live)
                await MainActor.run { self.apply(folderId, items: Array(items.prefix(25)), error: nil) }
            } catch {
                await MainActor.run { self.apply(folderId, items: nil, error: error.localizedDescription) }
            }
        }
    }

    private func fetch(_ live: LiveSource) async throws -> [FeedItem] {
        switch live.kind {
        case "github":
            var req: URLRequest
            if live.source.contains("/") {
                req = URLRequest(url: URL(string: "https://api.github.com/repos/\(live.source)/pulls?state=open&per_page=25")!)
            } else {
                req = URLRequest(url: URL(string: "https://api.github.com/search/issues?q=is:pr+is:open+involves:@me&sort=updated&per_page=25")!)
            }
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.setValue("Heon", forHTTPHeaderField: "User-Agent")
            if let t = Keychain.get("Heon GitHub") { req.setValue("Bearer " + t, forHTTPHeaderField: "Authorization") }
            let (d, r) = try await URLSession.shared.data(for: req)
            guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw LiveError.http((r as? HTTPURLResponse)?.statusCode ?? 0) }
            return Feeds.parseGitHub(d)
        case "youtube":
            var id = live.source.trimmingCharacters(in: .whitespaces)
            if !id.hasPrefix("UC") {
                let page = id.contains("://") ? id : "https://www.youtube.com/" + (id.hasPrefix("@") ? id : "@" + id)
                let (d, _) = try await URLSession.shared.data(from: URL(string: page)!)
                let html = String(data: d, encoding: .utf8) ?? ""
                guard let r = html.range(of: "\"(?:channelId|externalId)\":\"(UC[\\w-]{22})\"", options: .regularExpression) else { throw LiveError.notFound }
                id = String(html[r]).components(separatedBy: "\"").dropLast().last ?? ""
            }
            let (d, _) = try await URLSession.shared.data(from: URL(string: "https://www.youtube.com/feeds/videos.xml?channel_id=\(id)")!)
            return Feeds.parse(d).items
        default:
            var u = live.source.contains("://") ? live.source : "https://" + live.source
            var (d, _) = try await URLSession.shared.data(from: URL(string: u)!)
            var parsed = Feeds.parse(d)
            if parsed.items.isEmpty, let html = String(data: d, encoding: .utf8),
               let r = html.range(of: "<link[^>]+type=\"application/(rss|atom)\\+xml\"[^>]*>", options: .regularExpression),
               let h = String(html[r]).range(of: "href=\"[^\"]+\"", options: .regularExpression) {
                let href = String(String(html[r])[h]).dropFirst(6).dropLast()
                u = URL(string: String(href), relativeTo: URL(string: u))?.absoluteString ?? u
                (d, _) = try await URLSession.shared.data(from: URL(string: u)!)
                parsed = Feeds.parse(d)
            }
            return parsed.items
        }
    }

    /// Remplace le contenu du dossier ; les onglets déjà ouverts pour une même adresse sont gardés.
    private func apply(_ folderId: String, items: [FeedItem]?, error: String?) {
        let s = Store.shared
        guard let sid = s.state.folderSpace(folderId), let si = s.state.spaceIndex(sid) else { return }
        s.mutate { st in
            guard let f = findFolder(st.spaces[si].pinned, id: folderId) else { return }
            var children = f.children
            if let items {
                let existing = Dictionary(tabIds(in: f.children).compactMap { id in st.tabs[id].map { ($0.pinnedUrl ?? $0.url, id) } }, uniquingKeysWith: { a, _ in a })
                var keep: [Node] = []
                var used = Set<String>()
                for it in items {
                    if let id = existing[it.url] { keep.append(.tab(id)); used.insert(id); let cur = st.tabs[id]?.title ?? ""; st.tabs[id]?.title = cur.isEmpty ? it.title : cur; continue }
                    let t = Tab(url: it.url, title: it.title, pinnedUrl: it.url)
                    st.tabs[t.id] = t
                    keep.append(.tab(t.id))
                }
                for id in tabIds(in: f.children) where !used.contains(id) { st.tabs[id] = nil; WebEngine.shared.forget(id) }
                children = keep
            }
            mutateFolder(&st.spaces[si].pinned, id: folderId) { fo in
                fo.children = children
                fo.live?.refreshedAt = nowMs()
                fo.live?.error = error
            }
        }
    }
    enum LiveError: LocalizedError {
        case http(Int), notFound
        var errorDescription: String? {
            switch self { case .http(let c): return T("Erreur {0} du service", c); case .notFound: return T("Chaîne introuvable") }
        }
    }
}

// MARK: - Agenda en direct (lien ICS privé, sans OAuth)
final class LiveCalendar {
    static let shared = LiveCalendar()
    private var text = ""
    private var timer: Timer?
    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] t in
            guard let self else { return }
            if Int(Date().timeIntervalSince1970 / 60) % 15 == 0 { self.refresh() } else { self.update() }
        }
    }
    func refresh() {
        let u = Store.shared.settings.calendarURL.replacingOccurrences(of: "webcal://", with: "https://")
        guard !u.isEmpty, let url = URL(string: u) else { text = ""; update(); return }
        URLSession.shared.dataTask(with: url) { d, _, _ in
            guard let d, let s = String(data: d, encoding: .utf8) else { return }
            DispatchQueue.main.async { self.text = s; self.update() }
        }.resume()
    }
    private func update() {
        let ev = text.isEmpty ? nil : ICS.next(text)
        for c in AppDelegate.shared.windows where c.model.nextMeeting != ev {
            c.model.nextMeeting = ev
            if let ev, abs(ev.start.timeIntervalSinceNow - 60) < 30 { Sounds.play(.done) }
        }
    }
}

// MARK: - Trousseau (secrets de Héon : jeton GitHub, clé IA, clé de synchro)
enum Keychain {
    static func get(_ service: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecReturnData as String: true]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func set(_ service: String, _ value: String?) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        SecItemDelete(q as CFDictionary)
        guard let value else { return }
        var add = q
        add[kSecAttrAccount as String] = "Heon"
        add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}

// MARK: - Synchro iCloud chiffrée (sans serveur)
// Chaque Mac dépose son état chiffré (AES-GCM, clé dérivée de la phrase secrète) dans iCloud Drive › Héon,
// lit ceux des autres et les fusionne (HeonCore/SyncMerge, 3 voies avec le dernier état synchronisé).
@Observable
final class SyncService {
    static let shared = SyncService()
    var status = ""
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let pushLater = Debouncer(10)
    @ObservationIgnored private var merging = false
    let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Héon")
    var iCloudAvailable: Bool { FileManager.default.fileExists(atPath: folder.deletingLastPathComponent().path) }
    var enabled: Bool { Store.shared.settings.syncEnabled && key != nil }
    private var key: SymmetricKey? { Keychain.get("Heon Sync").flatMap { Data(base64Encoded: $0) }.map { SymmetricKey(data: $0) } }
    private var device: String {
        if let d = UserDefaults.standard.string(forKey: "syncDevice") { return d }
        let d = UUID().uuidString.lowercased()
        UserDefaults.standard.set(d, forKey: "syncDevice")
        return d
    }

    @ObservationIgnored private var observing = false
    func start() {
        // une seule fois : start() est rappelé à l'activation (sinon chaque changement partait en double)
        if !observing {
            observing = true
            Store.shared.onChange.append { [weak self] _ in
                guard let self, self.enabled, !self.merging else { return }
                self.pushLater.call { self.pushNow() }
            }
        }
        guard enabled else { return }
        syncNow()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 90, repeats: true) { [weak self] _ in self?.pull() }
    }

    func enable(passphrase: String) {
        guard iCloudAvailable else { status = T("iCloud Drive indisponible"); return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // sel commun à tous les Macs (pas secret) : créé par le premier
        let saltFile = folder.appendingPathComponent("salt")
        var salt = (try? Data(contentsOf: saltFile)) ?? Data()
        if salt.count < 16 {
            salt = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
            try? salt.write(to: saltFile)
        }
        var derived = [UInt8](repeating: 0, count: 32)
        let pw = Array(passphrase.utf8)
        _ = salt.withUnsafeBytes { s in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw.map { Int8(bitPattern: $0) }, pw.count, s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 310_000, &derived, 32)
        }
        Keychain.set("Heon Sync", Data(derived).base64EncodedString())
        Store.shared.mutate { $0.settings.syncEnabled = true }
        // vérifie la phrase avec les fichiers déjà présents
        let others = remoteFiles()
        if !others.isEmpty && others.allSatisfy({ (try? decrypt($0)) == nil }) {
            disable()
            status = T("Phrase secrète différente de celle de tes autres Macs")
            return
        }
        start()
    }
    func disable() {
        Keychain.set("Heon Sync", nil)
        Store.shared.mutate { $0.settings.syncEnabled = false }
        timer?.invalidate()
        try? FileManager.default.removeItem(at: myFile)
        status = ""
    }

    private var myFile: URL { folder.appendingPathComponent("etat-\(device).heon") }
    private func remoteFiles() -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        // fichier pas encore sur ce Mac (iCloud n'a laissé que « .etat-….heon.icloud ») : on demande le téléchargement
        for u in all where u.lastPathComponent.hasPrefix(".etat-") && u.lastPathComponent.hasSuffix(".heon.icloud") {
            let real = folder.appendingPathComponent(String(u.lastPathComponent.dropFirst().dropLast(".icloud".count)))
            if real != myFile { try? FileManager.default.startDownloadingUbiquitousItem(at: real) }
        }
        return all.filter { $0.lastPathComponent.hasPrefix("etat-") && $0.pathExtension == "heon" && $0 != myFile }
    }
    /// Dernière version déjà fusionnée de chaque autre Mac (un changement plus ancien que notre envoi n'est plus perdu).
    private func seen(_ f: URL) -> Double { UserDefaults.standard.double(forKey: "syncSeen." + f.lastPathComponent) }
    private func markSeen(_ f: URL, _ t: Double) { UserDefaults.standard.set(t, forKey: "syncSeen." + f.lastPathComponent) }
    private func decrypt(_ u: URL) throws -> BrowserState {
        guard let key else { throw CocoaError(.fileReadNoPermission) }
        let box = try AES.GCM.SealedBox(combined: try Data(contentsOf: u))
        return try JSONDecoder().decode(BrowserState.self, from: try AES.GCM.open(box, using: key))
    }

    func syncNow() { pull(); pushNow() }

    func pushNow() {
        guard enabled, let key else { return }
        let payload = SyncMerge.payload(Store.shared.state)
        guard let d = try? JSONEncoder().encode(payload), let sealed = try? AES.GCM.seal(d, using: key).combined else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? sealed.write(to: myFile, options: .atomic)
        JSONFile.write(payload, "sync-base.json")
        status = T("Synchronisé {0}", Date().formatted(date: .omitted, time: .shortened))
    }

    func pull() {
        guard enabled else { return }
        var merged = Store.shared.state
        let base = JSONFile.read(BrowserState.self, "sync-base.json")
        var changed = false
        for f in remoteFiles() {
            guard let remote = try? decrypt(f), Double(remote.modifiedAt) > seen(f) else { continue }
            let m = SyncMerge.merge(local: merged, remote: remote, base: base)
            if m != merged { merged = m; changed = true }
            markSeen(f, Double(remote.modifiedAt))
        }
        guard changed else { return }
        merging = true
        Store.shared.mutate { $0 = merged }
        merging = false
        AppDelegate.shared.windows.forEach { $0.refresh() }
        pushNow()
    }
}

// MARK: - IA (facultative, clé API Anthropic de l'utilisateur, rien n'est envoyé sans activation)
final class AI {
    static let shared = AI()
    let model = "claude-opus-5-5"
    var provider: String { Store.shared.settings.aiProvider }
    var usesCodex: Bool { provider == "codex" }
    var label: String { ["codex": "Codex", "openrouter": "OpenRouter", "local": T("IA locale")][provider] ?? "Claude" }
    var hasKey: Bool { Keychain.get("Heon AI") != nil }
    var available: Bool {
        guard Store.shared.settings.aiEnabled else { return false }
        switch provider {
        case "codex": return Codex.binary != nil
        case "openrouter": return OpenRouter.hasKey
        case "local": return true
        default: return hasKey
        }
    }
    func setKey(_ k: String) { Keychain.set("Heon AI", k.trimmingCharacters(in: .whitespacesAndNewlines)) }

    enum AIError: LocalizedError {
        case noKey, noCodex, codex(String), http(Int, String), refused, empty, noLocal(String), noOpenRouter
        var errorDescription: String? {
            switch self {
            case .noKey: return T("Pas de clé API (Réglages › IA)")
            case .noCodex: return T("Codex n’est pas installé (Réglages › IA)")
            case .codex(let m): return T("Codex : {0}", m)
            case .noLocal(let app): return T("{0} ne répond pas sur ce Mac (est-il lancé, avec un modèle installé ?)", app)
            case .noOpenRouter: return T("Pas connecté à OpenRouter (Réglages › IA)")
            case .http(let c, let m): return T("Erreur {0} de l’API : {1}", c, m)
            case .refused: return T("La demande a été refusée par le modèle.")
            case .empty: return T("Réponse vide")
            }
        }
    }

    /// Un appel à l'API Messages (HTTP direct : pas de SDK officiel en Swift).
    func complete(system: String, user: String, effort: String = "low", maxTokens: Int = 16000) async throws -> String {
        let st = Store.shared.settings
        switch provider {
        case "codex":
            guard st.aiEnabled else { throw AIError.noKey }
            return try await Codex.run(prompt: "<instructions>\n\(system)\n</instructions>\n\n\(user)", effort: effort)
        case "openrouter":
            guard st.aiEnabled, let key = OpenRouter.key else { throw AIError.noOpenRouter }
            return try await chatCompletions(base: OpenRouter.api, key: key, model: st.aiOpenRouterModel, system: system, user: user, maxTokens: min(maxTokens, 8000))
        case "local":
            guard st.aiEnabled else { throw AIError.noKey }
            let app = LocalAI.App(rawValue: st.aiLocalApp) ?? .ollama
            var model = st.aiLocalModel
            if model.isEmpty { model = await LocalAI.models(app).first ?? "" }
            guard !model.isEmpty else { throw AIError.noLocal(app.name) }
            do {
                if app == .ollama { return try await ollamaChat(model: model, system: system, user: user, maxTokens: min(maxTokens, 4000)) }
                return try await chatCompletions(base: app.base, key: nil, model: model, system: system, user: user, maxTokens: min(maxTokens, 4000))
            }
            catch let e as URLError { _ = e; throw AIError.noLocal(app.name) }
        default: break
        }
        guard available, let key = Keychain.get("Heon AI") else { throw AIError.noKey }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 300
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        // si le modèle décline, l'API relance la même demande sur un modèle de repli
        req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        let body: [String: Any] = [
            "model": model, "max_tokens": maxTokens, "system": system,
            "output_config": ["effort": effort], "fallbacks": "default",
            "messages": [["role": "user", "content": user]],
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (d, r) = try await URLSession.shared.data(for: req)
        let code = (r as? HTTPURLResponse)?.statusCode ?? 0
        let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
        guard code == 200 else { throw AIError.http(code, ((j["error"] as? [String: Any])?["message"] as? String) ?? "") }
        if j["stop_reason"] as? String == "refusal" { throw AIError.refused }
        let text = (j["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        if text.isEmpty { throw AIError.empty }
        return text
    }

    /// Ollama, par son API à lui : « think: false » coupe la réflexion des modèles qui réfléchissent (qwen3…) —
    /// par l'API compatible OpenAI, ils passaient tout leur budget à réfléchir et la réponse arrivait vide.
    func ollamaChat(model: String, system: String, user: String, maxTokens: Int) async throws -> String {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/chat")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 300
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        let body: [String: Any] = ["model": model, "stream": false, "think": false, "options": ["num_predict": maxTokens, "num_ctx": 16384],
                                   "messages": [["role": "system", "content": system], ["role": "user", "content": user]]]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (d, r) = try await URLSession.shared.data(for: req)
        let code = (r as? HTTPURLResponse)?.statusCode ?? 0
        let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
        // vieux Ollama ou modèle sans réflexion : « think » refusé → on réessaie sans
        if code == 400, (j["error"] as? String)?.contains("think") == true {
            var b2 = body; b2["think"] = nil
            req.httpBody = try JSONSerialization.data(withJSONObject: b2)
            let (d2, r2) = try await URLSession.shared.data(for: req)
            return try ollamaText(d2, (r2 as? HTTPURLResponse)?.statusCode ?? 0)
        }
        return try ollamaText(d, code)
    }
    private func ollamaText(_ d: Data, _ code: Int) throws -> String {
        let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
        guard code == 200 else { throw AIError.http(code, j["error"] as? String ?? "") }
        let msg = (j["message"] as? [String: Any])?["content"] as? String ?? ""
        let text = msg.replacingOccurrences(of: "(?s)<think>.*?</think>", with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { throw AIError.empty }
        return text
    }

    /// Format « chat/completions » (OpenRouter, LM Studio).
    func chatCompletions(base: URL, key: String?, model: String, system: String, user: String, maxTokens: Int) async throws -> String {
        var req = URLRequest(url: base.appendingPathComponent("chat/completions"))
        req.httpMethod = "POST"
        req.timeoutInterval = 300
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        if let key { req.setValue("Bearer " + key, forHTTPHeaderField: "authorization") }
        // OpenRouter : nom de l'app sur openrouter.ai/activity
        if base.host == OpenRouter.api.host { req.setValue("Héon", forHTTPHeaderField: "X-Title") }
        let body: [String: Any] = ["model": model, "max_tokens": maxTokens, "stream": false,
                                   "messages": [["role": "system", "content": system], ["role": "user", "content": user]]]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (d, r) = try await URLSession.shared.data(for: req)
        let code = (r as? HTTPURLResponse)?.statusCode ?? 0
        let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
        guard code == 200 else {
            if code == 401, base.host == OpenRouter.api.host { OpenRouter.signOut() }
            throw AIError.http(code, ((j["error"] as? [String: Any])?["message"] as? String) ?? (j["error"] as? String) ?? "")
        }
        let msg = ((j["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String ?? ""
        // modèles « qui réfléchissent » en local : on retire le bloc <think>
        let text = msg.replacingOccurrences(of: "(?s)<think>.*?</think>", with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { throw AIError.empty }
        return text
    }

    private func pageText(_ v: WKWebView) async -> String {
        let r = try? await v.evaluateJavaScript("(document.body ? document.body.innerText : '').slice(0, 60000)")
        return (r as? String) ?? ""
    }

    /// « Demander à la page » : résumé (sans question) ou réponse à une question.
    func askPage(_ q: String?, in c: BrowserWindowController) {
        guard let v = c.activeWebView else { return }
        c.model.aiPanel = ""
        c.model.aiBusy = true
        let req = UUID(); c.model.aiRequest = req
        Task { @MainActor in
            let text = await pageText(v)
            let question = q?.nilIfEmpty ?? T("Résume cette page en quelques points clés.")
            let lang = I18n.lang == "en" ? "English" : "French"
            do {
                let a = try await complete(system: "You help the user understand the web page they are reading. Answer in \(lang), concisely, using Markdown bullet points when useful. Base your answer only on the page text; say so if the page doesn't contain the answer.",
                                           user: "Page title: \(v.title ?? "")\nURL: \(v.url?.absoluteString ?? "")\n\n<page>\n\(text)\n</page>\n\n\(question)")
                guard c.model.aiRequest == req else { return } // fermé ou remplacé entre-temps
                c.model.aiPanel = a
            } catch {
                guard c.model.aiRequest == req else { return }
                c.model.aiPanel = "⚠️ " + error.localizedDescription
            }
            c.model.aiBusy = false
        }
    }

    /// Question libre depuis ⌘T.
    func ask(_ q: String, in c: BrowserWindowController) {
        c.model.aiPanel = ""
        c.model.aiBusy = true
        c.model.aiQuestion = q
        let req = UUID(); c.model.aiRequest = req
        Task { @MainActor in
            let out: String
            do { out = try await complete(system: "You are a helpful assistant inside a web browser. Answer in the user's language, concisely, in Markdown.", user: q) }
            catch { out = "⚠️ " + error.localizedDescription }
            guard c.model.aiRequest == req else { return } // fermé ou remplacé entre-temps
            c.model.aiPanel = out
            c.model.aiBusy = false
        }
    }

    private func todayList(_ spaceId: String) -> [(String, String, String)] {
        (Store.shared.space(spaceId)?.today ?? []).compactMap { id in Store.shared.tab(id).map { (id, $0.title, $0.url) } }
    }
    private func jsonBlock(_ s: String) -> Any? {
        guard let a = s.firstIndex(where: { $0 == "{" || $0 == "[" }), let b = s.lastIndex(where: { $0 == "}" || $0 == "]" }), a < b else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(s[a...b].utf8))
    }

    /// Range les onglets du jour en groupes.
    func tidy(spaceId: String, in c: BrowserWindowController) {
        let tabs = todayList(spaceId)
        guard tabs.count > 2 else { return }
        c.model.toast = T("Rangement des onglets…")
        Task { @MainActor in
            let list = tabs.enumerated().map { "\($0.offset): \($0.element.1) — \($0.element.2)" }.joined(separator: "\n")
            do {
                let a = try await complete(system: "You organize browser tabs. Reply with JSON only: {\"groups\":[{\"name\":\"short group name in \(I18n.lang == "en" ? "English" : "French")\",\"tabs\":[indices]}]}. Use 2 to 6 groups; every tab index exactly once; group names of 1-3 words.", user: list)
                guard let j = jsonBlock(a) as? [String: Any], let groups = j["groups"] as? [[String: Any]] else { throw AIError.empty }
                Store.shared.mutate { s in
                    guard let si = s.spaceIndex(spaceId) else { return }
                    var order: [String] = []
                    for g in groups {
                        let name = g["name"] as? String ?? ""
                        for i in (g["tabs"] as? [Int] ?? []) where tabs.indices.contains(i) && !order.contains(tabs[i].0) {
                            s.tabs[tabs[i].0]?.group = name
                            order.append(tabs[i].0)
                        }
                    }
                    let rest = s.spaces[si].today.filter { !order.contains($0) }
                    s.spaces[si].today = order + rest
                }
                c.model.toast = T("Onglets rangés en {0} groupes", groups.count)
            } catch { c.model.toast = "⚠️ " + error.localizedDescription }
            AppDelegate.shared.clearToastLater(3)
        }
    }

    /// Renomme les onglets du jour avec des titres courts.
    func rename(spaceId: String, in c: BrowserWindowController) {
        let tabs = todayList(spaceId)
        guard !tabs.isEmpty else { return }
        Task { @MainActor in
            let list = tabs.enumerated().map { "\($0.offset): \($0.element.1) — \($0.element.2)" }.joined(separator: "\n")
            do {
                let a = try await complete(system: "Give each browser tab a short, clear title (2-5 words) in the language of the page. Reply with JSON only: {\"titles\":{\"<index>\":\"title\"}}.", user: list)
                guard let j = jsonBlock(a) as? [String: Any], let titles = j["titles"] as? [String: String] else { throw AIError.empty }
                Store.shared.mutate { s in for (k, t) in titles { if let i = Int(k), tabs.indices.contains(i) { s.tabs[tabs[i].0]?.customTitle = t } } }
                c.model.toast = T("Onglets renommés")
            } catch { c.model.toast = "⚠️ " + error.localizedDescription }
            AppDelegate.shared.clearToastLater(3)
        }
    }
}

// MARK: - Codex : Héon lance le CLI officiel d'OpenAI installé par l'utilisateur.
// Codex utilise son propre compte (abonnement ChatGPT via « codex login », ou clé OpenAI) : Héon ne voit jamais le jeton.
enum Codex {
    /// Le binaire `codex` : les apps lancées depuis le Finder n'ont pas le PATH du terminal, on regarde les emplacements connus.
    static var binary: URL? {
        let fm = FileManager.default, home = fm.homeDirectoryForCurrentUser.path
        var spots = [ProcessInfo.processInfo.environment["HEON_CODEX_PATH"], "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
                     home + "/.local/bin/codex", home + "/.bun/bin/codex", home + "/.volta/bin/codex",
                     "/Applications/Codex.app/Contents/Resources/codex"].compactMap { $0 }
        let nvm = home + "/.nvm/versions/node"
        for v in ((try? fm.contentsOfDirectory(atPath: nvm)) ?? []).sorted().reversed() { spots.append("\(nvm)/\(v)/bin/codex") }
        return spots.first { fm.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    private static func process(_ args: [String], bin: URL) -> Process {
        let p = Process()
        p.executableURL = bin
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        // le CLI npm est un script node : son dossier (qui contient node pour nvm) passe en tête du PATH
        env["PATH"] = ([bin.resolvingSymlinksInPath().deletingLastPathComponent().path, bin.deletingLastPathComponent().path,
                        "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]).joined(separator: ":")
        env["NO_COLOR"] = "1"
        p.environment = env
        return p
    }

    /// Lance un processus et renvoie (code, sortie standard + erreurs).
    private static func exec(_ args: [String], stdin: String? = nil, timeout: TimeInterval = 300) async throws -> (Int32, String) {
        guard let bin = binary else { throw AI.AIError.noCodex }
        let p = process(args, bin: bin)
        let out = Pipe(), input = Pipe()
        p.standardOutput = out; p.standardError = out; p.standardInput = input
        let buffer = OutputBuffer()
        out.fileHandleForReading.readabilityHandler = { h in buffer.append(h.availableData) }
        return try await withCheckedThrowingContinuation { cont in
            p.terminationHandler = { p in
                out.fileHandleForReading.readabilityHandler = nil
                buffer.append(out.fileHandleForReading.readDataToEndOfFile())
                cont.resume(returning: (p.terminationStatus, buffer.text))
            }
            do { try p.run() } catch { cont.resume(throwing: error); return }
            if let stdin { input.fileHandleForWriting.write(Data(stdin.utf8)) }
            try? input.fileHandleForWriting.close()
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } }
        }
    }
    private final class OutputBuffer: @unchecked Sendable {
        private var d = Data(); private let lock = NSLock()
        func append(_ x: Data) { lock.lock(); d.append(x); lock.unlock() }
        var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: d, as: UTF8.self) }
    }

    /// Une réponse, sans outils utiles : dossier vide, bac à sable en lecture seule, session non enregistrée, config de l'utilisateur ignorée.
    static func run(prompt: String, effort: String) async throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("heon-codex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let last = dir.appendingPathComponent("answer.txt")
        let (code, log) = try await exec(["exec", "--ephemeral", "--skip-git-repo-check", "--ignore-user-config", "--ignore-rules",
                                          "--sandbox", "read-only", "--color", "never", "-C", dir.path,
                                          "-c", "model_reasoning_effort=\"\(effort == "low" ? "low" : "medium")\"",
                                          "-o", last.path, "-"], stdin: prompt)
        let answer = (try? String(contentsOf: last, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if code != 0 || answer.isEmpty {
            let line = log.split(separator: "\n").last(where: { $0.localizedCaseInsensitiveContains("error") }).map(String.init)
            if code == 0 { throw AI.AIError.empty }
            throw AI.AIError.codex(line ?? T("échec (code {0})", Int(code)))
        }
        return answer
    }

    /// « Logged in using ChatGPT », « API key configured… », ou « Not logged in ».
    static func status() async -> String? {
        guard binary != nil, let (_, s) = try? await exec(["login", "status"], timeout: 20) else { return nil }
        return s.split(separator: "\n").first.map(String.init)
    }

    /// `codex login` ouvre le navigateur sur la page de connexion ChatGPT et attend le retour en local.
    static func login() async -> Bool {
        guard let (code, _) = try? await exec(["login"], timeout: 600) else { return false }
        return code == 0
    }
}

// MARK: - OpenRouter : connexion avec ton compte (OAuth PKCE documenté par OpenRouter, sans secret de notre côté).
// Idée et déroulé repris de Search (github.com/driceroland/Search, AISignIn.swift, licence MIT © Office Commun).
// Tu te connectes sur openrouter.ai dans un onglet ; OpenRouter renvoie l'onglet vers l'adresse de retour avec un code
// à usage unique, échangé ici contre une clé à toi (facturée sur tes crédits, plafonnable sur openrouter.ai), gardée
// dans le trousseau. L'adresse de retour n'est jamais chargée : Héon la prend au passage, seulement dans l'onglet ouvert
// pour la connexion, venant d'openrouter.ai, pendant 10 minutes au plus. Le vérificateur ne vit qu'en mémoire.
@MainActor
enum OpenRouter {
    nonisolated static let api = URL(string: "https://openrouter.ai/api/v1/")!
    static let site = URL(string: "https://openrouter.ai/")!
    static let callback = URL(string: "https://github.com/Andre27aj/heon-versions/openrouter-callback")!
    static let models: [(String, String)] = [
        ("anthropic/claude-sonnet-5.5", "Claude Sonnet 5.5"), ("anthropic/claude-opus-5.5", "Claude Opus 5.5"),
        ("anthropic/claude-haiku-5.5", "Claude Haiku 5.5"), ("google/gemini-3.8-flash", "Gemini 3.8 Flash"),
        ("openai/gpt-5.6-terra", "GPT-5.6 Terra"),
    ]
    nonisolated private static let account = "Heon OpenRouter"
    nonisolated static var key: String? { Keychain.get(account) }
    nonisolated static var hasKey: Bool { key != nil }
    nonisolated static func signOut() { Keychain.set(account, nil) }

    private struct Flow { let tab: String; let verifier: String; let started: Date }
    private static var flow: Flow?
    static var ended: ((Bool, String?) -> Void)?
    static var waiting: Bool { flow.map { Date().timeIntervalSince($0.started) < 600 } ?? false }

    static func b64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func authURL(challenge: String) -> URL? {
        var p = URLComponents(url: site.appendingPathComponent("auth"), resolvingAgainstBaseURL: false)
        p?.queryItems = [URLQueryItem(name: "callback_url", value: callback.absoluteString),
                         URLQueryItem(name: "code_challenge", value: challenge),
                         URLQueryItem(name: "code_challenge_method", value: "S256")]
        return p?.url
    }

    static func start(in c: BrowserWindowController) {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return }
        let verifier = b64url(Data(bytes))
        let challenge = b64url(Data(SHA256.hash(data: Data(verifier.utf8))))
        guard let url = authURL(challenge: challenge) else { return }
        c.open(url.absoluteString)
        guard let id = c.activeTab else { return }
        flow = Flow(tab: id, verifier: verifier, started: Date())
        c.window?.makeKeyAndOrderFront(nil)
    }

    /// L'adresse de retour, sur le point d'être chargée dans l'onglet `tabId` : prise (true) si c'est celle de la connexion en cours.
    static func intercept(_ url: URL, mainFrame: Bool, tabId: String, from page: URL?) -> Bool {
        guard url.scheme == "https", url.host == callback.host, url.path == callback.path, mainFrame,
              let f = flow, f.tab == tabId else { return false }
        flow = nil
        let code = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "code" }?.value ?? ""
        guard Date().timeIntervalSince(f.started) < 600 else { finish(false, T("La connexion a pris trop de temps, réessaie."), tabId); return true }
        guard page?.host?.lowercased().hasSuffix("openrouter.ai") == true, !code.isEmpty, code.count < 1024 else {
            finish(false, T("La connexion n’est pas revenue d’OpenRouter."), tabId); return true
        }
        Task { @MainActor in
            do { Keychain.set(account, try await exchange(code: code, verifier: f.verifier)); finish(true, nil, tabId) }
            catch { finish(false, error.localizedDescription, tabId) }
        }
        return true
    }

    static func exchange(code: String, verifier: String) async throws -> String {
        var req = URLRequest(url: api.appendingPathComponent("auth/keys"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["code": code, "code_verifier": verifier, "code_challenge_method": "S256"])
        let (d, r) = try await URLSession.shared.data(for: req)
        let status = (r as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status), let k = ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any])?["key"] as? String,
              !k.isEmpty, k.count < 400 else { throw AI.AIError.http(status, String(decoding: d.prefix(200), as: UTF8.self)) }
        return k
    }

    private static func finish(_ ok: Bool, _ why: String?, _ tabId: String) {
        let c = AppDelegate.shared.main
        if ok { c.close(tabId) }
        c.model.toast = ok ? T("Connecté à OpenRouter") : "⚠️ " + (why ?? T("La connexion n’a pas marché"))
        AppDelegate.shared.clearToastLater(3)
        ended?(ok, why)
    }
}

// MARK: - IA locale : Ollama ou LM Studio sur ce Mac (rien ne quitte le Mac, pas de compte). Idée reprise de Search.
enum LocalAI {
    enum App: String, CaseIterable { case ollama, lmstudio
        var name: String { self == .ollama ? "Ollama" : "LM Studio" }
        var base: URL { URL(string: self == .ollama ? "http://127.0.0.1:11434/v1/" : "http://127.0.0.1:1234/v1/")! }
        var site: URL { URL(string: self == .ollama ? "https://ollama.com/download" : "https://lmstudio.ai")! }
    }
    /// Les modèles installés (les modèles « cloud » d'Ollama, qui tournent sur ollama.com, sont écartés).
    static func models(_ app: App) async -> [String] {
        let url = app == .ollama ? URL(string: "http://127.0.0.1:11434/api/tags")! : app.base.appendingPathComponent("models")
        var req = URLRequest(url: url); req.timeoutInterval = 3
        guard let (d, _) = try? await URLSession.shared.data(for: req),
              let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return [] }
        if app == .ollama {
            return (j["models"] as? [[String: Any]] ?? []).filter { ($0["remote_host"] as? String) == nil && !(($0["name"] as? String) ?? "").hasSuffix("-cloud") && !(($0["name"] as? String) ?? "").contains(":cloud") }.compactMap { $0["name"] as? String }
        }
        return (j["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }.filter { !$0.contains("embed") }
    }
}

// MARK: - Mises à jour (même format qu'avant : la version Electron installée se met à jour vers celle-ci)
// Canal « github » : release publique, .zip signé Ed25519 (clé privée jamais publiée), signature de code vérifiée.
// Canal « local » : ta copie suit le dossier du projet (dist.noindex/mac-arm64/Heon.app), même certificat exigé.
@Observable
final class Updater {
    static let shared = Updater()
    var ready: (version: String, app: URL)?
    @ObservationIgnored private var timer: Timer?
    static let publicKeyB64 = "MCowBQYDK2VwAyEAqHzaS4Rem+VvA3v6EhZzjDT7uCBTgh1xZoD1Dmf31eA="

    struct BuildInfo: Codable { var builtAt: Double; var version: String; var channel: String; var repo: String?; var source: String? }
    static func info(_ app: URL) -> BuildInfo? {
        guard let d = try? Data(contentsOf: app.appendingPathComponent("Contents/Resources/arco-build.json")) else { return nil }
        return try? JSONDecoder().decode(BuildInfo.self, from: d)
    }
    var own: BuildInfo? { Self.info(Bundle.main.bundleURL) }

    func start() {
        guard own != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { self.check(manual: false) }
        timer = Timer.scheduledTimer(withTimeInterval: own?.channel == "github" ? 3600 : 600, repeats: true) { [weak self] _ in self?.check(manual: false) }
    }

    func check(manual: Bool) {
        guard let own else {
            if manual { Importers.alert(T("Mises à jour"), T("Version de développement : pas de mise à jour automatique.")) }
            return
        }
        if let r = ready { if manual { offer(r.version) }; return }
        Task {
            let r = own.channel == "github" ? await checkGithub(own) : await checkLocal(own)
            await MainActor.run {
                if let r { self.ready = r; self.offer(r.version) }
                else if manual { Importers.alert(T("Héon est à jour"), T("Version {0}.", appVersion())) }
            }
        }
    }

    private func offer(_ v: String) {
        let a = NSAlert()
        a.messageText = T("Héon {0} est prêt", v)
        a.informativeText = T("Redémarrer maintenant pour l’installer ? Tes onglets sont gardés.")
        a.addButton(withTitle: T("Redémarrer")); a.addButton(withTitle: T("Plus tard"))
        if a.runModal() == .alertFirstButtonReturn { apply() }
    }

    static func run(_ cmd: String, _ args: [String]) -> (ok: Bool, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cmd)
        p.arguments = args
        let pipe = Pipe()
        p.standardError = pipe; p.standardOutput = pipe
        do { try p.run() } catch { return (false, "") }
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus == 0, String(data: d, encoding: .utf8) ?? "")
    }
    static func authority(_ app: URL) -> String? {
        let r = run("/usr/bin/codesign", ["-dv", "--verbose=2", app.path])
        return r.out.components(separatedBy: "\n").first { $0.hasPrefix("Authority=") }
    }
    static func verifyCode(_ app: URL) -> Bool { run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]).ok }

    private func checkLocal(_ own: BuildInfo) async -> (version: String, app: URL)? {
        guard let src = own.source else { return nil }
        let dir = URL(fileURLWithPath: src).appendingPathComponent("dist.noindex/mac-arm64")
        let cand = dir.appendingPathComponent("Heon.app")
        guard let info = Self.info(cand), info.builtAt > own.builtAt, cand.standardized != Bundle.main.bundleURL.standardized else { return nil }
        let mine = Self.authority(Bundle.main.bundleURL)
        // même signataire, ou passage à la signature Developer ID (compte Apple) : vérifiée par macOS
        let theirs = Self.authority(cand)
        let devID = theirs?.hasPrefix("Authority=Developer ID Application:") ?? false
        if mine != nil && ((theirs != mine && !devID) || !Self.verifyCode(cand)) { return nil }
        return (info.version, cand)
    }

    private func checkGithub(_ own: BuildInfo) async -> (version: String, app: URL)? {
        guard let repo = own.repo, repo.range(of: "^[\\w.-]+/[\\w.-]+$", options: .regularExpression) != nil else { return nil }
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        req.setValue("Heon-Updater", forHTTPHeaderField: "User-Agent")
        guard let (d, _) = try? await URLSession.shared.data(for: req), let rel = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let tag = rel["tag_name"] as? String else { return nil }
        let v = tag.replacingOccurrences(of: "v", with: "")
        guard Self.newer(v, appVersion()), let assets = rel["assets"] as? [[String: Any]] else { return nil }
        func asset(_ n: String) -> URL? { (assets.first { $0["name"] as? String == n }?["browser_download_url"] as? String).flatMap(URL.init) }
        guard let zu = asset("Heon-\(v)-arm64.zip"), let su = asset("Heon-\(v)-arm64.zip.sig"),
              let (zip, _) = try? await URLSession.shared.data(from: zu), let (sig, _) = try? await URLSession.shared.data(from: su) else { return nil }
        // 1. signature Ed25519 : c'est bien une version officielle
        let spki = Data(base64Encoded: Self.publicKeyB64)!
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: spki.suffix(32)),
              let sigData = Data(base64Encoded: String(data: sig, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""),
              key.isValidSignature(sigData, for: zip) else { Log.w("mise à jour : signature invalide"); return nil }
        // 2. décompression et signature de code
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("heon-update-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let zf = dir.appendingPathComponent("update.zip")
        try? zip.write(to: zf)
        guard Self.run("/usr/bin/ditto", ["-x", "-k", zf.path, dir.path]).ok,
              let name = (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.first(where: { $0.hasSuffix(".app") }) else { return nil }
        let app = dir.appendingPathComponent(name)
        guard Self.info(app)?.version == v, Self.verifyCode(app) else { return nil }
        return (v, app)
    }

    static func newer(_ a: String, _ b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }, pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<3 { let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0; if x != y { return x > y } }
        return false
    }

    /// Remplace l'app après la fermeture de Héon, puis la relance.
    func apply() {
        guard let r = ready else { return }
        let dest = Bundle.main.bundlePath
        let staging = dest + ".update"
        let backup = NSTemporaryDirectory() + "Heon-ancienne-\(Int(Date().timeIntervalSince1970)).app"
        let pid = ProcessInfo.processInfo.processIdentifier
        let script = """
        while kill -0 \(pid) 2>/dev/null; do sleep 0.3; done
        rm -rf "\(staging)"
        /usr/bin/ditto "\(r.app.path)" "\(staging)" || exit 1
        mv "\(dest)" "\(backup)" || exit 1
        if mv "\(staging)" "\(dest)"; then
          /usr/bin/xattr -dr com.apple.quarantine "\(dest)" 2>/dev/null
          /usr/bin/open "\(dest)"
          rm -rf "\(backup)"
        else
          mv "\(backup)" "\(dest)"; /usr/bin/open "\(dest)"
        fi
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script]
        try? p.run()
        NSApp.terminate(nil)
    }
}
