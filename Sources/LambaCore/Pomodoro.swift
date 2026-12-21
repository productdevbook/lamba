import Foundation

public struct PomodoroSettings: Codable, Equatable, Sendable {
    public var workMinutes: Double
    public var shortBreakMinutes: Double
    public var longBreakMinutes: Double
    public var sessionsBeforeLongBreak: Int
    /// Off: a break that follows a focus block waits for you to start it.
    public var autoStartBreaks: Bool
    /// Off: a focus block that follows a break waits for you to start it.
    public var autoStartWork: Bool

    /// Allowed length of a phase, in minutes.
    public static let minuteRange: ClosedRange<Double> = 0.1...1440

    /// Values the timer can run with: decoding skips `init`, and requests may carry anything.
    var sanitized: PomodoroSettings {
        let defaults = PomodoroSettings()
        func clamp(_ minutes: Double, _ fallback: Double) -> Double {
            guard minutes.isFinite else { return fallback }
            return min(max(minutes, Self.minuteRange.lowerBound), Self.minuteRange.upperBound)
        }
        return PomodoroSettings(
            workMinutes: clamp(workMinutes, defaults.workMinutes),
            shortBreakMinutes: clamp(shortBreakMinutes, defaults.shortBreakMinutes),
            longBreakMinutes: clamp(longBreakMinutes, defaults.longBreakMinutes),
            sessionsBeforeLongBreak: sessionsBeforeLongBreak, // clamped by init
            autoStartBreaks: autoStartBreaks,
            autoStartWork: autoStartWork
        )
    }

    /// These settings with the given lengths. Missing, non-finite and non-positive values are
    /// ignored; the others are clamped to `minuteRange`.
    public func overriding(work: Double?, rest: Double?) -> PomodoroSettings {
        func pick(_ minutes: Double?, _ current: Double) -> Double {
            guard let minutes, minutes.isFinite, minutes > 0 else { return current }
            return min(max(minutes, Self.minuteRange.lowerBound), Self.minuteRange.upperBound)
        }
        var settings = self
        settings.workMinutes = pick(work, workMinutes)
        settings.shortBreakMinutes = pick(rest, shortBreakMinutes)
        return settings
    }

    public init(
        workMinutes: Double = 25,
        shortBreakMinutes: Double = 5,
        longBreakMinutes: Double = 15,
        sessionsBeforeLongBreak: Int = 4,
        autoStartBreaks: Bool = true,
        autoStartWork: Bool = true
    ) {
        self.workMinutes = workMinutes
        self.shortBreakMinutes = shortBreakMinutes
        self.longBreakMinutes = longBreakMinutes
        self.sessionsBeforeLongBreak = max(1, sessionsBeforeLongBreak)
        self.autoStartBreaks = autoStartBreaks
        self.autoStartWork = autoStartWork
    }

    /// Older clients don't send the auto-start fields.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            workMinutes: try values.decode(Double.self, forKey: .workMinutes),
            shortBreakMinutes: try values.decode(Double.self, forKey: .shortBreakMinutes),
            longBreakMinutes: try values.decode(Double.self, forKey: .longBreakMinutes),
            sessionsBeforeLongBreak: try values.decode(Int.self, forKey: .sessionsBeforeLongBreak),
            autoStartBreaks: try values.decodeIfPresent(Bool.self, forKey: .autoStartBreaks) ?? true,
            autoStartWork: try values.decodeIfPresent(Bool.self, forKey: .autoStartWork) ?? true
        )
    }

    public func duration(of phase: PomodoroPhase) -> TimeInterval {
        switch phase {
        case .work: return workMinutes * 60
        case .shortBreak: return shortBreakMinutes * 60
        case .longBreak: return longBreakMinutes * 60
        }
    }
}

public enum PomodoroPhase: String, Codable, Sendable {
    case work
    case shortBreak = "short-break"
    case longBreak = "long-break"

    public var isBreak: Bool { self != .work }
}

public enum PomodoroAction: String, Codable, CaseIterable, Sendable {
    case start, pause, resume, stop, skip
}

public struct PomodoroSnapshot: Codable, Equatable, Sendable {
    public var phase: PomodoroPhase
    public var remainingSeconds: Int
    public var isPaused: Bool
    public var completedWorkSessions: Int
    /// `true` when the phase has not started and waits for you; absent otherwise.
    public var isWaiting: Bool?

    /// "mm:ss"
    public var formattedRemaining: String {
        String(format: "%02d:%02d", remainingSeconds / 60, remainingSeconds % 60)
    }
}

/// Pure Pomodoro state machine. Time is always passed in, which keeps it deterministic and testable.
public struct PomodoroTimer: Codable, Equatable, Sendable {
    public private(set) var settings: PomodoroSettings
    public private(set) var phase: PomodoroPhase = .work
    public private(set) var completedWorkSessions = 0
    private(set) var deadline: Date
    private var pausedRemaining: TimeInterval?
    /// When the pause began: the time spent in the phase ends there.
    public private(set) var pausedAt: Date?
    /// Paused because the previous phase ended and this one doesn't start by itself.
    public private(set) var isWaiting = false

    public init(settings: PomodoroSettings = PomodoroSettings(), startingAt now: Date) {
        self.settings = settings.sanitized
        self.deadline = now.addingTimeInterval(self.settings.duration(of: .work))
    }

    public var isPaused: Bool { pausedRemaining != nil }

    public func remaining(at now: Date) -> TimeInterval {
        pausedRemaining ?? max(0, deadline.timeIntervalSince(now))
    }

    public mutating func pause(at now: Date) {
        guard !isPaused else { return }
        pausedRemaining = remaining(at: now)
        pausedAt = now
    }

    public mutating func resume(at now: Date) {
        guard let left = pausedRemaining else { return }
        deadline = now.addingTimeInterval(left)
        pausedRemaining = nil
        pausedAt = nil
        isWaiting = false
    }

    /// Moves to the next phase when the current one has ended. Returns the new phase, if any.
    public mutating func tick(at now: Date) -> PomodoroPhase? {
        guard !isPaused, now >= deadline else { return nil }
        advance(at: now, ended: true)
        return phase
    }

    /// Ends the current phase immediately and returns the new one.
    @discardableResult
    public mutating func skip(at now: Date) -> PomodoroPhase {
        advance(at: now, ended: false)
        return phase
    }

    /// The phase ran out while nothing was watching: the next one opens paused at its deadline.
    mutating func endWhileAway() {
        let end = deadline
        advance(at: end, ended: true)
        pause(at: end)
    }

    public func snapshot(at now: Date) -> PomodoroSnapshot {
        PomodoroSnapshot(
            phase: phase,
            remainingSeconds: Int(remaining(at: now).rounded(.up)),
            isPaused: isPaused,
            completedWorkSessions: completedWorkSessions,
            isWaiting: isWaiting ? true : nil
        )
    }

    /// `ended` is false for a skip, which starts the next phase at once unless you paused.
    private mutating func advance(at now: Date, ended: Bool) {
        let staysPaused = isPaused && !isWaiting
        if phase == .work {
            completedWorkSessions += 1
            phase = completedWorkSessions % settings.sessionsBeforeLongBreak == 0 ? .longBreak : .shortBreak
        } else {
            phase = .work
        }
        let length = settings.duration(of: phase)
        isWaiting = ended && !(phase.isBreak ? settings.autoStartBreaks : settings.autoStartWork)
        if staysPaused || isWaiting {
            pausedRemaining = length
            pausedAt = now
        } else {
            pausedRemaining = nil
            pausedAt = nil
            deadline = now.addingTimeInterval(length)
        }
    }
}
