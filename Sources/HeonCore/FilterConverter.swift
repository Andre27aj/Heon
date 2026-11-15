// Héon — bloqueur : conversion des listes au format Adblock Plus (EasyList, AdGuard…) en règles
// WebKit (WKContentRuleList). Le blocage se fait alors dans le moteur, sans script dans les pages.
// Gère : ||domaine^, |début, fin|, *, ^, @@exceptions, $third-party, $domain=, types de ressources,
// masquage d'éléments ## (général ou par site) et #@# (exceptions). Les règles trop exotiques
// ($redirect, $csp, regex /…/, :has-text…) sont ignorées : mieux vaut ne pas bloquer que tout casser.
import Foundation

public enum FilterConverter {
    public struct Result {
        public var json: String
        public var rules: Int
        public var skipped: Int
    }

    static let typeMap: [String: [String]] = [
        "script": ["script"], "image": ["image"], "stylesheet": ["style-sheet"], "font": ["font"], "media": ["media"],
        "xmlhttprequest": ["fetch"], "xhr": ["fetch"], "subdocument": ["child-document"], "frame": ["child-document"],
        "websocket": ["websocket"], "ping": ["ping"], "other": ["other"], "popup": ["popup"], "object": ["other"],
    ]
    static let ignoredOpts: Set<String> = ["match-case", "important", "~match-case", "all", "1p", "first-party", "3p", "strict1p", "strict3p"]
    static let unsupported: Set<String> = [
        "csp", "redirect", "redirect-rule", "removeparam", "rewrite", "replace", "generichide", "elemhide", "specifichide",
        "genericblock", "header", "permissions", "urltransform", "badfilter", "empty", "mp4", "inline-script", "inline-font", "jsonprune",
        "cookie", "stealth", "content", "extension", "network", "app", "referrerpolicy", "hls", "urlskip", "to", "method", "denyallow", "sitekey",
    ]

    static func isASCII(_ s: String) -> Bool { s.unicodeScalars.allSatisfy { $0.isASCII } }

    /// Motif ABP → expression régulière acceptée par WebKit (ni « | », ni « {n} »).
    static func regex(_ pattern: String) -> String? {
        var p = pattern
        var out = ""
        if p.hasPrefix("||") {
            p.removeFirst(2)
            out = "^[a-z][a-z0-9+.-]*://([^/?#]*\\.)?"
        } else if p.hasPrefix("|") {
            p.removeFirst()
            out = "^"
        }
        var endAnchor = false
        if p.hasSuffix("|") { p.removeLast(); endAnchor = true }
        let chars = Array(p)
        for (i, c) in chars.enumerated() {
            switch c {
            case "*": if !out.hasSuffix(".*") { out += ".*" }
            case "^":
                if i == chars.count - 1 { out += "([^a-z0-9_.%-].*)?$"; endAnchor = false }
                else { out += "[^a-z0-9_.%-]" }
            case ".", "+", "?", "(", ")", "[", "]", "{", "}", "\\", "$", "|": out += "\\" + String(c)
            default: out.append(c)
            }
        }
        if endAnchor { out += "$" }
        if out.isEmpty || out == "^" { return nil }
        // trop générique : bloquerait tout
        if out == ".*" || out.count < 3 { return nil }
        return out
    }

    static func domainList(_ s: String, sep: Character) -> (inc: [String], exc: [String])? {
        var inc: [String] = [], exc: [String] = []
        for d0 in s.split(separator: sep).map({ String($0).trimmingCharacters(in: .whitespaces).lowercased() }) where !d0.isEmpty {
            var d = d0
            let neg = d.hasPrefix("~")
            if neg { d.removeFirst() }
            if !isASCII(d) || d.contains("*") || d.contains("/") { continue }
            if d.hasSuffix(".") { d.removeLast() }
            if neg { exc.append("*" + d) } else { inc.append("*" + d) }
        }
        return (inc, exc)
    }

    static func safeSelector(_ s: String) -> Bool {
        if s.isEmpty || !isASCII(s) || s.count > 400 { return false }
        let bad = [":-abp-", ":has-text", ":contains", ":xpath", ":upward", ":remove", ":style", ":matches-css", ":matches-path", ":min-text-length",
                   ":watch-attr", ":nth-ancestor", ":if", ":others", "{", "}", ":matches-attr", ":matches-prop", ":remove-attr", ":remove-class", ":shadow"]
        return !bad.contains { s.contains($0) }
    }

    /// Convertit le texte d'une ou plusieurs listes. maxRules : limite de WebKit par liste (150 000).
    public static func convert(_ text: String, maxRules: Int = 140_000) -> Result {
        var block: [[String: Any]] = []
        var allow: [[String: Any]] = []
        var genericHide: [String] = []
        var genericHideExc: [String: [String]] = [:] // sélecteur -> domaines où il ne s'applique pas
        var siteHide: [String: [String]] = [:]       // "domaines inclus" -> sélecteurs
        var skipped = 0

        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("!") || line.hasPrefix("[") { continue }

            // ---- masquage d'éléments ----
            if let r = line.range(of: "#@#") {
                let sel = String(line[r.upperBound...])
                let doms = domainList(String(line[..<r.lowerBound]), sep: ",")?.inc ?? []
                if safeSelector(sel), !doms.isEmpty { genericHideExc[sel, default: []] += doms } else { skipped += 1 }
                continue
            }
            if line.contains("#?#") || line.contains("#$#") || line.contains("#%#") || line.contains("##+js") || line.contains("#$?#") { skipped += 1; continue }
            if let r = line.range(of: "##") {
                let sel = String(line[r.upperBound...])
                guard safeSelector(sel) else { skipped += 1; continue }
                let dpart = String(line[..<r.lowerBound])
                if dpart.isEmpty { genericHide.append(sel) }
                else if let d = domainList(dpart, sep: ","), !d.inc.isEmpty {
                    siteHide[d.inc.sorted().joined(separator: ","), default: []].append(sel)
                } else { skipped += 1 }
                continue
            }

            // ---- règles réseau ----
            var l = line
            let isException = l.hasPrefix("@@")
            if isException { l.removeFirst(2) }
            var opts: [String] = []
            if let d = l.lastIndex(of: "$"), !l.hasPrefix("/") || l.hasSuffix("$") == false {
                let o = String(l[l.index(after: d)...])
                if !o.isEmpty, o.range(of: "^[a-z0-9~_,=|.*-]+$", options: [.regularExpression, .caseInsensitive]) != nil {
                    opts = o.split(separator: ",").map { String($0).lowercased() }
                    l = String(l[..<d])
                }
            }
            if l.hasPrefix("/") && l.hasSuffix("/") && l.count > 2 { skipped += 1; continue }
            if !isASCII(l) { skipped += 1; continue }

            var trigger: [String: Any] = [:]
            var types: [String] = []
            var notTypes = Set<String>()
            var docException = false
            var ok = true
            for o in opts {
                let neg = o.hasPrefix("~")
                let name = neg ? String(o.dropFirst()) : o
                if name == "third-party" || name == "3p" { trigger["load-type"] = [neg ? "first-party" : "third-party"]; continue }
                if name == "first-party" || name == "1p" { trigger["load-type"] = [neg ? "third-party" : "first-party"]; continue }
                if name.hasPrefix("domain=") {
                    guard let d = domainList(String(name.dropFirst(7)), sep: "|") else { ok = false; break }
                    if !d.inc.isEmpty { trigger["if-domain"] = d.inc } else if !d.exc.isEmpty { trigger["unless-domain"] = d.exc }
                    continue
                }
                if name == "document" || name == "doc" {
                    if isException { docException = true } else { types.append("document") }
                    continue
                }
                if ignoredOpts.contains(name) { continue }
                if let t = typeMap[name] { if neg { t.forEach { notTypes.insert($0) } } else { types += t }; continue }
                if unsupported.contains(name) || name.contains("=") { ok = false; break }
                ok = false; break
            }
            if !ok { skipped += 1; continue }

            if docException {
                // @@||site^$document : tout le site est autorisé
                var host = l
                if host.hasPrefix("||") { host.removeFirst(2) }
                while host.hasSuffix("^") || host.hasSuffix("|") || host.hasSuffix("/") { host.removeLast() }
                if host.isEmpty || host.contains("*") || host.contains("/") { skipped += 1; continue }
                allow.append(["trigger": ["url-filter": ".*", "if-domain": ["*" + host.lowercased()]], "action": ["type": "ignore-previous-rules"]])
                continue
            }
            guard let rx = regex(l) else { skipped += 1; continue }
            trigger["url-filter"] = rx
            if !notTypes.isEmpty {
                let all = ["image", "style-sheet", "script", "font", "media", "fetch", "child-document", "websocket", "ping", "other"]
                types = all.filter { !notTypes.contains($0) }
            }
            if !types.isEmpty {
                var rt: [String] = []
                var ctx: [String] = []
                for t in Set(types) {
                    if t == "child-document" { rt.append("document"); ctx.append("child-frame") }
                    else if t == "document" { rt.append("document"); ctx.append("top-frame") }
                    else { rt.append(t) }
                }
                trigger["resource-type"] = Array(Set(rt)).sorted()
                if !ctx.isEmpty, rt.allSatisfy({ $0 == "document" }) { trigger["load-context"] = Array(Set(ctx)).sorted() }
            }
            let rule: [String: Any] = ["trigger": trigger, "action": ["type": isException ? "ignore-previous-rules" : "block"]]
            if isException { allow.append(rule) } else { block.append(rule) }
        }

        // masquage général : regroupé par paquets de sélecteurs
        var cosmetic: [[String: Any]] = []
        let plain = genericHide.filter { genericHideExc[$0] == nil }
        var i = 0
        while i < plain.count {
            let chunk = plain[i..<min(i + 400, plain.count)]
            cosmetic.append(["trigger": ["url-filter": ".*"], "action": ["type": "css-display-none", "selector": chunk.joined(separator: ", ")]])
            i += 400
        }
        for sel in genericHide where genericHideExc[sel] != nil {
            cosmetic.append(["trigger": ["url-filter": ".*", "unless-domain": Array(Set(genericHideExc[sel]!)).sorted()], "action": ["type": "css-display-none", "selector": sel]])
        }
        for (doms, sels) in siteHide.sorted(by: { $0.key < $1.key }) {
            var j = 0
            while j < sels.count {
                let chunk = sels[j..<min(j + 200, sels.count)]
                cosmetic.append(["trigger": ["url-filter": ".*", "if-domain": doms.split(separator: ",").map(String.init)],
                                 "action": ["type": "css-display-none", "selector": chunk.joined(separator: ", ")]])
                j += 200
            }
        }

        var all = block + cosmetic
        if all.count + allow.count > maxRules { all = Array(all.prefix(max(0, maxRules - allow.count))) }
        all += allow // les exceptions doivent venir après
        let data = (try? JSONSerialization.data(withJSONObject: all, options: [])) ?? Data("[]".utf8)
        return Result(json: String(data: data, encoding: .utf8) ?? "[]", rules: all.count, skipped: skipped)
    }

    /// Règles d'exception : le bloqueur coupé sur ces sites.
    public static func allowList(_ hosts: [String]) -> String {
        let doms = hosts.filter(isASCII).map { "*" + $0.lowercased() }
        if doms.isEmpty { return "[]" }
        let r: [[String: Any]] = [["trigger": ["url-filter": ".*", "if-top-url": doms.map { "^[a-z]+://([^/]*\\.)?" + NSRegularExpression.escapedPattern(for: String($0.dropFirst())) + "[:/]" }],
                                   "action": ["type": "ignore-previous-rules"]]]
        return String(data: try! JSONSerialization.data(withJSONObject: r), encoding: .utf8)!
    }
}

/// Catalogue des listes proposées (téléchargées depuis leurs sources officielles).
public struct BlockList: Hashable, Identifiable {
    public let id: String
    public let name: String
    public let kind: String // generic | cookies | privacy | regional
    public let url: String
    public let lang: String?
}

public enum BlockLists {
    public static let all: [BlockList] = [
        BlockList(id: "easylist", name: "EasyList", kind: "generic", url: "https://easylist.to/easylist/easylist.txt", lang: nil),
        BlockList(id: "adguard-base", name: "AdGuard Base", kind: "generic", url: "https://filters.adtidy.org/extension/safari/filters/2_optimized.txt", lang: nil),
        BlockList(id: "easyprivacy", name: "EasyPrivacy", kind: "privacy", url: "https://easylist.to/easylist/easyprivacy.txt", lang: nil),
        BlockList(id: "adguard-tracking", name: "AdGuard Tracking Protection", kind: "privacy", url: "https://filters.adtidy.org/extension/safari/filters/3_optimized.txt", lang: nil),
        BlockList(id: "fanboy-social", name: "EasyList Social", kind: "privacy", url: "https://easylist.to/easylist/fanboy-social.txt", lang: nil),
        BlockList(id: "adguard-social", name: "AdGuard Social", kind: "privacy", url: "https://filters.adtidy.org/extension/safari/filters/4_optimized.txt", lang: nil),
        BlockList(id: "easylist-cookie", name: "EasyList Cookie", kind: "cookies", url: "https://secure.fanboy.co.nz/fanboy-cookiemonster.txt", lang: nil),
        BlockList(id: "adguard-cookies", name: "AdGuard Cookie Notices", kind: "cookies", url: "https://filters.adtidy.org/extension/safari/filters/18_optimized.txt", lang: nil),
        BlockList(id: "adguard-annoyances", name: "AdGuard Popups", kind: "cookies", url: "https://filters.adtidy.org/extension/safari/filters/19_optimized.txt", lang: nil),
        BlockList(id: "liste-fr", name: "Liste FR", kind: "regional", url: "https://easylist-downloads.adblockplus.org/liste_fr.txt", lang: "fr"),
        BlockList(id: "adguard-fr", name: "AdGuard Français", kind: "regional", url: "https://filters.adtidy.org/extension/safari/filters/16_optimized.txt", lang: "fr"),
        BlockList(id: "easylist-de", name: "EasyList Germany", kind: "regional", url: "https://easylist.to/easylistgermany/easylistgermany.txt", lang: "de"),
        BlockList(id: "easylist-it", name: "EasyList Italy", kind: "regional", url: "https://easylist-downloads.adblockplus.org/easylistitaly.txt", lang: "it"),
        BlockList(id: "easylist-es", name: "EasyList Spanish", kind: "regional", url: "https://easylist-downloads.adblockplus.org/easylistspanish.txt", lang: "es"),
        BlockList(id: "easylist-nl", name: "EasyList Dutch", kind: "regional", url: "https://easylist-downloads.adblockplus.org/easylistdutch.txt", lang: "nl"),
        BlockList(id: "adguard-ja", name: "AdGuard Japanese", kind: "regional", url: "https://filters.adtidy.org/extension/safari/filters/7_optimized.txt", lang: "ja"),
    ]

    /// Choix par défaut : pubs + traqueurs + bandeaux de cookies, et la liste de la langue du Mac.
    public static func defaults(lang: String) -> [String] {
        var ids = ["easylist", "easyprivacy", "easylist-cookie", "adguard-cookies"]
        if let r = all.first(where: { $0.kind == "regional" && $0.lang == lang }) { ids.append(r.id) }
        return ids
    }
}
