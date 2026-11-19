// Héon — synchro : fusion de l'état de deux Mac (3 voies, avec le dernier état synchronisé comme base).
// Règles :
//   - la structure (ordre des espaces, dossiers, épinglés) vient du côté modifié le plus récemment ;
//   - un onglet créé d'un côté depuis la base est ajouté ; supprimé d'un côté depuis la base, il est retiré ;
//   - pour un onglet présent des deux côtés, on garde la version utilisée le plus récemment (URL, titre).
// Les espaces privés ne sont jamais synchronisés ; les réglages propres au Mac (largeur de la sidebar…) non plus.
import Foundation

public enum SyncMerge {
    public static func merge(local: BrowserState, remote: BrowserState, base: BrowserState?) -> BrowserState {
        let localNewer = local.modifiedAt >= remote.modifiedAt
        var out = localNewer ? local : remote
        let other = localNewer ? remote : local
        let baseIds = Set(base?.allTabIds ?? [])
        let outIds = Set(out.allTabIds)
        let otherIds = Set(other.allTabIds)

        // onglets supprimés de l'autre côté depuis la base
        for id in outIds where baseIds.contains(id) && !otherIds.contains(id) { out.removeTab(id) }
        // onglets créés de l'autre côté depuis la base : on les range au même endroit si possible
        for id in other.allTabIds where !outIds.contains(id) && !baseIds.contains(id) {
            guard let tab = other.tabs[id], let loc = other.locate(id) else { continue }
            out.tabs[id] = tab
            switch loc.zone {
            case .fav: out.favorites.append(id)
            case .today:
                if let si = out.spaceIndex(loc.spaceId) { out.spaces[si].today.append(id) }
                else { out.spaces[0].today.append(id) }
            case .pinned:
                let si = out.spaceIndex(loc.spaceId) ?? 0
                if let fid = loc.folderId, findFolder(out.spaces[si].pinned, id: fid) != nil {
                    mutateContainer(&out.spaces[si].pinned, folderId: fid) { $0.append(.tab(id)) }
                } else {
                    out.spaces[si].pinned.append(.tab(id))
                }
            }
        }
        // espaces créés de l'autre côté
        let baseSpaces = Set(base?.spaces.map(\.id) ?? [])
        for sp in other.spaces where out.space(sp.id) == nil && !baseSpaces.contains(sp.id) && !sp.isPrivate {
            var copy = sp
            let present = Set(out.allTabIds)
            copy.today = copy.today.filter { !present.contains($0) }
            func strip(_ nodes: [Node]) -> [Node] {
                nodes.compactMap { n in
                    switch n {
                    case .tab(let id): return present.contains(id) ? nil : n
                    case .folder(var f): f.children = strip(f.children); return .folder(f)
                    }
                }
            }
            copy.pinned = strip(copy.pinned)
            for id in copy.today + tabIds(in: copy.pinned) { out.tabs[id] = other.tabs[id] }
            out.spaces.append(copy)
        }
        // même onglet des deux côtés : le plus récemment utilisé gagne
        for (id, t) in other.tabs { if let mine = out.tabs[id], t.lastActive > mine.lastActive { out.tabs[id] = t } }
        // archive : union
        var seen = Set(out.archive.map { "\($0.url)|\($0.archivedAt)" })
        for a in other.archive where seen.insert("\(a.url)|\(a.archivedAt)").inserted { out.archive.append(a) }
        out.archive.sort { $0.archivedAt > $1.archivedAt }
        if out.archive.count > 2000 { out.archive = Array(out.archive.prefix(2000)) }
        // onglets mis de côté : union (un groupe rouvert d'un côté depuis la base disparaît aussi de l'autre)
        let baseStashes = Set(base?.stashes.map(\.id) ?? [])
        let outStashes = Set(out.stashes.map(\.id)), otherStashes = Set(other.stashes.map(\.id))
        out.stashes.removeAll { baseStashes.contains($0.id) && !otherStashes.contains($0.id) }
        for st in other.stashes where !outStashes.contains(st.id) && !baseStashes.contains(st.id) { out.stashes.append(st) }
        out.stashes.sort { $0.createdAt > $1.createdAt }
        // ce Mac garde ses réglages d'affichage
        out.settings.sidebarWidth = local.settings.sidebarWidth
        out.settings.sidebarVisible = local.settings.sidebarVisible
        out.activeSpaceId = local.space(local.activeSpaceId) != nil && out.space(local.activeSpaceId) != nil ? local.activeSpaceId : out.activeSpaceId
        out.modifiedAt = max(local.modifiedAt, remote.modifiedAt)
        return BrowserState.migrate(out)
    }

    /// Ce qui est envoyé : sans espaces privés, sans réglages sensibles.
    public static func payload(_ s: BrowserState) -> BrowserState {
        var p = s.persistable()
        p.settings.calendarURL = ""
        return p
    }
}

// ---------- raccourcis clavier (format des accélérateurs Electron : « Alt+CmdOrCtrl+R ») ----------
public struct Accel: Equatable, Hashable {
    public var key: String      // caractère (minuscule) ou nom : Backspace, Up, F5…
    public var cmd = false, shift = false, alt = false, ctrl = false
    public init(key: String, cmd: Bool = false, shift: Bool = false, alt: Bool = false, ctrl: Bool = false) {
        self.key = key; self.cmd = cmd; self.shift = shift; self.alt = alt; self.ctrl = ctrl
    }

    public static func parse(_ s: String) -> Accel? {
        let parts = s.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        var a = Accel(key: "")
        var i = 0
        while i < parts.count {
            let p = parts[i]
            switch p.lowercased() {
            case "cmdorctrl", "commandorcontrol", "cmd", "command", "super", "meta": a.cmd = true
            case "shift": a.shift = true
            case "alt", "option", "altgr": a.alt = true
            case "ctrl", "control": a.ctrl = true
            case "": if i == parts.count - 1 || parts[i + 1].isEmpty { a.key = "+"; i = parts.count; continue }
            default: a.key = p.count == 1 ? p.lowercased() : p
            }
            i += 1
        }
        if a.key == "Plus" { a.key = "+" }
        return a.key.isEmpty ? nil : a
    }

    public var string: String {
        var p: [String] = []
        if ctrl { p.append("Ctrl") }
        if alt { p.append("Alt") }
        if shift { p.append("Shift") }
        if cmd { p.append("CmdOrCtrl") }
        p.append(key.count == 1 ? (key == "+" ? "Plus" : key.uppercased()) : key)
        return p.joined(separator: "+")
    }

    /// Affichage façon macOS : ⌃⌥⇧⌘T
    public var label: String {
        var s = ""
        if ctrl { s += "⌃" }
        if alt { s += "⌥" }
        if shift { s += "⇧" }
        if cmd { s += "⌘" }
        let names = ["Backspace": "⌫", "Delete": "⌦", "Up": "↑", "Down": "↓", "Left": "←", "Right": "→", "Enter": "↩", "Return": "↩",
                     "Escape": "⎋", "Esc": "⎋", "Tab": "⇥", "Space": "␣", "PageUp": "⇞", "PageDown": "⇟", "Home": "↖", "End": "↘"]
        s += names[key] ?? key.uppercased()
        return s
    }
}
