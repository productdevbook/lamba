import XCTest
@testable import LambaCore

final class OrphanProcessTests: XCTestCase {
    private let command = "/usr/bin/ssh -N -R /tmp/lamba-u.sock:/Users/u/Library/Application Support/Lamba/lamba.sock host"

    func testMatchesOnlyTheSameCommandAdoptedByLaunchd() {
        XCTAssertTrue(OrphanProcess.matches("    1 \(command)\n", command: command))
        XCTAssertFalse(OrphanProcess.matches("  512 \(command)\n", command: command))
        XCTAssertFalse(OrphanProcess.matches("    1 \(command)2\n", command: command))
        XCTAssertFalse(OrphanProcess.matches("    1 /usr/bin/ssh host\n", command: command))
        XCTAssertFalse(OrphanProcess.matches("", command: command))
    }
}
