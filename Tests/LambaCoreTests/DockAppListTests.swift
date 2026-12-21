import XCTest
@testable import LambaCore

final class DockAppListTests: XCTestCase {
    func testUniqueKeepsFirstOccurrenceInOrder() {
        XCTAssertEqual(DockAppList.unique(["b", "a", "b", "c", "a"]), ["b", "a", "c"])
    }

    func testMoveKeepsFixedAppInPlace() {
        let apps = ["finder", "a", "b"]
        XCTAssertEqual(DockAppList.moving("a", by: 1, in: apps, fixed: "finder"), ["finder", "b", "a"])
        XCTAssertEqual(DockAppList.moving("a", by: -1, in: apps, fixed: "finder"), apps)
        XCTAssertEqual(DockAppList.moving("finder", by: 1, in: apps, fixed: "finder"), apps)
        XCTAssertEqual(DockAppList.moving("b", by: 1, in: apps, fixed: "finder"), apps)
        XCTAssertEqual(DockAppList.moving("b", by: -1, in: ["a", "b"], fixed: "finder"), ["b", "a"])
    }

    func testGlobalPinsReplaceASharedList() {
        let work = DockContext(name: "W", color: .blue, appPaths: ["a", "old"])
        let personal = DockContext(name: "P", color: .pink, appPaths: ["a", "old"])
        XCTAssertEqual(DockAppList.adopting(["a", "b"], into: [work, personal]).map(\.appPaths), [["a", "b"], ["a", "b"]])
        XCTAssertTrue(DockAppList.adopting(["a", "old"], into: [work, personal]).isEmpty)
    }

    func testGlobalPinsJoinDifferingListsWithoutDroppingApps() {
        let work = DockContext(name: "W", color: .blue, appPaths: ["a", "w"])
        let personal = DockContext(name: "P", color: .pink, appPaths: ["b"])
        XCTAssertEqual(DockAppList.adopting(["a", "b"], into: [work, personal]).map(\.appPaths), [["a", "b", "w"], ["a", "b"]])
    }

    func testDockEditsStayEverywhereWhileContextsShareOneList() {
        let work = DockContext(name: "W", color: .blue, appPaths: ["a"])
        var personal = DockContext(name: "P", color: .pink, appPaths: ["a"])
        func edit(everywhere: Bool) -> [[String]] {
            DockAppList.editing([work, personal], active: work.id, everywhereIfShared: everywhere) { $0 + ["b"] }.map(\.appPaths)
        }
        XCTAssertEqual(edit(everywhere: true), [["a", "b"], ["a", "b"]])
        XCTAssertEqual(edit(everywhere: false), [["a", "b"]])
        personal.appPaths = ["c"]
        XCTAssertEqual(edit(everywhere: true), [["a", "b"]])
    }

    func testWindowFilterSkipsOnlyTheHiddenPlaceholder() {
        func counts(x: Double = 0, width: Double = 500, height: Double = 500, onScreen: Bool = false, layer: Int = 0, alpha: Double = 1) -> Bool {
            WindowFilter.isAppWindow(layer: layer, alpha: alpha, x: x, width: width, height: height, isOnScreen: onScreen)
        }
        XCTAssertFalse(counts())
        XCTAssertTrue(counts(onScreen: true))
        XCTAssertTrue(counts(x: 40)) // minimized or on another Space
        XCTAssertTrue(counts(width: 900))
        XCTAssertFalse(counts(width: 60, onScreen: true))
        XCTAssertFalse(counts(onScreen: true, layer: 25))
        XCTAssertFalse(counts(onScreen: true, alpha: 0))
    }
}
