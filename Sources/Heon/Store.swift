// Héon — le store : un seul état (BrowserState), modifié par des actions nommées, enregistré sur le disque.
// L'interface (SwiftUI) observe le store et se redessine ; les effets (pages web, fichiers) sont faits
// par les contrôleurs à partir des actions.
import AppKit
import Observation
import HeonCore

@Observable
final class Store {
    static let shared = Store()

    var state: BrowserState
    var history: [HistoryEntry]
    let rules: SiteRules
    /// Onglets fermés, pour ⇧⌘T (gardés d'un lancement à l'autre dans closed-tabs.json, sauf espaces privés).
    struct ClosedTab: Codable {
        var tab: Tab
        var zone: Zone
        var spaceId: String?
        var folderId: String?
        var index: Int
        var slept = false          // onglet épinglé / favori « fermé » = mis en veille : ⇧⌘T le réaffiche
        var isPrivate = false
    }
    @ObservationIgnored var closed: [ClosedTab] = JSONFile.read([ClosedTab].self, "closed-tabs.json") ?? []
    private func saveClosed() {
        if closed.count > 50 { closed.removeFirst(closed.count - 50) }
        JSONFile.write(closed.filter { !$0.isPrivate }, "closed-tabs.json")
    }
    private func closedEntry(_ id: String, slept: Bool) -> ClosedTab? {
        guard let t = state.tabs[id], let loc = state.locate(id) else { return nil }
        let priv = state.space(state.spaceOf(id))?.isPrivate ?? false
        return ClosedTab(tab: t, zone: loc.zone, spaceId: loc.spaceId, folderId: loc.folderId, index: loc.index, slept: slept, isPrivate: priv)
    }
    /// ⌘W sur un onglet épinglé ou favori : il reste dans la sidebar (en veille), ⇧⌘T le rouvre.
    func noteSlept(_ id: String) {
        guard let e = closedEntry(id, slept: true) else { return }
        closed.append(e)
        saveClosed()
    }
    @ObservationIgnored private let saveLater = Debouncer(0.6)
    @ObservationIgnored private let historyLater = Debouncer(3)
    @ObservationIgnored var onChange: [(BrowserState) -> Void] = []
    /// Addons et réglages des pages (addons.json).
    var addons: AddonsConfig

    private init() {
        Paths.ensure()
        rules = SiteRules.load(Paths.resource("site-rules.json").flatMap { try? Data(contentsOf: $0) })
        state = BrowserState.migrate(JSONFile.read(BrowserState.self, "state.json"))
        history = JSONFile.read([HistoryEntry].self, "history.json") ?? []
        addons = AddonsConfig.load()
    }

    // ---------- enregistrement ----------
    func mutate(_ f: (inout BrowserState) -> Void) {
        f(&state)
        state.modifiedAt = nowMs()
        saveLater.call { [weak self] in self?.save() }
        for c in onChange { c(state) }
    }
    /// Modification qui ne doit pas déclencher de synchro (titre de page, dernier usage…).
    func touch(_ f: (inout BrowserState) -> Void) {
        f(&state)
        saveLater.call { [weak self] in self?.save() }
    }
    func save() { JSONFile.write(state.persistable(), "state.json") }
    func saveHistory() { JSONFile.write(history, "history.json") }
    func flush() { saveLater.flush(); historyLater.flush(); save(); saveHistory(); addons.save() }

    // ---------- lecture ----------
    func tab(_ id: String?) -> Tab? { id.flatMap { state.tabs[$0] } }
    func space(_ id: String?) -> Space? { state.space(id) }
    var settings: HeonCore.Settings { state.settings }

    /// Titre affiché dans la sidebar : renommé, sinon titre propre (site-rules), sinon titre de la page.
    func label(_ id: String) -> String {
        guard let t = state.tabs[id] else { return "" }
        if let c = t.customTitle, !c.isEmpty { return c }
        if let a = MainActor.assumeIsolated({ AITitles.title(for: t.url, pageTitle: t.title) }) { return a }
        if t.title.isEmpty { return URLs.hostOf(t.url).nilIfEmpty ?? T("Nouvel onglet") }
        return rules.tidyTitle(url: t.url, title: t.title)
    }

    // ---------- onglets ----------
    /// Crée un onglet du jour dans l'espace (après `after` si donné). Ne l'affiche pas.
    @discardableResult
    func createTab(url: String, title: String = "", spaceId: String?, after: String? = nil) -> String {
        let t = Tab(url: url, title: title)
        mutate { s in
            s.tabs[t.id] = t
            let sid = spaceId.flatMap { s.space($0) != nil ? $0 : nil } ?? s.activeSpaceId
            guard let si = s.spaceIndex(sid) else { return }
            if let after, let i = s.spaces[si].today.firstIndex(of: after) { s.spaces[si].today.insert(t.id, at: i + 1) }
            else { s.spaces[si].today.insert(t.id, at: 0) }
        }
        return t.id
    }

    func close(_ id: String) {
        guard let e = closedEntry(id, slept: false) else { return }
        closed.append(e)
        saveClosed()
        mutate { $0.removeTab(id) }
    }

    /// ⇧⌘T : rouvre le dernier onglet fermé à sa place (même après un redémarrage). Un épinglé mis en
    /// veille est réaffiché. S'il n'y a plus rien, rouvre le dernier onglet archivé.
    func reopen() -> String? {
        while let e = closed.popLast() {
            saveClosed()
            if e.slept {
                if state.tabs[e.tab.id] != nil { return e.tab.id }
                continue
            }
            if state.tabs[e.tab.id] != nil { continue } // déjà rouvert autrement
            var tab = e.tab
            tab.lastActive = nowMs()
            mutate { s in
                s.tabs[tab.id] = tab
                let ok = s.moveTab(tab.id, to: Target(zone: e.zone, spaceId: e.spaceId, folderId: e.folderId, index: e.index))
                if !ok { s.spaces[s.spaceIndex(s.activeSpaceId) ?? 0].today.insert(tab.id, at: 0) }
            }
            return tab.id
        }
        guard let a = state.archive.first else { return nil }
        let id = createTab(url: a.url, title: a.title, spaceId: state.activeSpaceId)
        mutate { $0.archive.removeFirst() }
        return id
    }

    func update(_ id: String, _ f: (inout Tab) -> Void) {
        guard state.tabs[id] != nil else { return }
        touch { s in f(&s.tabs[id]!) }
    }

    func togglePin(_ id: String) {
        guard let loc = state.locate(id) else { return }
        mutate { s in
            if loc.zone == .today { s.moveTab(id, to: Target(zone: .pinned, spaceId: loc.spaceId, index: nil)) }
            else { s.moveTab(id, to: Target(zone: .today, spaceId: loc.spaceId ?? s.activeSpaceId, index: 0)) }
        }
    }

    /// Archive un onglet du jour (garde l'URL dans l'archive).
    func archive(_ id: String) {
        guard let t = state.tabs[id] else { return }
        let spaceName = state.space(state.spaceOf(id))?.name ?? ""
        mutate { s in
            if !t.url.hasPrefix("about:") {
                s.archive.insert(ArchiveEntry(url: t.url, title: t.title, favicon: t.favicon, space: spaceName), at: 0)
                if s.archive.count > 2000 { s.archive.removeLast(s.archive.count - 2000) }
            }
            s.removeTab(id)
        }
    }

    // ---------- espaces ----------
    @discardableResult
    func createSpace(name: String, emoji: String, color: String, isPrivate: Bool = false) -> String {
        var sp = Space(name: name, emoji: emoji, color: color)
        sp.isPrivate = isPrivate
        mutate { $0.spaces.append(sp) }
        return sp.id
    }

    func updateSpace(_ id: String, _ f: (inout Space) -> Void) {
        mutate { s in if let i = s.spaceIndex(id) { f(&s.spaces[i]) } }
    }

    func deleteSpace(_ id: String) {
        guard state.spaces.count > 1 else { return }
        mutate { s in
            guard let i = s.spaceIndex(id) else { return }
            for t in s.spaceTabIds(id) { s.tabs[t] = nil }
            s.spaces.remove(at: i)
            s.activeTabBySpace[id] = nil
            if s.activeSpaceId == id { s.activeSpaceId = s.spaces[max(0, i - 1)].id }
        }
    }

    // ---------- historique ----------
    func visit(url: String, title: String, favicon: String, privateMode: Bool) {
        guard !privateMode, url.hasPrefix("http") else { return }
        if let i = history.firstIndex(where: { $0.url == url }) {
            var e = history.remove(at: i)
            e.visits += 1; e.last = nowMs()
            if !title.isEmpty { e.title = title }
            if !favicon.isEmpty { e.favicon = favicon }
            history.insert(e, at: 0)
        } else {
            history.insert(HistoryEntry(url: url, title: title, favicon: favicon), at: 0)
            if history.count > 6000 { history.removeLast(history.count - 6000) }
        }
        historyLater.call { [weak self] in self?.saveHistory() }
    }
    func retitle(url: String, title: String) {
        guard !title.isEmpty, let i = history.firstIndex(where: { $0.url == url }), history[i].title != title else { return }
        history[i].title = title
        historyLater.call { [weak self] in self?.saveHistory() }
    }
    func clearHistory(since: Millis) {
        history.removeAll { $0.last >= since }
        mutate { s in s.archive.removeAll { $0.archivedAt >= since } }
        saveHistory()
    }

    // ---------- zoom par site ----------
    func zoomLevel(for url: String) -> Double { state.settings.siteZoom[URLs.hostOf(url)] ?? 0 }
    func setZoom(_ level: Double, for url: String) {
        let h = URLs.hostOf(url)
        guard !h.isEmpty else { return }
        mutate { s in s.settings.siteZoom[h] = abs(level) < 0.01 ? nil : max(-3, min(4.5, level)) }
    }
}

/// addons.json (même format qu'avant) : interrupteurs, vitesses, Boosts, mode sombre par site…
struct AddonsConfig: Equatable {
    var enabled: [String: Bool]
    var speeds: [String: Double]
    var adblockAllow: [String]
    var boosts: [String: [String: Any]]
    var darkAll: Bool
    var darkSites: [String: Bool]
    var raw: [String: Any]

    /// Addons toujours inclus (avec interrupteur). Les modules du catalogue (Catalog.all) sont allumés par leur état, pas ici.
    static let defaults: [String: Bool] = [
        "adblock": true, "videoSpeed": true, "ytAddons": true, "ytIntro": true, "pdfReader": true, "autoPip": true, "pipButton": true, "popupGuard": true,
        "httpsOnly": true, "cleanLinks": true, "phishing": true,
    ]

    static func load() -> AddonsConfig {
        var j = JSONFile.readAny("addons.json") as? [String: Any] ?? [:]
        let fresh = j.isEmpty
        var migrated = AddonsMigration.languageTool(&j)
        // catalogue : la première fois, ce qui était allumé reste actif (Voiranime+ seulement si le site est dans l'historique)
        if Catalog.migrate(&j, fresh: fresh, visited: { part in
            (JSONFile.read([HistoryEntry].self, "history.json") ?? []).contains { URLs.hostOf($0.url).contains(part) }
        }) { migrated = true }
        var en = defaults
        for (k, v) in j["enabled"] as? [String: Bool] ?? [:] { en[k] = v }
        Catalog.applyStates(j, to: &en)
        let dark = j["dark"] as? [String: Any] ?? [:]
        return AddonsConfig(enabled: en, speeds: j["speeds"] as? [String: Double] ?? [:], adblockAllow: j["adblockAllow"] as? [String] ?? [],
                            boosts: j["boosts"] as? [String: [String: Any]] ?? [:], darkAll: dark["all"] as? Bool ?? false,
                            darkSites: dark["sites"] as? [String: Bool] ?? [:], raw: j).savedIf(migrated)
    }
    private func savedIf(_ yes: Bool) -> AddonsConfig { if yes { save() }; return self }
    /// État d'un module du catalogue (disponible / actif / en pause).
    func state(_ id: String) -> ModuleState { Catalog.states(raw)[id] ?? .available }
    /// Change l'état d'un module du catalogue ; les pages suivent `enabled` (actif seulement).
    mutating func setState(_ id: String, _ st: ModuleState) {
        var m = raw[Catalog.modulesKey] as? [String: String] ?? [:]
        m[id] = st == .available ? nil : st.rawValue
        raw[Catalog.modulesKey] = m
        enabled[id] = st == .active
    }
    /// Consentement LanguageTool (voir AddonsMigration) : "yes", "off" ou "notice" (à prévenir une fois).
    var languageToolConsent: String {
        get { raw[AddonsMigration.consentKey] as? String ?? "off" }
        set { raw[AddonsMigration.consentKey] = newValue }
    }
    func save() {
        var j = raw
        j["enabled"] = enabled; j["speeds"] = speeds; j["adblockAllow"] = adblockAllow; j["boosts"] = boosts
        j["dark"] = ["all": darkAll, "sites": darkSites]
        JSONFile.writeAny(j, "addons.json")
    }
    func on(_ k: String) -> Bool { enabled[k] ?? false }
    /// Caméra choisie dans les réglages (nom affiché par macOS) ; vide = celle que le site choisit.
    var camera: String {
        get { raw["camera"] as? String ?? "" }
        set { raw["camera"] = newValue.isEmpty ? nil : newValue }
    }
    /// Sites où Héon se présente comme Chrome (sites « Chrome seulement » qui refusent Safari).
    var chromeUA: [String] {
        get { raw["chromeUA"] as? [String] ?? [] }
        set { raw["chromeUA"] = newValue }
    }
    func wantsChrome(_ host: String) -> Bool { chromeUA.contains { URLs.hostMatches(host, $0) } }
    /// Son par site : volume (1 = 100 %, jusqu'à 4), voix plus claire, basses.
    var audio: [String: [String: Any]] {
        get { raw["audio"] as? [String: [String: Any]] ?? [:] }
        set { raw["audio"] = newValue }
    }
    func audio(for host: String) -> (gain: Double, voice: Bool, bass: Bool) {
        var best: (String, [String: Any])? = nil
        for (k, a) in audio where URLs.hostMatches(host, k) && (best == nil || k.count > best!.0.count) { best = (k, a) }
        let a = best?.1 ?? [:]
        return (a["gain"] as? Double ?? 1, a["voice"] as? Bool ?? false, a["bass"] as? Bool ?? false)
    }
    mutating func setAudio(_ host: String, gain: Double, voice: Bool, bass: Bool) {
        audio[host] = abs(gain - 1) < 0.01 && !voice && !bass ? nil : ["gain": gain, "voice": voice, "bass": bass]
    }

    static func == (a: AddonsConfig, b: AddonsConfig) -> Bool {
        a.enabled == b.enabled && a.speeds == b.speeds && a.adblockAllow == b.adblockAllow && a.darkAll == b.darkAll && a.darkSites == b.darkSites
            && NSDictionary(dictionary: a.boosts).isEqual(to: b.boosts)
    }

    /// Ce que reçoivent les pages (window.__HEON) : pas tout, juste ce qui sert.
    func pagePayload() -> [String: Any] {
        ["enabled": enabled, "speeds": speeds, "boosts": boosts, "dark": ["all": darkAll, "sites": darkSites], "lang": I18n.lang, "hidden": hiddenSelectors, "ai": AI.shared.available, "siteFont": Store.shared.state.settings.ui.siteFont, "audio": audio, "duck": DuckAlias.shared.connected, "selftest": ProcessInfo.processInfo.environment["HEON_SELFTEST"] != nil]
    }

    func boost(for host: String) -> [String: Any]? {
        var best: (String, [String: Any])? = nil
        for (k, b) in boosts where URLs.hostMatches(host, k) && (best == nil || k.count > best!.0.count) { best = (k, b) }
        return best?.1
    }
    func dark(for host: String) -> Bool {
        var best: (String, Bool)? = nil
        for (k, v) in darkSites where URLs.hostMatches(host, k) && (best == nil || k.count > best!.0.count) { best = (k, v) }
        return best?.1 ?? darkAll
    }
}
