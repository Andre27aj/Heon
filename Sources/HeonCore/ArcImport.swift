// Héon — import d'Arc (~/Library/Application Support/Arc/StorableSidebar.json) et des favoris
// d'autres navigateurs. Même logique que la version Electron.
import Foundation

public struct ImportNode: Equatable {
    public enum Kind: Equatable { case tab(url: String, title: String), folder(name: String, children: [ImportNode]) }
    public var kind: Kind
    public static func tab(_ url: String, _ title: String) -> ImportNode { ImportNode(kind: .tab(url: url, title: title)) }
    public static func folder(_ name: String, _ c: [ImportNode]) -> ImportNode { ImportNode(kind: .folder(name: name, children: c)) }
}

public struct ImportedSpace: Equatable {
    public var name: String
    public var emoji: String
    public var color: String?
    public var pinned: [ImportNode]
    public var today: [ImportNode]
}

public struct ArcImport: Equatable {
    public var spaces: [ImportedSpace]
    public var favorites: [ImportNode]
}

public enum ImportError: Error, LocalizedError {
    case format
    public var errorDescription: String? { T("Format de StorableSidebar.json non reconnu") }
}

public enum Importer {
    static func findRgb(_ obj: Any?, _ depth: Int) -> (Double, Double, Double)? {
        guard depth <= 14, let d = obj as? [String: Any] else {
            if let a = obj as? [Any], depth <= 14 { for x in a { if let r = findRgb(x, depth + 1) { return r } } }
            return nil
        }
        if let r = d["red"] as? Double, let g = d["green"] as? Double, let b = d["blue"] as? Double { return (r, g, b) }
        let keys = d.keys.sorted { a, b in
            let pa = a.range(of: "primary|midtone|background", options: [.regularExpression, .caseInsensitive]) != nil
            let pb = b.range(of: "primary|midtone|background", options: [.regularExpression, .caseInsensitive]) != nil
            return pa && !pb
        }
        for k in keys { if let r = findRgb(d[k], depth + 1) { return r } }
        return nil
    }

    static func arcEmoji(_ sp: [String: Any]) -> String {
        guard let it = (sp["customInfo"] as? [String: Any])?["iconType"] as? [String: Any] else { return "" }
        for k in ["emoji_v2", "emoji"] {
            if let s = it[k] as? String, !s.isEmpty { return s }
            if let n = it[k] as? Int, let u = Unicode.Scalar(n) { return String(Character(u)) }
        }
        return ""
    }

    public static func parseArcSidebar(_ data: Data) throws -> ArcImport {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let containers = (json["sidebar"] as? [String: Any])?["containers"] as? [Any],
              let main = containers.compactMap({ $0 as? [String: Any] }).first(where: { $0["spaces"] is [Any] && $0["items"] is [Any] })
        else { throw ImportError.format }

        var items: [String: [String: Any]] = [:]
        for case let it as [String: Any] in main["items"] as! [Any] { if let id = it["id"] as? String { items[id] = it } }
        var byParent: [String: [[String: Any]]] = [:]
        for it in items.values { if let p = it["parentID"] as? String { byParent[p, default: []].append(it) } }

        func childrenOf(_ pid: String) -> [[String: Any]] {
            if let parent = items[pid], let ids = parent["childrenIds"] as? [String], !ids.isEmpty { return ids.compactMap { items[$0] } }
            return byParent[pid] ?? []
        }
        func convert(_ item: [String: Any], _ depth: Int) -> [ImportNode] {
            if depth > 25 { return [] }
            let data = item["data"] as? [String: Any] ?? [:]
            if let tab = data["tab"] as? [String: Any] {
                let url = tab["savedURL"] as? String ?? ""
                if url.isEmpty { return [] }
                let title = (item["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (tab["savedTitle"] as? String) ?? url
                return [.tab(url, title)]
            }
            if data["easel"] != nil { return [] }
            let id = item["id"] as? String ?? ""
            let kids = childrenOf(id).flatMap { convert($0, depth + 1) }
            if data["list"] != nil { return [.folder((item["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? T("Dossier"), kids)] }
            return kids
        }
        func flatten(_ nodes: [ImportNode]) -> [ImportNode] {
            nodes.flatMap { n -> [ImportNode] in if case .folder(_, let c) = n.kind { return flatten(c) }; return [n] }
        }
        func containerIds(_ sp: [String: Any]) -> (pinned: [String], unpinned: [String]) {
            let list = (sp["newContainerIDs"] as? [Any]) ?? (sp["containerIDs"] as? [Any]) ?? []
            var res: ([String], [String]) = ([], [])
            if list.count >= 2 {
                for i in 0..<(list.count - 1) {
                    guard let v = list[i + 1] as? String else { continue }
                    let k = list[i]
                    let key = (k as? String) ?? (k as? [String: Any])?.keys.first
                    if key == "pinned" { res.0.append(v) } else if key == "unpinned" { res.1.append(v) }
                }
            }
            return res
        }
        let spacesRaw = (main["spaces"] as! [Any]).compactMap { $0 as? [String: Any] }.filter { $0["id"] != nil }
        var spaces: [ImportedSpace] = []
        for (idx, sp) in spacesRaw.enumerated() {
            let ids = containerIds(sp)
            let pinned = ids.pinned.flatMap { cid in childrenOf(cid).flatMap { convert($0, 0) } }
            let today = flatten(ids.unpinned.flatMap { cid in childrenOf(cid).flatMap { convert($0, 0) } })
            let rgb = findRgb((sp["customInfo"] as? [String: Any])?["windowTheme"], 0)
            let title = (sp["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? T("Espace {0}", idx + 1)
            spaces.append(ImportedSpace(name: title, emoji: arcEmoji(sp), color: rgb.map { Colors.hex($0.0, $0.1, $0.2) }, pinned: pinned, today: today))
        }
        var favIds: [String] = []
        for case let v as String in (main["topAppsContainerIDs"] as? [Any]) ?? [] where !favIds.contains(v) { favIds.append(v) }
        for it in items.values {
            if let ct = ((it["data"] as? [String: Any])?["itemContainer"] as? [String: Any])?["containerType"] as? [String: Any],
               ct["topApps"] != nil, let id = it["id"] as? String, !favIds.contains(id) { favIds.append(id) }
        }
        var seen = Set<String>()
        var favorites: [ImportNode] = []
        for cid in favIds {
            for t in flatten(childrenOf(cid).flatMap { convert($0, 0) }) {
                if case .tab(let url, _) = t.kind, seen.insert(url).inserted { favorites.append(t) }
            }
        }
        return ArcImport(spaces: spaces, favorites: favorites)
    }
}

extension BrowserState {
    /// Fusionne un import Arc. Si l'état est vierge, on remplace l'espace par défaut.
    @discardableResult
    public mutating func applyArcImport(_ data: ArcImport) -> (spaces: Int, tabs: Int) {
        let pristine = spaces.count == 1 && allTabIds.isEmpty
        var created: [Space] = []
        var count = 0
        func mkTab(_ url: String, _ title: String, pinned: Bool) -> String {
            let t = Tab(url: url, title: title, pinnedUrl: pinned ? url : nil)
            tabs[t.id] = t; count += 1
            return t.id
        }
        func mkNodes(_ nodes: [ImportNode]) -> [Node] {
            nodes.map { n in
                switch n.kind {
                case .tab(let u, let t): return .tab(mkTab(u, t, pinned: true))
                case .folder(let name, let c): return .folder(Folder(name: name, open: false, children: mkNodes(c)))
                }
            }
        }
        let palette = Palette.colors
        for (i, s) in data.spaces.enumerated() {
            var sp = Space(name: s.name, emoji: s.emoji, color: s.color ?? palette[i % palette.count].hex)
            sp.pinned = mkNodes(s.pinned)
            sp.today = s.today.compactMap { n in if case .tab(let u, let t) = n.kind { return mkTab(u, t, pinned: false) }; return nil }
            created.append(sp)
        }
        var favUrls = Set(favorites.compactMap { tabs[$0]?.url })
        for f in data.favorites {
            if case .tab(let u, let t) = f.kind, favUrls.insert(u).inserted { favorites.append(mkTab(u, t, pinned: true)) }
        }
        if pristine && !created.isEmpty {
            spaces = created; activeSpaceId = created[0].id; activeTabBySpace = [:]
        } else {
            spaces += created
        }
        return (created.count, count)
    }

    /// Favoris d'un autre navigateur → un dossier épinglé de l'espace (onglets non chargés).
    @discardableResult
    public mutating func applyBookmarksImport(spaceId: String, name: String, tree: [ImportNode]) -> Int {
        guard let si = spaceIndex(spaceId) ?? (spaces.isEmpty ? nil : 0) else { return 0 }
        var count = 0
        func mk(_ nodes: [ImportNode]) -> [Node] {
            nodes.compactMap { n in
                switch n.kind {
                case .folder(let name, let c):
                    let kids = mk(c)
                    return kids.isEmpty ? nil : .folder(Folder(name: name.isEmpty ? T("Dossier") : name, open: false, children: kids))
                case .tab(let u, let t):
                    if u.isEmpty { return nil }
                    let tab = Tab(url: u, title: t, pinnedUrl: u)
                    tabs[tab.id] = tab; count += 1
                    return .tab(tab.id)
                }
            }
        }
        let kids = mk(tree)
        if !kids.isEmpty { spaces[si].pinned.append(.folder(Folder(name: name, open: true, children: kids))) }
        return count
    }
}

// ---------- favoris Chrome / Brave / Edge / Vivaldi (fichier « Bookmarks », JSON) ----------
extension Importer {
    public static func parseChromeBookmarks(_ data: Data) -> [ImportNode] {
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let roots = j["roots"] as? [String: Any] else { return [] }
        func conv(_ n: [String: Any]) -> ImportNode? {
            if n["type"] as? String == "url", let u = n["url"] as? String { return .tab(u, n["name"] as? String ?? u) }
            if n["type"] as? String == "folder" {
                return .folder(n["name"] as? String ?? "", (n["children"] as? [[String: Any]] ?? []).compactMap(conv))
            }
            return nil
        }
        var out: [ImportNode] = []
        for key in ["bookmark_bar", "other", "synced"] {
            if let r = roots[key] as? [String: Any], let kids = r["children"] as? [[String: Any]], !kids.isEmpty {
                let nodes = kids.compactMap(conv)
                if key == "bookmark_bar" { out += nodes } else { out.append(.folder(r["name"] as? String ?? key, nodes)) }
            }
        }
        return out
    }

    /// Safari : ~/Library/Safari/Bookmarks.plist
    public static func parseSafariBookmarks(_ data: Data) -> [ImportNode] {
        guard let p = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return [] }
        func conv(_ n: [String: Any]) -> ImportNode? {
            switch n["WebBookmarkType"] as? String {
            case "WebBookmarkTypeLeaf":
                guard let u = n["URLString"] as? String else { return nil }
                let title = (n["URIDictionary"] as? [String: Any])?["title"] as? String ?? u
                return .tab(u, title)
            case "WebBookmarkTypeList":
                let title = n["Title"] as? String ?? ""
                if title == "com.apple.ReadingList" { return nil }
                let kids = (n["Children"] as? [[String: Any]] ?? []).compactMap(conv)
                return .folder(title == "BookmarksBar" ? T("Barre des favoris") : title == "BookmarksMenu" ? T("Menu des favoris") : title, kids)
            default: return nil
            }
        }
        return (p["Children"] as? [[String: Any]] ?? []).compactMap(conv)
    }

    /// CSV de mots de passe (Chrome, Safari, Firefox, Bitwarden, 1Password) → (url, utilisateur, mot de passe).
    public static func parsePasswordCSV(_ text: String) -> [(url: String, username: String, password: String)] {
        let rows = parseCSV(text)
        guard let header = rows.first?.map({ $0.lowercased().trimmingCharacters(in: .whitespaces) }) else { return [] }
        func col(_ names: [String]) -> Int? { header.firstIndex { names.contains($0) } }
        guard let iu = col(["url", "login_uri", "website", "origin", "web site", "site"]),
              let ip = col(["password", "login_password"]) else { return [] }
        let iname = col(["username", "login_username", "login", "user name", "email"])
        return rows.dropFirst().compactMap { r in
            guard r.count > max(iu, ip) else { return nil }
            let u = r[iu].trimmingCharacters(in: .whitespaces), p = r[ip]
            if u.isEmpty || p.isEmpty { return nil }
            return (u, iname.flatMap { $0 < r.count ? r[$0] : nil } ?? "", p)
        }
    }

    public static func parseCSV(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = "", quoted = false
        var it = Array(text).makeIterator()
        var pending: Character? = nil
        while let c = pending ?? it.next() {
            pending = nil
            if quoted {
                if c == "\"" {
                    if let n = it.next() { if n == "\"" { field.append("\"") } else { quoted = false; pending = n } } else { quoted = false }
                } else { field.append(c) }
            } else {
                switch c {
                case "\"": quoted = true
                case ",": row.append(field); field = ""
                case "\n", "\r\n": row.append(field); field = ""; if !(row.count == 1 && row[0].isEmpty) { rows.append(row) }; row = []
                case "\r": break
                default: field.append(c)
                }
            }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }

    public static func csvEscape(_ s: String) -> String {
        s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
    }
}
