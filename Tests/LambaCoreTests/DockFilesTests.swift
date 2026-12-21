import CoreGraphics
import XCTest
@testable import LambaCore

final class DockFilesTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func file(_ name: String) -> URL { directory.appendingPathComponent(name) }

    func testReservedNamesIgnoreCaseAndNormalization() {
        let reserved: Set = [OutputFile.key(file("Photo.jpg")), OutputFile.key(file("caf\u{e9}.jpg"))]
        XCTAssertEqual(OutputFile.free(file("photo.jpg"), reserved: reserved).lastPathComponent, "photo 2.jpg")
        XCTAssertNotEqual(OutputFile.free(file("cafe\u{301}.jpg"), reserved: reserved).lastPathComponent, "cafe\u{301}.jpg")
    }

    func testMoveNeverReplacesAFile() throws {
        let wanted = file("clip.mp4")
        try Data("users".utf8).write(to: wanted)
        let temporary = OutputFile.temporary(for: wanted)
        try Data("converted".utf8).write(to: temporary)
        let result = try OutputFile.move(temporary, to: wanted)
        XCTAssertEqual(result.lastPathComponent, "clip 2.mp4")
        XCTAssertEqual(try String(contentsOf: wanted, encoding: .utf8), "users")
        XCTAssertEqual(try String(contentsOf: result, encoding: .utf8), "converted")
    }

    func testUnpremultiplyRestoresDrawnPixels() throws {
        let color = CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [1, 1, 1, 0.5])!
        var pixels = [UInt8](repeating: 0, count: 4)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(color)
            context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        XCTAssertLessThan(pixels[0], 130)
        Pixels.unpremultiply(&pixels)
        XCTAssertEqual(Array(pixels[0..<3]), [255, 255, 255])

        var opaqueAndClear: [UInt8] = [10, 20, 30, 255, 0, 0, 0, 0]
        Pixels.unpremultiply(&opaqueAndClear)
        XCTAssertEqual(opaqueAndClear, [10, 20, 30, 255, 0, 0, 0, 0])
    }

    func testExifSegment() {
        let jpeg = Data([0xff, 0xd8, 0xff, 0xe0, 0, 4, 1, 2, 0xff, 0xe1, 0, 10] + Array("Exif\0\0MM".utf8) + [0xff, 0xda])
        XCTAssertEqual(JPEGSegments.exif(in: jpeg), Data("MM".utf8))
        XCTAssertNil(JPEGSegments.exif(in: Data([0xff, 0xd8, 0xff, 0xe1, 0xff, 0xff])))
    }

    func testCallLinkHosts() {
        func matches(_ text: String) -> Bool { CallLink.matches(URL(string: text)!) }
        XCTAssertTrue(matches("https://zoom.us/j/1"))
        XCTAssertTrue(matches("https://US02web.Zoom.us/j/1"))
        XCTAssertTrue(matches("https://meet.google.com/abc"))
        XCTAssertFalse(matches("https://evilzoom.us/j/1"))
        XCTAssertFalse(matches("https://zoom.us.example.com/j/1"))
    }

    func testAwayVolumes() {
        let mounted: Set = ["/Volumes/Disk"]
        XCTAssertTrue(VolumePath.isAway("/Volumes/Gone/a.txt", exists: mounted.contains))
        XCTAssertFalse(VolumePath.isAway("/Volumes/Disk/deleted.txt", exists: mounted.contains))
        XCTAssertFalse(VolumePath.isAway("/Users/me/a.txt", exists: mounted.contains))
    }
}
