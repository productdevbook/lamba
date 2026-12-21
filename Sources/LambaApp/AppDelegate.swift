import AppKit
import LambaCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let installer = HelperInstaller()
    private let power = PowerMonitor()
    private let activity = ActivityTracker()
    private let light = LightController(writer: HelperLightWriter())
    private lazy var pomodoro = PomodoroController(light: light, store: .standard)
    private var presence: PresenceMonitor?
    private let agents = AgentMonitor()
    private let tunnels = SSHTunnels()
    private var statisticsWindow: StatisticsWindowController?
    /// One instance for the Dock and `lamba shelf add`.
    private lazy var shelf = ShelfModel()
    private lazy var router = RequestRouter(light: light, pomodoro: pomodoro, activity: activity, agents: agents, shelf: shelf)
    private var statusItem: StatusItemController?
    private var settingsWindow: SettingsWindowController?
    private var dock: DockWindowController?
    private var model: AppModel?
    private var server: UnixSocketServer?
    private let onboarding = OnboardingWindowController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGPIPE, SIG_IGN)
        Preferences.registerDefaults()
        _ = Updater.shared // starts Sparkle's scheduled checks (release builds only)

        if (try? AppClient().send(.status)) != nil {
            // Another Lamba instance already owns the socket. `exit`, not `terminate`: the shutdown
            // steps below would hand the LED back to macOS behind that instance's back.
            exit(0)
        }
        KeyboardLight.shared.restore() // left dimmed, without auto-brightness, by a crash

        let model = AppModel(light: light, pomodoro: pomodoro, router: router, installer: installer, power: power, activity: activity, agents: agents)
        let statusItem = StatusItemController(model: model)
        let settingsWindow = SettingsWindowController(model: model)
        model.openSettings = { [weak statusItem, weak settingsWindow] in
            statusItem?.closePopover()
            settingsWindow?.show()
        }
        let statisticsWindow = StatisticsWindowController(model: model)
        model.openStatistics = { [weak statusItem, weak statisticsWindow] in
            statusItem?.closePopover()
            statisticsWindow?.show()
        }
        self.statisticsWindow = statisticsWindow
        self.statusItem = statusItem
        let dock = DockWindowController(model: model, shelf: shelf)
        model.reimportDock = { [weak dock] in dock?.reimportApps() }
        self.dock = dock
        self.settingsWindow = settingsWindow
        light.onChange = { [weak statusItem, light, activity] in
            activity.lightModeChanged(light.mode)
            statusItem?.refresh()
        }
        pomodoro.onChange = { [weak statusItem] in statusItem?.refresh() }
        agents.onChange = { [weak model] in model?.agentsChanged() }
        agents.onFinish = { [weak model] in model?.announce($0) }
        pomodoro.onFocusEnded = { [activity, weak model] start, end, completed in
            activity.focusEnded(start: start, end: end, completed: completed)
            if completed { model?.celebrateGoal(sessionEnd: end) }
        }
        power.onChange = { [weak statusItem, power, activity] in
            activity.chargeStateChanged(power.state)
            statusItem?.refresh()
        }
        activity.lightModeChanged(light.mode)
        activity.chargeStateChanged(power.state)
        model.helperInstalled = { [pomodoro] in pomodoro.restore() }
        presence = PresenceMonitor { [pomodoro] in pomodoro.handle($0) }

        ensureHelper()
        // Without a LED there may never be a helper to wait for.
        if installer.isHelperCurrent || !HardwareSupport.hasMagSafeLED { pomodoro.restore() }
        if !installer.isHelperCurrent { light.reportHelperMissing() }
        Thermals.shared.releaseLeftover()
        startServer()
        router.tunnels = tunnels
        model.tunnels = tunnels
        tunnels.onChange = { [weak model] in model?.refresh() }
        tunnels.start()
        self.model = model
        model.contexts.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        pomodoro.suspend() // carries on at the next launch
        light.restoreSystemControl()
        activity.flush()
        dock?.tearDown()
        tunnels.stop()
        model?.contexts.stop()
        Thermals.shared.releaseFans()
        // Last, so nothing above takes them over again.
        KeyboardLight.shared.restore()
        CapsLockLight.shared.restore()
        MediaConverter.shared.cancel()
    }

    /// First run explains the password prompt before it appears; later runs (e.g. after an update
    /// or moving the app) reinstall directly.
    private func ensureHelper() {
        guard installer.needsInstall else {
            Preferences.onboardingCompleted = true
            Preferences.helperWanted = true // installed by a version that didn't record it
            // The SMC keeps the last forced value, e.g. after a crash: show what the app says.
            if HardwareSupport.hasMagSafeLED { light.set(light.mode) }
            return
        }
        guard HardwareSupport.hasMagSafeLED else { return ensureHelperWithoutLED() }
        if Preferences.onboardingCompleted {
            _ = installHelper()
        } else {
            onboarding.show(step: .welcome, install: installHelper, finish: { Preferences.onboardingCompleted = true })
        }
    }

    /// Without a MagSafe LED the helper (never sleep, fans) and the `lamba` command (Claude hooks,
    /// MCP) are still needed. A first install is offered once; updates reinstall like elsewhere.
    private func ensureHelperWithoutLED() {
        let installed = FileManager.default.fileExists(atPath: "/Library/LaunchDaemons/\(LambaPaths.helperLabel).plist")
        if !Preferences.onboardingCompleted {
            onboarding.show(step: .unsupported, install: { false }, finish: { [weak self] in
                Preferences.onboardingCompleted = true
                self?.offerHelper()
            })
        } else if installed || Preferences.helperWanted {
            _ = installHelper()
        } else if !Preferences.helperOffered {
            DispatchQueue.main.async { self.offerHelper() } // after launch has finished
        }
    }

    private func offerHelper() {
        Preferences.helperOffered = true
        guard Alerts.confirm(L10n.helperOfferTitle, detail: L10n.helperOfferBody, action: L10n.onboardingInstall, destructive: false) else { return }
        _ = installHelper()
    }

    private func installHelper() -> Bool {
        do {
            try installer.install()
            light.helperInstalled()
            pomodoro.restore()
            return true
        } catch HelperInstaller.Failure.cancelled {
            return false // the panel offers to install again
        } catch {
            Alerts.show(L10n.installFailed, detail: "\(error)")
            return false
        }
    }

    private func startServer() {
        do {
            try FileManager.default.createDirectory(at: LambaPaths.appSupportDirectory, withIntermediateDirectories: true)
            server = try UnixSocketServer(
                path: LambaPaths.appSocket,
                permissions: 0o600,
                queue: DispatchQueue(label: "dev.hamur.lamba.ipc"),
                authorize: { $0 == getuid() },
                asyncHandler: { [router] data, peer, reply in
                    DispatchQueue.main.async { router.handle(data, peer: peer, reply: reply) }
                }
            )
        } catch {
            Alerts.show(L10n.serverFailed, detail: "\(error)")
        }
    }
}
