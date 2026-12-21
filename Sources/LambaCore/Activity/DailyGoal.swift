import Foundation

/// A daily number of completed focus sessions to aim for. Pure: derived from the activity log.
/// A goal of zero or less means "off".
public enum DailyGoal {
    /// What Settings offers besides "off".
    public static let choices = [2, 4, 6, 8, 10, 12]
    /// A session older than this when it is logged (it ran out while Lamba was closed) isn't celebrated.
    public static let freshness: TimeInterval = 60

    public struct Progress: Equatable, Sendable {
        public var completed: Int
        public var goal: Int

        public init(completed: Int, goal: Int) {
            self.completed = completed
            self.goal = goal
        }

        public var isMet: Bool { completed >= goal }
        /// For the progress bar (0...1).
        public var fraction: Double { min(1, Double(completed) / Double(max(1, goal))) }
    }

    /// Today's progress from a report that ends today; `nil` when the goal is off.
    public static func progress(report: ActivityReport, goal: Int) -> Progress? {
        guard goal > 0 else { return nil }
        return Progress(completed: report.days.last?.completedSessions ?? 0, goal: goal)
    }

    /// Consecutive days that met the goal, ending today, or yesterday while today is still unmet
    /// (the same rule as `ActivityReport.streakDays`). Past days are judged by the current goal.
    public static func streak(records: [ActivityRecord], goal: Int, today: Date = Date(), calendar: Calendar = .current) -> Int {
        guard goal > 0 else { return 0 }
        var counts: [Date: Int] = [:]
        for record in records where record.kind == .focus && record.value == ActivityRecord.completed {
            counts[calendar.startOfDay(for: record.end), default: 0] += 1
        }
        func met(_ day: Date) -> Bool { counts[day, default: 0] >= goal }
        func previous(_ day: Date) -> Date {
            calendar.startOfDay(for: calendar.date(byAdding: .day, value: -1, to: day)!)
        }
        var day = calendar.startOfDay(for: today)
        if !met(day) { day = previous(day) }
        var count = 0
        while met(day) {
            count += 1
            day = previous(day)
        }
        return count
    }

    /// Whether the session that just ended is the one that reached today's goal. The count grows by
    /// one per session, so this is true once a day.
    public static func justReached(completedToday: Int, goal: Int, sessionEnd: Date, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        goal > 0 && completedToday == goal
            && calendar.isDate(sessionEnd, inSameDayAs: now)
            && now.timeIntervalSince(sessionEnd) < freshness
    }
}
