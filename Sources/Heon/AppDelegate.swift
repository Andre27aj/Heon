// Héon — l'application : fenêtres, menus et raccourcis, actions, liens venus d'autres apps,
// heon://, veille et archivage des onglets, minuteries.
import AppKit
import SwiftUI
import WebKit
import UniformTypeIdentifiers
import HeonCore

final class AppDelegate: NSObject, NSApplicationDelegate, WebHost, NSMenuDelegate {
    static var shared: AppDelegate!
    var windows: [BrowserWindowController] = []
    weak var focused: BrowserWindowController?
    var store: Store { Store.shared }
    var engine: WebEngine { WebEngine.shared }
    private var timers: [Timer] = []
    private var keyMonitor: Any?
    private var sourceWindows: [NSWindow] = []
    private var memory: DispatchSourceMemoryPressure?
    private var pendingURLs: [URL] = []
    private var launched = false
    var shortcuts = Shortcuts()
    var undoToday: (() -> Void)?

    override init() {
        super.init()
        AppDelegate.shared = self
        // liens envoyés par d'autres apps (navigateur par défaut) et heon://
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURLEvent(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    // MARK: lancement
    func applicationDidFinishLaunching(_ n: Notification) {
        SelfTest.runIfAsked()
        PasswordCheck.weekly()
        Night.shared.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { PDFReader.pruneUnedited() }
        // développement : ouvrir un panneau au lancement (captures de la copie de test)
        if let p = ProcessInfo.processInfo.environment["HEON_SHOW_PANEL"] {
            let kinds: [String: PanelKind] = ["settings": .settings, "addons": .addons, "autofill": .autofill, "library": .library]
            if let k = kinds[p] { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Panels.show(k) } }
            if let ai = ProcessInfo.processInfo.environment["HEON_AI_PROVIDER"] { Store.shared.mutate { $0.settings.aiProvider = ai } }
        }
        I18n.setup(pref: Prefs.lang, dictionaryURL: Paths.resource("en.json"))
        NSApp.setActivationPolicy(.regular)
        engine.host = self
        Passwords.shared.onOffer = { [weak self] id, host, user, update, win in
            let c = self?.controller(for: win) ?? self?.focused
            c?.model.pendingOffer = (id, host, user, update)
            DispatchQueue.main.asyncAfter(deadline: .now() + 40) { if c?.model.pendingOffer?.id == id { c?.model.pendingOffer = nil } }
        }
        Passwords.shared.onSavedGenerated = { [weak self] host, _, win in
            (self?.controller(for: win) ?? self?.focused)?.model.toast = T("Mot de passe fort enregistré pour {0}", host)
            self?.clearToastLater()
        }
        Downloads.shared.onStart = { [weak self] it in
            self?.focused?.model.toast = T("Téléchargement : {0}", it.name)
            self?.focused?.model.downloadPulse += 1
            self?.clearToastLater()
        }
        buildMenu()
        installKeyMonitor()
        Blocker.shared.start()
        Security.shared.refreshIfNeeded()
        if #available(macOS 15.4, *) { Extensions.shared.loadAll() }
        UserModuleHost.shared.start()
        ClaudeDesktop.shared.startIfEnabled()   // coupé par défaut : rien n'écoute
        let w = newWindow(spaceId: store.state.activeSpaceId)
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
        launched = true
        if !store.state.onboarded { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { Welcome.show() } }
        else if !SelfTest.enabled { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { LanguageToolConsent.noticeIfNeeded(w.window) } }
        for u in pendingURLs { open(external: u) }
        pendingURLs = []
        startTimers()
        // au lancement, aucune page ne se charge toute seule : seulement les connexions (DNS + TLS) vers les sites
        // les plus visités, ouvertes d'avance par une page invisible (presque rien en mémoire, rien d'affiché)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [self] in engine.warmFrequentSites(spaceId: main.model.spaceId) }
        LiveFolders.shared.start()
        if ProcessInfo.processInfo.environment["HEON_SELFTEST"] == nil { ScreenTime.shared.start() }
        if ProcessInfo.processInfo.environment["HEON_SELFTEST"] == nil || !(ProcessInfo.processInfo.environment["HEON_BATTERY_FAKE"] ?? "").isEmpty { BatteryMode.shared.start() }
        LiveCalendar.shared.start()
        SyncService.shared.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { Passkeys.askOnceIfNeeded() }
        Updater.shared.start()
        NSApp.servicesProvider = self
        offerRestore(Session.start())
        Rates.refreshIfNeeded()
        // profil autre que Principal : son emoji sur l'icône du Dock
        if let p = Profiles.current { NSApp.dockTile.badgeLabel = p.emoji.isEmpty ? String(p.name.prefix(2)) : p.emoji }
    }
    /// Héon s'était fermé brusquement : proposer de rouvrir les onglets ouverts à ce moment-là (rien ne se charge sans accord).
    func offerRestore(_ ids: [String]) {
        guard !ids.isEmpty, ProcessInfo.processInfo.environment["HEON_SELFTEST"] == nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            self.main.model.show(T("Héon s’est fermé brusquement. Rouvrir les {0} onglets ?", ids.count), action: T("Rouvrir"), seconds: 15) { self.restore(ids) }
        }
    }
    func restore(_ ids: [String]) {
        let c = main
        // le plus récent est affiché, les autres préparés en arrière-plan (et retrouvés dans ⌃Tab)
        for id in ids.dropFirst().reversed() where store.tab(id) != nil {
            engine.view(for: id, hold: true)
            c.recentOrder.removeAll { $0 == id }; c.recentOrder.insert(id, at: 0)
        }
        if let first = ids.first, store.tab(first) != nil { c.select(first) }
    }

    func applicationDidBecomeActive(_ n: Notification) { MainActor.assumeIsolated { FullscreenSpace.appActivated() } }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { newWindow(spaceId: store.state.activeSpaceId).showWindow(nil) }
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ n: Notification) {
        ClaudeDesktop.shared.stop()   // retire le socket
        // les espaces privés disparaissent en quittant
        for sp in store.state.spaces where sp.isPrivate { store.deleteSpace(sp.id) }
        windows.first?.saveFrame()
        Session.markClean()
        ScreenTime.shared.save()
        store.flush()
        SyncService.shared.pushNow()
    }
    func application(_ application: NSApplication, open urls: [URL]) { urls.forEach { launched ? open(external: $0) : pendingURLs.append($0) } }

    @objc func handleURLEvent(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let s = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, let u = URL(string: s) else { return }
        launched ? open(external: u) : pendingURLs.append(u)
    }

    // MARK: fenêtres
    @discardableResult
    func newWindow(spaceId: String, privateWindow: Bool = false) -> BrowserWindowController {
        let c = BrowserWindowController(spaceId: spaceId, privateWindow: privateWindow)
        windows.append(c)
        focused = c
        if windows.count > 1, let w = c.window, let prev = windows.dropLast().last?.window {
            w.setFrame(prev.frame.offsetBy(dx: 28, dy: -28), display: false)
        }
        c.refresh()
        return c
    }
    func windowClosed(_ c: BrowserWindowController) {
        windows.removeAll { $0 === c }
        if focused === c { focused = windows.last }
    }
    func controller(for w: NSWindow?) -> BrowserWindowController? { windows.first { $0.window === w } }
    func controller(forTab id: String?) -> BrowserWindowController? {
        guard let id else { return focused }
        if let v = engine.existing(id), let w = v.window, let c = controller(for: w) { return c }
        return windows.first { $0.model.activeId == id } ?? focused
    }
    var main: BrowserWindowController {
        if let f = focused { return f }
        let c = newWindow(spaceId: store.state.activeSpaceId)
        c.showWindow(nil)
        return c
    }

    // MARK: liens venus d'autres apps (navigateur par défaut) → Little Héon ou un onglet
    func open(external u: URL) {
        if u.scheme == "heon" { handleHeonURL(u); return }
        if u.isFileURL { main.open(u.absoluteString); NSApp.activate(); return }
        guard u.scheme?.hasPrefix("http") == true else { return }
        let host = URLs.hostOf(u.absoluteString)
        if let rule = store.settings.linkRules.first(where: { URLs.hostMatches(host, $0.host) }), store.space(rule.spaceId) != nil {
            openInSpace(u.absoluteString, spaceId: rule.spaceId)
            return
        }
        if store.settings.externalLinks == "tab" { openInSpace(u.absoluteString, spaceId: main.model.spaceId); return }
        Little.open(u)
    }
    func openInSpace(_ url: String, spaceId: String) {
        let c = main
        if c.model.spaceId != spaceId { c.switchSpace(spaceId) }
        let id = store.createTab(url: url, spaceId: spaceId)
        c.select(id)
        c.window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// heon://open?url=…&space=…, heon://search?q=…, heon://little?url=…, heon://space?name=…, heon://new-window, heon://private
    func handleHeonURL(_ u: URL) {
        let q = Dictionary((URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        let spaceId = q["space"].flatMap { n in store.state.spaces.first { $0.name.lowercased() == n.lowercased() || $0.id == n }?.id }
        NSApp.activate()
        switch u.host {
        case "open":
            guard let raw = q["url"], let r = URLs.toUrl(raw, engine: store.settings.searchEngine) else { main.window?.makeKeyAndOrderFront(nil); return }
            openInSpace(r.url, spaceId: spaceId ?? main.model.spaceId)
        case "search":
            if let raw = q["q"] {
                let e = Engines.get(store.settings.searchEngine)
                let url = e.url.replacingOccurrences(of: "%s", with: raw.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? raw)
                openInSpace(url, spaceId: spaceId ?? main.model.spaceId)
            }
        case "little": if let raw = q["url"], let r = URLs.toUrl(raw), let url = URL(string: r.url) { Little.open(url) }
        case "space":
            let name = (q["name"] ?? "").lowercased()
            if let s = spaceId ?? store.state.spaces.first(where: { $0.name.lowercased().hasPrefix(name) })?.id { main.switchSpace(s); main.window?.makeKeyAndOrderFront(nil) }
        case "new-window": newWindow(spaceId: spaceId ?? store.state.activeSpaceId).showWindow(nil)
        case "private": newPrivateWindow()
        default: main.window?.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: WebHost
    /// Derniers onglets ouverts en arrière-plan depuis une page : les ⌘+clics suivants se rangent à la suite,
    /// dans l'ordre des clics (comme Chrome), au lieu de s'empiler à l'envers juste sous la page.
    private var openedChain: (opener: String, last: String)?
    func openTab(url: String, from tabId: String?, background: Bool) {
        let c = controller(forTab: tabId) ?? main
        let sid = tabId.flatMap { store.state.spaceOf($0) } ?? c.model.spaceId
        var after = tabId.flatMap { store.state.locate($0)?.zone == .today ? $0 : nil }
        if background, let tabId, let ch = openedChain, ch.opener == tabId, c.model.activeId == tabId,
           store.state.locate(ch.last)?.zone == .today, store.state.spaceOf(ch.last) == sid { after = ch.last }
        let id = store.createTab(url: url, spaceId: sid, after: after)
        openedChain = background && tabId != nil ? (tabId!, id) : nil
        if background {
            engine.view(for: id, hold: true)
            Sounds.play(.pop)
        } else { c.select(id) }
    }
    func adoptPopup(_ webView: HeonWebView, from tabId: String?, url: String) {
        let c = controller(forTab: tabId) ?? main
        c.select(webView.tabId)
    }
    func openPeek(url: String, from tabId: String?) { Peek.open(url: url, from: controller(forTab: tabId) ?? main) }
    func closeTabFromPage(_ tabId: String) { (controller(forTab: tabId) ?? main).close(tabId) }
    func tabDidUpdate(_ tabId: String) {
        for c in windows where c.model.activeId == tabId { c.window?.title = store.label(tabId) }
    }
    func windowFor(tabId: String?) -> NSWindow? { controller(forTab: tabId)?.window }
    func installExtension(storeId: String) async -> [String: Any] {
        if #available(macOS 15.4, *) { return await Extensions.shared.installFromStore(id: storeId, window: focused?.window) }
        return ["error": T("Les extensions demandent macOS 15.4 ou plus récent.")]
    }

    /// Menu contextuel des pages : entrées de Héon rangées avec celles de WebKit, selon ce qui est sous la souris.
    /// Avant, toutes les entrées de Héon s'empilaient en haut (outils de page même sur un lien, une image ou un champ).
    /// - lien : les façons d'ouvrir le lien regroupées sous « Ouvrir dans un nouvel onglet », la note à la fin ;
    /// - texte sélectionné : le menu de WebKit (Copier, Rechercher…), puis « Ajouter aux notes » ;
    /// - champ de saisie, image : le menu de WebKit seul ;
    /// - fond de page : Précédent / Recharger d'abord, puis les outils de la page et un sous-menu « Ce site ».
    func contextMenu(_ menu: NSMenu, webView: HeonWebView, info: [String: String]) {
        // l'info vient de la page (événement contextmenu) : on n'en parle que si WebKit voit la même chose
        defer { webView.lastContext = [:] }
        let ids = Set(menu.items.compactMap { $0.identifier?.rawValue })
        func has(_ part: String) -> Bool { ids.contains { $0.contains(part) } }
        let onLink = has("OpenLink") || has("CopyLink")
        let onImage = has("CopyImage") || has("OpenImage") || has("DownloadImage")
        let onField = has("Paste") || has("Cut")
        let link = onLink ? (info["link"] ?? "") : ""
        let sel = (info["selection"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        for item in menu.items {
            switch item.identifier?.rawValue {
            case "WKMenuItemIdentifierOpenLinkInNewWindow": item.title = T("Ouvrir dans un nouvel onglet")
            case "WKMenuItemIdentifierOpenImageInNewWindow": item.title = T("Ouvrir l’image dans un nouvel onglet")
            case "WKMenuItemIdentifierOpenMediaInNewWindow": item.title = T("Ouvrir la vidéo dans un nouvel onglet")
            case "WKMenuItemIdentifierDownloadLinkedFile": item.title = T("Télécharger le fichier lié")
            default: break
            }
        }
        // les ajouts de fin vont avant « Inspecter l'élément » (toujours en dernier)
        func insertAtEnd(_ items: [NSMenuItem]) {
            guard !items.isEmpty else { return }
            var at = menu.items.firstIndex { $0.identifier?.rawValue == "WKMenuItemIdentifierInspectElement" } ?? menu.items.count
            if at > 0, !menu.items[at - 1].isSeparatorItem { menu.insertItem(.separator(), at: at); at += 1 }
            for (i, it) in items.enumerated() { menu.insertItem(it, at: at + i) }
            let end = at + items.count
            if end < menu.items.count, !menu.items[end].isSeparatorItem { menu.insertItem(.separator(), at: end) }
        }
        func item(_ title: String, _ fn: @escaping () -> Void) -> NSMenuItem { ClosureMenuItem(title: title, action: fn) }
        let space = store.state.spaceOf(webView.tabId)
        let notesOK = space.flatMap { store.space($0) }.map { !$0.isPrivate } ?? false
        let pageURL = webView.url?.absoluteString ?? "", pageTitle = webView.title ?? ""

        if !link.isEmpty {
            var open: [NSMenuItem] = [
                item(T("Ouvrir en arrière-plan")) { self.openTab(url: link, from: webView.tabId, background: true) },
                item(T("Ouvrir dans Peek")) { self.openPeek(url: link, from: webView.tabId) },
            ]
            let spaces = store.state.spaces.filter { !$0.isPrivate && $0.id != space }
            if !spaces.isEmpty {
                let sub = NSMenu()
                for sp in spaces { sub.addItem(item((sp.emoji.isEmpty ? "" : sp.emoji + " ") + sp.name) { self.openInSpace(link, spaceId: sp.id) }) }
                let it = NSMenuItem(title: T("Ouvrir dans l’espace"), action: nil, keyEquivalent: "")
                it.submenu = sub
                open.append(it)
            }
            if store.settings.splitView { open.append(item(T("Ouvrir en split view")) {
                let id = self.store.createTab(url: link, spaceId: self.store.state.spaceOf(webView.tabId), after: webView.tabId)
                self.split(webView.tabId, id)
            }) }
            // juste sous « Ouvrir dans un nouvel onglet » de WebKit (sinon en tête)
            let anchor = menu.items.firstIndex { $0.identifier?.rawValue == "WKMenuItemIdentifierOpenLinkInNewWindow" }
            var at = anchor.map { $0 + 1 } ?? 0
            for it in open { menu.insertItem(it, at: at); at += 1 }
            if anchor == nil, at < menu.items.count, !menu.items[at].isSeparatorItem { menu.insertItem(.separator(), at: at) }
            if notesOK, let sid = space {
                let entry = (info["text"].flatMap { $0.isEmpty ? nil : $0 + " " } ?? "") + link
                insertAtEnd([item(T("Ajouter le lien aux notes")) { self.addToNotes(entry, spaceId: sid) }])
            }
            return
        }
        if onField || onImage { return }
        if !sel.isEmpty {
            if notesOK, let sid = space {
                let entry = "« \(sel) »\n— \(pageTitle.isEmpty ? pageURL : pageTitle) \(pageURL)"
                insertAtEnd([item(T("Ajouter la sélection aux notes")) { self.addToNotes(entry, spaceId: sid) }])
            }
            return
        }
        // fond de page
        let host = URLs.hostOf(pageURL)
        guard !host.isEmpty else { return }
        var tools = [
            item(T("Mode lecture")) { self.toggleReader() },
            item(T("Traduire la page")) { self.translate() },
            item(T("Capture d’écran…")) { self.screenshot() },
        ]
        if AI.shared.available { tools.append(item(T("Demander à la page (IA)")) { self.askPage(nil) }) }
        if notesOK, let sid = space, pageURL.hasPrefix("http") {
            tools.append(item(T("Ajouter la page aux notes")) { self.addToNotes("\(pageTitle) \(pageURL)", spaceId: sid) })
        }
        let site = NSMenu()
        site.addItem(item(store.addons.dark(for: host) ? T("Désactiver le mode sombre") : T("Mode sombre")) { self.toggleDarkSite() })
        site.addItem(item(T("Booster ce site…")) { self.editBoost(host) })
        if store.addons.on("adblock") {
            site.addItem(item(Blocker.shared.isAllowed(host) ? T("Réactiver le bloqueur") : T("Couper le bloqueur")) { Blocker.shared.toggleSite(host); webView.reload() })
        }
        let siteItem = NSMenuItem(title: T("Ce site ({0})", host), action: nil, keyEquivalent: "")
        siteItem.submenu = site
        insertAtEnd(tools + [.separator(), siteItem])
    }

    // MARK: actions
    @objc func newTab() {
        let c = main
        if c.model.overlay == .command(editURL: false) && !c.model.splitPicker { c.model.overlay = .none; return }
        c.model.splitPicker = false
        c.model.overlay = .command(editURL: false)
    }
    @objc func editURL() {
        guard main.activeTab != nil else { return newTab() }
        main.model.overlay = .command(editURL: true)
    }
    @objc func closeTab() {
        if let k = NSApp.keyWindow, !(k is HeonWindow) { k.performClose(nil); return }
        // la fenêtre au premier plan (pas toujours la principale)
        let c = windows.first { $0.window === NSApp.keyWindow } ?? main
        if c.model.overlay != .none { c.model.overlay = .none; return }
        if c.model.findVisible { c.model.findVisible = false; return }
        if c.model.selection.count > 1 { c.closeMany(Array(c.model.selection)); return }
        if let id = c.activeTab { c.close(id) }
        // aucun onglet affiché : ⌘W ferme la fenêtre (comme Safari et Chrome)
        else { c.window?.performClose(nil) }
    }
    @objc func reopenTab() { if let id = store.reopen() { main.select(id) } }
    @objc func togglePin() {
        guard let id = main.activeTab, let loc = store.state.locate(id) else { return }
        withAnimation(.spring(duration: 0.3)) { store.togglePin(id) }
        main.model.show(loc.zone == .today ? T("Onglet épinglé") : T("Onglet désépinglé"), seconds: 1.6)
        Tips.shown("pin")
    }
    @objc func reload() { main.reload() }
    @objc func hardReload() { main.activeWebView?.reloadFromOrigin() }
    @objc func goBack() { main.activeWebView?.goBack() }
    @objc func openTaskManager() { Panels.show(.taskManager) }
    @objc func goForward() { main.activeWebView?.goForward() }
    @objc func find() { main.model.findVisible = true }
    @objc func copyURL() {
        guard let u = main.activeTab.flatMap({ store.tab($0)?.url }).map(URLs.shareable) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(u, forType: .string)
        main.model.toast = T("Lien copié")
        clearToastLater()
        Sounds.play(.tick)
    }
    @objc func toggleSidebar() {
        let c = main
        store.mutate { $0.settings.sidebarVisible.toggle() }
        c.model.sidebarPeek = false
        for w in windows { w.refresh(animated: true) }
        Tips.shown("sidebar")
    }
    @objc func print() {
        guard let v = main.activeWebView, let w = main.window else { return }
        // PDF ouvert dans le lecteur : le document lui-même ; sinon l'aperçu avant impression de la page
        if let r = PDFReader.readers[v.tabId] {
            MainActor.assumeIsolated { r.pdf.document?.printOperation(for: NSPrintInfo.shared, scalingMode: .pageScaleToFit, autoRotate: true)?.runModal(for: w, delegate: nil, didRun: nil, contextInfo: nil) }
            return
        }
        PrintPreview.show(v, in: w)
    }
    /// ⇧⌘S : enregistrer la page (PDF paginé, PDF continu, image, archive web, HTML, texte).
    @objc func savePage() {
        guard let v = main.activeWebView, let w = main.window else { return }
        // PDF : le fichier lui-même (avec les annotations du lecteur), pas une réimpression de la page
        if let r = PDFReader.readers[v.tabId] { MainActor.assumeIsolated { r.saveCopy() }; return }
        if engine.runtime(v.tabId).isPDF || v.url?.pathExtension.lowercased() == "pdf", let src = v.url {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.pdf]
            let n = src.lastPathComponent.removingPercentEncoding ?? src.lastPathComponent
            panel.nameFieldStringValue = n.lowercased().hasSuffix(".pdf") ? n : "document.pdf"
            panel.directoryURL = Paths.downloads
            let store = v.configuration.websiteDataStore
            panel.beginSheetModal(for: w) { resp in
                guard resp == .OK, let url = panel.url else { return }
                Task { @MainActor in
                    let d = await PDFReader.fetch(src, store: store)
                    let ok = d.map { (try? $0.write(to: url, options: .atomic)) != nil } ?? false
                    self.main.model.toast = ok ? T("Enregistré : {0}", url.lastPathComponent) : T("Enregistrement impossible")
                    self.clearToastLater()
                }
            }
            return
        }
        let formats: [(String, UTType)] = [
            (T("PDF (pages, comme à l’impression)"), .pdf),
            (T("PDF (une seule longue page)"), .pdf),
            (T("Image PNG (page entière)"), .png),
            (T("Archive web (page complète)"), .webArchive),
            (T("Page HTML (source)"), .html),
            (T("Texte"), .plainText),
        ]
        let key = "savePageFormat"
        var idx = min(max(UserDefaults.standard.integer(forKey: key), 0), formats.count - 1)
        var base = (v.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = v.url?.host ?? T("Page") }
        base = String(base.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").prefix(120))

        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.addItems(withTitles: formats.map(\.0))
        popup.selectItem(at: idx)
        let label = NSTextField(labelWithString: T("Format :"))
        let row = NSStackView(views: [label, popup])
        row.edgeInsets = NSEdgeInsets(top: 10, left: 20, bottom: 10, right: 20)
        panel.accessoryView = row
        let applyFormat = {
            let t = formats[idx].1
            panel.allowedContentTypes = [t]
            panel.nameFieldStringValue = base + "." + (t.preferredFilenameExtension ?? "")
        }
        applyFormat()
        let handler = PopupHandler { i in idx = i; applyFormat() }
        popup.target = handler
        popup.action = #selector(PopupHandler.changed(_:))

        panel.beginSheetModal(for: w) { resp in
            _ = handler // garde la cible du menu en vie pendant le panneau
            guard resp == .OK, let url = panel.url else { return }
            UserDefaults.standard.set(idx, forKey: key)
            let saved = { (ok: Bool) in
                DispatchQueue.main.async {
                    self.main.model.toast = ok ? T("Enregistré : {0}", url.lastPathComponent) : T("Enregistrement impossible")
                    self.clearToastLater()
                }
            }
            let write = { (d: Data?) in saved(d.map { (try? $0.write(to: url, options: .atomic)) != nil } ?? false) }
            switch idx {
            case 0:
                let info = NSPrintInfo.shared.copy() as! NSPrintInfo
                info.jobDisposition = .save
                info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
                let op = v.printOperation(with: info)
                op.showsPrintPanel = false
                op.view?.frame = v.bounds
                // le panneau d'enregistrement doit être refermé avant la feuille d'impression
                DispatchQueue.main.async {
                    op.runModal(for: w, delegate: nil, didRun: nil, contextInfo: nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { saved(FileManager.default.fileExists(atPath: url.path)) }
                }
            case 1:
                v.createPDF(configuration: WKPDFConfiguration()) { r in write(try? r.get()) }
            case 2:
                Screenshot.capture(v, rect: nil, full: true) { img in
                    guard let img, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return write(nil) }
                    write(rep.representation(using: .png, properties: [:]))
                }
            case 3:
                v.createWebArchiveData { r in write(try? r.get()) }
            default:
                let js = idx == 4 ? "'<!DOCTYPE html>\\n' + document.documentElement.outerHTML" : "document.body ? document.body.innerText : ''"
                v.evaluateJavaScript(js) { res, _ in write((res as? String)?.data(using: .utf8)) }
            }
        }
    }
    // MARK: fonctions de base d'un navigateur
    /// ⌘G / ⇧⌘G : résultat suivant / précédent de la recherche dans la page.
    /// Après une recherche dans tous les onglets : la barre de recherche s'ouvre sur le mot, dans l'onglet choisi.
    func findInTab(_ q: String) {
        let c = main
        c.model.findText = ""
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            c.model.findVisible = true
            c.model.findText = q
        }
    }
    @objc func findNext() { findStep(backwards: false) }
    @objc func findPrevious() { findStep(backwards: true) }
    func findStep(backwards: Bool) {
        let c = main
        guard let v = c.activeWebView, !c.model.findText.isEmpty else { find(); return }
        c.model.findVisible = true
        let f = WKFindConfiguration()
        f.backwards = backwards
        f.wraps = true
        f.caseSensitive = false
        v.find(c.model.findText, configuration: f) { _ in }
    }
    /// ⌘E : la sélection devient le texte recherché.
    @objc func useSelectionForFind() {
        let c = main
        c.activeWebView?.evaluateJavaScript("String(getSelection() || '').trim().slice(0, 300)") { r, _ in
            guard let s = r as? String, !s.isEmpty else { return }
            c.model.findText = s
            c.model.findVisible = true
        }
    }
    /// ⌘. : arrêter le chargement.
    @objc func stopLoading() { main.activeWebView?.stopLoading() }
    /// Couper / réactiver le son de l'onglet actif.
    @objc func toggleMuteTab() {
        guard let id = main.activeTab else { return }
        let m = !engine.runtime(id).muted
        engine.setMuted(id, m)
        main.model.toast = m ? T("Son coupé") : T("Son réactivé")
        clearToastLater()
    }
    @objc func duplicateTab() {
        guard let id = main.activeTab, let t = store.tab(id) else { return }
        main.open(t.url, background: false, after: id)
    }
    /// ⌥⌘U : code source de la page, dans une fenêtre à part (recherche ⌘F dedans).
    @objc func viewSource() {
        guard let v = main.activeWebView else { return }
        let title = v.url?.absoluteString ?? (v.title ?? "")
        v.evaluateJavaScript("(document.doctype ? new XMLSerializer().serializeToString(document.doctype) + '\\n' : '') + document.documentElement.outerHTML") { r, _ in
            guard let src = r as? String else { return }
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            w.title = T("Source : {0}", title)
            w.isReleasedWhenClosed = false
            let scroll = NSTextView.scrollableTextView()
            let tv = scroll.documentView as! NSTextView
            tv.isEditable = false
            tv.isRichText = false
            tv.usesFindBar = true
            tv.isIncrementalSearchingEnabled = true
            tv.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            tv.textContainerInset = NSSize(width: 8, height: 8)
            tv.string = src
            w.contentView = scroll
            w.center()
            w.makeKeyAndOrderFront(nil)
            self.sourceWindows.append(w)
            self.sourceWindows.removeAll { !$0.isVisible && $0 !== w }
        }
    }
    /// ⇧⌘O : ouvrir un fichier local (PDF, HTML, image, archive web…) dans un onglet.
    @objc func openFile() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = false
        p.allowedContentTypes = [.pdf, .html, .webArchive, .image, .plainText, .svg, .xml, .json, .movie, .audio]
        let c = main
        let done: (NSApplication.ModalResponse) -> Void = { r in
            guard r == .OK else { return }
            for u in p.urls { c.open(u.absoluteString) }
        }
        if let w = c.window { p.beginSheetModal(for: w, completionHandler: done) } else { done(p.runModal()) }
    }
    /// ⇧⌘D : liste de lecture (copie hors ligne enregistrée).
    @objc func addToReadingList() {
        guard let id = main.activeTab, let v = main.activeWebView, v.url?.scheme?.hasPrefix("http") == true else { return }
        ReadingList.shared.add(v, favicon: store.tab(id)?.favicon ?? "")
        main.model.toast = T("Ajouté à la liste de lecture")
        clearToastLater()
        Sounds.play(.tick)
    }
    @objc func openAutofill() { Panels.show(.autofill) }
    @objc func openReadingList() { Panels.show(.library); NotificationCenter.default.post(name: .heonLibraryTab, object: 4) }
    @objc func siteNote() {
        guard let u = main.activeWebView?.url, let h = u.host else { return }
        SiteNotes.show(host: URLs.hostOf(u.absoluteString).nilIfEmpty ?? h)
    }
    @objc func showQRCode() {
        guard let v = main.activeWebView, let u = v.url?.absoluteString, u.hasPrefix("http") else { return }
        QRCode.show(url: u, title: v.title ?? u)
    }
    /// ⇧⌘H : pointer un élément de la page pour le masquer pour de bon sur ce site.
    @objc func hideElement() {
        guard let v = main.activeWebView else { return }
        engine.emit(v, "hide:pick", [String: Any]())
    }
    /// Réafficher ce qui a été masqué sur le site de l'onglet.
    @objc func showHiddenElements() {
        guard let u = main.activeWebView?.url?.absoluteString else { return }
        let h = URLs.hostOf(u)
        let list = HiddenElements.list(h)
        let a = NSAlert()
        if list.isEmpty {
            a.messageText = T("Rien n’est masqué sur {0}", h)
            a.informativeText = T("Présentation › Masquer un élément (⇧⌘H), puis clique sur ce qui gêne.")
            a.runModal(); return
        }
        a.messageText = T("{0} élément(s) masqué(s) sur {1}", list.count, h)
        a.informativeText = list.suffix(12).map { "• " + (($0["label"] as? String)?.nilIfEmpty ?? ($0["selector"] as? String ?? "")) }.joined(separator: "\n")
        a.addButton(withTitle: T("Réafficher le dernier"))
        a.addButton(withTitle: T("Tout réafficher"))
        a.addButton(withTitle: T("Annuler"))
        switch a.runModal() {
        case .alertFirstButtonReturn: HiddenElements.remove(host: h, last: true)
        case .alertSecondButtonReturn: HiddenElements.remove(host: h, last: false)
        default: break
        }
    }
    /// ⌥⌘F : chercher un mot dans le texte des onglets de l'espace actif.
    @objc func searchAllTabs() {
        PageTexts.refreshLive()
        main.model.commandPrefill = "/"
        main.model.overlay = .command(editURL: false)
    }
    /// Le PDF de l'onglet dans le lecteur de Héon (après « Revenir à l'affichage web »).
    @objc func openPDFReader() {
        guard let v = main.activeWebView else { return }
        PDFReader.webOnly.remove(v.tabId)
        if engine.runtime(v.tabId).isPDF || v.url?.pathExtension.lowercased() == "pdf" { PDFReader.prepare(v) }
        else { main.model.toast = T("Cet onglet n’affiche pas un PDF"); clearToastLater(2) }
    }
    /// Aide › Rapports de plantage : les derniers plantages de pages, à copier.
    @objc func showCrashReports() {
        let list = CrashReports.all
        let text = list.isEmpty ? T("Aucun plantage enregistré.") : list.reversed().map(\.text).joined(separator: "\n\n———\n\n")
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 460), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = T("Rapports de plantage")
        w.isReleasedWhenClosed = false
        let scroll = NSTextView.scrollableTextView()
        let tv = scroll.documentView as! NSTextView
        tv.isEditable = false
        tv.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        tv.textContainerInset = NSSize(width: 10, height: 10)
        tv.string = text
        w.contentView = scroll
        w.center()
        w.makeKeyAndOrderFront(nil)
        sourceWindows.append(w)
    }
    /// Son coupé pour toujours sur le site (s'applique aussi aux onglets déjà ouverts).
    @objc func toggleMuteSite() {
        guard let u = main.activeWebView?.url?.absoluteString else { return }
        let h = URLs.hostOf(u)
        guard !h.isEmpty else { return }
        var list = store.addons.mutedSites
        let on = !store.addons.isMuted(h)
        if on { list.append(h) } else { list.removeAll { URLs.hostMatches(h, $0) || URLs.hostMatches($0, h) } }
        store.addons.mutedSites = list
        store.addons.save()
        for id in engine.liveIds {
            guard let tu = engine.existing(id)?.url?.absoluteString, URLs.hostMatches(URLs.hostOf(tu), h) else { continue }
            engine.setMuted(id, on)
        }
        main.model.toast = on ? T("Son toujours coupé sur {0}", h) : T("Son réactivé sur {0}", h)
        clearToastLater()
    }
    private final class PopupHandler: NSObject {
        let onChange: (Int) -> Void
        init(_ f: @escaping (Int) -> Void) { onChange = f }
        @objc func changed(_ p: NSPopUpButton) { onChange(p.indexOfSelectedItem) }
    }
    @objc func zoomIn() { zoom(1) }
    @objc func zoomOut() { zoom(-1) }
    @objc func zoomReset() { zoom(0) }
    /// Zoom mémorisé par site (pas en navigation privée).
    func zoom(_ d: Int) {
        // lecteur PDF ouvert : c'est le PDF qu'on zoome, pas la page web cachée dessous
        if let id = main.activeTab, let r = PDFReader.readers[id] { MainActor.assumeIsolated { r.pdf.step(d) }; return }
        guard let id = main.activeTab, let t = store.tab(id), let v = engine.existing(id) else { return }
        let cur = store.zoomLevel(for: t.url)
        let lvl = d == 0 ? 0 : max(-3, min(4.5, cur + Double(d) * 0.5))
        if !v.privateMode { store.setZoom(lvl, for: t.url) }
        let host = URLs.hostOf(t.url)
        for wv in engine.views.values where URLs.hostOf(wv.url?.absoluteString ?? "") == host && wv.privateMode == v.privateMode { wv.pageZoom = pow(1.2, lvl) }
        v.pageZoom = pow(1.2, lvl)
    }
    @objc func nextTab() { cycleTab(1) }
    @objc func prevTab() { cycleTab(-1) }
    func cycleTab(_ d: Int) {
        let order = store.state.visibleOrder()
        guard !order.isEmpty else { return }
        let i = main.activeTab.flatMap { order.firstIndex(of: $0) } ?? -1
        main.select(order[(i + d + order.count) % order.count])
    }
    func selectTab(_ n: Int) {
        let order = store.state.visibleOrder()
        guard !order.isEmpty else { return }
        main.select(n >= 9 ? order.last! : order[min(n - 1, order.count - 1)])
    }
    @objc func nextSpace() { main.cycleSpace(1) }
    @objc func prevSpace() { main.cycleSpace(-1) }
    func selectSpace(_ n: Int) {
        let list = store.state.spaces.filter { !$0.isPrivate }
        if n - 1 < list.count { main.switchSpace(list[n - 1].id) }
    }
    // pas `main` ici : sans fenêtre ouverte, il en crée une (⌘N en ouvrait alors deux)
    @objc func newWindowAction() { newWindow(spaceId: focused?.model.spaceId ?? store.state.activeSpaceId).showWindow(nil) }
    @objc func newPrivateWindow() {
        let id = store.createSpace(name: T("Navigation privée"), emoji: "🕶️", color: "#2B2D42", isPrivate: true)
        store.updateSpace(id) { $0.look.theme = "dark" }
        let c = newWindow(spaceId: id, privateWindow: true)
        c.showWindow(nil)
        c.model.overlay = .command(editURL: false)
    }
    @objc func newPrivateSpace() {
        let id = store.createSpace(name: T("Privé"), emoji: "🕶️", color: "#2B2D42", isPrivate: true)
        store.updateSpace(id) { $0.look.theme = "dark" }
        main.switchSpace(id)
        main.model.overlay = .command(editURL: false)
    }
    @objc func newSpace() {
        let used = Set(store.state.spaces.map(\.color))
        let color = Palette.colors.first { !used.contains($0.hex) }?.hex ?? Palette.colors[store.state.spaces.count % Palette.colors.count].hex
        let id = store.createSpace(name: T("Nouvel espace"), emoji: "", color: color)
        main.switchSpace(id)
        editSpace(id)
    }
    @objc func newFolder() {
        let sid = main.model.spaceId
        store.mutate { s in if let i = s.spaceIndex(sid) { s.spaces[i].pinned.insert(.folder(Folder(name: T("Nouveau dossier"))), at: 0) } }
    }
    @objc func splitAction() {
        let c = main
        if let id = c.activeTab, let s = store.state.split, s.a == id || s.b == id { store.mutate { $0.split = nil }; return }
        guard store.settings.splitView else { c.model.show(T("Split view désactivé (Réglages)"), seconds: 2); return }
        // comme avant : on choisit l'onglet (ou l'adresse) à ouvrir à côté
        c.model.splitPicker = c.activeTab != nil
        c.model.overlay = .command(editURL: false)
    }
    /// Split view : l'onglet donné à côté de l'onglet actif (ou du suivant).
    func split(with id: String) { splitWith(id) }
    func split(_ a: String, _ b: String) {
        guard store.settings.splitView else { main.select(b); return }
        store.mutate { $0.split = Split(a: a, b: b) }
        main.select(b)
        Tips.shown("split")
    }
    @objc func toggleReader() { if let v = main.activeWebView { Reader.toggle(v) } }
    /// ⌥⌘T : traduit la page sur place avec l'IA réglée dans Héon (la mise en page reste), ou remet l'original.
    /// Sans IA : Google Traduction, comme avant.
    @objc func translate() {
        guard let v = main.activeWebView, let u = v.url?.absoluteString, u.hasPrefix("http") else { return }
        guard AI.shared.available else { translateWithGoogle(); return }
        v.evaluateJavaScript("window.__heonTranslate ? window.__heonTranslate('toggle') : 'none'", in: nil, in: engine.world) { [weak self] r in
            if case .success(let s) = r, s as? String == "none" { self?.translateWithGoogle() }
        }
    }
    func translateWithGoogle() {
        guard let u = main.activeTab.flatMap({ store.tab($0)?.url }), u.hasPrefix("http") else { return }
        let target = I18n.lang == "en" ? "en" : "fr"
        let t = "https://translate.google.com/translate?sl=auto&tl=\(target)&u=" + (u.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? u)
        main.activeWebView?.load(URLRequest(url: URL(string: t)!))
    }
    @objc func toggleDarkSite() {
        guard let u = main.activeTab.flatMap({ store.tab($0)?.url }) else { return }
        let h = URLs.hostOf(u)
        guard !h.isEmpty else { return }
        let now = store.addons.dark(for: h)
        store.addons.darkSites[h] = !now
        engine.addonsChanged()
    }
    @objc func toggleDarkAll() {
        store.addons.darkAll.toggle()
        store.addons.darkSites = [:]
        engine.addonsChanged()
        main.model.toast = store.addons.darkAll ? T("Mode sombre pour tous les sites") : T("Mode sombre désactivé")
        clearToastLater()
    }
    @objc func screenshot() { if let c = focused { Screenshot.start(in: c) } }
    @objc func share() {
        guard let id = main.activeTab, let t = store.tab(id), let u = URL(string: t.url), let v = main.activeWebView else { return }
        let p = NSSharingServicePicker(items: [u])
        p.show(relativeTo: NSRect(x: v.bounds.midX, y: v.bounds.maxY - 4, width: 1, height: 1), of: v, preferredEdge: .minY)
    }
    @objc func devTools() {
        guard let v = main.activeWebView else { return }
        // pas d'API publique pour ouvrir l'inspecteur : on passe par celle de WebKit si elle existe
        if v.responds(to: NSSelectorFromString("_inspector")), let insp = v.value(forKey: "_inspector") as? NSObject, insp.responds(to: NSSelectorFromString("show")) {
            insp.perform(NSSelectorFromString("show"))
        } else { main.model.toast = T("Clic droit › « Inspecter l’élément »"); clearToastLater() }
    }
    @objc func openDownloads() { Panels.show(.downloads) }
    @objc func openSettings() { Panels.show(.settings) }
    @objc func openAddons() { Panels.show(.addons) }
    @objc func openPasswords() { Panels.show(.passwords) }
    @objc func openLibrary() { Panels.show(.library) }
    @objc func openShortcuts() { Panels.show(.shortcuts) }
    @objc func openClearData() { Panels.show(.clearData) }
    @objc func openExtensions() { Panels.show(.extensions) }
    @objc func importArc() { Importers.importArc(window: main.window) }
    @objc func aiFillForm() { AIFill.run(in: main) }
    @objc func openAgent() { MainActor.assumeIsolated { if Labs.agent { Agent.open() } else { Panels.show(.settings) } } }

    /// Ajoute un passage / un lien au carnet de l'espace (et l'ouvre dans la barre latérale).
    func addToNotes(_ text: String, spaceId: String) {
        store.mutate { s in
            guard let i = s.spaceIndex(spaceId) else { return }
            let cur = s.spaces[i].notes.trimmingCharacters(in: .whitespacesAndNewlines)
            s.spaces[i].notes = cur.isEmpty ? text : cur + "\n\n" + text
        }
        for c in windows where c.model.spaceId == spaceId { c.model.notesOpen = true }
        focused?.model.show(T("Ajouté aux notes"), seconds: 1.6)
    }

    // MARK: profils
    func profilesMenu() -> NSMenuItem {
        let item = NSMenuItem(title: T("Profil : {0}", Profiles.currentName), action: nil, keyEquivalent: "")
        let m = NSMenu()
        let list = [HeonProfile(id: "", name: T("Principal"), emoji: "")] + Profiles.all
        for p in list {
            let i = ClosureMenuItem(title: (p.emoji.isEmpty ? "" : p.emoji + "  ") + p.name) { Profiles.switchTo(p.id) }
            i.state = p.id == Profiles.currentId ? .on : .off
            m.addItem(i)
        }
        m.addItem(.separator())
        m.addItem(ClosureMenuItem(title: T("Nouveau profil…")) { [weak self] in self?.newProfile() })
        let others = Profiles.all.filter { $0.id != Profiles.currentId }
        if !others.isEmpty {
            let del = NSMenuItem(title: T("Supprimer un profil"), action: nil, keyEquivalent: "")
            let dm = NSMenu()
            for p in others { dm.addItem(ClosureMenuItem(title: (p.emoji.isEmpty ? "" : p.emoji + "  ") + p.name) { [weak self] in self?.deleteProfile(p) }) }
            del.submenu = dm
            m.addItem(del)
        }
        item.submenu = m
        return item
    }
    func newProfile() {
        let a = NSAlert()
        a.messageText = T("Nouveau profil")
        a.informativeText = T("Un profil est un Héon à part : ses propres onglets, espaces, historique, mots de passe, extensions et connexions aux sites. Héon se relance dans ce profil.")
        let name = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        name.placeholderString = T("Nom (ex. École, Travail)")
        a.accessoryView = name
        a.addButton(withTitle: T("Créer et ouvrir")); a.addButton(withTitle: T("Annuler"))
        a.window.initialFirstResponder = name
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let n = name.stringValue.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        let emojis = ["🎒", "💼", "🎮", "🧪", "🎨", "🏀"]
        let p = Profiles.create(name: n, emoji: emojis[Profiles.all.count % emojis.count])
        Profiles.switchTo(p.id)
    }
    func deleteProfile(_ p: HeonProfile) {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = T("Supprimer le profil « {0} » ?", p.name)
        a.informativeText = T("Ses onglets, son historique, ses mots de passe, ses extensions et ses connexions aux sites seront effacés de ce Mac. C’est définitif.")
        a.addButton(withTitle: T("Supprimer")); a.addButton(withTitle: T("Annuler"))
        guard a.runModal() == .alertFirstButtonReturn else { return }
        Profiles.delete(p.id)
        buildMenu()
    }
    @objc func importBrowser() { Importers.chooseBrowser(window: main.window) }
    @objc func openInMain() { if let l = NSApp.keyWindow as? LittleWindow { l.openInHeon(spaceId: nil) } }
    @objc func showWelcome() { Welcome.show() }
    @objc func checkUpdates() { Updater.shared.check(manual: true) }
    @objc func makeDefaultBrowser() {
        let app = Bundle.main.bundleURL
        NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: "http") { _ in }
        NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: "https") { _ in }
    }

    func editSpace(_ id: String) { Panels.show(.space(id)) }
    func editBoost(_ host: String) { Panels.show(.boost(host)) }
    func deleteSpace(_ id: String) {
        guard let sp = store.space(id) else { return }
        let a = NSAlert()
        a.messageText = T("Supprimer l’espace « {0} » ?", sp.name)
        a.informativeText = T("Ses onglets épinglés et ses onglets du jour seront supprimés.") + (sp.isolated ? " " + T("Les cookies et comptes de son profil séparé aussi.") : "")
        a.addButton(withTitle: T("Supprimer")); a.addButton(withTitle: T("Annuler"))
        a.buttons[0].hasDestructiveAction = true
        guard a.runModal() == .alertFirstButtonReturn else { return }
        for t in store.state.spaceTabIds(id) { engine.forget(t) }
        if sp.isolated { WKWebsiteDataStore.remove(forIdentifier: stableUUID("heon-space-" + id)) { _ in } }
        store.deleteSpace(id)
    }
    func deleteFolder(_ id: String, keepTabs: Bool) {
        guard let sid = store.state.folderSpace(id), let si = store.state.spaceIndex(sid), let f = findFolder(store.state.spaces[si].pinned, id: id) else { return }
        if !keepTabs { for t in tabIds(in: f.children) { if main.activeTab == t { main.select(nil) }; engine.forget(t) } }
        store.mutate { s in
            guard let (node, parent, idx) = TreeOps.remove(&s.spaces[si].pinned, id: id), case .folder(let folder) = node else { return }
            if keepTabs {
                TreeOps.container(&s.spaces[si].pinned, folderId: parent) { arr in arr.insert(contentsOf: folder.children, at: min(idx, arr.count)) }
            } else {
                for t in tabIds(in: folder.children) { s.tabs[t] = nil }
            }
        }
    }
    /// « Effacer » : archive les onglets du jour de l'espace, avec « Annuler ».
    func clearToday(_ spaceId: String) {
        guard let sp = store.space(spaceId), !sp.today.isEmpty else { return }
        let ids = sp.today
        let before = store.state
        let c = main
        if let a = c.activeTab, ids.contains(a) { c.select(nil) }
        withAnimation(.easeOut(duration: 0.25)) {
            for id in ids { engine.forget(id); store.archive(id) }
        }
        c.model.show(T("{0} onglets archivés", ids.count), action: T("Annuler"), seconds: 6) {
            withAnimation(.spring(duration: 0.3)) { Store.shared.mutate { $0 = before } }
        }
        Sounds.play(.whoosh)
    }
    /// Déplace des onglets vers un autre espace (même zone : épinglés ou onglets du jour).
    func moveTabs(_ ids: [String], to spaceId: String) {
        let c = main
        withAnimation(.spring(duration: 0.3)) {
            store.mutate { s in
                for id in ids {
                    guard let loc = s.locate(id), loc.zone != .fav else { continue }
                    s.moveTab(id, to: Target(zone: loc.zone == .today ? .today : .pinned, spaceId: spaceId, index: loc.zone == .today ? 0 : nil))
                }
            }
        }
        if let a = c.activeTab, ids.contains(a) { c.model.activeBySpace[spaceId] = a; c.model.activeBySpace[c.model.spaceId] = nil }
        c.model.selection = []
        if let sp = store.space(spaceId) { c.model.show(T("Déplacé vers {0}", sp.name), seconds: 1.8) }
    }
    func clearToastLater(_ s: Double = 2.2) {
        let c = focused
        let t = c?.model.toast
        DispatchQueue.main.asyncAfter(deadline: .now() + s) { if c?.model.toast == t { c?.model.toast = nil } }
    }
    func clearSiteData(_ host: String) {
        let ds = engine.existing(main.activeTab)?.configuration.websiteDataStore ?? Profiles.dataStore
        ds.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { recs in
            let mine = recs.filter { URLs.hostMatches($0.displayName, host) || URLs.hostMatches(host, $0.displayName) }
            ds.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: mine) {
                // WebKit laisse parfois un ancien cookie du même nom (ex. jeton de vérification Anubis d'une autre version) :
                // le site lit le vieux et refuse tout (403). On supprime donc aussi chaque cookie du site, un par un.
                ds.httpCookieStore.getAllCookies { cookies in
                    let left = cookies.filter { ck in
                        let d = ck.domain.hasPrefix(".") ? String(ck.domain.dropFirst()) : ck.domain
                        return URLs.hostMatches(host, d) || URLs.hostMatches(d, host)
                    }
                    let g = DispatchGroup()
                    for ck in left { g.enter(); ds.httpCookieStore.delete(ck) { g.leave() } }
                    // cookies repris de l'ancienne version : aussi gardés par le stockage de l'app, qui les réécrivait ensuite
                    for ck in HTTPCookieStorage.shared.cookies ?? [] {
                        let d = ck.domain.hasPrefix(".") ? String(ck.domain.dropFirst()) : ck.domain
                        if URLs.hostMatches(host, d) || URLs.hostMatches(d, host) { HTTPCookieStorage.shared.deleteCookie(ck) }
                    }
                    g.notify(queue: .main) {
                        self.main.model.toast = T("Données de {0} effacées", host)
                        self.clearToastLater()
                        self.main.reload()
                    }
                }
            }
        }
    }
    func newLiveFolder(kind: String, spaceId: String) { LiveFolders.shared.create(kind: kind, spaceId: spaceId, window: main.window) }
    func tidyWithAI(_ spaceId: String) { AI.shared.tidy(spaceId: spaceId, in: main) }
    func askPage(_ q: String?) { AI.shared.askPage(q, in: main) }
    func askAI(_ q: String) { AI.shared.ask(q, in: main) }
    func browseAI(_ q: String) { AI.shared.ask(q, in: main, browse: true) }

    // MARK: ⌃Tab
    func switcherStep(_ d: Int) {
        let c = main
        if c.model.overlay != .switcher {
            // seulement les onglets vraiment ouverts depuis le lancement (pas tous ceux des espaces)
            var ids: [String] = []
            for id in [c.activeTab].compactMap({ $0 }) + c.recentOrder where store.tab(id) != nil && !ids.contains(id) { ids.append(id) }
            guard ids.count > 1 else { return }
            if let a = c.activeTab { c.snap(a) }
            c.model.switcherIds = ids
            c.model.switcherIndex = 0
            withAnimation(.easeOut(duration: 0.14)) { c.model.overlay = .switcher }
        }
        let opening = c.model.switcherIndex == 0
        let n = c.model.switcherIds.count
        withAnimation(.snappy(duration: 0.16)) { c.model.switcherIndex = (c.model.switcherIndex + d + n) % n }
        // l'onglet sur lequel on s'arrête (pas ceux qu'on survole en passant) est préparé en arrière-plan :
        // ouvert aussitôt au relâchement, et rendormi tout seul s'il n'est pas choisi
        let target = c.model.switcherIds[c.model.switcherIndex]
        switcherWarm?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, c.model.overlay == .switcher, c.model.switcherIds.indices.contains(c.model.switcherIndex),
                  c.model.switcherIds[c.model.switcherIndex] == target else { return }
            self.engine.warm(target, force: true, closeAfter: 15)
        }
        switcherWarm = w
        // premier cran (l'onglet d'avant, le choix le plus courant) : préparé tout de suite ; ensuite dès qu'on s'arrête
        DispatchQueue.main.asyncAfter(deadline: .now() + (opening ? 0 : 0.15), execute: w)
    }
    func switcherCommit() {
        let c = main
        guard c.model.overlay == .switcher else { return }
        let ids = c.model.switcherIds
        let i = c.model.switcherIndex
        withAnimation(.easeOut(duration: 0.12)) { c.model.overlay = .none }
        if ids.indices.contains(i) { c.select(ids[i]) }
    }
    private var switcherWarm: DispatchWorkItem?
    func switcherCancel() { if main.model.overlay == .switcher { withAnimation(.easeOut(duration: 0.12)) { main.model.overlay = .none } } }

    static func closesOnEscape(_ w: NSWindow) -> Bool {
        guard !(w is HeonWindow), !(w is Peek), !(w is LittleWindow), !w.isSheet, w.attachedSheet == nil,
              w.styleMask.contains(.closable), !w.styleMask.contains(.fullScreen) else { return false }
        // saisie en cours (accents, japonais…) ou champ de recherche non vide : Échap leur revient d'abord
        if let t = w.firstResponder as? NSTextView {
            if t.hasMarkedText() { return false }
            if t.delegate is NSSearchField, !t.string.isEmpty { return false }
        }
        return true
    }
    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] e in
            guard let self else { return e }
            if e.type == .flagsChanged {
                if !e.modifierFlags.contains(.control), self.focused?.model.overlay == .switcher { self.switcherCommit() }
                return e
            }
            let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
            // ⌃Tab / ⌃⇧Tab : sélecteur d'onglets avec aperçus (relâcher ⌃ y va)
            if e.keyCode == 48, mods.contains(.control), !mods.contains(.command), e.window is HeonWindow {
                self.switcherStep(mods.contains(.shift) ? -1 : 1)
                return nil
            }
            if self.focused?.model.overlay == .switcher {
                if e.keyCode == 53 { self.switcherCancel(); return nil }
                if e.keyCode == 36 { self.switcherCommit(); return nil }
            }
            // ⌘1…9 : onglet n ; ⌃1…9 : espace n
            if let ch = e.charactersIgnoringModifiers, let n = Int(ch), (1...9).contains(n), e.window is HeonWindow {
                if mods == .command { self.selectTab(n); return nil }
                if mods == .control { self.selectSpace(n); return nil }
            }
            // ⇧⌘] / ⇧⌘[ : onglet suivant / précédent (comme Safari et Chrome), en plus de ⌥⌘↓ / ⌥⌘↑
            if mods == [.command, .shift], e.window is HeonWindow, e.keyCode == 30 || e.keyCode == 33 {
                self.cycleTab(e.keyCode == 30 ? 1 : -1)
                return nil
            }
            // Échap ferme la barre de commande
            // Échap dans une fenêtre secondaire (Réglages, mots de passe, téléchargements, source…) : elle se ferme.
            // Pas dans la fenêtre de Héon, Peek ou Little Héon (les pages s'en servent), ni avec une feuille ouverte.
            if e.keyCode == 53, mods.isEmpty, Panels.escapeCloses, let w = e.window, Self.closesOnEscape(w) { w.performClose(nil); return nil }
            if e.keyCode == 53, let c = self.focused, e.window === c.window, c.model.overlay != .none { c.model.overlay = .none; return nil }
            if e.keyCode == 53, let c = self.focused, e.window === c.window, c.model.aiPanel != nil || c.model.aiBusy {
                withAnimation(.easeOut(duration: 0.15)) { c.model.aiPanel = nil; c.model.aiBusy = false; c.model.aiRequest = nil; c.model.aiQuestion = nil }
                return nil
            }
            if e.keyCode == 53, let c = self.focused, e.window === c.window, c.model.selection.count > 1 { withAnimation(.easeOut(duration: 0.15)) { c.model.selection = [] }; return nil }
            return e
        }
    }

    // MARK: minuteries : veille, archivage, mémoire
    private func startTimers() {
        timers.append(Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.housekeeping() })
        let m = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        m.setEventHandler { [weak self] in self?.relieveMemory() }
        m.resume()
        memory = m
    }
    var visibleIds: Set<String> {
        var s = Set<String>()
        for c in windows {
            if let a = c.model.activeId { s.insert(a) }
            if let sp = store.state.split, let a = c.model.activeId, sp.a == a || sp.b == a { s.insert(sp.a); s.insert(sp.b) }
        }
        return s
    }
    func housekeeping() {
        let now = nowMs()
        let visible = visibleIds
        let sleepMs = store.settings.sleepAfterMinutes * 60_000
        // veille : vue détruite après X minutes sans affichage (sauf sites « toujours actifs », son, visio)
        if store.settings.sleepAfterMinutes > 0 {
            // les 3 derniers onglets utilisés restent prêts (allers-retours, ⌃Tab) ; la pression mémoire les endort quand même
            var recent = Set<String>()
            for c in windows { recent.formUnion(c.recentOrder.prefix(3)) }
            for id in engine.liveIds where !visible.contains(id) && !recent.contains(id) {
                guard let t = store.tab(id) else { continue }
                let rt = engine.runtime(id)
                if rt.playing || rt.camera || rt.microphone { continue }
                if windows.contains(where: { $0.model.miniTab == id }) { continue }   // dans le mini-lecteur
                // onglet épinglé (ou favori) dont les notifications sont autorisées : il reste ouvert pour pouvoir prévenir
                if store.state.isPinnedLike(id), let o = URL(string: t.url).flatMap({ u in u.scheme.map { "\($0)://\(u.host ?? "")" } }),
                   Permissions.shared.get(o, "notifications") == true { continue }
                if store.rules.isKeepAlive(t.url, extra: store.settings.keepAlive) { continue }
                if now - max(t.lastActive, rt.warmedAt) > sleepMs { engine.destroy(id) }
            }
        }
        // page très gourmande (≥ 1 Go) cachée depuis 15 min : endormie sans attendre le délai de veille, même parmi les
        // 3 derniers onglets (son, visio, mini-lecteur et sites « toujours actifs » gardés comme pour la veille)
        for id in engine.liveIds where !visible.contains(id) {
            guard let t = store.tab(id), now - max(t.lastActive, engine.runtime(id).warmedAt) > 15 * 60_000 else { continue }
            let rt = engine.runtime(id)
            if rt.playing || rt.camera || rt.microphone || windows.contains(where: { $0.model.miniTab == id }) { continue }
            if store.rules.isKeepAlive(t.url, extra: store.settings.keepAlive) || store.rules.isNeverUnload(t.url) { continue }
            if let mb = engine.footprintMB(id), mb >= 1024 {
                Log.w("onglet gourmand endormi : \(URLs.hostOf(t.url)) \(mb) Mo")
                engine.destroy(id)
            }
        }
        // page affichée qui a enflé (≥ 2 Go) : on le signale, avec de quoi la recharger (au plus une fois par heure et par page)
        for c in windows {
            guard let id = c.model.activeId, let mb = engine.footprintMB(id), mb >= 2048,
                  now - (heavyWarned[id] ?? 0) > 3_600_000, !engine.runtime(id).playing else { continue }
            heavyWarned[id] = now
            let go = String(format: "%.1f", Double(mb) / 1024)
            c.model.show(T("Cette page utilise {0} Go de mémoire", go), action: T("Recharger"), seconds: 8) { [weak self] in
                self?.engine.existing(id)?.reload()
            }
        }
        checkBusyPages(now: now)
        // archivage des onglets du jour inactifs
        let h = store.settings.archiveAfterHours
        if h > 0 {
            for sp in store.state.spaces where !sp.isPrivate {
                for id in sp.today where !visible.contains(id) {
                    guard let t = store.tab(id), now - t.lastActive > h * 3_600_000, !engine.runtime(id).playing else { continue }
                    engine.forget(id)
                    store.archive(id)
                }
            }
        }
        Security.shared.refreshIfNeeded()
    }
    /// Dernier avertissement « page gourmande » par onglet (ms).
    private var heavyWarned: [String: Double] = [:]
    /// Processeur des pages cachées : dernière mesure, et depuis quand la page dépasse le seuil (ms).
    private var busyPages: [Int32: (ns: UInt64, at: Double, since: Double?)] = [:]
    private var busyWarned: [String: Double] = [:]
    /// Page cachée qui occupe ≥ 15 % d'un cœur pendant 5 min de suite (requêtes ou calculs en boucle) : on la signale, avec
    /// de quoi l'endormir. Jamais endormie d'office : elle peut contenir un texte ou un quiz en cours. Une fois par heure et par page.
    func checkBusyPages(now: Double, after: Double = 5 * 60_000) {
        let visible = visibleIds
        var byPid: [Int32: [String]] = [:]
        for id in engine.liveIds { if let p = engine.pid(id) { byPid[p, default: []].append(id) } }
        busyPages = busyPages.filter { byPid[$0.key] != nil }
        for (pid, ids) in byPid {
            // processus partagé avec une page affichée, son, visio ou mini-lecteur : activité normale
            let used = ids.contains { id in
                let rt = engine.runtime(id)
                return visible.contains(id) || rt.playing || rt.camera || rt.microphone || windows.contains { $0.model.miniTab == id }
            }
            guard !used, let ns = TaskMonitor.usage(pid)?.ns else { busyPages[pid] = nil; continue }
            guard let last = busyPages[pid], now > last.at, ns >= last.ns else { busyPages[pid] = (ns, now, nil); continue }
            let cpu = Double(ns - last.ns) / 1e6 / (now - last.at) * 100
            let since = cpu >= 15 ? (last.since ?? last.at) : nil
            busyPages[pid] = (ns, now, since)
            guard let since, now - since >= after, let id = ids.first, now - (busyWarned[id] ?? 0) > 3_600_000,
                  let c = focused ?? windows.first else { continue }
            busyWarned[id] = now
            Log.w("page cachée qui tourne en boucle : \(URLs.hostOf(store.tab(id)?.url ?? "")) \(Int(cpu)) %")
            c.model.show(T("« {0} » tourne en arrière-plan et ralentit le Mac", String(store.label(id).prefix(40))), action: T("Endormir"), seconds: 12) { [weak self] in
                guard let self else { return }
                let shown = self.visibleIds
                for t in ids where !shown.contains(t) { self.engine.destroy(t) }
            }
        }
    }
    private func relieveMemory() {
        let visible = visibleIds
        let candidates = engine.liveIds.filter { id in
            guard !visible.contains(id), let t = store.tab(id) else { return false }
            return !engine.runtime(id).playing && !store.rules.isNeverUnload(t.url)
        }.sorted { (store.tab($0)?.lastActive ?? 0) < (store.tab($1)?.lastActive ?? 0) }
        for id in candidates.prefix(max(1, candidates.count / 2)) { engine.destroy(id) }
    }

    // MARK: menu (raccourcis personnalisables : shortcuts.json, mêmes noms de commande qu'avant)
    func buildMenu() {
        shortcuts.load()
        shortcuts.list = []
        let m = NSMenu()
        func section(_ title: String, _ items: () -> [NSMenuItem]) {
            shortcuts.section = title
            let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let sub = NSMenu(title: title)
            items().forEach { sub.addItem($0) }
            it.submenu = sub
            m.addItem(it)
        }
        func item(_ title: String, _ def: String?, _ cmd: String, _ sel: Selector) -> NSMenuItem {
            shortcuts.register(cmd: cmd, label: title.replacingOccurrences(of: "…", with: ""), def: def ?? "")
            let it = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            it.target = self
            if let a = shortcuts.current(cmd, def: def).flatMap(Accel.parse) { Shortcuts.apply(a, to: it) }
            return it
        }
        func plain(_ title: String, _ sel: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            if let target { i.target = target }
            return i
        }
        let sep = { NSMenuItem.separator() }
        func sub(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: nil, keyEquivalent: ""); let s = NSMenu(title: title)
            items.forEach { s.addItem($0) }; i.submenu = s; return i
        }
        // rangé comme Safari / Chrome : chaque commande là où on la cherche dans un « vrai » navigateur
        section("Héon") {[
            plain(T("À propos de Héon"), #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            plain(T("Rechercher les mises à jour…"), #selector(checkUpdates), target: self),
            sep(),
            item(T("Réglages…"), "CmdOrCtrl+,", "settings", #selector(openSettings)),
            item(T("Addons et sécurité…"), "CmdOrCtrl+Shift+A", "addons", #selector(openAddons)),
            profilesMenu(),
            sep(),
            item(T("Effacer les données de navigation…"), "Shift+CmdOrCtrl+Backspace", "clear-data", #selector(openClearData)),
            plain(T("Faire de Héon le navigateur par défaut"), #selector(makeDefaultBrowser), target: self),
            sep(),
            { let i = NSMenuItem(title: T("Services"), action: nil, keyEquivalent: ""); i.submenu = NSMenu(); NSApp.servicesMenu = i.submenu; return i }(),
            sep(),
            plain(T("Masquer Héon"), #selector(NSApplication.hide(_:)), "h"),
            plain(T("Masquer les autres"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            plain(T("Tout afficher"), #selector(NSApplication.unhideAllApplications(_:))),
            sep(),
            plain(T("Quitter Héon"), #selector(NSApplication.terminate(_:)), "q"),
        ]}
        section(T("Fichier")) {[
            item(T("Nouvel onglet"), "CmdOrCtrl+T", "new-tab", #selector(newTab)),
            item(T("Nouvelle fenêtre"), "CmdOrCtrl+N", "new-window", #selector(newWindowAction)),
            item(T("Fenêtre de navigation privée"), "CmdOrCtrl+Shift+N", "new-private-window", #selector(newPrivateWindow)),
            item(T("Nouvel espace"), "Ctrl+CmdOrCtrl+N", "new-space", #selector(newSpace)),
            item(T("Nouvel espace privé"), "CmdOrCtrl+Shift+P", "new-private", #selector(newPrivateSpace)),
            item(T("Nouveau dossier"), "CmdOrCtrl+Alt+N", "new-folder", #selector(newFolder)),
            sep(),
            item(T("Ouvrir une adresse…"), "CmdOrCtrl+L", "location", #selector(editURL)),
            item(T("Ouvrir un fichier…"), "CmdOrCtrl+Shift+O", "open-file", #selector(openFile)),
            item(T("Ouvrir le lien dans la fenêtre principale"), "CmdOrCtrl+O", "open-in-main", #selector(openInMain)),
            { let i = NSMenuItem(title: T("Ouvrir la page dans"), action: nil, keyEquivalent: ""); let s = NSMenu()
              s.delegate = OpenWithMenuDelegate.shared; i.submenu = s; return i }(),
            sep(),
            item(T("Fermer l’onglet"), "CmdOrCtrl+W", "close-tab", #selector(closeTab)),
            plain(T("Fermer la fenêtre"), #selector(NSWindow.performClose(_:)), "w", [.command, .shift]),
            sep(),
            item(T("Enregistrer la page sous…"), "CmdOrCtrl+Shift+S", "save-page", #selector(savePage)),
            item(T("Capture d’écran…"), "Shift+CmdOrCtrl+2", "screenshot", #selector(screenshot)),
            item(T("Partager…"), nil, "share", #selector(share)),
            item(T("QR code de la page"), nil, "qr-code", #selector(showQRCode)),
            sep(),
            sub(T("Importer"), [
                item(T("Depuis Arc…"), nil, "import-arc", #selector(importArc)),
                item(T("Depuis un autre navigateur…"), nil, "import-browser", #selector(importBrowser)),
            ]),
            sep(),
            item(T("Imprimer…"), "CmdOrCtrl+P", "print", #selector(print)),
        ]}
        section(T("Édition")) {[
            plain(T("Annuler"), Selector(("undo:")), "z"),
            plain(T("Rétablir"), Selector(("redo:")), "z", [.command, .shift]),
            sep(),
            plain(T("Couper"), #selector(NSText.cut(_:)), "x"),
            plain(T("Copier"), #selector(NSText.copy(_:)), "c"),
            plain(T("Coller"), #selector(NSText.paste(_:)), "v"),
            plain(T("Coller et adapter le style"), #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift]),
            plain(T("Tout sélectionner"), #selector(NSText.selectAll(_:)), "a"),
            item(T("Copier le lien"), "CmdOrCtrl+Shift+C", "copy-url", #selector(copyURL)),
            sep(),
            sub(T("Rechercher dans la page"), [
                item(T("Rechercher…"), "CmdOrCtrl+F", "find", #selector(find)),
                item(T("Résultat suivant"), "CmdOrCtrl+G", "find-next", #selector(findNext)),
                item(T("Résultat précédent"), "CmdOrCtrl+Shift+G", "find-previous", #selector(findPrevious)),
                item(T("Rechercher la sélection"), "CmdOrCtrl+E", "find-selection", #selector(useSelectionForFind)),
                sep(),
                item(T("Rechercher dans les onglets de l’espace…"), "Alt+CmdOrCtrl+F", "find-all-tabs", #selector(searchAllTabs)),
            ]),
        ] + (MainActor.assumeIsolated { Labs.agent } ? [item(T("Agent IA…"), "Alt+CmdOrCtrl+A", "agent", #selector(openAgent))] : []) + [
            sub(T("Remplissage automatique"), [
                item(T("Mots de passe…"), "Alt+CmdOrCtrl+P", "passwords", #selector(openPasswords)),
                item(T("Adresses et cartes…"), nil, "autofill", #selector(openAutofill)),
                sep(),
                item(T("Remplir le formulaire avec l’IA…"), "Alt+CmdOrCtrl+I", "ai-fill", #selector(aiFillForm)),
            ]),
            sub(T("Orthographe et grammaire"), [
                plain(T("Afficher l’orthographe et la grammaire"), #selector(NSText.showGuessPanel(_:)), ":"),
                plain(T("Vérifier le document maintenant"), #selector(NSText.checkSpelling(_:)), ";"),
                sep(),
                plain(T("Vérifier l’orthographe lors de la frappe"), #selector(NSTextView.toggleContinuousSpellChecking(_:))),
                plain(T("Vérifier la grammaire avec l’orthographe"), #selector(NSTextView.toggleGrammarChecking(_:))),
                plain(T("Corriger l’orthographe automatiquement"), #selector(NSTextView.toggleAutomaticSpellingCorrection(_:))),
            ]),
            sub(T("Parole"), [
                plain(T("Commencer la lecture"), #selector(NSTextView.startSpeaking(_:))),
                plain(T("Arrêter la lecture"), #selector(NSTextView.stopSpeaking(_:))),
            ]),
            sep(),
            plain(T("Emoji et symboles"), #selector(NSApplication.orderFrontCharacterPalette(_:)), " ", [.command, .control]),
        ]}
        section(T("Présentation")) {[
            item(T("Afficher/masquer la sidebar"), "CmdOrCtrl+S", "toggle-sidebar", #selector(toggleSidebar)),
            item(T("Split view"), "Ctrl+Shift+=", "split", #selector(splitAction)),
            sep(),
            item(T("Recharger"), "CmdOrCtrl+R", "reload", #selector(reload)),
            item(T("Recharger sans cache"), "CmdOrCtrl+Shift+R", "hard-reload", #selector(hardReload)),
            item(T("Arrêter le chargement"), "CmdOrCtrl+.", "stop", #selector(stopLoading)),
            sep(),
            item(T("Taille réelle"), "CmdOrCtrl+0", "zoom-reset", #selector(zoomReset)),
            item(T("Zoom avant"), "CmdOrCtrl+=", "zoom-in", #selector(zoomIn)),
            item(T("Zoom arrière"), "CmdOrCtrl+-", "zoom-out", #selector(zoomOut)),
            sep(),
            item(T("Mode lecture"), "Alt+CmdOrCtrl+R", "reader", #selector(toggleReader)),
            item(T("Mode sombre pour ce site"), "Alt+CmdOrCtrl+D", "dark-site", #selector(toggleDarkSite)),
            item(T("Traduire la page"), "Alt+CmdOrCtrl+T", "translate", #selector(translate)),
            item(T("Ouvrir dans le lecteur PDF"), nil, "pdf-reader", #selector(openPDFReader)),
            sep(),
            item(T("Masquer un élément…"), "Shift+CmdOrCtrl+H", "hide-element", #selector(hideElement)),
            item(T("Éléments masqués sur ce site…"), nil, "hidden-elements", #selector(showHiddenElements)),
            sep(),
            sub(T("Développeur"), [
                item(T("Outils de développement"), "Alt+CmdOrCtrl+I", "devtools", #selector(devTools)),
                item(T("Code source de la page"), "Alt+CmdOrCtrl+U", "view-source", #selector(viewSource)),
            ]),
            sep(),
            plain(T("Plein écran"), #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ]}
        section(T("Historique")) {[
            item(T("Précédent"), "CmdOrCtrl+[", "back", #selector(goBack)),
            item(T("Suivant"), "CmdOrCtrl+]", "forward", #selector(goForward)),
            sep(),
            item(T("Rouvrir l’onglet fermé"), "CmdOrCtrl+Shift+T", "reopen", #selector(reopenTab)),
            item(T("Afficher tout l’historique"), "CmdOrCtrl+Y", "archive", #selector(openLibrary)),
            sep(),
            item(T("Liste de lecture"), "Alt+CmdOrCtrl+Y", "reading-list", #selector(openReadingList)),
            item(T("Ajouter à la liste de lecture"), "CmdOrCtrl+Shift+D", "reading-add", #selector(addToReadingList)),
        ]}
        section(T("Onglets")) {[
            item(T("Onglet suivant"), "Alt+CmdOrCtrl+Down", "next-tab", #selector(nextTab)),
            item(T("Onglet précédent"), "Alt+CmdOrCtrl+Up", "prev-tab", #selector(prevTab)),
            sep(),
            item(T("Épingler / désépingler"), "CmdOrCtrl+D", "pin", #selector(togglePin)),
            item(T("Dupliquer l’onglet"), nil, "duplicate-tab", #selector(duplicateTab)),
            item(T("Couper / réactiver le son de l’onglet"), "Ctrl+M", "mute-tab", #selector(toggleMuteTab)),
            sep(),
            item(T("Toujours couper le son de ce site"), nil, "mute-site", #selector(toggleMuteSite)),
            item(T("Note pour ce site"), nil, "site-note", #selector(siteNote)),
            sep(),
            item(T("Espace suivant"), "Alt+CmdOrCtrl+Right", "next-space", #selector(nextSpace)),
            item(T("Espace précédent"), "Alt+CmdOrCtrl+Left", "prev-space", #selector(prevSpace)),
        ]}
        let win = NSMenuItem(title: T("Fenêtre"), action: nil, keyEquivalent: "")
        let wm = NSMenu(title: T("Fenêtre"))
        wm.addItem(plain(T("Réduire"), #selector(NSWindow.performMiniaturize(_:)), "m"))
        wm.addItem(plain(T("Zoom"), #selector(NSWindow.performZoom(_:))))
        wm.addItem(.separator())
        shortcuts.section = T("Fenêtre")
        wm.addItem(item(T("Téléchargements"), "Alt+CmdOrCtrl+L", "downloads", #selector(openDownloads)))
        wm.addItem(item(T("Gestionnaire de tâches"), "Shift+Escape", "task-manager", #selector(openTaskManager)))
        wm.addItem(item(T("Extensions…"), nil, "extensions", #selector(openExtensions)))
        wm.addItem(.separator())
        wm.addItem(plain(T("Tout ramener au premier plan"), #selector(NSApplication.arrangeInFront(_:))))
        win.submenu = wm
        m.addItem(win)
        NSApp.windowsMenu = wm
        let help = NSMenuItem(title: T("Aide"), action: nil, keyEquivalent: "")
        let hm = NSMenu(title: T("Aide"))
        hm.addItem(plain(T("Bienvenue dans Héon"), #selector(showWelcome), target: self))
        shortcuts.section = T("Aide")
        hm.addItem(item(T("Raccourcis clavier…"), nil, "shortcuts", #selector(openShortcuts)))
        hm.addItem(item(T("Rapports de plantage…"), nil, "crash-reports", #selector(showCrashReports)))
        help.submenu = hm
        m.addItem(help)
        NSApp.helpMenu = hm
        NSApp.mainMenu = m
    }

    /// Actions mises en avant quand ⌘T est vide (comme avant).
    var featuredActions: Set<String> {
        var f: Set<String> = ["act-new-space", "act-archive"]
        if main.activeTab != nil && store.settings.splitView { f.insert("act-split") }
        if !store.state.importedArc { f.insert("act-import-arc") }
        return f
    }

    /// Actions de la barre de commande (« > » pour n'afficher qu'elles).
    func commandActions() -> [CmdItem] {
        func a(_ id: String, _ icon: String, _ title: String, _ sc: String = "", _ fn: @escaping () -> Void) -> CmdItem {
            CmdItem(id: "act-" + id, icon: .symbol(icon), title: title, badge: shortcuts.label(id, fallback: sc), run: fn)
        }
        let c = main
        let id = c.activeTab
        let t = store.tab(id)
        let loc = id.flatMap { store.state.locate($0) }
        let splitShown = id.map { i in store.state.split.map { $0.a == i || $0.b == i } ?? false } ?? false
        var list = [
            a("new-space", "plus.square.on.square", T("Nouvel espace"), "⌃⌘N") { self.newSpace() },
            a("split", "rectangle.split.2x1", splitShown ? T("Quitter le split view") : T("Split view"), "⌃⇧=") { self.splitAction() },
            a("archive", "archivebox", T("Archive et historique"), "⌘Y") { self.openLibrary() },
            a("import-arc", "square.and.arrow.down", T("Importer depuis Arc")) { self.importArc() },
            a("new-folder", "folder.badge.plus", T("Nouveau dossier"), "⌥⌘N") { self.newFolder() },
            a("toggle-sidebar", "sidebar.left", T("Afficher/masquer la sidebar"), "⌘S") { self.toggleSidebar() },
            a("edit-space", "square.on.circle", T("Modifier l’espace")) { self.editSpace(c.model.spaceId) },
            a("appearance", "paintpalette", T("Apparence : couleurs et fond d’écran de l’espace")) { self.editSpace(c.model.spaceId) },
            a("settings", "gearshape", T("Réglages"), "⌘,") { self.openSettings() },
            a("dark-site", "moon", T("Mode sombre pour ce site"), "⌥⌘D") { self.toggleDarkSite() },
            a("dark-all", "moon.stars", T("Mode sombre pour tous les sites")) { self.toggleDarkAll() },
            a("screenshot", "camera.viewfinder", T("Capture d’écran"), "⇧⌘2") { self.screenshot() },
            a("shortcuts", "keyboard", T("Raccourcis clavier")) { self.openShortcuts() },
            a("clear-data", "clock.arrow.circlepath", T("Effacer les données de navigation"), "⇧⌘⌫") { self.openClearData() },
            a("addons", "bolt", T("Addons"), "⇧⌘A") { self.openAddons() },
            a("new-private", "eye.slash", T("Nouvel espace privé"), "⇧⌘P") { self.newPrivateSpace() },
            a("passwords", "key", T("Mots de passe"), "⌥⌘P") { self.openPasswords() },
            a("pw-strong", "key.viewfinder", T("Générer un mot de passe fort (copié)")) {
                let p = strongPassword(); NSPasteboard.general.clearContents(); NSPasteboard.general.setString(p, forType: .string)
                c.model.show(T("Mot de passe copié : {0}", p), seconds: 3)
            },
            a("import-browser", "square.and.arrow.down.on.square", T("Importer depuis un autre navigateur (Chrome, Safari…)")) { self.importBrowser() },
            a("downloads", "arrow.down.circle", T("Téléchargements"), "⌥⌘L") { self.openDownloads() },
            a("new-window", "macwindow", T("Nouvelle fenêtre"), "⌘N") { self.newWindowAction() },
            a("new-private-window", "eye.slash.circle", T("Nouvelle fenêtre de navigation privée"), "⇧⌘N") { self.newPrivateWindow() },
            a("extensions", "puzzlepiece.extension", T("Extensions")) { self.openExtensions() },
            a("ext-store", "puzzlepiece.extension", T("Ajouter une extension du Chrome Web Store")) { self.openExtensions() },
            a("link-settings", "link", T("Liens des autres apps (Little Héon, règles)")) { self.openSettings() },
            a("reopen", "arrow.uturn.backward", T("Rouvrir l’onglet fermé"), "⇧⌘T") { self.reopenTab() },
            a("clear-today", "archivebox", T("Effacer les onglets du jour")) { self.clearToday(c.model.spaceId) },
            a("default", "globe", T("Définir comme navigateur par défaut")) { self.makeDefaultBrowser() },
            a("updates", "arrow.triangle.2.circlepath", T("Rechercher les mises à jour")) { self.checkUpdates() },
            a("live-github", "arrow.triangle.pull", T("Nouveau dossier vivant : pull requests GitHub")) { self.newLiveFolder(kind: "github", spaceId: c.model.spaceId) },
            a("live-rss", "dot.radiowaves.up.forward", T("Nouveau dossier vivant : flux RSS")) { self.newLiveFolder(kind: "rss", spaceId: c.model.spaceId) },
            a("live-youtube", "play.rectangle", T("Nouveau dossier vivant : chaîne YouTube")) { self.newLiveFolder(kind: "youtube", spaceId: c.model.spaceId) },
            a("welcome", "hand.wave", T("Bienvenue dans Héon (raccourcis)")) { self.showWelcome() },
        ]
        if let id, let t {
            let web = t.url.hasPrefix("http")
            list += [
                a("copy-url", "link", T("Copier le lien"), "⇧⌘C") { self.copyURL() },
                a("pin", "pin", loc?.zone == .today ? T("Épingler l’onglet") : T("Désépingler l’onglet"), "⌘D") { self.togglePin() },
                a("fav", "star", loc?.zone == .fav ? T("Retirer des favoris") : T("Ajouter aux favoris")) { self.toggleFav(id) },
                a("dup", "plus.square.on.square", T("Dupliquer l’onglet")) { c.open(t.url, background: true, after: id) },
                a("rename", "pencil", T("Renommer l’onglet")) {
                    if let n = AppDelegate.prompt(T("Nom de l’onglet"), value: self.store.label(id)) { self.store.mutate { $0.tabs[id]?.customTitle = n.isEmpty ? nil : n } }
                },
                a("find", "magnifyingglass", T("Rechercher dans la page"), "⌘F") { self.find() },
                a("ai-fill", "wand.and.stars", T("Remplir le formulaire avec l’IA"), "⌥⌘I") { self.aiFillForm() },
                a("save-page", "square.and.arrow.down", T("Enregistrer la page sous…"), "⇧⌘S") { self.savePage() },
                a("print", "printer", T("Imprimer"), "⌘P") { self.print() },
            ]
            if web {
                list += [
                    a("share", "square.and.arrow.up", T("Partager… (AirDrop, Messages, Mail…)")) { self.share() },
                    a("reading-add", "eyeglasses", T("Ajouter à la liste de lecture"), "⇧⌘D") { self.addToReadingList() },
                    a("qr-code", "qrcode", T("QR code de la page")) { self.showQRCode() },
                    a("site-note", "note.text", SiteNotes.has(URLs.hostOf(t.url)) ? T("Voir la note de {0}", URLs.hostOf(t.url)) : T("Note pour {0}", URLs.hostOf(t.url))) { self.siteNote() },
                    a("mute-site", "speaker.slash", store.addons.isMuted(URLs.hostOf(t.url)) ? T("Réactiver le son sur {0}", URLs.hostOf(t.url)) : T("Toujours couper le son de {0}", URLs.hostOf(t.url))) { self.toggleMuteSite() },
                    a("open-with", "safari", T("Ouvrir dans un autre navigateur…")) {
                        guard let page = URL(string: t.url), let app = OpenWith.browsers().first else { return }
                        OpenWith.open(page, in: app)
                    },
                    a("reader", "doc.plaintext", T("Mode lecture"), "⌥⌘R") { self.toggleReader() },
                    a("translate", "character.bubble", T("Traduire la page"), "⌥⌘T") { self.translate() },
                    a("boost", "paintbrush", T("Booster {0} (CSS / JS perso)", URLs.hostOf(t.url))) { self.editBoost(URLs.hostOf(t.url)) },
                a("chrome-ua", "globe", store.addons.wantsChrome(URLs.hostOf(t.url)) ? T("Ne plus se présenter comme Chrome sur {0}", URLs.hostOf(t.url)) : T("Se présenter comme Chrome sur {0} (site « Chrome seulement »)", URLs.hostOf(t.url))) {
                    self.toggleChromeUA(URLs.hostOf(t.url))
                },
                    a("peek", "rectangle.on.rectangle", T("Ouvrir dans Peek")) { self.openPeek(url: t.url, from: id) },
                ]
            }
            list += [
                a("devtools", "hammer", T("Outils de développement"), "⌥⌘I") { self.devTools() },
                a("system-browser", "safari", T("Ouvrir dans le navigateur système")) { if let u = URL(string: t.url) { NSWorkspace.shared.open(u) } },
            ]
        }
        if AI.shared.available {
            list += [
                a("ai-tidy", "sparkles", T("Ranger les onglets du jour (IA)")) { self.tidyWithAI(c.model.spaceId) },
                a("ai-page", "sparkles", T("Demander à la page (IA)")) { self.askPage(nil) },
                a("ai-rename", "sparkles", T("Renommer les onglets du jour (IA)")) { AI.shared.rename(spaceId: c.model.spaceId, in: c) },
            ]
        }
        if !store.settings.splitView && !splitShown { list.removeAll { $0.id == "act-split" } }
        for sp in store.state.spaces where sp.id != c.model.spaceId && !sp.isPrivate {
            list.append(a("space-" + sp.id, "square.on.circle", T("Aller à l’espace {0}", sp.name)) { c.switchSpace(sp.id) })
        }
        return list
    }

    func toggleChromeUA(_ host: String) {
        guard !host.isEmpty else { return }
        var l = store.addons.chromeUA
        let on = !store.addons.wantsChrome(host)
        if on { l.append(host) } else { l.removeAll { URLs.hostMatches(host, $0) } }
        store.addons.chromeUA = l
        store.addons.save()
        main.model.show(on ? T("{0} : Héon se présente comme Chrome", host) : T("{0} : Héon se présente comme Safari", host), seconds: 2.4)
        main.reload()
    }
    func toggleFav(_ id: String) {
        guard let loc = store.state.locate(id) else { return }
        withAnimation(.spring(duration: 0.3)) {
            if loc.zone == .fav { store.mutate { $0.moveTab(id, to: Target(zone: .pinned, spaceId: main.model.spaceId)) } }
            else { store.mutate { $0.moveTab(id, to: Target(zone: .fav)) } }
        }
    }
    /// Onglet de l'archive : retiré de l'archive et rouvert dans les onglets du jour.
    func restoreArchived(_ e: ArchiveEntry) {
        let c = main
        let t = Tab(url: e.url, title: e.title)
        store.mutate { s in
            s.archive.removeAll { $0 == e }
            var tab = t
            tab.favicon = e.favicon
            s.tabs[t.id] = tab
            if let i = s.spaceIndex(c.model.spaceId) { s.spaces[i].today.insert(t.id, at: 0) }
        }
        c.select(t.id)
    }
    /// Split view avec un onglet : l'onglet actuel à gauche, l'autre à droite (et affiché).
    func splitWith(_ other: String) {
        let c = main
        guard store.tab(other) != nil else { return }
        guard store.settings.splitView, let act = c.activeTab, act != other else { c.select(other); return }
        store.mutate { $0.split = Split(a: act, b: other) }
        c.select(other)
    }

    // MARK: petites aides
    static func prompt(_ title: String, value: String, info: String = "", secure: Bool = false) -> String? {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = info
        let f: NSTextField = secure ? NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24)) : NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        f.stringValue = value
        a.accessoryView = f
        a.addButton(withTitle: "OK"); a.addButton(withTitle: T("Annuler"))
        a.window.initialFirstResponder = f
        return a.runModal() == .alertFirstButtonReturn ? f.stringValue.trimmingCharacters(in: .whitespaces) : nil
    }

    // Service macOS « Ouvrir dans Héon » (texte sélectionné dans une autre app)
    @objc func openURLService(_ pb: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        if let s = pb.string(forType: .string), let r = URLs.toUrl(s) { openInSpace(r.url, spaceId: main.model.spaceId) }
    }
}

/// Préférences hors de l'état (langue : lang.json, comme avant).
enum Prefs {
    static var lang: String {
        get { (JSONFile.readAny("lang.json") as? [String: Any])?["lang"] as? String ?? "auto" }
        set { JSONFile.writeAny(["lang": newValue], "lang.json") }
    }
}

final class ClosureMenuItem: NSMenuItem {
    private let fn: () -> Void
    init(title: String, action fn: @escaping () -> Void) {
        self.fn = fn
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { fn() }
}
