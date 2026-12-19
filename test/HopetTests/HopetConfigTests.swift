import XCTest
@testable import Hopet

final class HopetConfigTests: XCTestCase {
    func testConfigWrittenBeforePetPositionStillDecodes() throws {
        let json = """
        {"version":1,"appearance":"dark","activeThemeId":"custom.theme","listeners":{"claudeCode":false}}
        """
        let config = try JSONDecoder().decode(HopetConfig.self, from: Data(json.utf8))
        XCTAssertEqual(config.activeThemeId, "custom.theme")
        XCTAssertEqual(config.appearance, .dark)
        XCTAssertNil(config.petPosition)
    }

    func testPetPositionRoundTrips() throws {
        let config = HopetConfig(petPosition: CGPoint(x: 120, y: 340))
        let decoded = try JSONDecoder().decode(HopetConfig.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(decoded.petPosition, CGPoint(x: 120, y: 340))
    }
}
