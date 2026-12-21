import Foundation

/// The `# Lamba: <host> <socket>` lines of ~/.ssh/config. The file is the user's: it is handled as
/// bytes (ssh doesn't require UTF-8), never written after a failed read, and a symlink stays one.
public enum SSHConfig {
    public static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config")
    }

    /// A host alias that `ssh` can't mistake for an option.
    public static func isValidHost(_ host: String) -> Bool {
        host.range(of: #"\A[A-Za-z0-9._@][A-Za-z0-9._@-]*\z"#, options: .regularExpression) != nil
    }

    /// The last line of `id -un` output (a shell startup file may print a banner first), if it is
    /// safe to put into a socket path and a config line.
    public static func remoteUser(from output: String) -> String? {
        let last = output.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        return last.range(of: #"\A[A-Za-z0-9._@-]+\z"#, options: .regularExpression) != nil ? last : nil
    }

    /// Host alias → socket path on that host.
    public static func hosts(in url: URL = url) -> [String: String] {
        let text = String(decoding: (try? Data(contentsOf: url)) ?? Data(), as: UTF8.self)
        var hosts: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("# Lamba: ") {
            let fields = line.dropFirst("# Lamba: ".count).split(separator: " ")
            if fields.count >= 2, fields[1].hasPrefix("/tmp/lamba-") { hosts[String(fields[0])] = String(fields[1]) }
        }
        return hosts
    }

    /// Adds or replaces the line for `host`, or removes it when `socket` is `nil`. A copy of the
    /// previous file is kept next to it as `config.lamba-backup`.
    public static func register(_ host: String, socket: String?, in url: URL = url) throws {
        let fileManager = FileManager.default
        var existing = Data()
        do {
            existing = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {}

        let prefix = Data("# Lamba: \(host) ".utf8)
        var updated = Data(existing.split(separator: 0x0A, omittingEmptySubsequences: false)
            .filter { !$0.starts(with: prefix) }
            .joined(separator: [0x0A]))
        if let socket {
            if !updated.isEmpty, updated.last != 0x0A { updated.append(0x0A) }
            updated.append(Data("# Lamba: \(host) \(socket) (Claude Code on \(host) reports to the Lamba Dock)\n".utf8))
        }
        guard updated != existing else { return }

        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !existing.isEmpty {
            let backup = url.appendingPathExtension("lamba-backup")
            try existing.write(to: backup, options: .atomic)
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
        }
        // An atomic write replaces what it is given, so give it the file a symlink points to.
        let target = url.resolvingSymlinksInPath()
        try updated.write(to: target, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    }
}
