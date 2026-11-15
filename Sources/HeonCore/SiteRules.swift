// Héon — règles par site, dans un fichier de données (Resources/site-rules.json), pas dans le code.
// Idée reprise d'Arc (web_content_behavior.json) ; les règles elles-mêmes sont les nôtres.
//   keepAlive        : onglets jamais mis en veille (messageries, musique, agendas…)
//   neverUnload      : jamais déchargés, même quand la mémoire manque
//   pip              : image dans l'image automatique réglée par site
//   dedupByTitleAndHost : historique de ⌘T dédoublonné par titre + domaine
//   tidyTitles       : titres d'onglets propres
import Foundation

public struct TitleRule: Codable, Equatable {
    public var path: String?      // expression régulière sur le chemin
    public var fragment: String?  // expression régulière sur le fragment (#inbox)
    public var query: String?     // paramètre présent dans l'URL
    public var title: String?     // titre fixe
    public var regex: String?     // expression appliquée au titre…
    public var template: String?  // …et son remplacement ($1)
}

public struct TidySite: Codable, Equatable {
    public var host: String
    public var siteName: String?
    public var strip: [String]?
    public var rules: [TitleRule]?
}

public struct PipRules: Codable, Equatable {
    public var disallow: [String] = []   // jamais d'image dans l'image automatique (appels visio)
    public var inaudible: [String] = []  // même si la vidéo est muette
    public var live: [String] = []       // direct : pas d'avance ni de barre de progression
    public init() {}
}

public struct SiteRules: Codable, Equatable {
    public var keepAlive: [String] = []
    public var neverUnload: [String] = []
    public var pip = PipRules()
    public var dedup: [String] = []
    public var tidyTitles: [TidySite] = []
    public init() {}

    enum CodingKeys: String, CodingKey { case keepAlive, neverUnload, pip, dedup = "dedupByTitleAndHost", tidyTitles }

    public static func load(_ data: Data?) -> SiteRules {
        guard let data, let r = try? JSONDecoder().decode(SiteRules.self, from: data) else { return SiteRules() }
        return r
    }

    static func matches(_ url: String, _ list: [String]) -> Bool {
        guard let c = URLComponents(string: url), let host = c.host else { return false }
        for rule in list {
            // « google.com/maps » : domaine + début du chemin
            let parts = rule.split(separator: "/", maxSplits: 1).map(String.init)
            if URLs.hostMatches(host, parts[0]) {
                if parts.count == 1 || c.path.hasPrefix("/" + parts[1]) { return true }
            }
        }
        return false
    }

    public func isKeepAlive(_ url: String, extra: [String] = []) -> Bool { Self.matches(url, keepAlive + extra) }
    public func isNeverUnload(_ url: String) -> Bool { Self.matches(url, neverUnload) }
    public func pipAllowed(_ url: String) -> Bool { !Self.matches(url, pip.disallow) }
    public func pipWhenInaudible(_ url: String) -> Bool { Self.matches(url, pip.inaudible) }
    public func pipLive(_ url: String) -> Bool { Self.matches(url, pip.live) }
    public func dedupByTitleAndHost(_ url: String) -> Bool { Self.matches(url, dedup) }

    /// Titre court et propre pour la sidebar (le titre d'origine reste visible au survol).
    public func tidyTitle(url: String, title: String) -> String {
        guard let c = URLComponents(string: url), let host = c.host,
              let site = tidyTitles.first(where: { SiteRules.matches(url, [$0.host]) }) else { return title }
        _ = host
        for r in site.rules ?? [] {
            if let p = r.path, c.path.range(of: p, options: .regularExpression) == nil { continue }
            if let f = r.fragment, (c.fragment ?? "").range(of: f, options: .regularExpression) == nil { continue }
            if let q = r.query, !(c.queryItems ?? []).contains(where: { $0.name == q }) { continue }
            if let t = r.title { return T(t) }
            if let re = r.regex, let rx = try? NSRegularExpression(pattern: re) {
                let range = NSRange(title.startIndex..., in: title)
                if rx.firstMatch(in: title, range: range) != nil {
                    let out = rx.stringByReplacingMatches(in: title, range: range, withTemplate: r.template ?? "$1")
                        .trimmingCharacters(in: .whitespaces)
                    if !out.isEmpty { return out }
                }
                continue
            }
        }
        var out = title
        for s in site.strip ?? [] where out.hasSuffix(s) && out.count > s.count { out = String(out.dropLast(s.count)) }
        out = out.trimmingCharacters(in: .whitespaces)
        if out.isEmpty { return site.siteName ?? title }
        return out
    }
}
