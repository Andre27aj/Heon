// Héon — la sidebar : favoris, espace, onglets épinglés et dossiers, onglets du jour, lecteur, espaces.
import AppKit
import SwiftUI
import AVKit
import WebKit
import HeonCore

// MARK: - Thème de l'espace
struct SpaceTheme {
    var color: Color
    var tint: Double
    var dark: Bool
    var text: Color { dark ? .white : Color(white: 0.1) }
    var dim: Color { text.opacity(0.55) }
    var hover: Color { text.opacity(0.07) }
    var active: Color { dark ? Color.white.opacity(0.16) : Color.white.opacity(0.72) }

    static func of(_ sp: Space?) -> SpaceTheme {
        let sysDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        guard let sp else { return SpaceTheme(color: .purple, tint: 0.7, dark: sysDark) }
        return SpaceTheme(color: Color(nsColor: NSColor(hex: sp.color)), tint: sp.look.tint, dark: sp.look.isDark(color: sp.color, systemDark: sysDark))
    }
}

/// Fond de la fenêtre : couleur, dégradé (animé ou non), image / GIF / vidéo, flou, assombrissement.
struct SpaceBackdrop: View {
    @Environment(WindowModel.self) var model
    @Environment(Store.self) var store
    @State private var phase = false

    var body: some View {
        let sp = store.space(model.spaceId)
        let look = sp?.look ?? Look()
        let base = Color(nsColor: NSColor(hex: sp?.color ?? "#B9A9F0"))
        ZStack {
            Rectangle().fill(.background)
            if look.grad.isEmpty {
                base.opacity(look.tint)
            } else {
                let g = Color(nsColor: NSColor(hex: look.grad))
                LinearGradient(colors: [base, g], startPoint: phase ? .topLeading : .bottomLeading, endPoint: phase ? .bottomTrailing : .topTrailing)
                    .opacity(look.tint)
                    .onAppear {
                        guard look.anim, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
                        withAnimation(.easeInOut(duration: 9).repeatForever(autoreverses: true)) { phase.toggle() }
                    }
            }
            if let bg = look.bg {
                BackgroundMedia(bg: bg).blur(radius: bg.blur).overlay(Color.black.opacity(bg.dim))
            }
        }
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
        if bg.kind == "video" {
            let item = AVPlayerItem(url: url)
            let p = AVQueuePlayer()
            p.isMuted = true
            looper = AVPlayerLooper(player: p, templateItem: item)
            let pl = AVPlayerLayer(player: p)
            pl.videoGravity = .resizeAspectFill
            pl.frame = bounds
            layer?.addSublayer(pl)
            playerLayer = pl; player = p
            syncPlayback()
        } else if url.pathExtension.lowercased() == "gif" {
            let iv = NSImageView(frame: bounds)
            iv.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            iv.imageScaling = .scaleAxesIndependently
            iv.image = NSImage(contentsOf: url)
            iv.autoresizingMask = [.width, .height]
            subviews.forEach { $0.removeFromSuperview() }
            addSubview(iv)
        } else {
            subviews.forEach { $0.removeFromSuperview() }
            imageLayer.contents = NSImage(contentsOf: url)
        }
    }
    /// Une vidéo de fond ne tourne que si la fenêtre est visible, et jamais avec « Réduire les animations ».
    private func syncPlayback() {
        guard let p = player else { return }
        let visible = window?.occlusionState.contains(.visible) ?? false
        if visible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { p.play() } else { p.pause() }
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); syncPlayback() }
}

// MARK: - Glisser-déposer
enum DragPayload {
    static func tab(_ id: String) -> NSItemProvider { NSItemProvider(object: "heon-tab:\(id)" as NSString) }
    static func folder(_ id: String) -> NSItemProvider { NSItemProvider(object: "heon-folder:\(id)" as NSString) }
    static func read(_ info: DropInfo, _ done: @escaping (String) -> Void) {
        guard let p = info.itemProviders(for: [.text]).first else { return }
        _ = p.loadObject(ofClass: NSString.self) { s, _ in
            if let s = s as? String { DispatchQueue.main.async { done(s) } }
        }
    }
}

/// Dépôt sur une ligne : avant / après (ou dans un dossier, au milieu).
struct RowDrop: DropDelegate {
    let target: (zone: Zone, spaceId: String?, folderId: String?, index: Int)
    var intoFolder: String? = nil
    @Binding var indicator: Int // -1 avant, 0 dans, 1 après, 99 rien
    let height: CGFloat
    func dropUpdated(info: DropInfo) -> DropProposal? {
        let y = info.location.y
        if intoFolder != nil && y > height * 0.28 && y < height * 0.72 { indicator = 0 } else { indicator = y < height / 2 ? -1 : 1 }
        return DropProposal(operation: .move)
    }
    func dropExited(info: DropInfo) { indicator = 99 }
    func performDrop(info: DropInfo) -> Bool {
        let where_ = indicator
        indicator = 99
        DragPayload.read(info) { s in
            let store = Store.shared
            if where_ == 0, let f = intoFolder {
                let sid = store.state.folderSpace(f)
                if s.hasPrefix("heon-tab:") { store.mutate { $0.moveTab(String(s.dropFirst(9)), to: Target(zone: .pinned, spaceId: sid, folderId: f)) } }
                if s.hasPrefix("heon-folder:") { store.mutate { _ = $0.moveFolder(String(s.dropFirst(12)), to: Target(zone: .pinned, spaceId: sid, folderId: f)) } }
                return
            }
            let idx = target.index + (where_ == 1 ? 1 : 0)
            if s.hasPrefix("heon-tab:") {
                store.mutate { $0.moveTab(String(s.dropFirst(9)), to: Target(zone: target.zone, spaceId: target.spaceId, folderId: target.folderId, index: idx)) }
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
            AppDelegate.shared.focused?.model.toast = nil
        }
        return true
    }
}

/// Dépôt à la fin d'une zone (favoris, épinglés, aujourd'hui) ou sur un espace.
struct ZoneDrop: DropDelegate {
    let zone: Zone
    let spaceId: String?
    @Binding var hot: Bool
    func dropEntered(info: DropInfo) { hot = true }
    func dropExited(info: DropInfo) { hot = false }
    func performDrop(info: DropInfo) -> Bool {
        hot = false
        DragPayload.read(info) { s in
            if s.hasPrefix("heon-tab:") { Store.shared.mutate { $0.moveTab(String(s.dropFirst(9)), to: Target(zone: zone, spaceId: spaceId)) } }
            if s.hasPrefix("heon-folder:"), zone == .pinned, let sid = spaceId { Store.shared.mutate { _ = $0.moveFolder(String(s.dropFirst(12)), to: Target(zone: .pinned, spaceId: sid)) } }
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
            SidebarToolbar(theme: theme)
                .padding(.top, 6)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 2) {
                    FavoritesGrid(theme: theme)
                    if let sp { SpaceContent(space: sp, theme: theme) }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
                .offset(x: model.spaceSlide)
            }
            SidebarFooter(theme: theme)
        }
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
                model.spaceSlide = max(-60, min(60, swipe * 0.5))
            }
        })
    }
}

struct SidebarToolbar: View {
    @Environment(WindowModel.self) var model
    @Environment(Store.self) var store
    @Environment(\.controller) var ctl
    let theme: SpaceTheme
    var body: some View {
        let rt = ctl?.activeTab.map { WebEngine.shared.runtime($0) }
        HStack(spacing: 2) {
            Spacer().frame(width: 72) // pastilles de la fenêtre
            ToolButton(icon: "sidebar.left", help: T("Masquer la sidebar (⌘S)")) { AppDelegate.shared.toggleSidebar() }
            Spacer()
            ToolButton(icon: "chevron.left", help: T("Précédent (⌘[)"), enabled: rt?.canBack ?? false) { ctl?.activeWebView?.goBack() }
            ToolButton(icon: "chevron.right", help: T("Suivant (⌘])"), enabled: rt?.canForward ?? false) { ctl?.activeWebView?.goForward() }
            ToolButton(icon: (rt?.loading ?? false) ? "xmark" : "arrow.clockwise", help: T("Recharger (⌘R)")) {
                if rt?.loading == true { ctl?.activeWebView?.stopLoading() } else { ctl?.reload() }
            }
            if #available(macOS 15.4, *), !Extensions.shared.items.isEmpty { ExtensionsButton() }
        }
        .frame(height: 30)
        .padding(.horizontal, 8)
    }
}

struct ToolButton: View {
    let icon: String
    var help: String = ""
    var enabled = true
    var size: CGFloat = 13
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size, weight: .medium))
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(hover && enabled ? Color.primary.opacity(0.08) : .clear))
                .opacity(enabled ? 0.85 : 0.3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .focusEffectDisabled()
        .disabled(!enabled)
        .help(help)
        .onHover { hover = $0 }
    }
}

// MARK: Favoris
struct FavoritesGrid: View {
    @Environment(Store.self) var store
    @Environment(\.controller) var ctl
    @Environment(WindowModel.self) var model
    let theme: SpaceTheme
    @State private var hot = false
    var body: some View {
        let favs = store.state.favorites
        if !favs.isEmpty || hot {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: min(4, max(favs.count, 3))), spacing: 6) {
                ForEach(Array(favs.enumerated()), id: \.element) { i, id in
                    FavoriteTile(id: id, index: i, theme: theme)
                }
            }
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10).fill(hot ? theme.hover : .clear))
            .onDrop(of: [.text], delegate: ZoneDrop(zone: .fav, spaceId: nil, hot: $hot))
        } else {
            Color.clear.frame(height: 6).onDrop(of: [.text], delegate: ZoneDrop(zone: .fav, spaceId: nil, hot: $hot))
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
    @State private var preview = false
    @State private var indicator = 99
    var body: some View {
        let active = model.activeId == id
        let rt = WebEngine.shared.runtime(id)
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(active ? theme.active : theme.hover.opacity(hover ? 2 : 1))
            FaviconView(tabId: id, size: 20).opacity(WebEngine.shared.existing(id) == nil ? 0.75 : 1)
            if rt.playing { Image(systemName: rt.muted ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.system(size: 8)).offset(x: 14, y: -10) }
        }
        .frame(height: 44)
        .overlay(alignment: indicator == -1 ? .leading : .trailing) {
            if indicator == -1 || indicator == 1 { Capsule().fill(Color.accentColor).frame(width: 2) }
        }
        .contentShape(Rectangle())
        .onTapGesture { ctl?.select(id) }
        .onHover { h in
            hover = h
            // aperçu de l'app épinglée au survol
            if h { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { if hover, !active { if WebEngine.shared.existing(id) == nil { WebEngine.shared.view(for: id, hold: true) }; preview = true } } }
            else { preview = false }
        }
        .popover(isPresented: $preview, arrowEdge: .trailing) { TabPreview(id: id) }
        .help(store.tab(id)?.title ?? "")
        .onDrag { DragPayload.tab(id) }
        .onDrop(of: [.text], delegate: RowDrop(target: (.fav, nil, nil, index), indicator: $indicator, height: 44))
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
            for _ in 0..<12 {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard let v = WebEngine.shared.existing(id), !v.isLoading else { continue }
                if v.window == nil, let ctl = AppDelegate.shared.focused {
                    // rendu hors écran le temps de la capture
                    v.frame = ctl.webHost.bounds
                    ctl.webHost.addSubview(v, positioned: .below, relativeTo: nil)
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    let c = WKSnapshotConfigurationBox.make(width: 640)
                    img = try? await v.takeSnapshot(configuration: c)
                    if ctl.activeTab != id && !(Store.shared.state.split.map { $0.a == id || $0.b == id } ?? false) { v.removeFromSuperview() }
                    if let img { WebEngine.shared.runtime(id).thumbnail = img }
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
    @State private var editing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            // en-tête de l'espace
            HStack(spacing: 6) {
                if !space.emoji.isEmpty { Text(space.emoji) }
                Text(space.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                if space.isPrivate { Image(systemName: "eye.slash").font(.system(size: 10)).foregroundStyle(theme.dim) }
                if space.isolated { Image(systemName: "person.crop.circle").font(.system(size: 10)).foregroundStyle(theme.dim).help(T("Profil séparé")) }
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.top, 10).padding(.bottom, 4)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { AppDelegate.shared.editSpace(space.id) }
            .contextMenu { SpaceMenu(spaceId: space.id) }

            // épinglés
            NodeList(nodes: space.pinned, spaceId: space.id, folderId: nil, depth: 0, theme: theme)
            Color.clear.frame(height: space.pinned.isEmpty ? 18 : 6)
                .background(RoundedRectangle(cornerRadius: 6).fill(hotPinned ? theme.hover : .clear))
                .overlay { if space.pinned.isEmpty { Text(T("Glisse un onglet ici pour l’épingler")).font(.system(size: 10)).foregroundStyle(theme.dim).opacity(hotPinned ? 1 : 0.6) } }
                .onDrop(of: [.text], delegate: ZoneDrop(zone: .pinned, spaceId: space.id, hot: $hotPinned))

            // séparateur « Aujourd'hui »
            HStack {
                Rectangle().fill(theme.text.opacity(0.12)).frame(height: 1)
                if !space.today.isEmpty {
                    Button(T("Effacer")) { AppDelegate.shared.clearToday(space.id) }
                        .buttonStyle(.plain).font(.system(size: 10, weight: .medium)).foregroundStyle(theme.dim)
                        .help(T("Archiver les onglets du jour"))
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)

            NewTabRow(theme: theme)
            TodayList(space: space, theme: theme)
            Color.clear.frame(height: 40)
                .contentShape(Rectangle())
                .background(RoundedRectangle(cornerRadius: 6).fill(hotToday ? theme.hover : .clear))
                .onDrop(of: [.text], delegate: ZoneDrop(zone: .today, spaceId: space.id, hot: $hotToday))
        }
    }
}

struct NewTabRow: View {
    @Environment(\.controller) var ctl
    let theme: SpaceTheme
    @State private var hover = false
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "plus").font(.system(size: 12, weight: .medium)).frame(width: 18)
            Text(T("Nouvel onglet")).font(.system(size: 12.5))
            Spacer()
        }
        .foregroundStyle(theme.dim)
        .padding(.horizontal, 8).frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 7).fill(hover ? theme.hover : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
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
        }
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
            Image(systemName: "square.stack").font(.system(size: 10))
            Text(name).font(.system(size: 11, weight: .semibold)).lineLimit(1)
            Spacer()
            if hover {
                Button { ungroup() } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                    .buttonStyle(.plain).help(T("Dégrouper"))
            }
        }
        .foregroundStyle(theme.dim)
        .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 2)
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
            HStack(spacing: 7) {
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).rotationEffect(.degrees(folder.open ? 90 : 0)).opacity(0.5).frame(width: 8)
                Image(systemName: icon).font(.system(size: 12)).frame(width: 16)
                if renaming {
                    TextField("", text: $name).textFieldStyle(.plain).font(.system(size: 12.5))
                        .onSubmit { commitRename() }.onExitCommand { renaming = false }
                } else {
                    Text(folder.name).font(.system(size: 12.5)).lineLimit(1)
                }
                if let live = folder.live, live.error != nil { Image(systemName: "exclamationmark.triangle").font(.system(size: 9)).help(live.error ?? "") }
                Spacer()
                if folder.live != nil && hover {
                    Button { LiveFolders.shared.refresh(folder.id, force: true) } label: { Image(systemName: "arrow.clockwise").font(.system(size: 9)) }.buttonStyle(.plain)
                }
            }
            .padding(.leading, 8 + CGFloat(depth) * 12).padding(.trailing, 8)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 7).fill(hover || indicator == 0 ? theme.hover : .clear))
            .overlay(alignment: indicator == -1 ? .top : .bottom) { if indicator == -1 || indicator == 1 { Capsule().fill(Color.accentColor).frame(height: 2) } }
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .onTapGesture { store.mutate { s in mutateFolder(&s.spaces[s.spaceIndex(spaceId)!].pinned, id: folder.id) { $0.open.toggle() } } }
            .onDrag { DragPayload.folder(folder.id) }
            .onDrop(of: [.text], delegate: RowDrop(target: (.pinned, spaceId, parentId, index), intoFolder: folder.id, indicator: $indicator, height: 30))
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
                NodeList(nodes: folder.children, spaceId: spaceId, folderId: folder.id, depth: depth + 1, theme: theme)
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

    var body: some View {
        let tab = store.tab(id)
        let rt = WebEngine.shared.runtime(id)
        let active = model.activeId == id || (store.state.split.map { ($0.a == id || $0.b == id) && (model.activeId == $0.a || model.activeId == $0.b) } ?? false)
        let asleep = WebEngine.shared.existing(id) == nil
        let drifted = zone == .pinned && tab?.pinnedUrl != nil && !URLs.sameish(tab?.pinnedUrl ?? "", tab?.url ?? "")
        HStack(spacing: 8) {
            ZStack {
                FaviconView(tabId: id, size: 16).opacity(asleep && !active ? 0.6 : 1)
                if rt.loading { ProgressView().controlSize(.mini).scaleEffect(0.7).offset(x: 7, y: 7) }
            }
            .frame(width: 18)
            if renaming {
                TextField("", text: $name).textFieldStyle(.plain).font(.system(size: 12.5))
                    .onSubmit { commit() }.onExitCommand { renaming = false }
            } else {
                Text(store.label(id)).font(.system(size: 12.5, weight: active ? .medium : .regular)).lineLimit(1)
                    .opacity(asleep && !active && zone == .pinned ? 0.75 : 1)
            }
            Spacer(minLength: 2)
            if rt.playing || rt.muted {
                Button { WebEngine.shared.setMuted(id, !rt.muted) } label: {
                    Image(systemName: rt.muted ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.system(size: 10))
                }.buttonStyle(.plain).help(rt.muted ? T("Remettre le son") : T("Couper le son"))
            }
            if rt.camera || rt.microphone { Image(systemName: rt.camera ? "video.fill" : "mic.fill").font(.system(size: 10)).foregroundStyle(.red) }
            if drifted && hover {
                Button { if let p = tab?.pinnedUrl, let u = URL(string: p) { WebEngine.shared.view(for: id)?.load(URLRequest(url: u)); ctl?.select(id) } } label: {
                    Image(systemName: "arrow.uturn.backward").font(.system(size: 10, weight: .semibold))
                }.buttonStyle(.plain).help(T("Revenir à l’adresse épinglée"))
            }
            if hover {
                Button { ctl?.close(id); Tips.used("closeTab") } label: {
                    Image(systemName: zone == .today ? "xmark" : "minus").font(.system(size: 9, weight: .bold)).frame(width: 18, height: 18)
                        .background(Circle().fill(theme.hover))
                }.buttonStyle(.plain).help(zone == .today ? T("Fermer (⌘W)") : T("Mettre en veille"))
            }
        }
        .padding(.leading, 8 + CGFloat(depth) * 12).padding(.trailing, 6)
        .frame(height: 32)
        .background(
            RoundedRectangle(cornerRadius: 8).fill(active ? theme.active : hover ? theme.hover : .clear)
                .shadow(color: .black.opacity(active && !theme.dark ? 0.06 : 0), radius: 1, y: 1)
        )
        .overlay(alignment: indicator == -1 ? .top : .bottom) { if indicator == -1 || indicator == 1 { Capsule().fill(Color.accentColor).frame(height: 2).padding(.horizontal, 6) } }
        .contentShape(Rectangle())
        .onHover { h in
            hover = h
            // onglet en veille réveillé au survol (son coupé jusqu'à l'affichage)
            if h && asleep { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { if hover, WebEngine.shared.existing(id) == nil { WebEngine.shared.view(for: id, hold: true) } } }
        }
        .onTapGesture { ctl?.select(id) }
        .simultaneousGesture(TapGesture(count: 2).onEnded { if zone == .pinned || zone == .today { name = store.label(id); renaming = true } })
        .help((tab?.title ?? "") + "\n" + (tab?.url ?? ""))
        .onDrag { DragPayload.tab(id) }
        .onDrop(of: [.text], delegate: RowDrop(target: (zone, spaceId, folderId, index), indicator: $indicator, height: 32))
        .contextMenu { TabMenu(id: id, rename: { name = store.label(id); renaming = true }) }
    }

    func commit() {
        renaming = false
        let n = name.trimmingCharacters(in: .whitespaces)
        store.update(id) { $0.customTitle = n.isEmpty ? nil : n }
        store.mutate { _ in }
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
                    .overlay(Text(host.first.map { String($0).uppercased() } ?? "•").font(.system(size: size * 0.6, weight: .semibold)))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 3))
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
        let url = store.tab(id)?.url ?? ""
        Button(loc?.zone == .today ? T("Épingler") : T("Désépingler")) { store.togglePin(id) }
        if loc?.zone != .fav { Button(T("Ajouter aux favoris")) { store.mutate { $0.moveTab(id, to: Target(zone: .fav)) } } }
        if let rename { Button(T("Renommer…")) { rename() } }
        if store.tab(id)?.customTitle != nil { Button(T("Remettre le titre de la page")) { store.update(id) { $0.customTitle = nil } } }
        Button(T("Dupliquer")) { ctl?.open(url, background: true, after: id) }
        Button(T("Copier le lien")) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url, forType: .string) }
        Button(T("Ouvrir en split view")) { AppDelegate.shared.split(with: id) }
        Menu(T("Déplacer vers l’espace")) {
            ForEach(store.state.spaces.filter { !$0.isPrivate }) { sp in
                Button((sp.emoji.isEmpty ? "" : sp.emoji + " ") + sp.name) { store.mutate { $0.moveTab(id, to: Target(zone: .today, spaceId: sp.id, index: 0)) } }
            }
        }
        if loc?.zone == .today {
            Menu(T("Groupe")) {
                let groups = Set(store.state.tabs.values.compactMap(\.group)).sorted()
                ForEach(groups, id: \.self) { g in Button(g) { store.mutate { $0.tabs[id]?.group = g } } }
                Button(T("Nouveau groupe…")) { if let n = AppDelegate.prompt(T("Nom du groupe"), value: "") , !n.isEmpty { store.mutate { $0.tabs[id]?.group = n } } }
                if store.tab(id)?.group != nil { Button(T("Retirer du groupe")) { store.mutate { $0.tabs[id]?.group = nil } } }
            }
        }
        Divider()
        let rt = WebEngine.shared.runtime(id)
        if rt.playing || rt.muted { Button(rt.muted ? T("Remettre le son") : T("Couper le son")) { WebEngine.shared.setMuted(id, !rt.muted) } }
        if WebEngine.shared.existing(id) != nil { Button(T("Mettre en veille")) { WebEngine.shared.destroy(id); ctl?.refresh() } }
        Button(loc?.zone == .today ? T("Fermer") : T("Supprimer"), role: .destructive) {
            if loc?.zone == .today { ctl?.close(id) } else { if ctl?.activeTab == id { ctl?.select(nil) }; WebEngine.shared.forget(id); store.close(id) }
        }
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

// MARK: Pied de la sidebar
struct SidebarFooter: View {
    @Environment(Store.self) var store
    @Environment(WindowModel.self) var model
    @Environment(\.controller) var ctl
    let theme: SpaceTheme
    var body: some View {
        VStack(spacing: 6) {
            if let ev = model.nextMeeting { MeetingCard(event: ev, theme: theme) }
            PlayerCard(theme: theme)
            HStack(spacing: 4) {
                ToolButton(icon: "arrow.down.circle", help: T("Téléchargements (⌥⌘L)")) { AppDelegate.shared.openDownloads() }
                    .overlay(alignment: .topTrailing) {
                        if Downloads.shared.items.contains(where: { $0.state == "progressing" }) { Circle().fill(Color.accentColor).frame(width: 6, height: 6) }
                    }
                Spacer()
                SpaceDots(theme: theme)
                Spacer()
                if !model.lockedPrivate {
                    ToolButton(icon: "plus", help: T("Nouvel espace (⌃⌘N)")) { AppDelegate.shared.newSpace() }
                }
            }
        }
        .padding(.horizontal, 8).padding(.bottom, 8)
    }
}

struct SpaceDots: View {
    @Environment(Store.self) var store
    @Environment(WindowModel.self) var model
    @Environment(\.controller) var ctl
    let theme: SpaceTheme
    var body: some View {
        HStack(spacing: 2) {
            ForEach(store.state.spaces.filter { !$0.isPrivate || $0.id == model.spaceId }) { sp in
                SpaceDot(space: sp, active: sp.id == model.spaceId, theme: theme)
            }
        }
    }
}

struct SpaceDot: View {
    @Environment(\.controller) var ctl
    let space: Space
    let active: Bool
    let theme: SpaceTheme
    @State private var hot = false
    var body: some View {
        Group {
            if space.emoji.isEmpty {
                Circle().fill(active ? theme.text : theme.text.opacity(0.3)).frame(width: 7, height: 7)
            } else {
                Text(space.emoji).font(.system(size: 13)).opacity(active ? 1 : 0.55)
            }
        }
        .frame(width: 22, height: 24)
        .background(RoundedRectangle(cornerRadius: 6).fill(hot ? theme.hover : .clear))
        .contentShape(Rectangle())
        .onTapGesture { ctl?.switchSpace(space.id) }
        .help(space.name)
        .onDrop(of: [.text], delegate: ZoneDrop(zone: .today, spaceId: space.id, hot: $hot))
        .contextMenu { SpaceMenu(spaceId: space.id) }
    }
}

struct MeetingCard: View {
    let event: CalendarEvent
    let theme: SpaceTheme
    var body: some View {
        let now = Date()
        let live = event.start <= now
        HStack(spacing: 8) {
            Image(systemName: "calendar").font(.system(size: 12))
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                Text(live ? T("En cours") : event.start.formatted(.relative(presentation: .named).locale(I18n.locale)))
                    .font(.system(size: 10)).foregroundStyle(theme.dim)
            }
            Spacer()
            if let j = event.joinURL {
                Button(T("Rejoindre")) { AppDelegate.shared.focused?.open(j) }
                    .buttonStyle(.borderedProminent).controlSize(.small).tint(live ? .red : .accentColor)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 9).fill(theme.hover))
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

enum WKSnapshotConfigurationBox {
    static func make(width: CGFloat) -> WKSnapshotConfiguration {
        let c = WKSnapshotConfiguration()
        c.snapshotWidth = NSNumber(value: Double(width))
        return c
    }
}
