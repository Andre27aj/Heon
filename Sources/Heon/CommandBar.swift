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
    var run: () -> Void
}

struct CommandBar: View {
    @Environment(WindowModel.self) var model
    @Environment(Store.self) var store
    @Environment(\.controller) var ctl
    let editURL: Bool
    @State private var query = ""
    @State private var selected = 0
    @State private var completion: Search.Completion?

    var body: some View {
        let items = results()
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: editURL ? "globe" : "magnifyingglass").font(.system(size: 16)).foregroundStyle(.secondary)
                CommandField(text: $query, completion: completion, placeholder: editURL ? T("Adresse ou recherche") : T("Rechercher ou saisir une adresse — « > » pour les actions"),
                             initial: editURL ? (ctl?.activeTab.flatMap { store.tab($0)?.url } ?? "") : "",
                             onMove: { d in selected = max(0, min(items.count - 1, selected + d)) },
                             onEnter: { mods in run(items, mods) },
                             onEscape: { model.overlay = .none },
                             onTyped: { typed, deleting in
                                selected = 0
                                completion = deleting || editURL ? nil : Search.autocomplete(typed, history: store.history)
                             })
                    .frame(height: 26)
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            if !items.isEmpty {
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { i, it in
                                CmdRow(item: it, selected: i == selected)
                                    .id(i)
                                    .onTapGesture { selected = i; run(items, []) }
                                    .onHover { if $0 { selected = i } }
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 400)
                    .onChange(of: selected) { proxy.scrollTo(selected); speculate(items) }
                    .onChange(of: query) { speculate(items) }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 14).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.25), radius: 30, y: 12)
    }

    /// Pré-rendu de l'adresse sélectionnée (site souvent visité) : Entrée l'affiche aussitôt.
    func speculate(_ items: [CmdItem]) {
        guard !editURL, items.indices.contains(selected), let u = items[selected].url, Prerender.worth(u), let sid = ctl?.model.spaceId else { return }
        let q = query
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { if q == query { Prerender.shared.start(u, spaceId: sid) } }
    }

    func run(_ items: [CmdItem], _ mods: NSEvent.ModifierFlags) {
        guard !items.isEmpty else { return }
        let it = items[min(selected, items.count - 1)]
        model.overlay = .none
        it.run()
    }

    func results() -> [CmdItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        var out: [CmdItem] = []
        let actionsOnly = q.hasPrefix(">")
        let aq = actionsOnly ? String(q.dropFirst()).trimmingCharacters(in: .whitespaces) : q
        let ctl = self.ctl
        let edit = editURL

        if !actionsOnly && !q.isEmpty {
            // 1. aller / chercher
            let typed = completion.map { $0.display } ?? q
            if let r = URLs.toUrl(typed, engine: store.settings.searchEngine) {
                let engine = Engines.get(store.settings.searchEngine).name
                out.append(CmdItem(id: "go", icon: r.search ? .symbol("magnifyingglass") : .url(r.url),
                                   title: r.search ? T("Rechercher « {0} »", q) : (completion?.display ?? q),
                                   subtitle: r.search ? engine : T("Aller au site"), url: r.search ? nil : (completion?.url ?? r.url), run: { ctl?.open(completion?.url ?? r.url, newTab: !edit) }))
            }
            if AI.shared.available {
                out.append(CmdItem(id: "ai", icon: .symbol("sparkles"), title: T("Demander à l’IA : {0}", q), subtitle: AI.shared.label, run: { AppDelegate.shared.askAI(q) }))
            }
            // 2. onglets ouverts (tous les espaces)
            let tabs = store.state.allTabIds.compactMap { id -> (String, Double)? in
                guard let t = store.tab(id), id != ctl?.activeTab else { return nil }
                let s = max(Search.score(q, store.label(id)) * 1.1, Search.score(q, t.title), Search.score(q, t.url) * 0.8)
                return s > 0 ? (id, s) : nil
            }.sorted { $0.1 > $1.1 }.prefix(5)
            for (id, _) in tabs {
                let sp = store.space(store.state.spaceOf(id))
                out.append(CmdItem(id: "tab-" + id, icon: .tab(id), title: store.label(id), subtitle: URLs.hostOf(store.tab(id)?.url ?? ""),
                                   badge: sp.map { ($0.emoji.isEmpty ? "" : $0.emoji + " ") + $0.name } ?? T("Favori"), run: { ctl?.select(id) }))
            }
            // 3. historique, dédoublonné (par titre + domaine pour les sites concernés)
            var seen = Set(tabs.compactMap { store.tab($0.0).map { Search.dedupKey(url: $0.url, title: $0.title, rules: store.rules) } })
            let hist = store.history.compactMap { h -> (HistoryEntry, Double)? in
                let s = max(Search.score(q, h.title), Search.score(q, h.url) * 0.9)
                return s > 0 ? (h, s + log(Double(h.visits) + 1) * 2) : nil
            }.sorted { $0.1 > $1.1 }
            var n = 0
            for (h, _) in hist where n < 6 {
                guard seen.insert(Search.dedupKey(url: h.url, title: h.title, rules: store.rules)).inserted else { continue }
                n += 1
                out.append(CmdItem(id: "h-" + h.url, icon: .url(h.favicon.isEmpty ? URLs.faviconFor(h.url) : h.favicon), title: h.title.nilIfEmpty ?? h.url,
                                   subtitle: URLs.hostOf(h.url), badge: T("Historique"), url: h.url, run: { ctl?.open(h.url, newTab: !edit) }))
            }
            // 4. archive
            for a in store.state.archive where Search.score(q, a.title + " " + a.url) > 0 {
                if out.count > 16 { break }
                out.append(CmdItem(id: "a-\(a.url)-\(a.archivedAt)", icon: .url(a.favicon.isEmpty ? URLs.faviconFor(a.url) : a.favicon), title: a.title.nilIfEmpty ?? a.url,
                                   subtitle: URLs.hostOf(a.url), badge: T("Archive"), run: { ctl?.open(a.url) }))
            }
        }
        // 5. actions
        let acts = AppDelegate.shared.commandActions()
        let scored = aq.isEmpty ? (actionsOnly ? acts.map { ($0, 1.0) } : []) : acts.compactMap { a -> (CmdItem, Double)? in
            let s = Search.score(aq, a.title)
            return s > 0 ? (a, s) : nil
        }.sorted { $0.1 > $1.1 }
        out += scored.prefix(actionsOnly ? 60 : 4).map(\.0)

        // vide : onglets récents de l'espace
        if q.isEmpty && !actionsOnly {
            let recent = (ctl?.recentOrder ?? []).filter { $0 != ctl?.activeTab && store.tab($0) != nil }.prefix(6)
            for id in recent {
                out.append(CmdItem(id: "r-" + id, icon: .tab(id), title: store.label(id), subtitle: URLs.hostOf(store.tab(id)?.url ?? ""), badge: T("Onglet"), run: { ctl?.select(id) }))
            }
        }
        return out
    }
}

struct CmdRow: View {
    let item: CmdItem
    let selected: Bool
    var body: some View {
        HStack(spacing: 10) {
            Group {
                switch item.icon {
                case .symbol(let s): Image(systemName: s).font(.system(size: 13)).frame(width: 18)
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
        .font(.system(size: 13))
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
            f.currentEditor()?.selectAll(nil)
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
            case #selector(NSResponder.moveUp(_:)): parent.onMove(-1); return true
            case #selector(NSResponder.moveDown(_:)): parent.onMove(1); return true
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
                                Text(store.label(id)).font(.system(size: 12)).lineLimit(1)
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
