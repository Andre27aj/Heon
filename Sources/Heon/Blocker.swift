// Héon — bloqueur de pubs, traqueurs et bandeaux de cookies, dans le moteur (WKContentRuleList).
// Les listes cochées (Réglages › Addons et sécurité › Listes) sont téléchargées depuis leurs sources
// officielles, converties (HeonCore/FilterConverter) puis compilées par WebKit. Mises à jour tous les 3 jours.
import AppKit
import WebKit
import CryptoKit
import IOKit.ps
import Observation
import HeonCore

@Observable
final class Blocker {
    static let shared = Blocker()
    var compiled: [WKContentRuleList] = []
    var status: [String: String] = [:]  // id de liste -> « 54 213 règles » ou erreur
    var busy = false
    @ObservationIgnored private let store = WKContentRuleListStore.default()!

    var selected: [String] {
        Store.shared.state.settings.blockerLists ?? BlockLists.defaults(lang: I18n.lang)
    }
    var enabled: Bool { Store.shared.addons.on("adblock") }

    private var cacheDir: URL { Paths.file("blocklists") }
    /// dernière mise à jour des listes : quand, combien recompilées, durée (s)
    private(set) var lastRefresh: (at: Date, compiled: Int, seconds: Double)?

    /// Au démarrage : listes déjà compilées (instantané), puis mise à jour en arrière-plan si besoin.
    func start() {
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        loadCompiled { [weak self] in self?.refresh(force: false) }
        // fichiers temporaires laissés par des compilations interrompues
        if let id = Bundle.main.bundleIdentifier, let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first {
            let dir = lib.appendingPathComponent("WebKit/\(id)/ContentRuleLists")
            Task.detached(priority: .background) {
                let n = RuleListLeftovers.clean(dir)
                if n > 0 { Log.w("bloqueur : \(n) fichier(s) temporaire(s) supprimé(s)") }
            }
        }
    }

    private func identifier(_ id: String) -> String { "heon-\(id)" }

    private func loadCompiled(_ done: @escaping () -> Void) {
        let ids = selected
        var lists: [WKContentRuleList] = []
        let g = DispatchGroup()
        for id in ids {
            g.enter()
            store.lookUpContentRuleList(forIdentifier: identifier(id)) { l, _ in
                if let l { lists.append(l) }
                g.leave()
            }
        }
        g.notify(queue: .main) {
            self.compiled = lists
            self.reapply()
            done()
        }
    }

    /// Télécharge et compile les listes cochées (toutes si force, sinon celles de plus de 3 jours).
    func refresh(force: Bool) {
        guard !busy else { return }
        busy = true
        let wanted = BlockLists.all.filter { selected.contains($0.id) }
        let started = Date()
        Task.detached(priority: .utility) {
            var compiledN = 0
            for l in wanted {
                let file = self.cacheDir.appendingPathComponent("\(l.id).txt")
                let age = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { Date().timeIntervalSince($0) } ?? .infinity
                let have = await self.hasCompiled(l.id)
                if !force && age < 3 * 86400 && have { continue }
                // sur batterie : la recompilation (≈ 1 min à pleine charge) attend le secteur, tant que la liste a moins de 7 jours
                if !force && have && age < 7 * 86400 && Self.onBattery() { continue }
                var text: String? = nil
                if let u = URL(string: l.url), let (d, r) = try? await URLSession.shared.data(from: u), (r as? HTTPURLResponse)?.statusCode == 200 {
                    text = String(data: d, encoding: .utf8)
                    if let text { try? text.write(to: file, atomically: true, encoding: .utf8) }
                }
                if text == nil { text = try? String(contentsOf: file, encoding: .utf8) }
                guard let text else {
                    await MainActor.run { self.status[l.id] = T("téléchargement impossible") }
                    continue
                }
                // liste inchangée depuis la dernière compilation : rien à refaire (la date du fichier repart pour 3 jours)
                let hashFile = self.cacheDir.appendingPathComponent("\(l.id).sha256")
                let hash = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
                if !force, have, (try? String(contentsOf: hashFile, encoding: .utf8)) == hash {
                    try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
                    continue
                }
                let res = FilterConverter.convert(text)
                let ok = await self.compile(id: l.id, json: res.json)
                compiledN += 1
                if ok { try? hash.write(to: hashFile, atomically: true, encoding: .utf8) }
                await MainActor.run { self.status[l.id] = ok ? T("{0} règles", res.rules.formatted()) : T("erreur de compilation") }
            }
            let n = compiledN
            await MainActor.run {
                self.busy = false
                self.lastRefresh = (Date(), n, Date().timeIntervalSince(started))
                Log.w("bloqueur : \(n) liste(s) recompilée(s) en \(Int(Date().timeIntervalSince(started))) s")
                self.loadCompiled {}
            }
        }
    }

    /// Mac sur batterie (pas de batterie = secteur).
    nonisolated static func onBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let t = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return false }
        return t == kIOPSBatteryPowerValue
    }

    private func hasCompiled(_ id: String) async -> Bool {
        await withCheckedContinuation { c in
            DispatchQueue.main.async { self.store.lookUpContentRuleList(forIdentifier: self.identifier(id)) { l, _ in c.resume(returning: l != nil) } }
        }
    }

    private func compile(id: String, json: String) async -> Bool {
        let first = await compileRaw(identifier(id), json)
        if first { return true }
        // une règle refusée par WebKit fait échouer toute la liste : on réessaie sans le masquage d'éléments
        guard let arr = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] else { return false }
        let network = arr.filter { (($0["action"] as? [String: Any])?["type"] as? String) != "css-display-none" }
        return await compileRaw(identifier(id), jsonString(network))
    }
    private func compileRaw(_ ident: String, _ json: String) async -> Bool {
        await withCheckedContinuation { c in
            DispatchQueue.main.async {
                self.store.compileContentRuleList(forIdentifier: ident, encodedContentRuleList: json) { l, e in
                    if let e { Log.w("bloqueur \(ident) : \(e.localizedDescription)") }
                    c.resume(returning: l != nil)
                }
            }
        }
    }

    /// Sites où le bloqueur est toujours coupé. TikTok : les listes bloquent des requêtes de sa page de connexion (ttwid/check…).
    static let builtinOff = ["tiktok.com"]

    /// Applique les listes à un onglet, ou les retire si le bloqueur est coupé sur le site affiché. Une règle d'exception
    /// à part ne marche pas : dans WebKit, « ignore-previous-rules » n'agit que sur sa propre liste.
    func apply(to ucc: WKUserContentController, host: String = "") {
        ucc.removeAllContentRuleLists()
        guard enabled, !isOff(host) else { return }
        compiled.forEach { ucc.add($0) }
    }
    /// Avant chaque navigation principale : listes remises ou retirées si on change de type de site.
    func sync(_ v: HeonWebView, host: String) {
        let off = isOff(host)
        guard v.blockerOff != off else { return }
        v.blockerOff = off
        apply(to: v.configuration.userContentController, host: host)
    }
    func reapply(_ v: HeonWebView) {
        let host = v.url?.host ?? ""
        v.blockerOff = isOff(host)
        apply(to: v.configuration.userContentController, host: host)
    }
    func reapply() { for v in WebEngine.shared.views.values { reapply(v) } }
    private func isOff(_ host: String) -> Bool { isAllowed(host) || Self.builtinOff.contains { URLs.hostMatches(host, $0) } }

    func toggleSite(_ host: String) {
        var a = Store.shared.addons.adblockAllow
        if let i = a.firstIndex(of: host) { a.remove(at: i) } else { a.append(host) }
        Store.shared.addons.adblockAllow = a
        Store.shared.addons.save()
        reapply()
    }
    func isAllowed(_ host: String) -> Bool { Store.shared.addons.adblockAllow.contains { URLs.hostMatches(host, $0) } }

    func setLists(_ ids: [String]) {
        Store.shared.mutate { $0.settings.blockerLists = ids }
        loadCompiled { self.refresh(force: false) }
    }
}
