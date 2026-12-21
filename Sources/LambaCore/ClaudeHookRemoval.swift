import Foundation

/// Takes Lamba's hooks out of Claude Code's settings on uninstall, so they don't keep calling a
/// `lamba` that is gone. Every other setting and hook stays.
public enum ClaudeHookRemoval {
    public static var settingsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    }

    /// Removes the hook commands that start with `prefix`, after backing the file up.
    public static func run(prefix: String = "/usr/local/bin/lamba agent ", settings url: URL = settingsURL) throws {
        let data = try Data(contentsOf: url)
        guard var settings = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var hooks = settings["hooks"] as? [String: Any] else { return }
        var changed = false
        for (event, value) in hooks {
            guard let groups = value as? [[String: Any]] else { continue }
            let kept: [[String: Any]] = groups.compactMap { group in
                guard let entries = group["hooks"] as? [[String: Any]] else { return group }
                let others = entries.filter { !(($0["command"] as? String)?.hasPrefix(prefix) ?? false) }
                guard others.count < entries.count else { return group }
                changed = true
                var group = group
                group["hooks"] = others
                return others.isEmpty ? nil : group
            }
            hooks[event] = kept.isEmpty ? nil : kept
        }
        guard changed else { return }
        settings["hooks"] = hooks.isEmpty ? nil : hooks
        try data.write(to: url.appendingPathExtension("lamba-backup"), options: .atomic)
        let updated = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try updated.write(to: url.resolvingSymlinksInPath(), options: .atomic)
    }
}
