import AppKit
import Foundation
import LambaCore

/// Executes requests coming from the CLI / MCP server. Must be called on the main thread.
final class RequestRouter {
    private let light: LightController
    private let pomodoro: PomodoroController
    private let activity: ActivityTracker
    private let agents: AgentMonitor
    private let shelf: ShelfModel
    /// Background SSH tunnels; requests through them are matched to the user's terminal.
    weak var tunnels: SSHTunnels?

    init(light: LightController, pomodoro: PomodoroController, activity: ActivityTracker, agents: AgentMonitor, shelf: ShelfModel) {
        self.shelf = shelf
        self.light = light
        self.pomodoro = pomodoro
        self.activity = activity
        self.agents = agents
        agents.onReminder = { [weak self] in self?.signal(.orange, times: 3) }
        light.onHoldExpired = { [weak light, weak pomodoro] original in
            if original.returnsToPomodoro, let pomodoro, pomodoro.isRunning {
                pomodoro.reclaimLight()
            } else {
                light?.set(original.mode)
            }
        }
    }

    var status: AppStatus {
        AppStatus(light: light.mode.name, pomodoro: pomodoro.snapshot, lightSecondsLeft: light.holdSecondsLeft)
    }

    func handle(_ data: Data) -> Data {
        let response: AppResponse
        if let request = try? Wire.decode(AppRequest.self, from: data) {
            response = handle(request)
        } else {
            response = .failure("Malformed request.")
        }
        return (try? Wire.encode(response)) ?? Data()
    }

    /// Like `handle(_:)`, but permission requests answer later, when the user decides in the Dock.
    func handle(_ data: Data, peer: UnixPeer, reply: @escaping (Data) -> Void) {
        guard var request = try? Wire.decode(AppRequest.self, from: data) else { return reply(handle(data)) }
        if isRemote(peer.pid), !request.isAllowedFromRemote {
            let response = AppResponse.failure("Other machines can only report their coding agents.")
            return reply((try? Wire.encode(response)) ?? Data())
        }
        request = fillingHost(of: request, peer: peer.pid)
        guard case let .permission(session, detail, host) = request else {
            let response = handle(request)
            return reply((try? Wire.encode(response)) ?? Data())
        }
        signal(.orange, times: 3)
        let prompt = agents.requestPermission(session: session, detail: detail, host: host) { [weak self] decision in
            let response = AppResponse(ok: true, status: self?.status, decision: decision)
            reply((try? Wire.encode(response)) ?? Data())
        }
        // Answered or cancelled in the terminal: the hook goes away, and so should the prompt.
        guard let prompt else { return }
        peer.onDisconnect { [weak agents] in
            DispatchQueue.main.async { agents?.resolve(prompt, .ask) }
        }
    }

    /// Requests from an `ssh` process come from another machine: Lamba's own tunnels, and also one
    /// left over from before a crash or a forward the user set up. A peer that can't be identified
    /// has already hung up, as an `ssh` relaying a remote sender may have.
    private func isRemote(_ pid: Int32?) -> Bool {
        guard let pid else { return true }
        if tunnels?.hostsByPID[pid] != nil { return true }
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return true }
        return (String(cString: path) as NSString).lastPathComponent == "ssh"
    }

    func handle(_ request: AppRequest) -> AppResponse {
        let message: String?
        switch request {
        case let .set(state):
            setManually(.solid(state))
            message = "Light set to \(state.rawValue)."

        case let .setTimed(state, seconds):
            guard DurationText.range.contains(seconds) else {
                return .failure("A timed light lasts from 1 second to 24 hours.", status: status)
            }
            setTimed(.solid(state), seconds: seconds)
            message = "Light set to \(state.rawValue) for \(DurationText.clock(Int(seconds.rounded(.up))))."

        case .alternate:
            setManually(.pattern(.alternate))
            message = "Light alternating green/orange."

        case let .flash(color, times):
            guard LightState.flashColors.contains(color) else {
                return .failure("Flash color must be green or orange.", status: status)
            }
            signal(color, times: times)
            message = "Flashing \(color.rawValue)."

        case let .pomodoro(action, settings):
            // Stopping nothing would still reset a light the user chose.
            guard action == .start || pomodoro.isRunning else {
                return .failure("No Pomodoro is running.", status: status)
            }
            message = handlePomodoro(action, settings: settings)

        case let .pomodoroStart(work, rest):
            pomodoro.start(settings: Preferences.settings(for: Preferences.defaultPreset).overriding(work: work, rest: rest))
            message = "Pomodoro started."

        case .status:
            message = nil

        case let .vibrate(times):
            Haptics.shared.pulse(times: times)
            message = "Vibrating."

        case let .permission(session, detail, host):
            // Answered asynchronously through `handle(_:reply:)`; reaching here means no reply path.
            agents.record(.waiting, session: session, detail: detail, host: host)
            message = "Permission requests need a waiting client."

        case let .agent(event, session, detail, host):
            let recorded = agents.record(event, session: session, detail: detail, host: host)
            switch event {
            case .working: break
            case .waiting where recorded: signal(.orange, times: 5)
            case .waiting: break
            case .done: signal(.green, times: 3)
            }
            message = "Agent \(event.rawValue)."

        case let .shelf(paths):
            // Relative paths would resolve against the app's directory, not the caller's.
            let files = paths.filter { $0.hasPrefix("/") && FileManager.default.fileExists(atPath: $0) }
            guard !files.isEmpty else { return .failure("None of these files exist.", status: status) }
            message = shelfMessage(added: shelf.add(files.map { URL(fileURLWithPath: $0) }))

        case let .report(days):
            return AppResponse(ok: true, status: status, report: activity.report(days: days))
        }

        // Only commands about the light fail with it; everything else works without the LED.
        switch request {
        case .set, .setTimed, .alternate, .flash:
            if let error = light.lastError { return .failure(error, status: status) }
        default:
            break
        }
        return .success(message, status: status)
    }

    private func shelfMessage(added: Int) -> String {
        var message = "Added \(added) \(added == 1 ? "file" : "files") to the shelf."
        if !Preferences.dockEnabled {
            message += " They will appear when the Dock is turned on."
        } else if Preferences.dockStyle == DockStyle.classic.rawValue {
            message += " The classic Dock has no shelf; they will appear in the strip or islands style."
        }
        return message
    }

    /// Requests from remote machines (through an SSH-forwarded socket) can't know where they run
    /// on this Mac; the connecting process — the local `ssh` client — tells: its app and tab.
    /// Through Lamba's own background tunnel, the user's interactive `ssh <host>` is used instead.
    func fillingHost(of request: AppRequest, peer: Int32?) -> AppRequest {
        func resolve(_ host: AgentHost?) -> AgentHost? {
            guard host == nil || host?.pid == 0, let peer else { return host }
            var local: AgentHost?
            var machine = host?.machine
            if let alias = tunnels?.hostsByPID[peer] {
                machine = alias
                local = tunnels?.interactiveSession(for: alias)
            } else {
                let chain = ProcessTree.ancestors(of: peer)
                if let app = chain.first(where: { RunningApps.isRegularApp($0.pid) }) {
                    local = AgentHost(pid: app.pid, tty: chain.first { $0.tty != nil }?.tty)
                }
            }
            return AgentHost(pid: local?.pid ?? 0, tty: local?.tty, folder: host?.folder, name: host?.name, machine: machine)
        }
        switch request {
        case let .agent(event, session, detail, host):
            return .agent(event: event, session: session, detail: detail, host: resolve(host))
        case let .permission(session, detail, host):
            return .permission(session: session, detail: detail, host: resolve(host))
        default:
            return request
        }
    }

    /// Flashes the LED and vibrates, as configured.
    private func signal(_ color: LightState, times: Int) {
        light.flash(.flash(color, times: times))
        activity.flashed(color)
        if Preferences.haptics { Haptics.shared.pulse() }
    }

    /// A manual light choice ends a running Pomodoro, so the two never fight over the LED.
    func setManually(_ mode: LightMode) {
        light.endHold()
        // A Pomodoro keeps running; it just stops driving the LED.
        if pomodoro.isRunning { pomodoro.releaseLight() }
        light.set(mode)
    }

    /// Like a manual choice, but what was there comes back after `seconds`.
    private func setTimed(_ mode: LightMode, seconds: TimeInterval) {
        let fromPomodoro = pomodoro.isRunning && pomodoro.drivesLight
        light.set(mode, for: seconds) {
            LightController.HeldFrom(
                mode: fromPomodoro ? pomodoro.lightBeforeStart ?? .solid(.system) : light.mode,
                returnsToPomodoro: fromPomodoro)
        }
        if fromPomodoro { pomodoro.lendLight() }
    }

    private func handlePomodoro(_ action: PomodoroAction, settings: PomodoroSettings?) -> String {
        switch action {
        case .start:
            // Older CLI and MCP processes send lengths only; the rest comes from Settings.
            pomodoro.start(settings: settings.map(Preferences.applyingUserChoices)
                ?? Preferences.settings(for: Preferences.defaultPreset))
            return "Pomodoro started."
        case .pause:
            pomodoro.pause()
            return "Pomodoro paused."
        case .resume:
            pomodoro.resume()
            return "Pomodoro resumed."
        case .skip:
            pomodoro.skip()
            return "Skipped to the next phase."
        case .stop:
            pomodoro.stop()
            return "Pomodoro stopped."
        }
    }
}
