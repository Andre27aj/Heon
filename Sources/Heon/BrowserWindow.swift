// Héon — une fenêtre : sidebar (SwiftUI) + pages (AppKit, WKWebView) + surcouches.
// Disposition : fenêtre translucide teintée par l'espace, sidebar à gauche
// (boutons, adresse, favoris, onglets), la page en carte arrondie à droite.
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

struct Toast: Equatable {
    var text: String
    var action: String? = nil
    var id = UUID()
    static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
}

@Observable
final class WindowModel {
    var spaceId: String
    var activeBySpace: [String: String] = [:]
    var overlay: Overlay = .none
    var findVisible = false
    var findText = ""
    var commandPrefill = ""   // texte déjà tapé à l'ouverture de ⌘T (« / » : recherche dans tous les onglets)
    var sidebarPeek = false          // sidebar masquée mais affichée au bord gauche
    var toastItem: Toast?
    @ObservationIgnored var toastHandler: (() -> Void)?
    var switcherIds: [String] = []
    var switcherIndex = 0
    var lockedPrivate = false        // fenêtre de navigation privée : un seul espace, privé
    var spaceDirection = 1           // sens du glissement au changement d'espace
    var spaceSlide: CGFloat = 0      // glissement pendant le balayage à deux doigts
    var pendingOffer: (id: String, host: String, username: String, update: Bool)?
    var nextMeeting: CalendarEvent?
    var aiPanel: String?             // réponse de l'IA (Demander à la page)
    var aiRequest: UUID?             // demande à l'IA en cours (une réponse d'une demande fermée est ignorée)
    var aiQuestion: String?          // question libre (⌘T) : affichée en tête du panneau, sinon « Demander à la page »
    var aiBusy = false
    var notesOpen = false
    var miniTab: String?             // mini-lecteur vidéo dans la barre latérale (onglet quitté qui joue une vidéo)            // carnet de l'espace déplié dans la barre latérale
    var selection: Set<String> = []  // plusieurs onglets sélectionnés (⌘ clic, ⇧ clic)
    var anchor: String?
    var draggingTab: String?         // onglet en cours de glisser (zone « split view » sur la page)
    var fullscreen = false
    var trafficLights = true
    var downloadPulse = 0            // +1 à chaque téléchargement : le bouton Téléchargements « pulse »
    var splitPicker = false          // barre de commande ouverte pour choisir l'onglet du split view         // pastilles de la fenêtre affichées (place réservée en haut de la sidebar)

    init(spaceId: String) { self.spaceId = spaceId }
    var activeId: String? { activeBySpace[spaceId] }

    /// Message en bas de la page. `action` : bouton (ex. « Annuler »).
    var toast: String? {
        get { toastItem?.text }
        set { toastItem = newValue.map { Toast(text: $0) }; toastHandler = nil }
    }
    func show(_ text: String, action: String? = nil, seconds: Double = 2.4, handler: (() -> Void)? = nil) {
        let t = Toast(text: text, action: action)
        toastItem = t
        toastHandler = handler
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            if self?.toastItem?.id == t.id { withAnimation(.easeOut(duration: 0.22)) { self?.toastItem = nil } }
        }
    }
}

final class BrowserWindowController: NSWindowController, NSWindowDelegate {
    let model: WindowModel
    let root = RootView()
    let sidebarHandle = ResizeHandleView()
    let splitHandle = ResizeHandleView()
    private var backdropHost: NSHostingView<AnyView>!
    private var sidebarHost: NSHostingView<AnyView>!
    private var overlayHost: NSHostingView<AnyView>!
    private var emptyHost: NSHostingView<AnyView>!
    private var crashHost: NSHostingView<AnyView>!
    /// Zone des pages (sous la sidebar à droite) : une carte arrondie par page affichée.
    let webHost = NSView()
    private var panes: [String: PaneView] = [:]
    /// Auto-test : cadres des pages et de la sidebar.
    var testPanes: [String: PaneView] { panes }
    var testSidebarFrame: NSRect { sidebarHost.frame }
    var testSidebarLook: (alpha: CGFloat, hasBackground: Bool) { (sidebarHost.alphaValue, sidebarHost.layer?.backgroundColor != nil) }
    let glow = GlowView()
    private var shown: [String] = []
    func isShowing(_ id: String) -> Bool { shown.contains(id) }
    func showsPlaceholder(_ id: String) -> Bool { panes[id]?.placeholderShown ?? false }
    private var thumbTimer: Timer?
    private var mouseMonitor: Any?
    private var signature = ""
    var recentOrder: [String] = []   // onglets du plus récent au plus ancien (⌃Tab)

    static let topHeight: CGFloat = 46   // rangée des pastilles de fenêtre et des boutons
    static var gap: CGFloat { UI.gap }   // marge autour de la carte (Réglages › Apparence)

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
        w.minSize = NSSize(width: 720, height: 460)
        w.tabbingMode = .disallowed
        w.isReleasedWhenClosed = false
        w.isOpaque = false
        w.backgroundColor = .clear
        w.acceptsMouseMovedEvents = true
        w.collectionBehavior.insert(.fullScreenPrimary)
        super.init(window: w)
        w.delegate = self
        w.controller = self
        // au lancement, aucune page n'est ouverte : on choisit dans la sidebar (comme avant)
        // onglets récents (⌃Tab) : seulement ceux ouverts depuis le lancement, remplis à chaque sélection
        recentOrder = []
        build()
        restoreFrame()
        // aperçus d'onglets : pris quand on quitte un onglet et à l'ouverture de ⌃Tab — plus de capture périodique
        // (un rendu forcé de la page, vidéo comprise, toutes les 6 s, pour rien)
        observe()
        installMouseMonitor()
    }
    required init?(coder: NSCoder) { fatalError() }

    // ---------- construction ----------
    private func build() {
        guard let w = window else { return }
        w.contentView = root
        root.wantsLayer = true
        let env = { (v: AnyView) -> AnyView in AnyView(v.environment(self.model).environment(Store.shared).environment(\.weakController, WeakController(self))) }
        backdropHost = NSHostingView(rootView: env(AnyView(SpaceBackdrop())))
        sidebarHost = NSHostingView(rootView: env(AnyView(SidebarView())))
        sidebarHost.sizingOptions = []
        emptyHost = HideableHostingView(rootView: env(AnyView(NewTabPage())))
        crashHost = HideableHostingView(rootView: env(AnyView(SadTab())))
        overlayHost = PassthroughHostingView(rootView: env(AnyView(OverlayLayer())))
        overlayHost.sizingOptions = []
        // pas de marge de la barre de titre : la rangée du haut de la sidebar est celle des pastilles (comme avant)
        for h in [backdropHost!, sidebarHost!, emptyHost!, crashHost!, overlayHost!] { h.safeAreaRegions = [] }
        for v in [emptyHost!, crashHost!] {
            v.wantsLayer = true
            v.layer?.cornerRadius = UI.corner
            v.layer?.masksToBounds = true
        }
        webHost.wantsLayer = true
        root.addSubview(backdropHost)
        root.addSubview(webHost)
        root.addSubview(emptyHost)
        root.addSubview(crashHost)
        root.addSubview(sidebarHost)
        root.addSubview(glow)
        root.addSubview(sidebarHandle)
        root.addSubview(splitHandle)
        root.addSubview(overlayHost)
        root.layoutHandler = { [weak self] in self?.layout() }
        sidebarHandle.onDrag = { [weak self] _, dx in self?.resizeSidebar(dx) }
        splitHandle.onDrag = { [weak self] x, _ in self?.resizeSplit(toWindowX: x) }
        splitHandle.onEnd = { [weak self] in self?.store.mutate { _ in } } // enregistre la proportion
    }

    /// Redessine la zone des pages seulement quand ce qui la concerne change (onglet actif, espace, split, sidebar).
    /// L'état entier change souvent (titre, dernier usage…) : comparer une signature évite de tout refaire en boucle.
    private func observe() {
        withObservationTracking {
            _ = model.spaceId; _ = model.activeBySpace; _ = model.sidebarPeek; _ = model.fullscreen
            _ = store.state; _ = Night.shared.isNight
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                let sig = self.currentSignature()
                if sig != self.signature { self.refresh() }
                self.observe()
            }
        }
    }
    private func currentSignature() -> String {
        let s = store.state
        let split = s.split.map { "\($0.a)|\($0.b)|\($0.ratio)" } ?? "-"
        let alive = model.activeId.map { store.tab($0) != nil } ?? false
        return [model.spaceId, model.activeId ?? "-", "\(alive)", split, "\(s.settings.sidebarVisible)", "\(Int(s.settings.sidebarWidth))",
                "\(model.sidebarPeek)", "\(model.fullscreen)", "\(s.spaces.count)", "\(s.settings.glow)", s.space(model.spaceId)?.shownColor ?? "", "\(s.settings.ui.hashValue)"].joined(separator: "#")
    }

    private var lastActivated: String?
    var sidebarWidth: CGFloat { CGFloat(store.state.settings.sidebarWidth) }
    var sidebarVisible: Bool { store.state.settings.sidebarVisible && !model.fullscreen }
    var sidebarRight: Bool { store.state.settings.ui.sidebarRight }
    /// Réglages d'apparence changés : mise en page, contour, lueur.
    func restyle() {
        signature = ""
        refresh()
    }

    /// Mise en page. `animated` : sidebar qui apparaît / disparaît en douceur.
    func layout(animated: Bool = false) {
        let b = root.bounds
        guard b.width > 0 else { return }
        let fs = window?.styleMask.contains(.fullScreen) ?? false
        if model.fullscreen != fs { model.fullscreen = fs }
        backdropHost.frame = b
        overlayHost.frame = b
        let g = model.fullscreen ? 0 : Self.gap
        let sw = sidebarWidth
        let right = sidebarRight
        // sidebar à gauche (par défaut) ou à droite : la page prend le reste, avec la marge choisie
        let lead = sidebarVisible && !right ? sw : g, trail = sidebarVisible && right ? sw : g
        let card = NSRect(x: lead, y: g, width: max(100, b.width - lead - trail), height: b.height - g * 2)
        // sidebar : dans la fenêtre, ou flottante au bord quand elle est masquée
        // pendant qu'elle se rétracte, la sidebar flottante garde son fond et son ombre (sinon elle devient transparente en glissant)
        let floating = !sidebarVisible && (model.sidebarPeek || peekClosing) && !model.fullscreen
        let shownSB = sidebarVisible || (floating && model.sidebarPeek)
        let sbFrame = NSRect(x: right ? (shownSB ? b.width - sw : b.width + 12) : (shownSB ? 0 : -sw - 12), y: 0, width: sw, height: b.height)
        sidebarHost.wantsLayer = true
        let keepStyle = !animated && Date() < peekAnimatingUntil && peekClosing
        if !keepStyle {
        sidebarHost.layer?.cornerRadius = floating ? 12 : 0
        sidebarHost.layer?.maskedCorners = right ? [.layerMinXMinYCorner, .layerMinXMaxYCorner] : [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        sidebarHost.shadow = floating ? { let s = NSShadow(); s.shadowBlurRadius = 30; s.shadowColor = NSColor.black.withAlphaComponent(0.28); return s }() : nil
        sidebarHost.layer?.backgroundColor = floating ? NSColor(hex: space?.shownColor ?? "#B9A9F0").withAlphaComponent(0.97).cgColor : nil
        }
        for v in [emptyHost!, crashHost!] { v.layer?.cornerRadius = model.fullscreen ? 0 : UI.corner }
        // une sortie / rentrée de la sidebar masquée est en cours : une mise en page sans animation (déclenchée par le
        // changement d'état) ne doit pas la placer d'un coup à l'arrivée — c'était l'à-coup
        let peekAnimating = !animated && Date() < peekAnimatingUntil
        let apply = {
            self.webHost.frame = card
            self.emptyHost.frame = card
            self.crashHost.frame = card
            if !peekAnimating { self.sidebarHost.frame = sbFrame }
            self.glow.frame = card.insetBy(dx: -6, dy: -6)
        }
        // sidebar masquée : elle glisse en apparaissant en fondu (et disparaît en fondu en repartant)
        let sbAlpha: CGFloat = sidebarVisible || model.sidebarPeek || model.fullscreen ? 1 : 0
        if animated && !UI.reduceMotion {
            let peeking = floating
            let gen = peekGen   // la fin d'une animation ne concerne que le mouvement qui l'a lancée
            NSAnimationContext.runAnimationGroup({ ctx in
                // courbe douce au départ comme à l'arrivée ; la sortie au bord est un peu plus lente que la rentrée
                ctx.duration = peeking ? (self.model.sidebarPeek ? 0.34 : 0.26) : 0.28
                ctx.timingFunction = peeking ? CAMediaTimingFunction(controlPoints: 0.25, 0.75, 0.3, 1) : CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
                ctx.allowsImplicitAnimation = true
                self.webHost.animator().frame = card
                self.emptyHost.animator().frame = card
                self.crashHost.animator().frame = card
                self.sidebarHost.animator().frame = sbFrame
                self.sidebarHost.animator().alphaValue = sbAlpha
                self.glow.animator().frame = card.insetBy(dx: -6, dy: -6)
            }, completionHandler: {
                // fin de la rétraction : la sidebar reprend son style normal (sans fond ni ombre), hors de l'écran
                if gen == self.peekGen && self.peekClosing && !self.model.sidebarPeek { self.peekClosing = false; self.layout() }
            })
        } else {
            apply()
            if !peekAnimating {
                sidebarHost.alphaValue = sbAlpha
                if peekClosing && !model.sidebarPeek { peekClosing = false; DispatchQueue.main.async { self.layout() } }
            }
        }
        // poignée du bord de la sidebar (dans la marge entre la sidebar et la page)
        let showSB = sidebarVisible && !model.fullscreen
        sidebarHandle.isHidden = !showSB
        if showSB { sidebarHandle.frame = NSRect(x: right ? b.width - sw - 4 : sw - 4, y: 0, width: 8, height: b.height) }
        layoutPanes()
        positionTrafficLights()
    }

    /// Split view : la séparation suit la souris (entre 20 % et 80 %).
    private func resizeSplit(toWindowX x: CGFloat) {
        let r = webHost.frame
        guard store.state.split != nil, r.width > Self.gap * 4 else { return }
        let ratio = max(0.2, min(0.8, (x - r.minX - Self.gap / 2) / (r.width - Self.gap)))
        store.touch { $0.split?.ratio = Double(ratio) }
        layoutPanes()
    }

    private func layoutPanes() {
        let r = webHost.bounds
        if shown.count == 2 {
            let ratio = CGFloat(store.state.split?.ratio ?? 0.5)
            let w1 = (r.width - Self.gap) * ratio
            panes[shown[0]]?.frame = NSRect(x: 0, y: 0, width: w1, height: r.height)
            panes[shown[1]]?.frame = NSRect(x: w1 + Self.gap, y: 0, width: r.width - w1 - Self.gap, height: r.height)
        } else if let id = shown.first {
            panes[id]?.frame = r
        }
        let outlineAll = UI.prefs.outlineAlways
        for (id, p) in panes {
            p.rounded = !model.fullscreen
            p.focused = (shown.count == 2 || (outlineAll && !model.fullscreen)) && id == model.activeId
            p.restyle(spaceColor: space?.shownColor ?? "#B9A9F0")
        }
        // poignée de la séparation du split view (dans l'espace entre les deux pages)
        splitHandle.isHidden = shown.count != 2
        if shown.count == 2 {
            let w1 = (r.width - Self.gap) * CGFloat(store.state.split?.ratio ?? 0.5)
            splitHandle.frame = NSRect(x: webHost.frame.minX + w1 - 2, y: webHost.frame.minY, width: Self.gap + 4, height: webHost.frame.height)
            root.window?.invalidateCursorRects(for: splitHandle)
        }
    }

    /// Pastilles de la fenêtre centrées dans la rangée du haut de la sidebar (comme Arc / l'ancienne version).
    func positionTrafficLights() {
        guard let w = window, let close = w.standardWindowButton(.closeButton), let titlebar = close.superview,
              let container = titlebar.superview, !model.fullscreen else {
            if model.trafficLights { model.trafficLights = false }
            return
        }
        let h = Self.topHeight
        container.frame = NSRect(x: 0, y: w.frame.height - h, width: container.frame.width, height: h)
        titlebar.frame = container.bounds
        let show = sidebarVisible || model.sidebarPeek
        // sidebar à droite : les pastilles vont dans sa rangée du haut
        let x0: CGFloat = sidebarRight ? w.frame.width - sidebarWidth + 16 : 16
        for (i, t) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            guard let b = w.standardWindowButton(t) else { continue }
            b.setFrameOrigin(NSPoint(x: x0 + CGFloat(i) * 20, y: (h - b.frame.height) / 2))
            b.isHidden = !show
        }
        if model.trafficLights != show { model.trafficLights = show }
    }

    private func resizeSidebar(_ dx: CGFloat) {
        let nw = max(190, min(480, sidebarWidth + (sidebarRight ? -dx : dx)))
        store.touch { $0.settings.sidebarWidth = Double(nw) }
        layout()
    }

    // ---------- sidebar masquée : elle apparaît quand la souris touche le bord gauche ----------
    private func installMouseMonitor() {
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown, .otherMouseDown]) { [weak self] e in
            guard let self, let w = self.window, e.window === w else { return e }
            // boutons latéraux de la souris (4 = précédent, 5 = suivant), comme Safari et Chrome
            if e.type == .otherMouseDown {
                guard e.buttonNumber == 3 || e.buttonNumber == 4 else { return e }
                self.sideButton(back: e.buttonNumber == 3, at: e.locationInWindow)
                return nil
            }
            if e.type == .leftMouseDown {
                // split view : la moitié cliquée devient l'onglet actif (⌘W, ⌘R, ⌘L… agissent sur elle)
                if self.shown.count == 2, let hit = w.contentView?.hitTest(e.locationInWindow),
                   let id = self.shown.first(where: { self.panes[$0].map { hit.isDescendant(of: $0) } ?? false }),
                   id != self.model.activeId {
                    self.model.activeBySpace[self.model.spaceId] = id
                    self.store.touch { $0.tabs[id]?.lastActive = nowMs() }
                    self.layoutPanes()
                }
                return e
            }
            guard !self.sidebarVisible, !self.model.fullscreen else { return e }
            // distance au bord où se trouve la sidebar (gauche, ou droite si elle y est placée)
            let x = self.sidebarRight ? w.frame.width - e.locationInWindow.x : e.locationInWindow.x
            if !self.model.sidebarPeek && x <= 6 {
                // un court arrêt au bord (60 ms) : un passage rapide de la souris ne fait pas sortir la sidebar
                guard self.peekTimer == nil else { return e }
                let t = DispatchWorkItem { [weak self] in
                    guard let self, let w = self.window else { return }
                    self.peekTimer = nil
                    let p = w.mouseLocationOutsideOfEventStream
                    let px = self.sidebarRight ? w.frame.width - p.x : p.x
                    if px <= 8 && p.y >= 0 && p.y <= w.frame.height { self.setPeek(true) }
                }
                self.peekTimer = t
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: t)
            } else if x > 8, let t = self.peekTimer { t.cancel(); self.peekTimer = nil }
            if self.model.sidebarPeek && x > self.sidebarWidth + 24 && self.model.overlay == .none { self.setPeek(false) }
            return e
        }
    }
    /// Précédent / suivant dans la page sous la souris (en split view, la moitié pointée ; sinon l'onglet affiché).
    func sideButton(back: Bool, at point: NSPoint) {
        let hit = window?.contentView?.hitTest(point)
        let id = shown.first(where: { id in panes[id].map { p in hit.map { $0.isDescendant(of: p) } ?? false } ?? false }) ?? activeTab
        guard let v = engine.existing(id) else { return }
        if back { if v.canGoBack { v.goBack() } } else if v.canGoForward { v.goForward() }
    }
    private var peekTimer: DispatchWorkItem?
    private var peekAnimatingUntil = Date.distantPast
    private var peekGen = 0
    /// la sidebar flottante est en train de se rétracter (elle garde fond et ombre jusqu'à la fin)
    private(set) var peekClosing = false
    func setPeek(_ on: Bool) {
        guard model.sidebarPeek != on else { return }
        if !on { peekClosing = true }
        peekGen += 1
        peekAnimatingUntil = Date().addingTimeInterval(0.4)
        model.sidebarPeek = on
        layout(animated: true)
    }

    // ---------- onglet affiché ----------
    var activeTab: String? { model.activeId }
    var activeWebView: HeonWebView? { engine.existing(activeTab) }
    var space: Space? { store.space(model.spaceId) }

    func refresh(animated: Bool = false) {
        guard window != nil else { return }
        if store.space(model.spaceId) == nil { model.spaceId = store.state.spaces.first(where: { !$0.isPrivate })?.id ?? store.state.spaces[0].id }
        if let a = model.activeId, store.tab(a) == nil { model.activeBySpace[model.spaceId] = nil }
        signature = currentSignature()
        var ids: [String] = []
        if let a = model.activeId {
            if store.settings.splitView, let s = store.state.split, s.a == a || s.b == a, store.tab(s.a) != nil, store.tab(s.b) != nil { ids = [s.a, s.b] } else { ids = [a] }
        }
        // onglets qu'on quitte : image dans l'image automatique pour une vidéo en cours
        let changed = shown != ids
        // fondu enchaîné : l'ancienne page reste dessous le temps que la nouvelle apparaisse (pas de flash blanc)
        let crossfade = changed && !ids.isEmpty && shown.count == 1 && ids.count == 1 && !UI.reduceMotion
        for old in shown where !ids.contains(old) {
            if let v = engine.existing(old), v.window === window {
                AutoPip.leave(v, in: self)
                snap(old)
            }
            if crossfade, let p = panes[old] {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak p] in
                    // la page a pu être réaffichée entre-temps (dans un nouveau cadre) : on ne retire que ce cadre
                    p?.removeFromSuperview()
                }
            } else { panes[old]?.removeFromSuperview() }
            panes[old] = nil
        }
        shown = ids
        for id in ids {
            let fresh = engine.existing(id) == nil
            guard let v = engine.view(for: id) else { continue }
            let p = panes[id] ?? PaneView()
            panes[id] = p
            if p.superview !== webHost { webHost.addSubview(p) }
            // en plein écran, la page est dans la fenêtre de WebKit (qui la remet à sa place en sortant) : on n'y touche pas
            // (y compris pendant la sortie : tant que la page est dans la fenêtre plein écran de WebKit, c'est lui qui la remet)
            let inWebKitFullscreen = v.window.map { String(describing: type(of: $0)).contains("FullScreen") } ?? false
            if v.superview !== p.clip, v.fullscreenState == .notInFullscreen, !inWebKitFullscreen { v.removeFromSuperview(); p.setWeb(v) }
            p.setPDF(PDFReader.readers[id])
            // page qui se réveille : son dernier aperçu reste affiché jusqu'à ce qu'elle soit dessinée
            if changed, fresh || (v.isLoading && v.estimatedProgress < 0.6), let img = engine.runtime(id).thumbnail { p.showPlaceholder(img, until: v) }
            if changed { p.fadeIn(from: crossfade ? 0 : 0.4) }
            engine.release(id)
            AutoPip.enter(v, in: self)
        }
        if model.activeId != lastActivated { ExtEvents.activated(model.activeId, previous: lastActivated); lastActivated = model.activeId }
        if let a = model.activeId { store.touch { s in s.tabs[a]?.lastActive = nowMs() } }
        emptyHost.isHidden = !ids.isEmpty
        crashHost.isHidden = !(ids.first.map { engine.runtime($0).crashed } ?? false)
        layout(animated: animated)
        if let a = model.activeId, let v = engine.existing(a), model.overlay == .none, changed { window?.makeFirstResponder(PDFReader.readers[a]?.pdf ?? v) }
        let glowHex = UI.prefs.glowColor.isEmpty ? (space?.shownColor ?? "#B9A9F0") : UI.prefs.glowColor
        glow.bind(to: model.activeId.map { engine.runtime($0) }, color: NSColor(hex: glowHex), enabled: store.settings.glow)
        AppIcon.apply()
        updateUserActivity()
        window?.title = model.activeId.map { store.label($0) } ?? "Héon"
    }

    /// Active un onglet (dans son espace).
    func select(_ id: String?) {
        model.selection = []
        guard let id else { model.activeBySpace[model.spaceId] = nil; return }
        if let sid = store.state.spaceOf(id), sid != model.spaceId, !model.lockedPrivate { model.spaceId = sid }
        recentOrder.removeAll { $0 == id }
        recentOrder.insert(id, at: 0)
        model.activeBySpace[model.spaceId] = id
        if !model.lockedPrivate, !(space?.isPrivate ?? false) {
            let sid = model.spaceId
            store.touch { s in s.activeTabBySpace[sid] = .some(id); s.activeSpaceId = sid }
        }
        if case .command = model.overlay { model.overlay = .none }
        engine.runtime(id).crashed = false
        if !sidebarVisible { setPeek(false) }
    }

    func switchSpace(_ id: String, direction: Int = 0) {
        guard id != model.spaceId, store.space(id) != nil, !model.lockedPrivate else { return }
        let from = store.state.spaceIndex(model.spaceId) ?? 0, to = store.state.spaceIndex(id) ?? 0
        model.spaceDirection = direction != 0 ? direction : (to >= from ? 1 : -1)
        withAnimation(.easeOut(duration: 0.3)) { model.spaceId = id }
        model.selection = []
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
        if !newTab, let v = activeWebView, let u = URL(string: r.url) { v.heonLoad(u); return }
        let id = store.createTab(url: r.url, spaceId: model.spaceId, after: after)
        // page déjà préparée pendant la frappe dans ⌘T : affichée tout de suite
        if let pre = Prerender.shared.take(r.url, spaceId: model.spaceId) { engine.adopt(pre, id: id) }
        if background {
            engine.view(for: id, hold: true)
            Sounds.play(.pop)
        } else { select(id) }
    }

    /// Ouvre une adresse à côté de l'onglet actuel (split view).
    func openBeside(_ url: String) {
        guard let a = activeTab, store.settings.splitView else { open(url); return }
        let id = store.createTab(url: url, spaceId: model.spaceId, after: a)
        store.mutate { $0.split = Split(a: a, b: id) }
        select(id)
    }

    func reload(_ id: String? = nil) {
        guard let id = id ?? activeTab else { return }
        if let v = engine.existing(id) {
            if engine.runtime(id).crashed { engine.destroy(id); refresh() } else { v.reload() }
        } else { refresh() }
    }

    func closeActive() {
        if model.selection.count > 1 { closeMany(Array(model.selection)); return }
        if let id = activeTab { close(id) }
    }
    func close(_ id: String) {
        // split view : on le quitte d'abord, et l'autre moitié reste affichée (sinon l'onglet fermé
        // revenait aussitôt, recréé par le split encore actif)
        var partner: String?
        if let s = store.state.split, s.a == id || s.b == id {
            partner = s.a == id ? s.b : s.a
            store.mutate { $0.split = nil }
        }
        if activeTab == id {
            if let partner, store.tab(partner) != nil {
                model.activeBySpace[model.spaceId] = partner
                store.touch { $0.tabs[partner]?.lastActive = nowMs() }
            } else { selectNeighbor(of: id) }
        }
        // fermé = plus proposé par ⌃Tab (dans aucune fenêtre), même un épinglé qui reste dans la barre
        for w in AppDelegate.shared.windows { w.recentOrder.removeAll { $0 == id } }
        if store.state.isPinnedLike(id) {
            // un onglet épinglé n'est pas fermé : il est mis en veille et revient à son adresse
            store.noteSlept(id)
            panes[id]?.removeFromSuperview(); panes[id] = nil
            engine.destroy(id)
            if let p = store.tab(id)?.pinnedUrl { store.update(id) { $0.url = p } }
            refresh()
            return
        }
        panes[id]?.removeFromSuperview(); panes[id] = nil
        engine.forget(id)
        store.close(id)
        recentOrder.removeAll { $0 == id }
        model.selection.remove(id)
    }
    func closeMany(_ ids: [String]) {
        let n = ids.count
        for id in ids { close(id) }
        model.selection = []
        model.show(T("{0} onglets fermés", n), action: T("Rouvrir"), seconds: 5) { [weak self] in
            for _ in 0..<n { if let id = Store.shared.reopen() { self?.select(id) } }
        }
    }
    /// Après une fermeture : l'onglet déjà ouvert utilisé le plus récemment
    /// dans l'espace (ou les favoris) ; s'il n'y en a pas, aucun : page vide. Jamais un onglet en veille.
    /// Met des onglets de côté : ils quittent la sidebar (pages refermées) et restent dans « Mis de côté », rouvrables d'un clic.
    func stashMany(_ ids: [String]) {
        let order = store.state.visibleOrder()
        let sorted = ids.filter { store.tab($0) != nil }.sorted { (order.firstIndex(of: $0) ?? .max) < (order.firstIndex(of: $1) ?? .max) }
        guard !sorted.isEmpty else { return }
        if let s = store.state.split, sorted.contains(s.a) || sorted.contains(s.b) { store.mutate { $0.split = nil } }
        let wasActive = activeTab.map { sorted.contains($0) } ?? false
        let first = store.tab(sorted[0])
        let host = URLs.hostOf(first?.url ?? "").replacingOccurrences(of: "www.", with: "")
        let name = sorted.count == 1 ? (first?.customTitle ?? first?.title ?? host)
            : T("{0} et {1} autres", host.isEmpty ? (first?.title ?? "") : host, sorted.count - 1)
        let sid = store.state.spaceOf(sorted[0]) ?? model.spaceId
        for id in sorted {
            panes[id]?.removeFromSuperview(); panes[id] = nil
            engine.forget(id)
            recentOrder.removeAll { $0 == id }
        }
        var st: Stash?
        withAnimation(.spring(duration: 0.3)) { store.mutate { st = $0.stash(sorted, name: name, spaceId: sid) } }
        model.selection = []
        if wasActive { selectNeighbor(of: sorted[0]) }
        guard let st else { return }
        model.show(T("{0} onglets mis de côté", sorted.count), action: T("Annuler"), seconds: 5) { [weak self] in self?.restoreStash(st.id) }
    }
    /// Rouvre un groupe mis de côté (dans les onglets du jour) et affiche son premier onglet.
    func restoreStash(_ id: String) {
        var ids: [String] = []
        withAnimation(.spring(duration: 0.3)) { store.mutate { ids = $0.restoreStash(id, fallbackSpace: model.spaceId) } }
        if let f = ids.first { select(f) }
    }

    private func selectNeighbor(of id: String) {
        let pool = (store.state.spaceTabIds(model.spaceId) + store.state.favorites).filter {
            $0 != id && store.tab($0) != nil && engine.existing($0) != nil
        }
        let next = pool.max { (store.tab($0)?.lastActive ?? 0) < (store.tab($1)?.lastActive ?? 0) }
        model.activeBySpace[model.spaceId] = next
        if let next { store.touch { $0.tabs[next]?.lastActive = nowMs() } }
    }

    // ---------- aperçus (⌃Tab) ----------
    func snap(_ id: String) {
        guard let v = engine.existing(id), v.window != nil, v.bounds.width > 10 else { return }
        let c = WKSnapshotConfiguration()
        // assez grand pour servir d'image d'attente au réveil de l'onglet (et pour les aperçus de ⌃Tab)
        c.snapshotWidth = NSNumber(value: Double(min(v.bounds.width, 1200)))
        v.takeSnapshot(with: c) { img, _ in if let img { self.engine.runtime(id).thumbnail = img } }
    }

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
        if !model.lockedPrivate, let f = JSONFile.readAny("window.json") as? [String: Any], let x = f["x"] as? Double, let y = f["y"] as? Double,
           let wd = f["width"] as? Double, let h = f["height"] as? Double, let screen = NSScreen.main {
            // window.json : origine en haut à gauche
            w.setFrame(NSRect(x: x, y: screen.frame.maxY - y - h, width: wd, height: h), display: false)
            if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(w.frame) }) { w.center() }
        } else { w.center() }
    }
    func saveFrame() {
        guard let w = window, let screen = NSScreen.main, !model.lockedPrivate, !model.fullscreen else { return }
        let f = w.frame
        JSONFile.writeAny(["x": f.minX, "y": screen.frame.maxY - f.maxY, "width": f.width, "height": f.height, "maximized": w.isZoomed], "window.json")
    }
    func windowDidResize(_ notification: Notification) { layout() }
    func windowDidEndLiveResize(_ notification: Notification) { saveFrame() }
    func windowDidMove(_ notification: Notification) { saveFrame() }
    func windowWillEnterFullScreen(_ notification: Notification) { model.fullscreen = true }
    func windowDidExitFullScreen(_ notification: Notification) { model.fullscreen = false; layout() }
    func windowDidBecomeKey(_ notification: Notification) { AppDelegate.shared.focused = self; ExtEvents.focused(self) }
    func windowWillClose(_ notification: Notification) {
        thumbTimer?.invalidate()
        if let m = mouseMonitor { NSEvent.removeMonitor(m) }
        for p in panes.values { p.removeFromSuperview() }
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

/// Contenu de la fenêtre : relaie la mise en page.
final class RootView: NSView {
    var layoutHandler: (() -> Void)?
    override func layout() { super.layout(); layoutHandler?() }
}

/// Poignée de redimensionnement (bord de la sidebar, séparation du split view) : une vue posée au-dessus des
/// pages et de la sidebar, pour que le curseur ⟺ ne soit pas écrasé par celui de la page web ou de SwiftUI.
final class ResizeHandleView: NSView {
    var onDrag: ((_ windowX: CGFloat, _ dx: CGFloat) -> Void)?
    var onEnd: (() -> Void)?
    private var lastX: CGFloat?
    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func cursorUpdate(with event: NSEvent) { NSCursor.resizeLeftRight.set() }
    override func mouseEntered(with event: NSEvent) { NSCursor.resizeLeftRight.set() }
    override func mouseExited(with event: NSEvent) { if lastX == nil { NSCursor.arrow.set() } }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) {
        lastX = e.locationInWindow.x
        NSCursor.resizeLeftRight.push()
    }
    override func mouseDragged(with e: NSEvent) {
        guard let x = lastX else { return }
        NSCursor.resizeLeftRight.set()
        onDrag?(e.locationInWindow.x, e.locationInWindow.x - x)
        lastX = e.locationInWindow.x
    }
    override func mouseUp(with e: NSEvent) {
        lastX = nil
        NSCursor.pop()
        onEnd?()
        window?.invalidateCursorRects(for: self)
    }
}

/// Une page : carte arrondie avec ombre (contour quand elle a le focus en split view).
final class PaneView: NSView {
    let clip = NSView()
    var focused = false { didSet { if focused != oldValue { updateBorder() } } }
    var rounded = true { didSet { if rounded != oldValue { updateCorners() } } }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.12
        layer?.shadowRadius = 7
        layer?.shadowOffset = CGSize(width: 0, height: -3)
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        clip.layer?.backgroundColor = NSColor.white.cgColor
        clip.layer?.borderColor = NSColor.black.withAlphaComponent(0.16).cgColor
        clip.layer?.borderWidth = 0.5
        addSubview(clip)
        updateCorners()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        clip.frame = bounds
        clip.subviews.first?.frame = clip.bounds
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: rounded ? UI.corner : 0, cornerHeight: rounded ? UI.corner : 0, transform: nil)
    }
    /// Lecteur PDF de Héon au-dessus de la page (nil = la page web).
    func setPDF(_ r: NSView?) {
        for v in clip.subviews where v is PDFReaderView && v !== r { v.removeFromSuperview() }
        // la page web (le même PDF dessiné par WebKit) est masquée sous le lecteur : elle ne garde ni le clavier
        // (⌘C / ⌘A allaient à elle), ni les clics, ni le coût de son affichage
        for v in clip.subviews where v is HeonWebView { v.isHidden = r != nil }
        guard let r, r.superview !== clip else { return }
        r.frame = clip.bounds
        r.autoresizingMask = [.width, .height]
        clip.addSubview(r)
        if let pr = r as? PDFReaderView, let w = r.window, w.firstResponder is HeonWebView || w.firstResponder === w { w.makeFirstResponder(pr.pdf) }
    }
    func setWeb(_ v: NSView) {
        clip.subviews.forEach { $0.removeFromSuperview() }
        v.frame = clip.bounds
        v.autoresizingMask = [.width, .height]
        clip.addSubview(v)
    }
    private var spaceColor = "#B9A9F0"
    private func updateCorners() {
        let p = UI.prefs
        clip.layer?.cornerRadius = rounded ? UI.corner : 0
        layer?.shadowOpacity = rounded ? Float(0.12 * p.shadow) : 0
        layer?.shadowRadius = 7 * CGFloat(0.5 + p.shadow / 2)
        needsLayout = true
    }
    /// Apparence changée (arrondi, ombre, contour) ou couleur de l'espace.
    func restyle(spaceColor: String) {
        self.spaceColor = spaceColor
        updateCorners()
        updateBorder()
    }
    /// Contour de la page sélectionnée : style, couleur et épaisseur choisis dans Réglages › Apparence.
    private func updateBorder() {
        let p = UI.prefs
        let on = focused && p.outline != "none"
        let base: NSColor = p.outlineColor == "space" ? NSColor(hex: spaceColor)
            : (p.outlineColor.hasPrefix("#") ? NSColor(hex: p.outlineColor) : NSColor.labelColor)
        let w = CGFloat(p.outlineWidth)
        switch on ? p.outline : "" {
        case "thick":
            clip.layer?.borderWidth = w + 2
            clip.layer?.borderColor = base.withAlphaComponent(p.outlineColor.isEmpty ? 0.75 : 1).cgColor
        case "glow":
            clip.layer?.borderWidth = w
            clip.layer?.borderColor = base.withAlphaComponent(0.9).cgColor
        case "subtle":
            clip.layer?.borderWidth = w
            clip.layer?.borderColor = base.withAlphaComponent(p.outlineColor.isEmpty ? 0.55 : 0.85).cgColor
        default:
            clip.layer?.borderWidth = 0.5
            clip.layer?.borderColor = NSColor.black.withAlphaComponent(0.16).cgColor
        }
        // lueur : l'ombre de la carte prend la couleur du contour
        if on && p.outline == "glow" {
            layer?.shadowColor = base.cgColor; layer?.shadowOpacity = 0.85; layer?.shadowRadius = 9 + w * 2; layer?.shadowOffset = .zero
        } else {
            layer?.shadowColor = NSColor.black.cgColor; layer?.shadowOffset = CGSize(width: 0, height: -3)
            layer?.shadowOpacity = rounded ? Float(0.12 * p.shadow) : 0; layer?.shadowRadius = 7 * CGFloat(0.5 + p.shadow / 2)
        }
    }
    /// Image d'attente (dernier aperçu) au-dessus d'une page qui se recharge, retirée en fondu une fois la page dessinée.
    private var placeholder: NSView?
    private var placeholderObs: [NSKeyValueObservation] = []
    var placeholderShown: Bool { placeholder != nil }
    func showPlaceholder(_ img: NSImage, until v: WKWebView) {
        hidePlaceholder(animated: false)
        let ph = NSView(frame: clip.bounds)
        ph.wantsLayer = true
        ph.layer?.contents = img
        ph.layer?.contentsGravity = .resizeAspectFill
        ph.layer?.backgroundColor = NSColor.white.cgColor
        ph.autoresizingMask = [.width, .height]
        clip.addSubview(ph)
        placeholder = ph
        let check: (WKWebView) -> Void = { [weak self, weak ph] wv in
            guard wv.estimatedProgress >= 0.7 || !wv.isLoading else { return }
            // petit délai : laisser WebKit peindre la première image
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { if let self, self.placeholder === ph { self.hidePlaceholder(animated: true) } }
        }
        placeholderObs = [v.observe(\.estimatedProgress) { wv, _ in DispatchQueue.main.async { check(wv) } },
                          v.observe(\.isLoading) { wv, _ in DispatchQueue.main.async { check(wv) } }]
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self, weak ph] in if let self, self.placeholder === ph { self.hidePlaceholder(animated: true) } }
    }
    func hidePlaceholder(animated: Bool) {
        placeholderObs = []
        guard let ph = placeholder else { return }
        placeholder = nil
        guard animated, !UI.reduceMotion else { ph.removeFromSuperview(); return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            ph.animator().alphaValue = 0
        }, completionHandler: { ph.removeFromSuperview() })
    }
    /// Changement d'onglet : la page apparaît en fondu.
    func fadeIn(from: Double = 0.4) {
        guard !UI.reduceMotion else { return }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = from
        a.toValue = 1
        a.duration = from == 0 ? 0.16 : 0.2
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        clip.layer?.add(a, forKey: "fade")
    }
}

/// NSHostingView répond aux clics même cachée : la page vide / l'onglet planté, cachés au-dessus de la page,
/// volaient le relâchement du clic (lien jamais suivi, « appui long » → Peek). Cachée = transparente aux clics.
final class HideableHostingView<V: View>: NSHostingView<V> {
    override func hitTest(_ point: NSPoint) -> NSView? { isHidden ? nil : super.hitTest(point) }
}

/// Surcouche SwiftUI qui laisse passer les clics là où elle n'affiche rien.
final class PassthroughHostingView<V: View>: NSHostingView<V> {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = super.hitTest(point)
        return v === self ? nil : v
    }
}

/// Zone qui déplace la fenêtre (rangée du haut de la sidebar, comme une barre de titre).
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with e: NSEvent) {
            if e.clickCount == 2 { window?.performZoom(nil); return }
            window?.performDrag(with: e)
        }
    }
}

/// Lueur de chargement : le bord de la page s'illumine à la couleur de l'espace (idée d'Arc).
final class GlowView: NSView {
    private let shape = CAShapeLayer()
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
        let same = r === runtime
        runtime = r
        self.enabled = enabled
        shape.strokeColor = color.cgColor
        shape.shadowColor = color.cgColor
        if !same { track() }
    }
    private func track() {
        guard let r = runtime else { setLoading(false, 1); return }
        withObservationTracking { setLoading(r.loading, r.progress) } onChange: { [weak self, weak r] in
            DispatchQueue.main.async { if let self, r === self.runtime { self.track() } }
        }
    }
    private func setLoading(_ loading: Bool, _ progress: Double) {
        let target: Float = enabled && loading ? Float(0.3 + 0.5 * (1 - progress)) : 0
        if abs(shape.opacity - target) < 0.03 { return }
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

// MARK: - Accès au contrôleur depuis SwiftUI (référence faible : pas de cycle)
struct WeakController {
    weak var c: BrowserWindowController?
    init(_ c: BrowserWindowController?) { self.c = c }
}
private struct ControllerKey: EnvironmentKey { static let defaultValue = WeakController(nil) }
extension EnvironmentValues {
    var weakController: WeakController {
        get { self[ControllerKey.self] }
        set { self[ControllerKey.self] = newValue }
    }
    var controller: BrowserWindowController? { weakController.c }
}
