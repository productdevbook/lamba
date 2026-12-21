/// Recognizes a child process left behind by an earlier run.
public enum OrphanProcess {
    /// Whether `ps -o ppid=,args=` output shows exactly `command`, adopted by launchd (parent 1).
    public static func matches(_ psOutput: String, command: String) -> Bool {
        let line = psOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let space = line.firstIndex(of: " "), line[..<space] == "1" else { return false }
        return line[space...].drop { $0 == " " } == command[...]
    }
}
