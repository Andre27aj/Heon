// Héon — une fenêtre : sidebar (SwiftUI) + zone des pages (AppKit, WKWebView) + surcouches.
// Chaque fenêtre choisit son espace et son onglet ; l'état (espaces, onglets) est commun.
import AppKit
import SwiftUI
import WebKit
import Observation
import HeonCore

enum Overlay: Equatable {
    case none
    case command(editURL: Bool)
    case switcher
}

@Observable
final class WindowModel {
    var spaceId: String
    var activeBySpace: [String: String] = [:]
    var overlay: Overlay = .none
    var findVisible = false
    var findText = ""
    var sidebarPeek = false          // sidebar masquée mais affichée au bord gauche
    var toast: String?
    var switcherIds: [String] = []
    var switcherIndex = 0
    var lockedPrivate = false        // fenêtre de navigation privée : un seul espace, privé
    var spaceSlide: CGFloat = 0      // glissement horizontal pendant le changement d'espace
    var pendingOffer: (id: String, host: String, username: String, update: Bool)?
    var nextMeeting: CalendarEvent?
    var aiPanel: String?             // réponse de l'IA (Demander à la page)
    var aiBusy = false

    init(spaceId: String) { self.spaceId = spaceId }
    var activeId: String? { activeBySpace[spaceId] }
}

final class BrowserWindowController: NSWindowController, NSWindowDelegate {
    let model: WindowModel
    let root = RootView()
    private var sidebarHost: NSHostingView<AnyView>!
    private var topHost: NSHostingView<AnyView>!
    private var backdropHost: NSHostingView<AnyView>!
    private var overlayHost: NSHostingView<AnyView>!
    let webHost = WebHostView()
    let card = NSView()
    let glow = GlowView()
    private var emptyHost: NSHostingView<AnyView>!
    private var crashHost: NSHostingView<AnyView>!
    private var shown: [String] = []
    private var thumbTimer: Timer?
    private var resizing = false
    var recentOrder: [String] = []   // onglets du plus récent au plus ancien (⌃Tab)

    var store: Store { Store.shared }
    var engine: WebEngine { WebEngine.shared }

    init(spaceId: String, privateWindow: Bool = false) {
        model = WindowModel(spaceId: spaceId)
        model.lockedPrivate = privateWindow
        let w = HeonWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 860),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = false
        w.minSize = NSSize(width: 640, height: 420)
        w.tabbingMode = .disallowed
        w.isReleasedWhenClosed = false
        w.collectionBehavior.insert(.fullScreenPrimary)
        super.init(window: w)
        w.delegate = self
        w.controller = self
        if let a = store.state.activeTabBySpace[spaceId], let id = a { model.activeBySpace[spaceId] = id }
        for (k, v) in store.state.activeTabBySpace { if let v { model.activeBySpace[k] = v } }
        build()
        restoreFrame()
        thumbTimer = Timer.scheduledTimer(withTimeInterval: 6, repeats: true) { [weak self] _ in self?.snapVisible() }
        observe()
    }
    required init?(coder: NSCoder) { fatalError() }

    // ---------- construction ----------
    private func build() {
        guard let w = window else { return }
        w.contentView = root
        root.wantsLayer = true
        let env = { (v: AnyView) -> AnyView in AnyView(v.environment(self.model).environment(Store.shared).environment(\.controller, self)) }
        backdropHost = NSHostingView(rootView: env(AnyView(SpaceBackdrop())))
        sidebarHost = NSHostingView(rootView: env(AnyView(SidebarView())))
        sidebarHost.sizingOptions = []
        topHost = NSHostingView(rootView: env(AnyView(TopBar())))
        topHost.sizingOptions = []
        emptyHost = NSHostingView(rootView: env(AnyView(EmptyState())))
        crashHost = NSHostingView(rootView: env(AnyView(SadTab())))
        overlayHost = PassthroughHostingView(rootView: env(AnyView(OverlayLayer())))
        overlayHost.sizingOptions = []

        card.wantsLayer = true
        card.layer?.cornerRadius = 10
        card.layer?.masksToBounds = true
        card.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        let shadowBox = ShadowBox()
        shadowBox.addSubview(card)

        for v in [backdropHost!, sidebarHost!, shadowBox, overlayHost!] as [NSView] { root.addSubview(v) }
        card.addSubview(webHost)
        card.addSubview(emptyHost)
        card.addSubview(crashHost)
        card.addSubview(topHost)
        root.addSubview(glow, positioned: .above, relativeTo: shadowBox)
        root.layoutHandler = { [weak self] in self?.layout() }
        root.sidebarResize = { [weak self] dx, done in self?.resizeSidebar(dx, done) }
        root.cardBox = shadowBox
    }

    private func observe() {
        // redessine la zone des pages quand l'onglet actif, l'espace ou le split change
        withObservationTracking {
            _ = model.spaceId; _ = model.activeBySpace; _ = store.state.split; _ = store.state.settings.sidebarVisible; _ = model.sidebarPeek
            _ = store.state.spaces.count
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.refresh(); self?.observe() }
        }
    }

    var sidebarWidth: CGFloat { CGFloat(store.state.settings.sidebarWidth) }
    var sidebarVisible: Bool { store.state.settings.sidebarVisible }

    func layout() {
        let b = root.bounds
        backdropHost.frame = b
        let inset: CGFloat = 8
        let sw = sidebarWidth
        let showSidebar = sidebarVisible || model.sidebarPeek
        sidebarHost.frame = NSRect(x: 0, y: 0, width: sw, height: b.height)
        sidebarHost.isHidden = !showSidebar
        let left = sidebarVisible ? sw : inset
        let cardFrame = NSRect(x: left, y: inset, width: max(100, b.width - left - inset), height: b.height - inset * 2)
        root.cardBox?.frame = cardFrame
        card.frame = root.cardBox!.bounds
        let topH: CGFloat = 40
        topHost.frame = NSRect(x: 0, y: card.bounds.height - topH, width: card.bounds.width, height: topH)
        let pageFrame = NSRect(x: 0, y: 0, width: card.bounds.width, height: card.bounds.height - topH)
        webHost.frame = pageFrame
        emptyHost.frame = pageFrame
        crashHost.frame = pageFrame
        layoutWebViews()
        glow.frame = cardFrame.insetBy(dx: -6, dy: -6)
        overlayHost.frame = b
        if model.sidebarPeek && !sidebarVisible {
            // sidebar flottante au-dessus de la page
            sidebarHost.removeFromSuperview()
            root.addSubview(sidebarHost, positioned: .above, relativeTo: root.cardBox)
        } else if sidebarHost.superview == nil || root.subviews.firstIndex(of: sidebarHost)! > root.subviews.firstIndex(of: root.cardBox!)! {
            sidebarHost.removeFromSuperview()
            root.addSubview(sidebarHost, positioned: .above, relativeTo: backdropHost)
        }
        // pastilles de fenêtre au-dessus de la sidebar
        if let w = window {
            for t in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { w.standardWindowButton(t)?.isHidden = !showSidebar && !w.styleMask.contains(.fullScreen) }
        }
    }

    private func layoutWebViews() {
        let r = webHost.bounds
        if shown.count == 2 {
            let ratio = CGFloat(store.state.split?.ratio ?? 0.5)
            let w1 = (r.width - 6) * ratio
            engine.existing(shown[0])?.frame = NSRect(x: 0, y: 0, width: w1, height: r.height)
            engine.existing(shown[1])?.frame = NSRect(x: w1 + 6, y: 0, width: r.width - w1 - 6, height: r.height)
            webHost.splitX = w1 + 3
        } else if let id = shown.first {
            engine.existing(id)?.frame = r
            webHost.splitX = nil
        }
        webHost.needsDisplay = true
    }

    private func resizeSidebar(_ dx: CGFloat, _ done: Bool) {
        let nw = max(180, min(480, sidebarWidth + dx))
        store.touch { $0.settings.sidebarWidth = Double(nw) }
        layout()
    }

    // ---------- onglet affiché ----------
    var activeTab: String? { model.activeId }
    var activeWebView: HeonWebView? { engine.existing(activeTab) }
    var space: Space? { store.space(model.spaceId) }

    func refresh() {
        guard window != nil else { return }
        if store.space(model.spaceId) == nil { model.spaceId = store.state.spaces.first(where: { !$0.isPrivate })?.id ?? store.state.spaces[0].id }
        if let a = model.activeId, store.tab(a) == nil { model.activeBySpace[model.spaceId] = nil }
        var ids: [String] = []
        if let a = model.activeId {
            if let s = store.state.split, s.a == a || s.b == a, store.tab(s.a) != nil, store.tab(s.b) != nil { ids = [s.a, s.b] } else { ids = [a] }
        }
        // onglets qu'on quitte : image dans l'image automatique pour une vidéo en cours
        for old in shown where !ids.contains(old) {
            if let v = engine.existing(old), v.superview == webHost {
                AutoPip.leave(v)
                snap(old)
                v.removeFromSuperview()
            }
        }
        shown = ids
        for id in ids {
            guard let v = engine.view(for: id) else { continue }
            if v.superview !== webHost { v.removeFromSuperview(); webHost.addSubview(v) }
            engine.release(id)
            AutoPip.enter(v)
            store.touch { s in s.tabs[id]?.lastActive = nowMs() }
        }
        emptyHost.isHidden = !ids.isEmpty
        crashHost.isHidden = !(ids.first.map { engine.runtime($0).crashed } ?? false)
        layout()
        if let a = model.activeId, let v = engine.existing(a), model.overlay == .none { window?.makeFirstResponder(v) }
        glow.bind(to: model.activeId.map { engine.runtime($0) }, color: NSColor(hex: space?.color ?? "#B9A9F0"), enabled: store.settings.glow)
        updateUserActivity()
        window?.title = model.activeId.map { store.label($0) } ?? "Héon"
    }

    /// Active un onglet (dans son espace).
    func select(_ id: String?) {
        guard let id else { model.activeBySpace[model.spaceId] = nil; return }
        if let sid = store.state.spaceOf(id), sid != model.spaceId, !model.lockedPrivate { model.spaceId = sid }
        if let prev = model.activeId, prev != id { recentOrder.removeAll { $0 == prev }; recentOrder.insert(prev, at: 0) }
        recentOrder.removeAll { $0 == id }
        recentOrder.insert(id, at: 0)
        model.activeBySpace[model.spaceId] = id
        if !model.lockedPrivate, !(space?.isPrivate ?? false) {
            store.touch { s in s.activeTabBySpace[self.model.spaceId] = .some(id); s.activeSpaceId = self.model.spaceId }
        }
        if model.overlay == .command(editURL: false) || model.overlay == .command(editURL: true) { model.overlay = .none }
        engine.runtime(id).crashed = false
    }

    func switchSpace(_ id: String, direction: Int = 0) {
        guard id != model.spaceId, store.space(id) != nil, !model.lockedPrivate else { return }
        model.spaceId = id
        if !(store.space(id)?.isPrivate ?? false) { store.touch { $0.activeSpaceId = id } }
        Sounds.play(.tick)
    }
    func cycleSpace(_ d: Int) {
        let list = store.state.spaces.filter { !$0.isPrivate || $0.id == model.spaceId }
        guard let i = list.firstIndex(where: { $0.id == model.spaceId }), list.count > 1 else { return }
        switchSpace(list[(i + d + list.count) % list.count].id, direction: d)
    }

    // ---------- ouvrir ----------
    /// Ouvre une adresse ou une recherche. `newTab` : nouvel onglet ; sinon dans l'onglet actif.
    func open(_ input: String, newTab: Bool = true, background: Bool = false, after: String? = nil) {
        guard let r = URLs.toUrl(input, engine: store.settings.searchEngine) else { return }
        if !newTab, let v = activeWebView, let u = URL(string: r.url) { v.load(URLRequest(url: u)); return }
        let id = store.createTab(url: r.url, spaceId: model.spaceId, after: after)
        if background {
            engine.view(for: id, hold: true)
            Sounds.play(.pop)
        } else { select(id) }
    }

    func reload(_ id: String? = nil) {
        guard let id = id ?? activeTab else { return }
        if let v = engine.existing(id) {
            if engine.runtime(id).crashed { engine.destroy(id); refresh() } else { v.reload() }
        } else { refresh() }
    }

    func closeActive() {
        guard let id = activeTab else { window?.performClose(nil); return }
        close(id)
    }
    func close(_ id: String) {
        let pinned = store.state.isPinnedLike(id)
        if pinned {
            // un onglet épinglé n'est pas fermé : il est mis en veille et revient à son adresse
            engine.destroy(id)
            if let p = store.tab(id)?.pinnedUrl { store.update(id) { $0.url = p } }
            if activeTab == id { selectNeighbor(of: id, removing: false) }
            return
        }
        if activeTab == id { selectNeighbor(of: id, removing: true) }
        if let s = store.state.split, s.a == id || s.b == id { store.mutate { $0.split = nil } }
        engine.forget(id)
        store.close(id)
        recentOrder.removeAll { $0 == id }
    }
    private func selectNeighbor(of id: String, removing: Bool) {
        // l'onglet précédemment utilisé dans cet espace, sinon le voisin
        let inSpace = Set(store.state.spaceTabIds(model.spaceId) + store.state.favorites)
        if let prev = recentOrder.first(where: { $0 != id && inSpace.contains($0) && store.tab($0) != nil }) { model.activeBySpace[model.spaceId] = prev; return }
        let order = store.state.visibleOrder()
        if let i = order.firstIndex(of: id) {
            let n = order.indices.contains(i + 1) ? order[i + 1] : (i > 0 ? order[i - 1] : nil)
            model.activeBySpace[model.spaceId] = n == id ? nil : n
        } else { model.activeBySpace[model.spaceId] = nil }
    }

    // ---------- aperçus (⌃Tab) ----------
    func snap(_ id: String) {
        guard let v = engine.existing(id), v.window != nil, v.bounds.width > 10 else { return }
        let c = WKSnapshotConfiguration()
        c.snapshotWidth = 400
        v.takeSnapshot(with: c) { img, _ in if let img { self.engine.runtime(id).thumbnail = img } }
    }
    private func snapVisible() { shown.forEach(snap) }

    // ---------- Handoff ----------
    private func updateUserActivity() {
        guard let id = activeTab, let t = store.tab(id), let u = URL(string: t.url), u.scheme?.hasPrefix("http") == true,
              !(space?.isPrivate ?? false) else { window?.contentView?.userActivity?.invalidate(); return }
        let a = window?.contentView?.userActivity ?? NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        a.webpageURL = u
        a.title = t.title
        window?.contentView?.userActivity = a
        a.becomeCurrent()
    }

    // ---------- fenêtre ----------
    private func restoreFrame() {
        guard let w = window else { return }
        if let f = JSONFile.readAny("window.json") as? [String: Any], let x = f["x"] as? Double, let y = f["y"] as? Double,
           let wd = f["width"] as? Double, let h = f["height"] as? Double, let screen = NSScreen.main {
            // window.json (Electron) : origine en haut à gauche
            let top = screen.frame.maxY
            w.setFrame(NSRect(x: x, y: top - y - h, width: wd, height: h), display: false)
            if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(w.frame) }) { w.center() }
        } else { w.center() }
    }
    func saveFrame() {
        guard let w = window, let screen = NSScreen.main, !model.lockedPrivate else { return }
        let f = w.frame
        JSONFile.writeAny(["x": f.minX, "y": screen.frame.maxY - f.maxY, "width": f.width, "height": f.height, "maximized": w.isZoomed], "window.json")
    }
    func windowDidResize(_ notification: Notification) { layout() }
    func windowDidEndLiveResize(_ notification: Notification) { saveFrame() }
    func windowDidMove(_ notification: Notification) { saveFrame() }
    func windowDidEnterFullScreen(_ notification: Notification) { layout() }
    func windowDidExitFullScreen(_ notification: Notification) { layout() }
    func windowDidBecomeKey(_ notification: Notification) { AppDelegate.shared.focused = self }
    func windowWillClose(_ notification: Notification) {
        thumbTimer?.invalidate()
        for id in shown { engine.existing(id)?.removeFromSuperview() }
        if model.lockedPrivate || (space?.isPrivate ?? false) {
            // fenêtre privée : tout est effacé à la fermeture
            let sid = model.spaceId
            if store.space(sid)?.isPrivate == true {
                for t in store.state.spaceTabIds(sid) { engine.forget(t) }
                store.deleteSpace(sid)
                engine.dropPrivateStore(sid)
            }
        }
        AppDelegate.shared.windowClosed(self)
    }
}

// MARK: - Vues AppKit
final class HeonWindow: NSWindow {
    weak var controller: BrowserWindowController?
}

/// Contenu de la fenêtre : relaie la mise en page et la poignée de la sidebar.
final class RootView: NSView {
    var layoutHandler: (() -> Void)?
    var sidebarResize: ((CGFloat, Bool) -> Void)?
    weak var cardBox: NSView?
    private var dragX: CGFloat?
    override var isFlipped: Bool { false }
    override func layout() { super.layout(); layoutHandler?() }
    override func resizeSubviews(withOldSize oldSize: NSSize) { super.resizeSubviews(withOldSize: oldSize); layoutHandler?() }

    private var handleRect: NSRect {
        guard let c = cardBox, c.frame.minX > 20 else { return .zero }
        return NSRect(x: c.frame.minX - 5, y: 0, width: 8, height: bounds.height)
    }
    override func resetCursorRects() { addCursorRect(handleRect, cursor: .resizeLeftRight) }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        if handleRect.contains(p) { return self }
        return super.hitTest(point)
    }
    override func mouseDown(with e: NSEvent) { dragX = e.locationInWindow.x }
    override func mouseDragged(with e: NSEvent) {
        guard let x = dragX else { return }
        sidebarResize?(e.locationInWindow.x - x, false)
        dragX = e.locationInWindow.x
    }
    override func mouseUp(with e: NSEvent) { dragX = nil; sidebarResize?(0, true); window?.invalidateCursorRects(for: self) }
}

/// Ombre portée de la carte des pages.
final class ShadowBox: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        shadow = NSShadow()
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.18
        layer?.shadowRadius = 6
        layer?.shadowOffset = CGSize(width: 0, height: -1)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func resizeSubviews(withOldSize oldSize: NSSize) { subviews.forEach { $0.frame = bounds } }
}

/// Zone des pages (séparateur du split view).
final class WebHostView: NSView {
    var splitX: CGFloat?
    var onSplitDrag: ((CGFloat) -> Void)?
    override var isFlipped: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
        if let x = splitX {
            NSColor.separatorColor.setFill()
            NSRect(x: x - 0.5, y: 0, width: 1, height: bounds.height).fill()
        }
    }
    override func resetCursorRects() { if let x = splitX { addCursorRect(NSRect(x: x - 3, y: 0, width: 6, height: bounds.height), cursor: .resizeLeftRight) } }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        if let x = splitX, abs(p.x - x) < 4 { return self }
        return super.hitTest(point)
    }
    override func mouseDragged(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let ratio = max(0.2, min(0.8, p.x / bounds.width))
        Store.shared.touch { s in s.split?.ratio = Double(ratio) }
        superview?.superview?.superview?.needsLayout = true
        (window as? HeonWindow)?.controller?.layout()
    }
}

/// Surcouche SwiftUI qui laisse passer les clics là où elle n'affiche rien.
final class PassthroughHostingView<V: View>: NSHostingView<V> {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = super.hitTest(point)
        return v === self ? nil : v
    }
}

/// Lueur de chargement : le bord de la page s'illumine à la couleur de l'espace.
final class GlowView: NSView {
    private let shape = CAShapeLayer()
    private var observation: Any?
    private weak var runtime: TabRuntime?
    private var enabled = true
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(shape)
        shape.fillColor = nil
        shape.lineWidth = 2
        shape.shadowRadius = 8
        shape.shadowOpacity = 1
        shape.shadowOffset = .zero
        shape.opacity = 0
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        shape.frame = bounds
        shape.path = CGPath(roundedRect: bounds.insetBy(dx: 6, dy: 6), cornerWidth: 10, cornerHeight: 10, transform: nil)
    }
    func bind(to r: TabRuntime?, color: NSColor, enabled: Bool) {
        runtime = r
        self.enabled = enabled
        shape.strokeColor = color.cgColor
        shape.shadowColor = color.cgColor
        track()
    }
    private func track() {
        guard let r = runtime else { setLoading(false, 1); return }
        withObservationTracking { setLoading(r.loading, r.progress) } onChange: { [weak self] in DispatchQueue.main.async { self?.track() } }
    }
    private func setLoading(_ loading: Bool, _ progress: Double) {
        let target: Float = enabled && loading ? Float(0.35 + 0.5 * (1 - progress)) : 0
        if abs(shape.opacity - target) < 0.02 { return }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = shape.presentation()?.opacity ?? shape.opacity
        a.toValue = target
        a.duration = loading ? 0.25 : 0.6
        shape.add(a, forKey: "o")
        shape.opacity = target
        if loading, shape.animation(forKey: "pulse") == nil {
            let p = CABasicAnimation(keyPath: "shadowRadius")
            p.fromValue = 4; p.toValue = 12; p.duration = 0.9; p.autoreverses = true; p.repeatCount = .infinity
            shape.add(p, forKey: "pulse")
        } else if !loading { shape.removeAnimation(forKey: "pulse") }
    }
}

// MARK: - Accès au contrôleur depuis SwiftUI
private struct ControllerKey: EnvironmentKey { static let defaultValue: BrowserWindowController? = nil }
extension EnvironmentValues {
    var controller: BrowserWindowController? {
        get { self[ControllerKey.self] }
        set { self[ControllerKey.self] = newValue }
    }
}
