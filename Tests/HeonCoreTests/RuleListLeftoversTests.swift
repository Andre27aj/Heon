import XCTest
@testable import HeonCore

final class RuleListLeftoversTests: XCTestCase {
    func testClean() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("heon-rl-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let old = Date(timeIntervalSinceNow: -3 * 86_400)
        let keep = ["ContentRuleList-heon-easylist", "ContentRuleList-heon-adguard-base", "ContentRuleList-com.apple.WebPrivacy.ResourceMonitorURLsRuleList", "ContentRuleList-abcde"]
        for n in keep + ["ContentRuleList03wqCT"] {
            let f = dir.appendingPathComponent(n); try Data("x".utf8).write(to: f)
            try fm.setAttributes([.modificationDate: old], ofItemAtPath: f.path)
        }
        try Data("x".utf8).write(to: dir.appendingPathComponent("ContentRuleListAbCd12"))   // compilation en cours
        XCTAssertEqual(RuleListLeftovers.clean(dir), 1)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: dir.path)), Set(keep + ["ContentRuleListAbCd12"]))
    }
}
