import AppKit

enum Alerts {
    static func show(_ message: String, detail: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.runModal()
    }

    /// Asks for confirmation; returns true when the user picks `action`.
    static func confirm(_ message: String, detail: String, action: String, destructive: Bool = true) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        if destructive { alert.alertStyle = .warning }
        alert.addButton(withTitle: action).hasDestructiveAction = destructive
        alert.addButton(withTitle: L10n.cancel)
        return alert.runModal() == .alertFirstButtonReturn
    }
}

extension L10n {
    static var helperOfferTitle: String { tr("helper.offer.title") }
    static var helperOfferBody: String { tr("helper.offer.body") }
    static var togglesMicUnavailable: String { tr("toggles.mic.unavailable") }
    static var connDisconnect: String { tr("conn.disconnect") }
}
