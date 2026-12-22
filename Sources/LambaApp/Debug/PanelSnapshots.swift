#if DEBUG
import AppKit
import LambaCore
import SwiftUI

/// Debug-only: renders the panel and settings to PNGs for design review.
/// Run: `.build/debug/LambaApp --snapshot <directory>`
@MainActor
enum PanelSnapshots {
    private struct NullWriter: LightWriter {
        func write(_ state: LightState) throws {}
    }

    static func render(to directory: String) {
        Preferences.registerDefaults()
        RecentDownloads.shared.start()
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        let shelf = sampleShelf()
        shelf.clear()
        save(DownloadsPopover(downloads: .shared, shelf: shelf).environment(\.colorScheme, .dark), dark: true, to: "\(directory)/downloads-popover.png")
        ClipboardHistory.shared.start()
        SystemStatus.shared.start()
        RunLoop.main.run(until: Date().addingTimeInterval(2.2))
        save(SystemStatusPopover(status: .shared).environment(\.colorScheme, .dark), dark: true, to: "\(directory)/system-popover.png")
        save(ClipboardPopover(history: .shared).environment(\.colorScheme, .dark), dark: true, to: "\(directory)/clipboard-popover.png")
        let pins = ClipboardHistory()
        pins.preview(["Kind regards, Sam", "https://example.com", "swift build && swift test"])
        save(ClipboardPopover(history: pins).environment(\.colorScheme, .dark), dark: true, to: "\(directory)/clipboard-pins.png")
        saveStrip(shelf: shelf, to: "\(directory)/strip.png")
        shelf.add(["/System/Library/CoreServices/Finder.app", "/etc/hosts"].map { URL(fileURLWithPath: $0) })
        saveStrip(shelf: shelf, to: "\(directory)/strip-shelf.png")
        for dark in [false, true] {
            save(HStack(spacing: 4) { SystemStatusTile(); ClipboardTile() }.padding(8), dark: dark, to: "\(directory)/tools-tile-\(dark ? "dark" : "light").png")
            save(DownloadsTile(shelf: shelf).padding(8), dark: dark, to: "\(directory)/downloads-tile-\(dark ? "dark" : "light").png")
            let suffix = dark ? "dark" : "light"
            let idle = makeModel { light, _ in light.set(.solid(.green)) }
            save(PanelView(model: idle), dark: dark, to: "\(directory)/panel-idle-\(suffix).png")
            let running = makeModel { _, pomodoro in pomodoro.start() }
            save(PanelView(model: running), dark: dark, to: "\(directory)/panel-pomodoro-\(suffix).png")
            let waiting = makeModel { _, pomodoro in
                let settings = PomodoroSettings(autoStartBreaks: false)
                var timer = PomodoroTimer(settings: settings, startingAt: Date().addingTimeInterval(-settings.duration(of: .work)))
                _ = timer.tick(at: Date())
                pomodoro.preview(timer)
            }
            save(PanelView(model: waiting), dark: dark, to: "\(directory)/panel-waiting-\(suffix).png")
            // A volatile domain: shows the custom steppers without saving anything.
            UserDefaults.standard.setVolatileDomain([Preferences.Key.defaultPresetID: PomodoroPreset.customID], forName: UserDefaults.argumentDomain)
            save(Form { PomodoroPreferences() }.formStyle(.grouped).frame(width: 640, height: 500), dark: dark, to: "\(directory)/settings-pomodoro-\(suffix).png")
            UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain)
            // Again volatile: the panel and statistics with a daily goal.
            UserDefaults.standard.setVolatileDomain([Preferences.Key.dailyGoalSessions: 4], forName: UserDefaults.argumentDomain)
            let goal = makeModel { _, _ in }
            save(PanelView(model: goal), dark: dark, to: "\(directory)/panel-goal-\(suffix).png")
            let goalRunning = makeModel { _, pomodoro in pomodoro.start() }
            save(PanelView(model: goalRunning), dark: dark, to: "\(directory)/panel-goal-running-\(suffix).png")
            save(StatisticsView(model: goal).frame(width: 620, height: 640), dark: dark, to: "\(directory)/statistics-goal-\(suffix).png")
            UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain)
            for step in [OnboardingView.Step.welcome, .done, .unsupported] {
                save(OnboardingView(step: step, install: { true }, finish: {}), dark: dark, to: "\(directory)/onboarding-\(step)-\(suffix).png")
            }
            for tab in SettingsView.Tab.allCases {
                save(SettingsView(model: idle, tab: tab).frame(width: 900, height: 640), dark: dark, to: "\(directory)/settings-\(tab)-\(suffix).png")
            }
        }
        MediaConverter.shared.set([URL(fileURLWithPath: "/System/Library/Desktop Pictures")])
        for dark in [false, true] {
            save(DropZones(convertEnabled: true, overConvert: true).frame(width: 260, height: 52).padding(8), dark: dark, to: "\(directory)/dropzones-\(dark ? "dark" : "light").png")
        }
        save(ConvertPopover(converter: .shared).environment(\.colorScheme, .dark), dark: true, to: "\(directory)/convert-popover.png")
        // In the strip they reach almost to its edges.
        save(DropZones(convertEnabled: true, overConvert: false).frame(width: 260, height: StripMetrics.height - 4).padding(8), dark: true, to: "\(directory)/dropzones-strip.png")
    }

    private static func saveStrip(shelf: ShelfModel, to path: String) {
        let model = makeModel { _, _ in }
        let layout = DockLayout()
        for style in DockStyle.allCases {
            layout.style = style
            let bar = DockRootView(
                layout: layout, model: model, contexts: model.contexts, shelf: shelf, toggles: QuickToggles(),
                meetings: MeetingMonitor(), nowPlaying: NowPlayingMonitor())
            save(bar.frame(width: 1000, height: 120), dark: true, to: path.replacingOccurrences(of: "strip", with: style.rawValue))
        }
    }

    private static func makeModel(_ setUp: (LightController, PomodoroController) -> Void) -> AppModel {
        let light = LightController(writer: NullWriter())
        let pomodoro = PomodoroController(light: light)
        setUp(light, pomodoro)
        let activity = ActivityTracker(store: ActivityStore(url: sampleActivity()))
        let agents = AgentMonitor()
        let shelf = sampleShelf()
        let router = RequestRouter(light: light, pomodoro: pomodoro, activity: activity, agents: agents, shelf: shelf)
        return AppModel(light: light, pomodoro: pomodoro, router: router, installer: HelperInstaller(), power: PowerMonitor(), activity: activity, agents: agents)
    }

    /// Kept in the temporary directory, away from the user's preferences.
    private static func sampleShelf() -> ShelfModel {
        ShelfModel(defaults: UserDefaults(suiteName: NSTemporaryDirectory() + "lamba-snapshot-shelf")!)
    }

    /// Two weeks of plausible activity in a temp file, so statistics render with data.
    private static func sampleActivity() -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lamba-sample-activity.jsonl")
        try? FileManager.default.removeItem(at: url)
        let store = ActivityStore(url: url)
        let today = Calendar.current.startOfDay(for: Date())
        let sessionsPerDay = [3, 5, 0, 4, 6, 2, 0, 4, 7, 5, 3, 6, 4, 2]
        for (offset, sessions) in sessionsPerDay.enumerated() {
            let day = today.addingTimeInterval(Double(offset - sessionsPerDay.count + 1) * 86_400)
            for index in 0..<sessions {
                let start = day.addingTimeInterval(9 * 3600 + Double(index) * 1800)
                store.append(ActivityRecord(kind: .focus, start: start, end: start.addingTimeInterval(1500), value: ActivityRecord.completed))
            }
            store.append(ActivityRecord(kind: .light, start: day.addingTimeInterval(8 * 3600), end: day.addingTimeInterval(12 * 3600), value: "orange"))
            store.append(ActivityRecord(kind: .light, start: day.addingTimeInterval(12 * 3600), end: day.addingTimeInterval(14 * 3600), value: "green"))
            store.append(ActivityRecord(kind: .light, start: day.addingTimeInterval(14 * 3600), end: day.addingTimeInterval(20 * 3600), value: "system"))
            store.append(ActivityRecord(kind: .charge, start: day.addingTimeInterval(8 * 3600), end: day.addingTimeInterval(10 * 3600), value: "charging"))
            store.append(ActivityRecord(kind: .charge, start: day.addingTimeInterval(10 * 3600), end: day.addingTimeInterval(18 * 3600), value: "plugged"))
            store.append(ActivityRecord(kind: .charge, start: day.addingTimeInterval(18 * 3600), end: day.addingTimeInterval(21 * 3600), value: "battery"))
            for _ in 0..<(offset % 3) {
                store.append(ActivityRecord(kind: .flash, start: day.addingTimeInterval(15 * 3600), end: day.addingTimeInterval(15 * 3600), value: "green"))
            }
        }
        return url
    }

    /// Opens Settings in an off-screen window, clicks each sidebar row with synthetic events sent
    /// to that window only, and prints which page the router ends up on.
    static func clickSidebar(to directory: String) {
        // Sanity check: does a synthetic click reach a plain SwiftUI button in such a window?
        final class Flag { var hit = false }
        let flag = Flag()
        let probe = NSWindow(contentRect: NSRect(x: -4000, y: 200, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        probe.contentView = NSHostingView(rootView: Button("Probe") { flag.hit = true }.buttonStyle(.plain).frame(width: 200, height: 100))
        probe.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            probe.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: 100, y: 50), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: probe.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        print("probe button hit: \(flag.hit)")
        probe.close()

        let model = makeModel { _, _ in }
        let router = SettingsRouter()
        let window = NSWindow(contentRect: NSRect(x: -4000, y: 200, width: 900, height: 640),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.contentView = NSHostingView(rootView: SettingsView(model: model, router: router))
        window.orderFrontRegardless()
        window.makeKey()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        let height = window.contentView!.bounds.height
        for (index, y) in stride(from: 52.0, through: 52 + 4 * 30, by: 30).enumerated() {
            let point = NSPoint(x: 90, y: height - y)
            func event(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            window.sendEvent(event(.leftMouseDown))
            window.sendEvent(event(.leftMouseUp))
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            print("row \(index) at y=\(y): router.tab = \(router.tab)")
        }
        router.tab = .dock
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        window.contentView!.needsDisplay = true
        window.displayIfNeeded()
        let hosting = window.contentView!
        if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory + "/settings-click.png"))
        }
    }

    /// Draws through AppKit (not ImageRenderer) so native controls render too.
    private static func save<V: View>(_ view: V, dark: Bool, to path: String) {
        let hosting = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = hosting.appearance
        window.backgroundColor = dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.96, alpha: 1)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        print(path)
    }
}
#endif
