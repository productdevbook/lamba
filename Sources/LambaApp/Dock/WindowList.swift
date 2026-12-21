import AppKit
import ApplicationServices
import Combine
import LambaCore
import SwiftUI

extension L10n {
    static func windowsOf(_ name: String, _ count: Int) -> String { format("islands.windowsOf", name, count) }
    static let windowUntitled = tr("islands.untitled")
    static let windowMinimized = tr("islands.minimized")
    static let windowsNeedAccess = tr("islands.needsAccess")
    static let windowsGrantAccess = tr("islands.grantAccess")
}

/// One window of an app, as the Accessibility API reports it.
struct AppWindow: Identifiable {
    let id: Int
    let title: String
    let isMinimized: Bool
    fileprivate let element: AXUIElement
}

/// Window information for the islands Dock: cheap counts for the bars under app icons, and the
/// titles (which need the Accessibility permission) for the hover list.
enum WindowList {
    /// Open windows per process, minimized and other-Spaces windows included.
    ///
    /// `CGWindowListCopyWindowInfo` needs no Screen Recording permission for counts (only titles
    /// are withheld). `WindowFilter` drops the helper windows.
    static func counts() -> [pid_t: Int] {
        guard let info = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else { return [:] }
        var result: [pid_t: Int] = [:]
        for window in info {
            guard let layer = window[kCGWindowLayer as String] as? Int,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let x = bounds["X"] as? Double,
                  let width = bounds["Width"] as? Double, let height = bounds["Height"] as? Double,
                  WindowFilter.isAppWindow(
                      layer: layer,
                      alpha: window[kCGWindowAlpha as String] as? Double ?? 1,
                      x: x, width: width, height: height,
                      isOnScreen: window[kCGWindowIsOnscreen as String] as? Bool ?? false
                  )
            else { continue }
            result[pid, default: 0] += 1
        }
        return result
    }

    /// Window counts keyed by app bundle path (what `DockItem.id` is).
    static func countsByPath() -> [String: Int] {
        let byPid = counts()
        var result: [String: Int] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let path = app.bundleURL?.path, let count = byPid[app.processIdentifier] else { continue }
            result[path, default: 0] += count
        }
        return result
    }

    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Asks macOS to show its "grant Accessibility access" prompt.
    static func requestAccess() {
        // The literal avoids touching the C global `kAXTrustedCheckOptionPrompt`.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// The app's windows with titles. Empty without Accessibility access.
    static func windows(of item: DockItem) -> [AppWindow] {
        guard isTrusted else { return [] }
        var result: [AppWindow] = []
        for app in NSWorkspace.shared.runningApplications where app.bundleURL?.path == item.path {
            let element = AXUIElementCreateApplication(app.processIdentifier)
            // A hung app would otherwise block the Dock for the default six seconds.
            AXUIElementSetMessagingTimeout(element, 0.4)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value) == .success,
                  let windows = value as? [AXUIElement]
            else { continue }
            for window in windows {
                // Timeouts are per element, and these are also used to raise the window.
                AXUIElementSetMessagingTimeout(window, 0.4)
                let title = string(kAXTitleAttribute, of: window) ?? ""
                result.append(AppWindow(
                    id: result.count,
                    title: title.isEmpty ? L10n.windowUntitled : title,
                    isMinimized: bool(kAXMinimizedAttribute, of: window),
                    element: window
                ))
            }
        }
        return result
    }

    /// Brings one window forward (restoring it if minimized) and activates its app.
    static func raise(_ window: AppWindow, of item: DockItem) {
        if window.isMinimized {
            AXUIElementSetAttributeValue(window.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
        NSWorkspace.shared.runningApplications
            .first { $0.bundleURL?.path == item.path }?
            .activate(options: [.activateIgnoringOtherApps])
    }

    private static func string(_ attribute: String, of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func bool(_ attribute: String, of element: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return false }
        return (value as? Bool) ?? false
    }
}

/// Keeps window counts fresh: on request, and every couple of seconds while the Dock is shown.
final class WindowCounts: ObservableObject {
    @Published private(set) var counts: [String: Int] = [:]

    func refresh() {
        let new = WindowList.countsByPath()
        if new != counts { counts = new }
    }
}

/// Resting on an app with two or more windows for a moment lists them above it. Shared by the strip
/// and the islands.
final class WindowListHover: ObservableObject {
    private var dwell: Task<Void, Never>?
    private var shownFor: String?

    /// `item` is the app under the pointer, if any. `anchor` and `isStillHovered` are asked after
    /// the delay.
    func pointerMoved(
        to item: DockItem?,
        counts: WindowCounts,
        anchor: @escaping () -> CGRect?,
        isStillHovered: @escaping () -> Bool
    ) {
        dwell?.cancel()
        // Moving to another app replaces the list; leaving the Dock keeps it so the pointer can
        // travel up into it.
        guard let item else { return }
        if item.id != shownFor { close() }
        guard (counts.counts[item.path] ?? 0) >= 2, !DockPopover.shared.isShown else { return }
        dwell = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled, isStillHovered(), !DockPopover.shared.isShown, let frame = anchor() else { return }
            self?.open(item, count: counts.counts[item.path] ?? 0, anchor: frame)
        }
    }

    /// The app was clicked: no list, and any pending or open one goes away.
    func cancel() {
        dwell?.cancel()
        close()
    }

    private func open(_ item: DockItem, count: Int, anchor: CGRect) {
        let windows = WindowList.windows(of: item)
        shownFor = item.id
        DockPopover.shared.toggle(id: "windows-\(item.id)", anchor: anchor, takesKeyboard: false) {
            WindowListPopover(item: item, windows: windows, count: count) { window in
                DockPopover.shared.close()
                WindowList.raise(window, of: item)
            }
        }
    }

    private func close() {
        guard let id = shownFor else { return }
        shownFor = nil
        // The list may already be gone, and another popover showing in its place.
        if DockPopover.shared.shownID == "windows-\(id)" { DockPopover.shared.close() }
    }
}

extension View {
    /// Keeps `counts` fresh while this Dock is shown.
    func tracksWindows(_ counts: WindowCounts, dock: DockModel) -> some View {
        modifier(WindowTracking(counts: counts, dock: dock))
    }
}

private struct WindowTracking: ViewModifier {
    let counts: WindowCounts
    let dock: DockModel
    /// Held so that redrawing (every pointer move) doesn't restart it.
    @State private var timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    func body(content: Content) -> some View {
        content
            .onAppear { counts.refresh() }
            .onReceive(timer) { _ in counts.refresh() }
            // `objectWillChange` fires before the new state is set, so look one turn later.
            .onReceive(dock.objectWillChange.receive(on: DispatchQueue.main)) { counts.refresh() }
    }
}

/// Hover popover content: "Safari · 3 windows" and a row per window.
struct WindowListPopover: View {
    let item: DockItem
    let windows: [AppWindow]
    /// The count from the window server, for the header when titles aren't available.
    let count: Int
    let select: (AppWindow) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.windowsOf(item.name, windows.isEmpty ? count : windows.count))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.bottom, 2)
            if WindowList.isTrusted {
                rows.scrolls(if: windows.count > 13)
            } else {
                Text(L10n.windowsNeedAccess)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
                Button(L10n.windowsGrantAccess) {
                    DockPopover.shared.close()
                    WindowList.requestAccess()
                }
                .padding(.horizontal, 8)
                .padding(.top, 2)
            }
        }
        .padding(8)
        .frame(width: 260, alignment: .leading)
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(windows) { window in
                WindowRow(window: window) { select(window) }
            }
        }
    }
}

private struct WindowRow: View {
    let window: AppWindow
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            // Filled: on screen. Hollow: minimized.
            Circle()
                .strokeBorder(Color.primary.opacity(0.7), lineWidth: 1.2)
                .background(Circle().fill(window.isMinimized ? Color.clear : Color.primary.opacity(0.7)))
                .frame(width: 7, height: 7)
            Text(window.title)
                .font(.system(size: 12.5))
                .lineLimit(1)
                .truncationMode(.middle)
                .opacity(window.isMinimized ? 0.65 : 1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(isHovered ? 0.1 : 0)))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(perform: action)
        .accessibilityLabel(window.isMinimized ? "\(window.title), \(L10n.windowMinimized)" : window.title)
        .accessibilityAddTraits(.isButton)
    }
}
