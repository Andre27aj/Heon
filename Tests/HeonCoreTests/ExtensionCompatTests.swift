import XCTest
@testable import HeonCore

final class ExtensionCompatTests: XCTestCase {
    func testClaudeLike() {
        let m: [String: Any] = ["permissions": ["sidePanel", "storage", "debugger", "tabs", "offscreen"], "action": ["default_title": "Claude"]]
        XCTAssertEqual(ExtensionCompat.missing(m), ["panneau latéral", "débogueur (pilotage des pages)", "documents hors écran"])
        XCTAssertTrue(ExtensionCompat.sidePanelOnly(m))
    }
    func testOrdinary() {
        let m: [String: Any] = ["permissions": ["storage", "tabs", "activeTab"], "action": ["default_popup": "popup.html"]]
        XCTAssertTrue(ExtensionCompat.missing(m).isEmpty)
        XCTAssertFalse(ExtensionCompat.sidePanelOnly(m))
        var withPanel = m; withPanel["permissions"] = ["sidePanel"]
        XCTAssertFalse(ExtensionCompat.sidePanelOnly(withPanel))   // a aussi une fenêtre surgissante
    }
}
