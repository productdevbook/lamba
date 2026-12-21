import Foundation

/// When to repeat a signal for something that is still waiting for the user: every `interval`,
/// at most `limit` times, counting afresh once nothing waits.
public struct ReminderPolicy: Sendable {
    /// Zero or less turns reminders off.
    public var interval: TimeInterval
    public var limit: Int
    private var sent = 0
    private var lastSent: Date?

    public init(interval: TimeInterval = 0, limit: Int = 3) {
        self.interval = interval
        self.limit = limit
    }

    /// Whether a reminder is due now. `waitingSince` is `nil` when nothing waits. A long gap (the
    /// Mac slept) gives one reminder, not one for every interval missed.
    public mutating func update(waitingSince: Date?, now: Date) -> Bool {
        guard let waitingSince, interval > 0 else {
            sent = 0
            lastSent = nil
            return false
        }
        guard sent < limit, now.timeIntervalSince(lastSent ?? waitingSince) >= interval else { return false }
        sent += 1
        lastSent = now
        return true
    }
}
