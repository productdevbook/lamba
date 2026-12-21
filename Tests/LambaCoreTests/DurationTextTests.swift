import XCTest
@testable import LambaCore

final class DurationTextTests: XCTestCase {
    func testUnits() {
        XCTAssertEqual(DurationText.parse("90s"), 90)
        XCTAssertEqual(DurationText.parse("25m"), 1500)
        XCTAssertEqual(DurationText.parse("2h"), 7200)
        XCTAssertEqual(DurationText.parse("25"), 1500)
        XCTAssertEqual(DurationText.parse("1.5h"), 5400)
    }

    func testLimits() {
        XCTAssertEqual(DurationText.parse("1s"), 1)
        XCTAssertEqual(DurationText.parse("24h"), 86_400)
        XCTAssertEqual(DurationText.parse("1440"), 86_400)
        for text in ["0", "0s", "0.5s", "86401s", "25h", "1441"] {
            XCTAssertNil(DurationText.parse(text), text)
        }
    }

    func testGarbage() {
        for text in ["", "m", "h2", "-5m", "+5m", "5d", "5 m", "1h30m", "1.2.3", "inf", "nan", "1e3", "0x10", "25M"] {
            XCTAssertNil(DurationText.parse(text), text)
        }
    }

    func testClock() {
        XCTAssertEqual(DurationText.clock(59), "00:59")
        XCTAssertEqual(DurationText.clock(1500), "25:00")
        XCTAssertEqual(DurationText.clock(7265), "2:01:05")
    }

    func testHoldKeepsTheOriginalWhenRestarted() {
        let now = Date(timeIntervalSince1970: 1000)
        var hold = LightHold(seconds: 60, original: "system", now: now)
        XCTAssertEqual(hold.secondsLeft(at: now.addingTimeInterval(0.5)), 60)
        XCTAssertFalse(hold.isOver(at: now.addingTimeInterval(59)))
        hold.restart(seconds: 120, now: now.addingTimeInterval(30))
        XCTAssertEqual(hold.original, "system")
        XCTAssertFalse(hold.isOver(at: now.addingTimeInterval(149)))
        // Time asleep counts: the clock alone decides.
        XCTAssertTrue(hold.isOver(at: now.addingTimeInterval(3600)))
        XCTAssertEqual(hold.secondsLeft(at: now.addingTimeInterval(3600)), 0)
    }

    func testTimedRequestsAndStatus() throws {
        let request = AppRequest.setTimed(state: .orange, seconds: 1500)
        XCTAssertEqual(try Wire.decode(AppRequest.self, from: Wire.encode(request)), request)
        XCTAssertFalse(request.isAllowedFromRemote)

        let old = try Wire.decode(AppStatus.self, from: Data(#"{"light":"green"}"#.utf8))
        XCTAssertNil(old.lightSecondsLeft)
        XCTAssertEqual(old.summary, "light: green\npomodoro: off")
        let timed = AppStatus(light: "orange", pomodoro: nil, lightSecondsLeft: 65)
        XCTAssertEqual(timed.summary, "light: orange (01:05 left)\npomodoro: off")
    }
}
