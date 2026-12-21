import XCTest
@testable import LambaCore

final class DailyGoalTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// Noon on some day, UTC.
    private let now = Date(timeIntervalSince1970: 20_000 * 86_400 + 43_200)
    private var midnight: Date { calendar.startOfDay(for: now) }

    private func session(endingAt end: Date, completed: Bool = true) -> ActivityRecord {
        ActivityRecord(kind: .focus, start: end.addingTimeInterval(-1500), end: end,
                       value: completed ? ActivityRecord.completed : ActivityRecord.partial)
    }

    private func sessions(_ count: Int, daysAgo: Int) -> [ActivityRecord] {
        (0..<count).map { session(endingAt: now.addingTimeInterval(Double(-daysAgo) * 86_400 - Double($0) * 1800)) }
    }

    private func progress(_ records: [ActivityRecord], goal: Int) -> DailyGoal.Progress? {
        DailyGoal.progress(report: ActivityReport(records: records, dayCount: 1, now: now, calendar: calendar), goal: goal)
    }

    private func streak(_ records: [ActivityRecord], goal: Int) -> Int {
        DailyGoal.streak(records: records, goal: goal, today: now, calendar: calendar)
    }

    func testPartialSessionsAreNotCounted() {
        let records = sessions(1, daysAgo: 0) + [session(endingAt: now, completed: false)]
        XCTAssertEqual(progress(records, goal: 2), DailyGoal.Progress(completed: 1, goal: 2))
        XCTAssertEqual(streak(records, goal: 2), 0)
    }

    func testMidnightSeparatesDays() {
        let records = [session(endingAt: midnight.addingTimeInterval(-1)), session(endingAt: midnight.addingTimeInterval(1))]
        XCTAssertEqual(progress(records, goal: 2)?.completed, 1)
        XCTAssertEqual(streak(records, goal: 1), 2)
        XCTAssertEqual(streak(records, goal: 2), 0)
    }

    func testStreakCountsDaysThatMetTheGoal() {
        let records = sessions(2, daysAgo: 0) + sessions(3, daysAgo: 1) + sessions(1, daysAgo: 2) + sessions(2, daysAgo: 3)
        XCTAssertEqual(streak(records, goal: 2), 2)
        XCTAssertEqual(streak(records, goal: 1), 4)
    }

    func testUnmetTodayDoesNotBreakTheStreak() {
        let records = sessions(1, daysAgo: 0) + sessions(2, daysAgo: 1) + sessions(2, daysAgo: 2)
        XCTAssertEqual(streak(records, goal: 2), 2)
    }

    func testOff() {
        XCTAssertNil(progress(sessions(3, daysAgo: 0), goal: 0))
        XCTAssertEqual(streak(sessions(3, daysAgo: 0), goal: 0), 0)
        XCTAssertFalse(DailyGoal.justReached(completedToday: 0, goal: 0, sessionEnd: now, now: now, calendar: calendar))
    }

    func testProgressBarStopsAtFull() {
        XCTAssertEqual(progress(sessions(3, daysAgo: 0), goal: 2)?.fraction, 1)
        XCTAssertEqual(progress(sessions(1, daysAgo: 0), goal: 2)?.fraction, 0.5)
    }

    func testReachedExactlyOnce() {
        let reached = (1...5).filter {
            DailyGoal.justReached(completedToday: $0, goal: 3, sessionEnd: now, now: now, calendar: calendar)
        }
        XCTAssertEqual(reached, [3])
    }

    func testOldSessionsAreNotCelebrated() {
        func reached(_ end: Date, now: Date) -> Bool {
            DailyGoal.justReached(completedToday: 2, goal: 2, sessionEnd: end, now: now, calendar: calendar)
        }
        XCTAssertFalse(reached(now.addingTimeInterval(-3600), now: now))
        XCTAssertFalse(reached(midnight.addingTimeInterval(-5), now: midnight.addingTimeInterval(5)))
    }
}
