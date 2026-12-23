// Héon — fonctions IA reprises d'Arc et de Dia :
//  · aperçu d'un lien (⇧ au survol) : la page est lue par Héon et résumée en quelques lignes, sans l'ouvrir ;
//  · titres courts : les nouveaux onglets reçoivent un titre clair de 2 à 5 mots (sans toucher aux titres renommés) ;
//  · « Cherche pour moi » : Héon cherche sur le web, lit les meilleurs résultats et répond en citant ses sources ;
//  · mémoire : l'IA retient ce que l'utilisateur lui demande de retenir (liste visible et effaçable dans Réglages › IA).
import AppKit
import HeonCore

// MARK: - Lire une page sans l'ouvrir (texte brut, sans cookies)
enum WebText {
    struct Page { var url: String; var title: String; var text: String }
    static let agent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral   // ni cookies ni cache : rien de l'utilisateur n'est envoyé
        c.timeoutIntervalForRequest = 10; c.timeoutIntervalForResource = 15
        c.httpAdditionalHeaders = ["User-Agent": agent, "Accept-Language": I18n.lang == "en" ? "en,fr;q=0.8" : "fr-FR,fr;q=0.9,en;q=0.7"]
        return URLSession(configuration: c)
    }()

    static func fetchHTML(_ url: URL) async throws -> (String, URL) {
        let (d, r) = try await session.data(from: url)
        guard let h = r as? HTTPURLResponse, (200..<400).contains(h.statusCode) else { throw URLError(.badServerResponse) }
        let type = (h.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        guard type.isEmpty || type.contains("html") || type.contains("text") else { throw URLError(.cannotDecodeContentData) }
        let data = d.prefix(3_000_000)
        let s = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        return (s, h.url ?? url)
    }

    static func fetch(_ url: URL, limit: Int = 12000) async throws -> Page {
        let (html, final) = try await fetchHTML(url)
        return Page(url: final.absoluteString, title: title(html), text: String(text(html).prefix(limit)))
    }

    static func title(_ html: String) -> String {
        for p in ["<meta[^>]+property=[\"']og:title[\"'][^>]+content=[\"']([^\"']+)", "(?is)<title[^>]*>(.*?)</title>"] {
            if let r = html.range(of: p, options: .regularExpression) {
                let m = String(html[r]).replacingOccurrences(of: p, with: "$1", options: .regularExpression)
                let t = entities(m).trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { return String(t.prefix(200)) }
            }
        }
        return ""
    }

    /// Texte lisible d'une page : description, puis le contenu principal (<article>/<main> si présent).
    static func text(_ html: String) -> String {
        var h = html
        for tag in ["script", "style", "noscript", "svg", "template", "iframe", "nav", "footer", "header", "aside", "form"] {
            h = h.replacingOccurrences(of: "(?is)<\(tag)\\b[^>]*>.*?</\(tag)>", with: " ", options: .regularExpression)
        }
        h = h.replacingOccurrences(of: "(?s)<!--.*?-->", with: " ", options: .regularExpression)
        var desc = ""
        if let r = html.range(of: "<meta[^>]+(name|property)=[\"'](og:)?description[\"'][^>]+content=[\"']([^\"']+)", options: [.regularExpression, .caseInsensitive]) {
            desc = entities(String(html[r]).replacingOccurrences(of: "(?is).*content=[\"']", with: "", options: .regularExpression))
        }
        for main in ["article", "main"] {
            if let r = h.range(of: "(?is)<\(main)\\b[^>]*>.*</\(main)>", options: .regularExpression), h[r].count > 800 { h = String(h[r]); break }
        }
        h = h.replacingOccurrences(of: "(?i)<(br|/p|/div|/li|/h[1-6]|/tr|/section|/article)\\b[^>]*>", with: "\n", options: .regularExpression)
        h = h.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        h = entities(h)
        h = h.replacingOccurrences(of: "[ \\t\u{a0}]+", with: " ", options: .regularExpression)
        h = h.replacingOccurrences(of: "\\s*\\n\\s*(\\n\\s*)+", with: "\n", options: .regularExpression)
        let body = h.trimmingCharacters(in: .whitespacesAndNewlines)
        return desc.isEmpty ? body : desc + "\n\n" + body
    }

    static func entities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var o = s
        for (k, v) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&rsquo;", "’"), ("&lsquo;", "‘"),
                       ("&ldquo;", "“"), ("&rdquo;", "”"), ("&hellip;", "…"), ("&mdash;", "—"), ("&ndash;", "–"), ("&eacute;", "é"), ("&egrave;", "è"),
                       ("&agrave;", "à"), ("&ccedil;", "ç"), ("&ecirc;", "ê"), ("&ocirc;", "ô"), ("&euro;", "€")] { o = o.replacingOccurrences(of: k, with: v) }
        // &#233; et &#xE9;
        while let r = o.range(of: "&#(x[0-9a-fA-F]+|[0-9]+);", options: .regularExpression) {
            let code = String(o[r].dropFirst(2).dropLast())
            let n = code.hasPrefix("x") ? UInt32(code.dropFirst(), radix: 16) : UInt32(code)
            o.replaceSubrange(r, with: n.flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? " ")
        }
        return o.replacingOccurrences(of: "&amp;", with: "&")
    }
}

// MARK: - Aperçu d'un lien (⇧ au survol)
@MainActor
enum LinkPreview {
    private static var cache: [String: String] = [:]
    /// Résume la page du lien ; le texte arrive en morceaux (`push`), puis `done`.
    static func summarize(_ href: String, push: @escaping @MainActor (String, Bool, String?) -> Void) {
        guard let u = URL(string: href), u.scheme?.hasPrefix("http") == true else { return push("", true, T("Lien non pris en charge.")) }
        if let c = cache[href] { return push(c, true, nil) }
        Task { @MainActor in
            do {
                let p = try await WebText.fetch(u, limit: 9000)
                guard p.text.count > 80 else { return push("", true, T("Cette page ne se lit pas sans l’ouvrir (application web ou connexion requise).")) }
                let fr = I18n.lang != "en"
                let system = "You write link previews in a web browser. In \(fr ? "French" : "English"), give: one sentence saying what this page is, then 2 to 4 short bullet points (•) with the key information a reader would want before opening it (facts, prices, dates, conclusions). No preamble, no Markdown headings, no bold."
                var acc = ""
                try await AI.shared.stream(system: system, messages: [(role: "user", content: "Title: \(p.title)\nURL: \(p.url)\n\n\(p.text)")]) { d in
                    acc += d; push(d, false, nil)
                }
                if !acc.isEmpty { cache[href] = acc; if cache.count > 200 { cache.removeAll() } }
                push("", true, nil)
            } catch { push("", true, error is URLError ? T("Page injoignable.") : error.localizedDescription) }
        }
    }
}

// MARK: - Titres courts écrits par l'IA (nouveaux onglets)
@MainActor
enum AITitles {
    private static let file = "ai-titles.json"
    // Clé = adresse + titre de la page : si la page change de titre, l'ancien titre court ne s'applique plus
    // (avant, la clé était l'adresse seule : un titre IA périmé restait affiché pour toujours).
    // Les anciennes entrées (adresse seule) sont ignorées et retirées au chargement.
    private static let sep = "\u{1F}"
    static func key(_ url: String, _ pageTitle: String) -> String { url + sep + pageTitle }
    private static var byURL: [String: String] = (JSONFile.read([String: String].self, file) ?? [:]).filter { $0.key.contains(sep) }
    private static var pending: [String: (url: String, title: String)] = [:]   // clé → adresse et titre de la page
    private static var asked = Set<String>()
    private static var timer: Timer?

    /// Titre court déjà connu pour cette adresse (nil sinon, ou si la fonction est coupée).
    static func title(for url: String, pageTitle: String) -> String? {
        guard Store.shared.settings.aiShortTitles, Store.shared.settings.aiEnabled else { return nil }
        return cached(url: url, pageTitle: pageTitle)
    }
    /// Recherche seule (sans les réglages) : sert aussi à l'auto-test.
    static func cached(url: String, pageTitle: String) -> String? { byURL[key(url, pageTitle)] }
    static func storeForTest(url: String, pageTitle: String, short: String) { byURL[key(url, pageTitle)] = short }

    /// Une page a fini de charger : son titre partira avec les suivants (un seul appel toutes les quelques secondes).
    static func noteLoaded(tabId: String) {
        let st = Store.shared.settings
        guard st.aiShortTitles, st.aiEnabled, AI.shared.available, let t = Store.shared.tab(tabId),
              t.customTitle?.isEmpty ?? true, t.url.hasPrefix("http"), !t.title.isEmpty, byURL[key(t.url, t.title)] == nil, !asked.contains(key(t.url, t.title)),
              !(Store.shared.space(Store.shared.state.spaceOf(tabId))?.isPrivate ?? false) else { return }
        // titre déjà court : rien à faire
        if t.title.count <= 28 { return }
        pending[key(t.url, t.title)] = (t.url, t.title)
        asked.insert(key(t.url, t.title))
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { _ in MainActor.assumeIsolated { flush() } }
    }

    private static func flush() {
        let batch = Array(pending.prefix(20)); pending.removeAll()
        guard !batch.isEmpty else { return }
        let list = batch.enumerated().map { "\($0.offset): \($0.element.value.title) — \($0.element.value.url)" }.joined(separator: "\n")
        Task { @MainActor in
            guard let a = try? await AI.shared.complete(system: "Give each browser tab a short, clear title of 2 to 5 words, in the language of the page, keeping the most useful words (site or subject first; e.g. \"Gmail – Facture EDF\", \"Vélo électrique – comparatif\"). Reply with JSON only: {\"titles\":{\"<index>\":\"title\"}}.", user: list, maxTokens: 1500),
                  let s = a.firstIndex(of: "{"), let e = a.lastIndex(of: "}"), s < e,
                  let j = (try? JSONSerialization.jsonObject(with: Data(a[s...e].utf8))) as? [String: Any],
                  let titles = j["titles"] as? [String: String] else { return }
            for (k, v) in titles {
                guard let i = Int(k), batch.indices.contains(i) else { continue }
                let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty, t.count <= 60 { byURL[batch[i].key] = t }
            }
            if byURL.count > 1500 { byURL = Dictionary(uniqueKeysWithValues: byURL.suffix(1000).map { ($0.key, $0.value) }) }
            JSONFile.write(byURL, file)
            Store.shared.mutate { _ in }   // la barre latérale se redessine
        }
    }
    static func clear() { byURL = [:]; asked = []; JSONFile.write(byURL, file); Store.shared.mutate { _ in } }
}

// MARK: - Mémoire de l'IA
struct AIMemoryItem: Codable, Identifiable, Equatable { var id: String; var text: String; var createdAt: Millis }

@MainActor
enum AIMemory {
    private static let file = "ai-memory.json"
    static private(set) var items: [AIMemoryItem] = JSONFile.read([AIMemoryItem].self, file) ?? []
    static var enabled: Bool { Store.shared.settings.aiMemory }

    static func add(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count < 400, !items.contains(where: { $0.text.caseInsensitiveCompare(t) == .orderedSame }) else { return }
        items.append(AIMemoryItem(id: uid("m_"), text: t, createdAt: nowMs()))
        if items.count > 200 { items.removeFirst(items.count - 200) }
        save()
    }
    /// Oublie ce qui correspond à la demande (tous les mots importants présents). Renvoie ce qui a été oublié.
    @discardableResult
    static func forget(_ what: String) -> [String] {
        let words = what.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 4 }
        guard !words.isEmpty else { return [] }
        let gone = items.filter { m in let l = m.text.lowercased(); return words.allSatisfy { l.contains($0) } }
        items.removeAll { gone.contains($0) }
        save()
        return gone.map(\.text)
    }
    static func remove(_ id: String) { items.removeAll { $0.id == id }; save() }
    static func clear() { items = []; save() }
    private static func save() { JSONFile.write(items, file) }

    /// Consignes ajoutées à la conversation (rien dans un espace privé, rien si la mémoire est coupée).
    static func prompt(privateMode: Bool) -> String {
        guard enabled, !privateMode else { return "" }
        var s = "\n\nMemory: you can remember things about the user across conversations."
        if !items.isEmpty { s += " What you know about the user (use it when relevant, don't recite it):\n" + items.map { "- " + $0.text }.joined(separator: "\n") }
        s += "\nWhen the user asks you to remember something, or clearly states a lasting fact or preference about themselves (name, language, job, tastes, how they like answers), add at the very end of your reply <remember>the fact, short, in the third person, in the user's language</remember>. When they ask you to forget something, add <forget>a few words identifying it</forget>. Never mention these tags or this mechanism; don't use them for passing details of the current task."
        return s
    }

    /// Filtre du flux : le texte est transmis tel quel, sauf les balises <remember>/<forget> (gardées pour la fin).
    final class Filter {
        private var hold = ""
        private var cut = false
        private(set) var full = ""
        private static let tags = ["<remember>", "<forget>"]
        /// Renvoie ce qui peut être affiché maintenant.
        func feed(_ d: String) -> String {
            full += d
            if cut { return "" }
            hold += d
            if let r = Self.tags.compactMap({ hold.range(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) {
                cut = true
                let out = String(hold[..<r.lowerBound]); hold = ""
                return out
            }
            // garde la fin si elle peut être le début d'une balise
            if let lt = hold.lastIndex(of: "<") {
                let tail = String(hold[lt...])
                if Self.tags.contains(where: { $0.hasPrefix(tail) }) { let out = String(hold[..<lt]); hold = tail; return out }
            }
            let out = hold; hold = ""
            return out
        }
        func finish() -> String { if cut { return "" }; let o = hold; hold = ""; return o }
        /// Le texte à garder (sans balises) et les faits à retenir / oublier.
        var parsed: (text: String, remember: [String], forget: [String]) {
            func grab(_ tag: String) -> [String] {
                var out: [String] = []
                var s = full[...]
                while let a = s.range(of: "<\(tag)>") {
                    let rest = s[a.upperBound...]
                    let b = rest.range(of: "</\(tag)>")
                    out.append(String(rest[..<(b?.lowerBound ?? rest.endIndex)]).trimmingCharacters(in: .whitespacesAndNewlines))
                    s = b.map { rest[$0.upperBound...] } ?? ""
                }
                return out.filter { !$0.isEmpty }
            }
            let text = full.replacingOccurrences(of: "(?s)<(remember|forget)>.*?(</\\1>|$)", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (text, grab("remember"), grab("forget"))
        }
    }
}

// MARK: - « Cherche pour moi » : recherche web, lecture des résultats, réponse sourcée
enum WebSearch {
    struct Result { var title: String; var url: String }

    /// Résultats de DuckDuckGo (version HTML, sans compte ni cookie), publicités exclues.
    static func search(_ q: String, max: Int = 6) async throws -> [Result] {
        var c = URLComponents(string: "https://html.duckduckgo.com/html/")!
        c.queryItems = [URLQueryItem(name: "q", value: q), URLQueryItem(name: "kl", value: I18n.lang == "en" ? "us-en" : "fr-fr")]
        let (html, _) = try await WebText.fetchHTML(c.url!)
        return parse(html, max: max)
    }

    static func parse(_ html: String, max: Int) -> [Result] {
        var out: [Result] = []
        guard let re = try? NSRegularExpression(pattern: "<a[^>]+class=\"result__a\"[^>]+href=\"([^\"]+)\"[^>]*>(.*?)</a>", options: [.dotMatchesLineSeparators]) else { return [] }
        for m in re.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let hr = Range(m.range(at: 1), in: html), let tr = Range(m.range(at: 2), in: html) else { continue }
            var href = WebText.entities(String(html[hr]))
            if href.hasPrefix("//") { href = "https:" + href }
            // lien de redirection de DuckDuckGo : la vraie adresse est dans « uddg » (y.js = publicité, écartée)
            if let u = URLComponents(string: href), u.host?.hasSuffix("duckduckgo.com") == true {
                guard u.path == "/l/", let real = u.queryItems?.first(where: { $0.name == "uddg" })?.value else { continue }
                href = real
            }
            guard href.hasPrefix("http"), !out.contains(where: { $0.url == href }) else { continue }
            let title = WebText.entities(String(html[tr]).replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
            out.append(Result(title: title.trimmingCharacters(in: .whitespacesAndNewlines), url: href))
            if out.count >= max { break }
        }
        return out
    }

    /// Lit les résultats en parallèle (les pages trop lentes ou vides sont laissées de côté).
    static func read(_ results: [Result], keep: Int = 4) async -> [AIChatPage] {
        await withTaskGroup(of: (Int, AIChatPage?).self) { g in
            for (i, r) in results.enumerated() {
                g.addTask {
                    guard let u = URL(string: r.url), let p = try? await WebText.fetch(u, limit: 7000), p.text.count > 300 else { return (i, nil) }
                    return (i, AIChatPage(title: p.title.isEmpty ? r.title : p.title, url: r.url, host: URLs.hostOf(r.url), text: p.text))
                }
            }
            var got: [(Int, AIChatPage)] = []
            for await (i, p) in g { if let p { got.append((i, p)) } }
            return got.sorted { $0.0 < $1.0 }.prefix(keep).map(\.1)
        }
    }
}

// MARK: - Traduction de page (⌥⌘T) : la page envoie ses textes par lots, l'IA les renvoie traduits dans le même ordre
@MainActor
enum PageTranslate {
    private static var cache: [String: String] = [:]   // « langue|texte » → traduction (en mémoire seulement)

    static func system(_ to: String) -> String {
        let lang = to == "en" ? "English" : "French"
        return """
        You translate the text of a web page into \(lang). The user sends a JSON array of strings: separate text fragments \
        of the same page, in reading order. Reply with ONLY a JSON array of exactly the same length, where item i is the \
        translation of item i. Never merge, split, drop or reorder items. Keep punctuation, numbers, URLs, emoji and symbols. \
        If a fragment is already in \(lang), or is a name, a brand or code, return it unchanged. No comments, no Markdown.
        """
    }

    /// Lit le tableau JSON renvoyé par l'IA (même entouré de texte ou d'un bloc ```json).
    static func parse(_ reply: String, count: Int) -> [String]? {
        guard let a = reply.firstIndex(of: "["), let b = reply.lastIndex(of: "]"), a < b,
              let arr = try? JSONSerialization.jsonObject(with: Data(reply[a...b].utf8)) as? [Any], arr.count == count else { return nil }
        return arr.map { ($0 as? String) ?? "\($0)" }
    }

    /// Traduit les textes ; nil seulement si l'IA ne répond pas du tout.
    static func translate(_ texts: [String], to: String, depth: Int = 0) async -> [String]? {
        var out = texts.map { cache["\(to)|\($0)"] }
        let todo = out.indices.filter { out[$0] == nil }
        if todo.isEmpty { return out.map { $0 ?? "" } }
        let ask = todo.map { texts[$0] }
        let json = String(decoding: (try? JSONSerialization.data(withJSONObject: ask)) ?? Data("[]".utf8), as: UTF8.self)
        guard let reply = try? await AI.shared.complete(system: system(to), user: json, effort: "low", maxTokens: 8000) else { return nil }
        if let got = parse(reply, count: ask.count) {
            for (k, i) in todo.enumerated() { out[i] = got[k]; cache["\(to)|\(texts[i])"] = got[k] }
        } else if ask.count > 1, depth < 4 {
            // mauvais nombre d'éléments : on coupe le lot en deux
            let half = ask.count / 2
            let a = await translate(Array(ask[..<half]), to: to, depth: depth + 1)
            let b = await translate(Array(ask[half...]), to: to, depth: depth + 1)
            let got = (a ?? Array(ask[..<half])) + (b ?? Array(ask[half...]))
            for (k, i) in todo.enumerated() { out[i] = got[k] }
        } else {
            for i in todo { out[i] = texts[i] }     // laissé tel quel
        }
        if cache.count > 20_000 { cache.removeAll() }
        return out.map { $0 ?? "" }
    }
}
