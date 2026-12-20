import AVFoundation
import CoreVideo
import Foundation
import LaochenCore

public enum ExportCodec: String, Codable, Sendable, CaseIterable {
    case h264, hevc

    public static func parse(_ text: String) throws -> ExportCodec {
        guard let c = ExportCodec(rawValue: text.lowercased()) else {
            throw LaochenError(.invalidValue, "Unknown codec \"\(text)\".", hint: "Use h264 or hevc.")
        }
        return c
    }
}

public enum ExportFormat: String, Codable, Sendable, CaseIterable {
    case mp4, gif
}

public struct GifExportSettings: Codable, Equatable, Sendable {
    public var width: Int
    public var fps: Double
    public var aspect: String?
    public var layer: RenderLayer

    public init(width: Int = 900, fps: Double = 12, aspect: String? = nil, layer: RenderLayer = .composed) {
        self.width = width
        self.fps = fps
        self.aspect = aspect
        self.layer = layer
    }
}

public struct ExportOptions: Sendable {
    public var output: URL
    public var codec: ExportCodec
    public var canvas: CanvasSize
    public var fps: Int
    /// Timeline range to export; nil = the whole timeline.
    public var range: ClosedRange<Double>?
    /// Write the whole camera picture (`camera.mov`: uncropped, not mirrored, no background, no audio) with the
    /// project's cuts and speed, instead of the composed frame. `canvas` is then only a hint: the file has the
    /// camera's own (even) size.
    public var cameraOnly: Bool
    /// Non-nil when this export writes an animated GIF instead of an MP4.
    public var gif: GifExportSettings?

    public init(output: URL, codec: ExportCodec, canvas: CanvasSize, fps: Int, range: ClosedRange<Double>? = nil,
                cameraOnly: Bool = false, gif: GifExportSettings? = nil) {
        self.output = output
        self.codec = codec
        self.canvas = canvas
        self.fps = fps
        self.range = range
        self.cameraOnly = cameraOnly
        self.gif = gif
    }

    /// Options from the CLI-level strings, falling back to `project.export`.
    public static func resolve(project: Project, output: URL, codec: String?, aspect: String?, resolution: String?,
                               fps: Double?, range: ClosedRange<Double>?) throws -> ExportOptions {
        let codecName = codec ?? project.export.codec
        let chosenCodec = (try? ExportCodec.parse(codecName)) ?? .hevc
        if let codec { _ = try ExportCodec.parse(codec) }
        let rate = fps ?? project.export.fps
        guard rate.isFinite, rate >= 1, rate <= 120, rate == rate.rounded() else {
            throw LaochenError(.invalidValue, "fps must be a whole number between 1 and 120.", hint: "Use 30 or 60.")
        }
        let canvas = try OutputSizing.resolve(aspect: aspect, resolution: resolution, defaults: project.export,
                                              sourceSize: project.sources.screen.size)
        return ExportOptions(output: output, codec: chosenCodec, canvas: canvas, fps: Int(rate), range: range)
    }
}

/// One file of an export: an aspect, where it goes and its canvas.
public struct ExportItemPlan: Equatable, Sendable {
    public var aspect: String
    public var output: URL
    public var canvas: CanvasSize
    /// The camera-only file (`--camera-out`): `aspect` is `"camera"`.
    public var isCamera: Bool
    public init(aspect: String, output: URL, canvas: CanvasSize, isCamera: Bool = false) {
        self.aspect = aspect; self.output = output; self.canvas = canvas; self.isCamera = isCamera
    }

    /// The identity of the camera-only item in `export.status` `items`.
    public static let cameraAspect = "camera"
}

/// What one export action writes: one file per aspect, all with the same codec, fps and range, so frame counts
/// and audio are identical.
public struct ExportPlan: Sendable {
    public var items: [ExportItemPlan]
    public var codec: ExportCodec
    public var fps: Int
    public var range: ClosedRange<Double>?
    public var gif: GifExportSettings?

    public init(items: [ExportItemPlan], codec: ExportCodec, fps: Int, range: ClosedRange<Double>? = nil,
                gif: GifExportSettings? = nil) {
        self.items = items; self.codec = codec; self.fps = fps; self.range = range; self.gif = gif
    }

    public func options(for item: ExportItemPlan) -> ExportOptions {
        ExportOptions(output: item.output, codec: codec, canvas: item.canvas, fps: fps, range: range,
                      cameraOnly: item.isCamera, gif: gif)
    }

    /// Resolves a single-item animated GIF export plan using the same validation rules as `GifExporter`.
    public static func resolveGif(project: Project, output: URL, aspect: String?, width: Int = 900,
                                  fps: Double = 12, layer: RenderLayer = .composed,
                                  range: ClosedRange<Double>? = nil) throws -> ExportPlan {
        guard fps.isFinite, fps >= 1, fps <= 30 else {
            throw LaochenError(.invalidValue, "GIF fps must be between 1 and 30.", hint: "Use a rate like 10, 12, or 15.")
        }
        guard (160...1920).contains(width) else {
            throw LaochenError(.invalidValue, "GIF width must be between 160 and 1920 pixels.")
        }
        let resolvedAspect = RenderService.effectiveAspect(aspect, layer: layer)
        let effectiveProject = RenderService.applyLayer(layer, to: project)
        let canvas = try OutputSizing.resolve(
            aspect: resolvedAspect,
            resolution: nil,
            width: width,
            defaults: effectiveProject.export,
            sourceSize: effectiveProject.sources.screen.size
        )
        let aspectLabel = resolvedAspect ?? project.export.aspect
        let item = ExportItemPlan(aspect: aspectLabel, output: output, canvas: canvas)
        let settings = GifExportSettings(width: width, fps: fps, aspect: aspect, layer: layer)
        return ExportPlan(items: [item], codec: .hevc, fps: max(1, Int(fps.rounded())), range: range, gif: settings)
    }

    /// `demo.mp4` -> `demo-4x3.mp4` when an export writes several aspects; unchanged for one.
    public static func itemURL(output: URL, aspect: String, multiple: Bool) -> URL {
        guard multiple else { return output }
        let tag = aspect.replacingOccurrences(of: ":", with: "x")
        let ext = output.pathExtension
        let base = output.deletingPathExtension().lastPathComponent + "-" + tag
        return output.deletingLastPathComponent().appendingPathComponent(ext.isEmpty ? base : base + "." + ext)
    }

    /// Plan from the CLI-level strings. `aspect` (one) and `aspects` (a list) are exclusive; neither means the
    /// project's `exportAspects`.
    /// `cameraOut` adds the camera-only file as the last item; `cameraSize` is the camera picture's size when
    /// `sources.camera.size` is not stored.
    public static func resolve(project: Project, output: URL, codec: String?, aspect: String?, aspects: [String]?,
                               resolution: String?, fps: Double?, range: ClosedRange<Double>?,
                               cameraOut: URL? = nil, cameraSize: [Int]? = nil) throws -> ExportPlan {
        if aspect != nil, aspects != nil {
            throw LaochenError(.invalidValue, "Give aspect or aspects, not both.", hint: "Use aspects for several, such as 4:3,3:4.")
        }
        var chosen: [AspectRatio]
        if let aspect { chosen = [try AspectRatio.parse(aspect)] }
        else {
            let names = aspects ?? project.export.exportAspects
            guard !names.isEmpty else { throw LaochenError(.invalidValue, "No aspect given.", hint: "Use 4:3,3:4 or one aspect.") }
            chosen = try names.map(AspectRatio.parse)
            guard Set(chosen).count == chosen.count else {
                throw LaochenError(.invalidValue, "An aspect is listed twice.", hint: "List each aspect once, such as 4:3,3:4.")
            }
        }
        chosen.sort { AspectRatio.allCases.firstIndex(of: $0)! < AspectRatio.allCases.firstIndex(of: $1)! }
        let multiple = chosen.count > 1
        if multiple, let resolution, case .exact = try OutputSizing.parseResolution(resolution) {
            throw LaochenError(.invalidValue, "An exact size such as \(resolution) cannot be used with several aspects.",
                               hint: "Use a named size such as 1080p (the short side).")
        }
        var items: [ExportItemPlan] = []
        var base: ExportOptions?
        for a in chosen {
            let url = itemURL(output: output, aspect: a.rawValue, multiple: multiple)
            let o = try ExportOptions.resolve(project: project, output: url, codec: codec, aspect: a.rawValue,
                                              resolution: resolution, fps: fps, range: range)
            base = base ?? o
            items.append(ExportItemPlan(aspect: a.rawValue, output: url, canvas: o.canvas))
        }
        if let cameraOut {
            guard let source = project.sources.camera else {
                throw LaochenError(.notSupported, "This project has no camera recording, so there is nothing for --camera-out.",
                                   hint: "Record with `laochen record start --camera`.")
            }
            guard let size = cameraSize ?? source.size, size.count == 2, size[0] > 0, size[1] > 0 else {
                throw LaochenError(.videoUnreadable, "The size of \(source.file) is unknown.")
            }
            guard !items.contains(where: { $0.output.standardizedFileURL == cameraOut.standardizedFileURL }) else {
                throw LaochenError(.invalidValue, "--camera-out must be a different file from the aspect outputs.")
            }
            items.append(ExportItemPlan(aspect: ExportItemPlan.cameraAspect, output: cameraOut,
                                        canvas: CanvasSize(width: size[0] & ~1, height: size[1] & ~1), isCamera: true))
        }
        return ExportPlan(items: items, codec: base!.codec, fps: base!.fps, range: range)
    }
}

public struct ExportProgress: Codable, Equatable, Sendable {
    public var framesDone: Int
    public var totalFrames: Int
    public var fraction: Double
    public var elapsed: Double
    public init(framesDone: Int, totalFrames: Int, fraction: Double, elapsed: Double) {
        self.framesDone = framesDone; self.totalFrames = totalFrames; self.fraction = fraction; self.elapsed = elapsed
    }
}

public struct ExportResult: Codable, Equatable, Sendable {
    public var path: String
    public var width: Int
    public var height: Int
    public var fps: Int
    public var codec: String
    public var frames: Int
    public var duration: Double
    public var hasAudio: Bool
    public var audioNote: String?
    public var bytes: Int
    public var seconds: Double
    /// Seconds of video produced per second of work.
    public var speedFactor: Double
    public var framesPerSecond: Double

    public init(path: String, width: Int, height: Int, fps: Int, codec: String, frames: Int, duration: Double,
                hasAudio: Bool, audioNote: String? = nil, bytes: Int, seconds: Double,
                speedFactor: Double, framesPerSecond: Double) {
        self.path = path
        self.width = width
        self.height = height
        self.fps = fps
        self.codec = codec
        self.frames = frames
        self.duration = duration
        self.hasAudio = hasAudio
        self.audioNote = audioNote
        self.bytes = bytes
        self.seconds = seconds
        self.speedFactor = speedFactor
        self.framesPerSecond = framesPerSecond
    }
}

public final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    public init() {}
    public func cancel() { lock.lock(); value = true; lock.unlock() }
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

private final class Unchecked<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

public enum Exporter {
    /// Loads the cursor track of a project package, if it has one.
    public static func loadCursor(project: Project, packageURL: URL) -> CursorTrack? {
        guard let file = project.sources.cursor?.file,
              let data = try? Data(contentsOf: packageURL.appendingPathComponent(file)) else { return nil }
        return CursorTrack.parse(data)
    }

    /// Frame times of an export: constant fps from the range start. Pure, so tests can check it.
    public static func frameCount(duration: Double, fps: Int) -> Int { max(1, Int((duration * Double(fps) + 1e-6).rounded(.down))) }

    /// The camera picture at a timeline time (same cuts and speed as the screen) copied into an output frame. The
    /// output is the picture's even size; an odd last row or column is dropped.
    static func copyCameraFrame(_ video: SourceVideo, timeMap: TimeMap, timelineTime: Double, into pb: CVPixelBuffer) throws {
        guard let loc = timeMap.source(forTimeline: timelineTime) ?? timeMap.source(forTimeline: timelineTime, edge: .end) else {
            throw LaochenError(.emptyTimeline, "The timeline is empty.")
        }
        guard let frame = try video.frame(at: loc.source) else {
            throw LaochenError(.exportFailed, "The camera video has no frame at source time \(f3(loc.source)).")
        }
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []); CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let src = CVPixelBufferGetBaseAddress(frame), let dst = CVPixelBufferGetBaseAddress(pb) else {
            throw LaochenError(.exportFailed, "Cannot read the camera frame.")
        }
        let w = min(CVPixelBufferGetWidth(frame), CVPixelBufferGetWidth(pb)), h = min(CVPixelBufferGetHeight(frame), CVPixelBufferGetHeight(pb))
        let srcStride = CVPixelBufferGetBytesPerRow(frame), dstStride = CVPixelBufferGetBytesPerRow(pb)
        for y in 0..<h { memcpy(dst + y * dstStride, src + y * srcStride, w * 4) }
    }

    public static func export(project: Project, packageURL: URL, options: ExportOptions,
                              cancel: CancellationFlag = CancellationFlag(),
                              progress: @escaping @Sendable (ExportProgress) -> Void) async throws -> ExportResult {
        let started = Date()
        let timelineDuration = project.timelineDuration
        guard timelineDuration > 0 else { throw LaochenError(.emptyTimeline, "The timeline is empty.") }
        let range = options.range ?? 0...timelineDuration
        guard range.lowerBound >= 0, range.upperBound <= timelineDuration + 1e-6, range.upperBound - range.lowerBound > 0.001 else {
            throw LaochenError(.invalidRange, "Export range \(f3(range.lowerBound))...\(f3(range.upperBound)) is outside the timeline (0...\(f3(timelineDuration))).")
        }
        let rangeDuration = min(range.upperBound, timelineDuration) - range.lowerBound
        let total = frameCount(duration: rangeDuration, fps: options.fps)

        // Either the composed frames, or (camera-only) the camera picture as it is.
        var renderer: ProjectRenderer?
        var cameraVideo: SourceVideo?
        var chosenCanvas = options.canvas
        if options.cameraOnly {
            guard let source = project.sources.camera else {
                throw LaochenError(.notSupported, "This project has no camera recording.", hint: "Record with `laochen record start --camera`.")
            }
            let video = try await SourceVideo.open(url: packageURL.appendingPathComponent(source.file), label: "camera")
            cameraVideo = video
            chosenCanvas = CanvasSize(width: max(2, Int(video.naturalSize.width) & ~1), height: max(2, Int(video.naturalSize.height) & ~1))
        } else {
            let r = try await ProjectRenderer.open(project: project, packageURL: packageURL,
                                                   cursorTrack: loadCursor(project: project, packageURL: packageURL))
            r.shutter = FrameComposer.shutterFraction / Double(options.fps)
            renderer = r
        }
        let canvas = chosenCanvas
        let audio = options.cameraOnly ? nil : try await ExportAudio.prepare(project: project, packageURL: packageURL,
                                                  range: range.lowerBound...(range.lowerBound + rangeDuration))

        let url = options.output
        let tempURL = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).tmp-\(UUID().uuidString).mp4")
        var committed = false
        defer { if !committed { Self.removeTempArtifacts(for: tempURL) } }

        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: tempURL, fileType: .mp4) } catch {
            throw LaochenError(.exportFailed, "Cannot create \(url.path): \(error.localizedDescription)")
        }
        writer.shouldOptimizeForNetworkUse = true
        let pixels = Double(canvas.width * canvas.height)
        let bitrate = Int(min(max(pixels * Double(options.fps) * (options.codec == .hevc ? 0.05 : 0.08), 2_000_000), 120_000_000))
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoExpectedSourceFrameRateKey: options.fps,
            AVVideoMaxKeyFrameIntervalKey: options.fps * 2,
        ]
        if options.codec == .h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: options.codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: canvas.width,
            AVVideoHeightKey: canvas.height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: compression,
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: canvas.width,
            kCVPixelBufferHeightKey as String: canvas.height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        guard writer.canAdd(videoInput) else { throw LaochenError(.exportFailed, "The video encoder rejected these settings.") }
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput?
        if audio != nil {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: ExportAudio.sampleRate,
                AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 160_000,
            ])
            a.expectsMediaDataInRealTime = false
            guard writer.canAdd(a) else { throw LaochenError(.exportFailed, "The audio encoder rejected these settings.") }
            writer.add(a)
            audioInput = a
        }
        guard writer.startWriting() else {
            throw LaochenError(.exportFailed, "Cannot start writing: \(writer.error?.localizedDescription ?? "unknown error")")
        }
        writer.startSession(atSourceTime: .zero)

        let rendererBox = renderer.map(Unchecked.init)
        let cameraBox = cameraVideo.map(Unchecked.init)
        let timeMap = project.timeMap
        let writerBox = Unchecked(writer)
        let inputBox = Unchecked(videoInput)
        let adaptorBox = Unchecked(adaptor)
        let audioInputBox = audioInput.map(Unchecked.init)
        let audioBox = audio.map(Unchecked.init)
        let fps = options.fps
        let start = range.lowerBound

        let failure: LaochenError? = await withCheckedContinuation { (cont: CheckedContinuation<LaochenError?, Never>) in
            let thread = Thread {
                let group = DispatchGroup()
                if let audioBox, let audioInputBox {
                    group.enter()
                    let t = Thread {
                        ExportAudio.pump(audioBox.value, into: audioInputBox.value, writer: writerBox.value, cancel: cancel)
                        group.leave()
                    }
                    t.name = "laochen.export.audio"
                    t.start()
                }
                var failed: LaochenError?
                progress(ExportProgress(framesDone: 0, totalFrames: total, fraction: 0, elapsed: 0))
                let writer = writerBox.value, input = inputBox.value, adaptor = adaptorBox.value
                do {
                    for i in 0..<total {
                        if cancel.isCancelled { throw LaochenError(.exportCancelled, "The export was cancelled.") }
                        while !input.isReadyForMoreMediaData {
                            if writer.status == .failed { throw LaochenError(.exportFailed, "Encoding failed: \(writer.error?.localizedDescription ?? "unknown error")") }
                            if cancel.isCancelled { throw LaochenError(.exportCancelled, "The export was cancelled.") }
                            usleep(500)
                        }
                        guard let pool = adaptor.pixelBufferPool else { throw LaochenError(.exportFailed, "No pixel buffer pool.") }
                        var pb: CVPixelBuffer?
                        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb) == kCVReturnSuccess, let pb else {
                            throw LaochenError(.exportFailed, "Cannot allocate a frame buffer.")
                        }
                        let time = start + Double(i) / Double(fps)
                        if let rendererBox {
                            try rendererBox.value.render(timelineTime: time, canvas: canvas, into: pb)
                        } else if let cameraBox {
                            try Self.copyCameraFrame(cameraBox.value, timeMap: timeMap, timelineTime: time, into: pb)
                        }
                        CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
                        CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
                        CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
                        guard adaptor.append(pb, withPresentationTime: CMTime(value: Int64(i), timescale: Int32(fps))) else {
                            throw LaochenError(.exportFailed, "Encoding failed: \(writer.error?.localizedDescription ?? "unknown error")")
                        }
                        let done = i + 1
                        if done % 5 == 0 || done == total {
                            progress(ExportProgress(framesDone: done, totalFrames: total, fraction: Double(done) / Double(total),
                                                    elapsed: Date().timeIntervalSince(started)))
                        }
                    }
                    input.markAsFinished()
                } catch let e as LaochenError {
                    failed = e
                } catch let other {
                    failed = LaochenError(.exportFailed, "\(other)")
                }
                if failed != nil { cancel.cancel() }   // stops the audio thread too
                group.wait()
                cont.resume(returning: failed)
            }
            thread.name = "laochen.export.video"
            thread.stackSize = 8 << 20
            thread.start()
        }

        if let failure {
            writer.cancelWriting()
            Self.removeTempArtifacts(for: tempURL)
            throw failure
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            Self.removeTempArtifacts(for: tempURL)
            throw LaochenError(.exportFailed, "Could not finish the file: \(writer.error?.localizedDescription ?? "unknown error")")
        }
        do {
            try Self.replaceAtomically(at: url, with: tempURL)
            committed = true
        } catch {
            throw LaochenError(.exportFailed, "Could not replace \(url.path): \(error.localizedDescription)")
        }
        let seconds = Date().timeIntervalSince(started)
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        let videoSeconds = Double(total) / Double(fps)
        return ExportResult(path: url.path, width: canvas.width, height: canvas.height, fps: fps, codec: options.codec.rawValue,
                            frames: total, duration: videoSeconds, hasAudio: audio != nil, audioNote: audio?.note, bytes: size,
                            seconds: seconds, speedFactor: videoSeconds / max(seconds, 1e-6),
                            framesPerSecond: Double(total) / max(seconds, 1e-6))
    }

    /// Removes `tempURL` and any staging sidecar created by `AVAssetWriter` (`.sb-*`) or `ImageIO` (`..<name>-*`).
    static func removeTempArtifacts(for tempURL: URL, fileManager: FileManager = .default) {
        try? fileManager.removeItem(at: tempURL)
        let dir = tempURL.deletingLastPathComponent()
        let name = tempURL.lastPathComponent
        guard let entries = try? fileManager.contentsOfDirectory(atPath: dir.path) else { return }
        let sbPrefix = name + ".sb-"
        let imageIOPrefix = "." + name + "-"
        for entry in entries where entry.hasPrefix(sbPrefix) || entry.hasPrefix(imageIOPrefix) {
            try? fileManager.removeItem(at: dir.appendingPathComponent(entry))
        }
    }

    /// Replaces `destination` with `tempURL` atomically without deleting `destination` beforehand.
    static func replaceAtomically(at destination: URL, with tempURL: URL, fileManager: FileManager = .default) throws {
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: tempURL)
        } else {
            try fileManager.moveItem(at: tempURL, to: destination)
        }
    }
}
