// Héon — chemins, fichiers JSON, petites aides partagées.
import AppKit
import CryptoKit
import HeonCore

enum Paths {
    /// Dossier des données (nom interne historique « Arco », gardé pour ne rien perdre).
    /// HEON_DATA_DIR permet de tester sur une copie.
    static let data: URL = {
        if let d = ProcessInfo.processInfo.environment["HEON_DATA_DIR"], !d.isEmpty { return URL(fileURLWithPath: d, isDirectory: true) }
        // profil choisi (Profils) : son propre dossier ; Principal : le dossier d'origine
        return Profiles.dataDir(Profiles.currentId)
    }()
    static func file(_ name: String) -> URL { data.appendingPathComponent(name) }
    static var backgrounds: URL { file("backgrounds") }
    static var captures: URL { file("captures") }
    static var extensions: URL { file("Extensions") }
    static var downloads: URL { FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0] }
    static func resource(_ name: String) -> URL? {
        if let u = Bundle.main.url(forResource: name, withExtension: nil) { return u }
        // sous-dossier (ex. modules/voiranime.js)
        if let u = Bundle.main.resourceURL?.appendingPathComponent(name), FileManager.default.fileExists(atPath: u.path) { return u }
        // lancé hors de l'app (swift run, depuis le dossier du projet) : dossier Resources
        let dev = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/\(name)")
        return FileManager.default.fileExists(atPath: dev.path) ? dev : nil
    }
    static func resourceText(_ name: String) -> String { resource(name).flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "" }
    static func ensure() {
        for d in [data, backgrounds, captures, extensions] { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
    }
}

enum JSONFile {
    static func read<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let d = try? Data(contentsOf: Paths.file(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }
    static func readAny(_ name: String) -> Any? {
        guard let d = try? Data(contentsOf: Paths.file(name)) else { return nil }
        return try? JSONSerialization.jsonObject(with: d)
    }
    /// Écriture atomique (fichier temporaire puis renommage), droits 600.
    static func write<T: Encodable>(_ value: T, _ name: String, pretty: Bool = false) {
        let enc = JSONEncoder()
        if pretty { enc.outputFormatting = [.prettyPrinted, .sortedKeys] }
        guard let d = try? enc.encode(value) else { return }
        writeData(d, name)
    }
    static func writeAny(_ value: Any, _ name: String) {
        guard let d = try? JSONSerialization.data(withJSONObject: value) else { return }
        writeData(d, name)
    }
    static func writeData(_ d: Data, _ name: String) {
        Paths.ensure()
        let url = Paths.file(name)
        let tmp = url.appendingPathExtension("tmp")
        do {
            try d.write(to: tmp, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
        } catch {
            try? d.write(to: url, options: .atomic)
        }
    }
}

/// Exécute une fois après un délai, en annulant l'appel précédent (enregistrements groupés).
final class Debouncer {
    private var work: DispatchWorkItem?
    private let delay: TimeInterval
    init(_ delay: TimeInterval) { self.delay = delay }
    func call(_ fn: @escaping () -> Void) {
        work?.cancel()
        let w = DispatchWorkItem(block: fn)
        work = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }
    func flush() { if let w = work, !w.isCancelled { w.perform(); w.cancel() }; work = nil }
}

extension NSColor {
    convenience init(hex: String, alpha: CGFloat = 1) {
        let c = Colors.rgb(hex)
        self.init(srgbRed: c.r / 255, green: c.g / 255, blue: c.b / 255, alpha: alpha)
    }
    var hexString: String {
        guard let c = usingColorSpace(.sRGB) else { return "#000000" }
        return Colors.hex(Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
    func truncated(_ n: Int) -> String { count > n ? String(prefix(n - 1)) + "…" : self }
    /// Chaîne JavaScript sûre (JSON), à insérer telle quelle dans un script.
    var jsLiteral: String {
        let d = try? JSONSerialization.data(withJSONObject: [self], options: [.fragmentsAllowed])
        let s = d.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        return String(s.dropFirst().dropLast())
    }
}

func jsonString(_ v: Any) -> String {
    // un texte ou un nombre seul aussi (isValidJSONObject n'accepte qu'une liste ou un objet : on obtenait « null »)
    if v is String || v is NSNumber, let d = try? JSONSerialization.data(withJSONObject: v, options: .fragmentsAllowed) {
        return String(data: d, encoding: .utf8) ?? "null"
    }
    guard JSONSerialization.isValidJSONObject(v), let d = try? JSONSerialization.data(withJSONObject: v) else { return "null" }
    return String(data: d, encoding: .utf8) ?? "null"
}

/// UUID stable dérivé d'un texte (profil WebKit d'un espace isolé).
func stableUUID(_ s: String) -> UUID {
    let h = Array(SHA256.hash(data: Data(s.utf8)))
    var b = Array(h.prefix(16))
    b[6] = (b[6] & 0x0F) | 0x50
    b[8] = (b[8] & 0x3F) | 0x80
    return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
}

enum Log {
    static func w(_ s: String) { FileHandle.standardError.write(Data("[Héon] \(s)\n".utf8)) }
}

/// Lit la version de Safari (pour le User-Agent : certains sites exigent « Version/x Safari/x »).
let safariVersion: String = {
    let p = "/Applications/Safari.app/Contents/Info.plist"
    if let d = NSDictionary(contentsOfFile: p), let v = d["CFBundleShortVersionString"] as? String { return v }
    return "26.0"
}()

func appVersion() -> String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev" }
