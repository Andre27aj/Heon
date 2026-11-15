// Héon — au-dessus des pages : barre d'adresse, centre de contrôle du site, recherche dans la page,
// page vide, onglet planté, lecteur, messages.
import AppKit
import SwiftUI
import WebKit
import HeonCore

// MARK: - Barre d'adresse
struct TopBar: View {
    @Environment(WindowModel.self) var model
    @Environment(Store.self) var store
    @Environment(\.controller) var ctl
    @State private var controlCenter = false
    @State private var copied = false

    var body: some View {
        let id = model.activeId
        let tab = store.tab(id)
        let rt = id.map { WebEngine.shared.runtime($0) }
        let url = URL(string: tab?.url ?? "")
        HStack(spacing: 6) {
            if !store.state.settings.sidebarVisible {
                Spacer().frame(width: 64)
                ToolButton(icon: "chevron.left", enabled: rt?.canBack ?? false) { ctl?.activeWebView?.goBack() }
                ToolButton(icon: "chevron.right", enabled: rt?.canForward ?? false) { ctl?.activeWebView?.goForward() }
            }
            if tab != nil {
                Button { controlCenter.toggle() } label: {
                    Image(systemName: rt?.secure == false || url?.scheme == "http" ? "exclamationmark.triangle.fill" : "slider.horizontal.3")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(url?.scheme == "http" ? .orange : .secondary)
                        .frame(width: 24, height: 22)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(controlCenter ? 0.1 : 0.05)))
                }
                .buttonStyle(.plain)
                .help(T("Centre de contrôle du site"))
                .popover(isPresented: $controlCenter, arrowEdge: .bottom) { ControlCenter(tabId: id!) }

                // adresse : domaine en clair, chemin estompé ; clic = modifier (⌘L)
                HStack(spacing: 0) {
                    Text(displayHost(url)).font(.system(size: 12.5, weight: .medium)).lineLimit(1).layoutPriority(2)
                    Text(displayPath(url)).font(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).layoutPriority(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .onTapGesture { AppDelegate.shared.editURL() }
                .help(tab?.url ?? "")

                if let u = tab?.url, u.hasPrefix("http") {
                    Button {
                        AppDelegate.shared.copyURL()
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "link").font(.system(size: 11, weight: .semibold))
                            .frame(width: 24, height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help(T("Copier le lien (⇧⌘C)"))
                }
                if let lvl = url.map({ store.zoomLevel(for: $0.absoluteString) }), lvl != 0 {
                    Button { AppDelegate.shared.zoom(0) } label: { Text("\(Int(round(pow(1.2, lvl) * 100))) %").font(.system(size: 10.5, weight: .medium)) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help(T("Remettre à 100 % (⌘0)"))
                }
                if Reader.canRead(tab?.url) {
                    ToolButton(icon: "doc.plaintext", help: T("Mode lecture (⌥⌘R)"), size: 11) { AppDelegate.shared.toggleReader() }
                }
                if AI.shared.available {
                    ToolButton(icon: "sparkles", help: T("Demander à la page (IA)"), size: 11) { AppDelegate.shared.askPage(nil) }
                }
            } else {
                Spacer()
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.bar)
    }

    func displayHost(_ u: URL?) -> String {
        guard let u else { return "" }
        if u.scheme == "about" || u.absoluteString == "about:blank" { return T("Nouvel onglet") }
        if u.scheme == "file" { return u.lastPathComponent }
        return (u.host ?? u.absoluteString).replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
    }
    func displayPath(_ u: URL?) -> String {
        guard let u, u.scheme?.hasPrefix("http") == true else { return "" }
        let p = u.path == "/" ? "" : u.path
        return p + (u.query.map { "?" + $0 } ?? "")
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
    var body: some View {
        ZStack {
            SpaceBackdrop().opacity(0.5)
            VStack(spacing: 10) {
                Text(store.space(model.spaceId)?.emoji.nilIfEmpty ?? "✦").font(.system(size: 40))
                Text(store.space(model.spaceId)?.name ?? "Héon").font(.system(size: 20, weight: .semibold))
                Text(T("⌘T pour ouvrir un onglet ou chercher")).foregroundStyle(.secondary)
            }
        }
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
                ToolButton(icon: "backward.fill", size: 10) { Player.run(id, "previoustrack") }
                ToolButton(icon: rt.playing ? "pause.fill" : "play.fill", size: 12) { Player.run(id, rt.playing ? "pause" : "play") }
                ToolButton(icon: "forward.fill", size: 10) { Player.run(id, "nexttrack") }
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
        let js = "(() => { const m = navigator.mediaSession && navigator.mediaSession.metadata; return m ? { t: m.title || '', a: m.artist || '' } : null; })()"
        v.evaluateJavaScript(js, in: nil, in: .page) { r in
            if case .success(let d) = r, let d = d as? [String: String] {
                let rt = WebEngine.shared.runtime(id)
                rt.mediaTitle = d["t"] ?? ""; rt.mediaArtist = d["a"] ?? ""
            }
        }
    }
}

// MARK: - Image dans l'image automatique
enum AutoPip {
    /// On quitte un onglet qui joue une vidéo : elle continue en petite fenêtre.
    static func leave(_ v: HeonWebView) {
        guard Store.shared.addons.on("autoPip"), let u = v.url?.absoluteString, Store.shared.rules.pipAllowed(u),
              WebEngine.shared.runtime(v.tabId).playing else { return }
        let inaudible = Store.shared.rules.pipWhenInaudible(u)
        let js = """
        (() => { const v = [...document.querySelectorAll('video')].filter(v => !v.paused && v.readyState > 2 && v.videoWidth > 200 && (\(inaudible) || !v.muted))
          .sort((a, b) => b.videoWidth * b.videoHeight - a.videoWidth * a.videoHeight)[0];
          if (!v || document.pictureInPictureElement) return false;
          v.__heonPip = true;
          if (v.webkitSetPresentationMode) v.webkitSetPresentationMode('picture-in-picture'); else v.requestPictureInPicture();
          return true; })()
        """
        v.evaluateJavaScript(js, in: nil, in: .page) { _ in }
    }
    /// On revient sur l'onglet : la vidéo reprend sa place.
    static func enter(_ v: HeonWebView) {
        let js = """
        (() => { const v = [...document.querySelectorAll('video')].find(v => v.__heonPip);
          if (!v) return; v.__heonPip = false;
          if (v.webkitSetPresentationMode && v.webkitPresentationMode === 'picture-in-picture') v.webkitSetPresentationMode('inline');
          else if (document.pictureInPictureElement) document.exitPictureInPicture(); })()
        """
        v.evaluateJavaScript(js, in: nil, in: .page) { _ in }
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

// MARK: - Surcouche : barre de commande, sélecteur d'onglets, messages
struct OverlayLayer: View {
    @Environment(WindowModel.self) var model
    @Environment(Store.self) var store
    @Environment(\.controller) var ctl

    var body: some View {
        GeometryReader { geo in
            let sidebarW: CGFloat = store.state.settings.sidebarVisible ? CGFloat(store.state.settings.sidebarWidth) : 0
            // centre de la zone des pages (sans la sidebar)
            let contentCenter = sidebarW + (geo.size.width - sidebarW) / 2
            ZStack(alignment: .topLeading) {
                if case .command(let edit) = model.overlay {
                    Color.black.opacity(0.12).ignoresSafeArea().onTapGesture { model.overlay = .none }
                    CommandBar(editURL: edit)
                        .frame(width: min(680, geo.size.width - sidebarW - 40))
                        .position(x: contentCenter, y: min(260, geo.size.height * 0.3))
                }
                if model.overlay == .switcher {
                    SwitcherView()
                        .frame(maxWidth: geo.size.width - sidebarW - 40)
                        .position(x: contentCenter, y: geo.size.height / 2)
                }
                if model.findVisible {
                    FindBar().position(x: geo.size.width - 200, y: 72)
                }
                if let t = model.toast {
                    Text(t).font(.system(size: 12.5, weight: .medium))
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(Capsule().fill(.regularMaterial).shadow(radius: 8, y: 2))
                        .position(x: contentCenter, y: geo.size.height - 50)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .onTapGesture { model.toast = nil }
                }
                if let o = model.pendingOffer {
                    PasswordOffer(offer: o).position(x: geo.size.width - 190, y: 110)
                }
                if model.aiPanel != nil || model.aiBusy {
                    AIPanel().frame(width: 380).position(x: geo.size.width - 210, y: geo.size.height / 2)
                }
            }
            .animation(.spring(duration: 0.25), value: model.toast)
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
                Label(T("Demander à la page"), systemImage: "sparkles").font(.headline)
                Spacer()
                Button { model.aiPanel = nil; model.aiBusy = false } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain)
            }
            ScrollView {
                if model.aiBusy && (model.aiPanel ?? "").isEmpty { ProgressView().frame(maxWidth: .infinity) }
                Text(LocalizedStringKey(model.aiPanel ?? "")).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 360)
            HStack {
                TextField(T("Pose une question sur cette page…"), text: $question).textFieldStyle(.roundedBorder)
                    .onSubmit { let q = question; question = ""; AppDelegate.shared.askPage(q) }
            }
            Text(T("Le texte de la page est envoyé à l’IA que tu as configurée.")).font(.caption2).foregroundStyle(.secondary)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(.regularMaterial).shadow(radius: 10, y: 3))
    }
}
