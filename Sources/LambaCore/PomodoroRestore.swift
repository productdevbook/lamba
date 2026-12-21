import Foundation

/// A running Pomodoro as written to disk, to survive a quit, an update or a crash.
public struct SavedPomodoro: Codable, Equatable, Sendable {
    public var timer: PomodoroTimer
    public var savedAt: Date
    /// Name of the light mode from before the start.
    public var lightBefore: String?
    public var drivesLight: Bool

    public init(timer: PomodoroTimer, savedAt: Date, lightBefore: String?, drivesLight: Bool) {
        self.timer = timer
        self.savedAt = savedAt
        self.lightBefore = lightBefore
        self.drivesLight = drivesLight
    }
}

/// What to do at launch with a saved timer.
public enum PomodoroRestore: Equatable, Sendable {
    /// Carry on: same deadline, or still paused.
    case resume(PomodoroTimer)
    /// The phase ran out during a short gap: the next one, paused, and the focus to log, if any.
    case finishedWhileAway(PomodoroTimer, focus: DateInterval?)
    /// Too old: only the focus time known to have happened is left to log.
    case discard(partial: DateInterval?)

    public static let runningLimit: TimeInterval = 15 * 60
    public static let pausedLimit: TimeInterval = 12 * 60 * 60

    public static func decide(saved: PomodoroTimer, savedAt: Date, now: Date) -> PomodoroRestore {
        let limit = saved.isPaused ? pausedLimit : runningLimit
        guard now.timeIntervalSince(savedAt) <= limit else {
            let end = saved.pausedAt ?? min(savedAt, saved.deadline)
            let focused = saved.settings.duration(of: .work) - saved.remaining(at: savedAt)
            return .discard(partial: focus(of: saved, seconds: focused, endingAt: end))
        }
        guard !saved.isPaused, now >= saved.deadline else { return .resume(saved) }
        var next = saved
        next.endWhileAway()
        return .finishedWhileAway(next, focus: focus(of: saved, seconds: saved.settings.duration(of: .work), endingAt: saved.deadline))
    }

    private static func focus(of timer: PomodoroTimer, seconds: TimeInterval, endingAt end: Date) -> DateInterval? {
        guard timer.phase == .work, seconds > 0 else { return nil }
        return DateInterval(start: end.addingTimeInterval(-seconds), end: end)
    }
}
