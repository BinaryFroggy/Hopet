import XCTest
@testable import Hopet

final class PetWindowClampTests: XCTestCase {
    private let visible = NSRect(x: 0, y: 80, width: 1440, height: 820)
    private let inset = PetWindow.horizontalEdgeInset

    func testRectInsideVisibleAreaIsUnchanged() {
        let rect = NSRect(x: 500, y: 300, width: 380, height: 200)
        XCTAssertEqual(PetWindow.clamp(rect, into: visible), rect)
    }

    func testRectPastEachEdgeIsPulledBackInside() {
        let size = NSSize(width: 380, height: 200)
        let left = PetWindow.clamp(NSRect(origin: NSPoint(x: -500, y: 300), size: size), into: visible)
        let right = PetWindow.clamp(NSRect(origin: NSPoint(x: 5000, y: 300), size: size), into: visible)
        let below = PetWindow.clamp(NSRect(origin: NSPoint(x: 500, y: -100), size: size), into: visible)
        let above = PetWindow.clamp(NSRect(origin: NSPoint(x: 500, y: 5000), size: size), into: visible)

        XCTAssertEqual(left.minX, visible.minX + inset)
        XCTAssertEqual(right.maxX, visible.maxX - inset)
        XCTAssertEqual(below.minY, visible.minY)
        XCTAssertEqual(above.maxY, visible.maxY)
    }

    func testTallWindowNearTopIsPushedDownToFit() {
        let rect = NSRect(x: 500, y: 700, width: 380, height: 500)
        XCTAssertEqual(PetWindow.clamp(rect, into: visible).maxY, visible.maxY)
    }

    func testWindowTallerThanScreenKeepsItsVerticalPosition() {
        let rect = NSRect(x: 500, y: 300, width: 380, height: 1000)
        XCTAssertEqual(PetWindow.clamp(rect, into: visible).minY, 300)
    }
}
