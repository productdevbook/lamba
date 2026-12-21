import XCTest
@testable import LambaCore

final class ReminderPolicyTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    func testNotDueEarly() {
        var policy = ReminderPolicy(interval: 60)
        XCTAssertFalse(policy.update(waitingSince: start, now: start))
        XCTAssertFalse(policy.update(waitingSince: start, now: at(59)))
    }

    func testDueEveryIntervalUpToTheLimit() {
        var policy = ReminderPolicy(interval: 60)
        let due = stride(from: 0.0, through: 600, by: 5).filter { policy.update(waitingSince: start, now: at($0)) }
        XCTAssertEqual(due, [60, 120, 180])
    }

    func testCountResetsWhenNothingWaits() {
        var policy = ReminderPolicy(interval: 60, limit: 1)
        XCTAssertTrue(policy.update(waitingSince: start, now: at(60)))
        XCTAssertFalse(policy.update(waitingSince: start, now: at(120)))
        XCTAssertFalse(policy.update(waitingSince: nil, now: at(130)))
        XCTAssertFalse(policy.update(waitingSince: at(140), now: at(150)))
        XCTAssertTrue(policy.update(waitingSince: at(140), now: at(200)))
    }

    func testDisabled() {
        var policy = ReminderPolicy(interval: 0)
        XCTAssertFalse(policy.update(waitingSince: start, now: at(3600)))
    }

    func testNoBurstAfterSleep() {
        var policy = ReminderPolicy(interval: 60)
        XCTAssertTrue(policy.update(waitingSince: start, now: at(3600)))
        XCTAssertFalse(policy.update(waitingSince: start, now: at(3605)))
        XCTAssertTrue(policy.update(waitingSince: start, now: at(3660)))
    }
}
