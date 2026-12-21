import Foundation

/// Pauses a focus phase while you are away from the Mac (locked or asleep) and picks it up again
/// after a short absence. Breaks keep running.
public struct PomodoroAutoPause: Equatable, Sendable {
    /// After a longer absence the timer stays paused.
    public static let resumeLimit: TimeInterval = 15 * 60

    /// While the screen is locked, a wake is not a return.
    public var isScreenLocked = false
    private var leftAt: Date?
    private var didPause = false

    public init() {}

    public var isAway: Bool { leftAt != nil }

    /// Safe to call for every sign of the same absence (display sleep, lock, sleep), and again when
    /// a new focus phase opens during it: the first time counts.
    public mutating func left(_ timer: inout PomodoroTimer, at now: Date) {
        if leftAt == nil { leftAt = now }
        guard timer.phase == .work, !timer.isPaused else { return }
        timer.pause(at: now)
        didPause = true
    }

    public mutating func returned(_ timer: inout PomodoroTimer, at now: Date) {
        guard !isScreenLocked, let leftAt else { return }
        if didPause, now.timeIntervalSince(leftAt) <= Self.resumeLimit { timer.resume(at: now) }
        userActed()
    }

    /// A start, pause, resume, skip or stop by hand: the timer is yours again.
    public mutating func userActed() {
        leftAt = nil
        didPause = false
    }
}
