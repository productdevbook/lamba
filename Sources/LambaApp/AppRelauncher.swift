import AppKit

enum AppRelauncher {
    /// Starts a fresh copy of the app once this one has quit.
    static func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        // `open` on an app that is still terminating only activates it, so wait for it to be gone.
        let script = "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\""
        task.arguments = ["-c", script, path, String(ProcessInfo.processInfo.processIdentifier)]
        try? task.run()
        NSApp.terminate(nil)
    }
}
