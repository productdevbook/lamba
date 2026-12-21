import XCTest
@testable import LambaCore

final class PomodoroAutoPauseTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private var autoPause = PomodoroAutoPause()

    private func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }
    private func timer() -> PomodoroTimer { PomodoroTimer(startingAt: t0) }

    func testShortAbsenceResumesWithTheSameTimeLeft() {
        var timer = timer()
        autoPause.left(&timer, at: at(5))
        XCTAssertTrue(timer.isPaused)
        XCTAssertNil(timer.tick(at: at(19)))
        autoPause.returned(&timer, at: at(19))
        XCTAssertFalse(timer.isPaused)
        XCTAssertEqual(timer.remaining(at: at(19)), 20 * 60)
    }

    func testLongAbsenceStaysPaused() {
        var timer = timer()
        autoPause.left(&timer, at: at(5))
        autoPause.returned(&timer, at: at(21))
        XCTAssertTrue(timer.isPaused)
        XCTAssertEqual(timer.remaining(at: at(600)), 20 * 60)
        XCTAssertEqual(timer.pausedAt, at(5))
    }

    func testRepeatedSignsKeepTheFirstTime() {
        var timer = timer()
        autoPause.left(&timer, at: at(5))
        autoPause.left(&timer, at: at(15))
        autoPause.left(&timer, at: at(20))
        autoPause.returned(&timer, at: at(22))
        XCTAssertTrue(timer.isPaused)
    }

    func testBreaksKeepRunning() {
        var timer = timer()
        timer.skip(at: t0)
        autoPause.left(&timer, at: at(1))
        XCTAssertFalse(timer.isPaused)
    }

    func testFocusThatOpensDuringAnAbsenceIsPaused() {
        var timer = timer()
        timer.skip(at: t0)
        autoPause.left(&timer, at: at(1))
        XCTAssertEqual(timer.tick(at: at(5)), .work)
        autoPause.left(&timer, at: at(5))
        XCTAssertTrue(timer.isPaused)
        autoPause.returned(&timer, at: at(60))
        XCTAssertTrue(timer.isPaused)
    }

    func testPausedByHandStaysPaused() {
        var timer = timer()
        timer.pause(at: at(1))
        autoPause.left(&timer, at: at(2))
        autoPause.returned(&timer, at: at(3))
        XCTAssertTrue(timer.isPaused)
    }

    func testActingByHandTakesTheTimerBack() {
        var timer = timer()
        autoPause.left(&timer, at: at(1))
        autoPause.userActed()
        autoPause.returned(&timer, at: at(2))
        XCTAssertTrue(timer.isPaused)
    }

    func testWakingToALockedScreenIsNotAReturn() {
        var timer = timer()
        autoPause.isScreenLocked = true
        autoPause.left(&timer, at: at(1))
        autoPause.returned(&timer, at: at(2))
        XCTAssertTrue(timer.isPaused)
        autoPause.isScreenLocked = false
        autoPause.returned(&timer, at: at(3))
        XCTAssertFalse(timer.isPaused)
    }
}
