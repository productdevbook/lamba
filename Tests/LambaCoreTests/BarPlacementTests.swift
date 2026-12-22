import CoreGraphics
@testable import LambaCore
import XCTest

final class BarPlacementTests: XCTestCase {
    private let area = CGRect(x: 0, y: 70, width: 1512, height: 879)
    private let size = CGSize(width: 500, height: 56)

    func testStandardIsBottomCenter() {
        XCTAssertEqual(BarPlacement.standard.origin(for: size, in: area), CGPoint(x: 506, y: 78))
    }

    func testRoundTrip() {
        let origin = CGPoint(x: 123, y: 456)
        let back = BarPlacement(origin: origin, size: size, in: area, display: "A").origin(for: size, in: area)
        XCTAssertEqual(back.x, origin.x, accuracy: 0.001)
        XCTAssertEqual(back.y, origin.y, accuracy: 0.001)
    }

    func testGrowsAwayFromItsEdge() {
        let right = BarPlacement(x: 1, y: 1)
        for width in [300.0, 700] {
            let size = CGSize(width: width, height: 56)
            let origin = right.origin(for: size, in: area)
            XCTAssertEqual(origin.x + width, area.maxX - 8, accuracy: 0.001)
            XCTAssertEqual(origin.y + 56, area.maxY - 8, accuracy: 0.001)
        }
    }

    func testOutsideCountsAsTheEdge() {
        let placement = BarPlacement(origin: CGPoint(x: -300, y: 5000), size: size, in: area, display: nil)
        XCTAssertEqual(placement, BarPlacement(x: 0, y: 1))
    }

    func testSnapsToEdgesAndCenterOnly() {
        func snapped(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            BarPlacement(origin: CGPoint(x: x, y: y), size: size, in: area, display: nil).snapped(for: size, in: area).origin(for: size, in: area)
        }
        XCTAssertEqual(snapped(15, 85), CGPoint(x: 8, y: 78))
        XCTAssertEqual(snapped(515, 300).x, 506, accuracy: 0.001)
        XCTAssertEqual(snapped(300, 300).x, 300, accuracy: 0.001)
        XCTAssertEqual(snapped(300, 300).y, 300, accuracy: 0.001)
    }

    func testTooWideIsCentered() {
        let origin = BarPlacement(x: 1, y: 0).origin(for: CGSize(width: 1600, height: 56), in: area)
        XCTAssertEqual(origin.x, 756 - 800)
    }

    func testPopoverOpensAboveOrBelow() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let popover = CGSize(width: 300, height: 400)
        let low = PopoverPlacement.origin(for: popover, anchor: CGRect(x: 700, y: 80, width: 40, height: 40), in: screen)
        XCTAssertEqual(low, CGPoint(x: 570, y: 128))
        let high = PopoverPlacement.origin(for: popover, anchor: CGRect(x: 1460, y: 880, width: 40, height: 40), in: screen)
        XCTAssertEqual(high, CGPoint(x: 1204, y: 472))
    }
}
