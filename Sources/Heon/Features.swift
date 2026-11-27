// Héon — raccourcis personnalisables, astuces de raccourcis, sons, mode lecture, capture d'écran,
// Peek, Little Héon.
import AppKit
import SwiftUI
import WebKit
import AVFoundation
import UniformTypeIdentifiers
import HeonCore

// MARK: - Raccourcis (shortcuts.json : { "commande": "Alt+CmdOrCtrl+R" | "" })
struct Shortcuts {
    struct Entry: Identifiable { var id: String { cmd }; let cmd: String; let label: String; let menu: String; let def: String; var now: String }
    var overrides: [String: String] = [:]
    var list: [Entry] = []
    var section = ""
    static let file = "shortcuts.json"

    mutating func load() {
        let o = JSONFile.readAny(Self.file) as? [String: String] ?? [:]
        overrides = o.filter { k, v in k.range(of: "^[a-z0-9-]{1,40}$", options: .regularExpression) != nil && (v.isEmpty || Accel.parse(v) != nil) }
    }
    func current(_ cmd: String, def: String?) -> String? {
        if let o = overrides[cmd] { return o.isEmpty ? nil : o }
        return def
    }
    mutating func register(cmd: String, label: String, def: String) {
        list.append(Entry(cmd: cmd, label: label, menu: section, def: def, now: current(cmd, def: def) ?? ""))
    }
    func label(_ cmd: String, fallback: String) -> String {
        if let e = list.first(where: { $0.cmd == cmd }) { return e.now.isEmpty ? "" : Accel.parse(e.now)?.label ?? fallback }
        return fallback
    }
    /// Change un raccourci ; celui qui le portait déjà le perd. Renvoie les commandes libérées.
    mutating func set(_ cmd: String, _ accel: String?) -> [String] {
        var freed: [String] = []
        if let accel, !accel.isEmpty {
            let a = Accel.parse(accel)
            for e in list where e.cmd != cmd && !e.now.isEmpty && Accel.parse(e.now) == a { overrides[e.cmd] = ""; freed.append(e.label) }
        }
        if let accel { overrides[cmd] = accel } else { overrides[cmd] = nil }
        if overrides.isEmpty { try? FileManager.default.removeItem(at: Paths.file(Self.file)) } else { JSONFile.writeAny(overrides, Self.file) }
        return freed
    }
    mutating func reset() { overrides = [:]; try? FileManager.default.removeItem(at: Paths.file(Self.file)) }

    static func apply(_ a: Accel, to item: NSMenuItem) {
        let special: [String: Int] = ["Backspace": NSBackspaceCharacter, "Delete": NSDeleteFunctionKey, "Up": NSUpArrowFunctionKey, "Down": NSDownArrowFunctionKey,
                                      "Left": NSLeftArrowFunctionKey, "Right": NSRightArrowFunctionKey, "Tab": NSTabCharacter, "Enter": NSCarriageReturnCharacter,
                                      "Return": NSCarriageReturnCharacter, "Escape": 0x1B, "Esc": 0x1B, "Space": 0x20, "Home": NSHomeFunctionKey, "End": NSEndFunctionKey,
                                      "PageUp": NSPageUpFunctionKey, "PageDown": NSPageDownFunctionKey]
        var key = a.key
        if let s = special[a.key], let u = Unicode.Scalar(s) { key = String(Character(u)) }
        else if a.key.count > 1, a.key.hasPrefix("F"), let n = Int(a.key.dropFirst()), (1...20).contains(n), let u = Unicode.Scalar(NSF1FunctionKey + n - 1) { key = String(Character(u)) }
        item.keyEquivalent = key
        var m: NSEvent.ModifierFlags = []
        if a.cmd { m.insert(.command) }
        if a.shift { m.insert(.shift) }
        if a.alt { m.insert(.option) }
        if a.ctrl { m.insert(.control) }
        item.keyEquivalentModifierMask = m
    }
    /// Touche pressée → accélérateur (pour l'enregistrement d'un raccourci).
    static func accel(from e: NSEvent) -> String? {
        let names: [UInt16: String] = [51: "Backspace", 117: "Delete", 126: "Up", 125: "Down", 123: "Left", 124: "Right", 48: "Tab", 36: "Enter", 49: "Space",
                                       115: "Home", 119: "End", 116: "PageUp", 121: "PageDown", 122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12"]
        let key = names[e.keyCode] ?? (e.charactersIgnoringModifiers ?? "").lowercased()
        guard !key.isEmpty, key != "\u{1b}" else { return nil }
        let f = e.modifierFlags
        guard f.contains(.command) || f.contains(.control) || f.contains(.option) || key.hasPrefix("F") else { return nil }
        return Accel(key: key.count == 1 ? key : key, cmd: f.contains(.command), shift: f.contains(.shift), alt: f.contains(.option), ctrl: f.contains(.control)).string
    }
}

// MARK: - Astuces : une action faite à la souris qui a un raccourci → petite bulle (3 fois max)
enum Tips {
    static let shortcuts: [String: (String, String)] = [
        "newTab": ("new-tab", "⌘T"), "closeTab": ("close-tab", "⌘W"), "pin": ("pin", "⌘D"), "sidebar": ("toggle-sidebar", "⌘S"),
        "split": ("split", "⌃⇧="), "copy": ("copy-url", "⇧⌘C"), "reader": ("reader", "⌥⌘R"),
    ]
    static func used(_ what: String) {
        guard Store.shared.settings.shortcutTips, let (cmd, fb) = shortcuts[what] else { return }
        let key = "tip-\(what)"
        let n = UserDefaults.standard.integer(forKey: key)
        guard n < 3 else { return }
        UserDefaults.standard.set(n + 1, forKey: key)
        let label = AppDelegate.shared.shortcuts.label(cmd, fallback: fb)
        guard !label.isEmpty, let c = AppDelegate.shared.focused else { return }
        c.model.toast = T("Astuce : {0} fait la même chose", label)
        AppDelegate.shared.clearToastLater(2.6)
    }
    /// Action déclenchée par le clavier : l'astuce n'est plus utile.
    static func shown(_ what: String) { UserDefaults.standard.set(3, forKey: "tip-\(what)") }
}

// MARK: - Sons de l'interface (les nôtres : synthétisés, aucun fichier repris)
enum Sounds {
    enum Kind { case tick, pop, done, whoosh, shutter }
    private static var cache: [Kind: NSSound] = [:]

    static func play(_ k: Kind) {
        guard Store.shared.settings.sounds else { return }
        if cache[k] == nil, let s = NSSound(data: wav(for: k)) { s.volume = 0.35; cache[k] = s }
        cache[k]?.stop()
        cache[k]?.play()
    }

    /// Petit son généré : notes douces avec enveloppe (WAV 16 bits mono en mémoire).
    static func wav(for k: Kind) -> Data {
        let rate = 44100.0
        var notes: [(f: Double, start: Double, dur: Double, amp: Double)] = []
        switch k {
        case .tick: notes = [(1760, 0, 0.035, 0.25)]
        case .pop: notes = [(660, 0, 0.06, 0.35), (990, 0.035, 0.07, 0.25)]
        case .done: notes = [(784, 0, 0.12, 0.3), (1175, 0.09, 0.2, 0.25)]
        case .whoosh: notes = [(420, 0, 0.18, 0.18), (320, 0.05, 0.2, 0.14)]
        case .shutter: notes = [(2200, 0, 0.025, 0.3), (1400, 0.04, 0.04, 0.22)]
        }
        let total = (notes.map { $0.start + $0.dur }.max() ?? 0.1) + 0.02
        let n = Int(total * rate)
        var samples = [Int16](repeating: 0, count: n)
        for note in notes {
            let s0 = Int(note.start * rate), len = Int(note.dur * rate)
            for i in 0..<len where s0 + i < n {
                let t = Double(i) / rate
                let env = min(1, Double(i) / (0.004 * rate)) * exp(-5 * t / note.dur)
                let v = sin(2 * .pi * note.f * t) * env * note.amp + sin(4 * .pi * note.f * t) * env * note.amp * 0.15
                samples[s0 + i] = Int16(max(-1, min(1, Double(samples[s0 + i]) / 32767 + v)) * 32767)
            }
        }
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + n * 2)); d.append("WAVEfmt ".data(using: .ascii)!)
        u32(16); u16(1); u16(1); u32(44100); u32(88200); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(UInt32(n * 2))
        samples.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }
}

// MARK: - Mode lecture (Readability de Mozilla, reconstruit avec une liste blanche de balises)
enum Reader {
    static func canRead(_ url: String?) -> Bool { url?.hasPrefix("http") == true }

    static let css = """
    :root{color-scheme:light dark;--bg:#fbfaf7;--fg:#222;--muted:#777;--accent:#7b6cf6}
    html[data-theme=sepia]{--bg:#f4ecd8;--fg:#433422;--muted:#8a7660}
    html[data-theme=gray]{--bg:#4a4a4d;--fg:#e8e8e8;--muted:#b5b5b5}
    html[data-theme=night]{--bg:#16161a;--fg:#d6d6d6;--muted:#8a8a8a}
    body{background:var(--bg);color:var(--fg);margin:0;font:var(--size,20px)/1.65 var(--font,'New York','Iowan Old Style',Georgia,serif);transition:background .2s}
    main{max-width:680px;margin:0 auto;padding:64px 24px 120px}
    h1{font-size:1.75em;line-height:1.2;margin:0 0 .4em}.by{color:var(--muted);font:15px -apple-system,system-ui;margin-bottom:2em}
    img,video,figure{max-width:100%;height:auto;border-radius:6px}a{color:var(--accent)}
    pre,code{font:14px ui-monospace,Menlo,monospace;background:rgba(127,127,127,.12);border-radius:4px}pre{padding:12px;overflow:auto}
    blockquote{border-left:3px solid var(--accent);margin:1em 0;padding-left:1em;color:var(--muted)}
    #bar{position:fixed;top:12px;right:12px;display:flex;gap:6px;font:13px -apple-system,system-ui;background:rgba(127,127,127,.14);padding:6px;border-radius:10px;backdrop-filter:blur(10px)}
    #bar button{all:unset;cursor:pointer;padding:4px 9px;border-radius:6px;color:var(--fg)}#bar button:hover{background:rgba(127,127,127,.2)}
    """

    static func toggle(_ v: HeonWebView) {
        let readability = Paths.resourceText("Readability.js")
        let js = """
        (() => {
          if (document.documentElement.dataset.heonReader) { history.length > 1 ? location.reload() : location.reload(); return 'off'; }
          \(readability)
          const art = new Readability(document.cloneNode(true)).parse();
          if (!art) return 'none';
          // reconstruction balise par balise : ni script, ni style, ni attribut de la page
          const OK = new Set(['P','H1','H2','H3','H4','H5','H6','UL','OL','LI','BLOCKQUOTE','PRE','CODE','EM','STRONG','B','I','A','IMG','FIGURE','FIGCAPTION','BR','HR','TABLE','THEAD','TBODY','TR','TD','TH','SUP','SUB','SPAN','DIV','SECTION','ARTICLE','PICTURE','SOURCE','MARK','S','U','SMALL','DL','DT','DD']);
          const safe = (u, img) => { try { const x = new URL(u, location.href); return /^https?:$/.test(x.protocol) ? x.href : (img && /^data:image\\/(png|jpe?g|gif|webp|avif);/.test(u) ? u : null); } catch (_) { return null; } };
          const tmp = new DOMParser().parseFromString(art.content, 'text/html');
          const build = (n) => {
            if (n.nodeType === 3) return document.createTextNode(n.textContent);
            if (n.nodeType !== 1) return null;
            if (!OK.has(n.tagName)) { const f = document.createDocumentFragment(); n.childNodes.forEach(c => { const x = build(c); if (x) f.append(x); }); return f; }
            const e = document.createElement(n.tagName);
            if (n.tagName === 'A') { const h = safe(n.getAttribute('href') || ''); if (h) e.href = h; }
            if (n.tagName === 'IMG') { const s = safe(n.getAttribute('src') || n.getAttribute('data-src') || '', true); if (!s) return null; e.src = s; e.alt = n.getAttribute('alt') || ''; e.loading = 'lazy'; }
            n.childNodes.forEach(c => { const x = build(c); if (x) e.append(x); });
            return e;
          };
          const title = art.title || document.title;
          document.open(); document.close();
          document.documentElement.dataset.heonReader = '1';
          const st = document.createElement('style'); st.textContent = \(css.jsLiteral); document.head.append(st);
          document.title = title;
          const main = document.createElement('main');
          const h = document.createElement('h1'); h.textContent = title; main.append(h);
          const by = document.createElement('div'); by.className = 'by'; by.textContent = [art.byline, art.siteName, art.length ? Math.max(1, Math.round(art.length / 1200)) + ' min' : ''].filter(Boolean).join(' · '); main.append(by);
          tmp.body.childNodes.forEach(c => { const x = build(c); if (x) main.append(x); });
          document.body.append(main);
          const bar = document.createElement('div'); bar.id = 'bar';
          const root = document.documentElement;
          const btn = (t, f) => { const b = document.createElement('button'); b.textContent = t; b.onclick = f; bar.append(b); };
          let size = 20;
          btn('A−', () => { size = Math.max(14, size - 2); root.style.setProperty('--size', size + 'px'); });
          btn('A+', () => { size = Math.min(30, size + 2); root.style.setProperty('--size', size + 'px'); });
          btn('Aa', () => { const s = getComputedStyle(root).getPropertyValue('--font'); root.style.setProperty('--font', s.includes('system') ? "'New York',Georgia,serif" : '-apple-system,system-ui,sans-serif'); });
          for (const [t, k] of [['☀︎', 'light'], ['◐', 'sepia'], ['◑', 'gray'], ['☾', 'night']]) btn(t, () => root.dataset.theme = k);
          document.body.append(bar);
          return 'on';
        })()
        """
        v.evaluateJavaScript(js, in: nil, in: AppDelegate.shared.engine.world) { r in
            if case .success(let s) = r, (s as? String) == "none" {
                AppDelegate.shared.focused?.model.toast = T("Pas d’article à lire sur cette page")
                AppDelegate.shared.clearToastLater()
            }
        }
    }
}

// MARK: - Capture d'écran (zone, page visible ou page entière), copiée ; enregistrée dans la Bibliothèque
enum Screenshot {
    static func start(in c: BrowserWindowController) {
        guard let v = c.activeWebView else { return }
        let overlay = ShotOverlay(frame: v.bounds)
        overlay.autoresizingMask = [.width, .height]
        overlay.onDone = { rect, mode in
            overlay.removeFromSuperview()
            guard let mode else { return }
            capture(v, rect: rect, full: mode == "full") { img in
                guard let img else { return }
                finish(img, title: v.title ?? "", in: c)
            }
        }
        v.addSubview(overlay)
        c.window?.makeFirstResponder(overlay)
    }

    static func capture(_ v: WKWebView, rect: NSRect?, full: Bool, _ done: @escaping (NSImage?) -> Void) {
        if full {
            // page entière : PDF de toute la page, rendu en image
            v.createPDF(configuration: WKPDFConfiguration()) { r in
                guard case .success(let d) = r, let rep = NSPDFImageRep(data: d) else { return done(nil) }
                let scale: CGFloat = 2
                let size = NSSize(width: rep.bounds.width * scale, height: rep.bounds.height * scale)
                let img = NSImage(size: size, flipped: false) { dst in
                    NSColor.white.setFill(); dst.fill()
                    rep.draw(in: dst)
                    return true
                }
                done(img)
            }
            return
        }
        let c = WKSnapshotConfiguration()
        if let rect { c.rect = rect }
        v.takeSnapshot(with: c) { img, _ in done(img) }
    }

    static func finish(_ img: NSImage, title: String, in c: BrowserWindowController) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([img])
        Sounds.play(.shutter)
        // gardée dans la Bibliothèque › Captures
        if let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd 'à' HH.mm.ss"
            let name = "\(T("Capture")) \(f.string(from: Date())).png"
            try? png.write(to: Paths.captures.appendingPathComponent(name))
        }
        c.model.toast = T("Capture copiée — elle est aussi dans la Bibliothèque (⌘Y)")
        AppDelegate.shared.clearToastLater(2.6)
    }
}

/// Sélection d'une zone : glisser ; boutons « Page visible » / « Page entière » ; Échap annule.
final class ShotOverlay: NSView {
    var onDone: ((NSRect?, String?) -> Void)?
    private var start: NSPoint?
    private var sel: NSRect?
    private lazy var bar: NSHostingView<AnyView> = NSHostingView(rootView: AnyView(
        HStack(spacing: 8) {
            Text(T("Glisse pour capturer une zone")).foregroundStyle(.secondary)
            Button(T("Page visible")) { [weak self] in self?.onDone?(nil, "visible") }
            Button(T("Page entière")) { [weak self] in self?.onDone?(nil, "full") }
            Button(T("Annuler")) { [weak self] in self?.onDone?(nil, nil) }
        }
        .padding(10).background(RoundedRectangle(cornerRadius: 10).fill(.regularMaterial))
    ))
    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(bar)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        let s = bar.fittingSize
        bar.frame = NSRect(x: (bounds.width - s.width) / 2, y: 16, width: s.width, height: s.height)
    }
    override func draw(_ r: NSRect) {
        NSColor.black.withAlphaComponent(0.25).setFill()
        bounds.fill()
        if let s = sel {
            NSColor.clear.setFill()
            s.fill(using: .copy)
            NSColor.white.setStroke()
            let p = NSBezierPath(rect: s); p.lineWidth = 1.5; p.stroke()
        }
    }
    override func mouseDown(with e: NSEvent) { start = convert(e.locationInWindow, from: nil) }
    override func mouseDragged(with e: NSEvent) {
        guard let s = start else { return }
        let p = convert(e.locationInWindow, from: nil)
        sel = NSRect(x: min(s.x, p.x), y: min(s.y, p.y), width: abs(p.x - s.x), height: abs(p.y - s.y))
        needsDisplay = true
    }
    override func mouseUp(with e: NSEvent) {
        if let s = sel, s.width > 8, s.height > 8 { onDone?(s, "zone") }
        start = nil
    }
    override func keyDown(with e: NSEvent) { if e.keyCode == 53 { onDone?(nil, nil) } else { super.keyDown(with: e) } }
}

// MARK: - Peek : un lien dans une fenêtre flottante (⇧ clic)
final class Peek: NSPanel, WKNavigationDelegate {
    static var current: Peek?
    let webView: HeonWebView
    weak var owner: BrowserWindowController?

    static func open(url: String, from c: BrowserWindowController) {
        current?.close()
        guard let u = URL(string: url), let w = c.window else { return }
        let cfg = WebEngine.shared.makeConfiguration(spaceId: c.model.spaceId, hold: false)
        let p = Peek(webView: HeonWebView(frame: .zero, configuration: cfg), owner: c)
        let f = w.frame
        p.setFrame(NSRect(x: f.minX + f.width * 0.15, y: f.minY + f.height * 0.08, width: f.width * 0.7, height: f.height * 0.84), display: false)
        w.addChildWindow(p, ordered: .above)
        p.makeKeyAndOrderFront(nil)
        p.webView.load(URLRequest(url: u))
        current = p
    }

    init(webView: HeonWebView, owner: BrowserWindowController) {
        self.webView = webView
        self.owner = owner
        super.init(contentRect: .zero, styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        isReleasedWhenClosed = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        webView.uiDelegate = WebEngine.shared
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        mini = MiniChrome.install(in: self, webView: webView, spaceId: owner.model.spaceId, primary: T("Ouvrir en onglet")) { [weak self] in self?.keep() }
    }
    private var mini: MiniState?
    override func cancelOperation(_ sender: Any?) { close() }
    override func keyDown(with e: NSEvent) {
        if e.keyCode == 36, e.modifierFlags.contains(.command) { keep() } else { super.keyDown(with: e) }
    }
    /// ⌘O (ou ⌘Entrée) : la page devient un onglet de l'espace.
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if Self.isOpenShortcut(e) { keep(); return true }
        return super.performKeyEquivalent(with: e)
    }
    static func isOpenShortcut(_ e: NSEvent) -> Bool {
        let m = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return m == .command && (e.charactersIgnoringModifiers?.lowercased() == "o" || e.keyCode == 36)
    }
    override func close() {
        webView.silence()
        super.close()
        if Peek.current === self { Peek.current = nil }
    }
    /// « Ouvrir en onglet » : la page (déjà chargée) devient un onglet du jour.
    func keep() {
        guard let c = owner else { return close() }
        let url = webView.url?.absoluteString ?? ""
        let id = Store.shared.createTab(url: url, title: webView.title ?? "", spaceId: c.model.spaceId, after: c.activeTab)
        webView.removeFromSuperview()
        WebEngine.shared.adopt(webView, id: id)
        Peek.current = nil
        super.close()
        c.select(id)
    }
}

// MARK: - Little Héon : un lien venu d'une autre app s'ouvre dans une petite fenêtre rapide
final class LittleWindow: NSPanel {
    let webView: HeonWebView
    static var all: [LittleWindow] = []
    private var mini: MiniState?

    init(url: URL) {
        let cfg = WebEngine.shared.makeConfiguration(spaceId: Store.shared.state.activeSpaceId, hold: false)
        webView = HeonWebView(frame: .zero, configuration: cfg)
        super.init(contentRect: NSRect(x: 0, y: 0, width: 880, height: 640), styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        isReleasedWhenClosed = false
        level = .floating
        webView.uiDelegate = WebEngine.shared
        webView.allowsBackForwardNavigationGestures = true
        let spaces = Store.shared.state.spaces.filter { !$0.isPrivate }
        let others: [(String, () -> Void)] = spaces.count > 1 ? spaces.map { sp in
            ((sp.emoji.isEmpty ? "" : sp.emoji + "  ") + sp.name, { [weak self] in self?.openInHeon(spaceId: sp.id) })
        } : []
        mini = MiniChrome.install(in: self, webView: webView, spaceId: nil, primary: T("Ouvrir dans Héon"), menu: others) { [weak self] in self?.openInHeon(spaceId: nil) }
        webView.load(URLRequest(url: url))
        center()
    }
    override func close() { webView.silence(); super.close(); LittleWindow.all.removeAll { $0 === self } }
    override func cancelOperation(_ sender: Any?) { close() }
    /// ⌘O : la page passe dans un onglet de l'espace actuel.
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if Peek.isOpenShortcut(e) { openInHeon(spaceId: nil); return true }
        return super.performKeyEquivalent(with: e)
    }

    /// « Ouvrir dans Héon » : la page passe dans un onglet de l'espace choisi.
    func openInHeon(spaceId: String?) {
        let sid = spaceId ?? AppDelegate.shared.main.model.spaceId
        let url = webView.url?.absoluteString ?? ""
        let id = Store.shared.createTab(url: url, title: webView.title ?? "", spaceId: sid)
        webView.removeFromSuperview()
        WebEngine.shared.adopt(webView, id: id)
        LittleWindow.all.removeAll { $0 === self }
        super.close()
        let c = AppDelegate.shared.main
        if c.model.spaceId != sid { c.switchSpace(sid) }
        c.select(id)
        c.window?.makeKeyAndOrderFront(nil)
    }
}

enum Little {
    static func open(_ url: URL) {
        let w = LittleWindow(url: url)
        LittleWindow.all.append(w)
        if let last = LittleWindow.all.dropLast().last { w.setFrameOrigin(NSPoint(x: last.frame.minX + 24, y: last.frame.minY - 24)) }
        w.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}

// MARK: - Pré-rendu : la page choisie dans ⌘T se prépare pendant la frappe (comme avant)
// Seulement pour un site déjà visité plusieurs fois ; médias en attente ; abandonnée après 30 s.
final class Prerender {
    static let shared = Prerender()
    private var view: HeonWebView?
    private var url = ""
    private var spaceId = ""
    private var expiry: DispatchWorkItem?

    func start(_ url: String, spaceId: String) {
        guard url.hasPrefix("http") else { return }
        if view != nil, URLs.sameish(url, self.url), spaceId == self.spaceId { return }
        cancel()
        guard let u = URL(string: url) else { return }
        let cfg = WebEngine.shared.makeConfiguration(spaceId: spaceId, hold: true)
        let v = HeonWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800), configuration: cfg)
        v.setAllMediaPlaybackSuspended(true)
        v.load(URLRequest(url: u))
        view = v; self.url = url; self.spaceId = spaceId
        let w = DispatchWorkItem { [weak self] in self?.cancel() }
        expiry = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: w)
    }
    /// La page préparée, si elle correspond : elle devient l'onglet.
    func take(_ url: String, spaceId: String) -> HeonWebView? {
        guard let v = view, spaceId == self.spaceId, URLs.sameish(url, self.url) else { return nil }
        view = nil; expiry?.cancel()
        return v
    }
    func cancel() {
        expiry?.cancel()
        view?.silence()
        view = nil
        url = ""
    }
    /// Vaut-il la peine de préparer cette adresse ? (site visité au moins 3 fois)
    static func worth(_ url: String) -> Bool {
        if MainActor.assumeIsolated({ BatteryMode.shared.active }) { return false }   // mode batterie : rien de préparé d'avance
        let host = URLs.hostOf(url)
        guard !host.isEmpty else { return false }
        return Store.shared.history.lazy.filter { URLs.hostOf($0.url) == host }.reduce(0) { $0 + $1.visits } >= 3
    }
}

// MARK: - Habillage commun de Peek et Little Héon : comme la fenêtre principale (fond teinté par l'espace,
// page dans une carte arrondie, barre avec navigation, site sécurisé, bouton « Ouvrir dans Héon » en pastille)
@Observable
final class MiniState {
    var host = ""
    var title = ""
    var secure = true
    var canBack = false
    var canForward = false
    var loading = false
    var progress = 0.0
    @ObservationIgnored var observers: [NSKeyValueObservation] = []
    init(_ v: WKWebView) {
        let upd: (WKWebView) -> Void = { [weak self] w in
            DispatchQueue.main.async {
                guard let self else { return }
                self.host = (w.url?.host ?? "").replacingOccurrences(of: "www.", with: "")
                self.title = w.title ?? ""
                self.secure = w.url?.scheme != "http"
                self.canBack = w.canGoBack; self.canForward = w.canGoForward
                self.loading = w.isLoading; self.progress = w.estimatedProgress
            }
        }
        observers = [v.observe(\.url) { w, _ in upd(w) }, v.observe(\.title) { w, _ in upd(w) },
                     v.observe(\.canGoBack) { w, _ in upd(w) }, v.observe(\.isLoading) { w, _ in upd(w) },
                     v.observe(\.estimatedProgress) { w, _ in upd(w) }]
        upd(v)
    }
}

enum MiniChrome {
    /// Monte la page et la barre dans `window` ; renvoie l'état observé de la page.
    @discardableResult
    static func install(in window: NSWindow, webView: WKWebView, spaceId: String?, primary: String, menu: [(String, () -> Void)] = [],
                        action: @escaping () -> Void) -> MiniState {
        let sp = spaceId.flatMap { Store.shared.space($0) } ?? Store.shared.space(Store.shared.state.activeSpaceId)
        let theme = SpaceTheme.of(sp)
        let state = MiniState(webView)
        let root = NSView()
        root.wantsLayer = true
        let back = NSHostingView(rootView: MiniBackdrop(color: sp?.shownColor ?? "#B9A9F0", dark: theme.dark))
        let bar = NSHostingView(rootView: MiniBar(state: state, theme: theme, webView: webView, primary: primary, menu: menu, action: action))
        let card = NSView()
        card.wantsLayer = true
        card.layer?.cornerRadius = 10
        card.layer?.masksToBounds = true
        card.layer?.borderWidth = 0.5
        card.layer?.borderColor = NSColor.black.withAlphaComponent(0.16).cgColor
        card.layer?.backgroundColor = NSColor.white.cgColor
        window.contentView = root
        for v in [back, bar, card] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        webView.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(webView)
        let g: CGFloat = 6
        NSLayoutConstraint.activate([
            back.topAnchor.constraint(equalTo: root.topAnchor), back.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            back.leadingAnchor.constraint(equalTo: root.leadingAnchor), back.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.topAnchor.constraint(equalTo: root.topAnchor), bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor), bar.heightAnchor.constraint(equalToConstant: 36),
            card.topAnchor.constraint(equalTo: bar.bottomAnchor), card.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: g),
            card.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -g), card.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -g),
            webView.topAnchor.constraint(equalTo: card.topAnchor), webView.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: card.leadingAnchor), webView.trailingAnchor.constraint(equalTo: card.trailingAnchor),
        ])
        window.isOpaque = false
        window.backgroundColor = .clear
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        return state
    }
}

struct MiniBackdrop: View {
    let color: String
    let dark: Bool
    var body: some View {
        ZStack {
            VisualEffect(material: .sidebar)
            Color(nsColor: NSColor(hex: color)).opacity(dark ? 0.35 : 0.55)
        }
        .ignoresSafeArea()
    }
}

struct MiniBar: View {
    let state: MiniState
    let theme: SpaceTheme
    let webView: WKWebView
    let primary: String
    let menu: [(String, () -> Void)]
    let action: () -> Void
    @State private var hoverPrimary = false
    var body: some View {
        HStack(spacing: 4) {
            Spacer().frame(width: 70)
            ToolButton(icon: "chevron.left", help: T("Précédent"), enabled: state.canBack, theme: theme) { webView.goBack() }
            ToolButton(icon: "chevron.right", help: T("Suivant"), enabled: state.canForward, theme: theme) { webView.goForward() }
            ToolButton(icon: state.loading ? "xmark" : "arrow.clockwise", help: T("Recharger"), theme: theme) { if state.loading { webView.stopLoading() } else { _ = webView.reload() } }
            HStack(spacing: 6) {
                Image(systemName: state.secure ? "lock.fill" : "exclamationmark.triangle.fill").font(.system(size: 10))
                    .foregroundStyle(state.secure ? theme.dim : Color.orange)
                Text(state.host).fontWeight(.medium).foregroundStyle(theme.text).lineLimit(1).layoutPriority(2)
                if !state.title.isEmpty { Text(state.title).foregroundStyle(theme.dim).lineLimit(1).truncationMode(.tail) }
            }
            .font(.system(size: 12.5))
            .padding(.horizontal, 10).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8).fill(theme.hover))
            .overlay(alignment: .bottomLeading) {
                if state.loading {
                    GeometryReader { g in Capsule().fill(theme.focus).frame(width: g.size.width * max(0.08, state.progress), height: 2) }
                        .frame(height: 2).padding(.horizontal, 6).transition(.opacity)
                }
            }
            .padding(.horizontal, 6)
            Spacer(minLength: 4)
            Button(action: action) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.forward.square").font(.system(size: 11.5, weight: .semibold))
                    Text(primary).font(.system(size: 12, weight: .semibold))
                    Text("⌘O").font(.system(size: 11)).foregroundStyle(theme.dim)
                }
                .foregroundStyle(theme.text)
                .padding(.horizontal, 12).frame(height: 28)
                .background(Capsule().fill(hoverPrimary ? theme.active : theme.hover))
                .overlay(Capsule().strokeBorder(theme.line))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain).focusable(false)
            .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hoverPrimary = h } }
            .contextMenu { ForEach(Array(menu.enumerated()), id: \.offset) { _, m in Button(m.0) { m.1() } } }
            if !menu.isEmpty {
                Menu { ForEach(Array(menu.enumerated()), id: \.offset) { _, m in Button(m.0) { m.1() } } } label: { Image(systemName: "chevron.down") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().foregroundStyle(theme.dim)
                    .help(T("Ouvrir dans un autre espace"))
            }
        }
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .environment(\.colorScheme, theme.dark ? .dark : .light)
    }
}
