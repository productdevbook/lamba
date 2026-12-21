import AppKit
import LambaCore

/// Runs the Pomodoro timer and drives the LED from it:
/// orange while working (slow blink in the last minute), green during breaks, off while paused,
/// slow orange blink while focus waits to be started (green while a break does),
/// and a short flash plus a sound at every phase change.
final class PomodoroController {
    private let light: LightController
    /// Where a running timer is kept across launches; `nil` (snapshots) keeps nothing.
    private let store: UserDefaults?
    private var timer: PomodoroTimer?
    private var ticker: Timer?
    private var modeBeforeStart: LightMode?
    /// False once the user picks a light by hand during a session: the timer keeps running but
    /// leaves the LED alone (phase-change flashes still play on top) until the next start.
    private(set) var drivesLight = true
    /// The LED is away for a timed light only, and comes back when that ends.
    private var lentLight = false
    var lightBeforeStart: LightMode? { modeBeforeStart }
    private var autoPause = PomodoroAutoPause()
    private var isRestored = false
    private var lastSaved = Date.distantPast

    var onChange: (() -> Void)?
    /// Called when a work phase ends: (start, end, completed). Skipped or stopped phases are partial.
    var onFocusEnded: ((Date, Date, Bool) -> Void)?

    static let finalMinuteWarning: TimeInterval = 60
    private static let saveInterval: TimeInterval = 30
    private static let storeKey = "pomodoroSession"

    init(light: LightController, store: UserDefaults? = nil) {
        self.light = light
        self.store = store
    }

    var isRunning: Bool { timer != nil }
    var snapshot: PomodoroSnapshot? { timer?.snapshot(at: Date()) }
    var settings: PomodoroSettings? { timer?.settings }

    // Every change is saved before focus is reported: a crash in between loses a record rather
    // than logging it twice on the next launch.

    func start(settings: PomodoroSettings = PomodoroSettings()) {
        restore() // a saved session is logged, not overwritten
        let previous = timer
        if timer == nil || !drivesLight { modeBeforeStart = light.mode }
        // A timed light ends here; stopping later must not bring its colour back for good.
        if let held = light.endHold() { modeBeforeStart = held.mode }
        drivesLight = true
        lentLight = false
        autoPause.userActed()
        timer = PomodoroTimer(settings: settings, startingAt: Date())
        save()
        if let previous { reportFocus(of: previous, completed: false) }
        startTicker()
        announce(.work)
    }

    func pause() {
        autoPause.userActed()
        timer?.pause(at: Date())
        changed()
    }

    func resume() {
        autoPause.userActed()
        timer?.resume(at: Date())
        changed()
    }

    func skip() {
        guard var timer else { return }
        let previous = timer
        autoPause.userActed()
        let phase = timer.skip(at: Date())
        self.timer = timer
        save()
        reportFocus(of: previous, completed: false)
        announce(phase)
    }

    /// Stops the timer. By default the light goes back to what it was before the timer started.
    func stop(restoreLight: Bool = true) {
        let previous = timer
        ticker?.invalidate()
        ticker = nil
        timer = nil
        autoPause.userActed()
        store?.removeObject(forKey: Self.storeKey)
        if let previous { reportFocus(of: previous, completed: false) }
        if restoreLight, drivesLight { light.set(modeBeforeStart ?? .solid(.system)) }
        modeBeforeStart = nil
        drivesLight = true
        lentLight = false
        onChange?()
    }

    /// For quitting: keeps the timer for the next launch. Nothing is reported, the phase goes on.
    func suspend() {
        save()
        ticker?.invalidate()
        ticker = nil
    }

    /// Picks up the saved timer, without the phase sound or flash. Call once the LED can be
    /// written; later calls do nothing.
    func restore() {
        guard !isRestored else { return }
        isRestored = true
        guard timer == nil, let data = store?.data(forKey: Self.storeKey) else { return }
        guard let saved = try? JSONDecoder().decode(SavedPomodoro.self, from: data) else {
            store?.removeObject(forKey: Self.storeKey)
            return
        }
        switch PomodoroRestore.decide(saved: saved.timer, savedAt: saved.savedAt, now: Date()) {
        case let .resume(timer):
            adopt(timer, from: saved)
        case let .finishedWhileAway(timer, focus):
            adopt(timer, from: saved)
            if let focus { onFocusEnded?(focus.start, focus.end, true) }
        case let .discard(partial):
            store?.removeObject(forKey: Self.storeKey)
            if let partial { onFocusEnded?(partial.start, partial.end, false) }
        }
    }

    private func adopt(_ timer: PomodoroTimer, from saved: SavedPomodoro) {
        self.timer = timer
        modeBeforeStart = saved.lightBefore.flatMap(LightMode.init(name:))
        drivesLight = saved.drivesLight
        startTicker()
        changed()
    }

    private func save() {
        guard let store, let timer else { return }
        let now = Date()
        let saved = SavedPomodoro(timer: timer, savedAt: now, lightBefore: modeBeforeStart?.name,
                                  drivesLight: drivesLight || lentLight) // a timed light doesn't outlive the app
        guard let data = try? JSONEncoder().encode(saved) else { return }
        store.set(data, forKey: Self.storeKey)
        lastSaved = now
    }

    private func changed() {
        save()
        updateLight()
        onChange?()
    }

    func handle(_ event: PresenceMonitor.Event) {
        tick() // a phase that already ran out ends first
        switch event {
        case .locked: autoPause.isScreenLocked = true
        case .unlocked: autoPause.isScreenLocked = false
        case .slept, .woke: break
        }
        guard var timer else { return }
        switch event {
        case .slept, .locked:
            guard Preferences.pomodoroPauseWhenAway else { return }
            autoPause.left(&timer, at: Date())
        case .woke, .unlocked:
            autoPause.returned(&timer, at: Date())
        }
        guard timer != self.timer else { return }
        self.timer = timer
        changed()
    }

    private func startTicker() {
        ticker?.invalidate()
        let ticker = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(ticker, forMode: .common) // keeps counting while the menu is open
        self.ticker = ticker
    }

    private func tick() {
        guard var timer else { return }
        let before = timer
        let newPhase = timer.tick(at: Date())
        // A break that ends while you are away must not start counting focus.
        if newPhase != nil, autoPause.isAway { autoPause.left(&timer, at: Date()) }
        self.timer = timer
        if let newPhase {
            save()
            reportFocus(of: before, completed: true)
            announce(newPhase)
        } else {
            if Date().timeIntervalSince(lastSaved) >= Self.saveInterval { save() }
            updateLight()
            onChange?()
        }
    }

    /// Reports the time spent in `timer`'s current phase if it is a work phase.
    private func reportFocus(of timer: PomodoroTimer, completed: Bool) {
        guard timer.phase == .work else { return }
        let now = Date()
        let focused = completed ? timer.settings.duration(of: .work) : timer.settings.duration(of: .work) - timer.remaining(at: now)
        let end = timer.pausedAt ?? now
        onFocusEnded?(end.addingTimeInterval(-focused), end, completed)
    }
    private func announce(_ phase: PomodoroPhase) {
        if Preferences.playSounds {
            NSSound(named: phase.isBreak ? "Glass" : "Hero")?.play()
        }
        if Preferences.haptics {
            Haptics.shared.pulse()
        }
        if Preferences.flashOnPhaseChange {
            light.flash(.flash(phase.isBreak ? .green : .orange, times: 6))
        }
        updateLight()
        onChange?()
    }

    /// The user chose a light by hand; keep the timer, stop overriding the LED.
    func releaseLight() {
        drivesLight = false
        lentLight = false
        save()
    }

    /// Stops driving the LED until `reclaimLight`, for a timed light.
    func lendLight() {
        guard drivesLight else { return }
        drivesLight = false
        lentLight = true
        save()
    }

    func reclaimLight() {
        if lentLight {
            lentLight = false
            drivesLight = true
            save()
        }
        updateLight()
        onChange?()
    }

    private func updateLight() {
        guard drivesLight, let snapshot else { return }
        let state: LightState
        if snapshot.isWaiting == true {
            state = snapshot.phase.isBreak ? .green : .orangeBlinkSlow
        } else if snapshot.isPaused {
            state = .off
        } else if snapshot.phase.isBreak {
            state = .green
        } else if TimeInterval(snapshot.remainingSeconds) <= Self.finalMinuteWarning {
            state = .orangeBlinkSlow
        } else {
            state = .orange
        }
        if light.mode != .solid(state) { light.set(.solid(state)) }
    }

    #if DEBUG
    /// Shows a given timer in snapshots, without running it.
    func preview(_ timer: PomodoroTimer) {
        self.timer = timer
    }
    #endif
}
