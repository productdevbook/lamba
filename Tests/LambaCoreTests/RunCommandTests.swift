import XCTest
@testable import LambaCore

final class RunCommandTests: XCTestCase {
    func testParsesOptionsAndCommand() throws {
        XCTAssertEqual(try RunCommand.parse(["--", "make", "build"]), RunCommand(argv: ["make", "build"]))
        XCTAssertEqual(try RunCommand.parse(["--after", "30", "--vibrate", "--", "true"]),
                       RunCommand(after: 30, vibrate: true, argv: ["true"]))
    }

    func testEverythingAfterTheSeparatorBelongsToTheCommand() throws {
        let command = try RunCommand.parse(["--", "tool", "--vibrate", "--after", "x", "--", "a b; rm"])
        XCTAssertEqual(command.argv, ["tool", "--vibrate", "--after", "x", "--", "a b; rm"])
        XCTAssertFalse(command.vibrate)
        XCTAssertEqual(command.after, 0)
    }

    func testRejectsBadUsage() {
        for args in [[], ["make"], ["--"], ["--", ""], ["--loud", "--", "make"], ["--after", "--", "make"],
                     ["--after", "-1", "--", "make"], ["--after", "inf", "--", "make"], ["make", "--", "x"]] {
            XCTAssertThrowsError(try RunCommand.parse(args), "\(args)")
        }
    }

    func testThreshold() {
        XCTAssertNil(RunCommand.notification(status: 0, elapsed: 29.9, after: 30))
        XCTAssertEqual(RunCommand.notification(status: 0, elapsed: 30, after: 30), .init(color: .green, times: 3))
        XCTAssertEqual(RunCommand.notification(status: 2, elapsed: 0, after: 0), .init(color: .orange, times: 5))
    }

    func testWaitStatusMapping() {
        XCTAssertEqual(RunCommand.Termination(waitStatus: 0), .exited(0))
        XCTAssertEqual(RunCommand.Termination(waitStatus: 3 << 8), .exited(3))
        XCTAssertEqual(RunCommand.Termination(waitStatus: SIGKILL).exitStatus, 137)
        // A core dump sets one more bit.
        XCTAssertEqual(RunCommand.Termination(waitStatus: SIGSEGV | 0x80), .signaled(SIGSEGV))
    }

    func testInterrupts() {
        XCTAssertTrue(RunCommand.wasInterrupted(.signaled(SIGINT), receivedInterrupt: false))
        XCTAssertTrue(RunCommand.wasInterrupted(.exited(1), receivedInterrupt: true))
        XCTAssertFalse(RunCommand.wasInterrupted(.exited(0), receivedInterrupt: true))
        XCTAssertFalse(RunCommand.wasInterrupted(.signaled(SIGTERM), receivedInterrupt: false))
    }
}
