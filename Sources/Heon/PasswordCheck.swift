// Héon — contrôle de sécurité des mots de passe (comme Safari et Chrome) :
//  · fuité : le mot de passe apparaît dans les fuites connues (Have I Been Pwned). Seuls les 5 premiers caractères
//    de son empreinte SHA-1 partent sur le réseau (« k-anonymat ») : ni le mot de passe ni son empreinte complète ;
//  · réutilisé : le même mot de passe sert sur plusieurs sites ;
//  · faible : trop court ou trop simple.
// Résultat gardé dans password-check.json (des drapeaux par identifiant, jamais de mot de passe ni d'empreinte).
import AppKit
import CryptoKit
import HeonCore

@MainActor
enum PasswordCheck {
    struct Flags: Codable, Equatable { var pwned: Int; var reused: Bool; var weak: Bool; var updated: Double }
    struct DB: Codable { var checkedAt: Double; var items: [String: Flags] }
    private static let file = "password-check.json"
    private(set) static var db: DB = JSONFile.read(DB.self, file) ?? DB(checkedAt: 0, items: [:])
    private(set) static var running = false
    /// Remplaçable par l'auto-test (pas de réseau) : renvoie la liste « SUFFIXE:NOMBRE » d'un préfixe.
    static var fetchRange: (String) async throws -> String = { prefix in
        var req = URLRequest(url: URL(string: "https://api.pwnedpasswords.com/range/\(prefix)")!)
        req.setValue("true", forHTTPHeaderField: "Add-Padding")   // réponses de taille égale : rien ne se devine au volume
        req.setValue("Heon-Browser", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        let (d, r) = try await URLSession(configuration: .ephemeral).data(for: req)
        guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return String(decoding: d, as: UTF8.self)
    }
    static var fetchOverridden = false

    static func sha1(_ s: String) -> String { Insecure.SHA1.hash(data: Data(s.utf8)).map { String(format: "%02X", $0) }.joined() }

    /// Nombre de fois où ce mot de passe apparaît dans les fuites connues (0 = jamais vu).
    static func pwnedCount(_ password: String) async throws -> Int {
        let h = sha1(password), prefix = String(h.prefix(5)), suffix = h.dropFirst(5)
        let body = try await fetchRange(prefix)
        for line in body.split(whereSeparator: \.isNewline) {
            let p = line.split(separator: ":")
            if p.count == 2, p[0].trimmingCharacters(in: .whitespaces).uppercased() == suffix { return Int(p[1].trimmingCharacters(in: .whitespaces)) ?? 1 }
        }
        return 0
    }

    private static let common: Set<String> = ["password", "motdepasse", "azerty", "qwerty", "123456", "1234567", "12345678", "123456789", "1234567890",
                                              "000000", "111111", "123123", "abc123", "iloveyou", "admin", "welcome", "soleil", "doudou", "loulou",
                                              "marseille", "football", "bonjour", "chocolat", "azertyuiop", "qwertyuiop", "password1", "motdepasse1"]
    static func isWeak(_ p: String) -> Bool {
        if p.count < 8 || common.contains(p.lowercased()) { return true }
        if Set(p).count <= 3 { return true }                    // « aaaaaaaa », « abababab »
        let classes = [p.contains { $0.isLowercase }, p.contains { $0.isUppercase }, p.contains { $0.isNumber }, p.contains { !$0.isLetter && !$0.isNumber }].filter { $0 }.count
        return p.count < 12 && classes < 2                       // court et d'un seul type de caractère
    }

    /// Drapeaux encore valables pour cet identifiant (nil si jamais vérifié ou modifié depuis).
    static func flags(_ e: PasswordEntry) -> Flags? { db.items[e.id].flatMap { $0.updated == e.updated ? $0 : nil } }
    static func problems(_ e: PasswordEntry) -> [String] {
        guard let f = flags(e) else { return [] }
        var out: [String] = []
        if f.pwned > 0 { out.append(T("Fuité")) }
        if f.reused { out.append(T("Réutilisé")) }
        if f.weak { out.append(T("Faible")) }
        return out
    }
    static var summary: (pwned: Int, reused: Int, weak: Int) {
        let fs = Passwords.shared.entries.compactMap(flags)
        return (fs.filter { $0.pwned > 0 }.count, fs.filter(\.reused).count, fs.filter(\.weak).count)
    }

    /// Vérifie tous les mots de passe. Renvoie le nombre de mots de passe fuités, ou nil si le réseau a échoué.
    @discardableResult
    static func runAll() async -> Int? {
        guard !running else { return nil }
        running = true; defer { running = false }
        let pw = Passwords.shared
        let plain = pw.entries.compactMap { e in pw.password(of: e).map { (e, $0) } }
        // réutilisé : même mot de passe sur des sites différents (comparé en mémoire, jamais écrit)
        var sitesByPass: [String: Set<String>] = [:]
        for (e, p) in plain { sitesByPass[p, default: []].insert(Passwords.site(e.origin)) }
        var counts: [String: Int] = [:]   // empreinte → fuites (un mot de passe réutilisé n'est demandé qu'une fois)
        var failed = false
        var items: [String: Flags] = [:]
        for (e, p) in plain {
            let h = sha1(p)
            if counts[h] == nil {
                do { counts[h] = try await pwnedCount(p) } catch { failed = true; counts[h] = db.items[e.id]?.pwned ?? 0 }
            }
            items[e.id] = Flags(pwned: counts[h] ?? 0, reused: (sitesByPass[p]?.count ?? 0) > 1, weak: isWeak(p), updated: e.updated)
        }
        db = DB(checkedAt: failed ? db.checkedAt : nowMs(), items: items)
        JSONFile.write(db, file)
        return failed ? nil : items.values.filter { $0.pwned > 0 }.count
    }

    /// Un mot de passe vient d'être enregistré : vérifié tout de suite, et on prévient s'il a fuité.
    static func checkSaved(id: String) {
        guard ProcessInfo.processInfo.environment["HEON_SELFTEST"] == nil || fetchOverridden else { return }
        Task { @MainActor in
            guard let e = Passwords.shared.entries.first(where: { $0.id == id }), let p = Passwords.shared.password(of: e),
                  let n = try? await pwnedCount(p) else { return }
            let reused = Passwords.shared.entries.contains { $0.id != id && Passwords.site($0.origin) != Passwords.site(e.origin) && Passwords.shared.password(of: $0) == p }
            db.items[id] = Flags(pwned: n, reused: reused, weak: isWeak(p), updated: e.updated)
            JSONFile.write(db, file)
            if n > 0 {
                let host = URLComponents(string: e.origin)?.host ?? e.origin
                AppDelegate.shared.main.model.show(T("⚠️ Le mot de passe enregistré pour {0} a fuité sur Internet : change-le sur le site.", host),
                                                   action: T("Voir"), seconds: 8) { AppDelegate.shared.openPasswords() }
            }
        }
    }

    /// Au lancement, une fois par semaine : contrôle en arrière-plan, et on prévient s'il y a une nouvelle fuite.
    static func weekly() {
        guard ProcessInfo.processInfo.environment["HEON_SELFTEST"] == nil, !Passwords.shared.entries.isEmpty,
              nowMs() - db.checkedAt > 7 * 86_400_000 else { return }
        let before = summary.pwned
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 45_000_000_000)
            guard let n = await runAll(), n > before else { return }
            AppDelegate.shared.main.model.show(T("⚠️ {0} de tes mots de passe ont fuité sur Internet.", n), action: T("Voir"), seconds: 10) {
                AppDelegate.shared.openPasswords()
            }
        }
    }
}
