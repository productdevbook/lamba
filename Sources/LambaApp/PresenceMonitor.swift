import AppKit

/// Forwards the signs that you left the Mac or came back: sleep, display sleep and screen lock.
final class PresenceMonitor: NSObject {
    enum Event {
        case slept, woke, locked, unlocked
    }

    private let handler: (Event) -> Void

    init(handler: @escaping (Event) -> Void) {
        self.handler = handler
        super.init()
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            workspace.addObserver(self, selector: #selector(slept), name: name, object: nil)
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            workspace.addObserver(self, selector: #selector(woke), name: name, object: nil)
        }
        // Undocumented names that need no permission. A menu bar app is rarely active, so ask for
        // immediate delivery; distributed notifications are otherwise held back.
        for (name, selector) in [("com.apple.screenIsLocked", #selector(locked)), ("com.apple.screenIsUnlocked", #selector(unlocked))] {
            DistributedNotificationCenter.default().addObserver(
                self, selector: selector, name: Notification.Name(name), object: nil, suspensionBehavior: .deliverImmediately)
        }
    }

    @objc private func slept() { handler(.slept) }
    @objc private func woke() { handler(.woke) }
    @objc private func locked() { handler(.locked) }
    @objc private func unlocked() { handler(.unlocked) }
}
