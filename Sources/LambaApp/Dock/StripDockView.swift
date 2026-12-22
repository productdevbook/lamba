import AppKit
import Combine
import LambaCore
import SwiftUI

enum StripMetrics {
    static let height: CGFloat = 56
    static let inset: CGFloat = 8
}

/// The "strip" style: one floating bar made of modules.
///
/// `[ Lamba status · Claude · live items | context · system · shelf · clock · tiles · toggles ]`
struct StripDockView: View {
    @ObservedObject var model: AppModel
    let meetings: MeetingMonitor
    let nowPlaying: NowPlayingMonitor
    @ObservedObject var contexts: ContextEngine
    @ObservedObject var shelf: ShelfModel
    let toggles: QuickToggles

    @AppStorage(Preferences.Key.dockDownloads) private var showDownloads = true
    @AppStorage(Preferences.Key.dockClipboard) private var showClipboard = true
    @AppStorage(Preferences.Key.dockConvert) private var showConvert = true
    @AppStorage(Preferences.Key.dockSystemStatus) private var showSystem = true

    var body: some View {
        modules
            .padding(StripMetrics.inset)
            .frame(height: StripMetrics.height)
            .background(background)
            .environment(\.colorScheme, .dark)
            .animation(.spring(response: 0.38, dampingFraction: 0.85), value: contexts.lastSwitch)
            .animation(.easeInOut(duration: 0.3), value: contexts.current?.id)
            .animation(.spring(response: 0.32, dampingFraction: 0.82), value: shelf.items.count)
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: model.announcement?.id)
    }

    private var modules: some View {
        HStack(spacing: 6) {
            LambaModule(model: model)
            LiveCapsules(model: model, meetings: meetings, nowPlaying: nowPlaying, contexts: contexts)
            ModuleDivider()
            if contexts.showsChip { ContextChip(contexts: contexts) }
            if showSystem { SystemStatusTile(onDark: true) }
            fileTiles
        }
    }

    /// Files dropped anywhere on these go to the shelf or the converter.
    private var fileTiles: some View {
        HStack(spacing: 6) {
            ShelfTile(shelf: shelf)
            StatusModule(chargeState: model.chargeState)
            if showClipboard { ClipboardTile(onDark: true) }
            if showConvert { ConvertTile(onDark: true, acceptsDrop: false) }
            if showDownloads { DownloadsTile(shelf: shelf, onDark: true) }
            QuickTogglesButton(toggles: toggles)
        }
        // The tiles are only as tall as the strip's inner height; the zones need a little more.
        .shelfDropTarget(shelf, zoneOutset: StripMetrics.inset - 2)
    }

    private var background: some View {
        let shape = Capsule(style: .continuous)
        return ZStack {
            VisualEffect().clipShape(shape)
            shape.fill(Color.black.opacity(0.25))
            if let tint = contexts.dockTint { shape.fill(tint.opacity(0.14)) }
            // A soft wash of the LED color from the left, where the Lamba module sits.
            shape.fill(LinearGradient(colors: [ledColor.opacity(0.22), .clear], startPoint: .leading, endPoint: .init(x: 0.45, y: 0.5)))
            shape.strokeBorder(
                LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.06)], startPoint: .top, endPoint: .bottom),
                lineWidth: 0.75
            )
        }
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
    }

    private var ledColor: Color { LambaModule.color(for: model.visibleLight) ?? .clear }
}

// MARK: - Lamba module

/// LED, current light or Pomodoro phase, and a long progress fill for the running session.
struct LambaModule: View {
    @ObservedObject var model: AppModel
    @State private var isHovered = false

    var body: some View {
        Group {
            if model.pomodoro != nil { expanded } else { compact }
        }
        .frame(maxHeight: .infinity)
        .background(progressFill)
        .background(Capsule(style: .continuous).fill(Color.primary.opacity(isHovered ? 0.12 : 0.07)))
        .clipShape(Capsule(style: .continuous))
        .contentShape(Capsule())
        .onHover { isHovered = $0 }
        .onTapGesture(perform: model.togglePomodoro)
        .contextMenu { LambaMenu(model: model) }
        .help(L10n.dockLambaHelp)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.pomodoro == nil)
    }

    /// Idle: just the LED, as a round button.
    private var compact: some View {
        LEDView(appearance: LightAppearance(mode: .solid(model.visibleLight)), size: 12)
            .frame(width: StripMetrics.height - StripMetrics.inset * 2)
            .transition(.opacity)
    }

    /// While a Pomodoro runs: phase, time left and a progress fill across the whole module.
    private var expanded: some View {
        HStack(spacing: 10) {
            LEDView(appearance: LightAppearance(mode: .solid(model.visibleLight)), size: 12)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.secondary)
        }
        .padding(.leading, 10)
        .padding(.trailing, 14)
        .frame(width: 170)
        .transition(.opacity)
    }

    private var title: String {
        if let pomodoro = model.pomodoro { return L10n.phaseName(pomodoro.phase) }
        return L10n.appName + " · " + L10n.modeTitle(model.mode)
    }

    private var subtitle: String {
        if let pomodoro = model.pomodoro {
            if pomodoro.isWaiting == true { return L10n.resumeTitle(pomodoro) }
            return pomodoro.isPaused ? "\(pomodoro.formattedRemaining) · \(L10n.paused)" : pomodoro.formattedRemaining
        }
        return isHovered ? L10n.pomodoroStartMenu : L10n.dockCharge(model.chargeState)
    }

    private var symbol: String {
        guard let pomodoro = model.pomodoro else { return "play.fill" }
        return pomodoro.isPaused ? "play.fill" : "pause.fill"
    }

    @ViewBuilder
    private var progressFill: some View {
        if let pomodoro = model.pomodoro {
            GeometryReader { proxy in
                let color = Theme.color(for: pomodoro.phase)
                LinearGradient(colors: [color.opacity(0.15), color.opacity(0.45)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: proxy.size.width * model.pomodoroProgress)
                    .animation(.linear(duration: 1), value: model.pomodoroProgress)
            }
            .opacity(pomodoro.isPaused ? 0.5 : 1)
        }
    }

    static func color(for light: LightState) -> Color? {
        switch light {
        case .green: return Theme.green
        case .orange, .orangeBlinkSlow, .orangeBlinkFast: return Theme.orange
        case .off, .system: return nil
        }
    }
}

// MARK: - Info

/// The time, plus only the devices that need attention (low or charging).
/// Clicking opens a small panel with the date and every device's battery.
struct StatusModule: View {
    let chargeState: ChargeState
    @State private var devices = DeviceBatteries.read()
    @State private var frame: CGRect = .zero
    private let timer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    private var notable: [DeviceBattery] { devices.filter(\.needsAttention) }

    var body: some View {
        HStack(spacing: 12) {
            ForEach(notable) { BatteryReadout(device: $0) }
            if !notable.isEmpty {
                Capsule().fill(Color.white.opacity(0.14)).frame(width: 1, height: 20)
            }
            TimelineView(.periodic(from: .now, by: 15)) { context in
                Text(context.date.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 14)
        .frame(maxHeight: .infinity)
        .background(Capsule(style: .continuous).fill(Color.white.opacity(0.07)))
        .contentShape(Capsule())
        .modifier(AnchorReader(frame: $frame))
        .onTapGesture {
            reload()
            DockPopover.shared.toggle(id: "status", anchor: frame) { StatusDetails(devices: devices) }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: notable.map(\.id))
        .onReceive(timer) { _ in reload() }
        .onChange(of: chargeState) { _ in reload() }
    }

    private func reload() {
        let new = DeviceBatteries.read()
        if new != devices { devices = new }
    }
}

/// Date (opens Calendar) and a row per device.
struct StatusDetails: View {
    let devices: [DeviceBattery]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calendar.app"))
            } label: {
                HStack {
                    Text(Date().formatted(.dateTime.weekday(.wide).day().month(.wide).locale(L10n.locale)))
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Image(systemName: "calendar").foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if !devices.isEmpty {
                Divider()
                ForEach(devices) { device in
                    HStack(spacing: 10) {
                        Image(systemName: device.symbol)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        Text(device.name).font(.system(size: 12)).lineLimit(1)
                        Spacer(minLength: 12)
                        BatteryReadout(device: device)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 260)
    }
}

/// Device symbol and percent, with a level line underneath.
/// Low battery turns the number orange; charging shows a green bolt instead of the symbol.
struct BatteryReadout: View {
    let device: DeviceBattery

    private var isLow: Bool { device.percent <= 20 && !device.isCharging }
    private var accent: Color {
        if device.isCharging { return Theme.green }
        return isLow ? Theme.orange : .primary
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: device.isCharging ? "bolt.fill" : device.symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(device.isCharging ? Theme.green : .secondary)
                Text("\(device.percent)")
                    .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(accent)
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.14))
                    Capsule()
                        .fill(isLow || device.isCharging ? accent : Color.primary.opacity(0.7))
                        .frame(width: max(2, proxy.size.width * CGFloat(device.percent) / 100))
                }
            }
            .frame(height: 2)
        }
        .fixedSize(horizontal: true, vertical: false)
        .help("\(device.name): \(device.percent)%")
        .animation(.easeOut(duration: 0.3), value: device)
    }
}

struct ModuleDivider: View {
    var body: some View {
        Capsule()
            .fill(Color.white.opacity(0.14))
            .frame(width: 1, height: 26)
            .padding(.horizontal, 3)
    }
}

/// "web finished" — shows for a few seconds. Click opens the session's terminal.
struct FinishedBanner: View {
    let session: AgentSessionInfo
    let open: () -> Void

    private var title: String { session.name ?? session.host?.folder ?? L10n.agentSession }
    private var place: String {
        [session.host?.machine ?? L10n.agentThisMac, session.name != nil ? session.host?.folder : nil]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark")
                .font(.system(size: 9, weight: .heavy))
                .foregroundStyle(.black)
                .frame(width: 18, height: 18)
                .background(Circle().fill(Theme.green))
            Text(L10n.agentFinished(title))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text(place)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Capsule(style: .continuous).fill(LinearGradient(
            colors: [Theme.green.opacity(0.28), Theme.green.opacity(0.08)], startPoint: .leading, endPoint: .trailing
        )))
        .contentShape(Capsule())
        .onTapGesture(perform: open)
    }
}
