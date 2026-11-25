// Héon — l'IA dans un onglet (heon-ai://chat/<id>) : page locale (Resources/ai.html), réponse affichée au fil de l'eau.
// Les conversations sont gardées dans ai-chats.json (jamais celles d'un espace privé).
// Seules les pages heon-ai:// peuvent parler à l'API locale (un site ne peut ni lire l'historique ni utiliser l'IA).
import AppKit
import WebKit
import HeonCore

struct AIChatMessage: Codable { var role: String; var content: String; var error: Bool? = nil }
struct AIChatPage: Codable { var title: String; var url: String; var host: String; var text: String }
struct AIChat: Codable {
    var id: String
    var title: String
    var createdAt: Millis
    var page: AIChatPage?
    var messages: [AIChatMessage]
    var privateMode: Bool? = nil
    var browse: Bool? = nil            // « Cherche pour moi » : Héon cherche et lit des pages avant de répondre
    var sources: [AIChatPage]? = nil   // pages lues (gardées pour les questions suivantes)
}

enum AIChats {
    private static let file = "ai-chats.json"
    nonisolated(unsafe) private static var all: [String: AIChat] = {
        var d: [String: AIChat] = [:]
        for c in JSONFile.read([AIChat].self, file) ?? [] { d[c.id] = c }
        return d
    }()
    static func get(_ id: String) -> AIChat? { all[id] }
    static func put(_ c: AIChat) { all[c.id] = c; save() }
    private static func save() {
        let keep = all.values.filter { $0.privateMode != true }.sorted { $0.createdAt > $1.createdAt }.prefix(100)
        JSONFile.write(Array(keep), file)
    }
    /// Nouvelle conversation (avec une première question, et la page si c'est « demander à la page »).
    static func create(question: String?, page: AIChatPage?, privateMode: Bool, browse: Bool = false) -> AIChat {
        let q = question?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = !q.isEmpty ? String(q.prefix(60)) : page.map { T("IA · {0}", $0.title.isEmpty ? $0.host : $0.title) } ?? T("Nouvelle conversation")
        let id = "c_" + String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(16))
        let c = AIChat(id: id, title: title, createdAt: nowMs(), page: page,
                       messages: q.isEmpty ? [] : [AIChatMessage(role: "user", content: q)], privateMode: privateMode ? true : nil,
                       browse: browse ? true : nil)
        put(c)
        return c
    }
    static func url(_ id: String) -> String { "heon-ai://chat/\(id)" }
}

// MARK: - Le schéma heon-ai:// (page, historique, réponse en flux)
final class AIScheme: NSObject, WKURLSchemeHandler {
    static let shared = AIScheme()
    private var running: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var byChat: [String: ObjectIdentifier] = [:]

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return fail(task, 400) }
        // tout sous heon-ai://chat/ (une seule origine : la page peut appeler l'API)
        guard url.host == "chat" else { return fail(task, 404) }
        var path = url.path.split(separator: "/").map(String.init)
        let api = path.first == "api"
        if api { path.removeFirst() }
        // l'API seulement depuis une page heon-ai://
        if api, task.request.mainDocumentURL?.scheme != "heon-ai" { return fail(task, 403) }
        switch (api ? "api" : "page", path.first ?? "") {
        case ("page", "new"):
            // nouvelle conversation dans le même onglet
            let priv = (webView as? HeonWebView)?.privateMode ?? false
            let c = AIChats.create(question: nil, page: nil, privateMode: priv)
            respond(task, Data("<meta http-equiv=refresh content=\"0;url=\(AIChats.url(c.id))\">".utf8), "text/html")
        case ("page", let id):
            guard AIChats.get(id) != nil else { return respond(task, Data(Self.missing.utf8), "text/html") }
            respond(task, Data(Paths.resourceText("ai.html").utf8), "text/html")
        case ("api", "history"):
            let id = path.count > 1 ? path[1] : ""
            guard let c = AIChats.get(id) else { return respond(task, Data("{}".utf8), "application/json") }
            var j: [String: Any] = ["title": c.title, "model": AI.shared.modelLabel,
                                    "messages": c.messages.map { m -> [String: Any] in
                                        var d: [String: Any] = ["role": m.role, "content": m.content]
                                        if m.error == true { d["error"] = true }
                                        return d
                                    }]
            if let p = c.page { j["page"] = ["title": p.title, "url": p.url, "host": p.host] }
            if c.browse == true { j["browse"] = true }
            respond(task, (try? JSONSerialization.data(withJSONObject: j)) ?? Data("{}".utf8), "application/json")
        case ("api", "stop"):
            let id = path.count > 1 ? path[1] : ""
            if let k = byChat[id] { running[k]?.cancel() }
            respond(task, Data("{}".utf8), "application/json")
        case ("api", "send"):
            send(task)
        default:
            fail(task, 404)
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        running.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }

    private func send(_ task: any WKURLSchemeTask) {
        // heon-ai://chat/api/send/<id>?text=…&retry=1
        guard let url = task.request.url else { return fail(task, 400) }
        let path = url.path.split(separator: "/").map(String.init).filter { $0 != "api" }
        let q = Dictionary(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.map { ($0.name, $0.value ?? "") } ?? [], uniquingKeysWith: { a, _ in a })
        guard path.count > 1, var chat = AIChats.get(path[1]) else { return fail(task, 404) }
        let id = path[1]
        if q["retry"] == "1", chat.messages.last?.role == "assistant" { chat.messages.removeLast() }
        if let t = q["text"]?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            chat.messages.append(AIChatMessage(role: "user", content: t))
            if chat.messages.filter({ $0.role == "user" }).count == 1, chat.page == nil { chat.title = String(t.prefix(60)) }
        }
        guard chat.messages.last?.role == "user" else { return fail(task, 400) }
        AIChats.put(chat)
        let r = HTTPURLResponse(url: task.request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                headerFields: ["Content-Type": "text/plain; charset=utf-8", "Cache-Control": "no-store"])!
        task.didReceive(r)
        let key = ObjectIdentifier(task)
        byChat[id] = key
        let history = chat.messages.filter { $0.error != true }.map { (role: $0.role, content: $0.content) }
        let priv = chat.privateMode == true
        running[key] = Task { @MainActor in
            var chat = chat
            var shown = ""          // ce qui a été affiché (et sera gardé dans l'historique)
            var failed = false
            func emit(_ t: String) { guard !t.isEmpty, self.running[key] != nil else { return }; shown += t; task.didReceive(Data(t.utf8)) }
            let filter = AIMemory.Filter()
            do {
                // « Cherche pour moi » : la première fois, recherche puis lecture des pages
                if chat.browse == true, chat.sources == nil, let q = chat.messages.last?.content {
                    emit("> 🔎 " + T("Recherche sur le web…") + "\n")
                    let results = try await WebSearch.search(q)
                    try Task.checkCancellation()
                    let pages = await WebSearch.read(results)
                    try Task.checkCancellation()
                    chat.sources = pages
                    if var c = AIChats.get(id) { c.sources = pages; AIChats.put(c) }
                    emit(pages.isEmpty ? "> " + T("Aucune page lisible trouvée : réponse de mémoire.") + "\n\n"
                         : "> " + T("{0} pages lues : {1}", pages.count, pages.map(\.host).joined(separator: ", ")) + "\n\n")
                }
                let system = Self.system(for: chat)
                try await AI.shared.stream(system: system, messages: history) { delta in
                    guard self.running[key] != nil else { return }
                    emit(filter.feed(delta))
                }
                emit(filter.finish())
                // sources citées, en liens
                if chat.browse == true, let src = chat.sources, !src.isEmpty, history.filter({ $0.role == "user" }).count == 1 {
                    emit("\n\n**" + T("Sources") + "**\n" + src.enumerated().map { "\($0.offset + 1). [\($0.element.title.isEmpty ? $0.element.host : $0.element.title)](\($0.element.url))" }.joined(separator: "\n"))
                }
                // mémoire : ce que l'IA a retenu ou oublié, signalé sous la réponse
                if !priv, AIMemory.enabled {
                    let p = filter.parsed
                    for f in p.remember { AIMemory.add(f); emit("\n\n> 🧠 " + T("Retenu : {0}", f)) }
                    for f in p.forget { let g = AIMemory.forget(f); if !g.isEmpty { emit("\n\n> 🧠 " + T("Oublié : {0}", g.joined(separator: " · "))) } }
                }
            } catch is CancellationError {
            } catch {
                failed = true
                let msg = error.localizedDescription
                if self.running[key] != nil { task.didReceive(Data(("\u{0}" + msg).utf8)) }
                shown = msg
            }
            if self.running[key] != nil { task.didFinish() }
            self.running[key] = nil
            if self.byChat[id] == key { self.byChat[id] = nil }
            guard var c = AIChats.get(id), !shown.isEmpty else { return }
            c.messages.append(AIChatMessage(role: "assistant", content: shown, error: failed ? true : nil))
            AIChats.put(c)
        }
    }

    private static func system(for c: AIChat) -> String {
        let lang = I18n.lang == "en" ? "English" : "the user's language"
        var s = "You are Héon's assistant, inside the user's web browser. Answer in \(lang), clearly and concisely, using Markdown (short paragraphs, bullet points, code blocks) when it helps."
        if let p = c.page {
            s += "\n\nThe user is asking about this web page. Base your answers on its text; say so when the page doesn't contain the answer.\nTitle: \(p.title)\nURL: \(p.url)\n<page>\n\(p.text)\n</page>"
        }
        if c.browse == true {
            let src = c.sources ?? []
            if src.isEmpty {
                s += "\n\nThe web search found nothing readable: answer from your own knowledge and say that you couldn't check online sources."
            } else {
                s += "\n\nHéon searched the web for the user and read these pages. Answer the question from them: synthesize (don't summarize each page), compare when useful, give concrete facts, and cite sources inline as [1], [2]… matching the numbers below. Say when sources disagree or don't answer. Don't add a source list at the end (Héon adds it)."
                for (i, p) in src.enumerated() { s += "\n\n<source n=\"\(i + 1)\" title=\"\(p.title)\" url=\"\(p.url)\">\n\(p.text)\n</source>" }
            }
        }
        s += AIMemory.prompt(privateMode: c.privateMode == true)
        return s
    }
    private func respond(_ task: any WKURLSchemeTask, _ data: Data, _ type: String) {
        let r = HTTPURLResponse(url: task.request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                headerFields: ["Content-Type": type + "; charset=utf-8", "Cache-Control": "no-store"])!
        task.didReceive(r); task.didReceive(data); task.didFinish()
    }
    private func fail(_ task: any WKURLSchemeTask, _ code: Int) {
        let r = HTTPURLResponse(url: task.request.url ?? URL(string: "heon-ai://x")!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: nil)!
        task.didReceive(r); task.didReceive(Data()); task.didFinish()
    }
    private static let missing = "<meta charset=utf-8><title>IA</title><body style='font:15px -apple-system;padding:40px;color:#777'>Cette conversation n’existe plus. <a href='heon-ai://chat/new'>Nouvelle conversation</a></body>"
}

// MARK: - Réponses en flux, pour chaque IA réglée dans Héon
extension AI {
    var modelLabel: String {
        let st = Store.shared.settings
        switch provider {
        case "local": return (LocalAI.App(rawValue: st.aiLocalApp) ?? .ollama).name + (st.aiLocalModel.isEmpty ? "" : " · " + st.aiLocalModel)
        case "openrouter": return "OpenRouter · " + st.aiOpenRouterModel
        case "codex": return "Codex"
        default: return "Claude"
        }
    }

    /// Envoie la conversation et transmet le texte au fur et à mesure (`onDelta`, sur le fil principal).
    @MainActor
    func stream(system: String, messages: [(role: String, content: String)], onDelta: @escaping @MainActor (String) -> Void) async throws {
        let st = Store.shared.settings
        guard st.aiEnabled else { throw AIError.noKey }
        let msgs: [[String: String]] = messages.map { ["role": $0.role, "content": $0.content] }
        switch provider {
        case "codex":
            // Codex ne sait pas répondre en flux : la réponse arrive d'un bloc
            let transcript = messages.map { ($0.role == "user" ? "User: " : "Assistant: ") + $0.content }.joined(separator: "\n\n")
            onDelta(try await complete(system: system, user: transcript))
        case "openrouter":
            guard let key = OpenRouter.key else { throw AIError.noOpenRouter }
            try await sse(base: OpenRouter.api, key: key, model: st.aiOpenRouterModel, system: system, messages: msgs, onDelta: onDelta)
        case "local":
            let app = LocalAI.App(rawValue: st.aiLocalApp) ?? .ollama
            var model = st.aiLocalModel
            if model.isEmpty { model = await LocalAI.models(app).first ?? "" }
            guard !model.isEmpty else { throw AIError.noLocal(app.name) }
            do {
                if app == .ollama { try await ollamaStream(model: model, system: system, messages: msgs, onDelta: onDelta) }
                else { try await sse(base: app.base, key: nil, model: model, system: system, messages: msgs, onDelta: onDelta) }
            } catch is URLError { throw AIError.noLocal(app.name) }
        default:
            try await claudeStream(system: system, messages: msgs, onDelta: onDelta)
        }
    }

    private func errorBody(_ bytes: URLSession.AsyncBytes) async -> [String: Any] {
        var d = Data()
        do { for try await b in bytes { d.append(b) } } catch {}
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
    }

    /// Ollama : lignes JSON, réflexion coupée (« think: false »), le bloc <think> éventuel est retiré au vol.
    @MainActor
    private func ollamaStream(model: String, system: String, messages: [[String: String]], onDelta: @escaping @MainActor (String) -> Void) async throws {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/chat")!)
        req.httpMethod = "POST"; req.timeoutInterval = 300
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        let all = [["role": "system", "content": system]] + messages
        req.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "stream": true, "think": false, "options": ["num_ctx": 16384], "messages": all] as [String: Any])
        let (bytes, r) = try await URLSession.shared.bytes(for: req)
        let code = (r as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw AIError.http(code, await errorBody(bytes)["error"] as? String ?? "") }
        var inThink = false
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard let j = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
            if let e = j["error"] as? String { throw AIError.http(code, e) }
            var t = (j["message"] as? [String: Any])?["content"] as? String ?? ""
            if t.contains("<think>") { inThink = true; t = t.components(separatedBy: "<think>")[0] }
            if inThink {
                guard let r = t.range(of: "</think>") else { continue }
                inThink = false; t = String(t[r.upperBound...])
            }
            if !t.isEmpty { onDelta(t) }
        }
    }

    /// Format « chat/completions » en flux (OpenRouter, LM Studio) : lignes « data: {...} ».
    @MainActor
    private func sse(base: URL, key: String?, model: String, system: String, messages: [[String: String]], onDelta: @escaping @MainActor (String) -> Void) async throws {
        var req = URLRequest(url: base.appendingPathComponent("chat/completions"))
        req.httpMethod = "POST"; req.timeoutInterval = 300
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        if let key { req.setValue("Bearer " + key, forHTTPHeaderField: "authorization") }
        if base.host == OpenRouter.api.host { req.setValue("Héon", forHTTPHeaderField: "X-Title") }
        req.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "stream": true, "max_tokens": 8000,
                                                                   "messages": [["role": "system", "content": system]] + messages] as [String: Any])
        let (bytes, r) = try await URLSession.shared.bytes(for: req)
        let code = (r as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            let j = await errorBody(bytes)
            if code == 401, base.host == OpenRouter.api.host { OpenRouter.signOut() }
            throw AIError.http(code, ((j["error"] as? [String: Any])?["message"] as? String) ?? (j["error"] as? String) ?? "")
        }
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let j = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any],
                  let delta = ((j["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any])?["content"] as? String, !delta.isEmpty else { continue }
            onDelta(delta)
        }
    }

    /// API Messages d'Anthropic en flux (événements content_block_delta).
    @MainActor
    private func claudeStream(system: String, messages: [[String: String]], onDelta: @escaping @MainActor (String) -> Void) async throws {
        guard available, let key = Keychain.get("Heon AI") else { throw AIError.noKey }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"; req.timeoutInterval = 300
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model, "max_tokens": 16000, "system": system, "stream": true,
            "output_config": ["effort": "low"], "fallbacks": "default", "messages": messages,
        ] as [String: Any])
        let (bytes, r) = try await URLSession.shared.bytes(for: req)
        let code = (r as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw AIError.http(code, ((await errorBody(bytes)["error"] as? [String: Any])?["message"] as? String) ?? "") }
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:"), let j = (try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8))) as? [String: Any] else { continue }
            switch j["type"] as? String {
            case "content_block_delta":
                if let d = j["delta"] as? [String: Any], d["type"] as? String == "text_delta", let t = d["text"] as? String { onDelta(t) }
            case "message_delta":
                if (j["delta"] as? [String: Any])?["stop_reason"] as? String == "refusal" { throw AIError.refused }
            case "error":
                throw AIError.http(code, ((j["error"] as? [String: Any])?["message"] as? String) ?? "")
            default: break
            }
        }
    }
}
