import XCTest
@testable import LambaCore

final class InputVolumeTests: XCTestCase {
    func testParsesTheScriptOutput() {
        XCTAssertEqual(InputVolume.parse("75\n"), 75)
        XCTAssertEqual(InputVolume.parse("0\n"), 0)
        XCTAssertNil(InputVolume.parse("missing value\n"))
        XCTAssertNil(InputVolume.parse(""))
    }

    func testRestoredLevel() {
        XCTAssertEqual(InputVolume.restored(saved: 40), 40)
        XCTAssertEqual(InputVolume.restored(saved: 0), 75)
        XCTAssertEqual(InputVolume.restored(saved: 250), 100)
    }
}
