// Héon — AppleScript / Raccourcis (Resources/Heon.sdef) : désormais possible, l'app étant native.
import AppKit
import HeonCore

extension AppDelegate {
    func application(_ sender: NSApplication, delegateHandlesKey key: String) -> Bool {
        ["scriptActiveURL", "scriptActiveTitle", "scriptActiveSpace", "scriptSpaceNames", "scriptTabURLs", "scriptLoading",
         "scriptPlayerState", "scriptNowTitle", "scriptNowArtist", "scriptNowArtwork", "scriptNowSite"].contains(key)
    }
    @objc var scriptActiveURL: String { main.activeTab.flatMap { store.tab($0)?.url } ?? "" }
    @objc var scriptActiveTitle: String { main.activeTab.map { store.label($0) } ?? "" }
    @objc var scriptActiveSpace: String {
        get { main.space?.name ?? "" }
        set { if let s = store.state.spaces.first(where: { $0.name.lowercased() == newValue.lowercased() }) { main.switchSpace(s.id) } }
    }
    @objc var scriptSpaceNames: [String] { store.state.spaces.filter { !$0.isPrivate }.map(\.name) }
    @objc var scriptTabURLs: [String] { store.state.spaceTabIds(main.model.spaceId).compactMap { store.tab($0)?.url } }
    @objc var scriptLoading: Bool { main.activeWebView?.isLoading ?? false }
}

@objc(HeonOpenTabCommand)
final class HeonOpenTabCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        guard let input = directParameter as? String, let r = URLs.toUrl(input, engine: Store.shared.settings.searchEngine) else { return nil }
        let a = AppDelegate.shared!
        let name = (evaluatedArguments?["space"] as? String)?.lowercased()
        let sid = name.flatMap { n in Store.shared.state.spaces.first { $0.name.lowercased() == n }?.id } ?? a.main.model.spaceId
        a.openInSpace(r.url, spaceId: sid)
        return nil
    }
}

@objc(HeonJavaScriptCommand)
final class HeonJavaScriptCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        guard let code = directParameter as? String, let v = AppDelegate.shared.main.activeWebView else { return nil }
        suspendExecution()
        v.evaluateJavaScript(code) { r, e in
            let out: Any? = e.map { "Erreur : \($0.localizedDescription)" } ?? r.map { ($0 as? String) ?? "\($0)" }
            self.resumeExecution(withResult: out)
        }
        return nil
    }
}

@objc(HeonSimpleCommand)
final class HeonSimpleCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let a = AppDelegate.shared!
        switch commandDescription.commandName {
        case "reload tab": a.reload()
        case "go back": a.goBack()
        case "go forward": a.goForward()
        case "close tab": a.closeTab()
        case "new private window": a.newPrivateWindow()
        case "playpause": if let id = a.scriptMediaTab { Player.run(id, WebEngine.shared.runtime(id).playing ? "pause" : "play") }
        case "next track": if let id = a.scriptMediaTab { Player.run(id, "nexttrack") }
        case "previous track": if let id = a.scriptMediaTab { Player.run(id, "previoustrack") }
        case "next space": a.nextSpace()
        case "previous space": a.prevSpace()
        case "toggle mute":
            if let id = a.scriptMediaTab ?? a.main.activeTab { WebEngine.shared.setMuted(id, !WebEngine.shared.runtime(id).muted) }
        case "open assistant": NSApp.activate(); a.main.window?.makeKeyAndOrderFront(nil); a.askPage(nil)
        default: break
        }
        return nil
    }
}
