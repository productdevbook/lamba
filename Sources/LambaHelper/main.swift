// Lamba root helper.
//
// Runs as a launchd daemon and is the only Lamba component with root rights. It does exactly three
// things: read or write the MagSafe LED key (only whitelisted `LightState` values), turn system
// sleep on or off (`pmset disablesleep`) and set the fan speed. Only root or the user logged in at
// the console may ask, and a signed helper also checks that it is Lamba asking (`HelperPolicy`).

import CSMC
import Foundation
import LambaCore
import SystemConfiguration

func consoleUserID() -> uid_t? {
    var uid = uid_t(0)
    guard SCDynamicStoreCopyConsoleUser(nil, &uid, nil) != nil else { return nil }
    return uid
}

func describe(_ status: lamba_smc_status) -> String {
    switch status {
    case LAMBA_SMC_OPEN_FAILED: return "Could not open the SMC."
    case LAMBA_SMC_KEY_MISSING: return "This Mac has no MagSafe LED."
    case LAMBA_SMC_IO_FAILED: return "The SMC rejected the request (is the helper running as root?)."
    default: return "Unknown SMC error."
    }
}

func respond(to request: HelperRequest) -> HelperResponse {
    switch request {
    case let .set(state):
        let status = lamba_smc_write_led(state.smcValue)
        return status == LAMBA_SMC_OK ? HelperResponse(ok: true, state: state) : HelperResponse(ok: false, error: describe(status))
    case let .sleep(disabled):
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-a", "disablesleep", disabled ? "1" : "0"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return HelperResponse(ok: false, error: "pmset: \(error)")
        }
        return process.terminationStatus == 0 ? HelperResponse(ok: true) : HelperResponse(ok: false, error: "pmset failed.")
    case .fans:
        preconditionFailure("fan requests run on the fan queue")
    case .get:
        var value: UInt8 = 0
        let status = lamba_smc_read_led(&value)
        return status == LAMBA_SMC_OK
            ? HelperResponse(ok: true, state: LightState(smcValue: value))
            : HelperResponse(ok: false, error: describe(status))
    }
}

// Everything that touches the fans runs here: handing them over takes seconds, which LED writes
// can't wait for, and a release must not overlap a hold.
let fanQueue = DispatchQueue(label: "dev.hamur.lamba.helper.fans")
/// Watches the process that holds the fans. Only used on `fanQueue`.
var fanOwner: DispatchSourceProcess?

func releaseFansAndForgetOwner() -> String? {
    fanOwner?.cancel()
    fanOwner = nil
    return FanControl.release()
}

/// A hold lasts no longer than the process that asked for it, so a crash or force quit of the app
/// can't leave the fans stuck.
func setFans(_ level: Double?, owner: Int32?) -> String? {
    guard let level else { return releaseFansAndForgetOwner() }
    fanOwner?.cancel()
    fanOwner = nil
    if let error = FanControl.hold(level: level) {
        _ = FanControl.release()
        return error
    }
    guard let owner else {
        _ = FanControl.release()
        return "Couldn't tell which app asked for the fans."
    }
    let watcher = DispatchSource.makeProcessSource(identifier: owner, eventMask: .exit, queue: fanQueue)
    watcher.setEventHandler { _ = releaseFansAndForgetOwner() }
    fanOwner = watcher
    watcher.resume()
    // It may have quit while the fans were being handed over.
    if kill(owner, 0) != 0, errno == ESRCH { _ = releaseFansAndForgetOwner() }
    return nil
}

let policy = HelperPolicy(team: CodeSignature.ownTeamIdentifier())
/// The last peer that passed a check (the app writes the LED many times a second while blinking).
/// Only used on the IPC queue.
var verified: (token: Data, requirement: String)?

func isSatisfied(_ requirement: String, by peer: UnixPeer) -> Bool {
    guard let token = peer.auditToken else { return false }
    if let verified, verified == (token, requirement) { return true }
    guard CodeSignature.process(auditToken: token, satisfies: requirement) else { return false }
    verified = (token, requirement)
    return true
}

func handle(_ data: Data, from peer: UnixPeer, reply: @escaping (Data) -> Void) {
    func send(_ response: HelperResponse) {
        reply((try? Wire.encode(response)) ?? Data())
    }
    guard let request = try? Wire.decode(HelperRequest.self, from: data) else {
        return send(HelperResponse(ok: false, error: "Malformed request."))
    }
    guard policy.allows(request, uid: peer.uid, isSatisfied: { isSatisfied($0, by: peer) }) else {
        return send(HelperResponse(ok: false, error: "The helper only accepts Lamba signed by its own developer. Reinstall Lamba."))
    }
    guard case let .fans(level) = request else { return send(respond(to: request)) }
    fanQueue.async {
        let error = setFans(level, owner: peer.pid)
        send(HelperResponse(ok: error == nil, error: error))
    }
}

// `--socket <path>` exists for development (running the helper unprivileged against a temp path).
var socketPath = LambaPaths.helperSocket
if let index = CommandLine.arguments.firstIndex(of: "--socket"), index + 1 < CommandLine.arguments.count {
    socketPath = CommandLine.arguments[index + 1]
}

signal(SIGPIPE, SIG_IGN)

// Fans held by a helper that died stay held; give them back to macOS on start and on stop.
fanQueue.sync { FanControl.releaseIfHeld() }
signal(SIGTERM, SIG_IGN)
let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: fanQueue)
termination.setEventHandler {
    _ = FanControl.release()
    exit(0)
}
termination.resume()

let server: UnixSocketServer
do {
    server = try UnixSocketServer(
        path: socketPath,
        permissions: 0o666, // reachable by everyone; access is decided per connection below
        queue: DispatchQueue(label: "dev.hamur.lamba.helper.ipc"),
        authorize: { uid in uid == 0 || uid == getuid() || uid == consoleUserID() },
        asyncHandler: { handle($0, from: $1, reply: $2) }
    )
} catch {
    FileHandle.standardError.write(Data("lamba-helper: \(error)\n".utf8))
    exit(1)
}

withExtendedLifetime(server) { dispatchMain() }
