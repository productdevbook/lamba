import AppKit
import LambaCore
import SwiftUI

enum DockStyle: String, CaseIterable, Identifiable {
    /// Separate floating islands: time, Claude, live items, tools.
    case islands
    /// One floating strip of modules.
    case strip

    var id: String { rawValue }
}

/// State shared between the bar's window and its SwiftUI content.
final class DockLayout: ObservableObject {
    /// Transparent room around the bar in its window, for the shadow.
    static let shadowMargin: CGFloat = 32

    @Published var style: DockStyle = .strip
    /// The bar's own size, reported by the view; the window follows it.
    private(set) var size: CGSize = .zero
    var onResize: () -> Void = {}

    fileprivate func report(_ new: CGSize) {
        guard new != size, new.width > 0 else { return }
        size = new
        // Not from within SwiftUI's layout: this resizes the window.
        DispatchQueue.main.async { [weak self] in self?.onResize() }
    }
}

/// Right-click menu of the Lamba tile/module: Pomodoro controls and light modes.
struct LambaMenu: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if let pomodoro = model.pomodoro {
            Button(pomodoro.isPaused ? L10n.resumeTitle(pomodoro) : L10n.pomodoroPause, action: model.togglePomodoro)
            Button(L10n.pomodoroSkip, action: model.skipPomodoro)
            Button(L10n.pomodoroStop, action: model.stopPomodoro)
        } else {
            Button(L10n.pomodoroStartMenu, action: model.startPomodoro)
        }
        if model.isSupported {
            Divider()
            ForEach(Self.lights, id: \.1) { mode, title in
                Button(title) { model.select(mode) }
            }
        }
        Divider()
        Button(L10n.statistics + "…", action: model.openStatistics)
        Button(L10n.settings + "…", action: model.openSettings)
    }

    private static let lights: [(LightMode, String)] = [
        (.solid(.green), L10n.green),
        (.solid(.orange), L10n.orange),
        (.solid(.off), L10n.off),
        (.solid(.orangeBlinkSlow), L10n.modeTitle(.solid(.orangeBlinkSlow))),
        (.solid(.orangeBlinkFast), L10n.modeTitle(.solid(.orangeBlinkFast))),
        (.pattern(.alternate), L10n.modeTitle(.pattern(.alternate))),
        (.solid(.system), L10n.automatic),
    ]
}

/// Collects file URLs from a drop, then calls back on the main queue.
enum FileDrop {
    static func load(_ providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) {
        let group = DispatchGroup()
        var urls: [URL] = []
        let lock = NSLock()
        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    lock.lock()
                    urls.append(url)
                    lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            if !urls.isEmpty { completion(urls) }
        }
    }
}

struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) { view.material = material }
}

/// Picks the view for the chosen style, at its natural size.
struct DockRootView: View {
    @ObservedObject var layout: DockLayout
    let model: AppModel
    let contexts: ContextEngine
    let shelf: ShelfModel
    let toggles: QuickToggles
    let meetings: MeetingMonitor
    let nowPlaying: NowPlayingMonitor

    var body: some View {
        bar
            .fixedSize()
            .background(GeometryReader { proxy in
                Color.clear
                    .onAppear { layout.report(proxy.size) }
                    .onChange(of: proxy.size) { layout.report($0) }
            })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var bar: some View {
        switch layout.style {
        case .islands: IslandsDockView(model: model, contexts: contexts, shelf: shelf, toggles: toggles, meetings: meetings, nowPlaying: nowPlaying)
        case .strip: StripDockView(model: model, meetings: meetings, nowPlaying: nowPlaying, contexts: contexts, shelf: shelf, toggles: toggles)
        }
    }
}
