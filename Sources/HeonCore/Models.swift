// Héon — modèle de données.
// Même format JSON que la version Electron (userData/state.json dans ~/Library/Application Support/Arco) :
// tes espaces, onglets, dossiers et réglages sont repris tels quels, et restent lisibles par l'ancienne version.
import Foundation

public typealias Millis = Double

public func nowMs() -> Millis { (Date().timeIntervalSince1970 * 1000).rounded() }

public func uid(_ prefix: String = "") -> String {
    let chars = Array("abcdefghijklmnopqrstuvwxyz0123456789")
    var s = prefix
    for _ in 0..<7 { s.append(chars[Int.random(in: 0..<chars.count)]) }
    let t = String(Int(nowMs()), radix: 36)
    s += String(t.suffix(4))
    return s
}

// Lecture tolérante : une clé absente ou d'un mauvais type prend la valeur par défaut.
extension KeyedDecodingContainer {
    func v<T: Decodable>(_ key: Key, _ def: @autoclosure () -> T) -> T {
        ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? def()
    }
    func o<T: Decodable>(_ key: Key) -> T? {
        (try? decodeIfPresent(T.self, forKey: key)) ?? nil
    }
}

public struct Background: Codable, Equatable, Hashable {
    public var file: String
    public var kind: String // image | video
    public var blur: Double
    public var dim: Double
    public init(file: String, kind: String, blur: Double = 0, dim: Double = 0.15) {
        self.file = file; self.kind = kind; self.blur = blur; self.dim = dim
    }
}

/// Apparence d'un espace.
public struct Look: Codable, Equatable, Hashable {
    public var grad: String = ""      // 2e couleur du dégradé (#RRGGBB) ou ""
    public var anim: Bool = false     // dégradé animé
    public var tint: Double = 0.74    // intensité de la teinte (0.3…1)
    public var theme: String = "auto" // auto (d'après la couleur) | light | dark | system (suit macOS)
    public var bg: Background? = nil
    public var grain: Double = 0          // texture « grain » sur le fond (0…1)
    public var nightColor: String = ""    // couleur de l'espace la nuit (#RRGGBB) ou "" (pas de thème de nuit)
    public var nightGrad: String = ""     // 2e couleur du dégradé la nuit ou ""
    public init() {}
    enum K: String, CodingKey { case grad, anim, tint, theme, bg, grain, nightColor, nightGrad }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        grad = c.v(.grad, ""); anim = c.v(.anim, false); tint = c.v(.tint, 0.74); theme = c.v(.theme, "auto"); bg = c.o(.bg)
        grain = c.v(.grain, 0); nightColor = c.v(.nightColor, ""); nightGrad = c.v(.nightGrad, "")
        self = Look.sanitize(self)
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: K.self)
        try c.encode(grad, forKey: .grad); try c.encode(anim, forKey: .anim); try c.encode(tint, forKey: .tint)
        try c.encode(theme, forKey: .theme); try c.encode(bg, forKey: .bg)
        if grain > 0 { try c.encode(grain, forKey: .grain) }
        if !nightColor.isEmpty { try c.encode(nightColor, forKey: .nightColor); try c.encode(nightGrad, forKey: .nightGrad) }
    }
}

public struct LiveSource: Codable, Equatable, Hashable {
    public var kind: String   // github | rss | youtube
    public var source: String // « owner/repo » (ou vide : mes PR), URL du flux, URL ou @nom de la chaîne
    public var refreshedAt: Millis = 0
    public var error: String? = nil
    public init(kind: String, source: String) { self.kind = kind; self.source = source }
}

public struct Folder: Codable, Equatable, Hashable {
    public var id: String
    public var name: String
    public var open: Bool
    public var children: [Node]
    public var live: LiveSource?
    public init(id: String = uid("f_"), name: String, open: Bool = true, children: [Node] = [], live: LiveSource? = nil) {
        self.id = id; self.name = name; self.open = open; self.children = children; self.live = live
    }
}

public enum Node: Codable, Equatable, Hashable {
    case tab(String)
    case folder(Folder)

    enum K: String, CodingKey { case type, id, name, open, children, live }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        let type: String = c.v(.type, "")
        let id: String = c.v(.id, "")
        if type == "folder" {
            self = .folder(Folder(id: id.isEmpty ? uid("f_") : id, name: c.v(.name, ""), open: c.v(.open, true),
                                  children: (c.o(.children) as Lossy<Node>?)?.items ?? [], live: c.o(.live)))
        } else if type == "tab", !id.isEmpty {
            self = .tab(id)
        } else {
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "nœud inconnu")
        }
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: K.self)
        switch self {
        case .tab(let id):
            try c.encode("tab", forKey: .type); try c.encode(id, forKey: .id)
        case .folder(let f):
            try c.encode("folder", forKey: .type); try c.encode(f.id, forKey: .id); try c.encode(f.name, forKey: .name)
            try c.encode(f.open, forKey: .open); try c.encode(f.children, forKey: .children)
            try c.encodeIfPresent(f.live, forKey: .live)
        }
    }
    public var tabId: String? { if case .tab(let id) = self { return id }; return nil }
    public var folder: Folder? { if case .folder(let f) = self { return f }; return nil }
    public var id: String { switch self { case .tab(let i): return i; case .folder(let f): return f.id } }
}

/// Tableau qui ignore les éléments illisibles au lieu d'échouer en bloc.
struct Lossy<T: Decodable>: Decodable {
    var items: [T]
    init(from d: Decoder) throws {
        var c = try d.unkeyedContainer()
        var out: [T] = []
        while !c.isAtEnd {
            if let x = try? c.decode(T.self) { out.append(x) } else { _ = try? c.decode(Skip.self) }
        }
        items = out
    }
    struct Skip: Decodable {}
}

public struct Space: Codable, Equatable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var emoji: String
    public var color: String
    public var look: Look
    public var pinned: [Node]
    public var today: [String]
    public var isolated: Bool      // profil séparé (cookies, comptes)
    public var isPrivate: Bool     // espace privé (jamais enregistré)
    public var notes: String = ""  // carnet de l'espace (barre latérale)
    public init(name: String, emoji: String = "", color: String = "#B9A9F0") {
        id = uid("s_"); self.name = name; self.emoji = emoji; self.color = color
        look = Look(); pinned = []; today = []; isolated = false; isPrivate = false
    }
    enum K: String, CodingKey { case id, name, emoji, color, look, pinned, today, isolated, `private`, notes }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        id = c.v(.id, uid("s_")); name = c.v(.name, "Espace"); emoji = c.v(.emoji, ""); color = c.v(.color, "#B9A9F0")
        look = c.v(.look, Look()); pinned = (c.o(.pinned) as Lossy<Node>?)?.items ?? []
        today = c.v(.today, [String]()); isolated = c.v(.isolated, false); isPrivate = c.v(.private, false)
        notes = c.v(.notes, "")
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: K.self)
        try c.encode(id, forKey: .id); try c.encode(name, forKey: .name); try c.encode(emoji, forKey: .emoji)
        try c.encode(color, forKey: .color); try c.encode(look, forKey: .look); try c.encode(pinned, forKey: .pinned)
        try c.encode(today, forKey: .today)
        if isolated { try c.encode(true, forKey: .isolated) }
        if isPrivate { try c.encode(true, forKey: .private) }
        if !notes.isEmpty { try c.encode(notes, forKey: .notes) }
    }
}

public struct Tab: Codable, Equatable, Identifiable, Hashable {
    public var id: String
    public var url: String
    public var title: String
    public var favicon: String
    public var createdAt: Millis
    public var lastActive: Millis
    public var pinnedUrl: String?
    public var customTitle: String? // renommé par l'utilisateur (ou l'IA)
    public var group: String?       // groupe dans les onglets du jour
    public init(url: String, title: String = "", pinnedUrl: String? = nil) {
        id = uid("t_"); self.url = url; self.title = title; favicon = ""
        createdAt = nowMs(); lastActive = createdAt; self.pinnedUrl = pinnedUrl
    }
    enum K: String, CodingKey { case id, url, title, favicon, createdAt, lastActive, pinnedUrl, customTitle, group }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        id = c.v(.id, uid("t_")); url = c.v(.url, "about:blank"); title = c.v(.title, ""); favicon = c.v(.favicon, "")
        createdAt = c.v(.createdAt, nowMs()); lastActive = c.v(.lastActive, createdAt); pinnedUrl = c.o(.pinnedUrl)
        customTitle = c.o(.customTitle); group = c.o(.group)
    }
}

public struct ArchiveEntry: Codable, Equatable, Hashable {
    public var url: String
    public var title: String
    public var favicon: String
    public var archivedAt: Millis
    public var space: String
    public init(url: String, title: String, favicon: String, archivedAt: Millis = nowMs(), space: String) {
        self.url = url; self.title = title; self.favicon = favicon; self.archivedAt = archivedAt; self.space = space
    }
    enum K: String, CodingKey { case url, title, favicon, archivedAt, space }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        url = c.v(.url, ""); title = c.v(.title, ""); favicon = c.v(.favicon, ""); archivedAt = c.v(.archivedAt, 0); space = c.v(.space, "")
    }
}

public struct Split: Codable, Equatable, Hashable {
    public var a: String
    public var b: String
    public var ratio: Double
    public init(a: String, b: String, ratio: Double = 0.5) { self.a = a; self.b = b; self.ratio = ratio }
    enum K: String, CodingKey { case a, b, ratio }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        a = try c.decode(String.self, forKey: .a); b = try c.decode(String.self, forKey: .b); ratio = c.v(.ratio, 0.5)
    }
}

public struct LinkRule: Codable, Equatable, Hashable {
    public var host: String
    public var spaceId: String
    public init(host: String, spaceId: String) { self.host = host; self.spaceId = spaceId }
}

public struct Settings: Codable, Equatable {
    public var searchEngine = "google"
    public var archiveAfterHours: Double = 12
    public var sidebarVisible = true
    public var sidebarWidth: Double = 250
    public var sleepAfterMinutes: Double = 60
    public var siteZoom: [String: Double] = [:]   // niveau façon Chromium : facteur = 1,2^niveau
    public var linkRules: [LinkRule] = []
    public var externalLinks = "little"           // little | tab
    public var keepAlive: [String] = []           // sites ajoutés à « ne jamais mettre en veille »
    public var sounds = true
    public var shortcutTips = true
    public var calendarURL = ""                   // lien ICS privé (agenda en direct)
    public var aiEnabled = false                  // fonctions IA (clé API dans le trousseau)
    public var aiProvider = "local"               // claude (clé API) | codex (CLI Codex) | openrouter (connexion OAuth) | local (Ollama / LM Studio)
    public var aiOpenRouterModel = "anthropic/claude-sonnet-5.5"
    public var aiLocalApp = "ollama"              // ollama | lmstudio
    public var aiLocalModel = ""                  // vide = le premier modèle installé
    public var syncEnabled = false                // synchro iCloud chiffrée
    public var blockerLists: [String]? = nil      // listes du bloqueur cochées (nil = choix par défaut)
    public var glow = true                        // lueur de chargement
    public var splitView = true                   // split view (deux onglets côte à côte) proposé
    public var searchSuggestions = true           // suggestions du moteur de recherche pendant la frappe
    public var aiShortTitles = true               // titres d'onglets courts écrits par l'IA (nouveaux onglets)
    public var aiMemory = true                    // l'IA se souvient de ce que l'utilisateur lui demande de retenir
    public var ui = UIPrefs()                     // apparence de Héon (icône, pages, sidebar, police, nouvel onglet…)
    public init() {}
    enum K: String, CodingKey {
        case searchEngine, archiveAfterHours, sidebarVisible, sidebarWidth, sleepAfterMinutes, siteZoom, linkRules, externalLinks
        case keepAlive, sounds, shortcutTips, calendarURL, aiEnabled, aiProvider, aiOpenRouterModel, aiLocalApp, aiLocalModel, syncEnabled, blockerLists, glow, splitView, searchSuggestions, aiShortTitles, aiMemory, ui
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        let def = Settings()
        searchEngine = c.v(.searchEngine, def.searchEngine)
        archiveAfterHours = c.v(.archiveAfterHours, def.archiveAfterHours)
        sidebarVisible = c.v(.sidebarVisible, def.sidebarVisible)
        sidebarWidth = c.v(.sidebarWidth, def.sidebarWidth)
        sleepAfterMinutes = c.v(.sleepAfterMinutes, def.sleepAfterMinutes)
        siteZoom = c.v(.siteZoom, [String: Double]()).filter { $0.value.isFinite && $0.value != 0 }.mapValues { min(4.5, max(-3, $0)) }
        linkRules = (c.o(.linkRules) as Lossy<LinkRule>?)?.items ?? []
        externalLinks = c.v(.externalLinks, def.externalLinks)
        keepAlive = c.v(.keepAlive, [String]())
        sounds = c.v(.sounds, true); shortcutTips = c.v(.shortcutTips, true)
        calendarURL = c.v(.calendarURL, ""); aiEnabled = c.v(.aiEnabled, false); aiProvider = c.v(.aiProvider, "local"); aiOpenRouterModel = c.v(.aiOpenRouterModel, def.aiOpenRouterModel); aiLocalApp = c.v(.aiLocalApp, "ollama"); aiLocalModel = c.v(.aiLocalModel, ""); syncEnabled = c.v(.syncEnabled, false)
        blockerLists = c.o(.blockerLists); glow = c.v(.glow, true); splitView = c.v(.splitView, true); searchSuggestions = c.v(.searchSuggestions, true)
        aiShortTitles = c.v(.aiShortTitles, true); aiMemory = c.v(.aiMemory, true)
        ui = c.v(.ui, UIPrefs())
    }
}

/// Apparence de Héon (réglages › Apparence). Lecture tolérante : chaque valeur absente ou hors limites prend sa valeur par défaut.
public struct UIPrefs: Codable, Equatable, Hashable {
    public var appIcon = "classic"        // classic | space | noir | sepia | negative
    public var corner: Double = 10        // arrondi des pages (0…24)
    public var gap: Double = 8            // marge autour des pages (0…24)
    public var shadow: Double = 1         // force de l'ombre des pages (0…2)
    public var sidebarRight = false       // sidebar à droite
    public var compact = false            // onglets plus serrés
    public var scale: Double = 1          // taille du texte de l'interface (0.85…1.3)
    public var font = "system"            // system | rounded | serif | mono
    public var glowColor = ""             // couleur de la lueur de chargement ("" = celle de l'espace)
    public var reduceMotion = false       // animations réduites
    public var outline = "subtle"         // contour de la page sélectionnée : none | subtle | thick | glow
    public var outlineColor = ""          // "" = automatique, "space" = couleur de l'espace, ou #RRGGBB
    public var outlineWidth: Double = 2   // 1…6
    public var outlineAlways = false      // aussi quand une seule page est affichée
    public var night = false              // thème de nuit (couleurs de nuit des espaces)
    public var nightFrom: Int = 20        // heure de début (0…23)
    public var nightTo: Int = 7           // heure de fin (0…23)
    public var ntClock = true             // page « nouvel onglet » : heure
    public var ntMessage = ""             // message perso
    public var ntShortcuts = true         // raccourcis vers les sites les plus visités
    public var ntBackground = ""          // image de fond (fichier dans backgrounds/) ou ""
    public var siteFont = ""              // police de tous les sites : "" | system | serif | rounded | mono
    public init() {}
    enum K: String, CodingKey {
        case appIcon, corner, gap, shadow, sidebarRight, compact, scale, font, glowColor, reduceMotion, outline, outlineColor, outlineWidth, outlineAlways
        case night, nightFrom, nightTo, ntClock, ntMessage, ntShortcuts, ntBackground, siteFont
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        let def = UIPrefs()
        func clamp(_ v: Double, _ lo: Double, _ hi: Double, _ dv: Double) -> Double { v.isFinite ? min(hi, max(lo, v)) : dv }
        appIcon = c.v(.appIcon, def.appIcon)
        corner = clamp(c.v(.corner, def.corner), 0, 24, def.corner); gap = clamp(c.v(.gap, def.gap), 0, 24, def.gap)
        shadow = clamp(c.v(.shadow, def.shadow), 0, 2, def.shadow)
        sidebarRight = c.v(.sidebarRight, false); compact = c.v(.compact, false)
        scale = clamp(c.v(.scale, 1), 0.85, 1.3, 1); font = c.v(.font, def.font)
        glowColor = c.v(.glowColor, ""); reduceMotion = c.v(.reduceMotion, false)
        outline = ["none", "subtle", "thick", "glow"].contains(c.v(.outline, "")) ? c.v(.outline, "") : def.outline
        outlineColor = c.v(.outlineColor, ""); outlineWidth = clamp(c.v(.outlineWidth, 2), 1, 6, 2); outlineAlways = c.v(.outlineAlways, false)
        night = c.v(.night, false); nightFrom = min(23, max(0, c.v(.nightFrom, 20))); nightTo = min(23, max(0, c.v(.nightTo, 7)))
        ntClock = c.v(.ntClock, true); ntMessage = c.v(.ntMessage, ""); ntShortcuts = c.v(.ntShortcuts, true); ntBackground = c.v(.ntBackground, "")
        siteFont = c.v(.siteFont, "")
    }
}

/// Groupe d'onglets mis de côté (retirés de la sidebar, rouverts d'un clic).
public struct Stash: Codable, Equatable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var createdAt: Millis
    public var spaceId: String
    public var items: [ArchiveEntry]
    public init(name: String, spaceId: String, items: [ArchiveEntry]) {
        id = uid("st_"); self.name = name; createdAt = nowMs(); self.spaceId = spaceId; self.items = items
    }
}

public struct BrowserState: Codable, Equatable {
    public var version = 1
    public var spaces: [Space]
    public var favorites: [String] = []
    public var tabs: [String: Tab] = [:]
    public var activeSpaceId: String
    public var activeTabBySpace: [String: String?] = [:]
    public var archive: [ArchiveEntry] = []
    public var stashes: [Stash] = []
    public var split: Split? = nil
    public var settings = Settings()
    public var onboarded = false
    public var importedArc = false
    public var modifiedAt: Millis = 0   // pour la synchro

    public init() {
        let s = Space(name: T("Perso"), emoji: "🏠", color: "#B9A9F0")
        spaces = [s]; activeSpaceId = s.id
    }
    enum K: String, CodingKey { case version, spaces, favorites, tabs, activeSpaceId, activeTabBySpace, archive, stashes, split, settings, onboarded, importedArc, modifiedAt }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        version = c.v(.version, 1)
        spaces = (c.o(.spaces) as Lossy<Space>?)?.items ?? []
        favorites = c.v(.favorites, [String]())
        tabs = c.v(.tabs, [String: Tab]())
        activeSpaceId = c.v(.activeSpaceId, "")
        activeTabBySpace = c.v(.activeTabBySpace, [String: String?]())
        archive = (c.o(.archive) as Lossy<ArchiveEntry>?)?.items ?? []
        stashes = (c.o(.stashes) as Lossy<Stash>?)?.items ?? []
        split = c.o(.split)
        settings = c.v(.settings, Settings())
        onboarded = c.v(.onboarded, false); importedArc = c.v(.importedArc, false)
        modifiedAt = c.v(.modifiedAt, 0)
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: K.self)
        try c.encode(version, forKey: .version); try c.encode(spaces, forKey: .spaces); try c.encode(favorites, forKey: .favorites)
        try c.encode(tabs, forKey: .tabs); try c.encode(activeSpaceId, forKey: .activeSpaceId)
        // null explicite comme la version Electron
        var nested = c.nestedContainer(keyedBy: AnyKey.self, forKey: .activeTabBySpace)
        for (k, v) in activeTabBySpace {
            if let v { try nested.encode(v, forKey: AnyKey(k)) } else { try nested.encodeNil(forKey: AnyKey(k)) }
        }
        try c.encode(archive, forKey: .archive)
        try c.encode(stashes, forKey: .stashes)
        if let split { try c.encode(split, forKey: .split) } else { try c.encodeNil(forKey: .split) }
        try c.encode(settings, forKey: .settings); try c.encode(onboarded, forKey: .onboarded)
        try c.encode(importedArc, forKey: .importedArc); try c.encode(modifiedAt, forKey: .modifiedAt)
    }
}

struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ s: String) { stringValue = s }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

// ---------- historique (history.json) ----------
public struct HistoryEntry: Codable, Equatable, Hashable {
    public var url: String
    public var title: String
    public var visits: Int
    public var last: Millis
    public var favicon: String
    public init(url: String, title: String, visits: Int = 1, last: Millis = nowMs(), favicon: String = "") {
        self.url = url; self.title = title; self.visits = visits; self.last = last; self.favicon = favicon
    }
    enum K: String, CodingKey { case url, title, visits, last, favicon }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        url = c.v(.url, ""); title = c.v(.title, ""); visits = c.v(.visits, 1); last = c.v(.last, 0); favicon = c.v(.favicon, "")
    }
}

public enum Palette {
    public struct Color: Hashable { public let name: String; public let hex: String }
    public static var colors: [Color] {
        [
            Color(name: T("Lavande"), hex: "#B9A9F0"), Color(name: T("Ciel"), hex: "#9CC8F2"),
            Color(name: T("Menthe"), hex: "#9EDCC2"), Color(name: T("Citron"), hex: "#F2DE8A"),
            Color(name: T("Pêche"), hex: "#F7BE9A"), Color(name: T("Rose"), hex: "#F3A9C6"),
            Color(name: T("Corail"), hex: "#EE8C7E"), Color(name: T("Sauge"), hex: "#B8C9A3"),
            Color(name: T("Sable"), hex: "#DCCDB8"), Color(name: T("Ardoise"), hex: "#5B6478"),
            Color(name: T("Nuit"), hex: "#2B2D42"), Color(name: T("Forêt"), hex: "#2F5D50"),
            Color(name: T("Prune"), hex: "#4A2F5D"), Color(name: T("Encre"), hex: "#1E3A5F"),
        ]
    }
}

public struct Engine: Hashable { public let key: String; public let name: String; public let url: String }
public enum Engines {
    public static let all: [Engine] = [
        Engine(key: "google", name: "Google", url: "https://www.google.com/search?q=%s"),
        Engine(key: "duckduckgo", name: "DuckDuckGo", url: "https://duckduckgo.com/?q=%s"),
        Engine(key: "bing", name: "Bing", url: "https://www.bing.com/search?q=%s"),
        Engine(key: "ecosia", name: "Ecosia", url: "https://www.ecosia.org/search?q=%s"),
        Engine(key: "brave", name: "Brave Search", url: "https://search.brave.com/search?q=%s"),
        Engine(key: "kagi", name: "Kagi", url: "https://kagi.com/search?q=%s"),
        Engine(key: "perplexity", name: "Perplexity", url: "https://www.perplexity.ai/search?q=%s"),
        Engine(key: "chatgpt", name: "ChatGPT", url: "https://chatgpt.com/?q=%s"),
    ]
    public static func get(_ key: String) -> Engine { all.first { $0.key == key } ?? all[0] }
}
