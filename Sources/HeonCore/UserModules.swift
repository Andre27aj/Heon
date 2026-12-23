// Héon — extensions perso (« modules ») : un dossier par extension dans <données>/modules/<id>/ avec
// module.json (id, nom, description, version, sites, moment d'injection, cadres), main.js et style.css.
// Ce fichier : la logique pure (lecture, validation, adresses autorisées, empreinte). L'app les injecte chacune
// dans son propre WKContentWorld, sans accès au pont de Héon (UserModuleHost, côté app).
import Foundation
import CryptoKit

public struct UserModuleManifest: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var description: String
    public var version: String
    public var matches: [String]
    public var runAt: String          // "document-start" | "document-end" | "document-idle"
    public var allFrames: Bool

    public init(id: String, name: String, description: String = "", version: String = "1.0.0", matches: [String],
                runAt: String = "document-end", allFrames: Bool = false) {
        self.id = id; self.name = name; self.description = description; self.version = version
        self.matches = matches; self.runAt = runAt; self.allFrames = allFrames
    }
    enum K: String, CodingKey { case id, name, description, version, matches, runAt, allFrames }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? "1.0.0"
        matches = try c.decodeIfPresent([String].self, forKey: .matches) ?? []
        runAt = try c.decodeIfPresent(String.self, forKey: .runAt) ?? "document-end"
        allFrames = try c.decodeIfPresent(Bool.self, forKey: .allFrames) ?? false
    }
}

public struct UserModule: Equatable, Sendable {
    public var manifest: UserModuleManifest
    public var js: String
    public var css: String
    public var id: String { manifest.id }
    public init(manifest: UserModuleManifest, js: String, css: String) { self.manifest = manifest; self.js = js; self.css = css }

    /// Empreinte du contenu (manifeste + code) : une extension modifiée sur le disque après activation repasse en pause.
    public var fingerprint: String {
        let m = (try? JSONEncoder.sorted.encode(manifest)) ?? Data()
        var h = SHA256()
        h.update(data: m); h.update(data: Data([0])); h.update(data: Data(js.utf8)); h.update(data: Data([0])); h.update(data: Data(css.utf8))
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }
    /// Tourne sur tous les sites (confirmation renforcée avant activation).
    public var allSites: Bool { manifest.matches.contains { UserModules.isAllSites($0) } }
}

extension JSONEncoder {
    static var sorted: JSONEncoder { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]; return e }
}

public enum UserModuleError: Error, Equatable, CustomStringConvertible {
    case badId, noName, noMatches, badMatch(String), forbiddenScheme(String), badRunAt, empty, tooBig, badJSON(String)
    public var description: String {
        switch self {
        case .badId: return T("Identifiant invalide : lettres minuscules, chiffres et tirets seulement (2 à 40).")
        case .noName: return T("Il manque le nom.")
        case .noMatches: return T("Il faut au moins un site (matches).")
        case .badMatch(let m): return T("Adresse de site invalide : {0}", m)
        case .forbiddenScheme(let m): return T("Seules les pages web (http, https) sont permises : {0}", m)
        case .badRunAt: return T("runAt doit être document-start, document-end ou document-idle.")
        case .empty: return T("Il faut du CSS ou du JS.")
        case .tooBig: return T("Code trop long (300 Ko au plus).")
        case .badJSON(let e): return T("Réponse illisible : {0}", e)
        }
    }
}

public enum UserModules {
    public static let maxCode = 300_000
    static let idRE = try! NSRegularExpression(pattern: "^[a-z0-9](?:[a-z0-9-]{0,38}[a-z0-9])?$")

    public static func validId(_ id: String) -> Bool {
        id.count >= 2 && idRE.firstMatch(in: id, range: NSRange(id.startIndex..., in: id)) != nil
    }

    public static func isAllSites(_ m: String) -> Bool {
        let t = m.trimmingCharacters(in: .whitespaces)
        return t == "<all_urls>" || t == "*://*/*" || t == "https://*/*" || t == "http://*/*" || t == "*"
    }

    /// Valide un motif de site, à la façon des extensions de navigateur : `https://exemple.com/*`, `*://*.exemple.com/*`, `<all_urls>`.
    /// Refuse tout ce qui n'est pas une page web (file:, heon-ai:, about:, data:…).
    public static func validate(match m: String) throws {
        let t = m.trimmingCharacters(in: .whitespaces)
        if t == "<all_urls>" { return }
        guard let r = t.range(of: "://") else { throw UserModuleError.badMatch(m) }
        let scheme = String(t[..<r.lowerBound]).lowercased()
        guard ["http", "https", "*"].contains(scheme) else { throw UserModuleError.forbiddenScheme(m) }
        let rest = t[r.upperBound...]
        let host = rest.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        guard !host.isEmpty, rest.contains("/") else { throw UserModuleError.badMatch(m) }
        if host != "*" {
            let h = host.hasPrefix("*.") ? String(host.dropFirst(2)) : host
            guard !h.isEmpty, !h.contains("*"), h.range(of: "^[a-zA-Z0-9.-]+(:[0-9]+)?$", options: .regularExpression) != nil else {
                throw UserModuleError.badMatch(m)
            }
        }
    }

    public static func validate(_ mod: UserModule) throws {
        let m = mod.manifest
        guard validId(m.id) else { throw UserModuleError.badId }
        guard !m.name.trimmingCharacters(in: .whitespaces).isEmpty else { throw UserModuleError.noName }
        guard !m.matches.isEmpty else { throw UserModuleError.noMatches }
        for x in m.matches { try validate(match: x) }
        guard ["document-start", "document-end", "document-idle"].contains(m.runAt) else { throw UserModuleError.badRunAt }
        guard !(mod.js.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && mod.css.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) else {
            throw UserModuleError.empty
        }
        guard mod.js.utf8.count + mod.css.utf8.count <= maxCode else { throw UserModuleError.tooBig }
    }

    /// Motif → expression régulière (JavaScript et Swift comprennent la même syntaxe ici).
    public static func regex(for m: String) -> String {
        let t = m.trimmingCharacters(in: .whitespaces)
        if isAllSites(t) { return "^https?://" }
        guard let r = t.range(of: "://") else { return "^$" }
        let scheme = String(t[..<r.lowerBound]).lowercased()
        let rest = String(t[r.upperBound...])
        let slash = rest.firstIndex(of: "/") ?? rest.endIndex
        let host = String(rest[..<slash]), path = String(rest[slash...])
        func esc(_ s: String) -> String { NSRegularExpression.escapedPattern(for: s) }
        let sch = scheme == "*" ? "https?" : esc(scheme)
        let hostRE: String
        if host == "*" { hostRE = "[^/]+" }
        else if host.hasPrefix("*.") { let h = esc(String(host.dropFirst(2))); hostRE = "(?:[^/]+\\.)?" + h }
        else { hostRE = esc(host) }
        let pathRE = path.isEmpty ? "/.*" : path.split(separator: "*", omittingEmptySubsequences: false).map { esc(String($0)) }.joined(separator: ".*")
        return "^" + sch + "://" + hostRE + pathRE + "$"
    }

    /// L'adresse est-elle couverte par l'un des motifs ? (seulement http / https)
    public static func matches(_ url: String, _ patterns: [String]) -> Bool {
        guard let u = URL(string: url), let s = u.scheme?.lowercased(), s == "http" || s == "https" else { return false }
        return patterns.contains { p in url.range(of: regex(for: p), options: [.regularExpression, .caseInsensitive]) != nil }
    }

    // ---------- disque ----------
    public static func read(_ dir: URL) throws -> UserModule {
        let d = try Data(contentsOf: dir.appendingPathComponent("module.json"))
        let man: UserModuleManifest
        do { man = try JSONDecoder().decode(UserModuleManifest.self, from: d) } catch { throw UserModuleError.badJSON("module.json") }
        let js = (try? String(contentsOf: dir.appendingPathComponent("main.js"), encoding: .utf8)) ?? ""
        let css = (try? String(contentsOf: dir.appendingPathComponent("style.css"), encoding: .utf8)) ?? ""
        let mod = UserModule(manifest: man, js: js, css: css)
        guard man.id == dir.lastPathComponent else { throw UserModuleError.badId }
        try validate(mod)
        return mod
    }

    /// Écrit une extension dans <root>/<id>/ (l'identifiant est validé : impossible d'écrire hors du dossier).
    public static func write(_ mod: UserModule, root: URL) throws {
        try validate(mod)
        let dir = root.appendingPathComponent(mod.id, isDirectory: true)
        guard dir.standardizedFileURL.deletingLastPathComponent().path == root.standardizedFileURL.path else { throw UserModuleError.badId }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder.sorted.encode(mod.manifest).write(to: dir.appendingPathComponent("module.json"), options: .atomic)
        try Data(mod.js.utf8).write(to: dir.appendingPathComponent("main.js"), options: .atomic)
        try Data(mod.css.utf8).write(to: dir.appendingPathComponent("style.css"), options: .atomic)
    }

    /// Toutes les extensions lisibles du dossier (les invalides sont ignorées, avec leur erreur).
    public static func scan(_ root: URL) -> (mods: [UserModule], errors: [String: String]) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return ([], [:]) }
        var mods: [UserModule] = [], errs: [String: String] = [:]
        for d in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where (try? d.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            do { mods.append(try read(d)) } catch { errs[d.lastPathComponent] = "\(error)" }
        }
        return (mods, errs)
    }

    /// Réponse de l'IA (JSON strict, éventuellement entouré de ```), en extension. Validée avant toute écriture.
    public static func parseAI(_ text: String) throws -> UserModule {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let a = t.firstIndex(of: "{"), let b = t.lastIndex(of: "}"), a < b { t = String(t[a...b]) }
        guard let d = t.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { throw UserModuleError.badJSON("JSON attendu") }
        let man = UserModuleManifest(id: (o["id"] as? String ?? "").lowercased(), name: o["name"] as? String ?? "",
                                     description: o["description"] as? String ?? "", version: o["version"] as? String ?? "1.0.0",
                                     matches: o["matches"] as? [String] ?? [], runAt: o["runAt"] as? String ?? "document-end",
                                     allFrames: o["allFrames"] as? Bool ?? false)
        let mod = UserModule(manifest: man, js: invokeIfBareFunction(o["js"] as? String ?? ""), css: o["css"] as? String ?? "")
        try validate(mod)
        return mod
    }

    /// Les IA renvoient souvent « () => { … } » ou « function () { … } » sans l'appeler : on l'appelle.
    public static func invokeIfBareFunction(_ js: String) -> String {
        let t = js.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = t.range(of: #"^(async\s+)?(\(\s*\)\s*=>|function\s*\w*\s*\(\s*\))\s*\{[\s\S]*\}\s*;?$"#, options: .regularExpression) != nil
        guard bare else { return js }
        let body = t.hasSuffix(";") ? String(t.dropLast()) : t
        return "(" + body + ")();"
    }
}
