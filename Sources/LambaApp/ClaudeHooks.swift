import Foundation

/// Adds Lamba's hooks to Claude Code's user settings (`~/.claude/settings.json`), so the Dock
/// shows when Claude is working, needs you, or is done. Existing settings and hooks are kept,
/// and a backup of the file is written first.
enum ClaudeHooks {
    static var settingsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    }

    /// Claude Code hook event → `lamba agent` argument, and a timeout for hooks that wait for the user.
    static let events: [(hook: String, event: String, timeout: Int?)] = [
        ("UserPromptSubmit", "working", nil),
        ("PreToolUse", "tool", nil),
        ("PermissionRequest", "permission", 600),
        ("Notification", "waiting", nil),
        ("Stop", "done", nil),
    ]

    static func command(for event: String) -> String {
        "\(Integrations.cliPath) agent \(event) --hook"
    }

    static var isInstalled: Bool {
        guard let data = try? Data(contentsOf: settingsURL), let text = String(data: data, encoding: .utf8) else { return false }
        return events.allSatisfy { text.contains(command(for: $0.event)) }
    }

    static func install(at url: URL = settingsURL) throws {
        var settings = try JSONConfig.read(url) ?? [:]
        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        for (hook, event, timeout) in events {
            var groups = hooks[hook] as? [[String: Any]] ?? []
            let command = command(for: event)
            let alreadyThere = groups.contains { group in
                (group["hooks"] as? [[String: Any]] ?? []).contains { $0["command"] as? String == command }
            }
            if !alreadyThere {
                var entry: [String: Any] = ["type": "command", "command": command]
                if let timeout { entry["timeout"] = timeout }
                groups.append(["hooks": [entry]])
            }
            hooks[hook] = groups
        }
        settings["hooks"] = hooks
        try JSONConfig.write(settings, to: url)
    }

    /// Takes out the hooks Lamba added (exactly its commands) and whatever that leaves empty.
    static func uninstall(at url: URL = settingsURL) throws {
        guard var settings = try JSONConfig.read(url), var hooks = settings["hooks"] as? [String: Any] else { return }
        let commands = Set(events.map { command(for: $0.event) })
        var removed = false
        for (hook, value) in hooks {
            guard let groups = value as? [[String: Any]] else { continue }
            var changed = false
            let kept = groups.compactMap { group -> [String: Any]? in
                guard let entries = group["hooks"] as? [[String: Any]] else { return group }
                let others = entries.filter { !commands.contains($0["command"] as? String ?? "") }
                guard others.count < entries.count else { return group }
                changed = true
                var group = group
                group["hooks"] = others
                return others.isEmpty ? nil : group
            }
            guard changed else { continue }
            removed = true
            hooks[hook] = kept.isEmpty ? nil : kept
        }
        guard removed else { return }
        settings["hooks"] = hooks.isEmpty ? nil : hooks
        try JSONConfig.write(settings, to: url)
    }
}

/// Edits a JSON settings file that belongs to the user.
enum JSONConfig {
    /// The file's object, or nil when there is no file. Throws rather than let a file that can't
    /// be read or parsed be overwritten.
    static func read(_ url: URL) throws -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return object
    }

    /// Writes through a symlink (dotfiles), keeping a backup of what was there.
    static func write(_ object: [String: Any], to url: URL) throws {
        if let old = try? Data(contentsOf: url) {
            try old.write(to: url.appendingPathExtension("lamba-backup"))
        } else {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: url.resolvingSymlinksInPath(), options: .atomic)
    }
}
