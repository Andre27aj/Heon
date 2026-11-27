// Héon — personnalisation : icône de l'app, grain, forme des pages, sidebar à droite / compacte, taille et police
// de l'interface, lueur, contour de la page sélectionnée, thème de nuit, galerie de thèmes (avec export / import),
// page « nouvel onglet » et police de tous les sites.
import AppKit
import SwiftUI
import CoreImage
import HeonCore

// MARK: - Valeurs lues partout dans l'interface
@MainActor
enum UI {
    static var prefs: UIPrefs { Store.shared.state.settings.ui }
    static var scale: CGFloat { CGFloat(prefs.scale) }
    /// Hauteur d'une ligne de la sidebar (onglet, dossier).
    static var row: CGFloat { ((prefs.compact ? 27 : 34) * max(1, scale)).rounded() }
    static var corner: CGFloat { CGFloat(prefs.corner) }
    static var gap: CGFloat { CGFloat(prefs.gap) }
    static var reduceMotion: Bool { prefs.reduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static var design: Font.Design {
        switch prefs.font { case "rounded": return .rounded; case "serif": return .serif; case "mono": return .monospaced; default: return .default }
    }
}

extension Font {
    /// Police de l'interface : taille et style choisis dans Réglages › Apparence.
    @MainActor static func ui(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size * UI.scale, weight: weight, design: UI.design)
    }
}

// MARK: - Thème de nuit : les espaces qui ont des couleurs de nuit les prennent entre deux heures
@Observable
final class Night: @unchecked Sendable {
    static let shared = Night()
    private(set) var isNight = false
    private var timer: Timer?
    @MainActor func start() {
        update()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in MainActor.assumeIsolated { Night.shared.update() } }
    }
    @MainActor func update() {
        let p = UI.prefs
        var n = false
        if p.night {
            let h = Calendar.current.component(.hour, from: Date())
            n = p.nightFrom == p.nightTo ? false : (p.nightFrom > p.nightTo ? (h >= p.nightFrom || h < p.nightTo) : (h >= p.nightFrom && h < p.nightTo))
        }
        if n != isNight { isNight = n }
        AppIcon.apply()
    }
}

extension Space {
    /// Couleur affichée maintenant (celle de nuit, si le thème de nuit est actif).
    var shownColor: String {
        if let m = MusicTint.current { return m }   // couleur de la pochette de ce qui joue
        return Night.shared.isNight && !look.nightColor.isEmpty ? look.nightColor : color
    }
    var shownLook: Look {
        guard Night.shared.isNight, !look.nightColor.isEmpty else { return look }
        var l = look
        l.grad = look.nightGrad
        l.anim = l.anim && !l.grad.isEmpty
        return l
    }
}

// MARK: - Icône de l'app (Dock) : variantes dessinées à partir de l'icône de Héon
@MainActor
enum AppIcon {
    static let styles: [(String, String)] = [("classic", "Classique"), ("space", "Couleur de l’espace"), ("noir", "Noir et blanc"),
                                             ("sepia", "Vintage"), ("negative", "Négatif")]
    private static var original: NSImage?
    private static var last = ""
    static func apply() {
        if original == nil { original = NSApp.applicationIconImage.copy() as? NSImage }
        let style = UI.prefs.appIcon
        let color = style == "space" ? (AppDelegate.shared.windows.first?.space?.shownColor ?? "#B9A9F0") : ""
        let key = style + color
        guard key != last, let base = original else { return }
        last = key
        NSApp.applicationIconImage = style == "classic" ? base : (render(base, style: style, color: color) ?? base)
    }
    static func render(_ img: NSImage, style: String, color: String) -> NSImage? {
        var r = NSRect(x: 0, y: 0, width: 512, height: 512)
        guard let cg = img.cgImage(forProposedRect: &r, context: nil, hints: nil) else { return nil }
        let f: CIFilter?
        switch style {
        case "noir": f = CIFilter(name: "CIPhotoEffectNoir")
        case "sepia": f = CIFilter(name: "CISepiaTone"); f?.setValue(0.95, forKey: kCIInputIntensityKey)
        case "negative": f = CIFilter(name: "CIColorInvert")
        case "space":
            f = CIFilter(name: "CIColorMonochrome")
            f?.setValue(CIColor(color: NSColor(hex: color)) ?? CIColor(red: 0.7, green: 0.6, blue: 0.9), forKey: kCIInputColorKey)
            f?.setValue(1.0, forKey: kCIInputIntensityKey)
        default: f = nil
        }
        guard let f else { return nil }
        f.setValue(CIImage(cgImage: cg), forKey: kCIInputImageKey)
        guard let out = f.outputImage,
              let res = CIContext().createCGImage(out, from: CGRect(x: 0, y: 0, width: cg.width, height: cg.height)) else { return nil }
        return NSImage(cgImage: res, size: NSSize(width: 512, height: 512))
    }
}

// MARK: - Grain (texture de bruit posée sur le fond de l'espace)
enum Grain {
    static let image: NSImage = {
        let n = 128
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: n * 4, bitsPerPixel: 32),
              let p = rep.bitmapData else { return NSImage() }
        var g = SystemRandomNumberGenerator()
        for i in 0..<(n * n) {
            let v = UInt8.random(in: 0...255, using: &g)
            p[i * 4] = v; p[i * 4 + 1] = v; p[i * 4 + 2] = v; p[i * 4 + 3] = 255
        }
        let img = NSImage(size: NSSize(width: n, height: n))
        img.addRepresentation(rep)
        return img
    }()
}

struct GrainLayer: View {
    let amount: Double
    var body: some View {
        if amount > 0 {
            Image(nsImage: Grain.image).resizable(resizingMode: .tile)
                .blendMode(.overlay).opacity(min(1, amount) * 0.55).allowsHitTesting(false)
        }
    }
}

// MARK: - Galerie de thèmes, export / import
struct ThemePreset: Identifiable {
    let name: String, color: String, grad: String, anim: Bool, tint: Double, theme: String, grain: Double
    var id: String { name }
    static let all: [ThemePreset] = [
        .init(name: "Lavande", color: "#B9A9F0", grad: "#F3B6D8", anim: false, tint: 0.74, theme: "auto", grain: 0.15),
        .init(name: "Océan", color: "#2E6FD8", grad: "#38C6C9", anim: false, tint: 0.85, theme: "auto", grain: 0.1),
        .init(name: "Coucher de soleil", color: "#FF7A59", grad: "#B04BCF", anim: true, tint: 0.85, theme: "auto", grain: 0.2),
        .init(name: "Forêt", color: "#2F6B4F", grad: "#9CC47A", anim: false, tint: 0.8, theme: "auto", grain: 0.25),
        .init(name: "Minuit", color: "#141320", grad: "#3A2F6B", anim: false, tint: 0.9, theme: "dark", grain: 0.3),
        .init(name: "Sable", color: "#E9D8B6", grad: "#F6EFE3", anim: false, tint: 0.7, theme: "light", grain: 0.35),
        .init(name: "Menthe", color: "#9EE6C9", grad: "#D7F5E9", anim: false, tint: 0.7, theme: "auto", grain: 0.1),
        .init(name: "Néon", color: "#7B2FF7", grad: "#00E5FF", anim: true, tint: 0.9, theme: "dark", grain: 0),
        .init(name: "Graphite", color: "#3B3E45", grad: "#1E2024", anim: false, tint: 0.85, theme: "dark", grain: 0.4),
        .init(name: "Pêche", color: "#FFC2A8", grad: "#FFE3D3", anim: false, tint: 0.75, theme: "light", grain: 0.15),
    ]
    func apply(to sp: inout Space) {
        sp.color = color
        sp.look.grad = grad; sp.look.anim = anim; sp.look.tint = tint; sp.look.theme = theme; sp.look.grain = grain
        sp.look = Look.sanitize(sp.look)
    }
}

/// Un thème partageable : la couleur et l'apparence d'un espace (sans l'image de fond, qui reste sur ce Mac).
struct ThemeCode: Codable {
    var v = 1
    var name: String
    var color: String
    var look: Look
    static let prefix = "heon-theme:"
    static func make(_ sp: Space) -> String {
        var l = sp.look; l.bg = nil
        let t = ThemeCode(name: sp.name, color: sp.color, look: l)
        let d = (try? JSONEncoder().encode(t)) ?? Data()
        return prefix + d.base64EncodedString()
    }
    static func parse(_ text: String) -> ThemeCode? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let data: Data?
        if s.hasPrefix("{") { data = Data(s.utf8) } else {
            if s.hasPrefix(prefix) { s.removeFirst(prefix.count) }
            data = Data(base64Encoded: s)
        }
        guard let data, var t = try? JSONDecoder().decode(ThemeCode.self, from: data),
              t.color.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression) != nil else { return nil }
        t.look.bg = nil
        t.look = Look.sanitize(t.look)
        return t
    }
    func apply(to sp: inout Space) {
        let bg = sp.look.bg
        sp.color = color.uppercased(); sp.look = look; sp.look.bg = bg
    }
}

// MARK: - Page « nouvel onglet » (affichée quand aucun onglet n'est ouvert)
struct NewTabPage: View {
    @Environment(WindowModel.self) var model
    @Environment(Store.self) var store
    var body: some View {
        let p = store.state.settings.ui
        let sp = store.space(model.spaceId)
        let theme = SpaceTheme.of(sp)
        let img = p.ntBackground.isEmpty ? nil : NSImage(contentsOf: Paths.backgrounds.appendingPathComponent(p.ntBackground))
        let onImage = img != nil
        let fg: Color = onImage ? .white : theme.text
        ZStack {
            if let img {
                GeometryReader { g in Image(nsImage: img).resizable().aspectRatio(contentMode: .fill).frame(width: g.size.width, height: g.size.height).clipped() }
                Color.black.opacity(0.18)
            } else {
                Rectangle().fill(theme.dark ? Color.black.opacity(0.12) : Color.white.opacity(0.28))
                Rectangle().fill(Color(nsColor: NSColor(hex: sp?.shownColor ?? "#B9A9F0")).opacity(theme.dark ? 0.07 : 0.1))
            }
            VStack(spacing: 14) {
                if p.ntClock {
                    TimelineView(.everyMinute) { ctx in
                        VStack(spacing: 2) {
                            Text(ctx.date, format: .dateTime.hour().minute()).font(.system(size: 64, weight: .semibold, design: UI.design)).monospacedDigit()
                            Text(ctx.date, format: .dateTime.weekday(.wide).day().month(.wide)).font(.ui(14, weight: .medium)).opacity(0.7)
                        }
                    }
                    .foregroundStyle(fg.opacity(0.9)).shadow(color: onImage ? .black.opacity(0.35) : .clear, radius: 8)
                }
                if !p.ntMessage.isEmpty {
                    Text(p.ntMessage).font(.ui(16, weight: .medium)).multilineTextAlignment(.center).foregroundStyle(fg.opacity(0.8))
                        .shadow(color: onImage ? .black.opacity(0.35) : .clear, radius: 6).padding(.horizontal, 40)
                }
                if p.ntShortcuts, !(sp?.isPrivate ?? false) {
                    let sites = Self.topSites(store)
                    if !sites.isEmpty {
                        HStack(spacing: 14) {
                            ForEach(sites, id: \.self) { u in ShortcutTile(url: u, icon: Self.icon(store, u), dark: theme.dark || onImage) }
                        }.padding(.top, 10)
                    }
                }
                HStack(spacing: 6) {
                    Text("⌘ T").font(.ui(11.5, weight: .medium))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 5).fill(fg.opacity(0.1)))
                    Text(T("pour ouvrir quelque chose")).font(.ui(12.5))
                }
                .foregroundStyle(fg.opacity(0.5)).padding(.top, 8)
            }
        }
        .environment(\.colorScheme, theme.dark ? .dark : .light)
    }
    /// Icône du site : celle d'un onglet ou de l'historique (déjà connue de Héon, rien n'est demandé au site).
    static func icon(_ store: Store, _ url: String) -> String {
        let h = URL(string: url)?.host ?? ""
        let same: (String) -> Bool = { URL(string: $0)?.host == h }
        if let t = store.state.tabs.values.first(where: { same($0.url) && !$0.favicon.isEmpty }) { return t.favicon }
        return store.history.first(where: { same($0.url) && !$0.favicon.isEmpty })?.favicon ?? ""
    }
    /// Le site est déjà dans les favoris ou ouvert dans l'espace : on y va au lieu d'ouvrir un nouvel onglet.
    @MainActor static func go(_ url: String) {
        guard let c = AppDelegate.shared.focused else { return }
        let store = Store.shared
        let host = (URL(string: url)?.host ?? "").replacingOccurrences(of: "www.", with: "")
        let match: (String) -> Bool = { id in
            guard let u = store.tab(id)?.url, let h = URL(string: u)?.host else { return false }
            return h.replacingOccurrences(of: "www.", with: "") == host
        }
        if let id = store.state.favorites.first(where: match) ?? store.state.spaceTabIds(c.model.spaceId).first(where: match) {
            c.select(id)
        } else { c.open(url) }
    }
    /// Les sites les plus visités (6 au plus).
    static func topSites(_ store: Store) -> [String] {
        var by: [String: Int] = [:]
        for e in store.history where e.url.hasPrefix("http") {
            guard let h = URL(string: e.url)?.host else { continue }
            by[h, default: 0] += max(1, e.visits)
        }
        return by.filter { $0.value >= 2 }.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(6).map { "https://" + $0.key }
    }
}

struct ShortcutTile: View {
    let url: String
    let icon: String
    let dark: Bool
    @State private var hover = false
    var body: some View {
        let host = (URL(string: url)?.host ?? url).replacingOccurrences(of: "www.", with: "")
        let name = host.components(separatedBy: ".").dropLast().last.map { $0.capitalized } ?? host
        Button { NewTabPage.go(url) } label: {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(dark ? Color.white.opacity(hover ? 0.22 : 0.14) : Color.white.opacity(hover ? 0.95 : 0.75))
                    AsyncImage(url: URL(string: icon.isEmpty ? "\(url)/favicon.ico" : icon)) { img in img.resizable().interpolation(.high).frame(width: 26, height: 26) } placeholder: {
                        Text(String(host.prefix(1)).uppercased()).font(.ui(20, weight: .semibold)).foregroundStyle(dark ? Color.white : Color.black.opacity(0.7))
                    }
                }
                .frame(width: 58, height: 58)
                Text(name).font(.ui(11)).lineLimit(1).frame(width: 72)
                    .foregroundStyle(dark ? Color.white.opacity(0.85) : Color.black.opacity(0.65))
            }
        }
        .buttonStyle(.plain)
        .focusable(false)
        .focusEffectDisabled()
        .onHover { hover = $0 }
        .help(host)
    }
}

// MARK: - Réglages › Apparence
struct AppearancePane: View {
    @Environment(Store.self) var store
    func b<V>(_ kp: WritableKeyPath<UIPrefs, V>) -> Binding<V> {
        Binding(get: { store.state.settings.ui[keyPath: kp] }, set: { v in
            store.mutate { $0.settings.ui[keyPath: kp] = v }
            Night.shared.update()
            AppDelegate.shared.windows.forEach { $0.restyle() }
        })
    }
    var body: some View {
        let p = store.state.settings.ui
        Section(title: T("Icône de l’app"), icon: "app.badge") {
            Picker(T("Icône dans le Dock"), selection: b(\.appIcon)) { ForEach(AppIcon.styles, id: \.0) { Text(T($0.1)).tag($0.0) } }
            Text(T("L’icône change pendant que Héon est ouvert. « Couleur de l’espace » suit l’espace affiché.")).font(.caption).foregroundStyle(.secondary)
        }
        Section(title: T("Musique"), icon: "music.note") {
            Toggle(T("La fenêtre prend la couleur de ce qui joue"), isOn: Binding(get: { MusicTint.shared.enabled }, set: { MusicTint.shared.enabled = $0 }))
            Text(T("Pendant qu’un onglet joue de la musique ou une vidéo, la teinte vient de sa pochette ; elle revient à celle de l’espace ensuite.")).font(.caption).foregroundStyle(.secondary)
        }
        Section(title: T("Pages"), icon: "rectangle.on.rectangle") {
            slider(T("Arrondi des coins"), b(\.corner), 0...24, "\(Int(p.corner)) pt")
            slider(T("Marge autour des pages"), b(\.gap), 0...24, "\(Int(p.gap)) pt")
            slider(T("Ombre"), b(\.shadow), 0...2, p.shadow == 0 ? T("Aucune") : "\(Int(p.shadow * 100)) %")
        }
        Section(title: T("Contour de la page sélectionnée"), icon: "square.dashed") {
            Picker(T("Style"), selection: b(\.outline)) {
                Text(T("Aucun")).tag("none"); Text(T("Discret")).tag("subtle"); Text(T("Épais")).tag("thick"); Text(T("Lueur")).tag("glow")
            }.pickerStyle(.segmented)
            if p.outline != "none" {
                HStack {
                    Picker(T("Couleur"), selection: Binding(get: { p.outlineColor.hasPrefix("#") ? "custom" : p.outlineColor }, set: { v in
                        b(\.outlineColor).wrappedValue = v == "custom" ? "#8B7CF6" : v
                    })) { Text(T("Automatique")).tag(""); Text(T("Couleur de l’espace")).tag("space"); Text(T("Personnalisée")).tag("custom") }
                    if p.outlineColor.hasPrefix("#") {
                        ColorPicker("", selection: Binding(get: { Color(nsColor: NSColor(hex: p.outlineColor)) }, set: { b(\.outlineColor).wrappedValue = NSColor($0).hexString }), supportsOpacity: false).labelsHidden()
                    }
                }
                slider(T("Épaisseur"), b(\.outlineWidth), 1...6, "\(Int(p.outlineWidth)) pt")
                Toggle(T("Aussi quand une seule page est affichée (pas seulement en split view)"), isOn: b(\.outlineAlways))
            }
        }
        Section(title: T("Sidebar"), icon: "sidebar.left") {
            Picker(T("Position"), selection: b(\.sidebarRight)) { Text(T("À gauche")).tag(false); Text(T("À droite")).tag(true) }.pickerStyle(.segmented)
            Toggle(T("Mode compact (onglets plus serrés)"), isOn: b(\.compact))
        }
        Section(title: T("Texte de l’interface"), icon: "textformat.size") {
            slider(T("Taille"), b(\.scale), 0.85...1.3, "\(Int((p.scale * 100).rounded())) %")
            Picker(T("Police"), selection: b(\.font)) {
                Text(T("Système")).tag("system"); Text(T("Arrondie")).tag("rounded"); Text(T("Serif")).tag("serif"); Text(T("Monospace")).tag("mono")
            }.pickerStyle(.segmented)
            Picker(T("Police de tous les sites"), selection: Binding(get: { p.siteFont }, set: { v in b(\.siteFont).wrappedValue = v; WebEngine.shared.addonsChanged() })) {
                Text(T("Celle de chaque site")).tag(""); Text(T("Système (San Francisco)")).tag("system"); Text(T("Serif (New York)")).tag("serif")
                Text(T("Arrondie")).tag("rounded"); Text(T("Monospace")).tag("mono")
            }
            Text(T("Le Boost d’un site peut choisir une autre police pour ce site.")).font(.caption).foregroundStyle(.secondary)
        }
        Section(title: T("Lueur, sons et animations"), icon: "sparkles") {
            Toggle(T("Lueur pendant le chargement"), isOn: Binding(get: { store.state.settings.glow }, set: { v in store.mutate { $0.settings.glow = v } }))
            if store.state.settings.glow {
                HStack {
                    Picker(T("Couleur de la lueur"), selection: Binding(get: { p.glowColor.isEmpty ? "" : "custom" }, set: { v in b(\.glowColor).wrappedValue = v.isEmpty ? "" : "#8B7CF6" })) {
                        Text(T("Couleur de l’espace")).tag(""); Text(T("Personnalisée")).tag("custom")
                    }
                    if !p.glowColor.isEmpty {
                        ColorPicker("", selection: Binding(get: { Color(nsColor: NSColor(hex: p.glowColor)) }, set: { b(\.glowColor).wrappedValue = NSColor($0).hexString }), supportsOpacity: false).labelsHidden()
                    }
                }
            }
            Toggle(T("Sons de l’interface"), isOn: Binding(get: { store.state.settings.sounds }, set: { v in store.mutate { $0.settings.sounds = v } }))
            Toggle(T("Réduire les animations"), isOn: b(\.reduceMotion))
        }
        Section(title: T("Thème de nuit"), icon: "moon.stars") {
            Toggle(T("Changer les couleurs des espaces la nuit"), isOn: b(\.night))
            if p.night {
                HStack {
                    Picker(T("De"), selection: b(\.nightFrom)) { ForEach(0..<24, id: \.self) { Text("\($0) h").tag($0) } }.frame(width: 130)
                    Picker(T("à"), selection: b(\.nightTo)) { ForEach(0..<24, id: \.self) { Text("\($0) h").tag($0) } }.frame(width: 130)
                    Spacer()
                }
                Text(T("Choisis les couleurs de nuit de chaque espace dans « Modifier l’espace ». Sans couleur de nuit, l’espace ne change pas.")).font(.caption).foregroundStyle(.secondary)
            }
        }
        Section(title: T("Page « nouvel onglet »"), icon: "plus.square.on.square") {
            Toggle(T("Heure et date"), isOn: b(\.ntClock))
            Toggle(T("Raccourcis vers tes sites les plus visités"), isOn: b(\.ntShortcuts))
            TextField(T("Message (facultatif)"), text: b(\.ntMessage))
            HStack {
                Text(T("Fond d’écran"))
                Spacer()
                if !p.ntBackground.isEmpty { Button(T("Retirer")) { b(\.ntBackground).wrappedValue = "" } }
                Button(T("Choisir une image…")) { pickNewTabBackground() }
            }
            Text(T("Affichée quand aucun onglet n’est ouvert dans l’espace.")).font(.caption).foregroundStyle(.secondary)
        }
    }
    private func slider(_ title: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, _ value: String) -> some View {
        HStack {
            Text(title).frame(width: 170, alignment: .leading)
            Slider(value: v, in: r)
            Text(value).monospacedDigit().foregroundStyle(.secondary).frame(width: 58, alignment: .trailing)
        }
    }
    private func pickNewTabBackground() {
        let o = NSOpenPanel()
        o.allowedContentTypes = [.image]
        guard o.runModal() == .OK, let u = o.url else { return }
        let ext = u.pathExtension.lowercased()
        let name = (0..<16).map { _ in String("0123456789abcdef".randomElement()!) }.joined() + "." + (ext == "jpeg" ? "jpg" : (ext.isEmpty ? "png" : ext))
        guard name.range(of: backgroundFileRE, options: .regularExpression) != nil else { return }
        try? FileManager.default.createDirectory(at: Paths.backgrounds, withIntermediateDirectories: true)
        guard (try? FileManager.default.copyItem(at: u, to: Paths.backgrounds.appendingPathComponent(name))) != nil else { return }
        b(\.ntBackground).wrappedValue = name
    }
}

// MARK: - Modifier l'espace : galerie, grain, couleurs de nuit, export / import
struct SpaceThemeSection: View {
    @Environment(Store.self) var store
    let spaceId: String
    @State private var note = ""
    var body: some View {
        if let sp = store.space(spaceId) {
            SwiftUI.Section(T("Galerie de thèmes")) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(74), spacing: 8), count: 5), spacing: 8) {
                    ForEach(ThemePreset.all) { t in
                        let on = sp.color == t.color && sp.look.grad == t.grad
                        Button { store.updateSpace(spaceId) { t.apply(to: &$0) } } label: {
                            VStack(spacing: 4) {
                                ZStack {
                                    LinearGradient(colors: [Color(nsColor: NSColor(hex: t.color)), Color(nsColor: NSColor(hex: t.grad))], startPoint: .topLeading, endPoint: .bottomTrailing)
                                    GrainLayer(amount: t.grain)
                                }
                                .frame(width: 66, height: 40).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(on ? 0.8 : 0.12), lineWidth: on ? 2 : 1))
                                Text(T(t.name)).font(.caption2).lineLimit(1)
                            }
                        }.buttonStyle(.plain)
                    }
                }
                Slider(value: Binding(get: { sp.look.grain }, set: { v in store.updateSpace(spaceId) { $0.look.grain = v } }), in: 0...1) { Text(T("Grain")) }
                HStack {
                    Button(T("Copier le code du thème")) {
                        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(ThemeCode.make(sp), forType: .string)
                        note = T("Code copié : envoie-le, il s’importe avec « Importer un thème ».")
                    }
                    Button(T("Exporter…")) { export(sp) }
                    Button(T("Importer un thème…")) { importTheme() }
                    Spacer()
                }
                if !note.isEmpty { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            SwiftUI.Section(T("Couleurs de nuit")) {
                Toggle(T("Couleurs différentes la nuit"), isOn: Binding(get: { !sp.look.nightColor.isEmpty }, set: { v in
                    store.updateSpace(spaceId) { $0.look.nightColor = v ? "#1D1B2E" : ""; $0.look.nightGrad = v ? "#3A2F6B" : "" }
                    Night.shared.update()
                }))
                if !sp.look.nightColor.isEmpty {
                    ColorPicker(T("Couleur de nuit"), selection: Binding(get: { Color(nsColor: NSColor(hex: sp.look.nightColor)) }, set: { c in store.updateSpace(spaceId) { $0.look.nightColor = NSColor(c).hexString } }), supportsOpacity: false)
                    ColorPicker(T("2e couleur de nuit"), selection: Binding(get: { Color(nsColor: NSColor(hex: sp.look.nightGrad.isEmpty ? sp.look.nightColor : sp.look.nightGrad)) }, set: { c in store.updateSpace(spaceId) { $0.look.nightGrad = NSColor(c).hexString } }), supportsOpacity: false)
                    if !store.state.settings.ui.night {
                        Button(T("Activer le thème de nuit (Réglages › Apparence)")) { store.mutate { $0.settings.ui.night = true }; Night.shared.update() }
                    } else {
                        Text(T("Actif de {0} h à {1} h.", store.state.settings.ui.nightFrom, store.state.settings.ui.nightTo)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
    private func export(_ sp: Space) {
        let p = NSSavePanel()
        p.nameFieldStringValue = "\(sp.name.isEmpty ? "Theme" : sp.name).heontheme"
        guard p.runModal() == .OK, let u = p.url else { return }
        try? ThemeCode.make(sp).write(to: u, atomically: true, encoding: .utf8)
    }
    private func importTheme() {
        let a = NSAlert()
        a.messageText = T("Importer un thème")
        a.informativeText = T("Colle un code de thème, ou choisis un fichier .heontheme.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "heon-theme:…"
        field.stringValue = NSPasteboard.general.string(forType: .string).flatMap { $0.hasPrefix(ThemeCode.prefix) ? $0 : nil } ?? ""
        a.accessoryView = field
        a.addButton(withTitle: T("Importer")); a.addButton(withTitle: T("Choisir un fichier…")); a.addButton(withTitle: T("Annuler"))
        var text = ""
        switch a.runModal() {
        case .alertFirstButtonReturn: text = field.stringValue
        case .alertSecondButtonReturn:
            let o = NSOpenPanel()
            guard o.runModal() == .OK, let u = o.url, let s = try? String(contentsOf: u, encoding: .utf8) else { return }
            text = s
        default: return
        }
        guard let t = ThemeCode.parse(text) else { note = T("Ce code de thème n’est pas valide."); return }
        store.updateSpace(spaceId) { t.apply(to: &$0) }
        Night.shared.update()
        note = T("Thème « {0} » appliqué.", t.name)
    }
}
