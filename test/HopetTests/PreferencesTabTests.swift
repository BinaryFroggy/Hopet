import XCTest
@testable import Hopet

final class PreferencesTabTests: XCTestCase {
    func testPreferencesShowsOnlyTabsWithWorkingControls() {
        XCTAssertEqual(
            PreferencesTab.allCases.map(\.label),
            ["Overview", "Themes", "Appearance", "Hooks", "Behavior", "About"]
        )
    }
}
