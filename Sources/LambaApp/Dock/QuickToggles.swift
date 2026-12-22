import AppKit
import SwiftUI

extension L10n {
    static let togglesButton = tr("toggles.button")
    static let togglesDND = tr("toggles.dnd")
    static let togglesDNDNoShortcut = tr("toggles.dnd.noShortcut")
    static let togglesKeepAwake = tr("toggles.keepAwake")
    static let togglesDarkMode = tr("toggles.darkMode")
    static let togglesMic = tr("toggles.mic")
    static let togglesOn = tr("toggles.on")
    static let togglesOff = tr("toggles.off")
    static let togglesMuted = tr("toggles.muted")
    static let togglesNoSleep = tr("toggles.noSleep")
    static let togglesNoSleepOn = tr("toggles.noSleep.on")
}

extension Preferences.Key {
    static let dndShortcutOn = "dndShortcutOn"
    static let dndShortcutOff = "dndShortcutOff"
    /// What the toggle last did: macOS has no public API to ask whether a Focus is on.
    static let dndOn = "dndOn"
}

/// Keep awake, never sleep, dark mode, microphone, Do Not Disturb.
final class QuickToggles: ObservableObject {
    @Published var keepAwake = false
    @Published var sleepDisabled = false
    @Published var darkMode = false
    /// `nil`: the input device has no volume control, or it hasn't been read yet.
    @Published var micMuted: Bool? = QuickToggles.lastMicMuted
    /// Seeds new instances (the panel makes one each time), so the tile doesn't flicker.
    private static var lastMicMuted: Bool?
    /// Only the newest read counts: an older one may predate a toggle.
    private var micRead = 0
    @Published private(set) var dnd = false
    /// Both shortcuts are chosen in Settings, or Lamba's own one is installed.
    @Published private(set) var dndAvailable = false
    private var dndSetup: Timer?

    init() {
        refresh()
    }

    func refresh() {
        darkMode = SystemAppearance.isDark
        readMic()
        keepAwake = KeepAwake.isOn
        let defaults = UserDefaults.standard
        dnd = defaults.bool(forKey: Preferences.Key.dndOn)
        dndAvailable = DNDShortcut.isCustom || DNDShortcut.wasInstalled
        if !DNDShortcut.isCustom { checkDND() }
        objectWillChange.send()
        SystemSleep.read { [weak self] in self?.sleepDisabled = $0 }
    }

    /// `pmset disablesleep` through the root helper; the real state is read back afterwards.
    func toggleSleepDisabled() {
        sleepDisabled.toggle()
        try? SystemSleep.set(disabled: sleepDisabled)
        SystemSleep.read { [weak self] in self?.sleepDisabled = $0 }
    }


    func toggleKeepAwake() {
        keepAwake.toggle()
        KeepAwake.set(keepAwake)
    }

    func toggleDarkMode() {
        darkMode.toggle()
        SystemAppearance.setDark(darkMode)
    }

    func toggleMic() {
        guard let muted = micMuted else { return }
        micMuted = !muted
        Self.lastMicMuted = !muted
        Microphone.setMuted(!muted)
        readMic()
    }

    /// Off the main thread: `refresh` also runs while SwiftUI builds the panel.
    private func readMic() {
        micRead += 1
        let read = micRead
        Microphone.readMuted { [weak self] muted in
            guard let self, read == self.micRead else { return }
            self.micMuted = muted
            Self.lastMicMuted = muted
        }
    }

    func toggleDND() {
        guard dndAvailable else { return setUpDND() }
        dnd.toggle()
        UserDefaults.standard.set(dnd, forKey: Preferences.Key.dndOn)
        DNDShortcut.run(on: dnd)
    }

    /// Opens the shortcut for the user to add, and watches for it for two minutes.
    private func setUpDND() {
        DNDShortcut.install()
        dndSetup?.invalidate()
        let end = Date().addingTimeInterval(120)
        dndSetup = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            guard let self, !self.dndAvailable, Date() < end else { return timer.invalidate() }
            self.checkDND()
        }
    }

    private func checkDND() {
        DNDShortcut.check { [weak self] installed in
            guard let self, self.dndAvailable != installed, !DNDShortcut.isCustom else { return }
            self.dndAvailable = installed
        }
    }
}

/// The shortcut behind the Do Not Disturb toggle: macOS has no public API to turn a Focus on.
///
/// Lamba brings one (`scripts/dnd-shortcut.py`) that the user adds with one click. Two shortcuts
/// chosen in Settings replace it, e.g. for another Focus.
enum DNDShortcut {
    /// Also the file's name: Shortcuts names an added shortcut after its file.
    private static let name = "Lamba DND"
    private static let installedKey = "dndShortcutInstalled"

    private static func chosen(_ key: String) -> String { UserDefaults.standard.string(forKey: key) ?? "" }

    static var isCustom: Bool {
        !chosen(Preferences.Key.dndShortcutOn).isEmpty && !chosen(Preferences.Key.dndShortcutOff).isEmpty
    }

    /// As of the last `check`.
    static var wasInstalled: Bool { UserDefaults.standard.bool(forKey: installedKey) }

    static func check(_ completion: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            ShortcutsRunner.invalidateCache()
            let installed = ShortcutsRunner.list().contains(name)
            DispatchQueue.main.async {
                if wasInstalled != installed { UserDefaults.standard.set(installed, forKey: installedKey) }
                completion(installed)
            }
        }
    }

    /// Shows it in the Shortcuts app, where the user confirms with "Add Shortcut".
    static func install() {
        guard let file = Bundle.main.url(forResource: name, withExtension: "shortcut") else { return }
        DockPopover.shared.close()
        NSWorkspace.shared.open(file)
    }

    static func run(on: Bool) {
        if isCustom {
            ShortcutsRunner.run(chosen(on ? Preferences.Key.dndShortcutOn : Preferences.Key.dndShortcutOff))
        } else {
            ShortcutsRunner.run(name, input: on ? "on" : "off")
        }
    }
}

/// Settings section for the two shortcuts the Do Not Disturb toggle runs.
struct DNDShortcutSettings: View {
    @AppStorage(Preferences.Key.dndShortcutOn) private var on = ""
    @AppStorage(Preferences.Key.dndShortcutOff) private var off = ""
    @State private var isInstalled = DNDShortcut.wasInstalled

    private var setupRow: some View {
        LabeledContent(L10n.ctxDndOwn) {
            if isInstalled {
                Label(L10n.ctxDndReady, systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
            } else {
                Button(L10n.ctxDndSetup, action: DNDShortcut.install)
            }
        }
    }

    private func check() { DNDShortcut.check { isInstalled = $0 } }

    var body: some View {
        Section {
            setupRow
                .onAppear(perform: check)
                .onWindowBecomesKey(hosting: SettingsView.self, perform: check)
            LabeledContent(L10n.ctxDndOn) { ShortcutPicker(selection: $on) }
            LabeledContent(L10n.ctxDndOff) { ShortcutPicker(selection: $off) }
        } header: {
            Text(L10n.ctxDndTitle)
        } footer: {
            Text(L10n.ctxDndFooter).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}

/// The toggles button in the right island (sliders icon, 40×40); opens a 2×2 toggle grid popover.
struct QuickTogglesButton: View {
    @ObservedObject var toggles: QuickToggles
    @State private var frame: CGRect = .zero

    var body: some View {
        Button {
            toggles.refresh()
            DockPopover.shared.toggle(id: "toggles", anchor: frame) { TogglesPopover(toggles: toggles) }
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 40, height: 40)
                .background(Circle().fill(Color.white.opacity(0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.togglesButton)
        .frame(maxHeight: .infinity)
        .modifier(AnchorReader(frame: $frame))
    }
}

private struct TogglesPopover: View {
    @ObservedObject var toggles: QuickToggles

    var body: some View {
        let columns = Array(repeating: GridItem(.fixed(104), spacing: 8), count: 2)
        LazyVGrid(columns: columns, spacing: 8) {
            tile("cup.and.saucer.fill", L10n.togglesKeepAwake, toggles.keepAwake ? L10n.togglesOn : L10n.togglesOff,
                 on: toggles.keepAwake, tint: Theme.orange, action: toggles.toggleKeepAwake)
            tile("moon.zzz.fill", L10n.togglesNoSleep, toggles.sleepDisabled ? L10n.togglesNoSleepOn : L10n.togglesOff,
                 on: toggles.sleepDisabled, tint: .blue, action: toggles.toggleSleepDisabled)
            tile("circle.lefthalf.filled", L10n.togglesDarkMode, toggles.darkMode ? L10n.togglesOn : L10n.togglesOff,
                 on: toggles.darkMode, tint: .purple, action: toggles.toggleDarkMode)
            micTile
            dndTile
        }
        .padding(10)
    }

    private var micTile: some View {
        let muted = toggles.micMuted == true
        let state = toggles.micMuted == nil ? L10n.togglesMicUnavailable : muted ? L10n.togglesMuted : L10n.togglesOn
        return tile(muted ? "mic.slash.fill" : "mic.fill", L10n.togglesMic, state, on: muted, tint: .red, action: toggles.toggleMic)
            .disabled(toggles.micMuted == nil)
    }

    private var dndTile: some View {
        let state = !toggles.dndAvailable ? L10n.togglesDNDNoShortcut : toggles.dnd ? L10n.togglesOn : L10n.togglesOff
        return tile("moon.fill", L10n.togglesDND, state, on: toggles.dndAvailable && toggles.dnd, tint: .indigo, action: toggles.toggleDND)
    }

    private func tile(_ symbol: String, _ title: String, _ state: String, on: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(on ? tint : .secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 12, weight: .semibold))
                    Text(state).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .leading)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(on ? tint.opacity(0.22) : Color.white.opacity(0.07)))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(state)")
    }
}
