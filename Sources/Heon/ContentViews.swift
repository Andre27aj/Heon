// Héon — au-dessus des pages : barre d'adresse, centre de contrôle du site, recherche dans la page,
// page vide, onglet planté, lecteur, messages.
import AppKit
import SwiftUI
import WebKit
import HeonCore

// MARK: - Son du site : volume au-delà de 100 %, voix plus claire, basses (page.js module 18)
struct SiteSound: View {
    let host: String
    @State private var gain = 1.0
    @State private var voice = false
    @State private var bass = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(T("Volume"), systemImage: gain > 1.01 ? "speaker.wave.3.fill" : "speaker.wave.2")
                Slider(value: $gain, in: 0.25...4, step: 0.25) { _ in commit() }
                Text("\(Int(gain * 100)) %").monospacedDigit().frame(width: 48, alignment: .trailing)
            }
            HStack(spacing: 14) {
                Toggle(T("Voix plus claire"), isOn: $voice).onChange(of: voice) { commit() }
                Toggle(T("Basses"), isOn: $bass).onChange(of: bass) { commit() }
                Spacer()
                if gain != 1 || voice || bass { Button(T("Réinitialiser")) { gain = 1; voice = false; bass = false; commit() }.buttonStyle(.link) }
            }.toggleStyle(.checkbox)
        }
        .onAppear { let a = Store.shared.addons.audio(for: host); gain = a.gain; voice = a.voice; bass = a.bass }
    }
    private func commit() {
        Store.shared.addons.setAudio(host, gain: gain, voice: voice, bass: bass)
        WebEngine.shared.addonsChanged()
    }
}

// MARK: - Centre de contrôle du site (idée d'Arc : tout ce qui concerne le site au même endroit)
struct ControlCenter: View {
    @Environment(Store.self) var store
    let tabId: String
    @State private var refresh = 0

    var body: some View {
        let url = store.tab(tabId)?.url ?? ""
        let host = URLs.hostOf(url)
        let addons = store.addons
        let rt = WebEngine.shared.runtime(tabId)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                FaviconView(tabId: tabId, size: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(host.isEmpty ? T("Page") : host).font(.headline)
                    Label(url.hasPrefix("https") ? T("Connexion sécurisée") : T("Connexion non sécurisée"), systemImage: url.hasPrefix("https") ? "lock.fill" : "lock.open.fill")
                        .font(.caption).foregroundStyle(url.hasPrefix("https") ? Color.secondary : Color.orange)
                }
            }
            HStack(spacing: 8) {
                CCButton(icon: "link", title: T("Copier le lien")) { AppDelegate.shared.copyURL() }
                CCButton(icon: "camera.viewfinder", title: T("Capture")) { AppDelegate.shared.screenshot() }
                CCButton(icon: "square.and.arrow.up", title: T("Partager")) { AppDelegate.shared.share() }
                CCButton(icon: "doc.plaintext", title: T("Lecture")) { AppDelegate.shared.toggleReader() }
                if AI.shared.available { CCButton(icon: "sparkles", title: T("Résumer")) { AppDelegate.shared.askPage(nil) } }
            }
            Divider()
            Toggle(isOn: Binding(get: { !Blocker.shared.isAllowed(host) }, set: { _ in Blocker.shared.toggleSite(host); refresh += 1 })) {
                Label(T("Bloqueur de pubs et traqueurs"), systemImage: "shield.lefthalf.filled")
            }.disabled(!addons.on("adblock") || host.isEmpty)
            Toggle(isOn: Binding(get: { addons.dark(for: host) }, set: { _ in AppDelegate.shared.toggleDarkSite() })) {
                Label(T("Mode sombre pour ce site"), systemImage: "moon")
            }.disabled(host.isEmpty)
            HStack {
                Label(T("Zoom"), systemImage: "plus.magnifyingglass")
                Spacer()
                Button { AppDelegate.shared.zoom(-1) } label: { Image(systemName: "minus") }
                Text("\(Int(round(pow(1.2, store.zoomLevel(for: url)) * 100))) %").monospacedDigit().frame(width: 48)
                Button { AppDelegate.shared.zoom(1) } label: { Image(systemName: "plus") }
            }
            if !host.isEmpty { SiteSound(host: host) }
            if !host.isEmpty, url.hasPrefix("http") {
                HStack {
                    Label(T("Aujourd’hui : {0}", ScreenTime.format(ScreenTime.shared.seconds(host))), systemImage: "hourglass")
                    Spacer()
                    LimitPicker(host: host)
                }
            }
            HStack {
                Label(T("Boost"), systemImage: "paintbrush")
                Spacer()
                Button(addons.boost(for: host) == nil ? T("Nouveau Boost…") : T("Modifier le Boost…")) { AppDelegate.shared.editBoost(host) }
            }
            let perms = Permissions.shared.forSite(URLComponents(string: url)?.host ?? "")
            if !perms.isEmpty {
                Divider()
                Text(T("Permissions")).font(.caption).foregroundStyle(.secondary)
                ForEach(perms, id: \.kind) { p in
                    HStack {
                        Text(Permissions.label(p.kind))
                        Spacer()
                        Picker("", selection: Binding(get: { p.allowed ? 1 : 0 }, set: { v in
                            if let o = URLComponents(string: url), let s = o.scheme, let h = o.host {
                                let origin = o.port.map { "\(s)://\(h):\($0)" } ?? "\(s)://\(h)"
                                Permissions.shared.set(origin, p.kind, v == 2 ? nil : v == 1)
                                refresh += 1
                            }
                        })) { Text(T("Autorisé")).tag(1); Text(T("Refusé")).tag(0); Text(T("Demander")).tag(2) }
                            .labelsHidden().frame(width: 120)
                    }
                }
            }
            if rt.camera || rt.microphone {
                Label(T("Ce site utilise en ce moment : {0}", [rt.camera ? T("caméra") : nil, rt.microphone ? T("micro") : nil].compactMap { $0 }.joined(separator: ", ")), systemImage: "record.circle")
                    .foregroundStyle(.red).font(.caption)
            }
            Divider()
            HStack {
                Button(T("Effacer les données du site")) { AppDelegate.shared.clearSiteData(host) }
                Spacer()
                Button(T("Traduire")) { AppDelegate.shared.translate() }
            }.font(.caption)
        }
        .padding(16)
        .frame(width: 330)
        .id(refresh)
    }
}

struct CCButton: View {
    let icon: String
    let title: String
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 15))
                Text(title).font(.system(size: 10)).lineLimit(1)
            }
            .frame(maxWidth: .infinity).frame(height: 52)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(hover ? 0.1 : 0.05)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

// MARK: - Page vide (centrée sur la zone des pages, sans compter la sidebar)
struct EmptyState: View {
    @Environment(WindowModel.self) var model
    @Environment(Store.self) var store
    /// Sobre : pas de logo ni de nom, juste la carte translucide et le raccourci, discret.
    var body: some View {
        let theme = SpaceTheme.of(store.space(model.spaceId))
        ZStack {
            Rectangle().fill(theme.dark ? Color.black.opacity(0.12) : Color.white.opacity(0.28))
            // légère teinte de la couleur de l'espace (le vide ne fait plus « trou noir »)
            Rectangle().fill(Color(nsColor: NSColor(hex: store.space(model.spaceId)?.color ?? "#B9A9F0")).opacity(theme.dark ? 0.07 : 0.1))
            HStack(spacing: 6) {
                Text("⌘ T").font(.system(size: 11.5, weight: .medium))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 5).fill(theme.text.opacity(0.08)))
                Text(T("pour ouvrir quelque chose")).font(.system(size: 12.5))
            }
            .foregroundStyle(theme.text.opacity(0.45))
        }
        .environment(\.colorScheme, theme.dark ? .dark : .light)
    }
}

// MARK: - Onglet planté
struct SadTab: View {
    @Environment(\.controller) var ctl
    var body: some View {
        ZStack {
            Rectangle().fill(.background)
            VStack(spacing: 12) {
                Image(systemName: "bolt.horizontal.circle").font(.system(size: 44)).foregroundStyle(.secondary)
                Text(T("Cette page a planté")).font(.title2.weight(.semibold))
                Text(T("Le reste de Héon continue de tourner. Tu peux la recharger.")).foregroundStyle(.secondary)
                Button(T("Recharger")) { ctl?.reload() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                if let r = ctl?.activeTab.flatMap({ WebEngine.shared.runtime($0).crash }) {
                    HStack(spacing: 10) {
                        Button(T("Copier le rapport")) { CrashReports.copy(r); ctl?.model.toast = T("Rapport copié"); AppDelegate.shared.clearToastLater(2) }
                        Button(T("Signaler sur GitHub…")) { CrashReports.report(r) }
                    }
                    .buttonStyle(.link).font(.callout)
                    Text(T("Le rapport ne contient que le site, la version de Héon et de macOS, et la mémoire utilisée. Rien n’est envoyé sans toi."))
                        .font(.caption).foregroundStyle(.tertiary).multilineTextAlignment(.center).frame(maxWidth: 380)
                }
            }
        }
    }
}

// MARK: - Lecteur de la sidebar (musique / vidéo d'un autre onglet)
struct PlayerCard: View {
    @Environment(WindowModel.self) var model
    @Environment(Store.self) var store
    @Environment(\.controller) var ctl
    let theme: SpaceTheme
    var body: some View {
        if let id = Player.target(excluding: model.activeId) {
            let rt = WebEngine.shared.runtime(id)
            HStack(spacing: 8) {
                FaviconView(tabId: id, size: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(rt.mediaTitle.nilIfEmpty ?? store.label(id)).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                    Text(rt.mediaArtist.nilIfEmpty ?? URLs.hostOf(store.tab(id)?.url ?? "")).font(.system(size: 10)).foregroundStyle(theme.dim).lineLimit(1)
                }
                .contentShape(Rectangle())
                .onTapGesture { ctl?.select(id) }
                Spacer(minLength: 4)
                ToolButton(icon: "backward.fill", size: 10, theme: theme) { Player.run(id, "previoustrack") }
                ToolButton(icon: rt.playing ? "pause.fill" : "play.fill", size: 12, theme: theme) { Player.run(id, rt.playing ? "pause" : "play") }
                ToolButton(icon: "forward.fill", size: 10, theme: theme) { Player.run(id, "nexttrack") }
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 9).fill(theme.hover))
            .task(id: id) { Player.refreshInfo(id) }
        }
    }
}

enum Player {
    /// Onglet qui joue (ou vient de jouer) un média, autre que celui affiché.
    static func target(excluding active: String?) -> String? {
        let e = WebEngine.shared
        let candidates = e.liveIds.filter { $0 != active && e.runtime($0).hasMedia }
        return candidates.first { e.runtime($0).playing } ?? (candidates.count == 1 ? candidates.first : nil)
    }
    static func run(_ id: String, _ action: String) {
        guard let v = WebEngine.shared.existing(id) else { return }
        let js = """
        (() => { const h = window.__heonMS && window.__heonMS[\(action.jsLiteral)];
          if (h) { try { h({ action: \(action.jsLiteral) }); return 'ms'; } catch (_) {} }
          const m = [...document.querySelectorAll('video,audio')].sort((a, b) => (b.duration || 0) - (a.duration || 0))[0];
          if (!m) return 'none';
          if (\(action.jsLiteral) === 'play') m.play(); else if (\(action.jsLiteral) === 'pause') m.pause();
          else if (\(action.jsLiteral) === 'nexttrack') m.currentTime = Math.min(m.duration || 0, m.currentTime + 10);
          else if (\(action.jsLiteral) === 'previoustrack') m.currentTime = Math.max(0, m.currentTime - 10);
          return 'el'; })()
        """
        v.evaluateJavaScript(js, in: nil, in: .page) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { refreshInfo(id) }
        }
    }
    static func refreshInfo(_ id: String) {
        guard let v = WebEngine.shared.existing(id) else { return }
        // pochette : la plus grande de Media Session, sinon miniature YouTube, image de partage de la page, affiche de la vidéo
        let js = """
        (() => { const m = navigator.mediaSession && navigator.mediaSession.metadata;
          let art = '';
          if (m && m.artwork && m.artwork.length) art = [...m.artwork].sort((a, b) => parseInt(b.sizes || '0') - parseInt(a.sizes || '0'))[0].src || '';
          if (!art) { const y = /[?&]v=([\\w-]{6,})/.exec(location.search); if (y && /youtube\\.com$/.test(location.hostname)) art = 'https://i.ytimg.com/vi/' + y[1] + '/hqdefault.jpg'; }
          if (!art) { const o = document.querySelector('meta[property="og:image"]'); if (o) art = o.content || ''; }
          if (!art) { const v = document.querySelector('video[poster]'); if (v) art = v.poster; }
          try { if (art) art = new URL(art, location.href).href; } catch (_) { art = ''; }
          return { t: m ? m.title || '' : '', a: m ? m.artist || '' : '', art }; })()
        """
        v.evaluateJavaScript(js, in: nil, in: .page) { r in
            if case .success(let d) = r, let d = d as? [String: String] {
                let rt = WebEngine.shared.runtime(id)
                if rt.mediaTitle != d["t"] ?? "" || rt.mediaArtist != d["a"] ?? "" { PlayerInfo.changed() }
                rt.mediaTitle = d["t"] ?? ""; rt.mediaArtist = d["a"] ?? ""
                let art = d["art"] ?? ""
                if art != rt.mediaArtwork { rt.mediaArtwork = art; MainActor.assumeIsolated { MusicTint.shared.update() } }
            }
        }
    }
}

// MARK: - Vidéo quand on quitte son onglet : image dans l'image (par défaut), mini-lecteur dans la barre latérale, ou rien
enum AutoPip {
    /// Réglage : "pip" | "sidebar" | "off".
    static var mode: String {
        get { Store.shared.addons.on("autoPip") ? (Store.shared.addons.raw["videoLeave"] as? String ?? "pip") : "off" }
        set {
            Store.shared.addons.enabled["autoPip"] = newValue != "off"
            if newValue != "off" { Store.shared.addons.raw["videoLeave"] = newValue }
            Store.shared.addons.save()
        }
    }
    /// La vidéo qui joue (la plus grande) ; le blocage « disablepictureinpicture » du site est retiré.
    static func pick(_ inaudible: Bool) -> String {
        """
        const v = [...document.querySelectorAll('video')].filter(v => !v.paused && v.readyState > 2 && v.videoWidth > 200 && (\(inaudible) || !v.muted))
          .sort((a, b) => b.videoWidth * b.videoHeight - a.videoWidth * a.videoHeight)[0];
        """
    }
    /// On quitte un onglet qui joue une vidéo.
    static func leave(_ v: HeonWebView, in c: BrowserWindowController) {
        let m = mode
        guard m != "off", let u = v.url?.absoluteString, Store.shared.rules.pipAllowed(u), WebEngine.shared.runtime(v.tabId).playing else { return }
        let inaudible = Store.shared.rules.pipWhenInaudible(u)
        if m == "sidebar" {
            v.evaluateJavaScript("(() => { \(pick(inaudible)) if (!v) return false; \(miniOn) return true })()", in: nil, in: .page) { r in
                if (try? r.get()) as? Bool == true { withAnimation(.spring(duration: 0.35)) { c.model.miniTab = v.tabId } }
            }
            return
        }
        let js = """
        (() => { \(pick(inaudible))
          if (!v || document.pictureInPictureElement) return false;
          v.__heonPip = true;
          try { v.disablePictureInPicture = false; v.removeAttribute('disablepictureinpicture'); } catch (_) {}
          if (v.webkitSetPresentationMode) v.webkitSetPresentationMode('picture-in-picture'); else v.requestPictureInPicture();
          return true; })()
        """
        v.evaluateJavaScript(js, in: nil, in: .page) { _ in }
    }
    /// On revient sur l'onglet : la vidéo reprend sa place (fenêtre flottante refermée, mini-lecteur quitté).
    static func enter(_ v: HeonWebView, in c: BrowserWindowController) {
        if c.model.miniTab == v.tabId { withAnimation(.spring(duration: 0.3)) { c.model.miniTab = nil } }
        let js = """
        (() => { \(miniOff)
          const v = [...document.querySelectorAll('video')].find(v => v.__heonPip);
          if (!v) return; v.__heonPip = false;
          if (v.webkitSetPresentationMode && v.webkitPresentationMode === 'picture-in-picture') v.webkitSetPresentationMode('inline');
          else if (document.pictureInPictureElement) document.exitPictureInPicture(); })()
        """
        v.evaluateJavaScript(js, in: nil, in: .page) { _ in }
    }
    /// Mini-lecteur : seule la vidéo reste visible, en plein cadre (le reste de la page est caché, sans être changé).
    static let miniOn = """
    v.classList.add('heon-mini-v'); for (let p = v.parentElement; p; p = p.parentElement) p.classList.add('heon-mini-a');
    document.documentElement.classList.add('heon-mini');
    if (!document.getElementById('heon-mini-css')) { const s = document.createElement('style'); s.id = 'heon-mini-css';
      s.textContent = 'html.heon-mini, html.heon-mini body { overflow: hidden !important; background: #000 !important; }' +
        'html.heon-mini * { visibility: hidden !important; }' +
        'html.heon-mini .heon-mini-a { transform: none !important; filter: none !important; contain: none !important; will-change: auto !important; clip-path: none !important; }' +
        'html.heon-mini video.heon-mini-v { visibility: visible !important; position: fixed !important; inset: 0 !important; width: 100vw !important; height: 100vh !important;' +
        ' max-width: none !important; max-height: none !important; margin: 0 !important; z-index: 2147483647 !important; object-fit: contain !important; background: #000 !important; transform: none !important; }';
      document.documentElement.appendChild(s); }
    """
    static let miniOff = """
    document.documentElement.classList.remove('heon-mini');
    document.querySelectorAll('.heon-mini-a, .heon-mini-v').forEach(e => e.classList.remove('heon-mini-a', 'heon-mini-v'));
    """
    /// Commandes du mini-lecteur.
    static func command(_ tabId: String, _ cmd: String) {
        guard let v = WebEngine.shared.existing(tabId) else { return }
        let js: String
        switch cmd {
        case "toggle": js = "(() => { const v = document.querySelector('video.heon-mini-v') || document.querySelector('video'); if (v) v.paused ? v.play() : v.pause() })()"
        case "pip": js = "(() => { const v = document.querySelector('video.heon-mini-v'); \(miniOff) if (!v) return; v.__heonPip = true; try { v.disablePictureInPicture = false; v.removeAttribute('disablepictureinpicture') } catch (_) {} if (v.webkitSetPresentationMode) v.webkitSetPresentationMode('picture-in-picture'); else v.requestPictureInPicture() })()"
        default: js = "(() => { const v = document.querySelector('video.heon-mini-v'); if (v) v.pause(); \(miniOff) })()"
        }
        v.evaluateJavaScript(js, in: nil, in: .page) { _ in }
    }
}

/// Mini-lecteur de la barre latérale : la page de la vidéo, réduite à la vidéo.
struct MiniPlayer: View {
    @Environment(WindowModel.self) var model
    @Environment(Store.self) var store
    @Environment(\.controller) var ctl
    let tabId: String
    let theme: SpaceTheme
    @State private var hover = false
    var body: some View {
        ZStack(alignment: .topTrailing) {
            MiniPlayerHost(tabId: tabId)
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(theme.line))
            if hover {
                HStack(spacing: 4) {
                    mini("arrow.up.left.and.arrow.down.right", T("Revenir à l’onglet")) { ctl?.select(tabId) }
                    mini(WebEngine.shared.runtime(tabId).playing ? "pause.fill" : "play.fill", T("Lecture / pause")) { AutoPip.command(tabId, "toggle") }
                    mini("pip.enter", T("Image dans l’image")) { AutoPip.command(tabId, "pip"); withAnimation { model.miniTab = nil } }
                    mini("xmark", T("Fermer le mini-lecteur")) { AutoPip.command(tabId, "close"); withAnimation { model.miniTab = nil } }
                }
                .padding(6)
                .transition(.opacity)
            }
        }
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
        .help(store.label(tabId))
        .padding(.bottom, 6)
    }
    private func mini(_ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 24, height: 24).background(Circle().fill(.black.opacity(0.62)))
        }
        .buttonStyle(.plain).help(help)
    }
}

/// Accueille la vue de la page dans la barre latérale (elle retourne dans son cadre quand on revient sur l'onglet).
struct MiniPlayerHost: NSViewRepresentable {
    let tabId: String
    func makeNSView(context: Context) -> NSView {
        let n = NSView(); n.wantsLayer = true; n.layer?.backgroundColor = NSColor.black.cgColor
        return n
    }
    func updateNSView(_ n: NSView, context: Context) {
        guard let v = WebEngine.shared.existing(tabId), v.superview !== n else { return }
        DispatchQueue.main.async {
            guard v.superview !== n, v.fullscreenState == .notInFullscreen,
                  !(v.window.map { String(describing: type(of: $0)).contains("FullScreen") } ?? false) else { return }
            v.removeFromSuperview()
            v.frame = n.bounds
            v.autoresizingMask = [.width, .height]
            n.addSubview(v)
        }
    }
}

// MARK: - Recherche dans la page (⌘F)
struct FindBar: View {
    @Environment(WindowModel.self) var model
    @Environment(\.controller) var ctl
    @FocusState private var focus: Bool
    @State private var count = 0
    var body: some View {
        @Bindable var m = model
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(T("Rechercher dans la page"), text: $m.findText)
                .textFieldStyle(.plain).frame(width: 200).focused($focus)
                .onSubmit { find(backwards: NSEvent.modifierFlags.contains(.shift)) }
                .onChange(of: model.findText) { find(backwards: false) }
            if !model.findText.isEmpty { Text(count == 0 ? T("Aucun") : "\(count)").font(.caption).foregroundStyle(.secondary).monospacedDigit() }
            Button { find(backwards: true) } label: { Image(systemName: "chevron.up") }.buttonStyle(.plain)
            Button { find(backwards: false) } label: { Image(systemName: "chevron.down") }.buttonStyle(.plain)
            Button { close() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10).fill(.regularMaterial).shadow(radius: 6, y: 2))
        .onAppear { focus = true }
        .onExitCommand { close() }
    }
    func close() {
        model.findVisible = false
        ctl?.activeWebView?.evaluateJavaScript("getSelection().removeAllRanges()")
        if let v = ctl?.activeWebView { ctl?.window?.makeFirstResponder(v) }
    }
    func find(backwards: Bool) {
        guard let v = ctl?.activeWebView, !model.findText.isEmpty else { count = 0; return }
        let c = WKFindConfiguration()
        c.backwards = backwards
        c.wraps = true
        c.caseSensitive = false
        v.find(model.findText, configuration: c) { _ in }
        let js = "(() => { const t = document.body ? document.body.innerText.toLowerCase() : ''; const q = \(model.findText.lowercased().jsLiteral); if (!q) return 0; let n = 0, i = 0; while ((i = t.indexOf(q, i)) >= 0 && n < 9999) { n++; i += q.length; } return n; })()"
        v.evaluateJavaScript(js) { r, _ in count = (r as? Int) ?? 0 }
    }
}

// MARK: - Surcouche : barre de commande, sélecteur d'onglets, messages, zone « split view »
struct OverlayLayer: View {
    @Environment(WindowModel.self) var model
    @Environment(Store.self) var store
    @Environment(\.controller) var ctl

    var body: some View {
        GeometryReader { geo in
            let sidebarW: CGFloat = store.state.settings.sidebarVisible && !model.fullscreen ? CGFloat(store.state.settings.sidebarWidth) : 0
            // centre de la zone des pages (sans la sidebar)
            let contentCenter = sidebarW + (geo.size.width - sidebarW) / 2
            let isCommand: Bool = { if case .command = model.overlay { return true }; return false }()
            ZStack(alignment: .topLeading) {
                if isCommand, case .command(let edit) = model.overlay {
                    Color.black.opacity(0.16).ignoresSafeArea().onTapGesture { model.overlay = .none }
                        .transition(.opacity)
                    // haut de la barre à ~22 % de la hauteur (comme Arc / Spotlight), quelle que soit la longueur de la liste
                    CommandBar(editURL: edit)
                        .frame(width: min(680, geo.size.width - sidebarW - 40))
                        .frame(width: geo.size.width - sidebarW, height: geo.size.height * 0.8, alignment: .top)
                        .offset(x: sidebarW, y: max(56, geo.size.height * 0.2))
                        .transition(.asymmetric(insertion: .scale(scale: 0.96).combined(with: .opacity), removal: .opacity))
                }
                if model.overlay == .switcher {
                    SwitcherView()
                        .frame(maxWidth: geo.size.width - sidebarW - 40)
                        .position(x: contentCenter, y: geo.size.height / 2)
                        .transition(.scale(scale: 0.97).combined(with: .opacity))
                }
                if model.draggingTab != nil, model.activeId != nil, model.draggingTab != model.activeId, Store.shared.settings.splitView {
                    SplitDropZone(id: model.draggingTab ?? "")
                        .frame(width: (geo.size.width - sidebarW) / 2 - 12, height: geo.size.height - 16)
                        .position(x: geo.size.width - ((geo.size.width - sidebarW) / 2 - 12) / 2 - 8, y: geo.size.height / 2)
                        .transition(.opacity)
                }
                if model.findVisible {
                    FindBar().position(x: geo.size.width - 200, y: 40)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                if let t = model.toastItem {
                    HStack(spacing: 12) {
                        Text(t.text).font(.system(size: 12.5, weight: .medium))
                        if let a = t.action {
                            Button(a) {
                                let h = model.toastHandler
                                withAnimation(.easeOut(duration: 0.2)) { model.toastItem = nil }
                                h?()
                            }
                            .buttonStyle(.plain).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.accentColor)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Capsule().fill(.regularMaterial).shadow(color: .black.opacity(0.2), radius: 12, y: 4))
                    .position(x: contentCenter, y: geo.size.height - 50)
                    .transition(.asymmetric(insertion: .offset(y: 14).combined(with: .scale(scale: 0.96)).combined(with: .opacity), removal: .opacity))
                    .id(t.id)
                    .onTapGesture { if t.action == nil { withAnimation { model.toastItem = nil } } }
                }
                if let o = model.pendingOffer {
                    PasswordOffer(offer: o).position(x: geo.size.width - 190, y: 110)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
                if model.aiPanel != nil || model.aiBusy {
                    AIPanel().frame(width: 380).position(x: geo.size.width - 210, y: geo.size.height / 2)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.spring(duration: 0.34, bounce: 0.25), value: model.toastItem)
            .animation(.easeOut(duration: 0.18), value: model.overlay)
            .animation(.easeOut(duration: 0.18), value: model.draggingTab)
            .animation(.easeOut(duration: 0.2), value: model.findVisible)
        }
    }
}

/// Glisser un onglet sur la moitié droite de la page : split view.
struct SplitDropZone: View {
    @Environment(WindowModel.self) var model
    let id: String
    @State private var hot = false
    var body: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(Color.accentColor.opacity(hot ? 0.22 : 0.1))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor.opacity(0.7), style: StrokeStyle(lineWidth: 2, dash: [8, 6])))
            .overlay(Label(T("Ouvrir en split view"), systemImage: "rectangle.split.2x1").font(.system(size: 14, weight: .semibold))
                .padding(.horizontal, 14).padding(.vertical, 8).background(Capsule().fill(.regularMaterial)))
            .onDrop(of: [.text], isTargeted: $hot) { providers in
                let a = model.activeId
                model.draggingTab = nil
                guard let p = providers.first else { return false }
                _ = p.loadObject(ofClass: NSString.self) { s, _ in
                    guard let s = s as? String, s.hasPrefix("heon-tab:") else { return }
                    let b = String(s.dropFirst(9))
                    DispatchQueue.main.async { if let a, a != b { AppDelegate.shared.split(a, b) } }
                }
                return true
            }
    }
}

struct PasswordOffer: View {
    @Environment(WindowModel.self) var model
    let offer: (id: String, host: String, username: String, update: Bool)
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(offer.update ? T("Mettre à jour le mot de passe ?") : T("Enregistrer le mot de passe ?"), systemImage: "key.fill").font(.headline)
            Text("\(offer.username.isEmpty ? T("(sans identifiant)") : offer.username) · \(offer.host)").font(.callout).foregroundStyle(.secondary)
            HStack {
                Button(T("Jamais pour ce site")) { Passwords.shared.answer(offer.id, "never"); model.pendingOffer = nil }
                Spacer()
                Button(T("Pas maintenant")) { model.pendingOffer = nil }
                Button(offer.update ? T("Mettre à jour") : T("Enregistrer")) { Passwords.shared.answer(offer.id, "save"); model.pendingOffer = nil }
                    .buttonStyle(.borderedProminent)
            }.controlSize(.small)
        }
        .padding(14).frame(width: 340)
        .background(RoundedRectangle(cornerRadius: 12).fill(.regularMaterial).shadow(radius: 10, y: 3))
    }
}

struct AIPanel: View {
    @Environment(WindowModel.self) var model
    @State private var question = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(model.aiQuestion ?? T("Demander à la page"), systemImage: "sparkles").font(.headline).lineLimit(2)
                Spacer()
                Button { close() } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 16)).foregroundStyle(.secondary).frame(width: 28, height: 28).contentShape(Rectangle()) }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction).help(T("Fermer (Échap)"))
            }
            ScrollView {
                if model.aiBusy && (model.aiPanel ?? "").isEmpty { ProgressView().frame(maxWidth: .infinity) }
                Text(LocalizedStringKey(model.aiPanel ?? "")).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 360)
            HStack {
                TextField(T("Pose une question sur cette page…"), text: $question).textFieldStyle(.roundedBorder)
                    .onSubmit { let q = question; question = ""; model.aiQuestion = nil; AppDelegate.shared.askPage(q) }
            }
            Text(T("Le texte de la page est envoyé à l’IA que tu as configurée.")).font(.caption2).foregroundStyle(.secondary)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(.regularMaterial).shadow(radius: 10, y: 3))
    }
    private func close() { withAnimation(.easeOut(duration: 0.15)) { model.aiPanel = nil; model.aiBusy = false; model.aiRequest = nil; model.aiQuestion = nil } }
}
