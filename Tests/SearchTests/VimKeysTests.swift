import XCTest
@testable import Search

final class VimKeysTests: XCTestCase {
    private func run(_ keys: [String]) -> VimResult {
        var parser = VimParser()
        var last = VimResult.unbound
        for key in keys { last = parser.feed(key) }
        return last
    }

    func testMotionsScrollByTheCount() {
        XCTAssertEqual(run(["j"]), .run(.scroll(dx: 0, dy: 1), count: nil))
        XCTAssertEqual(run(["5", "k"]), .run(.scroll(dx: 0, dy: -5), count: 5))
        XCTAssertEqual(run(["1", "2", "l"]), .run(.scroll(dx: 12, dy: 0), count: 12))
        XCTAssertEqual(run(["d"]), .run(.page(0.5), count: nil))
        XCTAssertEqual(run(["ctrl-b"]), .run(.page(-1), count: nil))
    }

    func testGIsAPrefixAndOnlyPendingUntilTheNextKey() {
        var parser = VimParser()
        XCTAssertEqual(parser.feed("g"), .pending)
        XCTAssertEqual(parser.pending, "g")
        XCTAssertEqual(parser.feed("g"), .run(.edge(.top), count: nil))
        XCTAssertEqual(parser.pending, "")
        XCTAssertEqual(run(["g", "T"]), .run(.step(-1), count: nil))
        XCTAssertEqual(run(["3", "g", "t"]), .run(.goToTab(3), count: 3))
        XCTAssertEqual(run(["g", "z"]), .unbound, "an unknown pair is nothing, and forgotten")
    }

    func testZeroIsACountOnlyAfterADigit() {
        XCTAssertEqual(run(["0"]), .run(.edge(.left), count: nil))
        XCTAssertEqual(run(["1", "0", "j"]), .run(.scroll(dx: 0, dy: 10), count: 10))
    }

    func testEscapeForgetsWhatWasTyped() {
        var parser = VimParser()
        _ = parser.feed("4")
        _ = parser.feed("g")
        XCTAssertEqual(parser.feed("esc"), .unbound)
        XCTAssertEqual(parser.pending, "")
        XCTAssertEqual(parser.feed("j"), .run(.scroll(dx: 0, dy: 1), count: nil))
    }

    func testAKeyNothingIsBoundToIsSwallowed() {
        XCTAssertEqual(run(["q"]), .unbound)
        XCTAssertEqual(run(["Z"]), .unbound)
    }

    func testBrowserKeys() {
        XCTAssertEqual(run(["H"]), .run(.back, count: nil))
        XCTAssertEqual(run(["2", "L"]), .run(.forward, count: 2))
        XCTAssertEqual(run(["K"]), .run(.step(1), count: nil))
        XCTAssertEqual(run(["3", "J"]), .run(.step(-3), count: 3))
        XCTAssertEqual(run(["y", "y"]), .run(.copyAddress, count: nil))
        XCTAssertEqual(run(["y", "w"]), .unbound)
        XCTAssertEqual(run(["F"]), .run(.hints(newTab: true), count: nil))
        XCTAssertEqual(run([":"]), .run(.prompt(":"), count: nil))
        XCTAssertEqual(run(["?"]), .run(.prompt("?"), count: nil))
    }

    func testACountNoOneMeantIsDropped() {
        XCTAssertEqual(run(["1", "2", "3", "4", "5"]), .unbound)
    }

    func testTheCommandLine() {
        XCTAssertEqual(VimLine.parse("q"), .closeTab)
        XCTAssertEqual(VimLine.parse("  open  example.com "), .open("example.com", newTab: false))
        XCTAssertEqual(VimLine.parse("t swift.org"), .open("swift.org", newTab: true))
        XCTAssertEqual(VimLine.parse("tabnew"), .newTab)
        XCTAssertEqual(VimLine.parse("o"), .openAddress)
        XCTAssertEqual(VimLine.parse("reload!"), .reload(fromOrigin: true))
        XCTAssertEqual(VimLine.parse("tab 3"), .goToTab(3))
        XCTAssertEqual(VimLine.parse("4"), .goToTab(4))
        XCTAssertEqual(VimLine.parse("wq"), .closeWindow)
        XCTAssertNil(VimLine.parse("frobnicate"))
        XCTAssertNil(VimLine.parse(""))
        XCTAssertNil(VimLine.parse("tab zero"))
    }
}
