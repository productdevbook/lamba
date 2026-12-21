import Foundation

/// A light set for a while: until when, and what to go back to. The deadline is a wall-clock time,
/// so time spent asleep counts.
public struct LightHold<Original> {
    public private(set) var deadline: Date
    /// What was there before the first timed light; later ones only move the deadline.
    public let original: Original

    public init(seconds: TimeInterval, original: Original, now: Date) {
        deadline = now.addingTimeInterval(seconds)
        self.original = original
    }

    public mutating func restart(seconds: TimeInterval, now: Date) {
        deadline = now.addingTimeInterval(seconds)
    }

    public func isOver(at now: Date) -> Bool { now >= deadline }

    /// Whole seconds left, rounded up.
    public func secondsLeft(at now: Date) -> Int {
        max(0, Int(deadline.timeIntervalSince(now).rounded(.up)))
    }
}
