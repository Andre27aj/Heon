// Héon — temps passé par site (avec limites quotidiennes) et adresses e-mail privées @duck.com.
import AppKit
import SwiftUI
import WebKit
import HeonCore

// MARK: - Temps d'écran
/// screen-time.json : {"days": {"2026-11-26": {"youtube.com": 3605}}, "limits": {"youtube.com": 60}, "snooze": {"youtube.com": 1764170000}}
/// secondes par site et par jour (35 jours gardés), limites en minutes par jour, report de la limite jusqu'à une date (s).
@MainActor
final class ScreenTime {
    static let shared = ScreenTime()
    private(set) var days: [String: [String: Double]] = [:]
    private(set) var limits: [String: Int] = [:]
    private var snoozed: [String: Double] = [:]
    private var timer: Timer?
    private var dirty = 0
    static let tick = 5.0

    private init() {
        let j = JSONFile.readAny("screen-time.json") as? [String: Any] ?? [:]
        days = j["days"] as? [String: [String: Double]] ?? [:]
        limits = j["limits"] as? [String: Int] ?? [:]
        snoozed = j["snooze"] as? [String: Double] ?? [:]
    }
    nonisolated static func day(_ d: Date = Date()) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }
    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.tick, repeats: true) { _ in MainActor.assumeIsolated { ScreenTime.shared.sample() } }
    }
    func save() {
        let keep = Set((0..<35).map { Self.day(Date().addingTimeInterval(Double(-$0) * 86400)) })
        days = days.filter { keep.contains($0.key) }
        JSONFile.writeAny(["days": days, "limits": limits, "snooze": snoozed], "screen-time.json")
    }

    /// Toutes les 5 s : le site affiché dans la fenêtre active compte, si Héon est au premier plan et que
    /// quelqu'un est là (souris/clavier depuis moins de 2 min, ou une vidéo qui joue).
    private func sample() {
        guard NSApp.isActive, let c = AppDelegate.shared.focused, c.window?.isKeyWindow == true,
              let id = c.model.activeId, let tab = Store.shared.tab(id), !(Store.shared.space(c.model.spaceId)?.isPrivate ?? false) else { return }
        let host = URLs.hostOf(tab.url)
        guard !host.isEmpty, tab.url.hasPrefix("http") else { return }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        guard idle < 120 || WebEngine.shared.runtime(id).playing else { return }
        add(host, Self.tick)
        enforce(host: host, tabId: id)
    }
    func add(_ host: String, _ s: Double) {
        days[Self.day(), default: [:]][host, default: 0] += s
        dirty += 1
        if dirty >= 12 { dirty = 0; save() }
    }

    func seconds(_ host: String, on day: String? = nil) -> Double {
        let day = day ?? Self.day()
        return (days[day] ?? [:]).filter { URLs.hostMatches($0.key, host) }.values.reduce(0, +)
    }
    func limit(for host: String) -> Int? { limits.first { URLs.hostMatches(host, $0.key) }?.value }
    func setLimit(_ host: String, minutes: Int?) {
        for k in limits.keys where URLs.hostMatches(host, k) { limits[k] = nil }
        limits[host] = minutes
        save()
    }
    /// Les 7 derniers jours (du plus ancien au plus récent) : total de chaque jour.
    func week() -> [(day: String, seconds: Double)] {
        (0..<7).reversed().map { i in let d = Self.day(Date().addingTimeInterval(Double(-i) * 86400)); return (d, (days[d] ?? [:]).values.reduce(0, +)) }
    }
    /// Sites des n derniers jours, du plus regardé au moins regardé.
    func topSites(days n: Int = 7) -> [(host: String, seconds: Double)] {
        var tot: [String: Double] = [:]
        for i in 0..<n { for (h, s) in days[Self.day(Date().addingTimeInterval(Double(-i) * 86400))] ?? [:] { tot[h, default: 0] += s } }
        return tot.map { ($0.key, $0.value) }.sorted { $0.1 > $1.1 }
    }

    // ---------- limites ----------
    func overLimit(_ host: String) -> Bool {
        guard let lim = limit(for: host) else { return false }
        return seconds(host) >= Double(lim * 60) && (snoozed[host] ?? 0) < Date().timeIntervalSince1970
    }
    private func enforce(host: String, tabId: String) {
        guard overLimit(host), let lim = limit(for: host), let v = WebEngine.shared.existing(tabId) else { return }
        showBlock(v, host: host, minutes: lim)
    }
    /// Écran « limite atteinte » par-dessus la page (monde isolé de Héon : le site ne peut ni le voir ni l'enlever).
    func showBlock(_ v: HeonWebView, host: String, minutes: Int) {
        let title = T("Limite atteinte sur {0}", host)
        let sub = T("Tu y as passé {0} aujourd’hui (limite : {1}).", Self.format(seconds(host)), Self.format(Double(minutes * 60)))
        let js = """
        (() => { if (document.getElementById('heon-limit')) return;
          document.querySelectorAll('video, audio').forEach(m => m.pause());
          const d = document.createElement('div'); d.id = 'heon-limit';
          const r = d.attachShadow({ mode: 'closed' });
          r.innerHTML = `<style>:host{all:initial}.w{position:fixed;inset:0;z-index:2147483647;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:14px;
            background:rgba(18,14,28,.95);color:#fff;font:15px -apple-system,sans-serif;text-align:center;-webkit-backdrop-filter:blur(14px)}
            h1{font-size:26px;margin:0}p{margin:0;opacity:.75}button{font:14px -apple-system,sans-serif;border:0;border-radius:10px;padding:9px 16px;margin:0 5px;cursor:pointer}
            .a{background:#8B7CF6;color:#fff}.b{background:rgba(255,255,255,.14);color:#fff}</style>
            <div class=w><div style="font-size:44px">⏳</div><h1></h1><p></p><div><button class=b id=m></button><button class=a id=c></button></div></div>`;
          r.querySelector('h1').textContent = \(jsonString(title)); r.querySelector('p').textContent = \(jsonString(sub));
          r.getElementById('m').textContent = \(jsonString(T("Encore 15 min"))); r.getElementById('c').textContent = \(jsonString(T("Fermer l’onglet")));
          const send = (ch) => window.webkit.messageHandlers.heon.postMessage({ ch, args: [\(jsonString(host))] });
          r.getElementById('m').onclick = () => { send('screentime:snooze'); d.remove(); };
          r.getElementById('c').onclick = () => send('screentime:close');
          document.documentElement.appendChild(d); })()
        """
        v.evaluateJavaScript(js, in: nil, in: WebEngine.shared.world) { _ in }
    }
    func snooze(_ host: String, minutes: Double = 15) {
        snoozed[host] = Date().timeIntervalSince1970 + minutes * 60
        save()
    }

    static func format(_ s: Double) -> String {
        let m = Int(s / 60)
        if m < 1 { return T("moins d’une minute") }
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(String(format: "%02d", m % 60))"
    }
}

/// Réglages › Temps d'écran : aujourd'hui, la semaine, les sites et leurs limites.
struct ScreenTimePane: View {
    @State private var tick = 0
    static let choices: [Int?] = [nil, 15, 30, 60, 120, 180]

    var body: some View {
        let st = ScreenTime.shared
        let week = st.week(), maxS = max(week.map(\.seconds).max() ?? 1, 1)
        let today = week.last?.seconds ?? 0
        let avg = week.map(\.seconds).reduce(0, +) / 7
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 28) {
                VStack(alignment: .leading) { Text(T("Aujourd’hui")).font(.caption).foregroundStyle(.secondary); Text(ScreenTime.format(today)).font(.system(size: 28, weight: .bold)) }
                VStack(alignment: .leading) { Text(T("Moyenne par jour (7 jours)")).font(.caption).foregroundStyle(.secondary); Text(ScreenTime.format(avg)).font(.system(size: 20, weight: .semibold)) }
            }
            HStack(alignment: .bottom, spacing: 12) {
                ForEach(week, id: \.day) { d in
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 4).fill(d.day == ScreenTime.day() ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary.opacity(0.18)))
                            .frame(width: 26, height: max(3, 110 * d.seconds / maxS))
                        Text(Self.weekday(d.day)).font(.caption2).foregroundStyle(.secondary)
                    }.help(ScreenTime.format(d.seconds))
                }
            }.frame(height: 130, alignment: .bottom)
            Text(T("Sites cette semaine")).font(.headline)
            let sites = Array(st.topSites().prefix(15))
            if sites.isEmpty { Text(T("Rien encore : le temps est compté quand Héon est au premier plan et que tu es devant.")).foregroundStyle(.secondary) }
            ForEach(sites, id: \.host) { s in
                HStack {
                    Text(s.host).lineLimit(1)
                    Spacer()
                    Text(ScreenTime.format(s.seconds)).monospacedDigit().foregroundStyle(.secondary)
                    LimitPicker(host: s.host) { tick += 1 }
                }
            }
            Text(T("Une limite atteinte met la page en pause, avec « Encore 15 min ». Jamais compté en navigation privée. Tout reste sur ton Mac."))
                .font(.caption).foregroundStyle(.secondary)
        }.id(tick)
    }
    static func weekday(_ day: String) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: day) else { return "" }
        let g = DateFormatter(); g.locale = Locale(identifier: I18n.lang == "en" ? "en" : "fr"); g.dateFormat = "EEE"
        return g.string(from: d)
    }
}

struct LimitPicker: View {
    let host: String
    var changed: () -> Void = {}
    var body: some View {
        Picker("", selection: Binding(get: { ScreenTime.shared.limit(for: host) }, set: { ScreenTime.shared.setLimit(host, minutes: $0); changed() })) {
            ForEach(ScreenTimePane.choices, id: \.self) { m in Text(m.map { T("Limite : {0}", ScreenTime.format(Double($0 * 60))) } ?? T("Sans limite")).tag(m) }
        }.labelsHidden().frame(width: 150)
    }
}

// MARK: - Adresses privées @duck.com (DuckDuckGo Email Protection)
/// duck.json : {"user": "pseudo", "token": "<jeton chiffré par SafeStorage, base64>", "aliases": [{"address": "x1y2@duck.com", "site": "exemple.fr", "at": 1764170000000}]}
final class DuckAlias: @unchecked Sendable {
    static let shared = DuckAlias()
    private(set) var user = ""
    private var token: String?
    private(set) var aliases: [[String: Any]] = []
    private static let api = "https://quack.duckduckgo.com/api"

    private init() {
        let j = JSONFile.readAny("duck.json") as? [String: Any] ?? [:]
        user = j["user"] as? String ?? ""
        if let t = j["token"] as? String, let d = Data(base64Encoded: t) { token = SafeStorage.shared.decrypt(d) }
        aliases = j["aliases"] as? [[String: Any]] ?? []
    }
    /// copie de test seulement (HEON_SELFTEST + HEON_DUCK_FAKE) : adresses factices, sans réseau ni compte
    static let fake = ProcessInfo.processInfo.environment["HEON_SELFTEST"] != nil && ProcessInfo.processInfo.environment["HEON_DUCK_FAKE"] != nil
    var connected: Bool { Self.fake || token?.isEmpty == false }
    private func save() {
        var j: [String: Any] = ["user": user, "aliases": aliases]
        if let t = token, let e = SafeStorage.shared.encrypt(t) { j["token"] = e.base64EncodedString() }
        JSONFile.writeAny(j, "duck.json")
    }
    private func call(_ path: String, bearer: String? = nil, post: Bool = false) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: Self.api + path)!)
        r.httpMethod = post ? "POST" : "GET"
        if let bearer { r.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization") }
        let (d, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
        guard (200..<300).contains(code) else {
            throw NSError(domain: "duck", code: code, userInfo: [NSLocalizedDescriptionKey: code == 401 ? T("Code refusé") : T("DuckDuckGo a répondu : {0}", j["error"] as? String ?? "HTTP \(code)")])
        }
        return j
    }
    private static func q(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s }
    /// 1. DuckDuckGo envoie un code (une suite de mots) à la vraie adresse liée au compte @duck.com.
    func sendCode(user u: String) async throws {
        let name = u.lowercased().replacingOccurrences(of: "@duck.com", with: "").trimmingCharacters(in: .whitespaces)
        _ = try await call("/auth/loginlink?user=\(Self.q(name))")
        user = name
    }
    /// 2. Le code → jeton de session → jeton d'accès (celui qui crée les adresses).
    func login(code: String) async throws {
        let j = try await call("/auth/login?otp=\(Self.q(code.trimmingCharacters(in: .whitespacesAndNewlines)))&user=\(Self.q(user))")
        guard let t = j["token"] as? String else { throw NSError(domain: "duck", code: 0, userInfo: [NSLocalizedDescriptionKey: T("Code refusé")]) }
        let dash = try await call("/email/dashboard", bearer: t)
        guard let access = (dash["user"] as? [String: Any])?["access_token"] as? String else {
            throw NSError(domain: "duck", code: 0, userInfo: [NSLocalizedDescriptionKey: T("Réponse inattendue de DuckDuckGo")])
        }
        token = access
        save()
        WebEngine.shared.addonsChanged()
    }
    func logout() { token = nil; save(); WebEngine.shared.addonsChanged() }
    /// Nouvelle adresse privée, retenue avec le site où elle a servi.
    func newAlias(for site: String) async throws -> String {
        if Self.fake { return "test\(aliases.count)@duck.com" }
        guard let token else { throw NSError(domain: "duck", code: 401) }
        let j = try await call("/email/addresses", bearer: token, post: true)
        guard let a = j["address"] as? String, !a.isEmpty else { throw NSError(domain: "duck", code: 0) }
        let full = a.contains("@") ? a : a + "@duck.com"
        aliases.insert(["address": full, "site": site, "at": nowMs()], at: 0)
        save()
        return full
    }
}

struct DuckAliasSection: View {
    @State private var user = DuckAlias.shared.user
    @State private var code = ""
    @State private var step = DuckAlias.shared.connected ? 2 : 0
    @State private var err = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(T("Sur un formulaire d’inscription, Héon propose une adresse @duck.com à la place de la tienne : les e-mails te sont transférés, et tu peux la couper si elle reçoit du spam."))
                .font(.caption).foregroundStyle(.secondary)
            switch step {
            case 2:
                HStack {
                    Label(T("Connecté : {0}@duck.com", DuckAlias.shared.user), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Spacer()
                    Button(T("Déconnecter")) { DuckAlias.shared.logout(); step = 0 }
                }
                ForEach(Array(DuckAlias.shared.aliases.prefix(12).enumerated()), id: \.offset) { _, a in
                    HStack {
                        Text(a["address"] as? String ?? "").textSelection(.enabled).font(.system(.body, design: .monospaced))
                        Spacer()
                        Text(a["site"] as? String ?? "").foregroundStyle(.secondary)
                    }
                }
            case 1:
                Text(T("DuckDuckGo t’a envoyé un code par e-mail (une suite de mots).")).font(.caption)
                HStack {
                    TextField(T("Code reçu"), text: $code).textFieldStyle(.roundedBorder)
                    Button(T("Valider")) { run { try await DuckAlias.shared.login(code: code); step = 2 } }.disabled(code.isEmpty || busy)
                }
            default:
                HStack {
                    TextField(T("Ton adresse @duck.com"), text: $user).textFieldStyle(.roundedBorder)
                    Button(T("Recevoir le code")) { run { try await DuckAlias.shared.sendCode(user: user); step = 1 } }.disabled(user.isEmpty || busy)
                }
                Link(T("Pas encore d’adresse @duck.com ? La créer (gratuit)"), destination: URL(string: "https://duckduckgo.com/email/")!).font(.caption)
            }
            if !err.isEmpty { Text(err).font(.caption).foregroundStyle(.red) }
        }
    }
    private func run(_ f: @escaping () async throws -> Void) {
        busy = true; err = ""
        Task { @MainActor in
            do { try await f() } catch { err = error.localizedDescription }
            busy = false
        }
    }
}
