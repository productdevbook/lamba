import XCTest
@testable import LambaCore

final class ShelfListTests: XCTestCase {
    private func url(_ path: String) -> URL { URL(fileURLWithPath: path) }

    private func paths(_ new: [String], to items: [String] = [], limit: Int = ShelfList.limit) -> [String] {
        ShelfList.adding(new.map(url), to: items.map(url), limit: limit).map(\.path)
    }

    func testAddsInOrderAfterWhatIsThere() {
        XCTAssertEqual(paths(["/a/c", "/a/b"], to: ["/a/a"]), ["/a/a", "/a/c", "/a/b"])
    }

    func testDuplicatesKeepTheirPlace() {
        XCTAssertEqual(paths(["/a/x/../a", "/a/b", "/a/b"], to: ["/a/a", "/a/c"]), ["/a/a", "/a/c", "/a/b"])
    }

    func testKeepsTheNewest() {
        let files = (1...25).map { "/a/\($0)" }
        XCTAssertEqual(paths(files), Array(files.suffix(20)))
        XCTAssertEqual(paths(["/a/c"], to: ["/a/a", "/a/b"], limit: 2), ["/a/b", "/a/c"])
    }

    func testRelativePathsBecomeAbsoluteAndOtherURLsAreSkipped() throws {
        let added = ShelfList.adding([URL(fileURLWithPath: "notes.txt"), try XCTUnwrap(URL(string: "https://example.com/a"))], to: [])
        XCTAssertEqual(added.map(\.path), [FileManager.default.currentDirectoryPath + "/notes.txt"])
    }

    func testShelfRequestRoundTripsAndStaysLocal() throws {
        let request = AppRequest.shelf(paths: ["/tmp/a b.png", "/tmp/ç.mov"])
        XCTAssertEqual(try Wire.decode(AppRequest.self, from: Wire.encode(request)), request)
        XCTAssertFalse(request.isAllowedFromRemote)
    }
}
