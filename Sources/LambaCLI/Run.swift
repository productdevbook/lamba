import Darwin
import Foundation
import LambaCore

// Written by signal handlers, so plain globals.
private var childPID: pid_t = 0
private var receivedInterrupt: sig_atomic_t = 0

/// `lamba run`: runs the command in this terminal and flashes the light when it ends. The command
/// keeps stdio, the foreground process group and its exit status.
enum Run {
    /// `restoreSIGPIPE`: the CLI ignores SIGPIPE itself; the command must not inherit that.
    static func run(_ command: RunCommand, restoreSIGPIPE: Bool) -> Never {
        let start = Date()
        let termination = spawnAndWait(command.argv, restoreSIGPIPE: restoreSIGPIPE)
        let interrupted = RunCommand.wasInterrupted(termination, receivedInterrupt: receivedInterrupt != 0)
        if !interrupted { announce(command, status: termination.exitStatus, elapsed: Date().timeIntervalSince(start)) }
        // Die of Ctrl-C like the command did, so a surrounding shell loop stops too.
        if termination == .signaled(SIGINT) {
            signal(SIGINT, SIG_DFL)
            raise(SIGINT)
        }
        exit(termination.exitStatus)
    }

    /// Silent when Lamba is not running: the command's output and status are what matter.
    private static func announce(_ command: RunCommand, status: Int32, elapsed: TimeInterval) {
        guard let flash = RunCommand.notification(status: status, elapsed: elapsed, after: command.after) else { return }
        let client = AppClient()
        _ = try? client.send(.flash(color: flash.color, times: flash.times))
        if command.vibrate { _ = try? client.send(.vibrate(times: 3)) }
    }

    private static func spawnAndWait(_ argv: [String], restoreSIGPIPE: Bool) -> RunCommand.Termination {
        // Signals the command gets the default action for. Ones ignored when we started
        // (nohup, a script's background job) stay ignored.
        var defaults = sigset_t()
        sigemptyset(&defaults)
        if restoreSIGPIPE { sigaddset(&defaults, SIGPIPE) }
        _ = (childPID, receivedInterrupt) // initialized before a handler touches them

        // The terminal sends Ctrl-C and Ctrl-\ to the command too; we only wait it out.
        if handle(SIGINT, with: { _ in receivedInterrupt = 1 }) { sigaddset(&defaults, SIGINT) }
        if handle(SIGQUIT, with: SIG_IGN) { sigaddset(&defaults, SIGQUIT) }
        // Sent to us alone (`kill`, a supervisor), these must not leave the command running.
        for number in [SIGTERM, SIGHUP] {
            _ = handle(number, with: { number in
                if childPID > 0 { kill(childPID, number) } else { _exit(128 + number) }
            })
        }
        signal(SIGCHLD, SIG_DFL) // an inherited "ignore" would discard the exit status

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF))
        defer { posix_spawnattr_destroy(&attributes) }

        let arguments: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        defer { arguments.forEach { free($0) } }

        var pid: pid_t = 0
        let error = posix_spawnp(&pid, argv[0], nil, &attributes, arguments, environ)
        guard error == 0 else {
            FileHandle.standardError.write(Data("lamba: \(argv[0]): \(String(cString: strerror(error)))\n".utf8))
            return .exited(error == ENOENT ? 127 : 126) // as shells do
        }
        childPID = pid

        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 {
            guard errno == EINTR else { fail("lamba: waitpid failed: \(String(cString: strerror(errno)))") }
        }
        childPID = 0
        return RunCommand.Termination(waitStatus: status)
    }

    /// Installs `handler` unless the signal is ignored; returns whether it did.
    private static func handle(_ number: Int32, with handler: sig_t?) -> Bool {
        let previous = signal(number, handler)
        guard unsafeBitCast(previous, to: Int.self) == unsafeBitCast(SIG_IGN, to: Int.self) else { return true }
        signal(number, SIG_IGN)
        return false
    }
}
