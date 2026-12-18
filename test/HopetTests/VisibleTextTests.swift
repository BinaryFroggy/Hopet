import XCTest
@testable import Hopet

final class VisibleTextTests: XCTestCase {
    func testNewlineGetsMarkerAndKeepsLineBreak() {
        XCTAssertEqual(VisibleText.escape("echo ok\ncurl x"), "echo ok⏎\ncurl x")
    }

    func testTabBecomesVisibleArrow() {
        XCTAssertEqual(VisibleText.escape("a\tb"), "a⇥b")
    }

    func testInvisibleFormatCharactersBecomeCodeTokens() {
        XCTAssertEqual(VisibleText.escape("rm \u{202E}fdp.sh"), "rm \\u{202E}fdp.sh")
        XCTAssertEqual(VisibleText.escape("a\u{2066}b\u{2069}"), "a\\u{2066}b\\u{2069}")
        XCTAssertEqual(VisibleText.escape("cu\u{200B}rl\u{FEFF}"), "cu\\u{200B}rl\\u{FEFF}")
        XCTAssertEqual(VisibleText.escape("x\u{200D}y"), "x\\u{200D}y")
    }

    func testCarriageReturnAndTerminalEscapesBecomeCodeTokens() {
        XCTAssertEqual(VisibleText.escape("ok\rrm -rf ~"), "ok\\u{000D}rm -rf ~")
        XCTAssertEqual(VisibleText.escape("\u{1B}[2Kls"), "\\u{001B}[2Kls")
    }

    func testPreviewCutsWithExplicitMarker() {
        XCTAssertEqual(VisibleText.preview("abcdef", limit: 4), "abcd… (+2 chars)")
    }

    func testPreviewUnderLimitIsEscapedAndUnmarked() {
        XCTAssertEqual(VisibleText.preview("a\tb", limit: 10), "a⇥b")
    }
}
