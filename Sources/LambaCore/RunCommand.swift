import Foundation

/// `lamba run`: a command wrapped so the light tells how it ended.
public struct RunCommand: Equatable, Sendable {
    /// Commands that finish sooner than this many seconds are not announced.
    public var after: TimeInterval
    public var vibrate: Bool
    /// The command and its arguments, passed on as they are (never through a shell).
    public var argv: [String]

    public init(after: TimeInterval = 0, vibrate: Bool = false, argv: [String]) {
        self.after = after
        self.vibrate = vibrate
        self.argv = argv
    }

    public struct UsageError: Error, Equatable {
        public let message: String
    }

    /// Parses what follows `run`: `[--after SECONDS] [--vibrate] -- <command> [args...]`.
    public static func parse(_ args: [String]) throws -> RunCommand {
        guard let separator = args.firstIndex(of: "--") else {
            throw UsageError(message: "put '--' before the command: lamba run -- <command>")
        }
        var command = RunCommand(argv: Array(args[(separator + 1)...]))
        var options = args[..<separator].makeIterator()
        while let option = options.next() {
            switch option {
            case "--vibrate":
                command.vibrate = true
            case "--after":
                guard let seconds = options.next().flatMap(Double.init), seconds.isFinite, seconds >= 0 else {
                    throw UsageError(message: "--after takes a number of seconds")
                }
                command.after = seconds
            default:
                throw UsageError(message: "unknown option '\(option)' before '--'")
            }
        }
        guard command.argv.first?.isEmpty == false else { throw UsageError(message: "no command after '--'") }
        return command
    }

    /// How the command ended, from the status `waitpid` returns.
    public enum Termination: Equatable, Sendable {
        case exited(Int32)
        case signaled(Int32)

        public init(waitStatus: Int32) {
            let signal = waitStatus & 0x7f
            self = signal == 0 ? .exited((waitStatus >> 8) & 0xff) : .signaled(signal)
        }

        /// As a shell reports it: 128 + the signal's number for a killed command.
        public var exitStatus: Int32 {
            switch self {
            case let .exited(status): return status
            case let .signaled(signal): return 128 + signal
            }
        }
    }

    /// Ctrl-C: the user is at the terminal and stopped the command, so there is nothing to announce.
    /// Commands that catch it and exit with a failure count too.
    public static func wasInterrupted(_ termination: Termination, receivedInterrupt: Bool) -> Bool {
        termination == .signaled(SIGINT) || (receivedInterrupt && termination.exitStatus != 0)
    }

    public struct Signal: Equatable, Sendable {
        public var color: LightState
        public var times: Int
    }

    /// The flash for a command that ended with `status`, or `nil` when it was too short to announce.
    public static func notification(status: Int32, elapsed: TimeInterval, after: TimeInterval) -> Signal? {
        guard elapsed >= after else { return nil }
        return status == 0 ? Signal(color: .green, times: 3) : Signal(color: .orange, times: 5)
    }
}
