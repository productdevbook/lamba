import AppKit
import Combine
import LambaCore
import SwiftUI

/// Shows the Lamba bar: a floating panel the user drags anywhere, on any screen (`BarPlacement`).
///
/// The panel is as large as the bar plus room for its shadow, and takes mouse events only while the
/// pointer is over the bar, so clicks next to it reach the windows below.
final class DockWindowController {
    private let model: AppModel
    private let layout = DockLayout()
    private let meetings = MeetingMonitor()
    private let nowPlaying = NowPlayingMonitor()
    private let shelf: ShelfModel
    private let toggles = QuickToggles()
    private var panel: NSPanel?
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var timer: AnyCancellable?
    private var placement = Preferences.barPlacement
    private var drag: Drag?

    private struct Drag {
        let pointer: NSPoint
        /// The bar's lower left corner when the button went down.
        let origin: NSPoint
        var hasMoved = false
    }

    init(model: AppModel, shelf: ShelfModel) {
        self.model = model
        self.shelf = shelf
        meetings.onStartingSoon = { [weak model] in model?.flash(.orange, times: 3) }
        AppleDock.restore()
        layout.onResize = { [weak self] in self?.position() }
        observers.append(NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.scheduleApply() })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.position() })
        apply()
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    /// Called when Lamba quits.
    func tearDown() { hide() }

    // MARK: Preferences

    private var applyScheduled = false

    /// Defaults change notifications can arrive synchronously, even in the middle of SwiftUI
    /// layout (which can itself touch defaults), so changes are applied on the next run loop pass.
    private func scheduleApply() {
        guard !applyScheduled else { return }
        applyScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.applyScheduled = false
            self?.apply()
        }
    }

    private func apply() {
        let style = DockStyle(rawValue: Preferences.dockStyle) ?? .strip
        if layout.style != style { layout.style = style }
        if drag == nil { placement = Preferences.barPlacement }

        if Preferences.dockEnabled {
            show()
            meetings.start()
        } else {
            hide()
            meetings.stop()
        }
        // Nothing keeps running (or holding the fans) for a tile that isn't shown.
        if !(Preferences.dockEnabled && Preferences.dockClipboard) { ClipboardHistory.shared.stop() }
        if !(Preferences.dockEnabled && Preferences.dockSystemStatus) {
            SystemStatus.shared.stop()
            NetworkByApp.shared.stop()
            Thermals.shared.release()
        }
        position()
    }

    // MARK: Window

    private func show() {
        guard panel == nil else { return }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 900, height: 120), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)))
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.ignoresMouseEvents = true
        // Until the content has reported its size.
        panel.alphaValue = 0
        self.panel = panel
        DockPopover.shared.dockWindow = panel
        let hosting = FirstMouseHostingView(rootView: DockRootView(
            layout: layout, model: model, contexts: model.contexts, shelf: shelf, toggles: toggles, meetings: meetings, nowPlaying: nowPlaying
        ))
        // The window follows `layout.size` instead.
        hosting.sizingOptions = []
        panel.contentView = hosting
        position()
        panel.orderFrontRegardless()

        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: moves, handler: { [weak self] _ in self?.trackPointer() }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: moves.union([.leftMouseDown, .leftMouseUp]), handler: { [weak self] event in
            guard let self else { return event }
            self.trackPointer()
            return self.handleDrag(event)
        }) {
            monitors.append(local)
        }
        // The pointer can leave without a move event reaching us (e.g. a menu opened), and nothing
        // tells when the macOS Dock changes the room that is left.
        timer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            self?.trackPointer()
            self?.position()
        }
    }

    private func hide() {
        DockPopover.shared.close()
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        timer = nil
        drag = nil
        panel?.orderOut(nil)
        panel = nil
    }

    private func position() {
        guard let panel, layout.size.width > 0, let screen = Self.screen(placement.display) else { return }
        let origin = placement.origin(for: layout.size, in: screen.visibleFrame)
        let frame = NSRect(origin: origin, size: layout.size).insetBy(dx: -DockLayout.shadowMargin, dy: -DockLayout.shadowMargin).integral
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if panel.alphaValue == 0 { panel.alphaValue = 1 }
    }

    private var barFrame: NSRect {
        panel?.frame.insetBy(dx: DockLayout.shadowMargin, dy: DockLayout.shadowMargin) ?? .zero
    }

    private func trackPointer() {
        guard let panel, drag == nil else { return }
        let ignores = !barFrame.contains(NSEvent.mouseLocation)
        if panel.ignoresMouseEvents != ignores { panel.ignoresMouseEvents = ignores }
    }

    // MARK: Dragging

    /// Moves the bar when it is dragged by any part of it. A press that doesn't move is a click.
    private func handleDrag(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .leftMouseDown:
            drag = event.window === panel && panel != nil ? Drag(pointer: NSEvent.mouseLocation, origin: barFrame.origin) : nil
        case .leftMouseDragged:
            guard var drag else { return event }
            let pointer = NSEvent.mouseLocation
            let dx = pointer.x - drag.pointer.x, dy = pointer.y - drag.pointer.y
            guard drag.hasMoved || hypot(dx, dy) > 4 else { return event }
            if !drag.hasMoved { DockPopover.shared.close() }
            drag.hasMoved = true
            self.drag = drag
            move(to: NSPoint(x: drag.origin.x + dx, y: drag.origin.y + dy), pointer: pointer)
            return nil
        case .leftMouseUp:
            guard let drag else { return event }
            self.drag = nil
            guard drag.hasMoved else { return event }
            Preferences.barPlacement = placement
            // Released far outside, so the button under the pointer isn't clicked.
            return NSEvent.mouseEvent(
                with: .leftMouseUp, location: NSPoint(x: -10000, y: -10000), modifierFlags: event.modifierFlags,
                timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                eventNumber: event.eventNumber, clickCount: event.clickCount, pressure: 0
            )
        default:
            break
        }
        return event
    }

    private func move(to origin: NSPoint, pointer: NSPoint) {
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }) ?? Self.screen(placement.display) else { return }
        placement = BarPlacement(origin: origin, size: layout.size, in: screen.visibleFrame, display: Self.identifier(of: screen))
            .snapped(for: layout.size, in: screen.visibleFrame)
        position()
    }

    /// The display the bar was put on, or the main one while that isn't connected.
    private static func screen(_ display: String?) -> NSScreen? {
        NSScreen.screens.first { display != nil && identifier(of: $0) == display } ?? NSScreen.screens.first
    }

    private static func identifier(of screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue()
        else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

/// Lets the first click on an item act immediately, without first focusing the panel.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
