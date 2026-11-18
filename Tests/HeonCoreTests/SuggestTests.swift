import XCTest
@testable import HeonCore

final class SuggestTests: XCTestCase {
    func testParse() {
        let d = #"["meteo",["meteo","météo paris","meteo lyon","meteo nice","meteo 15 jours"]]"#.data(using: .utf8)!
        XCTAssertEqual(Suggest.parse(d, query: "meteo"), ["météo paris", "meteo lyon", "meteo nice", "meteo 15 jours"])
        XCTAssertEqual(Suggest.parse("{}".data(using: .utf8)!, query: "x"), [])
    }
    func testURL() {
        XCTAssertEqual(Suggest.url(engine: "google", query: "a&b c")?.absoluteString, "https://suggestqueries.google.com/complete/search?client=firefox&hl=fr&q=a%26b%20c")
        XCTAssertNil(Suggest.url(engine: "chatgpt", query: "x"))
        XCTAssertNil(Suggest.url(engine: "google", query: "  "))
    }
}
