import AppKit
import SwiftUI

/// A small floating panel above a Dock item (session list, battery details).
///
/// SwiftUI's `.popover` doesn't work from the Dock's non-activating panel while Lamba is in the
/// background, so this is a borderless panel of its own. It closes on a second click of its
/// item, a click anywhere else, or Escape (popovers opened by a click take the keyboard for that).
final class DockPopover {
    static let shared = DockPopover()

    /// The Dock window, to convert item frames to screen coordinates.
    weak var dockWindow: NSWindow?

    private var panel: NSPanel?
    private(set) var shownID: String?
    private var monitors: [Any] = []
    private var resizeObserver: NSObjectProtocol?

    var isShown: Bool { panel != nil }

    /// `anchor` is the item's frame in the Dock window's SwiftUI global space (origin top-left).
    /// Pass `takesKeyboard: false` for popovers that open on hover, so typing isn't interrupted.
    func toggle<Content: View>(id: String, anchor: CGRect, takesKeyboard: Bool = true, @ViewBuilder content: () -> Content) {
        if shownID == id { return close() }
        close()
        guard let dockWindow, let contentView = dockWindow.contentView else { return }

        let hosting = FirstMouseHostingView(rootView: PopoverChrome(content: content()))
        let size = hosting.fittingSize
        let anchorTop = dockWindow.frame.minY + contentView.bounds.height - anchor.minY
        let point = NSPoint(x: dockWindow.frame.minX + anchor.midX, y: anchorTop + 8)
        let screen = dockWindow.screen
        let origin = Self.origin(for: size, above: point, on: screen)

        let panel = KeyablePanel(contentRect: NSRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: dockWindow.level.rawValue + 1)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle]
        panel.contentView = hosting
        panel.orderFrontRegardless()
        if takesKeyboard { panel.makeKey() }
        self.panel = panel
        shownID = id

        // The hosting view resizes the panel with its content, keeping the top edge; keep the
        // bottom just above the item instead.
        resizeObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: panel, queue: nil) { [weak panel] _ in
            guard let panel else { return }
            panel.setFrameOrigin(Self.origin(for: panel.frame.size, above: point, on: screen))
        }

        // A click outside both the popover and the Dock closes it.
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            self?.close()
        }) {
            monitors.append(monitor)
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { [weak self] event in
            guard event.keyCode == 53 else { return event } // Escape
            self?.close()
            return nil
        }) {
            monitors.append(monitor)
        }
    }

    func close() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        resizeObserver.map(NotificationCenter.default.removeObserver)
        resizeObserver = nil
        panel?.orderOut(nil)
        panel = nil
        shownID = nil
    }

    /// Centered above `point`, moved as needed to stay on the screen.
    private static func origin(for size: NSSize, above point: NSPoint, on screen: NSScreen?) -> NSPoint {
        var origin = NSPoint(x: point.x - size.width / 2, y: point.y)
        guard let frame = screen?.frame else { return origin }
        origin.x = min(max(origin.x, frame.minX + 8), frame.maxX - size.width - 8)
        origin.y = max(min(origin.y, frame.maxY - size.height - 8), frame.minY + 8)
        return origin
    }
}

/// A borderless panel that may become key, without activating Lamba.
private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

extension View {
    /// Long popover lists scroll. The height is explicit because the popover sizes itself with
    /// `fittingSize`, which a bare `maxHeight` doesn't limit reliably.
    @ViewBuilder
    func scrolls(if isLong: Bool) -> some View {
        if isLong {
            ScrollView { self }.frame(height: 420)
        } else {
            self
        }
    }
}

/// Rounded, blurred background shared by Dock popovers.
private struct PopoverChrome<Content: View>: View {
    let content: Content

    var body: some View {
        content
            .background(VisualEffect().clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.15), lineWidth: 0.5))
            .environment(\.colorScheme, .dark)
            .fixedSize()
    }
}

/// Reports a view's frame in the Dock window (SwiftUI global space) for anchoring popovers.
struct AnchorReader: ViewModifier {
    @Binding var frame: CGRect

    func body(content: Content) -> some View {
        content.background(GeometryReader { proxy in
            Color.clear
                .onAppear { frame = proxy.frame(in: .global) }
                .onChange(of: proxy.frame(in: .global)) { frame = $0 }
        })
    }
}
