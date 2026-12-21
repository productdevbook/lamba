import Foundation

/// Durations as typed on the command line (`90s`, `25m`, `2h`) and shown in `lamba status`.
public enum DurationText {
    /// From a second to a day, in seconds.
    public static let range: ClosedRange<TimeInterval> = 1...86_400

    /// Seconds, or `nil` when `text` is not a duration within `range`. A bare number means minutes.
    public static func parse(_ text: String) -> TimeInterval? {
        let units: [Character: TimeInterval] = ["s": 1, "m": 60, "h": 3600]
        var number = Substring(text)
        var unit: TimeInterval = 60
        if let last = text.last, let value = units[last] {
            number = number.dropLast()
            unit = value
        }
        // `Double` alone would also take "inf", "1e3" and "0x10".
        guard number.allSatisfy({ "0123456789.".contains($0) }), let count = Double(number) else { return nil }
        let seconds = count * unit
        return range.contains(seconds) ? seconds : nil
    }

    /// "mm:ss", or "h:mm:ss" from an hour on.
    public static func clock(_ seconds: Int) -> String {
        let (hours, minutes, rest) = (seconds / 3600, seconds / 60 % 60, seconds % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%02d:%02d", minutes, rest)
    }
}
