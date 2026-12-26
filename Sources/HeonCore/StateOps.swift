// Héon — opérations sur l'état (pures, testées).
// Architecture inspirée de TCA : un seul état, des actions nommées, un « reducer » qui les applique.
// L'interface ne fait que rendre l'état et envoyer des actions (Store.send dans l'app).
import Foundation

public enum Zone: String, Codable { case fav, pinned, today }

public struct Location: Equatable {
    public var zone: Zone
    public var spaceId: String?
    public var folderId: String?
    public var index: Int
}

public struct Target: Equatable {
    public var zone: Zone
    public var spaceId: String?
    public var folderId: String?
    public var index: Int?
    public init(zone: Zone, spaceId: String? = nil, folderId: String? = nil, index: Int? = nil) {
        self.zone = zone; self.spaceId = spaceId; self.folderId = folderId; self.index = index
    }
}

// ---------- parcours de l'arbre ----------
public func walkNodes(_ nodes: [Node], _ fn: (Node, Folder?) -> Void, parent: Folder? = nil) {
    for n in nodes {
        fn(n, parent)
        if case .folder(let f) = n { walkNodes(f.children, fn, parent: f) }
    }
}

public func tabIds(in nodes: [Node]) -> [String] {
    var out: [String] = []
    walkNodes(nodes) { n, _ in if let id = n.tabId { out.append(id) } }
    return out
}

/// Modifie le tableau de nœuds qui contient `folderId` (ou la racine si nil). Renvoie true si trouvé.
@discardableResult
func mutateContainer(_ nodes: inout [Node], folderId: String?, _ fn: (inout [Node]) -> Void) -> Bool {
    guard let folderId else { fn(&nodes); return true }
    for i in nodes.indices {
        if case .folder(var f) = nodes[i] {
            if f.id == folderId { fn(&f.children); nodes[i] = .folder(f); return true }
            if mutateContainer(&f.children, folderId: folderId, fn) { nodes[i] = .folder(f); return true }
        }
    }
    return false
}

@discardableResult
public func mutateFolder(_ nodes: inout [Node], id: String, _ fn: (inout Folder) -> Void) -> Bool {
    for i in nodes.indices {
        if case .folder(var f) = nodes[i] {
            if f.id == id { fn(&f); nodes[i] = .folder(f); return true }
            if mutateFolder(&f.children, id: id, fn) { nodes[i] = .folder(f); return true }
        }
    }
    return false
}

/// Retire un nœud (onglet ou dossier) où qu'il soit. Renvoie le nœud et son emplacement (dossier parent, index).
func removeNode(_ nodes: inout [Node], id: String, parent: String? = nil) -> (Node, String?, Int)? {
    if let i = nodes.firstIndex(where: { $0.id == id }) {
        let n = nodes.remove(at: i)
        return (n, parent, i)
    }
    for i in nodes.indices {
        if case .folder(var f) = nodes[i] {
            if let r = removeNode(&f.children, id: id, parent: f.id) { nodes[i] = .folder(f); return r }
        }
    }
    return nil
}

public func findFolder(_ nodes: [Node], id: String) -> Folder? {
    for n in nodes {
        if case .folder(let f) = n {
            if f.id == id { return f }
            if let x = findFolder(f.children, id: id) { return x }
        }
    }
    return nil
}

func contains(_ folder: Folder, folderId: String) -> Bool {
    var hit = false
    walkNodes(folder.children) { n, _ in if case .folder(let f) = n, f.id == folderId { hit = true } }
    return hit
}

extension BrowserState {
    public func space(_ id: String?) -> Space? { spaces.first { $0.id == id } }
    public var activeSpace: Space? { space(activeSpaceId) }
    public func spaceIndex(_ id: String?) -> Int? { spaces.firstIndex { $0.id == id } }

    public var allTabIds: [String] {
        var out = favorites
        for sp in spaces { out += tabIds(in: sp.pinned); out += sp.today }
        return out
    }

    public func locate(_ tabId: String) -> Location? {
        if let i = favorites.firstIndex(of: tabId) { return Location(zone: .fav, spaceId: nil, folderId: nil, index: i) }
        for sp in spaces {
            if let i = sp.today.firstIndex(of: tabId) { return Location(zone: .today, spaceId: sp.id, folderId: nil, index: i) }
            if let l = Self.locateIn(sp.pinned, tabId, parent: nil) { return Location(zone: .pinned, spaceId: sp.id, folderId: l.0, index: l.1) }
        }
        return nil
    }
    static func locateIn(_ nodes: [Node], _ id: String, parent: String?) -> (String?, Int)? {
        for (i, n) in nodes.enumerated() {
            if n.tabId == id { return (parent, i) }
            if case .folder(let f) = n, let r = locateIn(f.children, id, parent: f.id) { return r }
        }
        return nil
    }

    /// Espace qui contient l'onglet (nil pour un favori).
    public func spaceOf(_ tabId: String) -> String? { locate(tabId)?.spaceId }

    public func folderSpace(_ folderId: String) -> String? {
        spaces.first { findFolder($0.pinned, id: folderId) != nil }?.id
    }

    /// Ordre visuel dans la sidebar : favoris, épinglés visibles, onglets du jour.
    public func visibleOrder() -> [String] {
        var out = favorites
        func rec(_ nodes: [Node]) {
            for n in nodes {
                switch n {
                case .tab(let id): out.append(id)
                case .folder(let f): if f.open { rec(f.children) }
                }
            }
        }
        if let sp = activeSpace { rec(sp.pinned); out += sp.today }
        return out
    }

    public func spaceTabIds(_ spaceId: String) -> [String] {
        guard let sp = space(spaceId) else { return [] }
        return tabIds(in: sp.pinned) + sp.today
    }

    public func isPinnedLike(_ tabId: String) -> Bool {
        guard let l = locate(tabId) else { return false }
        return l.zone != .today
    }

    public func displayTitle(_ tabId: String) -> String {
        guard let t = tabs[tabId] else { return "" }
        if let c = t.customTitle, !c.isEmpty { return c }
        if !t.title.isEmpty { return t.title }
        return URLs.hostOf(t.url).isEmpty ? T("Nouvel onglet") : URLs.hostOf(t.url)
    }

    // ---------- modifications ----------
    mutating func detach(_ tabId: String) {
        favorites.removeAll { $0 == tabId }
        for i in spaces.indices {
            spaces[i].today.removeAll { $0 == tabId }
            _ = removeNode(&spaces[i].pinned, id: tabId)
        }
    }

    /// Déplace un onglet. `index` est exprimé par rapport au conteneur AVANT le retrait de l'onglet.
    @discardableResult
    public mutating func moveTab(_ tabId: String, to target: Target) -> Bool {
        guard tabs[tabId] != nil else { return false }
        let from = locate(tabId)
        let tsid = target.spaceId ?? activeSpaceId
        guard target.zone == .fav || spaceIndex(tsid) != nil else { return false }
        if target.zone == .pinned, let fid = target.folderId, let si = spaceIndex(tsid), findFolder(spaces[si].pinned, id: fid) == nil { return false }
        detach(tabId)
        var index = target.index ?? Int.max
        if let from, from.zone == target.zone, from.spaceId == (target.zone == .fav ? nil : tsid), from.folderId == target.folderId, from.index < index, target.index != nil {
            index -= 1
        }
        switch target.zone {
        case .fav:
            favorites.insert(tabId, at: max(0, min(index, favorites.count)))
        case .today:
            let si = spaceIndex(tsid)!
            spaces[si].today.insert(tabId, at: max(0, min(index, spaces[si].today.count)))
        case .pinned:
            let si = spaceIndex(tsid)!
            mutateContainer(&spaces[si].pinned, folderId: target.folderId) { arr in
                arr.insert(.tab(tabId), at: max(0, min(index, arr.count)))
            }
        }
        if target.zone == .today { tabs[tabId]?.pinnedUrl = nil }
        else if tabs[tabId]?.pinnedUrl == nil { let u = tabs[tabId]?.url; tabs[tabId]?.pinnedUrl = u }
        return true
    }

    @discardableResult
    public mutating func moveFolder(_ folderId: String, to target: Target) -> Bool {
        guard target.zone == .pinned, let fromSpace = folderSpace(folderId), let fsi = spaceIndex(fromSpace) else { return false }
        let tsid = target.spaceId ?? fromSpace
        guard let tsi = spaceIndex(tsid) else { return false }
        let node = findFolder(spaces[fsi].pinned, id: folderId)!
        if let tf = target.folderId, tf == folderId || contains(node, folderId: tf) { return false }
        if let tf = target.folderId, findFolder(spaces[tsi].pinned, id: tf) == nil { return false }
        guard let (removed, parent, oldIndex) = removeNode(&spaces[fsi].pinned, id: folderId) else { return false }
        var index = target.index ?? Int.max
        if fsi == tsi, parent == target.folderId, oldIndex < index, target.index != nil { index -= 1 }
        mutateContainer(&spaces[tsi].pinned, folderId: target.folderId) { arr in
            arr.insert(removed, at: max(0, min(index, arr.count)))
        }
        return true
    }

    /// Supprime un onglet de l'état (et ses références).
    public mutating func removeTab(_ tabId: String) {
        detach(tabId)
        tabs[tabId] = nil
        for (k, v) in activeTabBySpace where v == tabId { activeTabBySpace[k] = .some(nil) }
        if let s = split, s.a == tabId || s.b == tabId { split = nil }
    }

    /// Déplace plusieurs onglets ensemble (glisser une sélection) : le premier va à la cible, les autres juste après, dans l'ordre.
    public mutating func moveTabs(_ ids: [String], to target: Target) {
        guard let first = ids.first else { return }
        moveTab(first, to: target)
        var prev = first
        for id in ids.dropFirst() {
            if target.index != nil, let l = locate(prev) {
                moveTab(id, to: Target(zone: l.zone, spaceId: l.spaceId, folderId: l.folderId, index: l.index + 1))
            } else { moveTab(id, to: Target(zone: target.zone, spaceId: target.spaceId, folderId: target.folderId)) }
            prev = id
        }
    }

    /// Met des onglets de côté (dans l'ordre donné) : ils quittent la sidebar, le groupe est gardé en tête de liste.
    @discardableResult
    public mutating func stash(_ ids: [String], name: String, spaceId: String) -> Stash? {
        let items = ids.compactMap { id in tabs[id].map { ArchiveEntry(url: $0.url, title: $0.customTitle ?? $0.title, favicon: $0.favicon, space: spaceId) } }
        guard !items.isEmpty else { return nil }
        let st = Stash(name: name, spaceId: spaceId, items: items)
        for id in ids { removeTab(id) }
        stashes.insert(st, at: 0)
        return st
    }
    /// Rouvre un groupe mis de côté dans les onglets du jour de son espace (ou de `fallbackSpace`), dans le même ordre.
    @discardableResult
    public mutating func restoreStash(_ stashId: String, fallbackSpace: String) -> [String] {
        guard let i = stashes.firstIndex(where: { $0.id == stashId }) else { return [] }
        let st = stashes.remove(at: i)
        let si = spaceIndex(st.spaceId).flatMap { spaces[$0].isPrivate ? nil : $0 } ?? spaceIndex(fallbackSpace) ?? 0
        var ids: [String] = []
        for it in st.items {
            var t = Tab(url: it.url, title: it.title)
            t.favicon = it.favicon
            tabs[t.id] = t
            ids.append(t.id)
        }
        spaces[si].today.insert(contentsOf: ids, at: 0)
        return ids
    }

    /// Nettoie un état chargé depuis le disque (références cassées, champs manquants).
    public static func migrate(_ input: BrowserState?) -> BrowserState {
        guard var s = input, !s.spaces.isEmpty else { return BrowserState() }
        var seen = Set<String>()
        let exists: (String) -> Bool = { s.tabs[$0] != nil }
        func once(_ id: String) -> Bool { seen.insert(id).inserted }
        s.favorites = s.favorites.filter { exists($0) && once($0) }
        func prune(_ nodes: [Node]) -> [Node] {
            nodes.compactMap { n in
                switch n {
                case .tab(let id): return exists(id) && once(id) ? n : nil
                case .folder(var f): f.children = prune(f.children); return .folder(f)
                }
            }
        }
        for i in s.spaces.indices {
            s.spaces[i].pinned = prune(s.spaces[i].pinned)
            s.spaces[i].today = s.spaces[i].today.filter { exists($0) && once($0) }
            s.spaces[i].look = Look.sanitize(s.spaces[i].look)
        }
        if s.space(s.activeSpaceId) == nil { s.activeSpaceId = s.spaces[0].id }
        let referenced = Set(s.allTabIds)
        for id in s.tabs.keys where !referenced.contains(id) { s.tabs[id] = nil }
        for (k, v) in s.activeTabBySpace { if let v, !referenced.contains(v) { s.activeTabBySpace[k] = .some(nil) } }
        if let sp = s.split, !(referenced.contains(sp.a) && referenced.contains(sp.b)) { s.split = nil }
        return s
    }

    /// Ce qui part sur le disque : jamais les espaces privés ni leurs onglets.
    public func persistable() -> BrowserState {
        let priv = spaces.filter { $0.isPrivate }
        if priv.isEmpty { return self }
        var drop = Set<String>()
        for sp in priv { sp.today.forEach { drop.insert($0) }; tabIds(in: sp.pinned).forEach { drop.insert($0) } }
        var out = self
        out.spaces = spaces.filter { !$0.isPrivate }
        out.tabs = tabs.filter { !drop.contains($0.key) }
        out.activeTabBySpace = activeTabBySpace.filter { k, _ in out.spaces.contains { $0.id == k } }
        if let sp = split, drop.contains(sp.a) || drop.contains(sp.b) { out.split = nil }
        if !out.spaces.contains(where: { $0.id == activeSpaceId }) { out.activeSpaceId = out.spaces.first?.id ?? "" }
        return out
    }
}

/// Mot de passe fort façon Safari : 3 groupes de 6, une majuscule, un chiffre (~71 bits).
public func strongPassword(_ rnd: (Int) -> Int = { Int.random(in: 0..<$0) }) -> String {
    let L = Array("abcdefghijkmnopqrstuvwxyz"), D = Array("23456789")
    var c = (0..<18).map { _ in L[rnd(L.count)] }
    let dig = rnd(18)
    var up = rnd(18)
    while up == dig { up = rnd(18) }
    c[dig] = D[rnd(D.count)]
    c[up] = Character(c[up].uppercased())
    let s = String(c)
    let a = s.index(s.startIndex, offsetBy: 6), b = s.index(s.startIndex, offsetBy: 12)
    return "\(s[..<a])-\(s[a..<b])-\(s[b...])"
}

/// Opérations d'arbre pour l'application (retirer un nœud, modifier un conteneur).
public enum TreeOps {
    public static func remove(_ nodes: inout [Node], id: String) -> (Node, String?, Int)? { removeNode(&nodes, id: id) }
    public static func container(_ nodes: inout [Node], folderId: String?, _ fn: (inout [Node]) -> Void) { mutateContainer(&nodes, folderId: folderId, fn) }
}

extension BrowserState {
    /// Onglets que la recherche (⌘T, « @ », « / ») propose : ceux de l'espace donné + les favoris, visibles partout.
    /// Jamais ceux des autres espaces ; depuis un espace privé, pas les favoris.
    public func searchableTabIds(spaceId: String?, privateSpace: Bool = false) -> [String] {
        (privateSpace ? [] : favorites) + (spaceId.map(spaceTabIds) ?? [])
    }

    /// Onglet déjà présent dans la barre latérale pour une adresse tapée dans ⌘T (on y bascule au lieu d'en ouvrir un autre).
    /// Cherche dans l'espace donné + les favoris (pas les favoris depuis un espace privé, ni les autres espaces).
    /// 1) même adresse (sans le fragment, le / final, www.), ou l'adresse d'origine d'un épinglé ;
    /// 2) sinon, si on a tapé un simple domaine (« youtube.com »), un onglet sur ce site : épinglé/favori d'abord, puis le plus récent.
    public func existingTab(for url: String, spaceId: String?, privateSpace: Bool = false, except: String? = nil) -> String? {
        let ids = searchableTabIds(spaceId: spaceId, privateSpace: privateSpace)
        let cands = ids.filter { $0 != except }.compactMap { id in tabs[id].map { (id, $0) } }
        if let hit = cands.first(where: { URLs.sameish($0.1.url, url) || ($0.1.pinnedUrl.map { URLs.sameish($0, url) } ?? false) }) {
            return hit.0
        }
        guard let c = URLComponents(string: url), c.query == nil, c.path.isEmpty || c.path == "/" else { return nil }
        let host = URLs.hostOf(url)
        guard !host.isEmpty else { return nil }
        let onSite = cands.filter { URLs.hostOf($0.1.url) == host || URLs.hostOf($0.1.pinnedUrl ?? "") == host }
        let kept = onSite.filter { locate($0.0)?.zone != .today }
        return (kept.first ?? onSite.max { $0.1.lastActive < $1.1.lastActive })?.0
    }
}
