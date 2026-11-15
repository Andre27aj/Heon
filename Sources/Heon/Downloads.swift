// Héon — téléchargements (downloads.json, même format qu'avant), permissions par site, listes de
// sécurité, icônes des sites.
import AppKit
import WebKit
import Observation
import HeonCore

@Observable
final class DownloadItem: Identifiable {
    let id: String
    var name: String
    var path: String
    var url: String
    var state: String // progressing | completed | cancelled | interrupted
    var received: Int64
    var total: Int64
    var start: Double
    var end: Double?
    var paused = false
    var isPrivate = false
    @ObservationIgnored weak var download: WKDownload?
    @ObservationIgnored var observation: NSKeyValueObservation?
    @ObservationIgnored var resumeData: Data?

    init(id: String = UUID().uuidString.lowercased(), name: String, path: String, url: String, state: String, received: Int64, total: Int64, start: Double) {
        self.id = id; self.name = name; self.path = path; self.url = url; self.state = state; self.received = received; self.total = total; self.start = start
    }
    var json: [String: Any] {
        var d: [String: Any] = ["id": id, "name": name, "path": path, "url": url, "state": state, "received": received, "total": total,
                                "start": start, "paused": paused, "private": isPrivate]
        if let end { d["end"] = end }
        return d
    }
}

@Observable
final class Downloads: NSObject, WKDownloadDelegate {
    static let shared = Downloads()
    var items: [DownloadItem] = []
    @ObservationIgnored var onStart: ((DownloadItem) -> Void)?
    @ObservationIgnored private var map: [ObjectIdentifier: DownloadItem] = [:]

    override init() {
        super.init()
        for d in (JSONFile.readAny("downloads.json") as? [[String: Any]] ?? []) {
            let it = DownloadItem(id: d["id"] as? String ?? UUID().uuidString, name: d["name"] as? String ?? "", path: d["path"] as? String ?? "",
                                  url: d["url"] as? String ?? "", state: d["state"] as? String ?? "completed",
                                  received: (d["received"] as? NSNumber)?.int64Value ?? 0, total: (d["total"] as? NSNumber)?.int64Value ?? 0,
                                  start: d["start"] as? Double ?? 0)
            it.end = d["end"] as? Double
            if it.state == "progressing" { it.state = "interrupted" }
            items.append(it)
        }
    }
    func save() { JSONFile.writeAny(items.filter { !$0.isPrivate }.prefix(200).map(\.json), "downloads.json") }

    func track(_ d: WKDownload, privateMode: Bool) {
        d.delegate = self
        let it = DownloadItem(name: "", path: "", url: d.originalRequest?.url?.absoluteString ?? "", state: "progressing", received: 0, total: 0, start: nowMs())
        it.download = d
        it.isPrivate = privateMode
        map[ObjectIdentifier(d)] = it
        it.observation = d.progress.observe(\.fractionCompleted) { p, _ in
            DispatchQueue.main.async {
                it.received = p.completedUnitCount
                it.total = max(p.totalUnitCount, 0)
            }
        }
        items.insert(it, at: 0)
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let dir = Paths.downloads
        var name = suggestedFilename.replacingOccurrences(of: "/", with: "-")
        if name.isEmpty { name = T("téléchargement") }
        var url = dir.appendingPathComponent(name)
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        var n = 1
        while FileManager.default.fileExists(atPath: url.path) {
            n += 1
            url = dir.appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
        }
        if let it = map[ObjectIdentifier(download)] {
            it.name = url.lastPathComponent; it.path = url.path
            it.total = response.expectedContentLength > 0 ? response.expectedContentLength : 0
            onStart?(it)
        }
        completionHandler(url)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let it = map.removeValue(forKey: ObjectIdentifier(download)) else { return }
        it.state = "completed"; it.end = nowMs()
        if it.total == 0 { it.total = it.received }
        quarantine(URL(fileURLWithPath: it.path), from: it.url)
        NSWorkspace.shared.noteFileSystemChanged(it.path)
        DistributedNotificationCenter.default().post(name: .init("com.apple.DownloadFileFinished"), object: it.path)
        Sounds.play(.done)
        save()
    }
    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let it = map[ObjectIdentifier(download)] else { return }
        it.resumeData = resumeData
        it.state = (error as NSError).code == NSURLErrorCancelled && resumeData == nil ? "cancelled" : "interrupted"
        if it.state == "cancelled" { map[ObjectIdentifier(download)] = nil }
        save()
    }

    /// Marque le fichier comme venu d'Internet : Gatekeeper le vérifie avant de l'ouvrir.
    private func quarantine(_ url: URL, from source: String) {
        var u = url
        var props: [String: Any] = [kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload, kLSQuarantineAgentNameKey as String: "Héon"]
        if let s = URL(string: source) { props[kLSQuarantineDataURLKey as String] = s }
        var v = URLResourceValues()
        v.quarantineProperties = props
        try? u.setResourceValues(v)
    }

    func cancel(_ it: DownloadItem) {
        it.download?.cancel { data in DispatchQueue.main.async { it.resumeData = data; it.paused = data != nil; it.state = data != nil ? "interrupted" : "cancelled"; self.save() } }
    }
    func resume(_ it: DownloadItem, using webView: WKWebView?) {
        guard let data = it.resumeData, let wv = webView else { return }
        wv.resumeDownload(fromResumeData: data) { d in
            d.delegate = self
            it.download = d; it.state = "progressing"; it.paused = false
            self.map[ObjectIdentifier(d)] = it
            it.observation = d.progress.observe(\.fractionCompleted) { p, _ in DispatchQueue.main.async { it.received = p.completedUnitCount; it.total = max(p.totalUnitCount, it.total) } }
        }
    }
    func remove(_ it: DownloadItem) { items.removeAll { $0.id == it.id }; save() }
    func clear() { items.removeAll { $0.state != "progressing" }; save() }

    static let risky: Set<String> = ["app", "pkg", "dmg", "command", "sh", "terminal", "workflow", "scpt", "jar", "mpkg", "tool", "action", "osax"]
    func open(_ it: DownloadItem, window: NSWindow?) {
        let url = URL(fileURLWithPath: it.path)
        if Self.risky.contains(url.pathExtension.lowercased()) {
            let a = NSAlert()
            a.messageText = T("Ouvrir « {0} » ?", it.name)
            a.informativeText = T("C’est un programme téléchargé depuis {0}. Ne l’ouvre que si tu as confiance en sa source.", URLs.hostOf(it.url))
            a.addButton(withTitle: T("Ouvrir")); a.addButton(withTitle: T("Annuler"))
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - Permissions (permissions.json : « origine|permission » → oui / non)
final class Permissions {
    static let shared = Permissions()
    private(set) var map: [String: Bool]
    private init() { map = JSONFile.readAny("permissions.json") as? [String: Bool] ?? [:] }
    func save() { JSONFile.writeAny(map, "permissions.json") }

    static func originString(_ o: WKSecurityOrigin) -> String {
        o.port > 0 && !(o.port == 443 && o.protocol == "https") ? "\(o.protocol)://\(o.host):\(o.port)" : "\(o.protocol)://\(o.host)"
    }
    func get(_ origin: String, _ kind: String) -> Bool? { map["\(origin)|\(kind)"] }
    func set(_ origin: String, _ kind: String, _ v: Bool?) { map["\(origin)|\(kind)"] = v; save() }
    func forSite(_ host: String) -> [(kind: String, allowed: Bool)] {
        map.compactMap { k, v in
            let p = k.split(separator: "|", maxSplits: 1).map(String.init)
            guard p.count == 2, URLComponents(string: p[0])?.host == host else { return nil }
            return (p[1], v)
        }.sorted { $0.kind < $1.kind }
    }
    static func label(_ kind: String) -> String {
        switch kind {
        case "camera": return T("Caméra")
        case "microphone": return T("Micro")
        case "camera+microphone": return T("Caméra et micro")
        case "geolocation": return T("Position")
        case "notifications": return T("Notifications")
        default: return kind
        }
    }

    func ask(origin o: WKSecurityOrigin, kind: String, window: NSWindow?, _ done: @escaping (Bool) -> Void) {
        let origin = Self.originString(o)
        // jamais pour un site en http
        guard o.protocol == "https" || WebEngine.isLocal(o.host) else { return done(false) }
        if let v = get(origin, kind) { return done(v) }
        let a = NSAlert()
        a.messageText = T("{0} veut utiliser : {1}", o.host, Self.label(kind).lowercased())
        a.informativeText = T("Tu pourras changer ce choix dans le centre de contrôle du site (le cadenas à côté de l’adresse).")
        a.addButton(withTitle: T("Autoriser")); a.addButton(withTitle: T("Refuser"))
        a.showsSuppressionButton = true
        a.suppressionButton?.title = T("Se souvenir pour ce site")
        a.suppressionButton?.state = .on
        let finish: (NSApplication.ModalResponse) -> Void = { r in
            let ok = r == .alertFirstButtonReturn
            if a.suppressionButton?.state == .on { self.set(origin, kind, ok) }
            done(ok)
        }
        if let window { a.beginSheetModal(for: window, completionHandler: finish) } else { finish(a.runModal()) }
    }
}

// MARK: - Listes anti-hameçonnage / malware (phishing-filter, URLhaus), mises à jour tous les 2 jours
final class Security {
    static let shared = Security()
    private var bad = Set<String>()
    private let sources = [
        "https://malware-filter.gitlab.io/malware-filter/phishing-filter-domains.txt",
        "https://malware-filter.gitlab.io/malware-filter/urlhaus-filter-domains.txt",
    ]
    private init() {
        if let d = try? String(contentsOf: Paths.file("security-domains.txt"), encoding: .utf8) { load(d) }
    }
    private func load(_ text: String) {
        var s = Set<String>()
        for l in text.split(whereSeparator: \.isNewline) where !l.hasPrefix("#") && !l.isEmpty { s.insert(l.trimmingCharacters(in: .whitespaces).lowercased()) }
        bad = s
    }
    func isBad(host: String) -> Bool {
        var h = host.lowercased()
        while true {
            if bad.contains(h) { return true }
            guard let i = h.firstIndex(of: ".") else { return false }
            h = String(h[h.index(after: i)...])
            if !h.contains(".") { return false }
        }
    }
    func refreshIfNeeded() {
        let f = Paths.file("security-domains.txt")
        let age = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { Date().timeIntervalSince($0) } ?? .infinity
        guard age > 2 * 86400 else { return }
        Task.detached {
            var all = ""
            for s in self.sources {
                if let u = URL(string: s), let (d, r) = try? await URLSession.shared.data(from: u), (r as? HTTPURLResponse)?.statusCode == 200,
                   let t = String(data: d, encoding: .utf8) { all += t + "\n" }
            }
            guard all.count > 1000 else { return }
            try? all.write(to: f, atomically: true, encoding: .utf8)
            await MainActor.run { self.load(all) }
        }
    }
}

// MARK: - Icônes des sites
final class Favicons {
    static let shared = Favicons()
    private let cache = NSCache<NSString, NSImage>()
    private var inflight: [String: [(NSImage?) -> Void]] = [:]

    func image(for urlString: String, _ done: @escaping (NSImage?) -> Void) {
        guard !urlString.isEmpty, let u = URL(string: urlString) else { return done(nil) }
        if let i = cache.object(forKey: urlString as NSString) { return done(i) }
        if inflight[urlString] != nil { inflight[urlString]!.append(done); return }
        inflight[urlString] = [done]
        var req = URLRequest(url: u)
        req.cachePolicy = .returnCacheDataElseLoad
        URLSession.shared.dataTask(with: req) { data, _, _ in
            let img = data.flatMap { NSImage(data: $0) }
            DispatchQueue.main.async {
                if let img { self.cache.setObject(img, forKey: urlString as NSString) }
                let cbs = self.inflight.removeValue(forKey: urlString) ?? []
                cbs.forEach { $0(img) }
            }
        }.resume()
    }

    /// Lit l'icône déclarée par la page (sinon /favicon.ico).
    func fetch(for v: WKWebView, done: @escaping (String?, NSImage?) -> Void) {
        let js = """
        (() => { const l = [...document.querySelectorAll('link[rel~="icon"],link[rel="shortcut icon"],link[rel="apple-touch-icon"]')];
          const score = (x) => { const s = parseInt((x.sizes && x.sizes.value || '').split('x')[0]) || (x.rel.includes('apple') ? 180 : 16); return Math.abs(64 - s) + (x.href.endsWith('.svg') ? 100 : 0); };
          l.sort((a, b) => score(a) - score(b)); return l.length ? l[0].href : ''; })()
        """
        v.evaluateJavaScript(js) { r, _ in
            var link = (r as? String) ?? ""
            if link.isEmpty || !link.hasPrefix("http"), let u = v.url, let s = u.scheme, let h = u.host, s.hasPrefix("http") { link = "\(s)://\(h)/favicon.ico" }
            guard !link.isEmpty else { return done(nil, nil) }
            self.image(for: link) { img in
                if img == nil, let u = v.url {
                    let g = URLs.faviconFor(u.absoluteString)
                    self.image(for: g) { done(g, $0) }
                } else { done(link, img) }
            }
        }
    }
}
