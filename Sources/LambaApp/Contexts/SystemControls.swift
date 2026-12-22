import AppKit
import IOKit.pwr_mgt
import LambaCore

// AppleScript runs in `osascript` off the main thread, never in `NSAppleScript`: waiting for the
// reply there spins the run loop, and when that happens inside a SwiftUI view update, layout
// re-enters itself and AttributeGraph aborts the app.

/// macOS light/dark appearance. Main thread only.
enum SystemAppearance {
    private static let queue = DispatchQueue(label: "dev.hamur.lamba.appearance", qos: .userInitiated)
    /// What the changes still on the way will leave behind, so reads don't see the old state.
    private static var pending: (dark: Bool, automatic: Bool?)?
    private static var pendingCount = 0

    static var isDark: Bool {
        pending?.dark ?? (UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark")
    }

    /// Switches the system appearance (Apple Events to System Events; asks for permission once).
    /// Setting the mode turns "Auto" off; `restoringAutomatic` turns it back on afterwards.
    static func setDark(_ dark: Bool, restoringAutomatic: Bool = false) {
        let changes = dark != isDark
        guard changes || restoringAutomatic else { return }
        pending = (dark, restoringAutomatic ? true : false)
        pendingCount += 1
        queue.async {
            if changes {
                OSAScript.run("tell application \"System Events\" to tell appearance preferences to set dark mode to \(dark)")
            }
            DispatchQueue.main.async {
                if restoringAutomatic { setSwitchesAutomatically(true) }
                pendingCount -= 1
                if pendingCount == 0 { pending = nil }
            }
        }
    }

    /// Appearance "Auto" (light by day, dark at night). No public API: SkyLight, looked up at
    /// runtime. `nil` or nothing happens if a later macOS drops it.
    static var switchesAutomatically: Bool? {
        if let automatic = pending?.automatic { return automatic }
        typealias Get = @convention(c) () -> Bool
        return skyLight("SLSGetAppearanceThemeSwitchesAutomatically").map { unsafeBitCast($0, to: Get.self)() }
    }

    private static func setSwitchesAutomatically(_ automatic: Bool) {
        typealias Set = @convention(c) (Bool) -> Void
        guard let symbol = skyLight("SLSSetAppearanceThemeSwitchesAutomatically") else { return }
        unsafeBitCast(symbol, to: Set.self)(automatic)
    }

    private static func skyLight(_ name: String) -> UnsafeMutableRawPointer? {
        dlsym(dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY), name)
    }
}

/// Runs the user's Shortcuts (e.g. one that turns a Focus mode on).
enum ShortcutsRunner {
    private static let tool = "/usr/bin/shortcuts"
    private static let lock = NSLock()
    private static var cache: [String]?

    /// Names of the user's shortcuts (`shortcuts list`). Cached after the first successful call;
    /// the first call blocks for at most a few seconds, so call it off the main thread when possible.
    static func list() -> [String] {
        lock.lock()
        let cached = cache
        lock.unlock()
        if let cached { return cached }

        guard let output = capture(arguments: ["list"], timeout: 5) else { return [] }
        let names = output.split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        lock.lock()
        cache = names
        lock.unlock()
        return names
    }

    /// Forgets the cached list (e.g. when the settings open, so new shortcuts show up).
    static func invalidateCache() {
        lock.lock()
        cache = nil
        lock.unlock()
    }

    /// Starts the shortcut and returns immediately. `input` reaches it as a text file.
    static func run(_ name: String, input: String? = nil) {
        guard !name.isEmpty, FileManager.default.isExecutableFile(atPath: tool) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = ["run", name]
        if let input {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("lamba-shortcut-\(UUID().uuidString).txt")
            guard (try? input.write(to: file, atomically: true, encoding: .utf8)) != nil else { return }
            process.arguments = ["run", name, "--input-path", file.path]
            process.terminationHandler = { _ in try? FileManager.default.removeItem(at: file) }
        }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try? process.run()
    }

    private static func capture(arguments: [String], timeout: TimeInterval) -> String? {
        guard FileManager.default.isExecutableFile(atPath: tool) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }

        var data = Data()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            data = pipe.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            return nil
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// Microphone input volume. "Muted" means input volume 0; the previous level is restored on unmute.
enum Microphone {
    private static let savedKey = "microphoneVolumeBeforeMute"
    /// Serial, so a read asked for after a change sees it.
    private static let queue = DispatchQueue(label: "dev.hamur.lamba.microphone", qos: .userInitiated)

    /// Blocking.
    private static var inputVolume: Int? {
        OSAScript.output("input volume of (get volume settings)").flatMap(InputVolume.parse)
    }

    /// Passes `nil` when the input has no volume to mute. Calls back on the main thread.
    static func readMuted(_ completion: @escaping (Bool?) -> Void) {
        queue.async {
            let muted = inputVolume.map { $0 == 0 }
            DispatchQueue.main.async { completion(muted) }
        }
    }

    static func setMuted(_ muted: Bool) {
        queue.async {
            if muted {
                if let volume = inputVolume, volume > 0 {
                    UserDefaults.standard.set(volume, forKey: savedKey)
                }
                OSAScript.run("set volume input volume 0")
            } else {
                let saved = UserDefaults.standard.integer(forKey: savedKey)
                OSAScript.run("set volume input volume \(InputVolume.restored(saved: saved))")
            }
        }
    }
}

/// Keeps the Mac (and display) awake while on.
enum KeepAwake {
    private static var assertion: IOPMAssertionID = 0
    private static var active = false

    static var isOn: Bool { active }

    static func set(_ on: Bool) {
        guard on != active else { return }
        if on {
            var id = IOPMAssertionID(0)
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn), "Lamba keep awake" as CFString, &id)
            if result == kIOReturnSuccess {
                assertion = id
                active = true
            }
        } else {
            IOPMAssertionRelease(assertion)
            assertion = 0
            active = false
        }
    }
}
