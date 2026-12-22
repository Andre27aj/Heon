import XCTest
@testable import HeonCore

final class PopupGuardTests: XCTestCase {
    func b(_ t: String, top: String = "site-video.example", frame: String = "", main: Bool = true, video: Bool = false) -> Bool {
        PopupGuard.shouldBlock(target: t, openerTop: top, frameHost: frame, frameIsMain: main, pressOnVideo: video)
    }
    func testAds() {
        XCTAssertTrue(b("https://www.popads.net/x?id=1"))
        XCTAssertTrue(b("https://casino-promo.example/land", video: true))           // clic sur le lecteur
        XCTAssertTrue(b("https://pub.example/", frame: "lecteur-video.example", main: false))   // iframe du lecteur → 3e site
        XCTAssertTrue(b("about:blank", frame: "lecteur-video.example", main: false))
        XCTAssertTrue(b("", video: true))
    }
    func testAllowed() {
        XCTAssertFalse(b("https://site-video.example/anime/x"))   // même site
        XCTAssertFalse(b("https://v2.site-video.example/x", video: true))
        XCTAssertFalse(b("https://www.youtube.com/watch?v=1", top: "blog.fr", frame: "youtube.com", main: false, video: true)) // « Regarder sur YouTube »
        XCTAssertFalse(b("https://accounts.google.com/o/oauth2/auth?x", top: "notion.so"))
        XCTAssertFalse(b("https://accounts.google.com/x", frame: "pub.example", main: false, video: true))
        XCTAssertFalse(b("https://lemonde.fr/article", top: "reddit.com"))           // lien ordinaire vers un autre site
        XCTAssertFalse(b("about:blank", top: "docs.google.com"))
    }
    func testSite() {
        XCTAssertEqual(PopupGuard.site("www.bbc.co.uk"), "bbc.co.uk")
        XCTAssertEqual(PopupGuard.site("a.b.site-video.example"), "site-video.example")
    }
}
