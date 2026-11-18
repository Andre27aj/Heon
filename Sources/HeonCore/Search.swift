// Héon — recherche floue, autocomplétion, dédoublonnage de l'historique.
import Foundation

public enum Search {
    static let boundary: Set<Character> = [" ", "/", ".", "-", "_", ":", "|", "·", "—"]

    /// Score d'un texte pour une requête (0 = pas trouvé). Tous les mots doivent être présents.
    public static func score(_ query: String, _ text: String) -> Double {
        if text.isEmpty || query.isEmpty { return 0 }
        let t = text.lowercased()
        let words = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if words.isEmpty { return 0 }
        var total = 0.0
        for w in words {
            guard let r = t.range(of: w) else { return 0 }
            let i = t.distance(from: t.startIndex, to: r.lowerBound)
            let b: Double = i == 0 ? 8 : boundary.contains(t[t.index(before: r.lowerBound)]) ? 5 : 0
            total += 10 + b + max(0, 5 - Double(i) / 8) + Double(min(w.count, 6)) * 0.3
        }
        return total
    }

    public struct Completion: Equatable { public var display: String; public var url: String; public var rest: String }

    /// « you » → « youtube.com » : seulement vers un site déjà visité au moins 2 fois.
    public static func autocomplete(_ typed: String, history: [HistoryEntry]) -> Completion? {
        let ql = typed.lowercased()
        if ql.isEmpty || ql.contains(where: { $0.isWhitespace }) || ql.range(of: "^[a-z]+:", options: .regularExpression) != nil { return nil }
        let hasPath = ql.contains("/")
        var sites: [String: (visits: Int, url: String)] = [:]
        for e in history {
            guard let u = URLComponents(string: e.url), let scheme = u.scheme, scheme == "https" || scheme == "http", var host = u.host else { continue }
            if host.hasPrefix("www.") { host.removeFirst(4) }
            let hostPort = u.port.map { "\(u.host!):\($0)" } ?? u.host!
            var site = sites[host] ?? (0, "\(scheme)://\(hostPort)/")
            site.visits += e.visits
            sites[host] = site
            if hasPath, u.path.count > 1, u.query == nil {
                var p = u.path
                if p.hasSuffix("/") { p.removeLast() }
                let d = host + p
                var page = sites[d] ?? (0, e.url)
                page.visits += e.visits
                sites[d] = page
            }
        }
        let stripped = ql.hasPrefix("www.") ? String(ql.dropFirst(4)) : ql
        var best: (display: String, visits: Int, url: String)?
        for (display, x) in sites where x.visits >= 2 {
            let dl = display.lowercased()
            if !dl.hasPrefix(stripped) || dl == stripped { continue }
            if best == nil || x.visits > best!.visits || (x.visits == best!.visits && display.count < best!.display.count) {
                best = (display, x.visits, x.url)
            }
        }
        guard let b = best else { return nil }
        let full = (ql.hasPrefix("www.") ? "www." : "") + b.display
        return Completion(display: full, url: b.url, rest: String(full.dropFirst(typed.count)))
    }

    /// Clé de dédoublonnage d'un résultat d'historique : par URL, ou par « titre + domaine » pour les
    /// sites dont l'URL change sans arrêt pour une même page (voir site-rules.json › dedupByTitleAndHost).
    public static func dedupKey(url: String, title: String, rules: SiteRules) -> String {
        let host = URLs.hostOf(url)
        if rules.dedupByTitleAndHost(url) { return "t|" + host + "|" + title.lowercased() }
        var u = url
        if let i = u.firstIndex(of: "#") { u = String(u[..<i]) }
        while u.hasSuffix("/") { u.removeLast() }
        return "u|" + u.lowercased()
    }
}

/// Suggestions du moteur de recherche pendant la frappe (format OpenSearch : ["requête", ["suggestion", …]]).
/// Seulement pour les moteurs qui en proposent ; jamais appelé dans un espace privé.
public enum Suggest {
    static let endpoints: [String: String] = [
        "google": "https://suggestqueries.google.com/complete/search?client=firefox&hl=fr&q=%s",
        "duckduckgo": "https://duckduckgo.com/ac/?type=list&q=%s",
        "bing": "https://api.bing.com/osjson.aspx?query=%s",
        "ecosia": "https://ac.ecosia.org/autocomplete?type=list&q=%s",
        "brave": "https://search.brave.com/api/suggest?q=%s",
    ]
    public static func url(engine: String, query: String) -> URL? {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, q.count < 120, let e = endpoints[engine],
              let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=?#"))) else { return nil }
        return URL(string: e.replacingOccurrences(of: "%s", with: enc))
    }
    public static func parse(_ data: Data, query: String, limit: Int = 4) -> [String] {
        guard let a = try? JSONSerialization.jsonObject(with: data) as? [Any], a.count > 1, let list = a[1] as? [String] else { return [] }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        var seen = Set<String>(), out: [String] = []
        for s in list where s.lowercased() != q && seen.insert(s.lowercased()).inserted {
            out.append(s); if out.count >= limit { break }
        }
        return out
    }
}
