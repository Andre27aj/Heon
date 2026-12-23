// Héon — connexion à Claude Desktop (MCP). Claude Desktop lance « heon mcp » (stdio) ; heon mcp parle à l'app par un
// socket Unix local. Règles :
// - coupé par défaut ; coupé = aucun socket ; activé = <données>/mcp.sock, droits 0600, aucun port réseau ;
// - on vérifie qui se connecte : même utilisateur, et le programme est bien « heon » (même binaire que celui de Héon,
//   ou signé par la même équipe) ;
// - outils limités : onglets (jamais les privés), ouvrir une adresse web, lire une page (accord par site la première
//   fois), extensions perso (toujours en pause, jamais activées par Claude). Jamais : mots de passe, cartes, adresses,
//   cookies, exécution de JS libre ;
// - le texte des pages est marqué « contenu non fiable ».
// Pas de connexion à un compte Claude.ai : c'est Claude Desktop qui appelle Héon, pas l'inverse.
import AppKit
import SwiftUI
import Security
import HeonCore

@MainActor
final class ClaudeDesktop {
    static let shared = ClaudeDesktop()
    static let key = "claudeDesktop"

    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private(set) var lastUse: Date?
    private(set) var lastRefusal: String?
    var onChange: [() -> Void] = []
    /// Auto-test : réponse automatique aux demandes d'accord (nil = demander vraiment).
    var autoConsent: Bool?

    var socketURL: URL { Paths.file("mcp.sock") }
    var listening: Bool { fd >= 0 }

    // ---------- réglages (addons.json › claudeDesktop) ----------
    private var conf: [String: Any] {
        get { Store.shared.addons.raw[Self.key] as? [String: Any] ?? [:] }
        set { Store.shared.addons.raw[Self.key] = newValue; Store.shared.addons.save() }
    }
    var enabled: Bool { conf["enabled"] as? Bool ?? false }
    var readSites: [String] { (conf["readSites"] as? [String] ?? []).sorted() }
    func setEnabled(_ on: Bool) {
        var c = conf; c["enabled"] = on; conf = c
        on ? start() : stop()
        onChange.forEach { $0() }
    }
    func forget(site: String) {
        var c = conf; c["readSites"] = (c["readSites"] as? [String] ?? []).filter { $0 != site }; conf = c
        onChange.forEach { $0() }
    }
    private func allow(site: String) {
        var c = conf; var s = Set(c["readSites"] as? [String] ?? []); s.insert(site); c["readSites"] = Array(s); conf = c
    }

    // ---------- socket ----------
    func startIfEnabled() { if enabled { start() } }

    func start() {
        guard fd < 0 else { return }
        let path = socketURL.path
        unlink(path)
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { return }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { close(s); Log.w("mcp : chemin trop long"); return }
        withUnsafeMutableBytes(of: &addr.sun_path) { p in for (i, b) in bytes.enumerated() { p[i] = b }; p[bytes.count] = 0 }
        let old = umask(0o177)   // créé directement en 0600
        let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        umask(old)
        guard ok == 0, chmod(path, 0o600) == 0, listen(s, 8) == 0 else { close(s); unlink(path); Log.w("mcp : socket impossible"); return }
        fd = s
        let src = DispatchSource.makeReadSource(fileDescriptor: s, queue: .global(qos: .userInitiated))
        src.setEventHandler { [weak self] in
            let c = accept(s, nil, nil)
            guard c >= 0 else { return }
            // vérification du programme et lecture hors du fil principal (un client lent ne fige pas l'interface)
            DispatchQueue.global(qos: .userInitiated).async {
                let (ok, why) = Self.peerIsHeon(c)
                let req = ok ? Self.readRequest(c) : nil
                Task { @MainActor in self?.serve(c, ok: ok, why: why, req: req) }
            }
        }
        src.resume()
        source = src
    }

    func stop() {
        source?.cancel(); source = nil
        if fd >= 0 { close(fd); fd = -1 }
        unlink(socketURL.path)
    }

    // ---------- qui se connecte ? ----------
    /// Même utilisateur, et le programme est « heon » : même binaire (cdhash) que celui de Héon, ou même équipe de signature.
    nonisolated static func peerIsHeon(_ c: Int32) -> (Bool, String) {
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(c, &uid, &gid) == 0, uid == getuid() else { return (false, "autre utilisateur") }
        var token = audit_token_t()
        var len = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(c, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &len) == 0 else { return (false, "jeton du programme illisible") }
        let tokenData = withUnsafeBytes(of: &token) { Data($0) }
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: tokenData] as CFDictionary, [], &code) == errSecSuccess, let code,
              SecCodeCheckValidity(code, [], nil) == errSecSuccess else { return (false, "signature du programme invalide") }
        var st: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &st) == errSecSuccess, let st else { return (false, "programme illisible") }
        let peer = info(st)
        guard let bundled = Bundle.main.url(forResource: "heon", withExtension: nil) else { return (false, "heon absent de Héon") }
        var mine: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundled as CFURL, [], &mine) == errSecSuccess, let mine else { return (false, "heon de Héon illisible") }
        let ref = info(mine)
        // exactement le même binaire que celui livré avec Héon
        if let a = peer.cdhash, a == ref.cdhash { return (true, "") }
        // ou un autre « heon » signé par la même équipe (ex. extension installée avant une mise à jour de Héon)
        if peer.id == "heon", let t = peer.team, t == ref.team { return (true, "") }
        return (false, peer.id?.hasPrefix("heon") == true ? "version de heon différente : réinstalle l’extension depuis Héon" : "ce n’est pas heon (\(peer.id ?? "?"))")
    }
    nonisolated private static func info(_ c: SecStaticCode) -> (id: String?, cdhash: Data?, team: String?) {
        var dict: CFDictionary?
        guard SecCodeCopySigningInformation(c, SecCSFlags(rawValue: kSecCSSigningInformation), &dict) == errSecSuccess, let d = dict as? [String: Any] else { return (nil, nil, nil) }
        return (d[kSecCodeInfoIdentifier as String] as? String, d[kSecCodeInfoUnique as String] as? Data, d[kSecCodeInfoTeamIdentifier as String] as? String)
    }

    // ---------- une demande ----------
    nonisolated private static func readRequest(_ c: Int32) -> [String: Any]? {
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var buf = Data(), chunk = [UInt8](repeating: 0, count: 65536)
        while buf.last != 0x0A && buf.count < 2_000_000 {
            let n = recv(c, &chunk, chunk.count, 0)
            if n <= 0 { break }
            buf.append(contentsOf: chunk[0..<n])
        }
        return (try? JSONSerialization.jsonObject(with: buf)) as? [String: Any]
    }

    private func serve(_ c: Int32, ok: Bool, why: String, req: [String: Any]?) {
        guard ok else { lastRefusal = why; Log.w("mcp : connexion refusée (\(why))"); close(c); onChange.forEach { $0() }; return }
        guard let req, let tool = req["tool"] as? String else { return reply(c, false, "Demande illisible.") }
        let args = req["args"] as? [String: Any] ?? [:]
        lastUse = Date()
        Task { @MainActor in
            let (ok, text) = await self.run(tool, args)
            self.reply(c, ok, text)
            self.onChange.forEach { $0() }
        }
    }

    private func reply(_ c: Int32, _ ok: Bool, _ text: String) {
        var d = (try? JSONSerialization.data(withJSONObject: ["ok": ok, "text": text])) ?? Data("{}".utf8)
        d.append(0x0A)
        DispatchQueue.global().async {
            var off = 0
            while off < d.count {
                let n = d.withUnsafeBytes { send(c, $0.baseAddress! + off, d.count - off, 0) }
                if n <= 0 { break }
                off += n
            }
            close(c)
        }
    }

    /// Onglets visibles par Claude : favoris + espaces non privés. Jamais un onglet privé.
    func visibleTabs() -> [(tab: HeonCore.Tab, space: String)] {
        let st = Store.shared.state
        var out: [(HeonCore.Tab, String)] = [], seen = Set<String>()
        for id in st.favorites { if let t = st.tabs[id], seen.insert(id).inserted { out.append((t, T("Favoris"))) } }
        for sp in st.spaces where !sp.isPrivate {
            for id in tabIds(in: sp.pinned) + sp.today { if let t = st.tabs[id], seen.insert(id).inserted { out.append((t, sp.name)) } }
        }
        return out
    }

    func run(_ tool: String, _ a: [String: Any]) async -> (Bool, String) {
        guard enabled else { return (false, MCPProtocol.offMessage) }
        if let bad = MCPProtocol.check(tool, a) { return (false, bad) }
        let host = UserModuleHost.shared
        switch tool {
        case "list_tabs":
            let list = visibleTabs().map { ["id": $0.tab.id, "title": $0.tab.customTitle ?? $0.tab.title, "url": $0.tab.url, "space": $0.space] }
            return (true, jsonString(list))
        case "open_url":
            let s = (a["url"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            guard let u = URL(string: s), let sc = u.scheme?.lowercased(), sc == "http" || sc == "https", u.host != nil else {
                return (false, "Seules les adresses web (http, https) peuvent être ouvertes.")
            }
            let w = AppDelegate.shared.windows.first { !$0.model.lockedPrivate && !($0.space?.isPrivate ?? false) }
                ?? AppDelegate.shared.newWindow(spaceId: Store.shared.state.spaces.first { !$0.isPrivate }?.id ?? "")
            w.open(u.absoluteString)
            return (true, "Ouvert : \(u.absoluteString)")
        case "read_page":
            let id = a["tab_id"] as? String ?? ""
            guard let t = visibleTabs().first(where: { $0.tab.id == id })?.tab else { return (false, "Onglet introuvable (voir list_tabs).") }
            let h = URLs.hostOf(t.url)
            guard t.url.lowercased().hasPrefix("http"), !h.isEmpty else { return (false, "Seules les pages web peuvent être lues.") }
            if !readSites.contains(h) {
                guard consent(host: h) else { return (false, "L’utilisateur a refusé que Claude lise \(h).") }
                allow(site: h)
            }
            guard let v = WebEngine.shared.existing(id) else { return (false, "Cet onglet n’est pas chargé : demande à l’utilisateur de l’afficher, ou ouvre-le avec open_url.") }
            let text = (try? await v.evaluateJavaScript("(document.body ? document.body.innerText : '').slice(0, 60000)", in: nil, contentWorld: .defaultClient)) as? String ?? ""
            return (true, MCPProtocol.untrusted("Title: \(t.title)\n\n" + text, url: t.url))
        case "list_extensions":
            let list = host.mods.map { ["id": $0.id, "name": $0.manifest.name, "description": $0.manifest.description,
                                         "matches": $0.manifest.matches, "state": host.state($0.id) == .active ? "active" : "paused"] as [String: Any] }
            return (true, jsonString(list))
        case "get_extension":
            guard let m = host.module(a["id"] as? String ?? "") else { return (false, "Extension introuvable.") }
            return (true, jsonString(["id": m.id, "name": m.manifest.name, "description": m.manifest.description, "matches": m.manifest.matches,
                                      "runAt": m.manifest.runAt, "allFrames": m.manifest.allFrames, "css": m.css, "js": m.js,
                                      "state": host.state(m.id) == .active ? "active" : "paused"] as [String: Any]))
        case "create_extension", "update_extension":
            let id = (a["id"] as? String ?? "").lowercased()
            let exists = host.module(id) != nil
            if tool == "create_extension" && exists { return (false, "Une extension « \(id) » existe déjà : utilise update_extension.") }
            if tool == "update_extension" && !exists { return (false, "Extension « \(id) » introuvable : utilise create_extension.") }
            let m = UserModule(manifest: UserModuleManifest(id: id, name: a["name"] as? String ?? "", description: a["description"] as? String ?? "",
                                                            matches: a["matches"] as? [String] ?? [], runAt: a["runAt"] as? String ?? "document-end",
                                                            allFrames: a["allFrames"] as? Bool ?? false),
                               js: UserModules.invokeIfBareFunction(a["js"] as? String ?? ""), css: a["css"] as? String ?? "")
            do { try host.save(m) } catch let e as UserModuleError { return (false, e.description) } catch { return (false, error.localizedDescription) }
            AppDelegate.shared.main.model.show(T("Claude Desktop a écrit l’extension « {0} » : elle est en pause.", m.manifest.name), action: T("Voir"), seconds: 8) {
                Panels.show(.module(m.id))
            }
            return (true, "Saved \"\(m.id)\". It is PAUSED: the user must review its code and turn it on in Héon (Settings › Addons & Security › Custom extensions). You cannot turn it on.")
        case "get_extension_errors":
            let id = a["id"] as? String ?? ""
            guard host.module(id) != nil else { return (false, "Extension introuvable.") }
            let e = host.errors[id] ?? []
            return (true, e.isEmpty ? "No error reported (the extension may be paused, or has not run on a matching page yet)." : e.joined(separator: "\n---\n"))
        default: return (false, "Outil inconnu.")
        }
    }

    private func consent(host h: String) -> Bool {
        if let auto = autoConsent { return auto }
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = T("Claude Desktop veut lire une page de {0}", h)
        a.informativeText = T("Le texte de la page sera envoyé à Claude (Anthropic). Ton accord vaut pour ce site jusqu’à ce que tu le retires dans Réglages › IA › Claude Desktop.")
        a.addButton(withTitle: T("Autoriser {0}", h)); a.addButton(withTitle: T("Refuser"))
        return a.runModal() == .alertFirstButtonReturn
    }

    // ---------- installation dans Claude Desktop (.mcpb) ----------
    /// Construit le paquet (manifeste + le heon signé de Héon) et l'ouvre : Claude Desktop propose de l'installer.
    func install() {
        guard let heon = Bundle.main.url(forResource: "heon", withExtension: nil) else {
            AppDelegate.shared.main.model.show(T("heon est absent de cette copie de Héon."), seconds: 5); return
        }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("heon-mcpb-" + UUID().uuidString)
        let out = Paths.file("Heon.mcpb")
        do {
            try fm.createDirectory(at: dir.appendingPathComponent("bin"), withIntermediateDirectories: true)
            try fm.copyItem(at: heon, to: dir.appendingPathComponent("bin/heon"))
            let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
            let manifest: [String: Any] = [
                "manifest_version": "0.3", "name": "heon", "display_name": "Héon", "version": ver,
                "description": "Lets Claude see your Héon tabs, open pages, read a page (with your permission) and write custom extensions (always paused).",
                "author": ["name": "Héon"], "homepage": "https://github.com/Andre27aj/heon-versions",
                "server": ["type": "binary", "entry_point": "bin/heon",
                           "mcp_config": ["command": "${__dirname}/bin/heon", "args": ["mcp"], "env": ["HEON_MCP_SOCKET": socketURL.path]]],
                "tools": MCPProtocol.tools.map { ["name": $0["name"] ?? "", "description": $0["description"] ?? ""] },
                "compatibility": ["platforms": ["darwin"]],
            ]
            try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys])
                .write(to: dir.appendingPathComponent("manifest.json"))
            try? fm.removeItem(at: out)
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-c", "-k", "--norsrc", dir.path, out.path]
            try p.run(); p.waitUntilExit()
            try? fm.removeItem(at: dir)
            guard p.terminationStatus == 0 else { throw NSError(domain: "heon", code: 2) }
        } catch {
            AppDelegate.shared.main.model.show(T("Impossible de préparer l’extension pour Claude Desktop."), seconds: 5); return
        }
        if let claude = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") {
            NSWorkspace.shared.open([out], withApplicationAt: claude, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([out])
            AppDelegate.shared.main.model.show(T("Claude Desktop n’est pas installé. Le fichier Heon.mcpb est prêt : ouvre-le avec Claude Desktop."), seconds: 8)
        }
    }
}

// MARK: - Réglages › IA › Claude Desktop
struct ClaudeDesktopSection: View {
    @State private var tick = 0
    var body: some View {
        let cd = ClaudeDesktop.shared
        Section(title: "Claude Desktop", icon: "point.3.connected.trianglepath.dotted") {
            Text(T("Claude Desktop peut voir tes onglets, ouvrir une page, lire une page (avec ton accord, site par site) et écrire des extensions perso, qui arrivent toujours en pause. Il n’a jamais accès à tes mots de passe, cartes, adresses, cookies ni à tes onglets privés. Rien n’écoute tant que c’est coupé."))
                .font(.caption).foregroundStyle(.secondary)
            Toggle(T("Autoriser Claude Desktop à utiliser Héon"), isOn: Binding(get: { cd.enabled }, set: { cd.setEnabled($0); tick += 1 }))
            if cd.enabled {
                HStack {
                    Label(cd.listening ? T("Prêt") : T("Erreur : socket indisponible"), systemImage: cd.listening ? "checkmark.circle" : "exclamationmark.triangle")
                        .foregroundStyle(cd.listening ? Color.secondary : Color.orange)
                    if let d = cd.lastUse { Text(T("dernière demande : {0}", d.formatted(date: .omitted, time: .shortened))).font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Button(T("Connecter à Claude Desktop…")) { cd.install() }
                }
                if let r = cd.lastRefusal { Text(T("Connexion refusée : {0}", r)).font(.caption).foregroundStyle(.orange) }
                if !cd.readSites.isEmpty {
                    Text(T("Sites que Claude peut lire :")).font(.caption.weight(.semibold))
                    ForEach(cd.readSites, id: \.self) { s in
                        HStack { Text(s).font(.caption); Spacer(); Button(T("Retirer")) { cd.forget(site: s); tick += 1 }.controlSize(.small) }
                    }
                }
            }
        }
        .id(tick)
        .onAppear { cd.onChange.append { tick += 1 } }
    }
}
