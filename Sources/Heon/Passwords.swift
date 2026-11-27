// Héon — mots de passe (passwords.json, même format qu'avant).
// Chiffrement au format « safeStorage » de Chromium (format historique des données de Héon) : clé « Arco Safe Storage »
// du trousseau macOS, dérivée en AES-128 (PBKDF2-SHA1, sel « saltysalt », 1003 tours), préfixe « v10 ».
// Les mots de passe déjà enregistrés restent donc lisibles. Une page ne reçoit un mot de passe que pour
// sa propre origine, et seulement après un clic sur le compte.
import AppKit
import CommonCrypto
import LocalAuthentication
import Security
import HeonCore

final class SafeStorage {
    static let shared = SafeStorage()
    private var key: Data?
    private let service: String, account: String, create: Bool

    init(service: String = "Arco Safe Storage", account: String = "Arco Key", create: Bool = true) {
        self.service = service; self.account = account; self.create = create
    }
    /// Clé d'un autre navigateur Chromium (Chrome, Arc…) : lue dans le trousseau (macOS demande l'autorisation), jamais créée.
    static func foreign(service: String, account: String) -> SafeStorage { SafeStorage(service: service, account: account, create: false) }

    /// Clé AES dérivée du secret « … Safe Storage » (créé s'il n'existe pas, pour celle de Héon).
    func aesKey() -> Data? {
        if let key { return key }
        // copie d'auto-test : clé en mémoire seulement — jamais le trousseau de l'utilisateur (ni sa fenêtre d'autorisation)
        if create, ProcessInfo.processInfo.environment["HEON_SELFTEST"] != nil {
            var bytes = [UInt8](repeating: 0, count: 16)
            _ = SecRandomCopyBytes(kSecRandomDefault, 16, &bytes)
            key = Data(bytes)
            return key
        }
        var secret: Data?
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data { secret = d }
        if secret == nil, create {
            var bytes = [UInt8](repeating: 0, count: 16)
            _ = SecRandomCopyBytes(kSecRandomDefault, 16, &bytes)
            let pw = Data(bytes).base64EncodedString().data(using: .utf8)!
            q = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account, kSecValueData as String: pw]
            if SecItemAdd(q as CFDictionary, nil) == errSecSuccess { secret = pw }
        }
        guard let secret else { return nil }
        var derived = [UInt8](repeating: 0, count: 16)
        let salt = Array("saltysalt".utf8)
        let ok = secret.withUnsafeBytes { p in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), p.bindMemory(to: Int8.self).baseAddress, secret.count, salt, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003, &derived, 16)
        }
        guard ok == kCCSuccess else { return nil }
        key = Data(derived)
        return key
    }

    private func crypt(_ op: Int, _ input: Data) -> Data? {
        guard let key = aesKey() else { return nil }
        let iv = [UInt8](repeating: 0x20, count: 16)
        var out = [UInt8](repeating: 0, count: input.count + 32)
        var moved = 0
        let st = key.withUnsafeBytes { k in input.withUnsafeBytes { i in
            CCCrypt(CCOperation(op), CCAlgorithm(kCCAlgorithmAES128), CCOptions(kCCOptionPKCS7Padding), k.baseAddress, 16, iv,
                    i.baseAddress, input.count, &out, out.count, &moved)
        } }
        return st == kCCSuccess ? Data(out.prefix(moved)) : nil
    }
    func encrypt(_ s: String) -> Data? { crypt(kCCEncrypt, Data(s.utf8)).map { Data("v10".utf8) + $0 } }
    func decrypt(_ d: Data) -> String? {
        guard d.count > 3, d.prefix(3) == Data("v10".utf8) else { return String(data: d, encoding: .utf8) }
        return crypt(kCCDecrypt, d.dropFirst(3)).flatMap { String(data: $0, encoding: .utf8) }
    }
    /// Cookies de Chromium (v10 ; depuis la version 24 de la base, les 32 premiers octets sont un hachage du domaine).
    func decryptCookie(_ d: Data, metaVersion: Int) -> String? {
        guard d.count > 3, d.prefix(3) == Data("v10".utf8), let plain = crypt(kCCDecrypt, d.dropFirst(3)) else { return nil }
        let body = metaVersion >= 24 && plain.count >= 32 ? plain.dropFirst(32) : plain
        return String(data: body, encoding: .utf8)
    }
}

struct PasswordEntry: Codable, Equatable {
    var id: String
    var origin: String
    var username: String
    var password: String // base64 du texte chiffré
    var created: Double
    var updated: Double
    var used: Double?
}

final class Passwords {
    static let shared = Passwords()
    private(set) var entries: [PasswordEntry] = []
    private(set) var never: [String] = []
    private var pending: [String: (origin: String, username: String, password: String)] = [:]
    var onOffer: ((_ id: String, _ host: String, _ username: String, _ update: Bool, _ window: NSWindow?) -> Void)?
    var onSavedGenerated: ((_ host: String, _ username: String, _ window: NSWindow?) -> Void)?

    private init() { load() }

    struct DB: Codable { var entries: [PasswordEntry]; var never: [String] }
    func load() {
        if let db = JSONFile.read(DB.self, "passwords.json") { entries = db.entries; never = db.never }
    }
    func save() { JSONFile.write(DB(entries: entries, never: never), "passwords.json") }

    // ---------- origines ----------
    static func site(_ origin: String) -> String {
        let h = URLComponents(string: origin)?.host ?? ""
        let parts = h.split(separator: ".")
        // domaine enregistrable approximatif (x.co.uk, x.com.br…)
        let twoLevel: Set<String> = ["co.uk", "com.au", "co.jp", "com.br", "co.nz", "com.mx", "co.za", "com.tr", "co.in", "gouv.fr", "ac.uk"]
        if parts.count >= 3, twoLevel.contains(parts.suffix(2).joined(separator: ".")) { return parts.suffix(3).joined(separator: ".") }
        return parts.suffix(2).joined(separator: ".")
    }
    static func allowed(_ origin: String) -> Bool {
        origin.hasPrefix("https://") || origin.hasPrefix("http://localhost") || origin.hasPrefix("http://127.0.0.1")
    }
    func matches(_ origin: String) -> [PasswordEntry] {
        guard Self.allowed(origin) else { return [] }
        let site = Self.site(origin)
        return entries.filter { $0.origin == origin || (!site.isEmpty && Self.site($0.origin) == site) }
            .sorted { a, b in
                let ao = a.origin == origin ? 0 : 1, bo = b.origin == origin ? 0 : 1
                return ao != bo ? ao < bo : (a.used ?? 0) > (b.used ?? 0)
            }
    }

    // ---------- pages ----------
    func accounts(for origin: String) -> [[String: String]] {
        matches(origin).map { ["id": $0.id, "username": $0.username, "site": URLComponents(string: $0.origin)?.host ?? ""] }
    }
    func fill(id: String, origin: String, done: @escaping (Any?) -> Void) {
        guard let i = entries.firstIndex(where: { $0.id == id }), matches(origin).contains(where: { $0.id == id }),
              let d = Data(base64Encoded: entries[i].password), let pw = SafeStorage.shared.decrypt(d) else { return done(nil) }
        entries[i].used = nowMs()
        save()
        done(["username": entries[i].username, "password": pw])
    }
    func password(of e: PasswordEntry) -> String? { Data(base64Encoded: e.password).flatMap { SafeStorage.shared.decrypt($0) } }

    func captured(origin: String, username: String, password: String, generated: Bool, window: NSWindow?) {
        guard Self.allowed(origin), !password.isEmpty, password.count <= 512 else { return }
        let user = String(username.prefix(256))
        let host = URLComponents(string: origin)?.host ?? origin
        if generated {
            upsert(origin: origin, username: user, password: password)
            onSavedGenerated?(host, user, window)
            return
        }
        if never.contains(origin) { return }
        let existing = entries.first { $0.origin == origin && $0.username == user }
        if let e = existing, self.password(of: e) == password { return }
        pending = pending.filter { !($0.value.origin == origin && $0.value.username == user) }
        let id = UUID().uuidString
        pending[id] = (origin, user, password)
        DispatchQueue.main.asyncAfter(deadline: .now() + 300) { [weak self] in self?.pending[id] = nil }
        onOffer?(id, host, user, existing != nil, window)
    }

    func answer(_ id: String, _ answer: String) {
        guard let p = pending.removeValue(forKey: id) else { return }
        if answer == "never" { if !never.contains(p.origin) { never.append(p.origin) }; save() }
        else if answer == "save" {
            upsert(origin: p.origin, username: p.username, password: p.password)
            // contrôle de sécurité tout de suite : on prévient si ce mot de passe a fuité
            if let e = entries.first(where: { $0.origin == p.origin && $0.username == p.username }) { MainActor.assumeIsolated { PasswordCheck.checkSaved(id: e.id) } }
        }
    }

    func upsert(origin: String, username: String, password: String) {
        guard let enc = SafeStorage.shared.encrypt(password)?.base64EncodedString() else { return }
        if let i = entries.firstIndex(where: { $0.origin == origin && $0.username == username }) {
            entries[i].password = enc; entries[i].updated = nowMs()
        } else {
            entries.append(PasswordEntry(id: UUID().uuidString.lowercased(), origin: origin, username: username, password: enc, created: nowMs(), updated: nowMs()))
        }
        save()
    }
    func delete(_ id: String) { entries.removeAll { $0.id == id }; save() }
    func forgetNever(_ origin: String) { never.removeAll { $0 == origin }; save() }

    // ---------- Touch ID ----------
    func unlock(_ reason: String, _ done: @escaping (Bool) -> Void) {
        let ctx = LAContext()
        var err: NSError?
        let policy: LAPolicy = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) ? .deviceOwnerAuthenticationWithBiometrics : .deviceOwnerAuthentication
        ctx.evaluatePolicy(policy, localizedReason: reason) { ok, _ in DispatchQueue.main.async { done(ok) } }
    }

    // ---------- import / export ----------
    func importCSV(_ text: String) -> (added: Int, updated: Int) {
        var added = 0, updated = 0
        for r in Importer.parsePasswordCSV(text) {
            var u = r.url
            if !u.contains("://") { u = "https://" + u }
            guard let c = URLComponents(string: u), let scheme = c.scheme, let host = c.host else { continue }
            let origin = c.port.map { "\(scheme)://\(host):\($0)" } ?? "\(scheme)://\(host)"
            if entries.contains(where: { $0.origin == origin && $0.username == r.username }) { updated += 1 } else { added += 1 }
            upsert(origin: origin, username: r.username, password: r.password)
        }
        return (added, updated)
    }

    /// Format de l'app Mots de passe d'Apple : Title,URL,Username,Password,Notes,OTPAuth
    func exportCSV() -> String {
        var lines = ["Title,URL,Username,Password,Notes,OTPAuth"]
        for e in entries.sorted(by: { $0.origin < $1.origin }) {
            guard let pw = password(of: e) else { continue }
            let host = URLComponents(string: e.origin)?.host ?? e.origin
            lines.append([host, e.origin + "/", e.username, pw, "", ""].map(Importer.csvEscape).joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
