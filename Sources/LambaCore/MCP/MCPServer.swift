import Foundation

/// Minimal Model Context Protocol server (JSON-RPC 2.0 over stdio, tools only).
/// Lets Claude Desktop, Claude Code and other MCP clients drive the light.
public final class MCPServer {
    public static let fallbackProtocolVersion = "2025-06-18"
    public static let supportedProtocolVersions = ["2024-11-05", "2025-03-26", fallbackProtocolVersion]

    private let service: LambaService

    public init(service: LambaService) {
        self.service = service
    }

    /// Serves until stdin closes.
    public func run() {
        while let line = readLine(strippingNewline: true) {
            guard !line.isEmpty, let reply = handle(line) else { continue }
            print(reply)
            fflush(stdout)
        }
    }

    /// Handles one JSON-RPC message or batch; returns the reply, or `nil` for notifications.
    public func handle(_ line: String) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8), options: .fragmentsAllowed) else {
            return encode(failure(NSNull(), code: -32700, message: "Parse error"))
        }
        if let batch = json as? [Any], !batch.isEmpty {
            let replies = batch.compactMap(respond)
            return replies.isEmpty ? nil : encode(replies)
        }
        return respond(to: json).flatMap(encode)
    }

    private func respond(to json: Any) -> [String: Any]? {
        guard let message = json as? [String: Any], let method = message["method"] as? String else {
            // Responses to us need no answer.
            let object = json as? [String: Any]
            if object?["result"] != nil || object?["error"] != nil { return nil }
            return failure(object?["id"] ?? NSNull(), code: -32600, message: "Invalid request")
        }
        guard let id = message["id"] else { return nil }

        let params = message["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            return reply(id, result: [
                "protocolVersion": (params["protocolVersion"] as? String)
                    .flatMap { Self.supportedProtocolVersions.contains($0) ? $0 : nil } ?? Self.fallbackProtocolVersion,
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "lamba", "version": LambaVersion.current],
                "instructions": "Controls the MagSafe charging LED of this Mac. Use flash_light to get the user's attention, e.g. when a long task finishes.",
            ])
        case "ping":
            return reply(id, result: [String: Any]())
        case "tools/list":
            return reply(id, result: ["tools": MCPTools.definitions])
        case "tools/call":
            return reply(id, result: callTool(params))
        default:
            return failure(id, code: -32601, message: "Method not found: \(method)")
        }
    }

    private func callTool(_ params: [String: Any]) -> [String: Any] {
        let name = params["name"] as? String ?? ""
        let arguments = params["arguments"] as? [String: Any] ?? [:]
        do {
            let request = try MCPTools.request(for: name, arguments: arguments)
            let response = try service.send(request)
            let text = [response.message, response.report?.summary ?? response.status?.summary]
                .compactMap { $0 }.joined(separator: "\n")
            return toolResult(text.isEmpty ? "OK" : text, isError: !response.ok)
        } catch let error as SocketError where error.isNotRunning {
            return toolResult("The Lamba app is not running. Ask the user to open Lamba.", isError: true)
        } catch {
            return toolResult("\(error)", isError: true)
        }
    }

    private func toolResult(_ text: String, isError: Bool) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": isError]
    }

    private func reply(_ id: Any, result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private func failure(_ id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    private func encode(_ object: Any) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}

public enum MCPToolError: Error, CustomStringConvertible, Equatable {
    case unknownTool(String)
    case invalidArgument(String)

    public var description: String {
        switch self {
        case let .unknownTool(name): return "Unknown tool: \(name)"
        case let .invalidArgument(detail): return "Invalid argument: \(detail)"
        }
    }
}

enum MCPTools {
    static let definitions: [[String: Any]] = [
        [
            "name": "set_light",
            "description": "Set the MagSafe LED to a fixed state. 'system' gives control back to macOS. Give minutes for a status that should end by itself, e.g. do not disturb.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "state": ["type": "string", "enum": LightState.allCases.map(\.rawValue)],
                    "minutes": [
                        "type": "number",
                        "minimum": DurationText.range.lowerBound / 60,
                        "maximum": DurationText.range.upperBound / 60,
                        "description": "Optional. After this long the light goes back to what it was before. Without it the state stays.",
                    ],
                ],
                "required": ["state"],
            ],
        ],
        [
            "name": "flash_light",
            "description": "Blink the MagSafe LED a few times to notify the user, then return to the previous state.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "color": ["type": "string", "enum": LightState.flashColors.map(\.rawValue)],
                    "times": ["type": "integer", "minimum": 1, "maximum": LightPattern.maxFlashCount, "default": 3],
                ],
                "required": ["color"],
            ],
        ],
        [
            "name": "pomodoro",
            "description": "Control the Pomodoro timer. The LED is orange while working and green during breaks.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "action": ["type": "string", "enum": PomodoroAction.allCases.map(\.rawValue)],
                    "work_minutes": minutesSchema(),
                    "break_minutes": minutesSchema(),
                ],
                "required": ["action"],
            ],
        ],
        [
            "name": "vibrate",
            "description": "Vibrate the Mac's trackpad a few times to get the user's attention (felt through the case even without touching it).",
            "inputSchema": [
                "type": "object",
                "properties": ["times": ["type": "integer", "minimum": 1, "maximum": 10, "default": 3]],
            ],
        ],
        [
            "name": "get_report",
            "description": "Get the user's local focus statistics: focus time per day, completed Pomodoro sessions, streak, light and charger usage.",
            "inputSchema": [
                "type": "object",
                "properties": ["days": ["type": "integer", "minimum": 1, "maximum": 365, "default": 7]],
            ],
        ],
        [
            "name": "get_status",
            "description": "Get the current LED mode and Pomodoro state.",
            "inputSchema": ["type": "object", "properties": [String: Any]()],
        ],
    ]

    private static func minutesSchema() -> [String: Any] {
        [
            "type": "number",
            "minimum": PomodoroSettings.minuteRange.lowerBound,
            "maximum": PomodoroSettings.minuteRange.upperBound,
            "description": "Only for start. Defaults to the length chosen in Lamba's settings.",
        ]
    }

    private static func minutes(_ key: String, in arguments: [String: Any]) throws -> Double? {
        guard let value = arguments[key] else { return nil }
        guard let minutes = (value as? NSNumber)?.doubleValue, PomodoroSettings.minuteRange.contains(minutes) else {
            throw MCPToolError.invalidArgument("\(key) must be between 0.1 and 1440")
        }
        return minutes
    }

    static func request(for tool: String, arguments: [String: Any]) throws -> AppRequest {
        switch tool {
        case "set_light":
            guard let raw = arguments["state"] as? String, let state = LightState(rawValue: raw) else {
                throw MCPToolError.invalidArgument("state")
            }
            guard let value = arguments["minutes"] else { return .set(state: state) }
            guard let seconds = (value as? NSNumber).map({ $0.doubleValue * 60 }), DurationText.range.contains(seconds) else {
                throw MCPToolError.invalidArgument("minutes must be between 1 second and 1440 minutes")
            }
            return .setTimed(state: state, seconds: seconds)

        case "flash_light":
            guard
                let raw = arguments["color"] as? String,
                let color = LightState(rawValue: raw),
                LightState.flashColors.contains(color)
            else { throw MCPToolError.invalidArgument("color") }
            let times = (arguments["times"] as? NSNumber)?.intValue ?? 3
            return .flash(color: color, times: times)

        case "pomodoro":
            guard let raw = arguments["action"] as? String, let action = PomodoroAction(rawValue: raw) else {
                throw MCPToolError.invalidArgument("action")
            }
            guard action == .start else { return .pomodoro(action: action, settings: nil) }
            return .pomodoroStart(
                workMinutes: try minutes("work_minutes", in: arguments),
                breakMinutes: try minutes("break_minutes", in: arguments))

        case "vibrate":
            let times = (arguments["times"] as? NSNumber)?.intValue ?? 3
            return .vibrate(times: min(max(times, 1), 10))

        case "get_report":
            let days = (arguments["days"] as? NSNumber)?.intValue ?? 7
            return .report(days: min(max(days, 1), 365))

        case "get_status":
            return .status

        default:
            throw MCPToolError.unknownTool(tool)
        }
    }
}
