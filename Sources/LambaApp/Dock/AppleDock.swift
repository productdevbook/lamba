import Foundation

/// Gives back the macOS Dock. Up to 0.3 Lamba replaced it: it turned on the Dock's auto-hide with a
/// very long delay and saved the user's own settings. Those are written back once.
enum AppleDock {
    private static let domain = "com.apple.dock" as CFString
    private static let savedKey = "appleDockSavedSettings"

    static func restore() {
        guard let saved = UserDefaults.standard.dictionary(forKey: savedKey) else { return }
        CFPreferencesSetAppValue("autohide" as CFString, saved["autohide"] as CFPropertyList?, domain)
        CFPreferencesSetAppValue("autohide-delay" as CFString, saved["autohide-delay"] as CFPropertyList?, domain)
        UserDefaults.standard.removeObject(forKey: savedKey)
        CFPreferencesAppSynchronize(domain)
        // It reads them only when it starts.
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        task.arguments = ["Dock"]
        try? task.run()
        task.waitUntilExit()
    }
}
