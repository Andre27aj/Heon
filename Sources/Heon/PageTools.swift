import AuthenticationServices
import AppKit
import PDFKit
import WebKit
import CryptoKit
import HeonCore

// MARK: - Éléments masqués pour de bon (⇧⌘H) — addons.json › hidden : { site: [{selector, label, date}] }
// Idée reprise de Search (github.com/driceroland/Search, Curtain.swift, licence MIT © Office Commun).
extension AddonsConfig {
    var hidden: [String: [[String: Any]]] {
        get { raw["hidden"] as? [String: [[String: Any]]] ?? [:] }
        set { raw["hidden"] = newValue }
    }
    /// Ce que reçoivent les pages : { site: [sélecteurs] }.
    var hiddenSelectors: [String: [String]] { hidden.mapValues { $0.compactMap { $0["selector"] as? String } }.filter { !$0.value.isEmpty } }
}

enum HiddenElements {
    static func add(host: String, selector: String, label: String, privateMode: Bool) {
        guard !host.isEmpty, !selector.isEmpty, selector.count < 600 else { return }
        let c = AppDelegate.shared.main
        // navigation privée : masqué pour cette page seulement, rien n'est gardé
        if privateMode { c.model.toast = T("Masqué (pas gardé en navigation privée)"); AppDelegate.shared.clearToastLater(2); return }
        var all = Store.shared.addons.hidden
        var list = all[host] ?? []
        guard !list.contains(where: { $0["selector"] as? String == selector }) else { return }
        list.append(["selector": selector, "label": label, "date": Date().timeIntervalSince1970])
        all[host] = Array(list.suffix(200))
        Store.shared.addons.hidden = all
        WebEngine.shared.addonsChanged()
        c.model.toast = T("Masqué sur {0} — Présentation › Éléments masqués pour le réafficher", host)
        AppDelegate.shared.clearToastLater(3)
    }
    static func list(_ host: String) -> [[String: Any]] { Store.shared.addons.hidden[host] ?? [] }
    static func remove(host: String, last: Bool) {
        var all = Store.shared.addons.hidden
        if last, var l = all[host], !l.isEmpty { l.removeLast(); all[host] = l.isEmpty ? nil : l } else { all[host] = nil }
        Store.shared.addons.hidden = all
        WebEngine.shared.addonsChanged()
    }
}

// MARK: - Rapports de plantage (en local) : quand la page d'un onglet plante, on garde de quoi comprendre
// Rien n'est envoyé : « Copier le rapport » ou « Signaler sur GitHub » (ouvre un ticket prérempli, que tu relis avant d'envoyer).
struct CrashReport: Codable {
    var date: Double
    var site: String          // le site seulement, jamais l'adresse complète
    var version: String
    var macOS: String
    var openTabs: Int
    var liveTabs: Int
    var memoryMB: Int
    var uptimeMin: Int
    var text: String {
        let d = Date(timeIntervalSince1970: date).formatted(date: .abbreviated, time: .standard)
        return """
        Héon \(version) — macOS \(macOS)
        Plantage de la page : \(site)
        Date : \(d)
        Onglets : \(openTabs) ouverts, \(liveTabs) actifs · mémoire de Héon : \(memoryMB) Mo · ouvert depuis \(uptimeMin) min
        """
    }
}

enum CrashReports {
    static let file = "crash-reports.json"
    static let started = Date()
    static var all: [CrashReport] { JSONFile.read([CrashReport].self, file) ?? [] }

    @discardableResult
    static func record(url: URL?, privateMode: Bool) -> CrashReport {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) } }
        let r = CrashReport(date: Date().timeIntervalSince1970,
                            site: privateMode ? T("(navigation privée)") : URLs.hostOf(url?.absoluteString ?? ""),
                            version: appVersion(), macOS: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
                            openTabs: Store.shared.state.allTabIds.count, liveTabs: WebEngine.shared.liveIds.count,
                            memoryMB: kr == KERN_SUCCESS ? Int(info.resident_size / 1_048_576) : 0,
                            uptimeMin: Int(Date().timeIntervalSince(started) / 60))
        var list = all
        list.append(r)
        JSONFile.write(Array(list.suffix(50)), file)
        return r
    }
    static func copy(_ r: CrashReport) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(r.text, forType: .string)
    }
    /// Ticket prérempli sur le GitHub public de Héon (rien ne part sans que tu cliques « Submit » sur GitHub).
    static func report(_ r: CrashReport) {
        var c = URLComponents(string: "https://github.com/Andre27aj/heon-versions/issues/new")!
        c.queryItems = [URLQueryItem(name: "title", value: "Plantage de page sur \(r.site) (Héon \(r.version))"),
                        URLQueryItem(name: "body", value: r.text + "\n\nCe que je faisais :\n")]
        if let u = c.url { AppDelegate.shared.main.open(u.absoluteString) }
    }
}

// MARK: - Lecteur PDF : PDFKit à la place de la page, avec surlignage, soulignement, barré et notes.
// Les annotations sont gardées par document (dossier pdf/ des données), sauf en navigation privée.
@MainActor
/// PDFView dont le zoom au trackpad marche dans les deux sens (pincer pour zoomer et dézoomer, double tap à deux doigts :
/// ajuster à la largeur / revenir), sans rester bloqué sur la taille « ajustée ».
final class HeonPDFView: PDFView {
    override func magnify(with e: NSEvent) {
        autoScales = false
        let next = scaleFactor * (1 + e.magnification)
        scaleFactor = min(maxScaleFactor, max(max(minScaleFactor, 0.25), next))
    }
    override func smartMagnify(with e: NSEvent) {
        if autoScales || abs(scaleFactor - scaleFactorForSizeToFit) < 0.01 { autoScales = false; scaleFactor = scaleFactorForSizeToFit * 2 }
        else { autoScales = true }
    }
    /// ⌘+ / ⌘− / ⌘0 de la barre des menus
    func step(_ d: Int) {
        if d == 0 { autoScales = true; return }
        autoScales = false
        scaleFactor = min(maxScaleFactor, max(0.25, scaleFactor * (d > 0 ? 1.25 : 0.8)))
    }
}

final class PDFReaderView: NSView {
    let tabId: String
    let source: URL
    let privateMode: Bool
    let pdf = HeonPDFView()
    private let thumbs = PDFThumbnailView()
    private let search = NSSearchField()
    private var results: [PDFSelection] = []
    private var resultIndex = 0
    private var saveWork: DispatchWorkItem?
    /// Annoté ou pivoté depuis l'ouverture : seul ce cas est gardé sur le disque (avant, chaque PDF lu y restait).
    private var edited = false
    private var pdfLeading: NSLayoutConstraint?
    var onWebView: (() -> Void)?
    /// Le fichier tel que reçu du site (sert de secours si la copie réécrite par PDFKit est illisible).
    var original: Data?
    private let pageLabel = NSTextField(labelWithString: "")

    static func storeURL(for url: URL) -> URL {
        let h = SHA256.hash(data: Data(url.absoluteString.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return Paths.data.appendingPathComponent("pdf", isDirectory: true).appendingPathComponent(h + ".pdf")
    }

    init(tabId: String, source: URL, document: PDFDocument, privateMode: Bool) {
        self.tabId = tabId; self.source = source; self.privateMode = privateMode
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        pdf.document = document
        pdf.autoScales = true
        pdf.displayMode = .singlePageContinuous
        pdf.displaysPageBreaks = true
        pdf.backgroundColor = NSColor.underPageBackgroundColor
        thumbs.pdfView = pdf
        thumbs.thumbnailSize = NSSize(width: 90, height: 120)
        thumbs.backgroundColor = NSColor.windowBackgroundColor
        thumbs.isHidden = true

        let bar = NSStackView()
        bar.orientation = .horizontal
        bar.spacing = 6
        bar.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        func button(_ symbol: String, _ tip: String, _ sel: Selector) -> NSButton {
            let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip) ?? NSImage(), target: self, action: sel)
            b.bezelStyle = .texturedRounded; b.toolTip = tip
            return b
        }
        bar.addArrangedSubview(button("sidebar.left", T("Miniatures"), #selector(toggleThumbs)))
        bar.addArrangedSubview(NSBox.separator())
        bar.addArrangedSubview(button("highlighter", T("Surligner la sélection"), #selector(highlight)))
        bar.addArrangedSubview(button("underline", T("Souligner la sélection"), #selector(underline)))
        bar.addArrangedSubview(button("strikethrough", T("Barrer la sélection"), #selector(strike)))
        bar.addArrangedSubview(button("note.text.badge.plus", T("Ajouter une note"), #selector(addNote)))
        bar.addArrangedSubview(button("eraser", T("Effacer les annotations de la sélection (ou la dernière)"), #selector(erase)))
        bar.addArrangedSubview(NSBox.separator())
        bar.addArrangedSubview(button("rotate.left", T("Pivoter à gauche (⌥ : cette page seulement)"), #selector(rotateLeft)))
        bar.addArrangedSubview(button("rotate.right", T("Pivoter à droite (⌥ : cette page seulement)"), #selector(rotateRight)))
        bar.addArrangedSubview(NSBox.separator())
        bar.addArrangedSubview(button("minus.magnifyingglass", T("Zoom arrière"), #selector(zoomOut)))
        bar.addArrangedSubview(button("plus.magnifyingglass", T("Zoom avant"), #selector(zoomIn)))
        bar.addArrangedSubview(button("arrow.left.and.right", T("Ajuster à la largeur"), #selector(fitWidth)))
        pageLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        pageLabel.textColor = .secondaryLabelColor
        bar.addArrangedSubview(pageLabel)
        let spacer = NSView(); spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        bar.addArrangedSubview(spacer)
        search.placeholderString = T("Rechercher dans le PDF")
        search.target = self; search.action = #selector(find)
        search.sendsWholeSearchString = true
        search.widthAnchor.constraint(equalToConstant: 200).isActive = true
        bar.addArrangedSubview(search)
        bar.addArrangedSubview(button("square.and.arrow.down", T("Télécharger le PDF (avec tes annotations)…"), #selector(saveCopy)))
        bar.addArrangedSubview(button("globe", T("Revenir à l’affichage web"), #selector(webView)))

        let line = NSBox(); line.boxType = .separator
        for v in [bar, line, thumbs, pdf] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: topAnchor), bar.leadingAnchor.constraint(equalTo: leadingAnchor), bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.topAnchor.constraint(equalTo: bar.bottomAnchor), line.leadingAnchor.constraint(equalTo: leadingAnchor), line.trailingAnchor.constraint(equalTo: trailingAnchor),
            thumbs.topAnchor.constraint(equalTo: line.bottomAnchor), thumbs.bottomAnchor.constraint(equalTo: bottomAnchor), thumbs.leadingAnchor.constraint(equalTo: leadingAnchor),
            thumbs.widthAnchor.constraint(equalToConstant: 120),
            pdf.topAnchor.constraint(equalTo: line.bottomAnchor), pdf.bottomAnchor.constraint(equalTo: bottomAnchor), pdf.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        pdfLeading = pdf.leadingAnchor.constraint(equalTo: leadingAnchor)
        pdfLeading?.isActive = true
        NotificationCenter.default.addObserver(self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: pdf)
        pageChanged()
    }
    @objc func pageChanged() {
        guard let doc = pdf.document, let p = pdf.currentPage else { pageLabel.stringValue = ""; return }
        pageLabel.stringValue = "\(doc.index(for: p) + 1) / \(doc.pageCount)"
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc func toggleThumbs() {
        thumbs.isHidden.toggle()
        pdfLeading?.isActive = false
        pdfLeading = thumbs.isHidden ? pdf.leadingAnchor.constraint(equalTo: leadingAnchor) : pdf.leadingAnchor.constraint(equalTo: thumbs.trailingAnchor)
        pdfLeading?.isActive = true
    }
    @objc func zoomIn() { pdf.autoScales = false; pdf.zoomIn(nil) }
    @objc func fitWidth() { pdf.autoScales = true }
    @objc func rotateLeft() { rotate(-90) }
    @objc func rotateRight() { rotate(90) }
    /// Pivote tout le document, toutes les pages dans le même sens (⌥ : la page affichée seulement) ; gardé avec les annotations.
    func rotate(_ by: Int, all: Bool = !NSEvent.modifierFlags.contains(.option)) {
        guard let doc = pdf.document, let cur = pdf.currentPage else { return }
        let pages = all ? (0..<doc.pageCount).compactMap { doc.page(at: $0) } : [cur]
        for p in pages { p.rotation = ((p.rotation + by) % 360 + 360) % 360 }
        pdf.layoutDocumentView()
        pdf.go(to: cur)
        changed()
    }
    @objc func zoomOut() { pdf.autoScales = false; pdf.zoomOut(nil) }
    @objc func webView() { onWebView?() }

    // ---------- annotations ----------
    @discardableResult
    func mark(_ type: PDFAnnotationSubtype, _ color: NSColor) -> Int {
        guard let sel = pdf.currentSelection, !(sel.string ?? "").isEmpty else { hint(); return 0 }
        var n = 0
        for line in sel.selectionsByLine() {
            for page in line.pages {
                let a = PDFAnnotation(bounds: line.bounds(for: page), forType: type, withProperties: nil)
                a.color = color
                a.userName = "Héon"
                page.addAnnotation(a)
                n += 1
            }
        }
        pdf.clearSelection()
        changed()
        return n
    }
    @objc func highlight() { mark(.highlight, NSColor.systemYellow.withAlphaComponent(0.5)) }
    @objc func underline() { mark(.underline, NSColor.systemBlue) }
    @objc func strike() { mark(.strikeOut, NSColor.systemRed) }
    @objc func addNote() {
        let a = NSAlert()
        a.messageText = T("Ajouter une note")
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 60))
        f.placeholderString = T("Ta note…")
        a.accessoryView = f
        a.addButton(withTitle: T("Ajouter")); a.addButton(withTitle: T("Annuler"))
        a.window.initialFirstResponder = f
        guard a.runModal() == .alertFirstButtonReturn, !f.stringValue.isEmpty else { return }
        let page: PDFPage?
        var point: NSPoint
        if let sel = pdf.currentSelection, let p = sel.pages.first {
            page = p; let b = sel.bounds(for: p); point = NSPoint(x: b.maxX + 2, y: b.maxY - 18)
        } else {
            page = pdf.currentPage
            let b = page?.bounds(for: .mediaBox) ?? .zero
            point = NSPoint(x: b.maxX - 40, y: b.maxY - 40)
        }
        guard let page else { return }
        let n = PDFAnnotation(bounds: NSRect(origin: point, size: NSSize(width: 20, height: 20)), forType: .text, withProperties: nil)
        n.contents = f.stringValue
        n.color = .systemYellow
        n.userName = "Héon"
        page.addAnnotation(n)
        changed()
    }
    @objc func erase() {
        guard let doc = pdf.document else { return }
        if let sel = pdf.currentSelection, !(sel.string ?? "").isEmpty {
            for p in sel.pages {
                let b = sel.bounds(for: p)
                for a in p.annotations where a.userName == "Héon" && a.bounds.intersects(b) { p.removeAnnotation(a) }
            }
            pdf.clearSelection()
        } else {
            // la dernière annotation de Héon, sur la dernière page qui en a
            for i in stride(from: doc.pageCount - 1, through: 0, by: -1) {
                if let p = doc.page(at: i), let a = p.annotations.last(where: { $0.userName == "Héon" }) { p.removeAnnotation(a); break }
            }
        }
        changed()
    }
    private func hint() {
        let c = AppDelegate.shared.main
        c.model.toast = T("Sélectionne d’abord du texte dans le PDF")
        AppDelegate.shared.clearToastLater(2)
    }
    /// Enregistre la copie annotée (un peu après la dernière modification).
    private func changed() {
        edited = true
        guard !privateMode else { return }
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: w)
    }
    func saveNow() {
        guard !privateMode, edited, let d = exportData() else { return }
        let to = Self.storeURL(for: source)
        try? FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: to, options: .atomic)
    }
    /// Le PDF à enregistrer : réécrit par PDFKit (annotations, rotation) puis relu pour vérifier qu'il est sain ;
    /// sinon le fichier d'origine, intact.
    func exportData() -> Data? {
        guard let doc = pdf.document else { return original }
        if let d = doc.dataRepresentation(), d.starts(with: Data("%PDF".utf8)), let back = PDFDocument(data: d), back.pageCount == doc.pageCount { return d }
        return original
    }
    var fileName: String {
        let n = source.lastPathComponent.removingPercentEncoding ?? source.lastPathComponent
        return n.lowercased().hasSuffix(".pdf") ? n : (n.isEmpty ? "document" : n) + ".pdf"
    }
    @objc func saveCopy() {
        let p = NSSavePanel()
        p.allowedContentTypes = [.pdf]
        p.nameFieldStringValue = fileName
        p.directoryURL = Paths.downloads
        let done = { [weak self] (u: URL) in
            guard let self else { return }
            let ok = self.exportData().map { (try? $0.write(to: u, options: .atomic)) != nil } ?? false
            AppDelegate.shared.focused?.model.show(ok ? T("Enregistré : {0}", u.lastPathComponent) : T("Enregistrement impossible"), seconds: 2.4)
        }
        guard let w = window else { if p.runModal() == .OK, let u = p.url { done(u) }; return }
        p.beginSheetModal(for: w) { r in if r == .OK, let u = p.url { done(u) } }
    }

    // ---------- recherche ----------
    @objc func find() {
        let q = search.stringValue
        guard let doc = pdf.document, !q.isEmpty else { results = []; pdf.highlightedSelections = nil; return }
        if results.first?.string?.compare(q, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame {
            results = doc.findString(q, withOptions: [.caseInsensitive, .diacriticInsensitive]); resultIndex = -1
        }
        guard !results.isEmpty else { NSSound.beep(); return }
        resultIndex = (resultIndex + 1) % results.count
        pdf.highlightedSelections = results
        pdf.setCurrentSelection(results[resultIndex], animate: true)
        pdf.scrollSelectionToVisible(nil)
    }
}

enum PDFReader {
    /// Une fois : retire les copies gardées par les anciennes versions qui n'ont ni annotation de Héon ni page pivotée
    /// (de simples PDF lus, parfois des dizaines de Mo chacun). Fait en arrière-plan.
    static func pruneUnedited() {
        let key = "pdfPruned1"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        let dir = Paths.data.appendingPathComponent("pdf", isDirectory: true)
        DispatchQueue.global(qos: .utility).async {
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            for f in files where f.pathExtension == "pdf" {
                guard let d = PDFDocument(url: f) else { continue }
                let kept = (0..<d.pageCount).contains { i in
                    guard let p = d.page(at: i) else { return false }
                    return p.rotation != 0 || p.annotations.contains { $0.userName == "Héon" }
                }
                if !kept { try? FileManager.default.removeItem(at: f) }
            }
        }
    }
    /// Lecteurs ouverts, par onglet.
    static var readers: [String: PDFReaderView] = [:]
    /// Onglets où on est revenu à l'affichage web (jusqu'au prochain PDF).
    static var webOnly: Set<String> = []
    private static var loading: Set<String> = []

    /// Une page PDF vient de finir de charger dans `v` : on prépare le lecteur.
    static func prepare(_ v: HeonWebView) {
        guard let url = v.url, Store.shared.addons.on("pdfReader"), !webOnly.contains(v.tabId), !loading.contains(v.tabId) else { return }
        if let r = readers[v.tabId], r.source == url { return }
        let id = v.tabId, priv = v.privateMode
        loading.insert(id)
        Task { @MainActor in
            defer { loading.remove(id) }
            let saved = PDFReaderView.storeURL(for: url)
            var doc: PDFDocument? = priv ? nil : PDFDocument(url: saved)
            var original: Data?
            if doc == nil {
                original = await fetch(url, store: v.configuration.websiteDataStore)
                doc = original.flatMap(PDFDocument.init(data:))
            }
            guard let doc, WebEngine.shared.existing(id)?.url == url else { return }
            let r = PDFReaderView(tabId: id, source: url, document: doc, privateMode: priv)
            r.original = original ?? (try? Data(contentsOf: saved))
            r.onWebView = { webOnly.insert(id); close(id) }
            readers[id] = r
            AppDelegate.shared.windows.forEach { $0.refresh() }
        }
    }
    /// L'onglet n'affiche plus un PDF (nouvelle page) : le lecteur s'en va.
    static func left(_ id: String) {
        webOnly.remove(id)
        close(id)
    }
    static func close(_ id: String) {
        guard let r = readers[id] else { return }
        MainActor.assumeIsolated { r.saveNow(); r.removeFromSuperview() }
        readers[id] = nil
        AppDelegate.shared.windows.forEach { $0.refresh() }
    }
    /// Le PDF lui-même : fichier local, ou téléchargé avec les cookies du site (documents derrière une connexion).
    static func fetch(_ url: URL, store: WKWebsiteDataStore) async -> Data? {
        if url.isFileURL { return try? Data(contentsOf: url) }
        guard url.scheme == "https" || url.scheme == "http" else { return nil }
        let cookies = await store.httpCookieStore.allCookies().filter { c in
            guard let h = url.host else { return false }
            let d = c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain
            return h == d || h.hasSuffix("." + d)
        }
        var req = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 60)
        HTTPCookie.requestHeaderFields(with: cookies).forEach { req.setValue($1, forHTTPHeaderField: $0) }
        req.httpShouldHandleCookies = false
        guard let (d, r) = try? await URLSession.shared.data(for: req), (r as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
              d.starts(with: Data("%PDF".utf8)) else { return nil }
        return d
    }
}

extension NSBox {
    static func separator() -> NSBox {
        let b = NSBox(); b.boxType = .separator
        b.widthAnchor.constraint(equalToConstant: 1).isActive = true
        b.heightAnchor.constraint(equalToConstant: 18).isActive = true
        return b
    }
}

// MARK: - Recherche dans le texte de tous les onglets ouverts (⌘T puis « / », ou ⌥⌘F)
enum PageTexts {
    /// Texte de chaque onglet chargé (en mémoire seulement), capturé à la fin du chargement.
    static var texts: [String: String] = [:]
    static func capture(_ v: HeonWebView) {
        let id = v.tabId
        v.evaluateJavaScript("(document.body ? document.body.innerText : '').slice(0, 300000)", in: nil, in: .defaultClient) { r in
            if case .success(let t) = r, let s = t as? String { texts[id] = s }
        }
    }
    /// Met à jour les onglets actifs (le texte a pu changer depuis le chargement).
    static func refreshLive() {
        for id in WebEngine.shared.liveIds { if let v = WebEngine.shared.existing(id) { capture(v) } }
    }
    static func forget(_ id: String) { texts[id] = nil }

    struct Hit { let tabId: String; let snippet: String; let count: Int }
    static func search(_ q: String) -> [Hit] {
        guard q.count >= 2 else { return [] }
        var out: [Hit] = []
        for id in Store.shared.state.allTabIds {
            guard let t = texts[id], Store.shared.tab(id) != nil else { continue }
            var ranges: [Range<String.Index>] = []
            var from = t.startIndex
            while ranges.count < 99, let r = t.range(of: q, options: [.caseInsensitive, .diacriticInsensitive], range: from..<t.endIndex) {
                ranges.append(r); from = r.upperBound
            }
            guard let first = ranges.first else { continue }
            let a = t.index(first.lowerBound, offsetBy: -50, limitedBy: t.startIndex) ?? t.startIndex
            let b = t.index(first.upperBound, offsetBy: 70, limitedBy: t.endIndex) ?? t.endIndex
            let snip = (a > t.startIndex ? "…" : "") + t[a..<b].replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces) + (b < t.endIndex ? "…" : "")
            out.append(Hit(tabId: id, snippet: snip, count: ranges.count))
        }
        return out.sorted { $0.count > $1.count }
    }
}

// MARK: - Passkeys (WebAuthn) — seulement dans une version signée par un compte Apple qui a reçu l'autorisation
// « Web Browser Public Key Credential » (profil intégré à l'app, voir build/apple.env.example).
enum Passkeys {
    /// Le profil Apple (avec l'autorisation des passkeys) est intégré à cette version de Héon.
    static var supported: Bool {
        FileManager.default.fileExists(atPath: Bundle.main.bundleURL.appendingPathComponent("Contents/embedded.provisionprofile").path)
    }
    private static let manager = ASAuthorizationWebBrowserPublicKeyCredentialManager()
    static var state: ASAuthorizationWebBrowserPublicKeyCredentialManager.AuthorizationState { manager.authorizationStateForPlatformCredentials }
    static var label: String {
        guard supported else { return T("Pas disponibles dans cette version (signature Apple nécessaire)") }
        switch state {
        case .authorized: return T("Activées")
        case .denied: return T("Refusées : Réglages Système › Confidentialité et sécurité › Passkeys")
        default: return T("Pas encore autorisées")
        }
    }
    /// Demande à macOS l'accès aux passkeys de l'utilisateur (une seule fois : macOS retient la réponse).
    static func request(_ done: @escaping (Bool) -> Void = { _ in }) {
        guard supported else { done(false); return }
        manager.requestAuthorizationForPublicKeyCredentials { st in DispatchQueue.main.async { done(st == .authorized) } }
    }
    /// Au lancement : premier démarrage d'une version qui les permet → macOS pose la question.
    static func askOnceIfNeeded() {
        guard supported, state == .notDetermined, !UserDefaults.standard.bool(forKey: "passkeysAsked") else { return }
        UserDefaults.standard.set(true, forKey: "passkeysAsked")
        request()
    }
}

// MARK: - Session : après un plantage (ou un arrêt forcé), proposer de rouvrir les onglets qui étaient ouverts
// session.json : { "clean": false pendant que Héon tourne, true après « Quitter » ; "tabs": [ids, du plus récent] }
enum Session {
    private static let file = "session.json"
    private struct State: Codable { var clean: Bool; var tabs: [String]; var at: Millis }
    private static var timer: Timer?
    private static var last: [String] = []

    /// Au lancement : les onglets de la session précédente si elle ne s'est pas terminée proprement.
    static func start() -> [String] {
        let prev = JSONFile.read(State.self, file)
        let toRestore = (prev?.clean == false ? prev?.tabs : nil)?.filter { Store.shared.tab($0) != nil } ?? []
        save(clean: false)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            let now = current()
            if now != last { save(clean: false) }
        }
        return toRestore
    }
    static func markClean() { timer?.invalidate(); save(clean: true) }

    /// Onglets ouverts (vus depuis le lancement), du plus récent au plus ancien ; jamais ceux des espaces privés.
    private static func current() -> [String] {
        var out: [String] = []
        for c in AppDelegate.shared.windows {
            for id in [c.activeTab].compactMap({ $0 }) + c.recentOrder where !out.contains(id) && WebEngine.shared.existing(id) != nil {
                if let sid = Store.shared.state.spaceOf(id), Store.shared.space(sid)?.isPrivate == true { continue }
                out.append(id)
            }
        }
        return Array(out.prefix(20))
    }
    private static func save(clean: Bool) {
        last = current()
        JSONFile.write(State(clean: clean, tabs: last, at: nowMs()), file)
    }
}

// MARK: - Profils : des Héon séparés (onglets, espaces, historique, réglages, mots de passe, extensions, cookies).
// profiles.json (dans le dossier principal) : [{ "id": "p_…", "name": "École", "emoji": "🎒" }] ; le profil « Principal »
// est l'ancien dossier, intact. Le profil choisi est gardé dans les préférences ; en changer relance Héon.
struct HeonProfile: Codable, Equatable { var id: String; var name: String; var emoji: String }

enum Profiles {
    static let base: URL = {
        if let d = ProcessInfo.processInfo.environment["HEON_DATA_DIR"], !d.isEmpty { return URL(fileURLWithPath: d, isDirectory: true) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Arco", isDirectory: true)
    }()
    private static var listFile: URL { base.appendingPathComponent("profiles.json") }
    /// Profil actif ("" = Principal), lu une fois au lancement.
    static let currentId: String = {
        if ProcessInfo.processInfo.environment["HEON_DATA_DIR"] != nil { return "" }
        let id = UserDefaults.standard.string(forKey: "heonProfile") ?? ""
        return all.contains { $0.id == id } ? id : ""
    }()
    static var all: [HeonProfile] {
        (try? Data(contentsOf: listFile)).flatMap { try? JSONDecoder().decode([HeonProfile].self, from: $0) } ?? []
    }
    static var current: HeonProfile? { all.first { $0.id == currentId } }
    static var currentName: String { current.map { ($0.emoji.isEmpty ? "" : $0.emoji + " ") + $0.name } ?? T("Principal") }
    /// Dossier de données d'un profil (Principal : le dossier d'origine).
    static func dataDir(_ id: String) -> URL { id.isEmpty ? base : base.appendingPathComponent("Profiles/\(id)", isDirectory: true) }

    /// Cookies et stockage des sites du profil (Principal : celui de toujours).
    static var dataStore: WKWebsiteDataStore { currentId.isEmpty ? .default() : WKWebsiteDataStore(forIdentifier: stableUUID("heon-profile-" + currentId)) }

    @discardableResult
    static func create(name: String, emoji: String) -> HeonProfile {
        let p = HeonProfile(id: "p_" + String(UUID().uuidString.lowercased().prefix(8)), name: name, emoji: emoji)
        save(all + [p])
        try? FileManager.default.createDirectory(at: dataDir(p.id), withIntermediateDirectories: true)
        return p
    }
    /// Supprime un profil (pas celui en cours) : son dossier et ses données de sites.
    static func delete(_ id: String) {
        guard !id.isEmpty, id != currentId else { return }
        save(all.filter { $0.id != id })
        try? FileManager.default.removeItem(at: dataDir(id))
        WKWebsiteDataStore.remove(forIdentifier: stableUUID("heon-profile-" + id)) { _ in }
    }
    private static func save(_ l: [HeonProfile]) {
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try? JSONEncoder().encode(l).write(to: listFile, options: .atomic)
    }
    /// Passe à un autre profil : Héon se ferme proprement et se relance dans ce profil.
    static func switchTo(_ id: String) {
        guard id != currentId else { return }
        UserDefaults.standard.set(id, forKey: "heonProfile")
        UserDefaults.standard.synchronize()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1.2; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }
}

// MARK: - Taux de change pour ⌘T (Banque centrale européenne via frankfurter.app, une fois par jour, rien d'envoyé)
enum Rates {
    nonisolated(unsafe) private(set) static var rates: [String: Double] = {
        (JSONFile.readAny("rates.json") as? [String: Any])?["rates"] as? [String: Double] ?? [:]
    }()
    static func refreshIfNeeded() {
        let j = JSONFile.readAny("rates.json") as? [String: Any]
        let at = j?["at"] as? Double ?? 0
        guard Date().timeIntervalSince1970 - at > 20 * 3600, let u = URL(string: "https://api.frankfurter.app/latest?from=EUR") else { return }
        Task {
            guard let (d, r) = try? await URLSession.shared.data(from: u), (r as? HTTPURLResponse)?.statusCode == 200,
                  let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let rs = o["rates"] as? [String: Double] else { return }
            await MainActor.run {
                rates = rs
                JSONFile.writeAny(["at": Date().timeIntervalSince1970, "rates": rs], "rates.json")
            }
        }
    }
}
