import XCTest
@testable import LambaCore

final class PomodoroTimerTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private let settings = PomodoroSettings(workMinutes: 25, shortBreakMinutes: 5, longBreakMinutes: 15, sessionsBeforeLongBreak: 2)

    func testStartsInWorkPhase() {
        let timer = PomodoroTimer(settings: settings, startingAt: t0)
        XCTAssertEqual(timer.phase, .work)
        XCTAssertEqual(timer.remaining(at: t0), 25 * 60)
        XCTAssertEqual(timer.snapshot(at: t0.addingTimeInterval(61)).formattedRemaining, "23:59")
    }

    func testTickBeforeDeadlineDoesNothing() {
        var timer = PomodoroTimer(settings: settings, startingAt: t0)
        XCTAssertNil(timer.tick(at: t0.addingTimeInterval(25 * 60 - 1)))
        XCTAssertEqual(timer.phase, .work)
    }

    func testWorkThenShortBreakThenLongBreak() {
        var timer = PomodoroTimer(settings: settings, startingAt: t0)
        var now = t0.addingTimeInterval(25 * 60)
        XCTAssertEqual(timer.tick(at: now), .shortBreak)
        XCTAssertEqual(timer.completedWorkSessions, 1)

        now += 5 * 60
        XCTAssertEqual(timer.tick(at: now), .work)

        now += 25 * 60
        XCTAssertEqual(timer.tick(at: now), .longBreak)
        XCTAssertEqual(timer.completedWorkSessions, 2)
        XCTAssertEqual(timer.remaining(at: now), 15 * 60)
    }

    func testPauseFreezesRemainingTime() {
        var timer = PomodoroTimer(settings: settings, startingAt: t0)
        timer.pause(at: t0.addingTimeInterval(60))
        XCTAssertTrue(timer.isPaused)
        XCTAssertEqual(timer.remaining(at: t0.addingTimeInterval(3600)), 24 * 60)
        XCTAssertNil(timer.tick(at: t0.addingTimeInterval(3600)))

        let resumeAt = t0.addingTimeInterval(3600)
        timer.resume(at: resumeAt)
        XCTAssertFalse(timer.isPaused)
        XCTAssertEqual(timer.remaining(at: resumeAt), 24 * 60)
    }

    func testSkipAdvancesImmediately() {
        var timer = PomodoroTimer(settings: settings, startingAt: t0)
        XCTAssertEqual(timer.skip(at: t0), .shortBreak)
        XCTAssertEqual(timer.remaining(at: t0), 5 * 60)
    }

    func testSkipWhilePausedStaysPausedWithFullPhase() {
        var timer = PomodoroTimer(settings: settings, startingAt: t0)
        timer.pause(at: t0)
        timer.skip(at: t0)
        XCTAssertTrue(timer.isPaused)
        XCTAssertEqual(timer.remaining(at: t0.addingTimeInterval(999)), 5 * 60)
    }

    private func minutes(_ value: Double) -> Date { t0.addingTimeInterval(value * 60) }

    func testBreakWaitsWhenItDoesNotStartByItself() {
        var timer = PomodoroTimer(settings: PomodoroSettings(autoStartBreaks: false), startingAt: t0)
        XCTAssertEqual(timer.tick(at: minutes(25)), .shortBreak)
        XCTAssertTrue(timer.isWaiting && timer.isPaused)
        XCTAssertEqual(timer.snapshot(at: minutes(90)).isWaiting, true)
        XCTAssertEqual(timer.remaining(at: minutes(90)), 5 * 60)
        timer.resume(at: minutes(90))
        XCTAssertFalse(timer.isWaiting || timer.isPaused)
        XCTAssertNil(timer.snapshot(at: minutes(90)).isWaiting)
        XCTAssertEqual(timer.tick(at: minutes(95)), .work)
        XCTAssertFalse(timer.isPaused)
    }

    func testFocusWaitsWhenItDoesNotStartByItself() {
        var timer = PomodoroTimer(settings: PomodoroSettings(autoStartWork: false), startingAt: t0)
        XCTAssertEqual(timer.tick(at: minutes(25)), .shortBreak)
        XCTAssertFalse(timer.isPaused)
        XCTAssertEqual(timer.tick(at: minutes(30)), .work)
        XCTAssertTrue(timer.isWaiting)
    }

    func testSkipStartsAtOnce() {
        var timer = PomodoroTimer(settings: PomodoroSettings(autoStartBreaks: false, autoStartWork: false), startingAt: t0)
        XCTAssertEqual(timer.skip(at: t0), .shortBreak)
        XCTAssertFalse(timer.isPaused)
        XCTAssertEqual(timer.tick(at: minutes(5)), .work)
        XCTAssertTrue(timer.isWaiting)
        timer.skip(at: minutes(6))
        XCTAssertFalse(timer.isWaiting || timer.isPaused)
    }

    func testOldSettingsDecodeWithAutoStartOn() throws {
        let json = #"{"workMinutes":50,"shortBreakMinutes":10,"longBreakMinutes":20,"sessionsBeforeLongBreak":4}"#
        let decoded = try JSONDecoder().decode(PomodoroSettings.self, from: Data(json.utf8))
        XCTAssertTrue(decoded.autoStartBreaks && decoded.autoStartWork)
        XCTAssertEqual(decoded.workMinutes, 50)
    }

    func testOverridingKeepsEverythingElse() {
        let base = PomodoroSettings(workMinutes: 45, shortBreakMinutes: 10, longBreakMinutes: 30, sessionsBeforeLongBreak: 3, autoStartWork: false)
        XCTAssertEqual(base.overriding(work: nil, rest: nil), base)
        let work = base.overriding(work: 20, rest: nil)
        XCTAssertEqual(work, PomodoroSettings(workMinutes: 20, shortBreakMinutes: 10, longBreakMinutes: 30, sessionsBeforeLongBreak: 3, autoStartWork: false))
        XCTAssertEqual(base.overriding(work: nil, rest: 2).shortBreakMinutes, 2)
        XCTAssertEqual(base.overriding(work: .nan, rest: -1), base)
        XCTAssertEqual(base.overriding(work: 1e9, rest: nil).workMinutes, PomodoroSettings.minuteRange.upperBound)
    }

    func testTimerSurvivesCoding() throws {
        var timer = PomodoroTimer(settings: PomodoroSettings(autoStartBreaks: false), startingAt: t0)
        _ = timer.tick(at: minutes(25))
        let saved = SavedPomodoro(timer: timer, savedAt: minutes(26), lightBefore: "green", drivesLight: false)
        XCTAssertEqual(try JSONDecoder().decode(SavedPomodoro.self, from: JSONEncoder().encode(saved)), saved)
    }

    private func decide(_ timer: PomodoroTimer, savedAt: Double, now: Double) -> PomodoroRestore {
        PomodoroRestore.decide(saved: timer, savedAt: minutes(savedAt), now: minutes(now))
    }

    func testRecentRunningTimerCarriesOn() {
        let timer = PomodoroTimer(startingAt: t0)
        XCTAssertEqual(decide(timer, savedAt: 5, now: 20), .resume(timer))
    }

    func testPhaseThatEndedInAShortGapIsLoggedAtItsDeadline() {
        let timer = PomodoroTimer(startingAt: t0)
        guard case let .finishedWhileAway(next, focus) = decide(timer, savedAt: 20, now: 30) else { return XCTFail() }
        XCTAssertEqual(focus, DateInterval(start: t0, end: minutes(25)))
        XCTAssertEqual(next.phase, .shortBreak)
        XCTAssertTrue(next.isPaused)
        XCTAssertFalse(next.isWaiting)
        XCTAssertEqual(next.remaining(at: minutes(30)), 5 * 60)
    }

    func testBreakThatEndedInAShortGapLogsNothing() {
        var timer = PomodoroTimer(startingAt: t0)
        timer.skip(at: t0)
        guard case let .finishedWhileAway(next, focus) = decide(timer, savedAt: 4, now: 6) else { return XCTFail() }
        XCTAssertNil(focus)
        XCTAssertEqual(next.phase, .work)
        XCTAssertTrue(next.isPaused)
    }

    func testStaleRunningTimerIsDiscarded() {
        let timer = PomodoroTimer(startingAt: t0)
        XCTAssertEqual(decide(timer, savedAt: 10, now: 26), .discard(partial: DateInterval(start: t0, end: minutes(10))))
    }

    func testPausedTimerIsKeptForHalfADay() {
        var timer = PomodoroTimer(startingAt: t0)
        timer.pause(at: minutes(10))
        XCTAssertEqual(decide(timer, savedAt: 60, now: 60 + 12 * 60), .resume(timer))
        XCTAssertEqual(decide(timer, savedAt: 60, now: 61 + 12 * 60), .discard(partial: DateInterval(start: t0, end: minutes(10))))
    }
}
