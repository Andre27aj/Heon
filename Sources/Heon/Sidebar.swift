// Héon — la sidebar : boutons, adresse, favoris, espace (épinglés,
// dossiers, onglets du jour), lecteur, barre du bas (archive, téléchargements, espaces).
import AppKit
import SwiftUI
import AVKit
import WebKit
import HeonCore

// MARK: - Couleurs (mêmes valeurs que l'ancienne feuille de style)
struct SpaceTheme {
    var dark: Bool
    var text: Color { dark ? Color.white.opacity(0.93) : Color(red: 20 / 255, green: 16 / 255, blue: 30 / 255).opacity(0.88) }
    var dim: Color { dark ? Color.white.opacity(0.55) : Color(red: 20 / 255, green: 16 / 255, blue: 30 / 255).opacity(0.5) }
    var hover: Color { dark ? Color.white.opacity(0.1) : Color.white.opacity(0.36) }
    var active: Color { dark ? Color.white.opacity(0.19) : Color.white.opacity(0.9) }
    var line: Color { dark ? Color.white.opacity(0.13) : Color(red: 20 / 255, green: 16 / 255, blue: 30 / 255).opacity(0.1) }
    var focus: Color { dark ? Color.white.opacity(0.7) : Color(red: 20 / 255, green: 16 / 255, blue: 30 / 255).opacity(0.55) }

    static func of(_ sp: Space?) -> SpaceTheme {
        let sysDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        guard let sp else { return SpaceTheme(dark: sysDark) }
        return SpaceTheme(dark: sp.shownLook.isDark(color: sp.shownColor, systemDark: sysDark))
    }
}

// MARK: - Fond de la fenêtre : translucide (comme la sidebar du Finder) teinté par l'espace
struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .sidebar
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) { v.material = material }
}

struct SpaceBackdrop: View {
    @Environment(WindowModel.self) var model
    @Environment(Store.self) var store
    @State private var phase = false

    var body: some View {
        let sp = store.space(model.spaceId)
        let look = sp?.shownLook ?? Look()
        // une seule couleur : léger dégradé de la même teinte (plus doux qu'un aplat, surtout en noir)
        let base = NSColor(hex: sp?.shownColor ?? "#B9A9F0")
        let dark = Colors.isDark(sp?.shownColor ?? "#B9A9F0")
        let a = Color(nsColor: look.grad.isEmpty && dark ? (base.blended(withFraction: 0.04, of: .white) ?? base) : base)
        let b = Color(nsColor: look.grad.isEmpty ? (base.blended(withFraction: dark ? 0.13 : 0.1, of: dark ? .white : .black) ?? base) : NSColor(hex: look.grad))
        let theme = SpaceTheme.of(sp)
        ZStack {
            if let bg = look.bg {
                Color.black
                // l'image couvre la fenêtre, mais son centre est celui de la zone des pages (sans la sidebar)
                GeometryReader { geo in
                    let sw: CGFloat = store.state.settings.sidebarVisible && !model.fullscreen ? CGFloat(store.state.settings.sidebarWidth) : 0
                    // sidebar à droite : l'image est simplement centrée sur la fenêtre
                    let cx = store.state.settings.ui.sidebarRight ? geo.size.width / 2 : sw + (geo.size.width - sw) / 2
                    BackgroundMedia(bg: bg)
                        .frame(width: 2 * cx + 4 * bg.blur, height: geo.size.height + 4 * bg.blur)
                        .offset(x: -2 * bg.blur, y: -2 * bg.blur)
                        .blur(radius: bg.blur)
                }
                .clipped()
                Color.black.opacity(bg.dim)
                LinearGradient(colors: [a, b], startPoint: .topLeading, endPoint: .bottomTrailing).opacity(look.tint * 0.35)
            } else {
                VisualEffect().environment(\.colorScheme, theme.dark ? .dark : .light)
                if look.anim {
                    LinearGradient(colors: [a, b, a], startPoint: phase ? .topLeading : .bottomLeading, endPoint: phase ? .bottomTrailing : .topTrailing)
                        .opacity(look.tint)
                        .onAppear {
                            guard !UI.reduceMotion else { return }
                            withAnimation(.easeInOut(duration: 11).repeatForever(autoreverses: true)) { phase.toggle() }
                        }
                } else {
                    LinearGradient(colors: [a, b], startPoint: .topLeading, endPoint: .bottomTrailing).opacity(look.tint)
                }
            }
            GrainLayer(amount: look.grain)
        }
        .animation(.easeInOut(duration: 0.35), value: sp?.shownColor)
        .animation(.easeInOut(duration: 0.35), value: look)
        .ignoresSafeArea()
    }
}

struct BackgroundMedia: NSViewRepresentable {
    let bg: Background
    func makeNSView(context: Context) -> NSView { MediaBackdropView() }
    func updateNSView(_ v: NSView, context: Context) { (v as! MediaBackdropView).show(bg) }
}

final class MediaBackdropView: NSView {
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private let imageLayer = CALayer()
    private var playerLayer: AVPlayerLayer?
    private var current: String?
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        imageLayer.contentsGravity = .resizeAspectFill
        layer?.addSublayer(imageLayer)
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] _ in self?.syncPlayback() }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() { super.layout(); imageLayer.frame = bounds; playerLayer?.frame = bounds }
    func show(_ bg: Background) {
        guard current != bg.file else { return }
        current = bg.file
        let url = Paths.backgrounds.appendingPathComponent(bg.file)
        playerLayer?.removeFromSuperlayer(); playerLayer = nil; player = nil; looper = nil
        imageLayer.contents = nil
        subviews.forEach { $0.removeFromSuperview() }
        if bg.kind == "video" {
            let p = AVQueuePlayer()
            p.isMuted = true
            looper = AVPlayerLooper(player: p, templateItem: AVPlayerItem(url: url))
            let pl = AVPlayerLayer(player: p)
            pl.videoGravity = .resizeAspectFill
            pl.frame = bounds
            layer?.addSublayer(pl)
            playerLayer = pl; player = p
            syncPlayback()
        } else if url.pathExtension.lowercased() == "gif" {
            let iv = NSImageView(frame: bounds)
            iv.animates = !UI.reduceMotion
            iv.imageScaling = .scaleAxesIndependently
            iv.image = NSImage(contentsOf: url)
            iv.autoresizingMask = [.width, .height]
            addSubview(iv)
        } else {
            imageLayer.contents = NSImage(contentsOf: url)
        }
        let f = CABasicAnimation(keyPath: "opacity"); f.fromValue = 0; f.toValue = 1; f.duration = 0.5
        layer?.add(f, forKey: "in")
    }
    /// Une vidéo de fond ne tourne que si la fenêtre est visible, et jamais avec « Réduire les animations ».
    private func syncPlayback() {
        guard let p = player else { return }
        let visible = window?.occlusionState.contains(.visible) ?? false
        if visible && !UI.reduceMotion { p.play() } else { p.pause() }
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); syncPlayback() }
}

// MARK: - Glisser-déposer
enum DragPayload {
    static func tab(_ id: String) -> NSItemProvider {
        AppDelegate.shared.focused?.model.draggingTab = id
        DragWatch.start()
        let p = NSItemProvider(object: "heon-tab:\(id)" as NSString)
        return p
    }
    static func folder(_ id: String) -> NSItemProvider { NSItemProvider(object: "heon-folder:\(id)" as NSString) }
    /// Onglet glissé faisant partie d'une sélection : toute la sélection part avec lui (dans l'ordre de la sidebar).
    static func group(_ id: String) -> [String] {
        guard let c = AppDelegate.shared.focused, c.model.selection.count > 1, c.model.selection.contains(id) else { return [id] }
        let order = Store.shared.state.visibleOrder()
        let ids = c.model.selection.filter { Store.shared.tab($0) != nil }.sorted { (order.firstIndex(of: $0) ?? .max) < (order.firstIndex(of: $1) ?? .max) }
        c.model.selection = []
        return ids
    }
    static func read(_ info: DropInfo, _ done: @escaping (String) -> Void) {
        AppDelegate.shared.focused?.model.draggingTab = nil
        guard let p = info.itemProviders(for: [.text]).first else { return }
        _ = p.loadObject(ofClass: NSString.self) { s, _ in
            if let s = s as? String { DispatchQueue.main.async { done(s) } }
        }
    }
}

/// Fin d'un glisser (même lâché hors de Héon) : la zone « split view » disparaît.
enum DragWatch {
    static var timer: Timer?
    static func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { t in
            if NSEvent.pressedMouseButtons == 0 {
                t.invalidate()
                for c in AppDelegate.shared.windows { c.model.draggingTab = nil }
            }
        }
    }
}

/// Dépôt sur une ligne : avant / après (ou dans un dossier, au milieu).
/// Repères de dépôt de la sidebar : SwiftUI n'appelle pas toujours `dropExited` (souris qui file sur plusieurs lignes,
/// glisser relâché ailleurs), et les traits / contours restaient affichés. Un seul repère à la fois, et tous effacés
/// dès que le bouton de la souris est relâché.
@MainActor
final class DropMarks {
    static let shared = DropMarks()
    private var active: (key: String, mark: Binding<Int>)?
    private var watch: Timer?
    func show(_ key: String, _ mark: Binding<Int>) {
        if let a = active, a.key != key { a.mark.wrappedValue = 99 }
        active = (key, mark)
        guard watch == nil else { return }
        watch = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { _ in
            MainActor.assumeIsolated { if NSEvent.pressedMouseButtons & 1 == 0 { DropMarks.shared.clear() } }
        }
    }
    func clear() {
        active?.mark.wrappedValue = 99
        active = nil
        watch?.invalidate(); watch = nil
    }
}

struct RowDrop: DropDelegate {
    let target: (zone: Zone, spaceId: String?, folderId: String?, index: Int)
    var intoFolder: String? = nil
    /// Onglet de la ligne : y déposer un autre onglet (au milieu de la ligne) les ouvre en split view.
    var splitTab: String? = nil
    @Binding var indicator: Int // -1 avant, 0 dans, 1 après, 2 split view, 99 rien
    let height: CGFloat
    /// L'onglet glissé, s'il peut former un split view avec celui de la ligne.
    private var splitCandidate: String? {
        guard let t = splitTab, Store.shared.settings.splitView,
              let d = AppDelegate.shared.focused?.model.draggingTab, d != t, Store.shared.tab(d) != nil else { return nil }
        return d
    }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        let y = info.location.y
        let middle = y > height * 0.28 && y < height * 0.72
        let v = middle && intoFolder != nil ? 0 : middle && splitCandidate != nil ? 2 : (y < height / 2 ? -1 : 1)
        if v != indicator { withAnimation(.easeOut(duration: 0.12)) { indicator = v } }
        DropMarks.shared.show("\(target.zone)|\(target.spaceId ?? "")|\(target.folderId ?? "")|\(target.index)|\(intoFolder ?? "")|\(splitTab ?? "")", $indicator)
        return DropProposal(operation: .move)
    }
    func dropExited(info: DropInfo) { withAnimation(.easeOut(duration: 0.12)) { indicator = 99 } }
    func performDrop(info: DropInfo) -> Bool {
        let where_ = indicator
        DropMarks.shared.clear()
        indicator = 99
        if where_ == 2, let d = splitCandidate, let t = splitTab {
            AppDelegate.shared.focused?.model.draggingTab = nil
            withAnimation(.spring(duration: 0.3)) { AppDelegate.shared.split(t, d) } // la ligne à gauche, l'onglet glissé à droite
            return true
        }
        DragPayload.read(info) { s in
            let store = Store.shared
            withAnimation(.spring(duration: 0.3)) {
                if where_ == 0, let f = intoFolder {
                    let sid = store.state.folderSpace(f)
                    if s.hasPrefix("heon-tab:") { let g = DragPayload.group(String(s.dropFirst(9))); store.mutate { $0.moveTabs(g, to: Target(zone: .pinned, spaceId: sid, folderId: f)) } }
                    if s.hasPrefix("heon-folder:") { store.mutate { _ = $0.moveFolder(String(s.dropFirst(12)), to: Target(zone: .pinned, spaceId: sid, folderId: f)) } }
                    return
                }
                let idx = target.index + (where_ == 1 ? 1 : 0)
                if s.hasPrefix("heon-tab:") {
                    let g = DragPayload.group(String(s.dropFirst(9)))
                    store.mutate { $0.moveTabs(g, to: Target(zone: target.zone, spaceId: target.spaceId, folderId: target.folderId, index: idx)) }
                } else if s.hasPrefix("heon-folder:"), target.zone == .pinned {
                    store.mutate { _ = $0.moveFolder(String(s.dropFirst(12)), to: Target(zone: .pinned, spaceId: target.spaceId, folderId: target.folderId, index: idx)) }
                } else if let u = URLs.toUrl(s), !u.search {
                    let t = Tab(url: u.url, title: u.url)
                    store.mutate { st in
                        st.tabs[t.id] = t
                        st.spaces[st.spaceIndex(target.spaceId) ?? 0].today.insert(t.id, at: 0)
                        st.moveTab(t.id, to: Target(zone: target.zone, spaceId: target.spaceId, folderId: target.folderId, index: idx))
                    }
                }
            }
        }
        return true
    }
}

/// Dépôt à la fin d'une zone (favoris, épinglés, aujourd'hui) ou sur un espace.
struct ZoneDrop: DropDelegate {
    let zone: Zone
    let spaceId: String?
    @Binding var hot: Bool
    func dropEntered(info: DropInfo) { withAnimation(.easeOut(duration: 0.12)) { hot = true } }
    func dropExited(info: DropInfo) { withAnimation(.easeOut(duration: 0.12)) { hot = false } }
    func performDrop(info: DropInfo) -> Bool {
        hot = false
        DragPayload.read(info) { s in
            withAnimation(.spring(duration: 0.3)) {
                if s.hasPrefix("heon-tab:") {
                    let g = DragPayload.group(String(s.dropFirst(9)))
                    Store.shared.mutate { $0.moveTabs(g, to: Target(zone: zone, spaceId: spaceId, index: zone == .today ? 0 : nil)) }
                    if let sid = spaceId, zone == .today, sid != AppDelegate.shared.focused?.model.spaceId, let sp = Store.shared.space(sid) {
                        AppDelegate.shared.focused?.model.show(T("Déplacé vers {0}", sp.name), seconds: 1.8)
                    }
                }
                if s.hasPrefix("heon-folder:"), zone == .pinned, let sid = spaceId { Store.shared.mutate { _ = $0.moveFolder(String(s.dropFirst(12)), to: Target(zone: .pinned, spaceId: sid)) } }
            }
        }
        return true
    }
}

// MARK: - Sidebar
struct SidebarView: View {
    @Environment(WindowModel.self) var model
    @Environment(Store.self) var store
    @Environment(\.controller) var ctl
    @State private var swipe: CGFloat = 0

    var body: some View {
        let sp = store.space(model.spaceId)
        let theme = SpaceTheme.of(sp)
        VStack(spacing: 0) {
            SidebarTop(theme: theme)
            URLBar(theme: theme).padding(.top, 2).padding(.bottom, 10)
            FavoritesGrid(theme: theme)
            ScrollView(.vertical, showsIndicators: false) {
                ZStack(alignment: .top) {
                    if let sp {
                        SpaceContent(space: sp, theme: theme)
                            .id(sp.id)
                            .transition(.asymmetric(
                                insertion: .offset(x: model.spaceDirection > 0 ? 26 : -26).combined(with: .opacity),
                                removal: .opacity))
                    }
                }
                .offset(x: model.spaceSlide)
                .padding(.bottom, 12)
            }
            .contextMenu { BackgroundMenu() }
            if let mt = model.miniTab, store.tab(mt) != nil, mt != model.activeId {
                MiniPlayer(tabId: mt, theme: theme)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if model.selection.count > 1 {
                SelectionBar(theme: theme).padding(.bottom, 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            SidebarFooter(theme: theme)
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
        .font(.ui(13))
        .foregroundStyle(theme.text)
        .environment(\.colorScheme, theme.dark ? .dark : .light)
        .background(SwipeCatcher { dx, ended in
            // balayage horizontal à deux doigts : espace suivant / précédent
            if ended {
                if abs(swipe) > 60 { ctl?.cycleSpace(swipe < 0 ? 1 : -1) }
                withAnimation(.spring(duration: 0.3)) { model.spaceSlide = 0 }
                swipe = 0
            } else {
                swipe += dx
                model.spaceSlide = max(-40, min(40, swipe * 0.4))
            }
        })
    }
}

/// Rangée du haut : pastilles de la fenêtre, sidebar, extensions, précédent / suivant / recharger.
/// Elle sert aussi à déplacer la fenêtre (double-clic : agrandir).
struct SidebarTop: View {
    @Environment(WindowModel.self) var model
    @Environment(Store.self) var store
    @Environment(\.controller) var ctl
    let theme: SpaceTheme
    var body: some View {
        let rt = ctl?.activeTab.map { WebEngine.shared.runtime($0) }
        HStack(spacing: 1) {
            Spacer().frame(width: model.trafficLights && !model.fullscreen ? 62 : 0)
            ToolButton(icon: "sidebar.left", help: T("Masquer la sidebar (⌘S)"), theme: theme) { AppDelegate.shared.toggleSidebar() }
            ExtensionsMenuButton(theme: theme)
            Spacer()
            ToolButton(icon: "arrow.left", help: T("Précédent (⌘[)"), enabled: rt?.canBack ?? false, theme: theme) { ctl?.activeWebView?.goBack() }
            ToolButton(icon: "arrow.right", help: T("Suivant (⌘])"), enabled: rt?.canForward ?? false, theme: theme) { ctl?.activeWebView?.goForward() }
            ToolButton(icon: (rt?.loading ?? false) ? "xmark" : "arrow.clockwise", help: T("Recharger (⌘R)"), theme: theme) {
                if rt?.loading == true { ctl?.activeWebView?.stopLoading() } else { ctl?.reload() }
            }
        }
        .frame(height: BrowserWindowController.topHeight)
        .background(WindowDragArea())
    }
}

struct ToolButton: View {
    let icon: String
    var help: String = ""
    var enabled = true
    var size: CGFloat = 13
    var theme: SpaceTheme? = nil
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.ui(size, weight: .medium))
                .frame(width: 28, height: 28)
                .foregroundStyle(hover && enabled ? (theme?.text ?? .primary) : (theme?.dim ?? .secondary))
                .background(RoundedRectangle(cornerRadius: 7).fill(hover && enabled ? (theme?.hover ?? Color.primary.opacity(0.08)) : .clear))
                .opacity(enabled ? 1 : 0.35)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .focusEffectDisabled()
        .disabled(!enabled)
        .help(help)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
    }
}

struct ExtensionsMenuButton: View {
    let theme: SpaceTheme
    var body: some View {
        if #available(macOS 15.4, *) { ExtensionsButton(theme: theme) }
        else { ToolButton(icon: "puzzlepiece.extension", help: T("Extensions"), theme: theme) { Panels.show(.extensions) } }
    }
}

// MARK: Barre d'adresse (dans la sidebar, comme avant)
struct URLBar: View {
    @Environment(WindowModel.self) var model
    @Environment(Store.self) var store
    @Environment(\.controller) var ctl
    let theme: SpaceTheme
    @State private var hover = false
    @State private var copied = false
    @State private var controlCenter = false

    var body: some View {
        let tab = store.tab(model.activeId)
        let url = URL(string: tab?.url ?? "")
        let rt = model.activeId.map { WebEngine.shared.runtime($0) }
        HStack(spacing: 7) {
            if let tab {
                Button { controlCenter.toggle() } label: {
                    Image(systemName: url?.scheme == "http" ? "exclamationmark.triangle.fill" : (rt?.secure == false ? "lock.open" : "slider.horizontal.3"))
                        .font(.ui(11, weight: .semibold))
                        .foregroundStyle(url?.scheme == "http" ? Color.orange : theme.dim)
                        .frame(width: 16, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).focusable(false).focusEffectDisabled()
                .help(T("Centre de contrôle du site"))
                .popover(isPresented: $controlCenter, arrowEdge: .trailing) { ControlCenter(tabId: model.activeId ?? "") }
                HStack(spacing: 0) {
                    Text(host(url, tab.url)).fontWeight(.medium).foregroundStyle(theme.text).lineLimit(1).layoutPriority(2)
                    Text(path(url)).foregroundStyle(theme.dim).lineLimit(1).truncationMode(.tail).layoutPriority(1)
                    Spacer(minLength: 0)
                }
                if let u = url, store.zoomLevel(for: u.absoluteString) != 0 {
                    Text("\(Int(round(pow(1.2, store.zoomLevel(for: u.absoluteString)) * 100))) %").font(.ui(10.5, weight: .medium)).foregroundStyle(theme.dim)
                        .onTapGesture { AppDelegate.shared.zoom(0) }.help(T("Remettre à 100 % (⌘0)"))
                }
                if tab.url.hasPrefix("http") {
                    Button {
                        AppDelegate.shared.copyURL()
                        withAnimation(.easeOut(duration: 0.15)) { copied = true }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { withAnimation { copied = false } }
                        Tips.shown("copy")
                    } label: {
                        Image(systemName: copied ? "checkmark" : "link").font(.ui(11, weight: .semibold))
                            .frame(width: 24, height: 24).contentShape(Rectangle())
                            .foregroundStyle(copied || hover ? theme.text : theme.dim)
                            .opacity(hover || copied ? 1 : 0.55)
                    }
                    .buttonStyle(.plain).focusable(false).focusEffectDisabled()
                    .padding(.trailing, -5)
                    .help(T("Copier le lien (⇧⌘C)"))
                }
            } else {
                Image(systemName: "magnifyingglass").font(.ui(11, weight: .semibold))
                Text(T("Rechercher ou saisir une URL"))
                Spacer()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .foregroundStyle(theme.dim)
        .background(RoundedRectangle(cornerRadius: 9).fill(hover ? theme.active : theme.hover))
        .contentShape(RoundedRectangle(cornerRadius: 9))
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
        .onTapGesture { tab == nil ? AppDelegate.shared.newTab() : AppDelegate.shared.editURL() }
        .help(T("Ouvrir une adresse (⌘L)"))
    }

    func host(_ u: URL?, _ raw: String) -> String {
        if u?.scheme == "heon-ai" { return T("Héon IA") }
        guard let u, let h = u.host else { return raw == "about:blank" ? T("Nouvel onglet") : raw }
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }
    func path(_ u: URL?) -> String {
        guard let u, u.scheme?.hasPrefix("http") == true else { return "" }
        let p = u.path == "/" ? "" : (u.path.removingPercentEncoding ?? u.path)
        return p + (u.query.map { "?" + $0 } ?? "")
    }
}

// MARK: Favoris
struct FavoritesGrid: View {
    @Environment(Store.self) var store
    @Environment(WindowModel.self) var model
    let theme: SpaceTheme
    @State private var hot = false
    var body: some View {
        let favs = store.state.favorites
        if !favs.isEmpty {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 4), spacing: 7) {
                ForEach(Array(favs.enumerated()), id: \.element) { i, id in FavoriteTile(id: id, index: i, theme: theme) }
            }
            .padding(.bottom, 10)
            .background(RoundedRectangle(cornerRadius: 10).fill(hot ? theme.hover : .clear))
            .onDrop(of: [.text], delegate: ZoneDrop(zone: .fav, spaceId: nil, hot: $hot))
        } else if model.draggingTab != nil {
            RoundedRectangle(cornerRadius: 10).strokeBorder(theme.line, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                .frame(height: 44)
                .overlay(Text(T("Déposer ici pour ajouter aux favoris")).font(.ui(11)).foregroundStyle(theme.dim))
                .background(RoundedRectangle(cornerRadius: 10).fill(hot ? theme.hover : .clear))
                .padding(.bottom, 10)
                .onDrop(of: [.text], delegate: ZoneDrop(zone: .fav, spaceId: nil, hot: $hot))
        }
    }
}

struct FavoriteTile: View {
    @Environment(Store.self) var store
    @Environment(\.controller) var ctl
    @Environment(WindowModel.self) var model
    let id: String
    let index: Int
    let theme: SpaceTheme
    @State private var hover = false
    @State private var indicator = 99
    var body: some View {
        let active = model.activeId == id
        let rt = WebEngine.shared.runtime(id)
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(active || hover ? theme.active : theme.hover)
                .shadow(color: .black.opacity(active ? 0.14 : 0), radius: 1.5, y: 1)
            FaviconView(tabId: id, size: 20).opacity(WebEngine.shared.existing(id) == nil && !active ? 0.82 : 1)
            if rt.loading && !rt.warm && WebEngine.shared.existing(id) != nil { ProgressView().controlSize(.small).scaleEffect(0.8) }
            if rt.playing || rt.muted {
                Image(systemName: rt.muted ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.ui(8)).foregroundStyle(theme.dim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(4)
            }
        }
        .frame(height: 44)
        .overlay(alignment: indicator == -1 ? .leading : .trailing) {
            if indicator == -1 || indicator == 1 { Capsule().fill(theme.text).frame(width: 2).offset(x: indicator == -1 ? -4 : 4) }
        }
        .contentShape(Rectangle())
        .onTapGesture { ctl?.select(id) }
        .onHover { h in
            withAnimation(.easeOut(duration: 0.12)) { hover = h }
            // au survol, la page se prépare en arrière-plan (ouverture instantanée au clic) — sans aperçu affiché
            if h {
                if WebEngine.shared.existing(id) == nil { DispatchQueue.main.asyncAfter(deadline: .now() + 0.11) { if hover { WebEngine.shared.warm(id) } } }
            }
        }
        .help(store.tab(id)?.title ?? "")
        .onDrag { DragPayload.tab(id) }
        .overlay { if indicator == 2 { SplitDropMark(color: theme.text, radius: 10) } }
        .onDrop(of: [.text], delegate: RowDrop(target: (.fav, nil, nil, index), splitTab: id, indicator: $indicator, height: 44))
        .contextMenu { TabMenu(id: id) }
    }
}

struct TabPreview: View {
    @Environment(Store.self) var store
    let id: String
    var body: some View {
        let rt = WebEngine.shared.runtime(id)
        VStack(alignment: .leading, spacing: 6) {
            Text(store.label(id)).font(.headline).lineLimit(1)
            Text(URLs.hostOf(store.tab(id)?.url ?? "")).font(.caption).foregroundStyle(.secondary)
            if let img = rt.thumbnail {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).frame(width: 320).clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                PreviewWeb(id: id).frame(width: 320, height: 210).clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(10)
    }
}

/// Aperçu en direct : capture de la page chargée en arrière-plan.
struct PreviewWeb: View {
    let id: String
    @State private var img: NSImage?
    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let img { Image(nsImage: img).resizable().aspectRatio(contentMode: .fill) } else { ProgressView().controlSize(.small) }
        }
        .task {
            for _ in 0..<15 {
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard let v = WebEngine.shared.existing(id), !v.isLoading, v.window == nil else { continue }
                let c = WKSnapshotConfiguration()
                c.snapshotWidth = 640
                // une page hors fenêtre ne se dessine pas : rendu en PDF de la partie visible
                if let d = try? await v.pdf(configuration: WKPDFConfiguration()), let rep = NSPDFImageRep(data: d) {
                    let size = NSSize(width: 640, height: 420)
                    img = NSImage(size: size, flipped: false) { r in rep.draw(in: NSRect(x: 0, y: r.height - rep.bounds.height * 640 / max(1, rep.bounds.width), width: 640, height: rep.bounds.height * 640 / max(1, rep.bounds.width))); return true }
                }
                break
            }
        }
    }
}

// MARK: Contenu d'un espace
struct SpaceContent: View {
    @Environment(Store.self) var store
    @Environment(\.controller) var ctl
    @Environment(WindowModel.self) var model
    let space: Space
    let theme: SpaceTheme
    @State private var hotPinned = false
    @State private var hotToday = false
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 7) {
                if !space.emoji.isEmpty { Text(space.emoji).font(.ui(14)) }
                Text(space.name).font(.ui(12.5, weight: .semibold)).lineLimit(1)
                if space.isPrivate { Image(systemName: "eye.slash").font(.ui(10)).foregroundStyle(theme.dim) }
                if space.isolated { Image(systemName: "person.crop.circle").font(.ui(10)).foregroundStyle(theme.dim).help(T("Profil séparé")) }
                Spacer()
            }
            .opacity(0.85)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { AppDelegate.shared.editSpace(space.id) }
            .contextMenu { SpaceMenu(spaceId: space.id) }

            NodeList(nodes: space.pinned, spaceId: space.id, folderId: nil, depth: 0, theme: theme)
            Group {
                if space.pinned.isEmpty {
                    Text(T("Glisse un onglet ici pour l’épingler")).font(.ui(11.5)).foregroundStyle(theme.dim)
                        .frame(maxWidth: .infinity).padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(theme.line, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                        .padding(.vertical, 2)
                } else { Color.clear.frame(height: 6) }
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(hotPinned ? theme.hover : .clear))
            .onDrop(of: [.text], delegate: ZoneDrop(zone: .pinned, spaceId: space.id, hot: $hotPinned))

            // séparateur « Aujourd'hui » (Effacer : archive les onglets du jour, avec annulation)
            HStack(spacing: 8) {
                Rectangle().fill(theme.line).frame(height: 1)
                if !space.today.isEmpty {
                    Button(T("Effacer")) { AppDelegate.shared.clearToday(space.id) }
                        .buttonStyle(.plain).font(.ui(11)).foregroundStyle(theme.dim)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .opacity(hover ? 1 : 0)
                        .help(T("Archiver les onglets du jour"))
                }
            }
            .padding(.horizontal, 10).frame(height: 24).padding(.vertical, 2)

            NewTabRow(theme: theme)
            TodayList(space: space, theme: theme)
            StashList(space: space, theme: theme)
            if !space.isPrivate { NotesSection(space: space, theme: theme) }
            Color.clear.frame(height: 60)
                .contentShape(Rectangle())
                .background(RoundedRectangle(cornerRadius: 8).fill(hotToday ? theme.hover : .clear))
                .onDrop(of: [.text], delegate: ZoneDrop(zone: .today, spaceId: space.id, hot: $hotToday))
        }
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
    }
}

struct NewTabRow: View {
    let theme: SpaceTheme
    @State private var hover = false
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "plus").font(.ui(12, weight: .medium)).frame(width: 16)
            Text(T("Nouvel onglet"))
            Spacer()
        }
        .foregroundStyle(hover ? theme.text : theme.dim)
        .padding(.leading, 10).padding(.trailing, 5).frame(height: UI.row)
        .background(RoundedRectangle(cornerRadius: 8).fill(hover ? theme.hover : .clear))
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.1)) { hover = h } }
        .onTapGesture { AppDelegate.shared.newTab(); Tips.used("newTab") }
    }
}

struct TodayList: View {
    @Environment(Store.self) var store
    let space: Space
    let theme: SpaceTheme
    var body: some View {
        // groupes d'onglets : les onglets consécutifs du même groupe sous un en-tête
        let ids = space.today
        ForEach(Array(ids.enumerated()), id: \.element) { i, id in
            let g = store.tab(id)?.group
            if let g, !g.isEmpty, i == 0 || store.tab(ids[i - 1])?.group != g {
                GroupHeader(name: g, spaceId: space.id, theme: theme)
            }
            TabRow(id: id, zone: .today, spaceId: space.id, folderId: nil, index: i, depth: (g?.isEmpty ?? true) ? 0 : 1, theme: theme)
                .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }
}

/// Carnet de l'espace : notes libres ; on y dépose un lien ou un texte (glisser, ou clic droit › Ajouter aux notes).
struct NotesSection: View {
    @Environment(Store.self) var store
    @Environment(WindowModel.self) var model
    let space: Space
    let theme: SpaceTheme
    @State private var hot = false
    var body: some View {
        let text = Binding<String>(
            get: { store.space(space.id)?.notes ?? "" },
            set: { v in store.mutate { s in if let i = s.spaceIndex(space.id) { s.spaces[i].notes = v } } })
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right").font(.ui(9, weight: .bold)).rotationEffect(.degrees(model.notesOpen ? 90 : 0))
                Text(T("Notes")).font(.ui(11, weight: .semibold))
                if !model.notesOpen, !text.wrappedValue.isEmpty {
                    Text(text.wrappedValue.split(separator: "\n").first.map(String.init) ?? "").font(.ui(11)).lineLimit(1)
                }
                Spacer()
            }
            .foregroundStyle(theme.dim)
            .padding(.horizontal, 10).frame(height: 24)
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { model.notesOpen.toggle() } }
            if model.notesOpen {
                ZStack(alignment: .topLeading) {
                    if text.wrappedValue.isEmpty {
                        Text(T("Écris ici, ou glisse un lien ou un texte…")).font(.ui(12.5)).foregroundStyle(theme.dim)
                            .padding(.horizontal, 9).padding(.vertical, 8).allowsHitTesting(false)
                    }
                    TextEditor(text: text)
                        .font(.ui(12.5))
                        .scrollContentBackground(.hidden)
                        .foregroundStyle(theme.text)
                        .padding(4)
                }
                .frame(minHeight: 90, maxHeight: 260)
                .background(RoundedRectangle(cornerRadius: 9).fill(hot ? theme.active : theme.hover))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(theme.line))
                .padding(.horizontal, 6)
                .onDrop(of: [.url, .text], isTargeted: $hot) { providers in
                    for p in providers {
                        _ = p.loadObject(ofClass: NSString.self) { s, _ in
                            guard var t = (s as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return }
                            if t.hasPrefix("heon-tab:"), let tab = Store.shared.tab(String(t.dropFirst(9))) { t = "\(tab.title) \(tab.url)" }
                            DispatchQueue.main.async { AppDelegate.shared.addToNotes(t, spaceId: space.id) }
                        }
                    }
                    return true
                }
            }
        }
        .padding(.top, 8)
    }
}

/// Onglets mis de côté (de cet espace) : un clic les rouvre tous.
struct StashList: View {
    @Environment(Store.self) var store
    @Environment(\.controller) var ctl
    let space: Space
    let theme: SpaceTheme
    @State private var open = true
    var body: some View {
        let list = store.state.stashes.filter { $0.spaceId == space.id || (store.space($0.spaceId) == nil && space.id == store.state.spaces.first?.id) }
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.ui(9, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0))
                    Text(T("Mis de côté")).font(.ui(11, weight: .semibold))
                    Text("\(list.count)").font(.ui(11)).foregroundStyle(theme.dim)
                    Spacer()
                }
                .foregroundStyle(theme.dim)
                .padding(.horizontal, 10).frame(height: 24)
                .contentShape(Rectangle())
                .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } }
                if open { ForEach(list) { st in StashRow(stash: st, theme: theme) } }
            }
            .padding(.top, 8)
        }
    }
}

struct StashRow: View {
    @Environment(Store.self) var store
    @Environment(\.controller) var ctl
    let stash: Stash
    let theme: SpaceTheme
    @State private var hover = false
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "tray.full").font(.ui(12)).frame(width: 16)
            Text(stash.name).lineLimit(1)
            Spacer(minLength: 4)
            Text(hover ? T("Rouvrir") : "\(stash.items.count)").font(.ui(11)).foregroundStyle(theme.dim)
        }
        .padding(.leading, 10).padding(.trailing, 8).frame(height: UI.row - 2)
        .background(RoundedRectangle(cornerRadius: 8).fill(hover ? theme.hover : .clear))
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.1)) { hover = h } }
        .onTapGesture { ctl?.restoreStash(stash.id) }
        .help(stash.items.map(\.title).prefix(8).joined(separator: "\n"))
        .contextMenu {
            Button(T("Rouvrir les {0} onglets", stash.items.count)) { ctl?.restoreStash(stash.id) }
            Button(T("Copier les {0} liens", stash.items.count)) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(stash.items.map(\.url).joined(separator: "\n"), forType: .string)
            }
            Divider()
            Button(T("Supprimer"), role: .destructive) { withAnimation { store.mutate { s in s.stashes.removeAll { $0.id == stash.id } } } }
        }
    }
}

/// Plusieurs onglets sélectionnés (⌘ clic / ⇧ clic) : les actions à portée de main.
struct SelectionBar: View {
    @Environment(WindowModel.self) var model
    @Environment(Store.self) var store
    @Environment(\.controller) var ctl
    let theme: SpaceTheme
    var body: some View {
        let ids = Array(model.selection)
        HStack(spacing: 2) {
            Text(T("{0} onglets", ids.count)).font(.ui(12, weight: .semibold)).padding(.leading, 8)
            Spacer(minLength: 4)
            bar("pin", T("Épingler")) {
                store.mutate { s in for id in ids where s.locate(id)?.zone == .today { s.moveTab(id, to: Target(zone: .pinned, spaceId: s.spaceOf(id))) } }
                model.selection = []
            }
            bar("folder.badge.plus", T("Nouveau dossier avec ces onglets")) {
                let sid = model.spaceId
                store.mutate { s in
                    let f = Folder(name: T("Nouveau dossier"))
                    guard let si = s.spaceIndex(sid) else { return }
                    s.spaces[si].pinned.insert(.folder(f), at: 0)
                    for id in ids { s.moveTab(id, to: Target(zone: .pinned, spaceId: sid, folderId: f.id)) }
                }
                model.selection = []
            }
            bar("tray.and.arrow.down", T("Mettre de côté")) { ctl?.stashMany(ids) }
            bar("xmark.bin", T("Fermer")) { ctl?.closeMany(ids) }
            bar("xmark", T("Tout désélectionner (Échap)")) { model.selection = [] }
        }
        .frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 10).fill(theme.hover))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(theme.line))
    }
    private func bar(_ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.ui(12, weight: .medium)).frame(width: 28, height: 28).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(help)
    }
}

struct GroupHeader: View {
    @Environment(Store.self) var store
    let name: String
    let spaceId: String
    let theme: SpaceTheme
    @State private var hover = false
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "square.stack").font(.ui(10))
            Text(name).font(.ui(11, weight: .semibold)).lineLimit(1)
            Spacer()
            if hover {
                Button { ungroup() } label: { Image(systemName: "xmark").font(.ui(9, weight: .bold)) }
                    .buttonStyle(.plain).help(T("Dégrouper"))
            }
        }
        .foregroundStyle(theme.dim)
        .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 2)
        .onHover { hover = $0 }
        .contextMenu {
            Button(T("Renommer le groupe…")) {
                if let n = AppDelegate.prompt(T("Nom du groupe"), value: name) { store.mutate { s in for (k, t) in s.tabs where t.group == name { s.tabs[k]?.group = n } } }
            }
            Button(T("Fermer les onglets du groupe")) {
                for id in store.space(spaceId)?.today ?? [] where store.tab(id)?.group == name { AppDelegate.shared.focused?.close(id) }
            }
            Button(T("Dégrouper")) { ungroup() }
        }
    }
    func ungroup() { store.mutate { s in for (k, t) in s.tabs where t.group == name { s.tabs[k]?.group = nil } } }
}

struct NodeList: View {
    let nodes: [Node]
    let spaceId: String
    let folderId: String?
    let depth: Int
    let theme: SpaceTheme
    var body: some View {
        ForEach(Array(nodes.enumerated()), id: \.element.id) { i, n in
            switch n {
            case .tab(let id): TabRow(id: id, zone: .pinned, spaceId: spaceId, folderId: folderId, index: i, depth: depth, theme: theme)
            case .folder(let f): FolderRow(folder: f, spaceId: spaceId, parentId: folderId, index: i, depth: depth, theme: theme)
            }
        }
    }
}

struct FolderRow: View {
    @Environment(Store.self) var store
    let folder: Folder
    let spaceId: String
    let parentId: String?
    let index: Int
    let depth: Int
    let theme: SpaceTheme
    @State private var hover = false
    @State private var indicator = 99
    @State private var renaming = false
    @State private var name = ""
    @FocusState private var nameFocused: Bool

    var icon: String {
        switch folder.live?.kind {
        case "github": return "arrow.triangle.pull"
        case "rss": return "dot.radiowaves.up.forward"
        case "youtube": return "play.rectangle"
        default: return folder.open ? "folder" : "folder.fill"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 9) {
                Image(systemName: "chevron.right").font(.ui(9, weight: .bold)).foregroundStyle(theme.dim)
                    .rotationEffect(.degrees(folder.open ? 90 : 0)).frame(width: 10).padding(.leading, -4)
                Image(systemName: icon).font(.ui(12)).foregroundStyle(theme.dim).frame(width: 16)
                if renaming {
                    TextField("", text: $name).textFieldStyle(.plain)
                        .padding(.horizontal, 6).frame(height: 22)
                        .background(RoundedRectangle(cornerRadius: 6).fill(theme.hover))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(theme.focus, lineWidth: 1))
                        .foregroundStyle(theme.text)
                        .focused($nameFocused)
                        .onAppear { DispatchQueue.main.async { nameFocused = true } }
                        .onChange(of: nameFocused) { _, f in if !f && renaming { commitRename() } }
                        .onSubmit { commitRename() }.onExitCommand { renaming = false }
                } else {
                    Text(folder.name).lineLimit(1)
                }
                if let live = folder.live, live.error != nil { Image(systemName: "exclamationmark.triangle").font(.ui(9)).help(live.error ?? "") }
                Spacer()
                if folder.live != nil && hover {
                    Button { LiveFolders.shared.refresh(folder.id, force: true) } label: { Image(systemName: "arrow.clockwise").font(.ui(9)) }.buttonStyle(.plain)
                }
                if !folder.open { Text("\(tabIds(in: folder.children).count)").font(.ui(11)).foregroundStyle(theme.dim).padding(.trailing, 6) }
            }
            .padding(.leading, 10 + CGFloat(depth) * 12).padding(.trailing, 5)
            .frame(height: UI.row)
            .background(RoundedRectangle(cornerRadius: 8).fill(hover ? theme.hover : .clear))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(theme.focus, lineWidth: indicator == 0 ? 1.5 : 0))
            .overlay(alignment: indicator == -1 ? .top : .bottom) { if indicator == -1 || indicator == 1 { Capsule().fill(theme.text).frame(height: 2).padding(.horizontal, 4) } }
            .contentShape(Rectangle())
            .onHover { h in withAnimation(.easeOut(duration: 0.1)) { hover = h } }
            .onTapGesture {
                withAnimation(.easeOut(duration: 0.22)) {
                    store.mutate { s in if let i = s.spaceIndex(spaceId) { mutateFolder(&s.spaces[i].pinned, id: folder.id) { $0.open.toggle() } } }
                }
            }
            .onDrag { DragPayload.folder(folder.id) }
            .onDrop(of: [.text], delegate: RowDrop(target: (.pinned, spaceId, parentId, index), intoFolder: folder.id, indicator: $indicator, height: 34))
            .contextMenu {
                Button(T("Renommer")) { name = folder.name; renaming = true }
                Button(T("Nouveau sous-dossier")) {
                    store.mutate { s in mutateFolder(&s.spaces[s.spaceIndex(spaceId)!].pinned, id: folder.id) { $0.children.insert(.folder(Folder(name: T("Nouveau dossier"))), at: 0); $0.open = true } }
                }
                if folder.live != nil {
                    Button(T("Rafraîchir")) { LiveFolders.shared.refresh(folder.id, force: true) }
                    Button(T("Ne plus mettre à jour (garder les onglets)")) { store.mutate { s in mutateFolder(&s.spaces[s.spaceIndex(spaceId)!].pinned, id: folder.id) { $0.live = nil } } }
                }
                Divider()
                Button(T("Ouvrir tous les onglets")) { for id in tabIds(in: folder.children) { WebEngine.shared.view(for: id, hold: true) } }
                Button(T("Supprimer le dossier (garder ses onglets)")) { AppDelegate.shared.deleteFolder(folder.id, keepTabs: true) }
                Button(T("Supprimer le dossier et ses onglets"), role: .destructive) { AppDelegate.shared.deleteFolder(folder.id, keepTabs: false) }
            }
            if folder.open {
                VStack(alignment: .leading, spacing: 1) {
                    NodeList(nodes: folder.children, spaceId: spaceId, folderId: folder.id, depth: depth + 1, theme: theme)
                }
                .transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
    }
    func commitRename() {
        renaming = false
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        store.mutate { s in mutateFolder(&s.spaces[s.spaceIndex(spaceId)!].pinned, id: folder.id) { $0.name = n } }
    }
}

struct TabRow: View {
    @Environment(Store.self) var store
    @Environment(\.controller) var ctl
    @Environment(WindowModel.self) var model
    let id: String
    let zone: Zone
    let spaceId: String
    let folderId: String?
    let index: Int
    let depth: Int
    let theme: SpaceTheme
    @State private var hover = false
    @State private var indicator = 99
    @State private var renaming = false
    @State private var name = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        let tab = store.tab(id)
        let rt = WebEngine.shared.runtime(id)
        let split = store.state.split
        let inSplit = split.map { ($0.a == id || $0.b == id) && (model.activeId == $0.a || model.activeId == $0.b) } ?? false
        let active = model.activeId == id || inSplit
        let selected = model.selection.contains(id)
        // préparé au survol / au lancement mais jamais affiché : toujours montré en veille (comme avant)
        let asleep = WebEngine.shared.existing(id) == nil || WebEngine.shared.runtime(id).warm
        let drifted = zone == .pinned && tab?.pinnedUrl != nil && !URLs.sameish(tab?.pinnedUrl ?? "", tab?.url ?? "")
        HStack(spacing: 9) {
            ZStack {
                if rt.loading && !asleep { Spinner(color: theme.text, track: theme.line) } else { FaviconView(tabId: id, size: 16) }
            }
            .frame(width: 16, height: 16)
            if renaming {
                // renommer : couleurs de la sidebar ; cliquer ailleurs valide (le champ ne reste jamais ouvert tout seul)
                TextField("", text: $name).textFieldStyle(.plain)
                    .padding(.horizontal, 6).frame(height: 22)
                    .background(RoundedRectangle(cornerRadius: 6).fill(theme.hover))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(theme.focus, lineWidth: 1))
                    .foregroundStyle(theme.text)
                    .focused($nameFocused)
                    .onAppear { DispatchQueue.main.async { nameFocused = true } }
                    .onChange(of: nameFocused) { _, f in if !f && renaming { commit() } }
                    .onSubmit { commit() }.onExitCommand { renaming = false }
            } else {
                Text(store.label(id)).lineLimit(1)
                    .opacity(asleep && !hover && !active ? 0.78 : 1)
            }
            Spacer(minLength: 2)
            if rt.playing || rt.muted {
                Button { WebEngine.shared.setMuted(id, !rt.muted) } label: {
                    Image(systemName: rt.muted ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.ui(10)).foregroundStyle(theme.dim)
                }.buttonStyle(.plain).help(rt.muted ? T("Remettre le son") : T("Couper le son"))
            }
            if rt.camera || rt.microphone { Image(systemName: rt.camera ? "video.fill" : "mic.fill").font(.ui(10)).foregroundStyle(.red) }
            if drifted && (hover || active) {
                RowAction(icon: "arrow.uturn.backward", help: T("Revenir à l’adresse épinglée"), theme: theme) {
                    if let p = tab?.pinnedUrl, let u = URL(string: p) { WebEngine.shared.view(for: id)?.load(URLRequest(url: u)); ctl?.select(id) }
                }
            }
            if inSplit { Image(systemName: "rectangle.split.2x1").font(.ui(10)).foregroundStyle(theme.dim) }
            if hover && (zone == .today || !asleep) {
                RowAction(icon: zone == .today ? "xmark" : "minus", help: zone == .today ? T("Fermer (⌘W)") : T("Mettre en veille"), theme: theme) {
                    withAnimation(.easeOut(duration: 0.18)) { ctl?.close(id) }
                    Tips.used("closeTab")
                }
            }
        }
        .padding(.leading, 10 + CGFloat(depth) * 12).padding(.trailing, 5)
        .frame(height: UI.row)
        .background(
            RoundedRectangle(cornerRadius: 8).fill(active || selected ? theme.active : hover ? theme.hover : .clear)
                .shadow(color: .black.opacity(active ? 0.12 : 0), radius: 1, y: 1)
        )
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(theme.focus, lineWidth: selected && !active ? 1.5 : 0))
        .overlay(alignment: indicator == -1 ? .top : .bottom) {
            if indicator == -1 || indicator == 1 { Capsule().fill(theme.text).frame(height: 2).padding(.horizontal, 4).offset(y: indicator == -1 ? -1 : 1) }
        }
        .contentShape(Rectangle())
        .onHover { h in
            withAnimation(.easeOut(duration: 0.1)) { hover = h }
            // onglet en veille réveillé au survol (son coupé jusqu'à l'affichage)
            if h && asleep { DispatchQueue.main.asyncAfter(deadline: .now() + 0.11) { if hover { WebEngine.shared.warm(id) } } }
        }
        // pas de renommage au double-clic : deux clics rapides pour changer d'onglet l'ouvraient sans le vouloir
        // (renommer : clic droit › Renommer…)
        .simultaneousGesture(TapGesture().onEnded { click() })
        .onDrag { DragPayload.tab(id) }
        .overlay { if indicator == 2 { SplitDropMark(color: theme.text, radius: 8) } }
        .onDrop(of: [.text], delegate: RowDrop(target: (zone, spaceId, folderId, index), splitTab: id, indicator: $indicator, height: 34))
        .contextMenu {
            if model.selection.count > 1 && model.selection.contains(id) { MultiTabMenu(ids: Array(model.selection)) }
            else { TabMenu(id: id, rename: { name = store.label(id); renaming = true }) }
        }
    }

    /// Clic : ouvre ; ⌘ clic : ajoute / retire de la sélection ; ⇧ clic : sélection d'une plage.
    func click() {
        let mods = NSEvent.modifierFlags
        if mods.contains(.command) {
            if model.selection.isEmpty, let a = model.activeId { model.selection.insert(a) }
            if model.selection.contains(id) { model.selection.remove(id) } else { model.selection.insert(id) }
            model.anchor = id
            return
        }
        if mods.contains(.shift) {
            let order = store.state.visibleOrder()
            let from = model.anchor ?? model.activeId ?? id
            if let a = order.firstIndex(of: from), let b = order.firstIndex(of: id) {
                model.selection = Set(order[min(a, b)...max(a, b)])
            }
            return
        }
        model.anchor = id
        ctl?.select(id)
    }

    func commit() {
        renaming = false
        let n = name.trimmingCharacters(in: .whitespaces)
        store.mutate { s in s.tabs[id]?.customTitle = n.isEmpty ? nil : n }
    }
}

struct RowAction: View {
    let icon: String
    let help: String
    let theme: SpaceTheme
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.ui(10, weight: .bold))
                .frame(width: 22, height: 22)
                .foregroundStyle(hover ? theme.text : theme.dim)
                .background(RoundedRectangle(cornerRadius: 6).fill(hover ? theme.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false).focusEffectDisabled()
        .help(help)
        .onHover { hover = $0 }
    }
}

/// Petit indicateur de chargement (comme avant).
struct Spinner: View {
    let color: Color
    let track: Color
    @State private var spin = false
    var body: some View {
        ZStack {
            Circle().stroke(track, lineWidth: 2)
            Circle().trim(from: 0, to: 0.25).stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(spin ? 360 : 0))
        }
        .frame(width: 14, height: 14)
        .onAppear { withAnimation(.linear(duration: 0.7).repeatForever(autoreverses: false)) { spin = true } }
    }
}

struct FaviconView: View {
    @Environment(Store.self) var store
    let tabId: String
    var size: CGFloat = 16
    @State private var loaded: NSImage?
    var body: some View {
        let rt = WebEngine.shared.runtime(tabId)
        let url = store.tab(tabId)?.favicon ?? ""
        Group {
            if let img = rt.favicon ?? loaded {
                Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                let host = URLs.hostOf(store.tab(tabId)?.url ?? "")
                RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.12))
                    .overlay(Text(host.first.map { String($0).uppercased() } ?? "•").font(.system(size: size * 0.6, weight: .bold)).foregroundStyle(.secondary))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size > 18 ? 5 : 3))
        .task(id: url) {
            guard rt.favicon == nil else { return }
            let u = url.isEmpty ? URLs.faviconFor(store.tab(tabId)?.url ?? "") : url
            Favicons.shared.image(for: u) { img in
                if let img { loaded = img } else { Favicons.shared.image(for: URLs.faviconFor(store.tab(tabId)?.url ?? "")) { loaded = $0 } }
            }
        }
    }
}

// MARK: Menus contextuels
struct TabMenu: View {
    @Environment(Store.self) var store
    @Environment(\.controller) var ctl
    let id: String
    var rename: (() -> Void)? = nil
    var body: some View {
        let loc = store.state.locate(id)
        let t = store.tab(id)
        let url = t?.url ?? ""
        let others = store.state.spaces.filter { !$0.isPrivate && $0.id != (loc?.spaceId ?? store.state.activeSpaceId) }
        if Store.shared.settings.splitView { Button(T("Ouvrir en split view")) { AppDelegate.shared.split(with: id) }.disabled(ctl?.activeTab == nil || ctl?.activeTab == id) }
        Divider()
        Button(loc?.zone == .today ? T("Épingler") : T("Désépingler")) { withAnimation(.spring(duration: 0.3)) { store.togglePin(id) } }
        Button(loc?.zone == .fav ? T("Retirer des favoris") : T("Ajouter aux favoris")) {
            withAnimation(.spring(duration: 0.3)) {
                if loc?.zone == .fav { store.mutate { $0.moveTab(id, to: Target(zone: .pinned, spaceId: store.state.activeSpaceId)) } }
                else { store.mutate { $0.moveTab(id, to: Target(zone: .fav)) } }
            }
        }
        if let p = t?.pinnedUrl, !URLs.sameish(p, url) {
            Button(T("Garder cette page comme URL épinglée")) { store.update(id) { $0.pinnedUrl = url }; store.mutate { _ in } }
        }
        if !others.isEmpty && loc?.zone != .fav {
            Menu(T("Déplacer vers")) {
                ForEach(others) { sp in
                    Button((sp.emoji.isEmpty ? "" : sp.emoji + "  ") + sp.name) { AppDelegate.shared.moveTabs([id], to: sp.id) }
                }
            }
        }
        if loc?.zone == .today {
            Menu(T("Groupe")) {
                let groups = Set(store.state.tabs.values.compactMap(\.group)).sorted()
                ForEach(groups, id: \.self) { g in Button(g) { store.mutate { $0.tabs[id]?.group = g } } }
                Button(T("Nouveau groupe…")) { if let n = AppDelegate.prompt(T("Nom du groupe"), value: ""), !n.isEmpty { store.mutate { $0.tabs[id]?.group = n } } }
                if store.tab(id)?.group != nil { Button(T("Retirer du groupe")) { store.mutate { $0.tabs[id]?.group = nil } } }
            }
        }
        Divider()
        if let rename { Button(T("Renommer…")) { rename() } }
        if t?.customTitle != nil { Button(T("Remettre le titre de la page")) { store.mutate { $0.tabs[id]?.customTitle = nil } } }
        Button(T("Dupliquer")) { ctl?.open(url, background: true, after: id) }
        Button(T("Copier le lien")) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(URLs.shareable(url), forType: .string) }
        let rt = WebEngine.shared.runtime(id)
        if WebEngine.shared.existing(id) != nil {
            Button(rt.muted ? T("Réactiver le son") : T("Couper le son")) { WebEngine.shared.setMuted(id, !rt.muted) }
            Button(T("Mettre en veille")) { WebEngine.shared.destroy(id); if ctl?.activeTab == id { ctl?.select(nil) } }
        }
        Divider()
        // onglets du jour du même site dans cet espace (épinglés et favoris jamais touchés)
        let host = URLs.hostOf(url)
        let sameSite = loc?.zone == .today && !host.isEmpty
            ? (store.space(loc?.spaceId)?.today ?? []).filter { URLs.hostOf(store.tab($0)?.url ?? "") == host } : []
        if sameSite.count > 1 {
            Button(T("Fermer les {0} onglets de {1}", sameSite.count, host), role: .destructive) { ctl?.closeMany(sameSite) }
        }
        if loc?.zone == .today { Button(T("Archiver")) { if ctl?.activeTab == id { ctl?.select(nil) }; WebEngine.shared.forget(id); store.archive(id) } }
        Button(loc?.zone == .today ? T("Fermer") : T("Supprimer"), role: .destructive) {
            if loc?.zone == .today { ctl?.close(id) } else { if ctl?.activeTab == id { ctl?.select(nil) }; WebEngine.shared.forget(id); store.close(id) }
        }
    }
}

/// Menu de plusieurs onglets sélectionnés (⌘ clic / ⇧ clic).
struct MultiTabMenu: View {
    @Environment(Store.self) var store
    @Environment(\.controller) var ctl
    let ids: [String]
    var body: some View {
        let n = ids.count
        let locs = ids.compactMap { store.state.locate($0) }
        let others = store.state.spaces.filter { !$0.isPrivate && $0.id != store.state.activeSpaceId }
        if n == 2 && Store.shared.settings.splitView { Button(T("Ouvrir côte à côte (split view)")) { AppDelegate.shared.split(ids[0], ids[1]); ctl?.model.selection = [] }; Divider() }
        if locs.contains(where: { $0.zone == .today }) {
            Button(T("Épingler les {0} onglets", n)) { store.mutate { s in for id in ids where s.locate(id)?.zone == .today { s.moveTab(id, to: Target(zone: .pinned, spaceId: s.spaceOf(id))) } }; ctl?.model.selection = [] }
        }
        if locs.contains(where: { $0.zone == .pinned }) {
            Button(T("Désépingler les {0} onglets", n)) { store.mutate { s in for id in ids where s.locate(id)?.zone == .pinned { s.moveTab(id, to: Target(zone: .today, spaceId: s.spaceOf(id), index: 0)) } }; ctl?.model.selection = [] }
        }
        Button(T("Nouveau dossier avec ces onglets")) {
            let sid = ctl?.model.spaceId ?? store.state.activeSpaceId
            store.mutate { s in
                let f = Folder(name: T("Nouveau dossier"))
                guard let si = s.spaceIndex(sid) else { return }
                s.spaces[si].pinned.insert(.folder(f), at: 0)
                for id in ids { s.moveTab(id, to: Target(zone: .pinned, spaceId: sid, folderId: f.id)) }
            }
            ctl?.model.selection = []
        }
        Button(T("Ajouter aux favoris")) { store.mutate { s in for id in ids { s.moveTab(id, to: Target(zone: .fav)) } }; ctl?.model.selection = [] }
        Button(T("Mettre de côté les {0} onglets", n)) { ctl?.stashMany(ids) }
        if !others.isEmpty {
            Menu(T("Déplacer vers")) {
                ForEach(others) { sp in Button((sp.emoji.isEmpty ? "" : sp.emoji + "  ") + sp.name) { AppDelegate.shared.moveTabs(ids, to: sp.id) } }
            }
        }
        Divider()
        Button(T("Copier les {0} liens", n)) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(ids.compactMap { store.tab($0)?.url }.joined(separator: "\n"), forType: .string)
            ctl?.model.show(T("{0} liens copiés", n), seconds: 1.5)
        }
        Divider()
        Button(T("Fermer les {0} onglets", n), role: .destructive) { ctl?.closeMany(ids) }
    }
}

struct SpaceMenu: View {
    @Environment(Store.self) var store
    let spaceId: String
    var body: some View {
        Button(T("Modifier l’espace…")) { AppDelegate.shared.editSpace(spaceId) }
        Button(T("Nouveau dossier")) { store.mutate { s in s.spaces[s.spaceIndex(spaceId)!].pinned.insert(.folder(Folder(name: T("Nouveau dossier"))), at: 0) } }
        Menu(T("Nouveau dossier vivant")) {
            Button(T("Pull requests GitHub…")) { AppDelegate.shared.newLiveFolder(kind: "github", spaceId: spaceId) }
            Button(T("Flux RSS…")) { AppDelegate.shared.newLiveFolder(kind: "rss", spaceId: spaceId) }
            Button(T("Chaîne YouTube…")) { AppDelegate.shared.newLiveFolder(kind: "youtube", spaceId: spaceId) }
        }
        if AI.shared.available { Button(T("Ranger les onglets du jour (IA)")) { AppDelegate.shared.tidyWithAI(spaceId) } }
        Divider()
        if store.state.spaces.count > 1 { Button(T("Supprimer l’espace…"), role: .destructive) { AppDelegate.shared.deleteSpace(spaceId) } }
    }
}

/// Clic droit sur le fond de la sidebar.
struct BackgroundMenu: View {
    @Environment(WindowModel.self) var model
    var body: some View {
        Button(T("Nouvel onglet")) { AppDelegate.shared.newTab() }
        Button(T("Nouveau dossier")) { AppDelegate.shared.newFolder() }
        Divider()
        Button(T("Modifier l’espace…")) { AppDelegate.shared.editSpace(model.spaceId) }
    }
}

// MARK: Pied de la sidebar
struct SidebarFooter: View {
    @Environment(Store.self) var store
    @Environment(WindowModel.self) var model
    let theme: SpaceTheme
    @State private var pulse = false
    var body: some View {
        VStack(spacing: 6) {
            if let ev = model.nextMeeting { MeetingCard(event: ev, theme: theme) }
            PlayerCard(theme: theme)
            HStack(spacing: 4) {
                ToolButton(icon: "archivebox", help: T("Archive et historique (⌘Y)"), theme: theme) { AppDelegate.shared.openLibrary() }
                DownloadsButton(theme: theme)
                    .overlay(alignment: .topTrailing) {
                        if Downloads.shared.items.contains(where: { $0.state == "progressing" }) {
                            Circle().fill(theme.text).frame(width: 6, height: 6).scaleEffect(pulse ? 1.4 : 1)
                                .onAppear { withAnimation(.easeInOut(duration: 0.8).repeatForever()) { pulse = true } }
                        }
                    }
                SpaceDots(theme: theme).frame(maxWidth: .infinity)
                if !model.lockedPrivate {
                    ToolButton(icon: "plus", help: T("Nouvel espace (⌃⌘N)"), theme: theme) { AppDelegate.shared.newSpace() }
                }
            }
            .padding(.top, 6)
        }
    }
}

struct SpaceDots: View {
    @Environment(Store.self) var store
    @Environment(WindowModel.self) var model
    let theme: SpaceTheme
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(store.state.spaces.filter { !$0.isPrivate || $0.id == model.spaceId }) { sp in
                    SpaceDot(space: sp, active: sp.id == model.spaceId, theme: theme)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}

struct SpaceDot: View {
    @Environment(\.controller) var ctl
    let space: Space
    let active: Bool
    let theme: SpaceTheme
    @State private var hot = false
    @State private var hover = false
    var body: some View {
        Group {
            if space.emoji.isEmpty {
                Circle().fill(active ? theme.text : theme.dim).frame(width: 7, height: 7)
            } else {
                Text(space.emoji).font(.ui(14))
            }
        }
        .frame(minWidth: 26, minHeight: 26)
        .padding(.horizontal, 3)
        .background(RoundedRectangle(cornerRadius: 7).fill(active ? theme.active : hover ? theme.hover : .clear))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(theme.focus, lineWidth: hot ? 2 : 0))
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
        .onTapGesture(count: 2) { AppDelegate.shared.editSpace(space.id) }
        .simultaneousGesture(TapGesture().onEnded { ctl?.switchSpace(space.id) })
        .help(T("Espace « {0} » — clic : y aller · double-clic : le modifier · dépose un onglet ici pour l’y déplacer", space.name))
        .onDrop(of: [.text], delegate: ZoneDrop(zone: .today, spaceId: space.id, hot: $hot))
        .contextMenu { SpaceMenu(spaceId: space.id) }
    }
}

struct MeetingCard: View {
    let event: CalendarEvent
    let theme: SpaceTheme
    var body: some View {
        let live = event.start <= Date()
        HStack(spacing: 8) {
            Image(systemName: "calendar").font(.ui(12))
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title).font(.ui(11.5, weight: .medium)).lineLimit(1)
                Text(live ? T("En cours") : event.start.formatted(.relative(presentation: .named).locale(I18n.locale)))
                    .font(.ui(10)).foregroundStyle(theme.dim)
            }
            Spacer()
            if let j = event.joinURL {
                Button(T("Rejoindre")) { AppDelegate.shared.focused?.open(j) }
                    .buttonStyle(.borderedProminent).controlSize(.small).tint(live ? .red : .accentColor)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 9).fill(theme.hover))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// Capte le balayage horizontal à deux doigts sur la sidebar.
struct SwipeCatcher: NSViewRepresentable {
    let onSwipe: (CGFloat, Bool) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = SwipeView()
        v.onSwipe = onSwipe
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) { (nsView as! SwipeView).onSwipe = onSwipe }
    final class SwipeView: NSView {
        var onSwipe: ((CGFloat, Bool) -> Void)?
        private var monitor: Any?
        private var tracking = false
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
                guard let self, let w = self.window, e.window === w else { return e }
                let p = self.convert(e.locationInWindow, from: nil)
                if e.phase == .began { self.tracking = self.bounds.contains(p) && abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) }
                guard self.tracking else { return e }
                if e.phase == .ended || e.phase == .cancelled { self.tracking = false; self.onSwipe?(0, true); return nil }
                if e.phase == .changed { self.onSwipe?(e.scrollingDeltaX, false); return nil }
                return e
            }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Bouton Téléchargements : il « pulse » quand un téléchargement démarre.
struct DownloadsButton: View {
    @Environment(WindowModel.self) var model
    let theme: SpaceTheme
    @State private var big = false
    var body: some View {
        ToolButton(icon: "arrow.down.circle", help: T("Téléchargements (⌥⌘L)"), theme: theme) { AppDelegate.shared.openDownloads() }
            .scaleEffect(big ? 1.3 : 1)
            .onChange(of: model.downloadPulse) {
                guard !UI.reduceMotion else { return }
                withAnimation(.spring(duration: 0.22)) { big = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { withAnimation(.spring(duration: 0.35)) { big = false } }
            }
    }
}

/// Marque « split view » sur la ligne survolée pendant le glisser d'un onglet : contour + icône des deux moitiés.
struct SplitDropMark: View {
    let color: Color
    let radius: CGFloat
    var body: some View {
        RoundedRectangle(cornerRadius: radius)
            .strokeBorder(color.opacity(0.85), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            .overlay(alignment: .trailing) {
                Image(systemName: "rectangle.split.2x1.fill").font(.ui(11, weight: .semibold)).foregroundStyle(color)
                    .padding(.trailing, 7)
            }
            .allowsHitTesting(false)
            .transition(.opacity)
    }
}
