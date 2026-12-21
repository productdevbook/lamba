import Foundation

/// Where converted files go. A file that is already there is never replaced.
public enum OutputFile {
    /// Two paths with the same key are one file on the (case-insensitive) volume macOS ships with.
    public static func key(_ url: URL) -> String { url.standardizedFileURL.path.precomposedStringWithCanonicalMapping.lowercased() }

    /// `wanted`, or "name 2.ext", "name 3.ext"… if it exists or its key is in `reserved`.
    public static func free(_ wanted: URL, reserved: Set<String> = []) -> URL {
        let directory = wanted.deletingLastPathComponent(), base = wanted.deletingPathExtension().lastPathComponent
        var candidate = wanted
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) || reserved.contains(key(candidate)) {
            candidate = directory.appendingPathComponent("\(base) \(number).\(wanted.pathExtension)")
            number += 1
        }
        return candidate
    }

    /// A hidden file next to `wanted` to write into, so a partial result never looks like a finished one.
    public static func temporary(for wanted: URL) -> URL {
        wanted.deletingLastPathComponent().appendingPathComponent(".lamba-\(UUID().uuidString).\(wanted.pathExtension)")
    }

    /// Gives a finished temporary file its name; takes the next free one if the name was taken meanwhile.
    public static func move(_ temporary: URL, to wanted: URL) throws -> URL {
        while true {
            let target = free(wanted)
            do {
                try FileManager.default.moveItem(at: temporary, to: target) // fails rather than replaces
                return target
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
    }
}

public enum Pixels {
    /// CoreGraphics draws premultiplied RGBA; encoders such as libwebp expect straight alpha.
    public static func unpremultiply(_ rgba: inout [UInt8]) {
        rgba.withUnsafeMutableBufferPointer { pixels in
            for start in stride(from: 0, to: pixels.count - 3, by: 4) {
                let alpha = Int(pixels[start + 3])
                guard alpha > 0, alpha < 255 else { continue }
                for index in start..<start + 3 { pixels[index] = UInt8(min(255, (Int(pixels[index]) * 255 + alpha / 2) / alpha)) }
            }
        }
    }
}

public enum JPEGSegments {
    /// The TIFF-structured Exif block of a JPEG (what a WebP "EXIF" chunk holds), if it has one.
    public static func exif(in jpeg: Data) -> Data? {
        let bytes = [UInt8](jpeg), header = Array("Exif\0\0".utf8)
        var index = 2 // after the start-of-image marker
        // Metadata segments come before the start-of-scan marker (0xDA).
        while index + 4 <= bytes.count, bytes[index] == 0xff, bytes[index + 1] != 0xda {
            let end = index + 2 + (Int(bytes[index + 2]) << 8 | Int(bytes[index + 3]))
            guard end <= bytes.count, end >= index + 4 else { return nil }
            if bytes[index + 1] == 0xe1, bytes[(index + 4)..<end].starts(with: header) {
                return Data(bytes[(index + 4 + header.count)..<end])
            }
            index = end
        }
        return nil
    }
}

public enum CallLink {
    private static let hosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com", "facetime.apple.com", "whereby.com"]

    /// A video-call service or one of its subdomains; look-alikes such as "evilzoom.us" are not.
    public static func matches(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

public enum VolumePath {
    /// Whether `path` is on a drive under /Volumes that isn't mounted right now.
    public static func isAway(_ path: String, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Bool {
        let parts = (path as NSString).pathComponents
        return parts.count > 3 && parts[1] == "Volumes" && !exists("/Volumes/" + parts[2])
    }
}
