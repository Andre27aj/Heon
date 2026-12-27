// Héon — moteur des pages : une WKWebView par onglet (créée à la demande, détruite en veille),
// configuration (profils, scripts, bloqueur), délégués de navigation et d'interface, pont avec les pages.
import AppKit
import WebKit
import Observation
import HeonCore

/// État vivant d'un onglet (pas enregistré) : chargement, son, aperçu…
@Observable
final class TabRuntime {
    var loading = false
    var warmedAt: Double = 0          // préparé en arrière-plan (survol, lancement) : compte comme un usage pour la veille
    var warm = false                  // préparé mais pas encore affiché : refermé tout seul s'il n'est pas ouvert
    var progress: Double = 0
    var canBack = false
    var canForward = false
    var playing = false
    var muted = false
    var crashed = false
    var crash: CrashReport?           // rapport du dernier plantage de cet onglet
    var isPDF = false                 // la page principale est un PDF (lecteur PDF de Héon)
    var secure = true
    var favicon: NSImage?
    var thumbnail: NSImage?
    var themeColor: NSColor?
    var mediaTitle = ""
    var mediaArtist = ""
    var mediaArtwork = ""
    var hasMedia = false
    var findMatches = 0
    var httpWarning: String?   // HTTPS indisponible : adresse en http proposée
    var blockedCount = 0
    var camera = false
    var microphone = false
}

/// Ce que le moteur demande à l'interface (implémenté par BrowserController).
protocol WebHost: AnyObject {
    func openTab(url: String, from tabId: String?, background: Bool)
    func adoptPopup(_ webView: HeonWebView, from tabId: String?, url: String)
    func openPeek(url: String, from tabId: String?)
    func closeTabFromPage(_ tabId: String)
    func tabDidUpdate(_ tabId: String)
    func windowFor(tabId: String?) -> NSWindow?
    func contextMenu(_ menu: NSMenu, webView: HeonWebView, info: [String: String])
    func installExtension(storeId: String) async -> [String: Any]
}

final class HeonWebView: WKWebView {
    /// Page fermée : le son s'arrête tout de suite, même si la vue reste encore un instant en mémoire
    /// ou si la vidéo était passée en image dans l'image (elle aussi fermée) — médias coupés puis page vidée.
    func silence() {
        closeAllMediaPresentations {}
        pauseAllMediaPlayback {}
        setAllMediaPlaybackSuspended(true)
        stopLoading()
        loadHTMLString("", baseURL: nil)
    }

    var tabId: String = ""
    var privateMode = false
    var frames: [WKFrameInfo] = []
    var lastContext: [String: String] = [:]
    weak var host: WebHost?
    /// dernier appui sur une vidéo (ou un calque posé dessus) : un onglet ouvert juste après est presque toujours une pub
    var videoPressAt: Date = .distantPast
    /// onglet ouvert vide par une page (opener = site de la page) : sa première vraie adresse est vérifiée
    var popupFrom: (site: String, at: Date)?
    /// ⌘+clic sur un élément qui n'est pas un lien (le site change la page en JavaScript) : la page qu'il ouvre
    /// dans la seconde part dans un nouvel onglet
    var cmdPress: (at: Date, shift: Bool)?
    /// affiché avant la fin du chargement : lever encore l'attente des médias à l'arrivée de la page (voir release)
    var resumeMediaAtCommit = false
    /// bloqueur coupé pour le site affiché (voir Blocker.sync)
    var blockerOff = false

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        host?.contextMenu(menu, webView: self, info: lastContext)
    }
    override var acceptsFirstResponder: Bool { true }
}

final class WebEngine: NSObject {
    static let shared = WebEngine()
    /// pop-ups de pub refusées depuis le lancement
    var popupsBlocked = 0
    let world = WKContentWorld.world(name: "heon")
    private(set) var views: [String: HeonWebView] = [:]
    private var runtimes: [String: TabRuntime] = [:]
    private var observers: [String: [NSKeyValueObservation]] = [:]
    private var privateStores: [String: WKWebsiteDataStore] = [:]
    private var httpAllowed = Set<String>()   // hôtes sans HTTPS que l'utilisateur a acceptés en http
    private var httpsTried = Set<String>()
    weak var host: WebHost?
    lazy var bridge = Bridge(engine: self)
    private lazy var pageScript = Paths.resourceText("page.js")
    private var mediaTimer: Timer?

    func runtime(_ id: String) -> TabRuntime {
        if let r = runtimes[id] { return r }
        let r = TabRuntime()
        runtimes[id] = r
        return r
    }
    func existing(_ id: String?) -> HeonWebView? { id.flatMap { views[$0] } }

    // ---------- profils ----------
    func dataStore(spaceId: String?) -> WKWebsiteDataStore {
        guard let sp = Store.shared.space(spaceId) else { return Profiles.dataStore }
        if sp.isPrivate {
            if let s = privateStores[sp.id] { return s }
            let s = WKWebsiteDataStore.nonPersistent()
            privateStores[sp.id] = s
            return s
        }
        if sp.isolated { return WKWebsiteDataStore(forIdentifier: stableUUID("heon-space-" + sp.id)) }
        return Profiles.dataStore
    }
    func dropPrivateStore(_ spaceId: String) { privateStores[spaceId] = nil }

    // ---------- configuration d'une page ----------
    func makeConfiguration(spaceId: String?, hold: Bool) -> WKWebViewConfiguration {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = dataStore(spaceId: spaceId)
        c.applicationNameForUserAgent = "Version/\(safariVersion) Safari/605.1.15"
        c.preferences.isElementFullscreenEnabled = true
        c.setURLSchemeHandler(AIScheme.shared, forURLScheme: "heon-ai")   // l'IA dans un onglet
        c.preferences.isFraudulentWebsiteWarningEnabled = Store.shared.addons.on("phishing")
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        c.preferences.setValue(true, forKey: "developerExtrasEnabled")
        // ⌫ hors d'un champ = « page précédente » dans WebKit (Safari l'a retiré) : quittait les jeux comme Tusmo, Wordle…
        if c.preferences.responds(to: Selector(("_setBackspaceKeyNavigationEnabled:"))) { c.preferences.setValue(false, forKey: "backspaceKeyNavigationEnabled") }
        c.defaultWebpagePreferences.preferredContentMode = .desktop
        c.defaultWebpagePreferences.allowsContentJavaScript = true
        c.mediaTypesRequiringUserActionForPlayback = []
        c.allowsAirPlayForMediaPlayback = true
        // image dans l'image : désactivée par défaut dans WKWebView depuis macOS 27 (webkitSupportsPresentationMode → false,
        // requestPictureInPicture → NotSupportedError) ; sans ça, PiP auto, bouton PiP, mini-lecteur et bouton des sites échouent
        if c.preferences.responds(to: Selector(("_setAllowsPictureInPictureMediaPlayback:"))) {
            c.preferences.setValue(true, forKey: "allowsPictureInPictureMediaPlayback")
        }
        c.upgradeKnownHostsToHTTPS = true
        if #available(macOS 15.4, *) { Extensions.shared.attach(to: c) }
        let priv = spaceId.flatMap { Store.shared.space($0) }?.isPrivate ?? false
        installScripts(c.userContentController, hold: hold, privateMode: priv)
        Blocker.shared.apply(to: c.userContentController)
        return c
    }

    func installScripts(_ ucc: WKUserContentController, hold: Bool, privateMode: Bool) {
        ucc.removeAllUserScripts()
        ucc.removeAllScriptMessageHandlers()
        ucc.addScriptMessageHandler(bridge, contentWorld: world, name: "heon")
        ucc.addScriptMessageHandler(bridge, contentWorld: .page, name: "heonPage")
        let cfg = "window.__HEON = \(jsonString(Store.shared.addons.pagePayload())); window.__HEON_TAB = {hold: \(hold)};"
        ucc.addUserScript(WKUserScript(source: cfg, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world))
        if ProcessInfo.processInfo.environment["HEON_NO_PAGEJS"] == nil {   // banc de mesure : coût de page.js
            ucc.addUserScript(WKUserScript(source: pageScript, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world))
            // modules du catalogue qui ont leur propre fichier : injectés seulement s'ils sont actifs (après page.js, qui les enregistre)
            for m in Catalog.all where m.script != nil && Store.shared.addons.state(m.id) == .active {
                if let file = m.script, case let src = Paths.resourceText("modules/" + file), !src.isEmpty {
                    ucc.addUserScript(WKUserScript(source: src, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world))
                }
            }
        }
        // extensions perso : chacune dans son propre monde, sans le pont (jamais en navigation privée)
        MainActor.assumeIsolated { UserModuleHost.shared.install(ucc, privateMode: privateMode) }
        ucc.addUserScript(WKUserScript(source: Self.mediaSessionHook, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        ucc.addUserScript(WKUserScript(source: Self.fullscreenHolder, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        let cam = Store.shared.addons.camera
        if !cam.isEmpty {
            ucc.addUserScript(WKUserScript(source: "window.__HEON_CAMERA = \(jsonString([cam]))[0];" + Self.cameraChoice, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        }
        // notifications des sites (jamais en navigation privée)
        if !privateMode {
            ucc.addUserScript(WKUserScript(source: SiteNotifications.shim(granted: SiteNotifications.grantedOrigins, denied: SiteNotifications.deniedOrigins),
                                           injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        }
    }

    // Plein écran d'une <video> posée dans un lecteur de même taille (sous-titres, boutons par-dessus) : c'est le lecteur
    // entier qui passe en plein écran. Sinon WebKit montre la vidéo seule (plein écran natif) et les sous-titres dessinés
    // par le site disparaissent (ex. certains lecteurs de films). Une vidéo seule sur une page garde le plein écran natif.
    static let fullscreenHolder = """
    (() => { try {
      if (window.__heonFS) return; Object.defineProperty(window, '__heonFS', { value: true });
      const near = (a, b) => Math.abs(a.left - b.left) < 8 && Math.abs(a.top - b.top) < 8 && Math.abs(a.width - b.width) < 16 && Math.abs(a.height - b.height) < 16;
      const holder = (v) => {
        const r = v.getBoundingClientRect(); if (r.width < 200 || r.height < 112) return null;
        let best = null;
        for (let p = v.parentElement; p && p !== document.body && p !== document.documentElement; p = p.parentElement) {
          if (!near(p.getBoundingClientRect(), r)) break;
          if ([...p.children].some((c) => c !== v && !c.contains(v))) best = p;
        }
        return best;
      };
      const E = Element.prototype, rq = E.requestFullscreen, wrq = E.webkitRequestFullscreen;
      const route = (real) => function (...a) {
        const h = this instanceof HTMLVideoElement ? holder(this) : null;
        return (h ? (rq || wrq) : real).apply(h || this, a);
      };
      if (rq) E.requestFullscreen = route(rq);
      if (wrq) E.webkitRequestFullscreen = route(wrq);
      const V = HTMLVideoElement.prototype, enter = V.webkitEnterFullscreen;
      if (enter && rq) {
        const f = function () { const h = holder(this); if (!h) return enter.call(this); rq.call(h).catch(() => enter.call(this)); };
        V.webkitEnterFullscreen = f; V.webkitEnterFullScreen = f;
      }
    } catch (_) {} })();
    """

    // Lecteur de la sidebar : on garde les commandes déclarées par le site (Media Session)
    static let mediaSessionHook = """
    (() => { try {
      const MS = navigator.mediaSession;
      if (!MS || MS.__heon) return;
      const orig = MS.setActionHandler;
      const map = {};
      Object.defineProperty(window, '__heonMS', { value: map });
      Object.defineProperty(MS, '__heon', { value: true });
      MS.setActionHandler = function (action, handler) {
        map[action] = typeof handler === 'function' ? handler : null;
        return orig.call(this, action, handler);
      };
    } catch (_) {} })();
    """

    // ---------- création / destruction ----------
    /// La vue de l'onglet (créée et chargée au besoin).
    @discardableResult
    func view(for id: String, hold: Bool = false, load: Bool = true) -> HeonWebView? {
        if let v = views[id] { return v }
        guard let tab = Store.shared.tab(id) else { return nil }
        let spaceId = Store.shared.state.spaceOf(id) ?? Store.shared.state.activeSpaceId
        let v = HeonWebView(frame: .zero, configuration: makeConfiguration(spaceId: spaceId, hold: hold))
        register(v, id: id, spaceId: spaceId)
        if hold { v.setAllMediaPlaybackSuspended(true) }
        if load, let u = URL(string: tab.url), tab.url != "about:blank" { v.heonLoad(u) }
        return v
    }

    /// Prépare un onglet en arrière-plan (survol, lancement), son coupé jusqu'à l'affichage : le clic l'affiche aussitôt.
    /// Au plus 3 réveils par 5 s (survol rapide de la liste).
    private var warmBudget = (n: 0, t: Date.distantPast)
    /// Pas ouvert dans le délai (`closeAfter`, en secondes) : la page préparée est refermée (l'onglet reste en veille).
    func warm(_ id: String, force: Bool = false, closeAfter: TimeInterval = 30) {
        guard force || !MainActor.assumeIsolated({ BatteryMode.shared.active }), views[id] == nil, let t = Store.shared.tab(id), t.url.hasPrefix("http") else { return }
        if !force {
            if Date().timeIntervalSince(warmBudget.t) > 5 { warmBudget = (0, Date()) }
            warmBudget.n += 1
            if warmBudget.n > 3 { return }
        }
        // marqué « préparé » avant de créer la page : la barre latérale n'affiche jamais de chargement au survol
        let r = runtime(id)
        r.warm = true
        r.warmedAt = nowMs()
        view(for: id, hold: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + closeAfter) { [weak self] in
            guard let self, r.warm, self.views[id] != nil, !AppDelegate.shared.visibleIds.contains(id) else { return }
            self.destroy(id)
            r.warm = false
        }
    }

    /// Au lancement : connexions (DNS + TLS) ouvertes vers les 6 sites les plus visités, par une page invisible
    /// qui ne contient que des <link rel=preconnect> (même profil que l'espace : le réseau est partagé).
    private var preconnector: WKWebView?
    func warmFrequentSites(spaceId: String) {
        var byOrigin: [String: Int] = [:]
        for e in Store.shared.history where e.url.hasPrefix("https://") {
            guard let u = URL(string: e.url), let h = u.host else { continue }
            byOrigin["https://" + h, default: 0] += max(1, e.visits)
        }
        let top = byOrigin.filter { $0.value >= 3 }.sorted { $0.value > $1.value }.prefix(6).map(\.key)
        guard !top.isEmpty, !(Store.shared.space(spaceId)?.isPrivate ?? false) else { return }
        let c = WKWebViewConfiguration()
        c.websiteDataStore = dataStore(spaceId: spaceId)
        let v = WKWebView(frame: .zero, configuration: c)
        let links = top.map { "<link rel=preconnect href='\($0)'>" }.joined()
        v.loadHTMLString("<!doctype html><head>\(links)</head>", baseURL: URL(string: "https://heon.invalid/"))
        preconnector = v
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.preconnector = nil }
    }

    /// Une fenêtre ouverte par la page (window.open, target=_blank) : WebKit fournit la configuration.
    func makePopup(configuration: WKWebViewConfiguration, id: String) -> HeonWebView {
        // ses propres scripts et listes : WebKit partage sinon ceux de la page d'origine, et le bloqueur se règle par onglet
        let sid = Store.shared.state.spaceOf(id)
        configuration.userContentController = WKUserContentController()
        installScripts(configuration.userContentController, hold: false, privateMode: Store.shared.space(sid)?.isPrivate ?? false)
        Blocker.shared.apply(to: configuration.userContentController)
        let v = HeonWebView(frame: .zero, configuration: configuration)
        register(v, id: id, spaceId: sid)
        return v
    }

    /// Une page déjà chargée (Peek, Little Héon) devient un onglet.
    func adopt(_ v: HeonWebView, id: String) {
        v.removeFromSuperview()
        register(v, id: id, spaceId: Store.shared.state.spaceOf(id))
        if let u = v.url?.absoluteString { Store.shared.update(id) { $0.url = u; $0.title = v.title ?? "" } }
    }

    private func register(_ v: HeonWebView, id: String, spaceId: String?) {
        v.tabId = id
        v.host = host
        v.privateMode = Store.shared.space(spaceId)?.isPrivate ?? false
        v.navigationDelegate = self
        v.uiDelegate = self
        v.allowsBackForwardNavigationGestures = true
        v.allowsMagnification = true
        v.isInspectable = true
        v.underPageBackgroundColor = .clear
        let lvl = Store.shared.zoomLevel(for: Store.shared.tab(id)?.url ?? "")
        v.pageZoom = pow(1.2, lvl)
        let isNew = views[id] == nil
        views[id] = v
        if isNew { ExtEvents.opened(id) }
        let r = runtime(id)
        r.crashed = false
        observers[id] = [
            v.observe(\.title, options: .new) { [weak self] wv, _ in self?.titleChanged(wv as! HeonWebView) },
            v.observe(\.url, options: .new) { [weak self] wv, _ in self?.urlChanged(wv as! HeonWebView) },
            v.observe(\.estimatedProgress, options: .new) { wv, _ in r.progress = wv.estimatedProgress },
            v.observe(\.isLoading, options: .new) { wv, _ in r.loading = wv.isLoading },
            v.observe(\.canGoBack, options: .new) { wv, _ in r.canBack = wv.canGoBack },
            v.observe(\.canGoForward, options: .new) { wv, _ in r.canForward = wv.canGoForward },
            v.observe(\.hasOnlySecureContent, options: .new) { wv, _ in r.secure = wv.hasOnlySecureContent || !(wv.url?.scheme == "http") },
            v.observe(\.themeColor, options: .new) { wv, _ in r.themeColor = wv.themeColor },
            v.observe(\.cameraCaptureState, options: .new) { wv, _ in r.camera = wv.cameraCaptureState == .active },
            v.observe(\.microphoneCaptureState, options: .new) { wv, _ in r.microphone = wv.microphoneCaptureState == .active },
            v.observe(\.fullscreenState, options: .new) { wv, _ in
                let st = wv.fullscreenState
                DispatchQueue.main.async { MainActor.assumeIsolated { FullscreenSpace.changed(id, st) } }
            },
        ]
        startMediaTimer()
    }

    /// Détruit la vue (mise en veille, fermeture). L'onglet reste dans l'état.
    func destroy(_ id: String) {
        guard let v = views.removeValue(forKey: id) else { return }
        runtime(id).loading = false   // page détruite en plein chargement : pas de roue figée dans la barre latérale
        ExtEvents.closed(id)
        MainActor.assumeIsolated { FullscreenSpace.changed(id, .notInFullscreen) }
        PDFReader.close(id)
        observers[id] = nil
        v.stopLoading()
        v.silence()
        v.navigationDelegate = nil
        v.uiDelegate = nil
        v.configuration.userContentController.removeAllScriptMessageHandlers()
        v.removeFromSuperview()
        let r = runtime(id)
        r.loading = false; r.playing = false; r.hasMedia = false
    }
    func forget(_ id: String) { destroy(id); runtimes[id] = nil }
    var liveIds: [String] { Array(views.keys) }
    /// Processus WebKit qui affiche la page de cet onglet.
    func pid(_ id: String) -> Int32? {
        guard let v = views[id], v.responds(to: Selector(("_webProcessIdentifier"))),
              let p = (v.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value, p > 0 else { return nil }
        return p
    }
    /// Mémoire réellement occupée par le processus de la page (en Mo), comme le Moniteur d'activité.
    /// Plusieurs onglets d'un même site peuvent partager un processus : ils ont alors le même chiffre.
    func footprintMB(_ id: String) -> Int? { pid(id).flatMap { TaskMonitor.usage($0)?.mb } }

    // ---------- mises à jour de l'état ----------
    private func titleChanged(_ v: HeonWebView) {
        let title = v.title ?? ""
        guard !title.isEmpty else { return }
        Store.shared.update(v.tabId) { $0.title = title }
        if let u = v.url?.absoluteString { Store.shared.retitle(url: u, title: title) }
        host?.tabDidUpdate(v.tabId)
    }
    private func urlChanged(_ v: HeonWebView) {
        guard let u = v.url?.absoluteString, !u.isEmpty, u != "about:blank" else { return }
        Store.shared.update(v.tabId) { $0.url = u }
        host?.tabDidUpdate(v.tabId)
    }

    // ---------- son, lecteur ----------
    private func startMediaTimer() {
        guard mediaTimer == nil else { return }
        mediaTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.pollMedia() }
    }
    private func pollMedia() {
        for (id, v) in views {
            v.requestMediaPlaybackState { st in
                let r = self.runtime(id)
                // « en lecture » pour WebKit ne veut pas dire qu'on entend quelque chose : Gemini (moteur audio du mode vocal)
                // est « en lecture » en silence. On demande aussi à WebKit si du son sort vraiment (_isPlayingAudio).
                let audible = v.responds(to: NSSelectorFromString("_isPlayingAudio")) ? (v.value(forKey: "_isPlayingAudio") as? Bool ?? true) : true
                let playing = st == .playing && audible
                if r.playing != playing {
                    r.playing = playing
                    PlayerInfo.changed()
                }
                if playing, !r.hasMedia { r.hasMedia = true }
                // titre / artiste / pochette (Media Session ou image de la page) tant que ça joue
                if playing { Player.refreshInfo(id) }
            }
        }
    }

    func setMuted(_ id: String, _ muted: Bool) {
        guard let v = views[id] else { return }
        runtime(id).muted = muted
        if v.responds(to: NSSelectorFromString("_setPageMuted:")) {
            v.setValue(muted ? 1 : 0, forKey: "pageMuted") // KVC trouve _setPageMuted:
        } else {
            v.evaluateJavaScript("document.querySelectorAll('video,audio').forEach(m=>m.muted=\(muted))")
        }
    }

    /// Médias d'un onglet ouvert en arrière-plan : en attente jusqu'à son affichage.
    func release(_ id: String) {
        runtime(id).warm = false
        guard let v = views[id] else { return }
        v.setAllMediaPlaybackSuspended(false)
        // si WebKit est en train de changer de processus, l'ordre part à l'ancien et le nouveau reste suspendu : refait dans didCommit
        if v.isLoading { v.resumeMediaAtCommit = true }
        emit(v, "arco-media:hold", false)
        // l'onglet préparé « en attente » est affiché : ses prochains chargements (⌘R, autre page) ne doivent plus
        // bloquer la lecture (sinon les vidéos chargeaient sans fin)
        let ucc = v.configuration.userContentController
        if ucc.userScripts.contains(where: { $0.source.contains("__HEON_TAB = {hold: true}") }) {
            installScripts(ucc, hold: false, privateMode: v.privateMode)
        }
    }

    // ---------- pont vers les pages ----------
    /// Envoie un événement au script de Héon de chaque frame de la page.
    func emit(_ v: HeonWebView, _ name: String, _ data: Any) {
        let js = "window.__heonEmit && window.__heonEmit(\(name.jsLiteral), \(jsonString([data]).dropFirst().dropLast()))"
        let frames = v.frames.isEmpty ? [nil] : v.frames.map { Optional($0) }
        for f in frames { v.evaluateJavaScript(js, in: f, in: world) { _ in } }
    }

    /// Réglages des addons modifiés : à chaud dans les pages ouvertes, et pour les prochains chargements.
    func addonsChanged() {
        Store.shared.addons.save()
        let payload = Store.shared.addons.pagePayload()
        for v in views.values {
            installScripts(v.configuration.userContentController, hold: false, privateMode: v.privateMode)
            Blocker.shared.reapply(v)
            emit(v, "arco-addons:update", payload)
        }
    }

    // ---------- pages internes ----------
    /// Page d'erreur / de sécurité dans l'onglet.
    /// `danger` : site signalé (rouge) ; le premier bouton est l'action principale.
    func showErrorPage(_ v: HeonWebView, title: String, message: String, actions: [(String, String)], url: URL?, icon: String = "🌙", danger: Bool = false) {
        let esc = { (t: String) in t.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: "'", with: "&#39;") }
        let buttons = actions.enumerated().map { i, a in "<a class='b\(i == 0 ? " p" : "")' href='\(esc(a.1))'>\(esc(a.0))</a>" }.joined()
        let html = """
        <!doctype html><meta charset=utf-8><meta name=color-scheme content='light dark'><title>\(esc(title))</title>
        <style>
        body{font:14px -apple-system,system-ui;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:10px;text-align:center;min-height:92vh;margin:0;padding:30px;box-sizing:border-box;color:#333;background:#fafafa}
        @media(prefers-color-scheme:dark){body{background:#1d1c21;color:#ddd}}
        body.d{background:#b3261e;color:#fff}
        .i{font-size:40px}h1{font-size:15px;font-weight:600;margin:0}p{font-size:12.5px;line-height:1.5;opacity:.6;max-width:460px;margin:0}
        .r{display:flex;gap:10px;margin-top:10px}
        .b{padding:7px 14px;border-radius:8px;font-weight:600;font-size:13px;text-decoration:none;color:inherit;box-shadow:inset 0 0 0 1px rgba(127,127,127,.45)}
        .b.p{background:#2b2733;color:#fff;box-shadow:none}
        @media(prefers-color-scheme:dark){.b.p{background:#f2f0f6;color:#1d1c21}}
        body.d p{opacity:.85}body.d .b{box-shadow:inset 0 0 0 1px rgba(255,255,255,.55)}body.d .b.p{background:#fff;color:#b3261e}
        </style>
        <body class='\(danger ? "d" : "")'><div class=i>\(icon)</div><h1>\(esc(title))</h1><p>\(esc(message))</p><div class=r>\(buttons)</div></body>
        """
        v.loadHTMLString(html, baseURL: url)
    }
    /// Sites signalés que l'utilisateur a choisi d'ouvrir quand même (jusqu'à la fermeture de Héon).
    var dangerAllowed = Set<String>()

    /// Dernier onglet ouvert depuis chaque page : un seul clic peut passer par plusieurs chemins (script ⌘+clic,
    /// navigation WebKit, window.open du site) ; seul le premier ouvre un onglet.
    private static var lastOpen: [String: (url: String, at: Date)] = [:]
    /// `url` donné : seul ce même lien compte (deux ⌘+clics rapides sur deux liens différents ouvrent bien deux onglets).
    func justOpened(from tabId: String, url: String? = nil, within: TimeInterval = 0.6) -> Bool {
        guard let l = Self.lastOpen[tabId], Date().timeIntervalSince(l.at) < within else { return false }
        return url == nil || l.url == url
    }
    func markOpened(from tabId: String, url: String = "") { Self.lastOpen[tabId] = (url, Date()) }
    func openFromPage(_ url: String, from tabId: String, background: Bool) {
        guard !justOpened(from: tabId, url: url) else { return }
        markOpened(from: tabId, url: url)
        host?.openTab(url: url, from: tabId, background: background)
    }
}

// MARK: - Navigation
extension WebEngine: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        guard let v = webView as? HeonWebView, let url = action.request.url else { return decisionHandler(.allow, preferences) }
        let scheme = url.scheme?.lowercased() ?? ""
        let mainFrame = action.targetFrame?.isMainFrame ?? true
        // onglet ouvert vide par une page puis envoyé vers une pub (ruse des régies) : refermé aussitôt
        if mainFrame, let from = v.popupFrom, scheme.hasPrefix("http") {
            v.popupFrom = nil
            let h = url.host ?? ""
            if Store.shared.addons.on("popupGuard"), Date().timeIntervalSince(from.at) < 8, PopupGuard.isAd(h) {
                decisionHandler(.cancel, preferences)
                let id = v.tabId
                Log.w("onglet de pub refermé : \(h)")
                popupsBlocked += 1
                DispatchQueue.main.async { [weak self] in self?.host?.closeTabFromPage(id) }
                return
            }
        }

        // liens internes de Héon (pages d'erreur)
        if scheme == "heon-internal" {
            decisionHandler(.cancel, preferences)
            let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if url.host == "http", let t = q.first(where: { $0.name == "u" })?.value, let tu = URL(string: t) {
                httpAllowed.insert(tu.host ?? ""); v.load(URLRequest(url: tu))
            } else if url.host == "back" { if v.canGoBack { v.goBack() } else { host?.closeTabFromPage(v.tabId) } }
            else if url.host == "reload", let t = q.first(where: { $0.name == "u" })?.value, let tu = URL(string: t) { v.load(URLRequest(url: tu)) }
            else if url.host == "proceed", let t = q.first(where: { $0.name == "u" })?.value, let tu = URL(string: t), let h = tu.host {
                dangerAllowed.insert(h); v.load(URLRequest(url: tu))
            }
            return
        }
        if scheme == "heon" { decisionHandler(.cancel, preferences); AppDelegate.shared.handleHeonURL(url); return }
        // retour de la connexion OpenRouter (jamais chargé)
        if OpenRouter.intercept(url, mainFrame: mainFrame, tabId: v.tabId, from: v.url) { decisionHandler(.cancel, preferences); return }

        // autre app (mailto:, zoommtg:, spotify:…) : on demande d'abord
        if !["http", "https", "about", "data", "blob", "file", "javascript", "webkit-extension", "safari-web-extension", "heon-ai"].contains(scheme) {
            decisionHandler(.cancel, preferences)
            if action.navigationType == .linkActivated || action.sourceFrame.isMainFrame { askOpenExternal(url, in: v) }
            return
        }
        if action.shouldPerformDownload || (action.modifierFlags.contains(.option) && action.navigationType == .linkActivated) {
            return decisionHandler(.download, preferences)
        }
        // ⌘+clic / clic molette : nouvel onglet en arrière-plan ; ⇧⌘ : au premier plan ; ⇧ : Peek
        if action.navigationType == .linkActivated, scheme.hasPrefix("http") {
            let m = action.modifierFlags
            if m.contains(.command) || action.buttonNumber == 2 {
                decisionHandler(.cancel, preferences)
                openFromPage(url.absoluteString, from: v.tabId, background: !m.contains(.shift))
                return
            }
            if m.contains(.shift), mainFrame {
                decisionHandler(.cancel, preferences)
                host?.openPeek(url: url.absoluteString, from: v.tabId)
                return
            }
        }
        if mainFrame, scheme.hasPrefix("http"), let p = v.cmdPress {
            v.cmdPress = nil
            let here = v.url.map { $0.absoluteString.components(separatedBy: "#")[0] } ?? ""
            if Date().timeIntervalSince(p.at) < 1, action.navigationType == .other || action.navigationType == .linkActivated,
               url.absoluteString.components(separatedBy: "#")[0] != here {
                decisionHandler(.cancel, preferences)
                openFromPage(url.absoluteString, from: v.tabId, background: !p.shift)
                return
            }
        }
        if mainFrame, scheme.hasPrefix("http") {
            // site « Chrome seulement » choisi par l'utilisateur : Héon s'y présente comme Chrome
            let want = url.host.map { Store.shared.addons.wantsChrome($0) } ?? false ? Self.chromeAgent : ""
            if (v.customUserAgent ?? "") != want {
                v.customUserAgent = want.isEmpty ? nil : want
                decisionHandler(.cancel, preferences); v.load(action.request); return
            }
            // liens nettoyés (utm_*, fbclid…)
            if Store.shared.addons.on("cleanLinks"), let clean = URLs.cleaned(url) {
                decisionHandler(.cancel, preferences); v.load(URLRequest(url: clean)); return
            }
            // HTTPS uniquement
            if scheme == "http", Store.shared.addons.on("httpsOnly"), let h = url.host, !Self.isLocal(h), !httpAllowed.contains(h) {
                var c = URLComponents(url: url, resolvingAgainstBaseURL: false)!
                c.scheme = "https"
                if c.port == 80 { c.port = nil }
                if let su = c.url {
                    httpsTried.insert(h)
                    decisionHandler(.cancel, preferences); v.load(URLRequest(url: su)); return
                }
            }
            // anti-hameçonnage / malware (listes locales, en plus de la protection de WebKit)
            if let h = url.host, Store.shared.addons.on("phishing"), !dangerAllowed.contains(h), Security.shared.isBad(host: h) {
                decisionHandler(.cancel, preferences)
                let u = url.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
                showErrorPage(v, title: T("{0} est signalé comme un site dangereux", h),
                              message: T("Il peut essayer de voler tes mots de passe ou tes données bancaires, ou d’installer un programme malveillant. Héon a bloqué la page."),
                              actions: [(T("Revenir en sécurité"), "heon-internal://back"), (T("Continuer quand même (déconseillé)"), "heon-internal://proceed?u=" + u)],
                              url: nil, icon: "⛔️", danger: true)
                return
            }
            if action.targetFrame != nil { Blocker.shared.sync(v, host: url.host ?? "") }
        }
        decisionHandler(.allow, preferences)
    }

    static let chromeAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/148.0.0.0 Safari/537.36"

    static func isLocal(_ h: String) -> Bool {
        h == "localhost" || h.hasSuffix(".local") || h.hasSuffix(".localhost") || h == "127.0.0.1" || h == "[::1]"
            || h.range(of: "^(\\d{1,3}\\.){3}\\d{1,3}$", options: .regularExpression) != nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if response.isForMainFrame, let v = webView as? HeonWebView {
            let pdf = response.response.mimeType == "application/pdf"
            runtime(v.tabId).isPDF = pdf
            if !pdf { PDFReader.left(v.tabId) }
        }
        if let r = response.response as? HTTPURLResponse,
           let cd = r.value(forHTTPHeaderField: "Content-Disposition"), cd.lowercased().hasPrefix("attachment") {
            return decisionHandler(.download)
        }
        decisionHandler(response.canShowMIMEType ? .allow : .download)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        Downloads.shared.track(download, privateMode: (webView as? HeonWebView)?.privateMode ?? false)
    }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        Downloads.shared.track(download, privateMode: (webView as? HeonWebView)?.privateMode ?? false)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard let v = webView as? HeonWebView else { return }
        let r = runtime(v.tabId)
        r.crashed = false
        r.httpWarning = nil
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard let v = webView as? HeonWebView else { return }
        v.frames = []
        if v.resumeMediaAtCommit {
            v.resumeMediaAtCommit = false
            // aller-retour nécessaire : WebKit se croit déjà « non suspendu » et ignorerait un simple false
            v.setAllMediaPlaybackSuspended(true)
            v.setAllMediaPlaybackSuspended(false)
        }
        runtime(v.tabId).blockedCount = 0
        runtime(v.tabId).findMatches = 0
        // zoom mémorisé par site
        if let u = v.url?.absoluteString { v.pageZoom = pow(1.2, Store.shared.zoomLevel(for: u)) }
        // son coupé pour toujours sur ce site
        if let u = v.url?.absoluteString, Store.shared.addons.isMuted(URLs.hostOf(u)), !runtime(v.tabId).muted { setMuted(v.tabId, true) }
        host?.tabDidUpdate(v.tabId)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let v = webView as? HeonWebView, let url = v.url else { return }
        let id = v.tabId
        PageTexts.capture(v)
        // titre court (IA) : quelques secondes après, pour avoir le titre final de la page
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { MainActor.assumeIsolated { AITitles.noteLoaded(tabId: id) } }
        if runtime(id).isPDF || (url.isFileURL && url.pathExtension.lowercased() == "pdf") { PDFReader.prepare(v) }
        Favicons.shared.fetch(for: v) { [weak self] link, image in
            guard let self else { return }
            if let image { self.runtime(id).favicon = image }
            if let link { Store.shared.update(id) { $0.favicon = link } }
            Store.shared.visit(url: url.absoluteString, title: v.title ?? "", favicon: link ?? "", privateMode: v.privateMode)
            self.host?.tabDidUpdate(id)
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard let v = webView as? HeonWebView else { return }
        let e = error as NSError
        if e.code == NSURLErrorCancelled || e.domain == "WebKitErrorDomain" && e.code == 102 { return } // annulé / téléchargement
        let failing = (e.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? v.url
        // HTTPS forcé mais indisponible : proposer http
        if let f = failing, f.scheme == "https", let h = f.host, httpsTried.contains(h),
           [NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate, NSURLErrorCannotConnectToHost,
            NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid, NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost].contains(e.code) {
            var c = URLComponents(url: f, resolvingAgainstBaseURL: false)!
            c.scheme = "http"
            let http = c.url!.absoluteString
            showErrorPage(v, title: T("{0} ne propose pas de connexion sécurisée", h),
                          message: T("Héon a essayé la version chiffrée (HTTPS) sans succès. En HTTP, ce que tu envoies ou lis sur ce site peut être vu ou modifié sur le réseau."),
                          actions: [(T("Retour"), "heon-internal://back"), (T("Continuer en HTTP (non chiffré)"), "heon-internal://http?u=" + (http.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))],
                          url: nil, icon: "🔓")
            return
        }
        if e.code == NSURLErrorNotConnectedToInternet || e.code == NSURLErrorCannotFindHost || e.code == NSURLErrorTimedOut || e.code == NSURLErrorDNSLookupFailed {
            let u = failing?.absoluteString ?? ""
            showErrorPage(v, title: e.code == NSURLErrorNotConnectedToInternet ? T("Pas de connexion Internet") : T("Site introuvable"),
                          message: e.localizedDescription,
                          actions: [(T("Réessayer"), "heon-internal://reload?u=" + (u.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))], url: nil,
                          icon: e.code == NSURLErrorNotConnectedToInternet ? "📡" : "🌐")
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard let v = webView as? HeonWebView else { return }
        runtime(v.tabId).crashed = true
        runtime(v.tabId).crash = CrashReports.record(url: v.url, privateMode: v.privateMode)
        host?.tabDidUpdate(v.tabId)
    }

    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let m = challenge.protectionSpace.authenticationMethod
        guard m == NSURLAuthenticationMethodHTTPBasic || m == NSURLAuthenticationMethodHTTPDigest else { return completionHandler(.performDefaultHandling, nil) }
        let a = NSAlert()
        a.messageText = T("Connexion à {0}", challenge.protectionSpace.host)
        a.informativeText = challenge.protectionSpace.realm ?? ""
        let user = NSTextField(frame: NSRect(x: 0, y: 30, width: 260, height: 24))
        user.placeholderString = T("Nom d’utilisateur")
        let pass = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        pass.placeholderString = T("Mot de passe")
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 56))
        box.addSubview(user); box.addSubview(pass)
        a.accessoryView = box
        a.addButton(withTitle: T("Se connecter")); a.addButton(withTitle: T("Annuler"))
        if a.runModal() == .alertFirstButtonReturn {
            completionHandler(.useCredential, URLCredential(user: user.stringValue, password: pass.stringValue, persistence: .forSession))
        } else { completionHandler(.cancelAuthenticationChallenge, nil) }
    }

    private func askOpenExternal(_ url: URL, in v: HeonWebView) {
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return }
        let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
        let a = NSAlert()
        a.messageText = T("Ouvrir « {0} » ?", name)
        a.informativeText = T("{0} veut ouvrir une autre application.", v.url?.host ?? T("Ce site"))
        a.addButton(withTitle: T("Ouvrir")); a.addButton(withTitle: T("Annuler"))
        if let w = v.window {
            a.beginSheetModal(for: w) { r in if r == .alertFirstButtonReturn { NSWorkspace.shared.open(url) } }
        } else if a.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
    }
}

// MARK: - Interface (fenêtres, alertes, permissions)
extension WebEngine {
    /// Caméra choisie dans les réglages. WebKit donne aux sites la première caméra de sa liste (souvent une caméra
    /// virtuelle, OBS…) quand ils ne précisent rien. Si le site n'a pas demandé de caméra précise et qu'il a reçu
    /// une autre caméra que celle choisie, on la remplace par la bonne (repérée par son nom : les identifiants
    /// changent d'un site à l'autre). Le choix du site (deviceId) est toujours respecté.
    static let cameraChoice = #"""
    (() => {
      const want = window.__HEON_CAMERA;
      const P = window.MediaDevices && MediaDevices.prototype;
      if (!want || !P || !P.getUserMedia || P.__heonCam) return;
      Object.defineProperty(P, '__heonCam', { value: true });
      const orig = P.getUserMedia, list = P.enumerateDevices;
      const same = (a, b) => String(a || '').normalize('NFC').trim().toLowerCase() === String(b || '').normalize('NFC').trim().toLowerCase();
      // la caméra choisie en tête de liste : pour les sites qui prennent la première caméra trouvée
      if (list) P.enumerateDevices = async function () {
        const all = await list.call(this);
        const i = all.findIndex(x => x.kind === 'videoinput' && same(x.label, want));
        if (i <= 0) return all;
        const v = all.slice(); const [d] = v.splice(i, 1); v.splice(all.findIndex(x => x.kind === 'videoinput'), 0, d); return v;
      };
      P.getUserMedia = async function (c) {
        const md = this;
        const s = await orig.call(md, c);
        try {
          if (!c || !c.video || (typeof c.video === 'object' && c.video.deviceId)) return s;
          const t = s.getVideoTracks()[0];
          if (!t || same(t.label, want)) return s;
          const all = list ? await list.call(md) : [];
          const d = all.find(x => x.kind === 'videoinput' && same(x.label, want));
          if (!d) return s;
          const v = Object.assign({}, typeof c.video === 'object' ? c.video : {}, { deviceId: { exact: d.deviceId } });
          // WebKit ne garde qu'une caméra à la fois par page : on libère d'abord l'autre
          const olds = s.getVideoTracks();
          for (const o of olds) { s.removeTrack(o); o.stop(); }
          let s2;
          try { s2 = await orig.call(md, { video: v }); }
          catch (e) { s2 = await orig.call(md, { video: c.video }); }
          for (const nt of s2.getVideoTracks()) s.addTrack(nt);
        } catch (e) {}
        return s;
      };
    })();
    """#
}

extension WebEngine: WKUIDelegate {
    // Verrouillage du pointeur (jeux à la souris : viser, tourner la caméra). WebKit le refuse si l'app ne répond pas
    // à ces demandes (méthodes non publiques de WKUIDelegate) : les jeux qui attendent le verrou au premier clic
    // ne réagissaient plus aux clics (ex. Small Magic sur patch.gg). WebKit ne l'accorde qu'après un geste de
    // l'utilisateur, et Échap le rend toujours. Surtout pas l'ancienne méthode `_webViewRequestPointerLock:` : WebKit
    // la préfère quand elle existe, attend alors une réponse à part, et finit par refuser.
    @objc(_webViewDidRequestPointerLock:completionHandler:)
    func webViewDidRequestPointerLock(_ webView: WKWebView, completionHandler: @escaping (Bool) -> Void) {
        completionHandler(true)
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let opener = webView as? HeonWebView else { return nil }
        let url = action.request.url?.absoluteString ?? ""
        // ⌘ encore enfoncé : aussi quand le site ouvre lui-même la page en JavaScript (YouTube…), où WebKit ne
        // transmet pas la touche
        let m = action.modifierFlags.union(NSEvent.modifierFlags.intersection([.command, .shift]))
        // un même clic ne crée qu'un onglet (le script ⌘+clic de Héon et le window.open du site arrivaient tous les deux)
        // (même clic = quelques millisecondes ; deux ⌘+clics rapides sur deux liens donnent bien deux onglets)
        if justOpened(from: opener.tabId, within: 0.3) { return nil }
        // ⌘+clic sur un lien target=_blank : simple onglet en arrière-plan (sans lien avec l'ouvreur)
        if !url.isEmpty, url != "about:blank", m.contains(.command) {
            openFromPage(url, from: opener.tabId, background: !m.contains(.shift))
            return nil
        }
        // pop-ups de pub (lecteurs vidéo, régies) : jamais ouvertes
        let openerTop = URLs.hostOf(opener.url?.absoluteString ?? "")
        let src = action.sourceFrame
        if Store.shared.addons.on("popupGuard"), !openerTop.isEmpty,
           PopupGuard.shouldBlock(target: url == "about:blank" ? "" : url, openerTop: openerTop, frameHost: src.securityOrigin.host,
                                  frameIsMain: src.isMainFrame, pressOnVideo: Date().timeIntervalSince(opener.videoPressAt) < 1.5) {
            popupBlocked(url, from: opener)
            return nil
        }
        markOpened(from: opener.tabId, url: url)
        let id = Store.shared.createTab(url: url.isEmpty ? "about:blank" : url, spaceId: Store.shared.state.spaceOf(opener.tabId), after: opener.tabId)
        let v = makePopup(configuration: configuration, id: id)
        if url.isEmpty || url == "about:blank" { v.popupFrom = (openerTop, Date()) }
        host?.adoptPopup(v, from: opener.tabId, url: url)
        return v
    }
    /// Pop-up refusée : un message discret, avec de quoi l'ouvrir quand même.
    func popupBlocked(_ url: String, from opener: HeonWebView) {
        Log.w("pop-up bloquée : \(url.isEmpty ? "(vide)" : url)")
        popupsBlocked += 1
        guard let c = AppDelegate.shared.controller(forTab: opener.tabId) else { return }
        let h = URLs.hostOf(url)
        if url.hasPrefix("http") {
            c.model.show(T("Pop-up de pub bloquée ({0})", h), action: T("Ouvrir"), seconds: 4) { [weak self] in self?.openFromPage(url, from: opener.tabId, background: false) }
        } else { c.model.show(T("Pop-up de pub bloquée")) }
    }

    func webViewDidClose(_ webView: WKWebView) {
        guard let v = webView as? HeonWebView else { return }
        host?.closeTabFromPage(v.tabId)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = NSAlert()
        a.messageText = frame.securityOrigin.host
        a.informativeText = message
        a.addButton(withTitle: "OK")
        sheet(a, webView) { _ in completionHandler() }
    }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = NSAlert()
        a.messageText = frame.securityOrigin.host
        a.informativeText = message
        a.addButton(withTitle: "OK"); a.addButton(withTitle: T("Annuler"))
        sheet(a, webView) { completionHandler($0 == .alertFirstButtonReturn) }
    }
    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        let a = NSAlert()
        a.messageText = frame.securityOrigin.host
        a.informativeText = prompt
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        f.stringValue = defaultText ?? ""
        a.accessoryView = f
        a.addButton(withTitle: "OK"); a.addButton(withTitle: T("Annuler"))
        sheet(a, webView) { completionHandler($0 == .alertFirstButtonReturn ? f.stringValue : nil) }
    }
    private func sheet(_ a: NSAlert, _ wv: WKWebView, _ done: @escaping (NSApplication.ModalResponse) -> Void) {
        if let w = wv.window { a.beginSheetModal(for: w, completionHandler: done) } else { done(a.runModal()) }
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = parameters.allowsMultipleSelection
        p.canChooseDirectories = parameters.allowsDirectories
        p.canChooseFiles = true
        if let w = webView.window { p.beginSheetModal(for: w) { completionHandler($0 == .OK ? p.urls : nil) } }
        else { completionHandler(p.runModal() == .OK ? p.urls : nil) }
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        let kind: String = type == .camera ? "camera" : type == .microphone ? "microphone" : "camera+microphone"
        Permissions.shared.ask(origin: origin, kind: kind, window: webView.window) { decisionHandler($0 ? .grant : .deny) }
    }

}

// MARK: - Pont avec le script des pages (Resources/page.js)
final class Bridge: NSObject, WKScriptMessageHandlerWithReply {
    static let debug = ProcessInfo.processInfo.environment["HEON_DEBUG"] != nil
    /// Services joignables par « net:fetch », et l'addon qui doit être activé pour chacun.
    /// Requêtes des addons réellement envoyées, par addon (vérifié par l'auto-test « langtool »).
    static var sent: [String: Int] = [:]
    /// Services que les addons peuvent appeler via le pont, et les addons qui y ont droit
    /// (sponsor.ajay.app sert à SponsorBlock et aux titres de DeArrow).
    static let netHosts: [String: [String]] = [
        "sponsor.ajay.app": ["ytAddons", "deArrow"], "dearrow-thumb.ajay.app": ["deArrow"],
        "returnyoutubedislikeapi.com": ["ytDislikes"], "api.languagetool.org": ["languageTool"],
    ]
    unowned let engine: WebEngine
    init(engine: WebEngine) { self.engine = engine }

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        guard let v = message.webView as? HeonWebView, let body = message.body as? [String: Any], let ch = body["ch"] as? String else {
            return replyHandler(nil, nil)
        }
        let args = body["args"] as? [Any] ?? []
        // le canal « heonPage » est joignable par les scripts du site lui-même : seulement les notifications
        // (sinon un site aurait pu lire les adresses enregistrées, demander des mots de passe…)
        if message.world == WKContentWorld.page {
            guard ch.hasPrefix("notify:") else { return replyHandler(nil, nil) }
            return SiteNotifications.shared.handle(ch, args: args, view: v, origin: message.frameInfo.securityOrigin, reply: replyHandler)
        }
        if Bridge.debug { Log.w("pont : \(ch) depuis \(message.frameInfo.securityOrigin.host)") }
        let frame = message.frameInfo
        let origin = frame.securityOrigin
        let originString = origin.port > 0 && !((origin.protocol == "https" && origin.port == 443) || (origin.protocol == "http" && origin.port == 80))
            ? "\(origin.protocol)://\(origin.host):\(origin.port)" : "\(origin.protocol)://\(origin.host)"
        switch ch {
        case "frame":
            if !v.frames.contains(where: { $0 == frame }) { v.frames.append(frame) }
            replyHandler(nil, nil)
        case "alias:new":
            // adresse privée @duck.com : jamais en navigation privée, seulement depuis une page https
            guard !v.privateMode, DuckAlias.shared.connected, origin.protocol == "https" else { return replyHandler(nil, nil) }
            let site = URLs.hostOf(v.url?.absoluteString ?? "")
            Task { @MainActor in
                do { replyHandler(["address": try await DuckAlias.shared.newAlias(for: site)], nil) }
                catch {
                    replyHandler(nil, nil)
                    AppDelegate.shared.controller(forTab: v.tabId)?.model.show(T("Adresse privée impossible : {0}", error.localizedDescription), seconds: 4)
                }
            }
        case "screentime:snooze":
            if frame.isMainFrame, let h = args.first as? String { ScreenTime.shared.snooze(h) }
            replyHandler(nil, nil)
        case "screentime:close":
            if frame.isMainFrame { AppDelegate.shared.closeTabFromPage(v.tabId) }
            replyHandler(nil, nil)
        case "popup:video-press":
            v.videoPressAt = Date()
            replyHandler(nil, nil)
        case "ctx":
            v.lastContext = (args.first as? [String: String]) ?? [:]
            replyHandler(nil, nil)
        case "arco-addons:speed":
            if let h = args.first as? String, let s = args.dropFirst().first as? Double {
                Store.shared.addons.speeds[h] = s == 1 ? nil : s
                Store.shared.addons.save()
            }
            replyHandler(nil, nil)
        case "link:cmd-press":
            if frame.isMainFrame { v.cmdPress = (Date(), (args.first as? Bool) ?? false) }
            replyHandler(nil, nil)
        case "link:open-tab":
            if let href = args.first as? String, href.hasPrefix("http") {
                engine.openFromPage(href, from: v.tabId, background: !((args.dropFirst().first as? Bool) ?? false))
            }
            replyHandler(nil, nil)
        case "peek:request":
            // appui long seulement : le bouton de la souris doit encore être enfoncé (sinon c'était un simple clic)
            if let href = args.first as? String, href.hasPrefix("http"), NSEvent.pressedMouseButtons & 1 != 0 { engine.host?.openPeek(url: href, from: v.tabId) }
            replyHandler(nil, nil)
        case "main-world":
            if let code = args.first as? String { v.evaluateJavaScript(code, in: frame, in: .page) { _ in } }
            replyHandler(nil, nil)
        case "ai:explain":
            // expliquer / traduire la sélection : la réponse arrive en morceaux dans la bulle de la page
            guard AI.shared.available, let d = args.first as? [String: Any], let id = d["id"] as? String,
                  let text = d["text"] as? String, !text.isEmpty else { return replyHandler(false, nil) }
            replyHandler(true, nil)
            let mode = d["mode"] as? String ?? "explain"
            let fr = I18n.lang != "en"
            let system = mode == "translate"
                ? "Translate the user's text. If it is in French, translate it into English; otherwise translate it into \(fr ? "French" : "English"). Reply with the translation only."
                : "Explain the selected text to the user simply, in \(fr ? "French" : "English"), in 2 to 5 short sentences (a definition if it is a single word or a term). Use the surrounding context to pick the right meaning. No preamble."
            let user = mode == "translate" ? text : "Page: \(d["title"] as? String ?? "")\nContext: \(d["context"] as? String ?? "")\n\nSelected text: \(text)"
            func push(_ delta: String, done: Bool, err: String? = nil) {
                let args = [id, delta, done, err as Any].map { $0 is NSNull ? "null" : (try? JSONSerialization.data(withJSONObject: [$0], options: .fragmentsAllowed)).flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "null" }
                v.evaluateJavaScript("window.__heonExplain && window.__heonExplain(\(args.joined(separator: ",")))", in: frame, in: engine.world) { _ in }
            }
            Task { @MainActor in
                do {
                    try await AI.shared.stream(system: system, messages: [(role: "user", content: user)]) { push($0, done: false) }
                    push("", done: true)
                } catch { push("", done: true, err: error.localizedDescription) }
            }
        case "ai:link-summary":
            // aperçu d'un lien (⇧ au survol) : Héon lit la page (sans cookies) et l'IA la résume dans une carte
            guard AI.shared.available, let d = args.first as? [String: Any], let id = d["id"] as? String,
                  let href = d["href"] as? String, href.hasPrefix("http") else { return replyHandler(false, nil) }
            replyHandler(true, nil)
            let world = engine.world
            LinkPreview.summarize(href) { delta, done, err in
                let a = [id, delta, done, err as Any].map { $0 is NSNull ? "null" : (try? JSONSerialization.data(withJSONObject: [$0], options: .fragmentsAllowed)).flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "null" }
                v.evaluateJavaScript("window.__heonLinkSum && window.__heonLinkSum(\(a.joined(separator: ",")))", in: frame, in: world) { _ in }
            }
        case "ai:translate":
            // traduction de la page : un lot de textes → le même lot traduit (dans le même ordre)
            guard AI.shared.available, let d = args.first as? [String: Any], let texts = d["texts"] as? [String], !texts.isEmpty,
                  texts.count <= 200 else { return replyHandler(nil, nil) }
            let to = d["to"] as? String == "en" ? "en" : "fr"
            Task { @MainActor in replyHandler(await PageTranslate.translate(texts, to: to), nil) }
        case "translate:fallback":
            AppDelegate.shared.main.model.show(T("L’IA n’a pas pu traduire cette page."), action: T("Google Traduction"), seconds: 6) { AppDelegate.shared.translateWithGoogle() }
            replyHandler(nil, nil)
        case "pw:manage":
            AppDelegate.shared.openPasswords()
            replyHandler(nil, nil)
        case "pw:query":
            guard !v.privateMode else { return replyHandler([], nil) }
            replyHandler(Passwords.shared.accounts(for: originString), nil)
        case "pw:fill":
            guard let id = args.first as? String else { return replyHandler(nil, nil) }
            Passwords.shared.fill(id: id, origin: originString) { replyHandler($0, nil) }
        case "pw:captured":
            if !v.privateMode, let d = args.first as? [String: Any] {
                Passwords.shared.captured(origin: originString, username: d["username"] as? String ?? "", password: d["password"] as? String ?? "",
                                          generated: d["generated"] as? Bool ?? false, window: v.window)
            }
            replyHandler(nil, nil)
        case "pw:generate":
            replyHandler(strongPassword(), nil)
        // requêtes des addons (SponsorBlock, DeArrow, Return YouTube Dislike, LanguageTool) : faites par Héon, pour
        // échapper aux règles CSP / CORS des sites. Seulement ces services, seulement si l'addon est activé.
        case "net:fetch":
            guard let s = args.first as? String, let u = URL(string: s), u.scheme == "https", let h = u.host,
                  let addon = Bridge.netHosts[h]?.first(where: { Store.shared.addons.on($0) }) else { return replyHandler(nil, nil) }
            let opt = args.dropFirst().first as? [String: Any] ?? [:]
            let post = (opt["method"] as? String) == "POST"
            // le texte tapé n'est jamais envoyé depuis une fenêtre privée ; seul LanguageTool accepte un POST
            if addon == "languageTool" && (v.privateMode || !post) { return replyHandler(nil, nil) }
            if post && addon != "languageTool" { return replyHandler(nil, nil) }
            Bridge.sent[addon, default: 0] += 1 // compteur des requêtes réellement envoyées (auto-test)
            var r = URLRequest(url: u, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 10)
            r.httpShouldHandleCookies = false
            r.setValue("Heon", forHTTPHeaderField: "User-Agent")
            if post {
                r.httpMethod = "POST"
                r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                r.httpBody = (opt["body"] as? String ?? "").data(using: .utf8)
            }
            let asData = (opt["as"] as? String) == "dataurl"
            URLSession.shared.dataTask(with: r) { d, resp, _ in
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                let type = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? "image/webp"
                var out: [String: Any] = ["status": code]
                if let d, code == 200 {
                    if asData { if d.count < 2_000_000 { out["body"] = "data:\(type);base64," + d.base64EncodedString() } }
                    else { out["body"] = String(data: d, encoding: .utf8) ?? "" }
                }
                DispatchQueue.main.async { replyHandler(out, nil) }
            }.resume()
        // remplissage auto des adresses et cartes (jamais en navigation privée ; cartes en HTTPS seulement)
        case "af:query":
            guard !v.privateMode, let kind = args.first as? String else { return replyHandler([], nil) }
            replyHandler(Autofill.shared.query(kind: kind, secure: Passwords.allowed(originString)), nil)
        case "af:fill":
            guard !v.privateMode, let kind = args.first as? String, let id = args.dropFirst().first as? String else { return replyHandler(nil, nil) }
            Autofill.shared.fill(kind: kind, id: id, secure: Passwords.allowed(originString), host: origin.host) { replyHandler($0, nil) }
        case "hide:add":
            // masquer un élément : seulement depuis la page principale, pour son propre site
            if frame.isMainFrame, args.count >= 2, let h = args[0] as? String, let sel = args[1] as? String,
               h == URLs.hostOf(v.url?.absoluteString ?? "") || "www." + h == (v.url?.host ?? "") {
                HiddenElements.add(host: h, selector: sel, label: args.count > 2 ? (args[2] as? String ?? "") : "", privateMode: v.privateMode)
            }
            replyHandler(nil, nil)
        case "af:captured":
            if !v.privateMode, let d = args.first as? [String: Any] {
                Autofill.shared.captured(d, secure: Passwords.allowed(originString), window: v.window)
            }
            replyHandler(nil, nil)
        case "ext:install-from-store-page":
            guard frame.isMainFrame, origin.host == "chromewebstore.google.com", let id = args.first as? String else { return replyHandler(["error": "refusé"], nil) }
            Task { @MainActor in
                let r = await self.engine.host?.installExtension(storeId: id) ?? ["error": "indisponible"]
                replyHandler(r, nil)
            }
        default:
            replyHandler(nil, nil)
        }
    }
}

/// Plein écran d'une page (vidéo YouTube, lecteur…) : WebKit l'ouvre dans son propre bureau (Space).
/// La fenêtre de Héon reste à sa place (la masquer coinçait la sortie : il fallait deux Échap) ;
/// en revenant sur Héon (⌘Tab, Dock) pendant le plein écran, c'est la vidéo qui repasse devant.
@MainActor
enum FullscreenSpace {
    private static var active: Set<String> = []
    static func changed(_ id: String, _ state: WKWebView.FullscreenState) {
        switch state {
        case .inFullscreen: active.insert(id)
        case .notInFullscreen:
            guard active.remove(id) != nil else { return }
            // ce qui a changé pendant le plein écran (onglet, titre…) est remis en place
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { AppDelegate.shared.windows.forEach { $0.refresh() } }
        default: break
        }
    }
    /// Héon redevient l'app active : une vidéo en plein écran ? macOS va sur son bureau, pas sur la fenêtre de Héon.
    static func appActivated() {
        for id in active {
            guard let v = WebEngine.shared.existing(id), v.fullscreenState == .inFullscreen, let w = v.window else { continue }
            w.makeKeyAndOrderFront(nil)
            return
        }
    }
}
