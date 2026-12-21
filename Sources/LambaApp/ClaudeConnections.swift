import Foundation

/// One-click setup of Lamba's MCP server in Claude Code and Claude Desktop.
enum ClaudeConnections {
    // MARK: Claude Code (MCP)

    private static var claudeCodeConfig: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json")
    }

    /// Lamba is listed among Claude Code's user-scope MCP servers.
    static var isClaudeCodeConnected: Bool {
        guard let data = try? Data(contentsOf: claudeCodeConfig),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = json["mcpServers"] as? [String: Any] else { return false }
        return servers["lamba"] != nil
    }

    private static var isClaudeCodeEntryOurs: Bool {
        guard let data = try? Data(contentsOf: claudeCodeConfig),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = json["mcpServers"] as? [String: Any] else { return false }
        return (servers["lamba"] as? [String: Any])?["command"] as? String == Integrations.cliPath
    }

    /// The `claude` executable, if Claude Code is installed in a usual place.
    static var claudeExecutable: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .map(URL.init(fileURLWithPath:))
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Runs `claude mcp add --scope user lamba -- <cli> mcp` off the main thread.
    static func connectClaudeCode(completion: @escaping (Result<Void, Error>) -> Void) {
        runClaude(["mcp", "add", "--scope", "user", "lamba", "--", Integrations.cliPath, "mcp"],
                  succeeded: { isClaudeCodeConnected }, completion: completion)
    }

    /// Removes the `lamba` server, if it is the one Lamba added.
    static func disconnectClaudeCode(completion: @escaping (Result<Void, Error>) -> Void) {
        guard isClaudeCodeEntryOurs else { return completion(.success(())) }
        runClaude(["mcp", "remove", "--scope", "user", "lamba"],
                  succeeded: { !isClaudeCodeEntryOurs }, completion: completion)
    }

    /// Runs `claude` off the main thread; `succeeded` overrides a failing exit status.
    private static func runClaude(
        _ arguments: [String], succeeded: @escaping () -> Bool, completion: @escaping (Result<Void, Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            if let claude = claudeExecutable {
                process.executableURL = claude
                process.arguments = arguments
            } else {
                // Fall back to the user's shell, where `claude` may be on PATH.
                process.executableURL = URL(fileURLWithPath: "/bin/zsh")
                process.arguments = ["-ilc", (["claude"] + arguments).joined(separator: " ")]
            }
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            process.standardInput = FileHandle.nullDevice
            let result: Result<Void, Error>
            do {
                try process.run()
                let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                result = process.terminationStatus == 0 || succeeded()
                    ? .success(())
                    : .failure(ConnectionError(message: output.trimmingCharacters(in: .whitespacesAndNewlines)))
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    // MARK: Claude Desktop

    private static var desktopDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Claude")
    }

    private static var desktopConfig: URL { desktopDirectory.appendingPathComponent("claude_desktop_config.json") }

    static var isDesktopInstalled: Bool {
        FileManager.default.fileExists(atPath: desktopDirectory.path)
    }

    static var isDesktopConnected: Bool {
        guard let data = try? Data(contentsOf: desktopConfig),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = json["mcpServers"] as? [String: Any] else { return false }
        return servers["lamba"] != nil
    }

    /// Adds Lamba to `mcpServers` in Claude Desktop's config, keeping a backup. Takes effect after
    /// Claude Desktop restarts.
    static func connectDesktop() throws {
        var config = try JSONConfig.read(desktopConfig) ?? [:]
        var servers = config["mcpServers"] as? [String: Any] ?? [:]
        servers["lamba"] = ["command": Integrations.cliPath, "args": ["mcp"]]
        config["mcpServers"] = servers
        try JSONConfig.write(config, to: desktopConfig)
    }

    /// Removes the `lamba` server, if it is the one Lamba added.
    static func disconnectDesktop() throws {
        guard var config = try JSONConfig.read(desktopConfig),
              var servers = config["mcpServers"] as? [String: Any],
              (servers["lamba"] as? [String: Any])?["command"] as? String == Integrations.cliPath else { return }
        servers["lamba"] = nil
        config["mcpServers"] = servers
        try JSONConfig.write(config, to: desktopConfig)
    }

    struct ConnectionError: LocalizedError {
        let message: String
        var errorDescription: String? { message.isEmpty ? nil : message }
    }
}
