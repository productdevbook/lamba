import Foundation

/// The microphone's input volume as AppleScript reports it. "Muted" means volume 0.
public enum InputVolume {
    /// What `input volume of (get volume settings)` printed. `nil` when the input has no volume
    /// control (`missing value`) or the script failed.
    public static func parse(_ output: String) -> Int? {
        Int(output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The level to unmute to: the one saved on mute, or 75 when there is none.
    public static func restored(saved: Int) -> Int {
        saved > 0 ? min(saved, 100) : 75
    }
}
