import AppKit
import AVFoundation
import ImageIO
import LambaCore
import SwiftUI
import UniformTypeIdentifiers
import libwebp

extension L10n {
    static let convertTitle = tr("convert.title")
    static let convertDropHint = tr("convert.dropHint")
    static let convertImages = tr("convert.images")
    static let convertVideos = tr("convert.videos")
    static let convertFormat = tr("convert.format")
    static let convertSameFormat = tr("convert.sameFormat")
    static let convertSize = tr("convert.size")
    static let convertOriginalSize = tr("convert.originalSize")
    static let convertQuality = tr("convert.quality")
    static let convertVideoSmaller = tr("convert.video.smaller")
    static let convertVideoMP4 = tr("convert.video.mp4")
    static let convertVideo720 = tr("convert.video.720")
    static let convertVideoHEVC1080 = tr("convert.video.hevc1080")
    static let convertVideoAV1 = tr("convert.video.av1")
    static let convertVideoWebM = tr("convert.video.webm")
    static let convertStart = tr("convert.start")
    static let convertShow = tr("convert.show")
    static let convertDone = tr("convert.done")
    static let convertClear = tr("convert.clear")
    static let convertShowTile = tr("convert.showTile")
    static let convertNothing = tr("convert.nothing")
    static let convertFooter = tr("convert.footer")
    static func convertCount(_ images: Int, _ videos: Int) -> String {
        "\(plural("convert.count.images", images)), \(plural("convert.count.videos", videos))"
    }
    static let convertCancel = tr("convert.cancel")
    static let convertCancelled = tr("convert.cancelled")
    static let convertScanning = tr("convert.scanning")
    static func convertWaiting(_ count: Int) -> String { format("convert.waiting", count) }
    static let convertNext = tr("convert.next")
    static let convertErrorUnreadable = tr("convert.error.unreadable")
    static func convertErrorWrite(_ type: String) -> String { format("convert.error.write", type) }
    static let convertErrorPixels = tr("convert.error.pixels")
    static let convertErrorSave = tr("convert.error.save")
    static let convertErrorWebP = tr("convert.error.webp")
    static let convertErrorAnimated = tr("convert.error.animated")
    static let convertErrorVideo = tr("convert.error.video")
    static let convertErrorExport = tr("convert.error.export")
    static let convertErrorNoFFmpeg = tr("convert.error.ffmpegMissing")
    static func convertErrorFFmpeg(_ status: Int) -> String { format("convert.error.ffmpeg", status) }
    static func helperMissingResource(_ name: String) -> String { format("helper.error.missingResource", name) }
    static var helperDidNotStart: String { tr("helper.error.didNotStart") }
}

/// What one batch has in flight, so Cancel and quitting can stop it and remove the partial file.
final class ConversionRun: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var temporary: URL?
    private var stop: (() -> Void)?

    var isCancelled: Bool { lock.withLock { cancelled } }

    func begin(writing temporary: URL) throws {
        try lock.withLock {
            if cancelled { throw CancellationError() }
            self.temporary = temporary
        }
    }

    /// How to stop the encoder that is writing; called right away if the batch is already cancelled.
    func onCancel(_ stop: @escaping () -> Void) {
        lock.withLock {
            self.stop = stop
            if cancelled { stop() }
        }
    }

    /// Gives the finished file its name, never replacing another file.
    func keep(as wanted: URL) throws -> URL {
        try lock.withLock {
            guard !cancelled, let temporary else { throw CancellationError() }
            let output = try OutputFile.move(temporary, to: wanted)
            self.temporary = nil
            stop = nil
            return output
        }
    }

    /// Removes the unfinished file; only ever a temporary one of ours.
    func discard() {
        lock.withLock { removeTemporary() }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            stop?()
            removeTemporary()
        }
    }

    private func removeTemporary() {
        if let temporary { try? FileManager.default.removeItem(at: temporary) }
        temporary = nil
        stop = nil
    }
}

/// Shrinks and converts images (ImageIO) and videos (AVFoundation). Results go to ~/Downloads,
/// so they show up in Recent Downloads; a dropped folder becomes a new folder with the same layout.
final class MediaConverter: ObservableObject {
    static let shared = MediaConverter()

    enum ImageFormat: String, CaseIterable, Identifiable {
        case same, jpeg, png, heic, webp, avif
        var id: Self { self }
        var type: UTType? {
            switch self {
            case .same: return nil
            case .jpeg: return .jpeg
            case .png: return .png
            case .heic: return .heic
            case .webp: return .webP
            case .avif: return UTType("public.avif")
            }
        }
        var title: String {
            switch self {
            case .same: return L10n.convertSameFormat
            case .jpeg: return "JPEG"
            case .png: return "PNG"
            case .heic: return "HEIC"
            case .webp: return "WebP"
            case .avif: return "AVIF"
            }
        }

        /// AVIF needs an ImageIO that writes it; WebP is written by libwebp.
        static var available: [ImageFormat] {
            let writable = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
            return allCases.filter { $0 != .avif || writable.contains("public.avif") }
        }
    }

    enum VideoPreset: String, CaseIterable, Identifiable {
        /// HEVC at the source size: about half the size, same look.
        case smaller
        /// H.264 MP4 up to 1080p: plays everywhere.
        case mp4
        /// H.264 MP4 at 720p: smallest.
        case p720
        /// HEVC at up to 1080p: small and fast (hardware encoder).
        case hevc1080
        /// AV1 through ffmpeg (SVT-AV1): the best compression, slow.
        case av1
        /// VP9 WebM through ffmpeg: for the web.
        case webm
        var id: Self { self }
        var exportPreset: String {
            switch self {
            case .smaller: return AVAssetExportPresetHEVCHighestQuality
            case .hevc1080: return AVAssetExportPresetHEVC1920x1080
            case .mp4, .av1, .webm: return AVAssetExportPreset1920x1080
            case .p720: return AVAssetExportPreset1280x720
            }
        }
        var usesFFmpeg: Bool { self == .av1 || self == .webm }
        var fileExtension: String { self == .webm ? "webm" : "mp4" }
        var title: String {
            switch self {
            case .smaller: return L10n.convertVideoSmaller
            case .hevc1080: return L10n.convertVideoHEVC1080
            case .mp4: return L10n.convertVideoMP4
            case .p720: return L10n.convertVideo720
            case .av1: return L10n.convertVideoAV1
            case .webm: return L10n.convertVideoWebM
            }
        }

        /// AV1 and WebM only when Homebrew's ffmpeg is installed with their encoders.
        /// Asks ffmpeg the first time, so call it off the main thread.
        static var available: [VideoPreset] {
            let encoders = FFmpeg.encoders
            return allCases.filter { preset in
                switch preset {
                case .av1: return encoders.contains("libsvtav1")
                case .webm: return encoders.contains("libvpx-vp9")
                default: return true
                }
            }
        }
    }

    struct Job: Identifiable, Equatable {
        let id = UUID()
        let source: URL
        /// The planned name; the actual one once the job is done.
        var output: URL
        let isVideo: Bool
        var progress: Double = 0
        var resultSize: Int64?
        var error: String?
        var isDone: Bool { resultSize != nil || error != nil }
    }

    /// One dropped item: a file, or a folder whose media keep their relative paths.
    private struct Input {
        let file: URL
        let relativeDirectory: String?
        let rootName: String?
    }

    @Published private(set) var inputs: [URL] = []
    @Published private(set) var imageCount = 0
    @Published private(set) var videoCount = 0
    @Published var imageFormat: ImageFormat = .same
    /// Longest edge in pixels; 0 keeps the size.
    @Published var maxPixels = 0
    @Published var quality = 0.8
    @Published var videoPreset: VideoPreset = .smaller
    @Published private(set) var jobs: [Job] = []
    @Published private(set) var isRunning = false
    @Published private(set) var isScanning = false
    /// Dropped while a batch was running; loaded by `clear()` afterwards.
    @Published private(set) var waiting: [URL] = []
    @Published private(set) var videoPresets = VideoPreset.allCases.filter { !$0.usesFFmpeg }

    private var files: [Input] = []
    private var scan = 0
    private var run: ConversionRun?
    /// `LAMBA_CONVERT_OUT` redirects the output for development.
    let outputRoot = ProcessInfo.processInfo.environment["LAMBA_CONVERT_OUT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)

    var hasWork: Bool { imageCount + videoCount > 0 }
    var isFinished: Bool { !jobs.isEmpty && jobs.allSatisfy(\.isDone) }

    private init() {
        // Listing ffmpeg's encoders runs a process: never on the main thread, and not in a view body.
        DispatchQueue.global(qos: .userInitiated).async {
            let presets = VideoPreset.available
            DispatchQueue.main.async { self.videoPresets = presets }
        }
    }

    func set(_ urls: [URL]) {
        if isRunning {
            waiting += urls
        } else {
            load(waiting + urls)
        }
    }

    /// Forgets the batch and picks up what was dropped while it ran.
    func clear() {
        guard !isRunning else { return }
        load(waiting)
    }

    /// Folders are walked in the background; a newer drop replaces an unfinished walk.
    private func load(_ urls: [URL]) {
        scan += 1
        let current = scan
        waiting = []
        jobs = []
        inputs = urls
        show([])
        isScanning = !urls.isEmpty
        guard isScanning else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let found = urls.flatMap(Self.expand)
            DispatchQueue.main.async {
                guard current == self.scan else { return }
                self.show(found)
                self.isScanning = false
            }
        }
    }

    private func show(_ found: [Input]) {
        files = found
        imageCount = found.filter { Self.isImage($0.file) }.count
        videoCount = found.filter { Self.isVideo($0.file) }.count
    }

    func start() {
        guard hasWork, !isRunning else { return }
        isRunning = true
        let run = ConversionRun()
        self.run = run
        var reserved = Set<String>()
        jobs = files.compactMap { input in
            let isVideo = Self.isVideo(input.file)
            guard isVideo || Self.isImage(input.file) else { return nil }
            let output = outputURL(for: input, isVideo: isVideo, reserved: &reserved)
            return Job(source: input.file, output: output, isVideo: isVideo)
        }
        let settings = (imageFormat, maxPixels, quality, videoPreset)
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            for job in await self.currentJobs() {
                if run.isCancelled { break }
                let result: Result<URL, Error>
                do {
                    let temporary = OutputFile.temporary(for: job.output)
                    try FileManager.default.createDirectory(at: temporary.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try run.begin(writing: temporary)
                    if job.isVideo {
                        try await Self.convertVideo(job.source, to: temporary, preset: settings.3, run: run) { progress in
                            Task { @MainActor in self.update(job.id) { if !$0.isDone { $0.progress = progress } } }
                        }
                    } else {
                        try Self.convertImage(job.source, to: temporary, format: settings.0, maxPixels: settings.1, quality: settings.2)
                    }
                    result = .success(try run.keep(as: job.output))
                } catch {
                    run.discard()
                    result = .failure(error)
                }
                await MainActor.run {
                    guard self.run === run else { return }
                    self.update(job.id) {
                        $0.progress = 1
                        switch result {
                        case let .success(output):
                            $0.output = output
                            $0.resultSize = Self.fileSize(output)
                        case let .failure(error): $0.error = error.localizedDescription
                        }
                    }
                }
            }
            await MainActor.run {
                guard self.run === run else { return }
                self.run = nil
                self.isRunning = false
            }
        }
    }

    /// Stops the batch and removes the unfinished file. Also called when Lamba quits.
    func cancel() {
        guard let run else { return }
        run.cancel()
        self.run = nil
        for index in jobs.indices where !jobs[index].isDone { jobs[index].error = L10n.convertCancelled }
        isRunning = false
    }

    func showResults() {
        let outputs = jobs.filter { $0.resultSize != nil }.map(\.output)
        NSWorkspace.shared.activateFileViewerSelecting(outputs.isEmpty ? [outputRoot] : outputs)
    }

    @MainActor private func currentJobs() -> [Job] { jobs }

    @MainActor private func update(_ id: UUID, _ change: (inout Job) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[index])
    }

    // MARK: Naming

    private func outputURL(for input: Input, isVideo: Bool, reserved: inout Set<String>) -> URL {
        var directory = outputRoot
        if let root = input.rootName {
            directory.appendPathComponent("\(root) (Lamba)", isDirectory: true)
            if let relative = input.relativeDirectory, !relative.isEmpty { directory.appendPathComponent(relative, isDirectory: true) }
        }
        let base = input.file.deletingPathExtension().lastPathComponent
        let ext: String
        if isVideo {
            ext = videoPreset.fileExtension
        } else {
            ext = Self.imageType(for: input.file, format: imageFormat).preferredFilenameExtension ?? "jpg"
        }
        let output = OutputFile.free(directory.appendingPathComponent("\(base).\(ext)"), reserved: reserved)
        reserved.insert(OutputFile.key(output))
        return output
    }

    // MARK: Inputs

    private static func expand(_ url: URL) -> [Input] {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { return [] }
        guard isFolder.boolValue else { return [Input(file: url, relativeDirectory: nil, rootName: nil)] }
        let root = url.standardizedFileURL.path
        let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
        var found: [Input] = []
        while let file = enumerator?.nextObject() as? URL {
            guard isImage(file) || isVideo(file) else { continue }
            let parent = file.deletingLastPathComponent().standardizedFileURL.path
            let relative = parent.hasPrefix(root) ? String(parent.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/")) : nil
            found.append(Input(file: file, relativeDirectory: relative, rootName: url.lastPathComponent))
        }
        return found
    }

    private static func type(of url: URL) -> UTType? { UTType(filenameExtension: url.pathExtension.lowercased()) }
    static func isImage(_ url: URL) -> Bool { type(of: url)?.conforms(to: .image) == true }
    static func isVideo(_ url: URL) -> Bool { type(of: url)?.conforms(to: .movie) == true }

    /// "Same format" keeps formats ImageIO can write; anything else (WebP, RAW…) becomes JPEG.
    private static func imageType(for url: URL, format: ImageFormat) -> UTType {
        if let chosen = format.type { return chosen }
        let writable = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
        if let source = type(of: url), source == .webP || (writable.contains(source.identifier) && source != .gif) { return source }
        return .jpeg
    }

    // MARK: Converting

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    private static func convertImage(_ source: URL, to output: URL, format: ImageFormat, maxPixels: Int, quality: Double) throws {
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil) else { throw Failure(errorDescription: L10n.convertErrorUnreadable) }
        // Only one frame is written, so don't turn an animation or a multi-page scan into a still.
        let multiFrame: [UTType] = [.gif, .png, .webP, .tiff]
        if CGImageSourceGetCount(imageSource) > 1, let kind = CGImageSourceGetType(imageSource).flatMap({ UTType($0 as String) }), multiFrame.contains(kind) {
            throw Failure(errorDescription: L10n.convertErrorAnimated)
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any] ?? [:]
        let width = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
        let longest = max(width, height)
        let resize = maxPixels > 0 && longest > maxPixels

        // The thumbnail path applies the EXIF orientation, so the result needs none.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: resize ? maxPixels : max(longest, 1),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary) else {
            throw Failure(errorDescription: L10n.convertErrorUnreadable)
        }

        let type = imageType(for: source, format: format)
        var outProperties = metadata(from: properties)
        if type == .webP {
            try writeWebP(image, to: output, quality: quality, metadata: outProperties)
            return
        }
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, type.identifier as CFString, 1, nil) else {
            throw Failure(errorDescription: L10n.convertErrorWrite(type.preferredFilenameExtension ?? "?"))
        }
        outProperties[kCGImageDestinationLossyCompressionQuality] = quality
        if let color = properties[kCGImagePropertyProfileName] { outProperties[kCGImagePropertyProfileName] = color }
        CGImageDestinationAddImage(destination, image, outProperties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure(errorDescription: L10n.convertErrorSave) }
    }

    /// Capture date and camera travel with the picture. Where it was taken (GPS) deliberately
    /// doesn't: converted files are usually shared.
    private static func metadata(from properties: [CFString: Any]) -> [CFString: Any] {
        var kept: [CFString: Any] = [:]
        if var exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            // These describe the source's pixels, which may be resized and rotated.
            for key in [kCGImagePropertyExifPixelXDimension, kCGImagePropertyExifPixelYDimension, kCGImagePropertyExifSubjectArea, kCGImagePropertyExifSubjectLocation] {
                exif[key] = nil
            }
            kept[kCGImagePropertyExifDictionary] = exif
        }
        if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            kept[kCGImagePropertyTIFFDictionary] = tiff
        }
        if !kept.isEmpty { kept[kCGImagePropertyOrientation] = 1 }
        return kept
    }

    /// libwebp, lossy at the chosen quality (100 % is lossless).
    private static func writeWebP(_ image: CGImage, to output: URL, quality: Double, metadata: [CFString: Any]) throws {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { throw Failure(errorDescription: L10n.convertErrorPixels) }
        Pixels.unpremultiply(&pixels)
        var encoded: UnsafeMutablePointer<UInt8>?
        let size = quality >= 0.999
            ? WebPEncodeLosslessRGBA(pixels, Int32(width), Int32(height), Int32(width * 4), &encoded)
            : WebPEncodeRGBA(pixels, Int32(width), Int32(height), Int32(width * 4), Float(quality * 100), &encoded)
        defer { WebPFree(encoded) }
        guard size > 0, let encoded else { throw Failure(errorDescription: L10n.convertErrorWebP) }
        let data = Data(bytes: encoded, count: size)
        try (exifBlock(metadata).flatMap { addExif($0, to: data) } ?? data).write(to: output)
    }

    /// ImageIO builds the Exif block: from a one-pixel JPEG carrying the same metadata.
    private static func exifBlock(_ metadata: [CFString: Any]) -> Data? {
        let jpeg = NSMutableData()
        guard !metadata.isEmpty,
              let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let pixel = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, pixel, metadata as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return JPEGSegments.exif(in: jpeg as Data)
    }

    private static func addExif(_ exif: Data, to webp: Data) -> Data? {
        webp.withUnsafeBytes { image in
            exif.withUnsafeBytes { block -> Data? in
                guard let mux = WebPMuxNew() else { return nil }
                defer { WebPMuxDelete(mux) }
                var imageData = WebPData(bytes: image.bindMemory(to: UInt8.self).baseAddress, size: image.count)
                var exifData = WebPData(bytes: block.bindMemory(to: UInt8.self).baseAddress, size: block.count)
                var assembled = WebPData(bytes: nil, size: 0)
                defer { WebPDataClear(&assembled) }
                guard WebPMuxSetImage(mux, &imageData, 0) == WEBP_MUX_OK,
                      WebPMuxSetChunk(mux, "EXIF", &exifData, 0) == WEBP_MUX_OK,
                      WebPMuxAssemble(mux, &assembled) == WEBP_MUX_OK, let bytes = assembled.bytes else { return nil }
                return Data(bytes: bytes, count: assembled.size)
            }
        }
    }

    private static func convertVideo(_ source: URL, to output: URL, preset: VideoPreset, run: ConversionRun, progress: @escaping (Double) -> Void) async throws {
        if preset.usesFFmpeg { return try await FFmpeg.convert(source, to: output, preset: preset, run: run, progress: progress) }
        let asset = AVURLAsset(url: source)
        guard let session = AVAssetExportSession(asset: asset, presetName: preset.exportPreset) else {
            throw Failure(errorDescription: L10n.convertErrorVideo)
        }
        session.outputURL = output
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        // Keeps the capture date and camera but not where it was filmed.
        session.metadata = ((try? await asset.load(.metadata)) ?? []).filter { item in
            item.commonKey != .commonKeyLocation && item.identifier?.rawValue.lowercased().contains("location") != true
        }
        // Cancel may have come while the metadata loaded, and a cancelled session must not be started.
        if run.isCancelled { throw CancellationError() }

        let ticker = Task {
            while !Task.isCancelled {
                progress(Double(session.progress))
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { done.resume() }
            // Only once it has started: `onCancel` stops right away if Cancel already came.
            run.onCancel { session.cancelExport() }
        }
        ticker.cancel()
        guard session.status == .completed else { throw session.error ?? Failure(errorDescription: L10n.convertErrorExport) }
    }

    static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }
}

// MARK: - Tile

/// Drop images, videos or folders here to shrink or convert them.
struct ConvertTile: View {
    @ObservedObject var converter = MediaConverter.shared
    var onDark = false
    /// In the islands Dock the whole right island takes the drop instead.
    var acceptsDrop = true
    @State private var frame: CGRect = .zero
    @State private var targeted = false

    private var ink: Color { onDark ? .white : .primary }

    var body: some View {
        Button(action: open) {
            ZStack {
                Image(systemName: converter.isRunning ? "arrow.triangle.2.circlepath" : "wand.and.stars")
                    .font(.system(size: 17))
                    .foregroundStyle(targeted ? Color.accentColor : ink.opacity(0.75))
                    .rotationEffect(.degrees(converter.isRunning ? 360 : 0))
                    .animation(converter.isRunning ? .linear(duration: 1.2).repeatForever(autoreverses: false) : .default, value: converter.isRunning)
            }
            .frame(width: 40, height: 40)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(targeted ? Color.accentColor.opacity(0.2) : ink.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.accentColor, lineWidth: targeted ? 2 : 0))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .scaleEffect(targeted ? 1.08 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: targeted)
        }
        .buttonStyle(.plain)
        .help(L10n.convertTitle)
        .accessibilityLabel(L10n.convertTitle)
        .frame(maxHeight: .infinity)
        .modifier(AnchorReader(frame: $frame))
        .onDrop(of: acceptsDrop ? [.fileURL] : [], isTargeted: $targeted) { providers in
            FileDrop.load(providers) { urls in
                converter.set(urls)
                DockPopover.shared.close()
                open()
            }
            return true
        }
    }

    private func open() {
        DockPopover.shared.toggle(id: "convert", anchor: frame) { ConvertPopover(converter: converter) }
    }
}

// MARK: - Popover

struct ConvertPopover: View {
    @ObservedObject var converter: MediaConverter

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if !converter.jobs.isEmpty {
                results
            } else if converter.isScanning {
                scanning
            } else if converter.hasWork {
                options
            } else {
                empty
            }
            Text(L10n.convertFooter).font(.system(size: 10.5)).foregroundStyle(.tertiary)
        }
        .padding(14)
        .frame(width: 320)
    }

    private var scanning: some View {
        VStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(L10n.convertScanning).font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 100)
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Image(systemName: "square.and.arrow.down.on.square").font(.system(size: 24)).foregroundStyle(.secondary)
            Text(converter.inputs.isEmpty ? L10n.convertDropHint : L10n.convertNothing)
                .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 100)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "wand.and.stars").foregroundStyle(Color.accentColor)
            Text(L10n.convertTitle)
            Spacer()
            if converter.hasWork {
                Text(L10n.convertCount(converter.imageCount, converter.videoCount))
                    .font(.system(size: 11, weight: .regular)).foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 13, weight: .semibold))
    }

    @ViewBuilder private var options: some View {
        if converter.imageCount > 0 {
            section(L10n.convertImages) {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    GridRow {
                        Text(L10n.convertFormat).foregroundStyle(.secondary)
                        Picker("", selection: $converter.imageFormat) {
                            ForEach(MediaConverter.ImageFormat.available) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                    }
                    GridRow {
                        Text(L10n.convertSize).foregroundStyle(.secondary)
                        Picker("", selection: $converter.maxPixels) {
                            Text(L10n.convertOriginalSize).tag(0)
                            ForEach([3840, 2560, 1920, 1280, 800], id: \.self) { Text("\($0) px").tag($0) }
                        }
                        .labelsHidden()
                    }
                    if converter.imageFormat != .png {
                        GridRow {
                            Text(L10n.convertQuality).foregroundStyle(.secondary)
                            HStack(spacing: 6) {
                                Slider(value: $converter.quality, in: 0.3...1).controlSize(.small)
                                Text("\(Int(converter.quality * 100))%").font(.system(size: 11).monospacedDigit()).frame(width: 34, alignment: .trailing)
                            }
                        }
                    }
                }
                .controlSize(.small)
            }
        }
        if converter.videoCount > 0 {
            section(L10n.convertVideos) {
                Picker("", selection: $converter.videoPreset) {
                    ForEach(converter.videoPresets) { Text($0.title).tag($0) }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            }
        }
        HStack {
            Button(L10n.convertClear, action: converter.clear).buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(.secondary)
            Spacer()
            Button(action: converter.start) {
                Text(L10n.convertStart)
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .background(Capsule().fill(Color.accentColor))
                    .foregroundStyle(.white)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(converter.jobs) { JobRow(job: $0) }
                }
            }
            .frame(height: min(CGFloat(converter.jobs.count) * 40, 280))
            if !converter.waiting.isEmpty {
                Text(L10n.convertWaiting(converter.waiting.count)).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if converter.isRunning {
                runningBar
            } else if converter.isFinished {
                finishedBar
            }
        }
    }

    private var runningBar: some View {
        HStack {
            Spacer()
            Button(L10n.convertCancel, action: converter.cancel).buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(.secondary)
        }
    }

    private var finishedBar: some View {
        HStack {
            Label(L10n.convertDone, systemImage: "checkmark.circle.fill")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.green)
            Spacer()
            Button(converter.waiting.isEmpty ? L10n.convertClear : L10n.convertNext, action: converter.clear)
                .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(.secondary)
            Button(action: {
                DockPopover.shared.close()
                converter.showResults()
            }) {
                Text(L10n.convertShow)
                    .font(.system(size: 11.5, weight: .medium))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 12, weight: .medium))
            content().font(.system(size: 11.5))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.05)))
    }
}

private struct JobRow: View {
    let job: MediaConverter.Job

    var body: some View {
        HStack(spacing: 8) {
            Thumbnail(url: job.resultSize != nil ? job.output : job.source, size: 28).frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(job.output.lastPathComponent).font(.system(size: 11.5)).lineLimit(1).truncationMode(.middle)
                if let error = job.error {
                    Text(error).font(.system(size: 10)).foregroundStyle(Theme.orange).lineLimit(1)
                } else if let size = job.resultSize {
                    Text(sizes(size)).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                } else {
                    ProgressView(value: job.progress).progressViewStyle(.linear).controlSize(.mini)
                }
            }
        }
    }

    private func sizes(_ result: Int64) -> String {
        let before = MediaConverter.fileSize(job.source)
        let format = { (bytes: Int64) in ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
        guard before > 0 else { return format(result) }
        let change = Int((Double(result) / Double(before) - 1) * 100)
        return "\(format(before)) → \(format(result))  (\(change > 0 ? "+" : "")\(change)%)"
    }
}
