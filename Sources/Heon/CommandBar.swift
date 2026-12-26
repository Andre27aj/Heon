// Héon — barre de commande (⌘T / ⌘L) et sélecteur d'onglets (⌃Tab).
import AppKit
import SwiftUI
import HeonCore

struct CmdItem: Identifiable {
    enum Icon { case symbol(String), tab(String), url(String) }
    let id: String
    var icon: Icon
    var title: String
    var subtitle: String = ""
    var badge: String = ""
    var url: String? = nil
    var section: String? = nil
    var run: () -> Void
}

/// Barre de commande : trois modes (nouvel onglet ⌘T, onglet actuel ⌘L,
/// split view ⌃⇧=), mêmes résultats dans le même ordre (onglets, historique, archive, actions).
struct CommandBar: View {
    @Environment(WindowModel.self) var model
    @Environment(Store.self) var store
    @Environment(\.controller) var ctl
    let editURL: Bool
    @State private var query = ""
    @State private var selected = 0
    @State private var listHeight: CGFloat = 0
    @State private var suggestions: [String] = []
    @State private var suggestTask: URLSessionDataTask?
    @State private var completion: Search.Completion?

    var mode: String { editURL ? (store.tab(model.activeId) == nil ? "new" : "edit") : (model.splitPicker ? "split" : "new") }

    var body: some View {
        let items = results()
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.ui(15)).foregroundStyle(.secondary)
                CommandField(text: $query, completion: completion,
                             placeholder: mode == "split" ? T("Onglet ou URL à ouvrir à côté…") : mode == "edit" ? T("Aller à…") : T("Rechercher ou saisir une URL…"),
                             initial: mode == "edit" ? (store.tab(model.activeId)?.url ?? "") : model.commandPrefill,
                             onMove: { d in let n = max(1, items.count); selected = (selected + d + n) % n },
                             onEnter: { flags in
                                 // ⌘↩ : demander à l'IA, quel que soit le choix sélectionné
                                 if flags.contains(.command), let ai = items.firstIndex(where: { $0.id == "ai" }) { selected = ai }
                                 if flags.contains(.option), let b = items.firstIndex(where: { $0.id == "browse" }) { selected = b }
                                 run(items)
                             },
                             onEscape: { close() },
                             onTyped: { typed, deleting in
                                selected = 0
                                completion = deleting || mode == "edit" ? nil : Search.autocomplete(typed, history: store.history)
                             })
                    .frame(height: 26)
                if mode != "new" {
                    Text(mode == "edit" ? T("Onglet actuel") : T("Split view")).font(.ui(11, weight: .medium))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            if !items.isEmpty {
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { i, it in
                                if let sec = it.section, i == 0 || items[i - 1].section != sec {
                                    Text(sec).font(.ui(11, weight: .semibold)).foregroundStyle(.secondary)
                                        .padding(.horizontal, 10).padding(.top, i == 0 ? 2 : 8).padding(.bottom, 2)
                                }
                                CmdRow(item: it, selected: i == selected)
                                    .id(i)
                                    .onTapGesture { selected = i; run(items) }
                                    .onHover { if $0 { selected = i } }
                            }
                        }
                        .padding(6)
                        .background(GeometryReader { g in Color.clear.preference(key: ListHeight.self, value: g.size.height) })
                    }
                    // hauteur de la liste = son contenu (max 420) : plus de grand vide sous les résultats
                    .frame(height: min(420, listHeight > 0 ? listHeight : 420))
                    .onPreferenceChange(ListHeight.self) { listHeight = $0 }
                    .onChange(of: selected) { proxy.scrollTo(selected); speculate(items) }
                    .onChange(of: query) { speculate(items) }
                }
            }
        }
        .onChange(of: query) { fetchSuggestions(); if query == "/" { PageTexts.refreshLive() } }
        .onAppear { model.commandPrefill = "" }
        .background(RoundedRectangle(cornerRadius: 14).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.25), radius: 30, y: 12)
        .onDisappear {
            model.splitPicker = false
            // pas utilisé dans la seconde qui suit la fermeture : le pré-rendu est abandonné
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if model.overlay == .none { Prerender.shared.cancel() } }
        }
    }

    func close() { model.overlay = .none }

    /// Pré-rendu de l'adresse sélectionnée (site souvent visité) : Entrée l'affiche aussitôt.
    func speculate(_ items: [CmdItem]) {
        guard mode == "new", items.indices.contains(selected), let u = items[selected].url, Prerender.worth(u), let sid = ctl?.model.spaceId else { return }
        let q = query
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { if q == query { Prerender.shared.start(u, spaceId: sid) } }
    }

    /// Suggestions du moteur (Google, DuckDuckGo…) : 150 ms après la dernière frappe ; jamais dans un espace privé.
    func fetchSuggestions() {
        suggestTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespaces)
        let priv = ctl?.space?.isPrivate ?? false
        guard store.settings.searchSuggestions, !priv, !q.hasPrefix(">"),
              URLs.toUrl(q, engine: store.settings.searchEngine)?.search == true,
              let url = Suggest.url(engine: store.settings.searchEngine, query: q) else { suggestions = []; return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard q == query.trimmingCharacters(in: .whitespaces) else { return }
            var r = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 3)
            r.setValue(nil, forHTTPHeaderField: "Cookie")
            r.httpShouldHandleCookies = false
            let t = URLSession.shared.dataTask(with: r) { d, _, _ in
                let list = d.map { Suggest.parse($0, query: q) } ?? []
                DispatchQueue.main.async { if q == query.trimmingCharacters(in: .whitespaces) { suggestions = list } }
            }
            suggestTask = t
            t.resume()
        }
    }

    func run(_ items: [CmdItem]) {
        guard items.indices.contains(selected) else { return }
        let it = items[selected]
        model.overlay = .none
        model.splitPicker = false
        it.run()
    }

    func results() -> [CmdItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let m = mode
        let ctl = self.ctl
        let act = model.activeId
        let engine = Engines.get(store.settings.searchEngine)
        /// ⌘T (nouvel onglet) : l'adresse est déjà ouverte dans la barre latérale → on y va au lieu d'en créer un autre.
        func existing(_ url: String) -> String? {
            guard m == "new" else { return nil }
            return store.state.existingTab(for: url, spaceId: ctl?.model.spaceId, privateSpace: ctl?.space?.isPrivate ?? false)
        }
        func openWith(_ url: String) -> () -> Void {
            {
                if let id = existing(url) { ctl?.select(id) }
                else if m == "edit", act != nil { ctl?.open(url, newTab: false) }
                else if m == "split" { ctl?.openBeside(url) }
                else { ctl?.open(url) }
            }
        }
        func switchTo(_ id: String) -> () -> Void { { if m == "split" { AppDelegate.shared.splitWith(id) } else { ctl?.select(id) } } }
        func tabItem(_ id: String, section: String? = nil) -> CmdItem {
            CmdItem(id: "tab-" + id, icon: .tab(id), title: store.label(id), subtitle: URLs.hostOf(store.tab(id)?.url ?? ""),
                    badge: kindOf(id), section: section, run: switchTo(id))
        }
        let actions = AppDelegate.shared.commandActions()
        // onglets de l'espace actif (+ favoris) : la recherche ne va jamais chercher dans un autre espace
        let tabIds = store.state.searchableTabIds(spaceId: ctl?.model.spaceId, privateSpace: ctl?.space?.isPrivate ?? false)

        // « > » : actions seulement
        if q.hasPrefix(">") {
            let qq = String(q.dropFirst()).trimmingCharacters(in: .whitespaces)
            return actions.map { ($0, qq.isEmpty ? 1 : Search.score(qq, $0.title)) }.filter { $0.1 > 0 }
                .sorted { $0.1 > $1.1 }.prefix(14).map { $0.0 }
        }
        // « / » : chercher dans le texte des onglets de l'espace actif
        if q.hasPrefix("/") {
            let qq = String(q.dropFirst()).trimmingCharacters(in: .whitespaces)
            if qq.count < 2 {
                return [CmdItem(id: "find-hint", icon: .symbol("text.magnifyingglass"), title: T("Tape un mot pour le chercher dans les onglets de cet espace"),
                                badge: "", section: T("Dans les pages"), run: {})]
            }
            return PageTexts.search(qq, in: tabIds).prefix(8).map { h in
                CmdItem(id: "find-" + h.tabId, icon: .tab(h.tabId), title: store.label(h.tabId), subtitle: h.snippet,
                        badge: h.count > 1 ? T("{0} fois", h.count) : T("1 fois"), section: T("Dans les pages"),
                        run: { ctl?.select(h.tabId); AppDelegate.shared.findInTab(qq) })
            }
        }
        // « @ » : onglets ouverts seulement (espace actif, favoris et épinglés compris)
        if q.hasPrefix("@") {
            let qq = String(q.dropFirst()).trimmingCharacters(in: .whitespaces)
            return tabIds.compactMap { id -> (CmdItem, Double)? in
                guard id != act, let t = store.tab(id) else { return nil }
                let sc = qq.isEmpty ? Double(t.lastActive) / 1e15 : max(Search.score(qq, store.label(id)), Search.score(qq, t.url) * 0.85)
                return sc > 0 ? (tabItem(id, section: T("Onglets ouverts")), sc) : nil
            }.sorted { $0.1 > $1.1 }.prefix(14).map { $0.0 }
        }
        // vide : onglets récents, puis actions mises en avant
        if q.isEmpty {
            var out = tabIds.filter { $0 != act && store.tab($0) != nil }
                .sorted { (store.tab($0)?.lastActive ?? 0) > (store.tab($1)?.lastActive ?? 0) }
                .prefix(5).map { tabItem($0, section: T("Récents")) }
            if m == "new" {
                for var a in actions where AppDelegate.shared.featuredActions.contains(a.id) { a.section = T("Actions"); out.append(a) }
            }
            return out
        }
        guard let u = URLs.toUrl(q, engine: store.settings.searchEngine) else { return [] }
        let top = CmdItem(id: "top", icon: .symbol(u.search ? "magnifyingglass" : "globe"), title: u.search ? q : u.url,
                          subtitle: u.search ? "— " + engine.name : "",
                          badge: existing(u.url) != nil ? T("Aller à l’onglet") : m == "edit" ? T("Aller") : u.search ? T("Rechercher") : T("Ouvrir"),
                          url: u.search ? nil : u.url, run: openWith(u.url))
        var cands: [(s: Double, item: CmdItem)] = []
        var openUrls = Set<String>()
        for id in tabIds {
            guard let t = store.tab(id) else { continue }
            openUrls.insert(t.url)
            if id == act { continue }
            let sc = max(Search.score(q, store.label(id)), Search.score(q, t.url) * 0.85)
            if sc > 0 { cands.append((sc + 6, tabItem(id))) }
        }
        let now = Double(nowMs())
        for e in store.history where !openUrls.contains(e.url) {
            let sc = max(Search.score(q, e.title), Search.score(q, e.url) * 0.9)
            if sc > 0 {
                // visité récemment > visité souvent : +6 aujourd'hui, ~+3 il y a 3 jours, presque rien après 2 semaines
                let days = max(0, now - Double(e.last)) / 86_400_000
                let boost = 6 * exp(-days / 4) + min(3, log2(1 + Double(e.visits)))
                cands.append((sc + boost, CmdItem(id: "h-" + e.url, icon: .url(e.favicon.isEmpty ? URLs.faviconFor(e.url) : e.favicon),
                    title: e.title.nilIfEmpty ?? e.url, subtitle: URLs.hostOf(e.url), badge: T("Historique"), url: e.url, run: openWith(e.url))))
            }
        }
        for a in store.state.archive where !openUrls.contains(a.url) {
            let sc = max(Search.score(q, a.title), Search.score(q, a.url) * 0.85)
            if sc > 0 {
                cands.append((sc - 1, CmdItem(id: "a-\(a.url)-\(a.archivedAt)", icon: .url(a.favicon.isEmpty ? URLs.faviconFor(a.url) : a.favicon),
                    title: a.title.nilIfEmpty ?? a.url, subtitle: URLs.hostOf(a.url), badge: T("Archive"), url: a.url,
                    run: m == "new" ? { AppDelegate.shared.restoreArchived(a) } : openWith(a.url))))
            }
        }
        if m == "new" { for a in actions { let sc = Search.score(q, a.title); if sc > 0 { cands.append((sc + 2, a)) } } }
        cands.sort { $0.s > $1.s }
        // même site sur plusieurs URL (Figma, Notion…) : une seule ligne (titre + domaine)
        var seen = Set<String>()
        var picked: [(s: Double, item: CmdItem)] = []
        for c in cands {
            let key = c.item.url.map { Search.dedupKey(url: $0, title: c.item.title, rules: store.rules) } ?? (c.item.badge + "|" + c.item.title + "|" + c.item.subtitle)
            if !seen.insert(key).inserted { continue }
            picked.append(c)
            if picked.count >= 5 { break }
        }
        var out: [CmdItem] = []
        if u.search, let f = picked.first, f.s >= 27, f.item.badge != T("Historique") { out.append(picked.removeFirst().item) }
        out.append(top)
        if u.search {
            for s in suggestions.prefix(3) {
                guard let su = URLs.toUrl(s, engine: store.settings.searchEngine) else { continue }
                out.append(CmdItem(id: "sug-" + s, icon: .symbol("magnifyingglass"), title: s, badge: "", run: openWith(su.url)))
            }
        }
        out += picked.map(\.item)
        // la complétion devient le 1er choix (Entrée y va)
        if let c = completion, m != "edit" {
            let first = CmdItem(id: "auto", icon: .symbol("globe"), title: c.display, badge: existing(c.url) != nil ? T("Aller à l’onglet") : T("Ouvrir"), url: c.url,
                                run: { if m == "split" { ctl?.openBeside(c.url) } else { openWith(c.url)() } })
            out = [first] + out.filter { $0.url != c.url }
        }
        // calcul / conversion : la réponse en premier (Entrée la copie)
        if m != "edit", let a = QuickAnswer.answer(q, rates: Rates.rates) {
            out.insert(CmdItem(id: "calc", icon: .symbol("equal.circle.fill"), title: a.result, subtitle: a.detail, badge: T("Copier"), section: nil, run: {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(a.result, forType: .string)
                ctl?.model.overlay = .none
                ctl?.model.show(T("Copié : {0}", a.result), seconds: 1.6)
            }), at: 0)
        }
        // l'IA juste sous le premier choix (⌘↩ y va directement)
        if AI.shared.available && m == "new" {
            out.insert(CmdItem(id: "ai", icon: .symbol("sparkles"), title: T("Demander à l’IA : {0}", q), badge: "⌘↩", run: { AppDelegate.shared.askAI(q) }), at: min(1, out.count))
            // « Cherche pour moi » : Héon lit plusieurs sites et répond avec les sources (⌥↩)
            if q.count >= 3 {
                out.insert(CmdItem(id: "browse", icon: .symbol("globe"), title: T("Cherche pour moi : {0}", q), badge: "⌥↩", run: { AppDelegate.shared.browseAI(q) }), at: min(2, out.count))
            }
        }
        return out
    }

    func kindOf(_ id: String) -> String {
        guard let loc = store.state.locate(id) else { return T("Onglet") }
        let base = loc.zone == .fav ? T("Favori") : loc.zone == .pinned ? T("Épinglé") : T("Onglet")
        if let sid = loc.spaceId, sid != model.spaceId, let sp = store.space(sid) {
            return base + " · " + (sp.emoji.isEmpty ? "" : sp.emoji + " ") + sp.name
        }
        return base
    }
}

struct CmdRow: View {
    let item: CmdItem
    let selected: Bool
    var body: some View {
        HStack(spacing: 10) {
            Group {
                switch item.icon {
                case .symbol(let s): Image(systemName: s).font(.ui(13)).frame(width: 18)
                case .tab(let id): FaviconView(tabId: id, size: 16)
                case .url(let u): URLFavicon(url: u)
                }
            }
            .frame(width: 20)
            Text(item.title).lineLimit(1)
            if !item.subtitle.isEmpty { Text(item.subtitle).foregroundStyle(.secondary).lineLimit(1) }
            Spacer()
            if !item.badge.isEmpty { Text(item.badge).font(.caption).foregroundStyle(.secondary) }
        }
        .font(.ui(13))
        .padding(.horizontal, 10).frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.accentColor.opacity(0.18) : .clear))
        .contentShape(Rectangle())
    }
}

struct URLFavicon: View {
    let url: String
    @State private var img: NSImage?
    var body: some View {
        Group {
            if let img { Image(nsImage: img).resizable().aspectRatio(contentMode: .fit) } else { Image(systemName: "globe").foregroundStyle(.secondary) }
        }
        .frame(width: 16, height: 16)
        .task(id: url) { Favicons.shared.image(for: url) { img = $0 } }
    }
}

/// Champ de la barre de commande : flèches, Entrée, Échap, Tab, et autocomplétion dans le champ.
struct CommandField: NSViewRepresentable {
    @Binding var text: String
    var completion: Search.Completion?
    var placeholder: String
    var initial: String
    var onMove: (Int) -> Void
    var onEnter: (NSEvent.ModifierFlags) -> Void
    var onEscape: () -> Void
    var onTyped: (String, Bool) -> Void

    func makeNSView(context: Context) -> NSTextField {
        let f = NSTextField()
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = .systemFont(ofSize: 18)
        f.placeholderString = placeholder
        f.delegate = context.coordinator
        f.cell?.lineBreakMode = .byTruncatingTail
        f.stringValue = initial
        DispatchQueue.main.async {
            f.window?.makeFirstResponder(f)
            // « / » déjà tapé : le curseur après, pour continuer la frappe
            if initial == "/" { f.currentEditor()?.moveToEndOfDocument(nil) } else { f.currentEditor()?.selectAll(nil) }
            if !initial.isEmpty { text = initial }
        }
        return f
    }
    func updateNSView(_ f: NSTextField, context: Context) {
        context.coordinator.parent = self
        // autocomplétion : le reste est ajouté et sélectionné, la frappe continue par-dessus
        if let c = completion, let ed = f.currentEditor() as? NSTextView, f.stringValue == text, !c.rest.isEmpty, text.count + c.rest.count == c.display.count {
            f.stringValue = text + c.rest
            ed.setSelectedRange(NSRange(location: (text as NSString).length, length: (c.rest as NSString).length))
        }
    }
    func makeCoordinator() -> Coord { Coord(self) }

    final class Coord: NSObject, NSTextFieldDelegate {
        var parent: CommandField
        private var lastLength = 0
        init(_ p: CommandField) { parent = p }
        func controlTextDidChange(_ n: Notification) {
            guard let f = n.object as? NSTextField else { return }
            var typed = f.stringValue
            if let ed = f.currentEditor(), ed.selectedRange.length > 0, ed.selectedRange.location + ed.selectedRange.length == (typed as NSString).length {
                typed = (typed as NSString).substring(to: ed.selectedRange.location)
            }
            let deleting = (typed as NSString).length < lastLength
            lastLength = (typed as NSString).length
            parent.text = typed
            parent.onTyped(typed, deleting)
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
            switch sel {
            case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveBackward(_:)): parent.onMove(-1); return true
            case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveForward(_:)): parent.onMove(1); return true
            case #selector(NSResponder.insertNewline(_:)):
                if let f = control as? NSTextField, f.stringValue != parent.text, parent.completion != nil { parent.text = f.stringValue }
                parent.onEnter(NSEvent.modifierFlags); return true
            case #selector(NSResponder.cancelOperation(_:)): parent.onEscape(); return true
            case #selector(NSResponder.insertTab(_:)):
                // Tab : accepte l'autocomplétion
                textView.moveToEndOfLine(nil)
                if let f = control as? NSTextField { parent.text = f.stringValue; parent.onTyped(f.stringValue, true) }
                return true
            default: return false
            }
        }
    }
}

// MARK: - Sélecteur d'onglets (⌃Tab tenu)
struct SwitcherView: View {
    @Environment(WindowModel.self) var model
    @Environment(Store.self) var store
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(Array(model.switcherIds.enumerated()), id: \.element) { i, id in
                        let rt = WebEngine.shared.runtime(id)
                        VStack(alignment: .leading, spacing: 6) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06))
                                if let t = rt.thumbnail { Image(nsImage: t).resizable().aspectRatio(contentMode: .fill) }
                                else { FaviconView(tabId: id, size: 36) }
                            }
                            .frame(width: 200, height: 125)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            HStack(spacing: 6) {
                                FaviconView(tabId: id, size: 14)
                                Text(store.label(id)).font(.ui(12)).lineLimit(1)
                            }.frame(width: 200, alignment: .leading)
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 12).strokeBorder(i == model.switcherIndex ? Color.accentColor : .clear, lineWidth: 3))
                        .id(i)
                        .onTapGesture { model.switcherIndex = i; AppDelegate.shared.switcherCommit() }
                    }
                }
                .padding(16)
            }
            .onChange(of: model.switcherIndex) { proxy.scrollTo(model.switcherIndex, anchor: .center) }
        }
        .fixedSize(horizontal: model.switcherIds.count < 5, vertical: true)
        .background(RoundedRectangle(cornerRadius: 18).fill(.regularMaterial).shadow(color: .black.opacity(0.3), radius: 30, y: 10))
    }
}

private struct ListHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
