import Foundation

/// The keyboard backlight, used as a second notification light next to the MagSafe LED.
///
/// macOS has no public API for it; this uses CoreBrightness's `KeyboardBrightnessClient` (what
/// Control Center's keyboard brightness uses), looked up at runtime. If the class or a method is
/// missing (another macOS, a Mac without a backlit keyboard), it does nothing.
final class KeyboardLight {
    static let shared = KeyboardLight()

    /// A steady effect besides notification flashes.
    enum Mood: Equatable {
        /// The user's own brightness (and auto-brightness).
        case normal
        /// Pomodoro focus: dimmed, less distracting.
        case focus
        /// Pomodoro break: slow breathing.
        case rest
        /// Claude needs you: a short glow every two seconds until answered.
        case attention
    }

    var mood: Mood = .normal {
        didSet { if mood != oldValue { moodChanged() } }
    }

    private let client: NSObject?
    private let keyboardID: UInt64
    private var flashSteps: [Float] = []
    private var flashTimer: Timer?
    private var moodTimer: Timer?
    private var moodStarted = Date()
    /// The user's brightness and auto-brightness while Lamba drives the light; put back after.
    /// Also saved to disk, so a crash can't make Lamba's dimmed state the user's own.
    private var base: (level: Float, auto: Bool?)? {
        didSet {
            let saved = base.map { base -> [String: Any] in
                var saved: [String: Any] = ["level": base.level]
                saved["auto"] = base.auto
                return saved
            }
            UserDefaults.standard.set(saved, forKey: Self.baseKey)
        }
    }
    private static let baseKey = "keyboardLightBase"

    private init() {
        _ = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY)
        guard let type = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else {
            client = nil
            keyboardID = 0
            return
        }
        let client = type.init()
        self.client = client
        var id: UInt64 = 1
        let copyIDs = NSSelectorFromString("copyKeyboardBacklightIDs")
        if client.responds(to: copyIDs), let ids = client.perform(copyIDs)?.takeRetainedValue() as? [NSNumber], let first = ids.first {
            id = first.uint64Value
        }
        keyboardID = id
        if let saved = UserDefaults.standard.dictionary(forKey: Self.baseKey), let level = saved["level"] as? NSNumber {
            base = (level.floatValue, saved["auto"] as? Bool)
        }
    }

    /// Ends every effect and gives the light back now (at quit, or at launch after a crash).
    func restore() {
        flashTimer?.invalidate()
        flashTimer = nil
        flashSteps = []
        mood = .normal
        release()
    }

    var isAvailable: Bool { brightness() != nil }

    /// Blinks the backlight like the LED's notification flash (0.25 s on, 0.25 s off), then
    /// returns to the mood (or the user's brightness).
    func flash(times: Int) {
        guard takeOver() else { return }
        flashSteps = Array(repeating: [peak, Float(0)], count: max(1, min(times, 20))).flatMap { $0 }
        flashTimer?.invalidate()
        advanceFlash()
        flashTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.advanceFlash() }
    }

    private func advanceFlash() {
        guard !flashSteps.isEmpty else {
            flashTimer?.invalidate()
            flashTimer = nil
            return mood == .normal ? release() : applyMood()
        }
        setBrightness(flashSteps.removeFirst())
    }

    private func moodChanged() {
        moodTimer?.invalidate()
        moodTimer = nil
        guard mood != .normal else {
            if flashSteps.isEmpty { release() }
            return
        }
        guard takeOver() else { return }
        moodStarted = Date()
        applyMood()
        if mood == .rest || mood == .attention {
            moodTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 20, repeats: true) { [weak self] _ in self?.applyMood() }
        }
    }

    private func applyMood() {
        guard flashSteps.isEmpty, let base else { return }
        let t = Date().timeIntervalSince(moodStarted)
        switch mood {
        case .normal:
            return
        case .focus:
            setBrightness(min(base.level * 0.35, peak))
        case .rest:
            // One slow breath every 5 s.
            let phase = (1 - cos(t * 2 * .pi / 5)) / 2
            setBrightness(min(Float(0.04 + 0.5 * phase), peak))
        case .attention:
            // A quick glow at the start of every 2 s; between glows dark, or the user's level dimmed.
            let x = t.truncatingRemainder(dividingBy: 2)
            let glow = x < 0.6 ? sin(x / 0.6 * .pi) : 0
            let rest = Preferences.keyboardOffAfter ? 0 : min(base.level * 0.35, peak)
            setBrightness(max(rest, Float(glow) * peak))
        }
    }

    /// Brightest level Lamba uses: the user's choice by day, barely visible at night.
    private var peak: Float {
        Preferences.keyboardNightDim && Preferences.isNight ? 0.02 : max(0.02, Preferences.keyboardBrightness)
    }

    /// Remembers the user's settings the first time Lamba changes the light.
    private func takeOver() -> Bool {
        if base != nil { return true }
        guard let level = brightness() else { return false }
        base = (level, autoBrightness())
        setAutoBrightness(false)
        return true
    }

    private func release() {
        guard let base else { return }
        // Restoring the old level left the light on until the next keypress timeout.
        setBrightness(Preferences.keyboardOffAfter ? 0 : base.level)
        if let auto = base.auto { setAutoBrightness(auto) }
        self.base = nil
    }

    // MARK: Private API calls (Objective-C methods with scalar arguments)

    private func brightness() -> Float? {
        typealias Get = @convention(c) (AnyObject, Selector, UInt64) -> Float
        guard let (client, imp, selector) = method("brightnessForKeyboard:") else { return nil }
        return unsafeBitCast(imp, to: Get.self)(client, selector, keyboardID)
    }

    private func setBrightness(_ level: Float) {
        typealias Set = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool
        guard let (client, imp, selector) = method("setBrightness:forKeyboard:") else { return }
        _ = unsafeBitCast(imp, to: Set.self)(client, selector, level, keyboardID)
    }

    private func autoBrightness() -> Bool? {
        typealias Get = @convention(c) (AnyObject, Selector, UInt64) -> Bool
        guard let (client, imp, selector) = method("isAutoBrightnessEnabledForKeyboard:") else { return nil }
        return unsafeBitCast(imp, to: Get.self)(client, selector, keyboardID)
    }

    /// Auto-brightness would otherwise fight the flash.
    private func setAutoBrightness(_ enabled: Bool) {
        typealias Set = @convention(c) (AnyObject, Selector, Bool, UInt64) -> Bool
        guard let (client, imp, selector) = method("enableAutoBrightness:forKeyboard:") else { return }
        _ = unsafeBitCast(imp, to: Set.self)(client, selector, enabled, keyboardID)
    }

    private func method(_ name: String) -> (NSObject, IMP, Selector)? {
        let selector = NSSelectorFromString(name)
        guard let client, client.responds(to: selector) else { return nil }
        return (client, client.method(for: selector), selector)
    }
}
