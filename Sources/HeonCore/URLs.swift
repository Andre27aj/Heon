// Héon — adresses : saisie → URL, hôte, équivalence, liens nettoyés.
import Foundation

public enum URLs {
    static let schemeRE = try! NSRegularExpression(pattern: "^(https?|file|about|data|view-source|ftp|blob|mailto|heon):", options: .caseInsensitive)
    static let localRE = try! NSRegularExpression(pattern: "^(localhost|127\\.0\\.0\\.1|\\[::1\\]|(\\d{1,3}\\.){3}\\d{1,3})(:\\d+)?([/?#].*)?$", options: .caseInsensitive)
    static let domainRE = try! NSRegularExpression(pattern: "^[^\\s/?#]+\\.[a-z][a-z0-9-]{1,62}\\.?(:\\d+)?([/?#].*)?$", options: .caseInsensitive)

    static func m(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// Texte tapé → adresse (ou recherche avec le moteur choisi).
    public static func toUrl(_ input: String, engine: String = "google") -> (url: String, search: Bool)? {
        let q = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return nil }
        if m(schemeRE, q) { return (q, false) }
        if m(localRE, q) { return ("http://" + q, false) }
        if !q.contains(where: { $0.isWhitespace }), m(domainRE, q) { return ("https://" + q, false) }
        let e = Engines.get(engine)
        let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed) ?? q
        return (e.url.replacingOccurrences(of: "%s", with: enc), true)
    }

    public static func hostOf(_ url: String) -> String {
        guard let h = URLComponents(string: url)?.host else { return "" }
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    public static func faviconFor(_ url: String) -> String {
        let h = hostOf(url)
        return h.isEmpty ? "" : "https://www.google.com/s2/favicons?domain=\(h)&sz=64"
    }

    /// Deux URLs « équivalentes » pour un onglet épinglé (on ignore le fragment et le / final).
    public static func sameish(_ a: String, _ b: String) -> Bool {
        func norm(_ u: String) -> String {
            guard let c = URLComponents(string: u), let h = c.host else { return u.lowercased() }
            var p = c.path
            while p.hasSuffix("/") { p.removeLast() }
            let host = h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
            return (host + p + (c.query.map { "?" + $0 } ?? "")).lowercased()
        }
        return norm(a) == norm(b)
    }

    /// `host` est `rule` ou un de ses sous-domaines.
    public static func hostMatches(_ host: String, _ rule: String) -> Bool {
        let h = host.lowercased(), r = rule.lowercased().replacingOccurrences(of: "www.", with: "")
        let hh = h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
        return hh == r || hh.hasSuffix("." + r)
    }

    // Paramètres de pistage retirés des liens (utm_*, fbclid, gclid…)
    static let trackers: Set<String> = [
        "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "msclkid", "mc_cid", "mc_eid", "yclid", "_hsenc", "_hsmi",
        "igshid", "si", "mkt_tok", "oly_anon_id", "oly_enc_id", "vero_id", "rb_clickid", "s_cid", "twclid", "ttclid", "srsltid",
    ]
    /// Adresse à copier/partager : sans les paramètres de pistage (inchangée sinon).
    public static func shareable(_ s: String) -> String {
        guard let u = URL(string: s), u.scheme?.hasPrefix("http") == true, let c = cleaned(u) else { return s }
        return c.absoluteString
    }
    public static func cleaned(_ url: URL) -> URL? {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false), let items = c.queryItems, !items.isEmpty else { return nil }
        let host = (c.host ?? "").lowercased()
        let kept = items.filter { item in
            let n = item.name.lowercased()
            if n.hasPrefix("utm_") { return false }
            if n == "si" && !(host.hasSuffix("youtube.com") || host.hasSuffix("youtu.be") || host.hasSuffix("spotify.com")) { return true }
            return !trackers.contains(n)
        }
        if kept.count == items.count { return nil }
        c.queryItems = kept.isEmpty ? nil : kept
        return c.url
    }
}

extension CharacterSet {
    static let urlQueryValueAllowed: CharacterSet = {
        var s = CharacterSet.urlQueryAllowed
        s.remove(charactersIn: "&+=?#")
        return s
    }()
}
