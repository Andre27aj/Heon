// Héon — extensions perso : chargement, états, injection et interface.
// Sécurité (voir aussi HeonCore/UserModules.swift) :
// - chaque extension tourne dans son propre WKContentWorld (« heon-ext-<id> »), jamais dans celui de page.js :
//   elle n'a ni le pont « heon » (mots de passe, adresses, cartes, fichiers), ni la config de Héon ;
// - son seul canal, « heonExt », ne fait que noter ses erreurs (l'extension est reconnue par son monde, pas par le message) ;
// - adresses vérifiées deux fois : motifs validés côté Swift (http / https seulement), et le script ne tourne que si
//   l'adresse de la page correspond ; jamais en navigation privée ;
// - une extension nouvelle, modifiée ou importée arrive en pause ; on l'active soi-même après avoir vu ses sites et son code ;
// - le code activé est gardé en mémoire avec son empreinte : modifié sur le disque, il repasse en pause.
import AppKit
import SwiftUI
import WebKit
import JavaScriptCore
import HeonCore

@MainActor
final class UserModuleHost: NSObject, WKScriptMessageHandler {
    static let shared = UserModuleHost()
    static let registryKey = "customModules"

    var root: URL { Paths.file("modules") }
    private(set) var mods: [UserModule] = []
    private(set) var scanErrors: [String: String] = [:]
    /// Code approuvé (au moment de l'activation) : c'est lui qui est injecté.
    private var approved: [String: UserModule] = [:]
    /// Erreurs remontées par les extensions (les 20 dernières par extension).
    private(set) var errors: [String: [String]] = [:]
    private var timer: Timer?
    var onChange: [() -> Void] = []

    // ---------- registre (addons.json) ----------
    private var registry: [String: [String: String]] {
        get { Store.shared.addons.raw[Self.registryKey] as? [String: [String: String]] ?? [:] }
        set { Store.shared.addons.raw[Self.registryKey] = newValue; Store.shared.addons.save() }
    }
    func state(_ id: String) -> ModuleState { ModuleState(rawValue: registry[id]?["state"] ?? "") ?? .paused }
    func module(_ id: String) -> UserModule? { mods.first { $0.id == id } }

    func start() {
        reload(notify: false)
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { _ in Task { @MainActor in UserModuleHost.shared.reload(notify: true) } }
    }

    /// Relit le dossier. Une extension active dont le contenu a changé repasse en pause ; une nouvelle arrive en pause.
    func reload(notify: Bool) {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let r = UserModules.scan(root)
        mods = r.mods; scanErrors = r.errors
        var reg = registry, changed = false, paused: [String] = []
        var approvedNow: [String: UserModule] = [:]
        for m in mods {
            let e = reg[m.id]
            if e == nil { reg[m.id] = ["state": ModuleState.paused.rawValue]; changed = true; continue }
            if e?["state"] == ModuleState.active.rawValue {
                if e?["fp"] == m.fingerprint { approvedNow[m.id] = m }
                else { reg[m.id] = ["state": ModuleState.paused.rawValue]; changed = true; paused.append(m.manifest.name) }
            }
        }
        for id in reg.keys where !mods.contains(where: { $0.id == id }) && scanErrors[id] == nil { reg[id] = nil; changed = true }
        // illisible (fichier cassé) : en pause aussi
        for id in scanErrors.keys where reg[id]?["state"] == ModuleState.active.rawValue { reg[id] = ["state": ModuleState.paused.rawValue]; changed = true }
        let injectedChanged = Set(approvedNow.keys) != Set(approved.keys)
        approved = approvedNow
        if changed { registry = reg }
        if changed || injectedChanged { WebEngine.shared.addonsChanged() }
        if notify, !paused.isEmpty {
            AppDelegate.shared.main.model.show(T("Extension modifiée sur le disque, remise en pause : {0}", paused.joined(separator: ", ")), seconds: 5)
        }
        onChange.forEach { $0() }
    }

    /// Enregistre une extension (nouvelle ou modifiée) : toujours en pause.
    func save(_ m: UserModule) throws {
        try UserModules.validate(m)
        if let err = Self.syntaxError(m.js) { throw NSError(domain: "heon", code: 1, userInfo: [NSLocalizedDescriptionKey: T("Erreur de syntaxe JavaScript : {0}", err)]) }
        try UserModules.write(m, root: root)
        var reg = registry; reg[m.id] = ["state": ModuleState.paused.rawValue]; registry = reg
        errors[m.id] = nil
        reload(notify: false)
    }

    /// Activation : à appeler seulement après la confirmation de l'utilisateur (`confirmActivation`).
    func activate(_ id: String) {
        guard let m = module(id) else { return }
        var reg = registry; reg[id] = ["state": ModuleState.active.rawValue, "fp": m.fingerprint]; registry = reg
        reload(notify: false)
    }
    func pause(_ id: String) {
        var reg = registry; reg[id] = ["state": ModuleState.paused.rawValue]; registry = reg
        reload(notify: false)
    }
    func delete(_ id: String) {
        guard UserModules.validId(id) else { return }
        try? FileManager.default.removeItem(at: root.appendingPathComponent(id, isDirectory: true))
        var reg = registry; reg[id] = nil; registry = reg
        errors[id] = nil
        reload(notify: false)
    }

    /// Erreur de syntaxe du code (vérifiée avant d'enregistrer), sinon nil.
    static func syntaxError(_ js: String) -> String? {
        guard !js.isEmpty, let ctx = JSContext() else { return nil }
        var err: String?
        ctx.exceptionHandler = { _, e in err = e?.toString() }
        // compile sans exécuter : le code est mis dans une fonction jamais appelée
        ctx.evaluateScript("(function(){\n" + js + "\n})")
        return err
    }

    // ---------- injection ----------
    static func world(_ id: String) -> WKContentWorld { .world(name: "heon-ext-" + id) }

    func install(_ ucc: WKUserContentController, privateMode: Bool) {
        guard !privateMode else { return }   // jamais en navigation privée
        for (id, m) in approved.sorted(by: { $0.key < $1.key }) {
            let w = Self.world(id)
            ucc.add(self, contentWorld: w, name: "heonExt")
            let time: WKUserScriptInjectionTime = m.manifest.runAt == "document-start" ? .atDocumentStart : .atDocumentEnd
            ucc.addUserScript(WKUserScript(source: Self.wrapper(m), injectionTime: time, forMainFrameOnly: !m.manifest.allFrames, in: w))
        }
    }

    /// Le code de l'extension, entouré de la vérification d'adresse et du relevé d'erreurs.
    static func wrapper(_ m: UserModule) -> String {
        let res = jsonString(m.manifest.matches.map { UserModules.regex(for: $0) })
        return """
        (() => { 'use strict';
          const RES = \(res);
          if (!/^https?:$/.test(location.protocol) || !RES.some((r) => new RegExp(r, 'i').test(location.href))) return;
          const report = (e) => { try { const t = e && e.message ? (e.name || 'Error') + ': ' + e.message + (e.stack ? '\\n' + e.stack : '') : String(e); window.webkit.messageHandlers.heonExt.postMessage(t.slice(0, 2000)); } catch (_) {} };
          const css = \(jsonString([m.css]))[0];
          if (css) {
            const put = () => { const s = document.createElement('style'); s.setAttribute('data-heon-ext', \(jsonString([m.id]))[0]); s.textContent = css; (document.head || document.documentElement).appendChild(s); };
            if (document.documentElement) put(); else document.addEventListener('readystatechange', put, { once: true });
          }
          try { (function () {
        \(m.js)
          }).call(window); } catch (e) { report(e); }
        })();
        """
    }

    nonisolated func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        let world = message.world.name ?? ""
        let text = String(describing: message.body).prefix(2000)
        Task { @MainActor in
            guard world.hasPrefix("heon-ext-") else { return }
            let id = String(world.dropFirst("heon-ext-".count))
            guard UserModuleHost.shared.module(id) != nil else { return }
            var list = UserModuleHost.shared.errors[id] ?? []
            list.append(String(text)); if list.count > 20 { list.removeFirst(list.count - 20) }
            UserModuleHost.shared.errors[id] = list
            UserModuleHost.shared.onChange.forEach { $0() }
        }
    }

    // ---------- confirmation, test, import / export ----------
    /// Montre les sites et le code, prévient honnêtement, puis demande « Activer ». Confirmation renforcée pour tous les sites.
    func confirmActivation(_ id: String) -> Bool {
        guard let m = module(id) else { return false }
        let a = NSAlert()
        a.messageText = T("Activer « {0} » ?", m.manifest.name)
        let code = (m.css.isEmpty ? "" : "CSS :\n" + m.css.prefix(500) + "\n\n") + (m.js.isEmpty ? "" : "JS :\n" + m.js.prefix(900))
        a.informativeText = T("Sites : {0}", m.manifest.matches.joined(separator: ", ")) + "\n\n"
            + T("Une extension active peut lire et modifier les pages de ces sites, et leur envoyer des données. Elle n’a pas accès à tes mots de passe, cartes, adresses ni fichiers.")
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 180))
        tv.string = code; tv.isEditable = false; tv.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
        let sv = NSScrollView(frame: tv.frame); sv.documentView = tv; sv.hasVerticalScroller = true
        a.accessoryView = sv
        a.addButton(withTitle: T("Activer")); a.addButton(withTitle: T("Annuler"))
        guard a.runModal() == .alertFirstButtonReturn else { return false }
        if m.allSites {
            let b = NSAlert()
            b.alertStyle = .critical
            b.messageText = T("Cette extension tourne sur tous les sites")
            b.informativeText = T("Elle pourra lire et modifier toutes les pages que tu ouvres (sauf en navigation privée), y compris ta banque ou ta messagerie. Ne l’active que si tu as lu son code ou que tu lui fais confiance.")
            b.addButton(withTitle: T("Activer sur tous les sites")); b.addButton(withTitle: T("Annuler"))
            b.buttons[0].hasDestructiveAction = true
            guard b.runModal() == .alertFirstButtonReturn else { return false }
        }
        return true
    }

    /// « Tester sur cet onglet » : le code tel qu'il est dans l'éditeur, dans le monde de l'extension, si l'onglet est l'un de ses sites.
    func test(_ m: UserModule, completion: @escaping (String?) -> Void) {
        guard let v = AppDelegate.shared.main.activeWebView, let url = v.url?.absoluteString else { return completion(T("Aucun onglet ouvert.")) }
        guard UserModules.matches(url, m.manifest.matches) else { return completion(T("Cet onglet ({0}) n’est pas l’un des sites de l’extension.", URLs.hostOf(url))) }
        if let err = Self.syntaxError(m.js) { return completion(T("Erreur de syntaxe JavaScript : {0}", err)) }
        v.evaluateJavaScript(Self.wrapper(m), in: nil, in: Self.world(m.id)) { r in
            if case .failure(let e) = r { completion(e.localizedDescription) } else { completion(nil) }
        }
    }

    func export(_ id: String) {
        guard module(id) != nil else { return }
        let p = NSSavePanel(); p.nameFieldStringValue = id + ".zip"; p.allowedContentTypes = [.zip]
        guard p.runModal() == .OK, let out = p.url else { return }
        try? FileManager.default.removeItem(at: out)
        let t = Process(); t.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        t.arguments = ["-c", "-k", "--keepParent", root.appendingPathComponent(id).path, out.path]
        try? t.run(); t.waitUntilExit()
    }

    /// Import d'un .zip : seuls module.json, main.js et style.css sont relus puis réécrits (validés) ; arrive en pause.
    func importZip(_ zip: URL) throws -> String {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("heon-import-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let t = Process(); t.executableURL = URL(fileURLWithPath: "/usr/bin/ditto"); t.arguments = ["-x", "-k", zip.path, tmp.path]
        try t.run(); t.waitUntilExit()
        let en = FileManager.default.enumerator(at: tmp, includingPropertiesForKeys: nil)
        while let f = en?.nextObject() as? URL {
            guard f.lastPathComponent == "module.json" else { continue }
            let dir = f.deletingLastPathComponent()
            // jamais un lien symbolique (il ferait lire un autre fichier du Mac), et des fichiers de taille raisonnable
            func plain(_ name: String) throws -> Data? {
                let u = dir.appendingPathComponent(name)
                guard let v = try? u.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]) else { return nil }
                guard v.isSymbolicLink != true, v.isRegularFile == true, (v.fileSize ?? 0) <= 400_000 else { throw UserModuleError.badJSON(name) }
                return try Data(contentsOf: u)
            }
            guard let d = try plain("module.json") else { throw UserModuleError.badJSON("module.json") }
            let man = try JSONDecoder().decode(UserModuleManifest.self, from: d)
            let js = try plain("main.js").map { String(decoding: $0, as: UTF8.self) } ?? ""
            let css = try plain("style.css").map { String(decoding: $0, as: UTF8.self) } ?? ""
            let m = UserModule(manifest: man, js: js, css: css)
            try save(m)
            return m.id
        }
        throw UserModuleError.badJSON("module.json")
    }

    // ---------- IA ----------
    static let aiSystem = """
    Tu écris des extensions pour le navigateur Héon. Réponds UNIQUEMENT par un objet JSON, sans texte autour :
    {"id": "lettres-minuscules-et-tirets", "name": "Nom court", "description": "Une phrase.", "matches": ["https://exemple.com/*"],
     "runAt": "document-end", "allFrames": false, "css": "…", "js": "…"}
    Règles : matches = les sites demandés seulement (motifs http/https, jamais <all_urls> sauf demande explicite) ;
    css et js peuvent être vides mais pas tous les deux ; préfère le CSS quand il suffit ; le js est exécuté tel quel dans la page
    (des instructions, pas une fonction à renvoyer), DOM normal, sans aucune API spéciale ;
    pas de requête réseau sauf si on le demande ; code court, robuste aux pages qui changent (MutationObserver si besoin).
    """

    /// Brouillon écrit par l'IA réglée dans Héon (« Créer avec l'IA » / « Corriger avec l'IA »), validé avant écriture, en pause.
    func draft(request: String, current: UserModule? = nil) async throws -> UserModule {
        var user = request
        if let c = current {
            let errs = (errors[c.id] ?? []).suffix(5).joined(separator: "\n")
            user += "\n\nExtension actuelle (garde le même id) :\n" + jsonString(["id": c.id, "name": c.manifest.name, "description": c.manifest.description,
                "matches": c.manifest.matches, "runAt": c.manifest.runAt, "allFrames": c.manifest.allFrames, "css": c.css, "js": c.js] as [String: Any])
            if !errs.isEmpty { user += "\n\nErreurs de la console :\n" + errs }
        } else if let u = AppDelegate.shared.main.activeWebView?.url, u.scheme?.hasPrefix("http") == true {
            user += "\n\n(Onglet actuel : \(u.absoluteString))"
        }
        let text = try await AI.shared.complete(system: Self.aiSystem, user: user)
        var m = try UserModules.parseAI(text)
        if let c = current { m.manifest.id = c.id }
        try save(m)
        return m
    }
}

// MARK: - Interface : liste (dans Addons et sécurité)
struct UserModulesSection: View {
    @State private var tick = 0
    @State private var busy = false
    var body: some View {
        let host = UserModuleHost.shared
        Section(title: T("Extensions perso"), icon: "hammer") {
            Text(T("Tes propres extensions : des sites, du CSS et du JS. Chacune tourne à part, sans accès à tes mots de passe, cartes, adresses ni fichiers, et jamais en navigation privée. Une extension nouvelle ou modifiée arrive en pause : tu l’actives toi-même après avoir vu son code."))
                .font(.caption).foregroundStyle(.secondary)
            ForEach(host.mods, id: \.id) { m in row(m) }
            ForEach(host.scanErrors.sorted(by: { $0.key < $1.key }), id: \.key) { id, e in
                Text("⚠︎ \(id) : \(e)").font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Button(T("Nouvelle extension…")) { Panels.show(.module("")) }
                Button(T("Créer avec l’IA…")) { createWithAI() }.disabled(busy || !AI.shared.available)
                Button(T("Importer…")) { importZip() }
                if busy { ProgressView().controlSize(.small) }
            }
        }
        .id(tick)
        .onAppear { host.onChange.append { tick += 1 }; host.reload(notify: false) }
    }

    @ViewBuilder func row(_ m: UserModule) -> some View {
        let host = UserModuleHost.shared
        let st = host.state(m.id)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(m.manifest.name).font(.system(size: 13, weight: .semibold))
                Text(st == .active ? T("Active") : T("En pause")).font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(st == .active ? AnyShapeStyle(Color.green.opacity(0.25)) : AnyShapeStyle(.quaternary), in: Capsule())
                Spacer()
                if st == .active { Button(T("Mettre en pause")) { host.pause(m.id); tick += 1 } }
                else { Button(T("Activer…")) { if host.confirmActivation(m.id) { host.activate(m.id) }; tick += 1 } }
                Button(T("Modifier…")) { Panels.show(.module(m.id)) }
                Menu("…") {
                    Button(T("Exporter (.zip)…")) { host.export(m.id) }
                    Button(T("Supprimer"), role: .destructive) { host.delete(m.id); tick += 1 }
                }.fixedSize()
            }
            if !m.manifest.description.isEmpty { Text(m.manifest.description).font(.caption).foregroundStyle(.secondary) }
            Text(T("Sites : {0}", m.manifest.matches.joined(separator: ", "))).font(.caption2).foregroundStyle(.secondary)
            if let errs = host.errors[m.id], let last = errs.last {
                Text(T("Erreur : {0}", String(last.prefix(160)))).font(.caption2).foregroundStyle(.red)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    func createWithAI() {
        guard let req = AppDelegate.prompt(T("Créer une extension avec l’IA"), value: "",
                                           info: T("Décris ce qu’elle doit faire et sur quel site (ex. « Mets le fond en vert sur exemple.com »). Le brouillon arrive en pause : tu verras son code avant de l’activer.")),
              !req.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        busy = true
        Task {
            do { let m = try await UserModuleHost.shared.draft(request: req); Panels.show(.module(m.id)) }
            catch { AppDelegate.shared.main.model.show(T("L’IA n’a pas pu écrire l’extension : {0}", "\(error)"), seconds: 5) }
            busy = false; tick += 1
        }
    }

    func importZip() {
        let p = NSOpenPanel(); p.allowedContentTypes = [.zip]
        guard p.runModal() == .OK, let u = p.url else { return }
        do { let id = try UserModuleHost.shared.importZip(u); Panels.show(.module(id)) }
        catch { AppDelegate.shared.main.model.show(T("Import impossible : {0}", "\(error)"), seconds: 5) }
        tick += 1
    }
}

// MARK: - Interface : éditeur
struct UserModuleEditor: View {
    let moduleId: String   // "" = nouvelle
    @State private var id = ""
    @State private var name = ""
    @State private var desc = ""
    @State private var matches = ""
    @State private var runAt = "document-end"
    @State private var allFrames = false
    @State private var css = ""
    @State private var js = ""
    @State private var message = ""
    @State private var busy = false
    @State private var loaded = false

    var current: UserModule {
        UserModule(manifest: UserModuleManifest(id: id.trimmingCharacters(in: .whitespaces).lowercased(), name: name, description: desc,
                                                matches: matches.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
                                                runAt: runAt, allFrames: allFrames), js: js, css: css)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField(T("Identifiant (ex. fond-vert)"), text: $id).disabled(!moduleId.isEmpty).frame(width: 200)
                TextField(T("Nom"), text: $name)
            }
            TextField(T("Description"), text: $desc)
            Text(T("Sites (un par ligne, ex. https://exemple.com/*)")).font(.headline)
            TextEditor(text: $matches).font(.system(.body, design: .monospaced)).frame(height: 54).border(Color.primary.opacity(0.15))
            HStack {
                Picker(T("Moment"), selection: $runAt) {
                    Text(T("Début du chargement")).tag("document-start"); Text(T("Page chargée")).tag("document-end")
                }.frame(width: 260)
                Toggle(T("Aussi dans les cadres (iframes)"), isOn: $allFrames)
            }
            Text("CSS").font(.headline)
            TextEditor(text: $css).font(.system(.body, design: .monospaced)).frame(minHeight: 80).border(Color.primary.opacity(0.15))
            Text("JavaScript").font(.headline)
            TextEditor(text: $js).font(.system(.body, design: .monospaced)).frame(minHeight: 120).border(Color.primary.opacity(0.15))
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(message.hasPrefix("✓") ? Color.green : Color.red).textSelection(.enabled) }
            HStack {
                Button(T("Tester sur cet onglet")) { UserModuleHost.shared.test(current) { e in message = e.map { "✗ " + $0 } ?? "✓ " + T("Exécuté sur l’onglet actuel.") } }
                if !moduleId.isEmpty, AI.shared.available {
                    Button(T("Corriger avec l’IA")) { fix() }.disabled(busy)
                }
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button(T("Enregistrer (en pause)")) { save() }.buttonStyle(.borderedProminent).keyboardShortcut("s")
            }
            Text(T("Enregistrer met l’extension en pause : active-la ensuite dans Addons et sécurité › Extensions perso.")).font(.caption2).foregroundStyle(.secondary)
        }
        .padding(16)
        .onAppear(perform: load)
    }

    func load() {
        guard !loaded else { return }; loaded = true
        guard let m = UserModuleHost.shared.module(moduleId) else { matches = "https://exemple.com/*"; return }
        id = m.id; name = m.manifest.name; desc = m.manifest.description; matches = m.manifest.matches.joined(separator: "\n")
        runAt = m.manifest.runAt == "document-start" ? "document-start" : "document-end"; allFrames = m.manifest.allFrames; css = m.css; js = m.js
        if let e = UserModuleHost.shared.errors[m.id]?.last { message = "✗ " + e }
    }

    func save() {
        do { try UserModuleHost.shared.save(current); message = "✓ " + T("Enregistrée, en pause.") }
        catch let e as UserModuleError { message = "✗ " + e.description }
        catch { message = "✗ " + error.localizedDescription }
    }

    func fix() {
        busy = true
        let cur = current
        Task {
            do {
                let m = try await UserModuleHost.shared.draft(request: T("Corrige cette extension pour qu’elle marche, sans changer ce qu’elle fait."), current: cur)
                css = m.css; js = m.js; matches = m.manifest.matches.joined(separator: "\n"); message = "✓ " + T("Corrigée par l’IA, en pause : relis le code avant de l’activer.")
            } catch { message = "✗ " + "\(error)" }
            busy = false
        }
    }
}
