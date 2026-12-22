import AppKit
import Combine
import LambaCore
import SwiftUI

extension L10n {
    static func islandContext(_ name: String) -> String { format("islands.context", name) }
    static let islandContextHelp = tr("islands.contextHelp")
    static let islandTime = tr("islands.time")
    static let islandDevices = tr("islands.devices")
}

extension ContextEngine {
    /// The context color to wash the Dock with, if the current context asks for it.
    var dockTint: Color? {
        guard let current, current.look.tintDock else { return nil }
        return Color(nsColor: current.color.color)
    }

    /// One context needs no switcher.
    var showsChip: Bool { contexts.count > 1 && current != nil }
}

enum IslandMetrics {
    static let height: CGFloat = 52
    static let radius: CGFloat = 16
    static let gap: CGFloat = 10
    static let tile: CGFloat = 40
}

/// The "islands" style: separate floating islands in a row.
///
/// `[ time ] [ Claude ] [ live ] [ context ] [ shelf · tiles · toggles ]`
///
/// Unlike the strip it follows the system appearance, and each island grows on its own.
struct IslandsDockView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var contexts: ContextEngine
    let shelf: ShelfModel
    let toggles: QuickToggles
    @ObservedObject var meetings: MeetingMonitor
    @ObservedObject var nowPlaying: NowPlayingMonitor

    @AppStorage(Preferences.Key.dockDownloads) private var showDownloads = true
    @AppStorage(Preferences.Key.dockClipboard) private var showClipboard = true
    @AppStorage(Preferences.Key.dockConvert) private var showConvert = true
    @AppStorage(Preferences.Key.dockSystemStatus) private var showSystem = true

    private var tint: Color? { contexts.dockTint }

    private var hasLiveItems: Bool {
        LiveItems.hasContent(model: model, meetings: meetings, nowPlaying: nowPlaying, contexts: contexts)
    }

    var body: some View {
        HStack(spacing: IslandMetrics.gap) {
            ClockPill(model: model)
            AgentBubble(model: model)
            if hasLiveItems {
                HStack(spacing: 6) { LiveItems(model: model, meetings: meetings, nowPlaying: nowPlaying, contexts: contexts) }
                    .modifier(IslandBackground(tint: tint))
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
            if contexts.showsChip {
                ContextChip(contexts: contexts).modifier(IslandBackground(tint: tint))
            }
            tools
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.85), value: hasLiveItems)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: model.announcement?.id)
        .animation(.easeInOut(duration: 0.3), value: contexts.current?.id)
    }

    private var tools: some View {
        HStack(spacing: 4) {
            ShelfTile(shelf: shelf)
            if showSystem { SystemStatusTile() }
            if showClipboard { ClipboardTile() }
            if showConvert { ConvertTile(acceptsDrop: false) }
            if showDownloads { DownloadsTile(shelf: shelf) }
            QuickTogglesButton(toggles: toggles)
        }
        .modifier(IslandBackground(tint: tint))
        .shelfDropTarget(shelf)
    }
}

// MARK: - Context

/// The active context; a click lists the others.
struct ContextChip: View {
    @ObservedObject var contexts: ContextEngine
    @State private var frame: CGRect = .zero

    var body: some View {
        if let context = contexts.current { chip(for: context) }
    }

    private func chip(for context: DockContext) -> some View {
        HStack(spacing: 5) {
            Circle().fill(Color(nsColor: context.color.color)).frame(width: 7, height: 7)
            Text(context.name)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
        .contentShape(Capsule())
        .modifier(AnchorReader(frame: $frame))
        .onTapGesture(perform: showContexts)
        .help(L10n.islandContextHelp)
        .accessibilityButton(L10n.islandContext(context.name), action: showContexts)
    }

    private func showContexts() {
        DockPopover.shared.toggle(id: "contexts", anchor: frame) { ContextList(contexts: contexts) }
    }
}

private struct ContextList: View {
    @ObservedObject var contexts: ContextEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(contexts.contexts) { context in
                Button {
                    DockPopover.shared.close()
                    contexts.select(context.id)
                } label: {
                    row(for: context)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(8)
        .frame(width: 200)
    }

    private func row(for context: DockContext) -> some View {
        HStack(spacing: 8) {
            Circle().fill(Color(nsColor: context.color.color)).frame(width: 8, height: 8)
            Text(context.name).font(.system(size: 12.5)).lineLimit(1)
            Spacer(minLength: 0)
            if context.id == contexts.current?.id {
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .contentShape(Rectangle())
    }
}

// MARK: - Island chrome

/// Height, radius, blur, hairline and shadow of an island; optionally washed with the context color.
private struct IslandBackground: ViewModifier {
    let tint: Color?

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: IslandMetrics.radius, style: .continuous)
        content
            .padding(.horizontal, 6)
            .padding(.vertical, (IslandMetrics.height - IslandMetrics.tile) / 2)
            .frame(height: IslandMetrics.height)
            .background {
                ZStack {
                    VisualEffect(material: .popover).clipShape(shape)
                    if let tint { shape.fill(tint.opacity(0.1)) }
                    shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                }
                .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
            }
    }
}

// MARK: - Time island

/// One small pill: the Lamba module (LED / Pomodoro), Claude, and the time. Battery shows only when it matters (low, or a low accessory).
/// Click the LED to start/pause Pomodoro; click the time for date, batteries and devices.
/// The clock is the Pomodoro: tap it to start a focus session; while one runs the same pill
/// shows the time left with a progress ring around the light (tap to pause, right-click for more).
private struct ClockPill: View {
    @ObservedObject var model: AppModel
    @State private var devices = DeviceBatteries.read()
    @State private var frame: CGRect = .zero
    private let timer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    private var lowBattery: DeviceBattery? {
        devices.first { $0.kind == .mac && $0.isLow } ?? devices.first { $0.kind != .mac && $0.isLow }
    }

    private var phaseColor: Color? {
        model.pomodoro.map { Theme.color(for: $0.phase) }
    }

    var body: some View {
        HStack(spacing: 9) {
            ring
            TimelineView(.periodic(from: .now, by: 15)) { context in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let pomodoro = model.pomodoro {
                        Text(pomodoro.isWaiting == true ? L10n.resumeTitle(pomodoro) : pomodoro.formattedRemaining)
                            .font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(pomodoro.isPaused ? .secondary : .primary)
                        Text(clock(at: context.date))
                            .font(.system(size: 11, weight: .medium, design: .rounded).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    } else {
                        Text(clock(at: context.date))
                            .font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
                    }
                }
            }
            if let lowBattery {
                Text("\(lowBattery.percent)%")
                    .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Theme.orange)
                    .accessibilityLabel("\(lowBattery.name): \(lowBattery.percent)%")
            }
        }
        .lineLimit(1)
        .padding(.leading, 10)
        .padding(.trailing, 16)
        .frame(height: IslandMetrics.height)
        .background { GlassShape(shape: Capsule(style: .continuous), tint: phaseColor) }
        .contentShape(Capsule())
        .modifier(AnchorReader(frame: $frame))
        .onTapGesture(perform: model.togglePomodoro)
        .contextMenu {
            LambaMenu(model: model)
            Divider()
            Button(L10n.islandDevices) {
                reload()
                DockPopover.shared.toggle(id: "status", anchor: frame) { StatusDetails(devices: devices) }
            }
        }
        .help(model.pomodoro == nil ? L10n.pomodoroStartMenu : L10n.dockLambaHelp)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(L10n.islandTime)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.pomodoro == nil)
        .animation(.easeInOut(duration: 0.25), value: model.pomodoro?.isPaused)
        .onReceive(timer) { _ in reload() }
        .onChange(of: model.chargeState) { _ in reload() }
    }

    /// The MagSafe light in the middle; a Pomodoro draws its progress around it.
    private var ring: some View {
        ZStack {
            Circle().strokeBorder(Color.primary.opacity(model.pomodoro == nil ? 0 : 0.12), lineWidth: 2.5)
            if let pomodoro = model.pomodoro, let color = phaseColor {
                Circle()
                    .trim(from: 0, to: model.pomodoroProgress)
                    .stroke(color.opacity(pomodoro.isPaused ? 0.45 : 1), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(1.25)
                    .animation(.linear(duration: 1), value: model.pomodoroProgress)
                if pomodoro.isPaused {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 8, weight: .black))
                        .foregroundStyle(.secondary)
                } else {
                    LEDView(appearance: LightAppearance(mode: .solid(model.visibleLight)), size: 9)
                }
            } else {
                LEDView(appearance: LightAppearance(mode: .solid(model.visibleLight)), size: 10)
            }
        }
        .frame(width: 24, height: 24)
    }

    /// The time, following the system's 12/24-hour setting.
    private func clock(at date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    private func reload() {
        let new = DeviceBatteries.read()
        if new != devices { devices = new }
    }
}

/// Claude in its own small round bubble next to the clock.
private struct AgentBubble: View {
    @ObservedObject var model: AppModel

    var body: some View {
        AgentIcon(model: model)
            .frame(width: 40, height: 40)
            .frame(width: IslandMetrics.height, height: IslandMetrics.height)
            .background { GlassShape(shape: Circle(), tint: nil) }
    }
}

/// The frosted look of the islands, for any shape.
private struct GlassShape<S: InsettableShape>: View {
    let shape: S
    let tint: Color?

    var body: some View {
        ZStack {
            VisualEffect(material: .popover).clipShape(shape)
            if let tint { shape.fill(tint.opacity(0.14)) }
            shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
        }
        .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
    }
}

/// "82%" with a level glyph; orange when low, a green bolt while charging.
private struct MacBattery: View {
    let device: DeviceBattery

    private var symbol: String {
        if device.isCharging { return "battery.100.bolt" }
        switch device.percent {
        case 88...: return "battery.100"
        case 63...: return "battery.75"
        case 38...: return "battery.50"
        case 13...: return "battery.25"
        default: return "battery.0"
        }
    }

    private var accent: Color {
        if device.isCharging { return Theme.green }
        return device.isLow ? Theme.orange : .secondary
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(accent)
            Text("\(device.percent)%")
                .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(device.isLow ? Theme.orange : .primary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(device.name): \(device.percent)%")
    }
}
