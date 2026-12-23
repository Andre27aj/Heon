// Héon — aperçu avant impression (⌘P) : les pages telles qu'elles sortiront, avec l'orientation et l'échelle,
// puis « Imprimer… » (panneau macOS) ou « Enregistrer en PDF ».
import AppKit
import PDFKit
import WebKit
import HeonCore

final class PrintPreview: NSObject, NSWindowDelegate {
    private static var current: PrintPreview?
    private let webView: WKWebView
    private weak var parent: NSWindow?
    private let panel: NSPanel
    private let pdfView = PDFView()
    private let orientation = NSSegmentedControl(labels: [T("Portrait"), T("Paysage")], trackingMode: .selectOne, target: nil, action: nil)
    private let scale = NSPopUpButton()
    private let info = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private var tmp: URL?
    private var document: PDFDocument?
    var title: String
    // macOS termine une impression sur un fil secondaire puis rappelle l'aperçu : il doit rester en vie
    // jusque-là, même fermé (sinon plantage dans -[NSConcretePrintOperation _finishModalOperation]).
    private var keepAlive: PrintPreview?
    private var busy = false      // une préparation des pages est en cours
    private var again = false     // échelle / orientation changée pendant la préparation : refaire à la fin
    private var printing = false
    private var closed = false

    static func show(_ v: WKWebView, in window: NSWindow) {
        current?.close()
        let p = PrintPreview(webView: v, parent: window)
        current = p
        p.render()
    }

    private init(webView: WKWebView, parent: NSWindow) {
        self.webView = webView
        self.parent = parent
        title = webView.title ?? T("Page")
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 760, height: 860), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        panel.title = T("Aperçu avant impression")
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        let root = NSView()
        panel.contentView = root

        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displaysPageBreaks = true
        pdfView.backgroundColor = NSColor.underPageBackgroundColor

        orientation.selectedSegment = 0
        orientation.target = self; orientation.action = #selector(changed)
        for (t, v) in [("50 %", 50), ("75 %", 75), ("90 %", 90), ("100 %", 100), ("110 %", 110), ("125 %", 125)] {
            scale.addItem(withTitle: t); scale.lastItem?.tag = v
        }
        scale.selectItem(withTag: 100)
        scale.target = self; scale.action = #selector(changed)
        info.textColor = .secondaryLabelColor
        info.font = .systemFont(ofSize: 12)
        spinner.style = .spinning; spinner.controlSize = .small; spinner.isDisplayedWhenStopped = false

        let printButton = NSButton(title: T("Imprimer…"), target: self, action: #selector(doPrint))
        printButton.keyEquivalent = "\r"
        printButton.bezelColor = .controlAccentColor
        let pdfButton = NSButton(title: T("Enregistrer en PDF…"), target: self, action: #selector(savePDF))
        let closeButton = NSButton(title: T("Fermer"), target: self, action: #selector(closeIt))
        closeButton.keyEquivalent = "\u{1b}"
        let spacer = NSView(); spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bar = NSStackView(views: [orientation, NSTextField(labelWithString: T("Échelle :")), scale, info, spinner, spacer, closeButton, pdfButton, printButton])
        bar.orientation = .horizontal
        bar.spacing = 8
        bar.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        let line = NSBox(); line.boxType = .separator
        for v in [pdfView, line, bar] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        NSLayoutConstraint.activate([
            pdfView.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor), pdfView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            pdfView.trailingAnchor.constraint(equalTo: root.trailingAnchor), pdfView.bottomAnchor.constraint(equalTo: line.topAnchor),
            line.leadingAnchor.constraint(equalTo: root.leadingAnchor), line.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bar.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor), bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        if let f = parent.screen?.visibleFrame ?? NSScreen.main?.visibleFrame {
            panel.setFrame(NSRect(x: f.midX - 390, y: f.minY + 40, width: 780, height: min(900, f.height - 80)), display: false)
        }
        parent.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
    }

    private var printInfo: NSPrintInfo {
        let i = NSPrintInfo.shared.copy() as! NSPrintInfo
        i.orientation = orientation.selectedSegment == 1 ? .landscape : .portrait
        i.scalingFactor = CGFloat(scale.selectedTag()) / 100
        i.topMargin = 28; i.bottomMargin = 28; i.leftMargin = 28; i.rightMargin = 28
        i.isHorizontallyCentered = true
        i.isVerticallyCentered = false
        return i
    }

    /// Les pages sont produites comme pour l'impression (pagination de WebKit), dans un PDF temporaire.
    private func render() {
        if closed { return }
        if busy { again = true; return }
        busy = true
        keepAlive = self
        spinner.startAnimation(nil)
        info.stringValue = T("Préparation…")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("heon-apercu-\(UUID().uuidString).pdf")
        let i = printInfo
        i.jobDisposition = .save
        i.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        let op = webView.printOperation(with: i)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        op.view?.frame = webView.bounds
        tmp.map { try? FileManager.default.removeItem(at: $0) }
        tmp = url
        op.runModal(for: panel, delegate: self, didRun: #selector(rendered(_:success:contextInfo:)), contextInfo: nil)
    }
    // macOS rappelle ici depuis un fil secondaire quand la pagination est finie : tout repasse sur le fil principal
    @objc private func rendered(_ op: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async {
            self.busy = false
            self.release()
            if self.closed { self.tmp.map { try? FileManager.default.removeItem(at: $0) }; return }
            if self.again { self.again = false; self.render(); return }
            self.show(success)
        }
    }
    private func release() { if !busy && !printing { keepAlive = nil } }
    private func show(_ success: Bool) {
        spinner.stopAnimation(nil)
        guard success, let u = tmp, let doc = PDFDocument(url: u) else { info.stringValue = T("Aperçu impossible"); return }
        document = doc
        pdfView.document = doc
        info.stringValue = doc.pageCount == 1 ? T("1 page") : T("{0} pages", doc.pageCount)
    }
    @objc private func changed() { render() }

    @objc private func doPrint() {
        guard let doc = document, !printing, !closed else { return }
        let i = printInfo
        i.scalingFactor = 1 // déjà appliquée dans l'aperçu
        guard let op = doc.printOperation(for: i, scalingMode: .pageScaleNone, autoRotate: false) else { return }
        op.showsPrintPanel = true
        op.jobTitle = title
        printing = true
        keepAlive = self
        op.runModal(for: panel, delegate: self, didRun: #selector(printed(_:success:contextInfo:)), contextInfo: nil)
    }
    @objc private func printed(_ op: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async {
            self.printing = false
            if success { self.closeIt() }
            self.release()
        }
    }

    @objc private func savePDF() {
        guard let doc = document else { return }
        let p = NSSavePanel()
        p.allowedContentTypes = [.pdf]
        p.nameFieldStringValue = String(title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").prefix(120)) + ".pdf"
        p.directoryURL = Paths.downloads
        p.beginSheetModal(for: panel) { r in
            guard r == .OK, let u = p.url else { return }
            if doc.write(to: u) { AppDelegate.shared.focused?.model.show(T("Enregistré : {0}", u.lastPathComponent), seconds: 2.4) }
        }
    }
    @objc private func closeIt() { close() }
    func close() {
        closed = true
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        if !busy { tmp.map { try? FileManager.default.removeItem(at: $0) } }   // sinon effacé à la fin de la préparation
        if Self.current === self { Self.current = nil }
    }
    func windowWillClose(_ notification: Notification) { close() }

    /// Pour l'auto-test.
    static var pageCount: Int? { current?.document?.pageCount }
    static func closeCurrent() { current?.close() }
    static func changeForTest() { current?.changed() }
}
