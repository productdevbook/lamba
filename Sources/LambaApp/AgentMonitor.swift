import Foundation
import LambaCore

struct AgentSessionInfo: Identifiable, Equatable {
    let state: AgentSessionState
    let host: AgentHost?
    /// The session's name (Claude Code's title for it), when known.
    let name: String?
    var id: String { state.id }
}

/// A tool call waiting for the user's answer in the Dock.
struct PermissionPrompt: Identifiable, Equatable {
    let id = UUID()
    let session: String?
    let detail: AgentDetail
    let host: AgentHost?
}

/// Holds coding-agent activity reported through `lamba agent …`, expires it over time,
/// and keeps permission requests until the user answers them in the Dock.
final class AgentMonitor {
    /// Just under the hook's own timeout, so the agent always gets an answer.
    static let permissionTimeout: TimeInterval = 580

    private var activity = AgentActivity()
    private var timer: Timer?
    /// What the expiry timer last saw: "done" fades after a few seconds without any session ending.
    private var expiringSummary: AgentSummary?
    private var pending: [(prompt: PermissionPrompt, reply: (PermissionDecision) -> Void)] = []
    var onChange: (() -> Void)?
    /// Something has waited for the user long enough to signal again.
    var onReminder: (() -> Void)?
    private var reminders = ReminderPolicy()
    private var reminderTimer: Timer?
    private var waitingSince: Date?
    /// Sessions whose permission request the user has settled. The agent may not report again until
    /// its next tool call, so they still read as waiting and must not be reminded about.
    private var answered: Set<String> = []
    /// App each session runs in, and the session that reported last.
    private var hosts: [String: AgentHost] = [:]
    private var lastSession: String?

    /// The app of the most recently active session.
    var host: AgentHost? { hosts[lastSession ?? "default"] }

    var summary: AgentSummary? { activity.summary(at: Date()) }

    /// Live sessions with where they run.
    var sessions: [AgentSessionInfo] {
        activity.sessions(at: Date()).map { state in
            let host = hosts[state.id]
            return AgentSessionInfo(state: state, host: host, name: host?.name)
        }
    }
    var prompt: PermissionPrompt? { pending.first?.prompt }
    /// A session finished its turn (for the Dock's announcement).
    var onFinish: ((AgentSessionInfo) -> Void)?

    /// Returns false when the event was ignored.
    @discardableResult
    func record(_ event: AgentEvent, session: String?, detail: AgentDetail?, host: AgentHost? = nil) -> Bool {
        // Claude Code's "waiting for your input" reminder arrives a while after a turn ends; the
        // session is finished, not asking for anything (permission prompts come mid-turn).
        if event == .waiting, sessions.first(where: { $0.id == (session ?? "default") })?.state.event == .done {
            return false
        }
        activity.record(event, session: session, detail: detail, at: Date())
        answered.remove(session ?? "default")
        if let host { remember(host, for: session) }
        lastSession = session ?? "default"
        // A new prompt or the end of the turn means the question was settled elsewhere
        // (answered in the terminal, or the turn was interrupted).
        if event == .done || (event == .working && detail == nil) {
            for item in pending where item.prompt.session == session { resolve(item.prompt.id, .ask) }
        }
        changed()
        if event == .done, let finished = sessions.first(where: { $0.id == (session ?? "default") }) {
            onFinish?(finished)
        }
        scheduleExpiry()
        return true
    }

    /// Returns the waiting prompt's id, or nil if it was answered right away.
    func requestPermission(session: String?, detail: AgentDetail, host: AgentHost?, reply: @escaping (PermissionDecision) -> Void) -> UUID? {
        if let host { remember(host, for: session) }
        if ["AskUserQuestion", "ExitPlanMode"].contains(detail.tool) {
            reply(.ask)
            return nil
        }
        let prompt = PermissionPrompt(session: session, detail: detail, host: host)
        pending.append((prompt, reply))
        changed()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.permissionTimeout) { [weak self] in
            self?.resolve(prompt.id, .ask, byUser: false)
        }
        return prompt.id
    }

    /// `byUser` is false when the request merely timed out and the terminal still asks.
    func resolve(_ id: UUID, _ decision: PermissionDecision, byUser: Bool = true) {
        guard let index = pending.firstIndex(where: { $0.prompt.id == id }) else { return }
        let item = pending.remove(at: index)
        item.reply(decision)
        if decision == .allow { activity.record(.working, session: item.prompt.session, detail: item.prompt.detail, at: Date()) }
        if byUser { answered.insert(item.prompt.session ?? "default") }
        changed()
    }

    private func changed() {
        updateReminder()
        onChange?()
    }

    /// Permission requests are held in `pending` without a waiting session, so both count.
    private var isWaiting: Bool {
        !pending.isEmpty || activity.sessions(at: Date()).contains { $0.event == .waiting && !answered.contains($0.id) }
    }

    /// Keeps a timer only while something waits; all of it shares one reminder.
    private func updateReminder() {
        let now = Date()
        if isWaiting {
            waitingSince = waitingSince ?? now
            startReminderTimer()
        } else {
            waitingSince = nil
            reminderTimer?.invalidate()
            reminderTimer = nil
        }
        reminders.interval = TimeInterval(Preferences.agentReminderMinutes * 60)
        if reminders.update(waitingSince: waitingSince, now: now) { onReminder?() }
    }

    private func startReminderTimer() {
        guard reminderTimer == nil else { return }
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.updateReminder() }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        reminderTimer = timer
    }

    /// Keeps a known name when a later report has none (e.g. before the title is generated).
    private func remember(_ host: AgentHost, for session: String?) {
        let id = session ?? "default"
        var host = host
        if host.name == nil { host.name = hosts[id]?.name }
        hosts[id] = host
    }

    /// Checks periodically while anything is shown, so "done" and stale sessions disappear.
    private func scheduleExpiry() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            let pruned = self.activity.prune(at: Date())
            let summary = self.summary
            if pruned || summary != self.expiringSummary {
                self.expiringSummary = summary
                self.onChange?()
            }
            if self.summary == nil, self.activity.sessions(at: Date()).isEmpty {
                timer.invalidate()
                self.timer = nil
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}
