import XCTest
@testable import LambaCore

private struct Entry: ClipboardEntry, Equatable {
    let id: Int
    let key: String?
}

final class ClipboardListTests: XCTestCase {
    private func list(_ count: Int, limit: Int = 20, pinLimit: Int = 10) -> ClipboardList<Entry> {
        var list = ClipboardList<Entry>(limit: limit, pinLimit: pinLimit)
        for id in 0..<count { list.insert(Entry(id: id, key: "t\(id)")) }
        return list
    }

    private func ids(_ list: ClipboardList<Entry>) -> [Int] { list.items.map(\.id) }

    func testPinsSitOnTopAndDoNotCountTowardsTheLimit() {
        var list = list(3, limit: 3)
        list.pin(0)
        list.pin(1)
        for id in 3...6 { list.insert(Entry(id: id, key: "t\(id)")) }
        XCTAssertEqual(ids(list), [0, 1, 6, 5, 4])
    }

    func testClearKeepsPinsAndRemoveAllDoesNot() {
        var list = list(3)
        list.pin(1)
        list.clear()
        XCTAssertEqual(ids(list), [1])
        list.removeAll()
        XCTAssertEqual(ids(list), [])
    }

    func testSameTextCopiedAgainStaysPinned() {
        var list = list(3)
        list.pin(0)
        list.insert(Entry(id: 9, key: "t0"))
        XCTAssertEqual(ids(list), [9, 2, 1])
        XCTAssertTrue(list.isPinned(9))
    }

    func testCopyingFromTheHistory() {
        var list = list(4)
        list.pin(0)
        list.pin(1)
        list.moveToTop(0, as: Entry(id: 10, key: "t0"))
        XCTAssertEqual(ids(list), [10, 1, 3, 2])
        list.moveToTop(2, as: Entry(id: 12, key: "t2"))
        XCTAssertEqual(ids(list), [10, 1, 12, 3])
    }

    func testDuplicatesAreMergedButImagesAreNot() {
        var list = list(2)
        list.insert(Entry(id: 5, key: "t0"))
        XCTAssertEqual(ids(list), [5, 1])
        list.insert(Entry(id: 6, key: nil))
        list.insert(Entry(id: 7, key: nil))
        XCTAssertEqual(ids(list), [7, 6, 5, 1])
    }

    func testPinCap() {
        var list = list(12)
        for id in 0..<12 { list.pin(id) }
        XCTAssertEqual(list.pinned.map(\.id), Array(0..<10))
        XCTAssertFalse(list.canPin)
        XCTAssertEqual(list.recent.map(\.id), [11, 10])
    }

    func testUnpinAndRemove() {
        var list = list(3, limit: 2)
        list.pin(1)
        list.insert(Entry(id: 3, key: "t3"))
        XCTAssertEqual(ids(list), [1, 3, 2])
        list.unpin(1)
        XCTAssertEqual(ids(list), [1, 3])
        list.pin(3)
        list.remove(3)
        XCTAssertEqual(ids(list), [1])
    }
}
