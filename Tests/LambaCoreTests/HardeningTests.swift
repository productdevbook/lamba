import Foundation
import XCTest
@testable import LambaCore

private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("lamba-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Short enough for a Unix socket address.
private func socketPath() -> String { "/tmp/lamba-t-\(UUID().uuidString.prefix(8)).sock" }

final class HelperPolicyTests: XCTestCase {
    private let app = CodeSignature.requirement(identifier: CodeSignature.appIdentifier, team: "TEAM123456")
    private let cli = CodeSignature.requirement(identifier: CodeSignature.cliIdentifier, team: "TEAM123456")
    private let everything: [HelperRequest] = [.get, .set(state: .green), .sleep(disabled: true), .fans(level: 0)]

    private func allowed(_ policy: HelperPolicy, uid: uid_t = 501, peer: String?) -> [HelperRequest] {
        everything.filter { policy.allows($0, uid: uid) { $0 == peer } }
    }

    func testSignedHelperChecksTheCaller() {
        let policy = HelperPolicy(team: "TEAM123456")
        XCTAssertEqual(allowed(policy, peer: app), everything)
        XCTAssertEqual(allowed(policy, peer: cli), [.get, .set(state: .green)])
        XCTAssertEqual(allowed(policy, peer: nil), [.get])
        XCTAssertEqual(allowed(policy, uid: 0, peer: nil), everything)
    }

    func testAdHocHelperOnlyChecksTheUser() {
        XCTAssertEqual(allowed(HelperPolicy(team: nil), peer: nil), everything)
    }

    func testRequirementsCompile() {
        for text in [app, cli] {
            var requirement: SecRequirement?
            XCTAssertEqual(SecRequirementCreateWithString(text as CFString, [], &requirement), errSecSuccess)
        }
    }

    /// The whole path on a real signed binary: socket, audit token, running code, requirement.
    func testPeerIsIdentifiedByItsAuditToken() throws {
        let path = socketPath()
        let server = try UnixSocketServer(
            path: path, permissions: 0o600, queue: DispatchQueue(label: "test"), authorize: { $0 == getuid() }
        ) { _, peer, reply in
            let results = ["com.apple.nc", "com.apple.ls"].map { identifier in
                peer.auditToken.map {
                    CodeSignature.process(auditToken: $0, satisfies: "anchor apple and identifier \"\(identifier)\"")
                } ?? false
            }
            reply(Data("\(results)".utf8))
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        process.arguments = ["-U", path]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        input.fileHandleForWriting.write(Data("hi\n".utf8))
        let reply = output.fileHandleForReading.availableData
        process.terminate()
        XCTAssertEqual(String(decoding: reply, as: UTF8.self), "[true, false]\n")
        withExtendedLifetime(server) {}
    }
}

final class SocketLimitTests: XCTestCase {
    private func connect(to path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        SocketIO.configure(fd, timeout: 6)
        try SocketIO.withAddress(path) { XCTAssertEqual(Darwin.connect(fd, $0, $1), 0) }
        return fd
    }

    func testHangUpBeforeTheReplyIsReported() throws {
        let path = socketPath()
        let hungUp = expectation(description: "disconnect")
        let received = expectation(description: "request")
        var held: ((Data) -> Void)?
        let server = try UnixSocketServer(
            path: path, permissions: 0o600, queue: DispatchQueue(label: "test"), authorize: { _ in true }
        ) { _, peer, reply in
            held = reply
            peer.onDisconnect { hungUp.fulfill() }
            received.fulfill()
        }
        let fd = try connect(to: path)
        try SocketIO.writeMessage(fd, Data("wait".utf8))
        wait(for: [received], timeout: 2)
        close(fd)
        wait(for: [hungUp], timeout: 2)
        held?(Data("too late".utf8)) // ignored: the connection is closed
        withExtendedLifetime(server) {}
    }

    func testWatchedConnectionStillGetsItsReply() throws {
        let path = socketPath()
        let server = try UnixSocketServer(
            path: path, permissions: 0o600, queue: DispatchQueue(label: "test"), authorize: { _ in true }
        ) { request, peer, reply in
            peer.onDisconnect { XCTFail("still connected") }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { reply(request) }
        }
        XCTAssertEqual(try UnixSocketClient.roundTrip(path: path, request: Data("hi".utf8)), Data("hi".utf8))
        withExtendedLifetime(server) {}
    }

    func testTricklingClientIsCutOff() throws {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        defer { fds.forEach { _ = close($0) } }
        let writer = fds[1]
        let stop = DispatchSemaphore(value: 0), stopped = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            while stop.wait(timeout: .now() + 0.05) == .timedOut { _ = write(writer, "x", 1) }
            stopped.signal()
        }
        let start = Date()
        XCTAssertThrowsError(try SocketIO.readMessage(fds[0], deadline: .now() + 0.4))
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        stop.signal()
        stopped.wait()
    }
}

final class InputLimitTests: XCTestCase {
    func testPomodoroSurvivesAbsurdSettings() throws {
        let json = #"{"workMinutes":1e300,"shortBreakMinutes":-4,"longBreakMinutes":0.0001,"sessionsBeforeLongBreak":0}"#
        let settings = try Wire.decode(PomodoroSettings.self, from: Data(json.utf8))
        var timer = PomodoroTimer(settings: settings, startingAt: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(timer.snapshot(at: Date(timeIntervalSince1970: 0)).remainingSeconds, 1440 * 60)
        XCTAssertEqual(timer.skip(at: Date()), .longBreak)
        XCTAssertEqual(timer.settings.shortBreakMinutes, 0.1)
        XCTAssertEqual(timer.settings.longBreakMinutes, 0.1)
        XCTAssertEqual(PomodoroTimer(settings: PomodoroSettings(workMinutes: .nan), startingAt: Date()).settings.workMinutes, 25)
    }

    func testOvernightScheduleBelongsToTheDayItStarts() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let rule = ContextRule(trigger: .schedule(weekdays: [2, 3, 4, 5, 6], startMinute: 22 * 60, endMinute: 2 * 60))
        // 2026-11-13 is a Friday.
        func matches(day: Int, hour: Int) -> Bool {
            let date = calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour))!
            return rule.matches(ContextEnvironment(date: date, calendar: calendar))
        }
        XCTAssertTrue(matches(day: 13, hour: 23))
        XCTAssertTrue(matches(day: 14, hour: 1)) // Friday night, after midnight
        XCTAssertFalse(matches(day: 14, hour: 23))
        XCTAssertFalse(matches(day: 16, hour: 1)) // Sunday night
        XCTAssertTrue(matches(day: 16, hour: 23))
    }

    func testMCPProtocolVersionBatchesAndRanges() throws {
        final class Service: LambaService {
            var count = 0
            func send(_ request: AppRequest) throws -> AppResponse {
                count += 1
                return AppResponse(ok: true)
            }
        }
        let service = Service()
        let server = MCPServer(service: service)
        func object(_ line: String) throws -> Any {
            try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(server.handle(line)).utf8))
        }

        let initialized = try object(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2030-01-01"}}"#) as? [String: Any]
        XCTAssertEqual((initialized?["result"] as? [String: Any])?["protocolVersion"] as? String, MCPServer.fallbackProtocolVersion)

        let batch = try object(#"[{"jsonrpc":"2.0","id":1,"method":"ping"},{"jsonrpc":"2.0","method":"notifications/initialized"},5]"#) as? [[String: Any]]
        XCTAssertEqual(batch?.count, 2)
        XCTAssertEqual((batch?.last?["error"] as? [String: Any])?["code"] as? Int, -32600)
        XCTAssertNil(server.handle(#"[{"jsonrpc":"2.0","method":"notifications/initialized"}]"#))
        for invalid in ["[]", "5", #"{"id":1}"#] {
            let reply = try object(invalid) as? [String: Any]
            XCTAssertEqual((reply?["error"] as? [String: Any])?["code"] as? Int, -32600, invalid)
        }

        for minutes in ["0.0001", "1e300", "\"5\""] {
            let reply = try object(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"pomodoro","arguments":{"action":"start","work_minutes":\#(minutes)}}}"#) as? [String: Any]
            XCTAssertEqual((reply?["result"] as? [String: Any])?["isError"] as? Bool, true, minutes)
        }
        XCTAssertEqual(service.count, 0)
    }

    func testRemoteMachinesOnlyReportAgents() {
        XCTAssertTrue(AppRequest.agent(event: .done, session: nil, detail: nil, host: nil).isAllowedFromRemote)
        XCTAssertTrue(AppRequest.permission(session: nil, detail: AgentDetail(tool: "Bash"), host: nil).isAllowedFromRemote)
        for request: AppRequest in [.report(days: 365), .status, .set(state: .off), .vibrate(times: 3), .pomodoro(action: .stop, settings: nil)] {
            XCTAssertFalse(request.isAllowedFromRemote)
        }
    }
}

final class UserFileTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws { directory = try temporaryDirectory() }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func record(_ value: String) -> ActivityRecord {
        ActivityRecord(kind: .light, start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 60), value: value)
    }

    func testTornLineDoesNotSwallowTheNextRecord() throws {
        let url = directory.appendingPathComponent("activity.jsonl")
        let store = ActivityStore(url: url)
        store.append(record("green"))
        let handle = try FileHandle(forWritingTo: url)
        _ = try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"torn"#.utf8))
        try handle.close()
        store.append(record("orange"))
        XCTAssertEqual(store.load().map(\.value), ["green", "orange"])
    }

    func testReadOnlyHistoryIsNotOverwritten() throws {
        let url = directory.appendingPathComponent("activity.jsonl")
        let store = ActivityStore(url: url)
        store.append(record("green"))
        store.append(record("orange"))
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        store.append(record("off"))
        XCTAssertEqual(store.load().count, 2)
    }

    func testSSHConfigKeepsItsBytesAndItsSymlink() throws {
        let real = directory.appendingPathComponent("dotfiles-config")
        let link = directory.appendingPathComponent("config")
        let original = Data("# caf".utf8) + Data([0xE9]) + Data("\nHost a\n  User me\n".utf8)
        try original.write(to: real)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)

        try SSHConfig.register("box", socket: "/tmp/lamba-me.sock", in: link)
        try SSHConfig.register("box", socket: "/tmp/lamba-you.sock", in: link)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), real.path)
        XCTAssertTrue(try Data(contentsOf: real).starts(with: original))
        XCTAssertEqual(SSHConfig.hosts(in: link), ["box": "/tmp/lamba-you.sock"])

        try SSHConfig.register("box", socket: nil, in: link)
        XCTAssertEqual(try Data(contentsOf: real), original)
        XCTAssertTrue(FileManager.default.fileExists(atPath: link.path + ".lamba-backup"))
    }

    func testSSHConfigIsCreatedButNeverReplacedAfterAFailedRead() throws {
        let url = directory.appendingPathComponent("ssh/config")
        try SSHConfig.register("box", socket: "/tmp/lamba-me.sock", in: url)
        XCTAssertEqual(SSHConfig.hosts(in: url).count, 1)

        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        XCTAssertThrowsError(try SSHConfig.register("other", socket: "/tmp/lamba-me.sock", in: url))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        XCTAssertEqual(SSHConfig.hosts(in: url).count, 1)
    }

    func testSSHNames() {
        XCTAssertTrue(SSHConfig.isValidHost("user@host-1.example"))
        for host in ["-V", "a b", "a\n", ""] { XCTAssertFalse(SSHConfig.isValidHost(host), host) }
        XCTAssertEqual(SSHConfig.remoteUser(from: "Welcome!\nalice\n"), "alice")
        for output in ["DOMAIN\\alice\n", "a b\n", ""] { XCTAssertNil(SSHConfig.remoteUser(from: output), output) }
    }

    func testUninstallRemovesOnlyLambasHooks() throws {
        let url = directory.appendingPathComponent("settings.json")
        let original = """
        {"model":"x","hooks":{
          "Stop":[{"hooks":[{"type":"command","command":"/usr/local/bin/lamba agent done --hook"}]}],
          "PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"/usr/local/bin/lamba agent tool --hook"},
                                                   {"type":"command","command":"mine"}]}],
          "Notification":[{"hooks":[{"type":"command","command":"/usr/local/bin/lamba flash orange"}]}]}}
        """
        try Data(original.utf8).write(to: url)
        try ClaudeHookRemoval.run(settings: url)
        let settings = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let hooks = try XCTUnwrap(settings["hooks"] as? [String: Any])
        XCTAssertEqual(hooks.keys.sorted(), ["Notification", "PreToolUse"])
        XCTAssertEqual(settings["model"] as? String, "x")
        let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        XCTAssertFalse(text.contains("lamba agent"))
        XCTAssertTrue(text.contains("mine"))
        XCTAssertEqual(try String(contentsOf: url.appendingPathExtension("lamba-backup"), encoding: .utf8), original)
    }
}
