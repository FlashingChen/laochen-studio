import AppKit
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import LaochenCore
@preconcurrency import ScreenCaptureKit

public struct RecordingOptions: Sendable {
    public var target: CaptureTargetSpec
    public var cameraOnly: Bool
    public var microphone: Bool
    /// Microphone device id from `record list-targets`; nil means the default microphone.
    public var microphoneDeviceID: String?
    public var systemAudio: Bool
    /// Record the webcam into camera.mov.
    public var camera: Bool
    /// Camera device id from `record list-targets`; nil means the default camera.
    public var cameraDeviceID: String?
    public var codec: String
    public var fps: Int
    public var output: URL

    public init(target: CaptureTargetSpec = .display(id: nil), cameraOnly: Bool = false, microphone: Bool = false, microphoneDeviceID: String? = nil,
                systemAudio: Bool = false, camera: Bool = false, cameraDeviceID: String? = nil,
                codec: String = "hevc", fps: Int = 60, output: URL) {
        self.target = target
        self.cameraOnly = cameraOnly
        self.microphone = microphone
        self.microphoneDeviceID = microphoneDeviceID
        self.systemAudio = systemAudio
        self.camera = camera
        self.cameraDeviceID = cameraDeviceID
        self.codec = codec
        self.fps = fps
        self.output = output
    }
}

public enum RecordingState: String, Codable, Sendable {
    case idle, starting, recording, paused, stopping
}

public struct RecordingStatus: Codable, Equatable, Sendable {
    public var state: RecordingState
    public var path: String?
    public var target: String?
    /// Seconds recorded so far (paused time excluded).
    public var elapsed: Double
    public var frames: Int
    public var droppedFrames: Int
    public var cursorEvents: Int
    public var microphone: Bool
    public var systemAudio: Bool
    public var camera: Bool = false
    public var codec: String?
    /// `eventTap` (mouse, scroll, keys), `nsevent` (mouse and scroll) or none.
    public var inputSource: String?
    public var keyEventsCaptured: Bool
    public var warnings: [String]

    public static let idle = RecordingStatus(state: .idle, path: nil, target: nil, elapsed: 0, frames: 0, droppedFrames: 0,
                                             cursorEvents: 0, microphone: false, systemAudio: false, camera: false, codec: nil,
                                             inputSource: nil, keyEventsCaptured: false, warnings: [])
}

public struct RecordingResult: Sendable {
    public var package: ProjectPackage
    public var project: Project
    public var status: RecordingStatus
    public var warnings: [String]
}

/// One recording: ScreenCaptureKit stream -> screen.mov, mic.wav, system.wav, plus cursor.jsonl.
/// All samples are stamped onto one clock whose zero is the first video frame.
public final class RecordingSession: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    public static let marker = "recording.json"

    public let options: RecordingOptions
    public let package: ProjectPackage

    private let clock = RecordingClock()
    private let sampleQueue = DispatchQueue(label: "laochen.capture.samples", qos: .userInteractive)
    private let lock = NSLock()

    // Guarded by `lock`.
    private var state: RecordingState = .starting
    private var streamError: String?
    private var warnings: [String] = []
    private var targetSummary = ""

    // Touched only on `sampleQueue` (and after it has drained).
    private var video: ScreenFileWriter?
    private var micWriter: WavTrackWriter?
    private var systemWriter: WavTrackWriter?
    private var pending: [(sample: CMSampleBuffer, mic: Bool)] = []
    private var sawFirstFrame = false
    private var lastVideoSeconds = 0.0

    private var stream: SCStream?
    private var camera: CameraRecorder?
    private var microphoneEngine: AVAudioEngine?
    private var recorder: CursorRecorder?
    private var geometry: CaptureGeometry?
    private let cursorLog = CursorLog()
    private var resolved: ResolvedTarget?

    public init(options: RecordingOptions) {
        self.options = options
        self.package = ProjectPackage(url: options.output)
    }

    // MARK: Status

    public func status() -> RecordingStatus {
        lock.lock()
        let st = state, err = streamError, warn = warnings, summary = targetSummary
        lock.unlock()
        var w = warn
        if let lost = camera?.lostWarning { w.append("Camera: \(lost) The recording went on and keeps the picture captured until then.") }
        if let err { w.append("The capture stream reported an error: \(err)") }
        let elapsed: Double
        switch st {
        case .recording, .paused, .stopping: elapsed = clock.duration(stoppingAt: hostSeconds())
        default: elapsed = 0
        }
        let (frames, dropped) = sampleQueue.sync { (video?.frames ?? camera?.frames ?? 0, video?.dropped ?? 0) }
        return RecordingStatus(
            state: st, path: package.url.path, target: summary, elapsed: elapsed, frames: frames, droppedFrames: dropped,
            cursorEvents: cursorLog.count, microphone: options.microphone, systemAudio: options.systemAudio,
            camera: options.camera || options.cameraOnly, codec: video?.codecName, inputSource: recorder?.source, keyEventsCaptured: recorder?.keyEventsCaptured ?? false,
            warnings: w)
    }

    private func setState(_ s: RecordingState) {
        lock.lock(); state = s; lock.unlock()
    }

    private func warn(_ message: String) {
        lock.lock(); warnings.append(message); lock.unlock()
    }

    // MARK: Start

    @MainActor
    public func start() async throws {
        if options.cameraOnly && options.systemAudio {
            throw LaochenError(.invalidValue, "System audio capture is unavailable in camera-only mode because it requires ScreenCaptureKit.",
                               hint: "Turn off --system-audio, or record a screen source.")
        }
        let permissions = PermissionStatus.current()
        guard options.cameraOnly || permissions.screenRecording else {
            _ = CGRequestScreenCaptureAccess() // shows the macOS prompt once; the grant only applies after a restart
            throw Permissions.screenRecordingDenied()
        }
        if options.microphone {
            guard await Permissions.ensureMicrophone() else { throw Permissions.microphoneDenied() }
        }
        if options.camera || options.cameraOnly {
            // The person or agent asked for the camera, so macOS may ask once.
            guard await Permissions.ensureCamera() else { throw Permissions.cameraDenied() }
        }
        let target = options.cameraOnly ? nil : try await CaptureTargets.resolve(options.target)
        resolved = target
        lock.withLock { targetSummary = target?.summary ?? "Camera only" }

        _ = try ProjectPackage.createEmpty(at: options.output)
        do {
            if options.cameraOnly { try await startCameraOnly() }
            else if let target { try await startCapture(target: target, permissions: permissions) }
        } catch {
            await abort()
            try? FileManager.default.removeItem(at: package.url)
            throw (error as? LaochenError) ?? CaptureTargets.mapCaptureError(error)
        }
    }

    @MainActor
    private func startCapture(target: ResolvedTarget, permissions: PermissionStatus) async throws {
        let marker: [String: Any] = ["state": "recording", "pid": Int(ProcessInfo.processInfo.processIdentifier),
                                     "startedAt": ISO8601DateFormatter().string(from: Date())]
        try JSONSerialization.data(withJSONObject: marker).write(to: package.url.appendingPathComponent(Self.marker))

        let writer = try ScreenFileWriter(url: package.url.appendingPathComponent("screen.mov"), size: target.pixelSize,
                                          codec: options.codec, fps: options.fps)
        sampleQueue.sync { video = writer }

        if options.microphone { micWriter = WavTrackWriter(url: package.url.appendingPathComponent("mic.wav")) }
        if options.systemAudio { systemWriter = WavTrackWriter(url: package.url.appendingPathComponent("system.wav")) }

        let config = SCStreamConfiguration()
        config.width = Int(target.pixelSize.width)
        config.height = Int(target.pixelSize.height)
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(options.fps))
        config.showsCursor = false
        config.queueDepth = 6
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorSpaceName = CGColorSpace.sRGB
        config.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2
        if let rect = target.sourceRect { config.sourceRect = rect }
        if options.systemAudio {
            config.capturesAudio = true
            config.excludesCurrentProcessAudio = true
            config.sampleRate = 48_000
            config.channelCount = 2
        }
        if options.microphone {
            config.captureMicrophone = true
            if let id = options.microphoneDeviceID { config.microphoneCaptureDeviceID = id }
        }

        let stream = SCStream(filter: target.filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        if options.systemAudio { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue) }
        if options.microphone { try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: sampleQueue) }
        self.stream = stream

        let geometry = CaptureGeometry(rect: target.areaRect, pixelSize: target.pixelSize, scale: target.scale, windowID: target.windowID)
        self.geometry = geometry
        let recorder = CursorRecorder(log: cursorLog, geometry: geometry)
        self.recorder = recorder

        // The camera starts first and must have delivered a picture, so the recording has a face from frame one.
        // Its frames wait for the screen's first frame, which sets time zero.
        if options.camera {
            let cam = CameraRecorder(deviceID: options.cameraDeviceID, url: package.url.appendingPathComponent("camera.mov"),
                                     clock: clock)
            camera = cam
            try await cam.start()
        }
        try await stream.startCapture()
        recorder.start(permissions: permissions)
        if !recorder.keyEventsCaptured {
            warn("Key events were not captured. Grant Input Monitoring (or Accessibility) to \(PermissionPane.appPath) in \(PermissionPane.inputMonitoring), then run `laochen app quit` before the next recording. Mouse, click and scroll are recorded, so auto-zoom uses clicks only.")
        }

        // The first frame proves capture works; without it the recording would be empty.
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline {
            if sampleQueue.sync(execute: { sawFirstFrame }) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard sampleQueue.sync(execute: { sawFirstFrame }) else {
            throw LaochenError(.captureFailed, "The capture started but no video frame arrived within 6 seconds.",
                               hint: "If screen recording was just granted, run `laochen app quit` and try again. Check that the display is awake.")
        }
        setState(.recording)
    }

    @MainActor
    private func startCameraOnly() async throws {
        let marker: [String: Any] = ["state": "recording", "pid": Int(ProcessInfo.processInfo.processIdentifier),
                                     "startedAt": ISO8601DateFormatter().string(from: Date()), "mode": "camera-only"]
        try JSONSerialization.data(withJSONObject: marker).write(to: package.url.appendingPathComponent(Self.marker))
        clock.setOrigin(hostSeconds())
        if options.microphone {
            let engine = AVAudioEngine()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            let writer = WavTrackWriter(url: package.url.appendingPathComponent("mic.wav"))
            micWriter = writer
            CameraOnlyAudioTap.install(on: input, format: format, clock: clock, writer: writer)
            engine.prepare()
            try engine.start()
            microphoneEngine = engine
        }
        let cam = CameraRecorder(deviceID: options.cameraDeviceID, url: package.url.appendingPathComponent("camera.mov"),
                                 clock: clock, fps: options.fps, codec: options.codec)
        camera = cam
        try await cam.start()
        setState(.recording)
    }

    private func abort() async {
        if let engine = microphoneEngine { engine.inputNode.removeTap(onBus: 0); engine.stop(); microphoneEngine = nil }
        await MainActor.run { recorder?.stop() }
        try? await stream?.stopCapture()
        await camera?.abort()
        camera = nil
        sampleQueue.sync {
            video?.cancel()
            video = nil
        }
        setState(.idle)
    }

    // MARK: Pause / resume

    @MainActor
    public func pause() throws {
        guard status().state == .recording else {
            throw LaochenError(.notRecording, "Recording is not running.", hint: "Run `laochen record status`.")
        }
        clock.pause(at: hostSeconds())
        setState(.paused)
    }

    @MainActor
    public func resume() throws {
        guard status().state == .paused else {
            throw LaochenError(.notRecording, "Recording is not paused.", hint: "Run `laochen record status`.")
        }
        clock.resume(at: hostSeconds())
        setState(.recording)
    }

    // MARK: Stop

    @MainActor
    public func stop() async throws -> RecordingResult {
        let current = status().state
        guard current == .recording || current == .paused else {
            throw LaochenError(.notRecording, "Recording is not running.", hint: "Run `laochen record status`.")
        }
        setState(.stopping)
        recorder?.stop()
        let stopTime = hostSeconds()
        if clock.isPaused { clock.resume(at: stopTime) }
        do { try await stream?.stopCapture() } catch { warn("Stopping the capture stream reported: \(error.localizedDescription)") }
        // Let the sample queue drain before the writers are closed.
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in sampleQueue.async { c.resume() } }
        // The camera outlives the screen stream by a moment, so its last pictures cover the whole video. Now let go
        // of it: its light goes off and its writer receives nothing more.
        await camera?.release()

        let recorded = clock.duration(stoppingAt: stopTime)
        guard clock.hasOrigin, recorded > 0 else {
            sampleQueue.sync { video?.cancel() }
            await camera?.abort()
            camera = nil
            setState(.idle)
            try? FileManager.default.removeItem(at: package.url)
            throw LaochenError(.captureFailed, "No video frames were recorded.")
        }

        if options.cameraOnly {
            if let engine = microphoneEngine { engine.inputNode.removeTap(onBus: 0); engine.stop(); microphoneEngine = nil }
            guard let cam = camera else {
                setState(.idle)
                throw LaochenError(.captureFailed, "Camera capture ended before the recording could be saved.")
            }
            camera = nil
            let cameraURL = package.url.appendingPathComponent("camera.mov")
            guard try await cam.finish(duration: recorded) else {
                setState(.idle)
                try? FileManager.default.removeItem(at: package.url)
                throw LaochenError(.captureFailed, "No camera frames were recorded.")
            }
            let probe = try await VideoProbe.probe(cameraURL)
            var project = Project.makeCameraOnly(name: package.url.deletingPathExtension().lastPathComponent,
                                                  size: probe.size, fps: probe.fps ?? Double(options.fps), duration: probe.duration)
            let micOK = micWriter?.finish(duration: probe.duration) ?? false
            if micOK { project.sources.mic = FileSource(file: "mic.wav") }
            else if options.microphone { warn("No microphone audio arrived, so mic.wav was not written.") }
            try package.save(project)
            try? FileManager.default.removeItem(at: package.url.appendingPathComponent(Self.marker))
            var final = status()
            final.state = .idle
            final.elapsed = probe.duration
            setState(.idle)
            return RecordingResult(package: package, project: project, status: final, warnings: lock.withLock { warnings })
        }

        // Video first: the project duration comes from the real file.
        let writer = sampleQueue.sync { video }
        do {
            try await writer?.finish(duration: recorded)
        } catch {
            await camera?.abort()
            camera = nil
            setState(.idle)
            throw error
        }
        let screenURL = package.url.appendingPathComponent("screen.mov")
        let probe = try await VideoProbe.probe(screenURL)
        let duration = probe.duration

        // Audio padded to the same length, then cursor events.
        var project = Project.make(name: package.url.deletingPathExtension().lastPathComponent,
                                   size: probe.size, fps: probe.fps ?? Double(options.fps), duration: duration)
        let (micOK, systemOK): (Bool, Bool) = sampleQueue.sync {
            let m = micWriter?.finish(duration: duration) ?? false
            let s = systemWriter?.finish(duration: duration) ?? false
            if let f = micWriter?.failure { warn("mic.wav: \(f)") }
            if let f = systemWriter?.failure { warn("system.wav: \(f)") }
            return (m, s)
        }
        if options.microphone, !micOK {
            warn("No microphone audio arrived, so mic.wav was not written.")
        }
        if options.systemAudio, !systemOK {
            warn("No system audio arrived, so system.wav was not written.")
        }
        if let cam = camera {
            camera = nil
            let cameraURL = package.url.appendingPathComponent("camera.mov")
            do {
                if try await cam.finish(duration: duration) {
                    let info = try await VideoProbe.probe(cameraURL)
                    project.sources.camera = CameraSource(file: "camera.mov", size: info.size, fps: info.fps)
                    if cam.mismatchedFrames > 0 {
                        warn("\(cam.mismatchedFrames) camera pictures had another size than the first and were skipped.")
                    }
                } else {
                    warn("No camera picture was written, so there is no camera.mov.")
                }
            } catch {
                warn("camera.mov: \((error as? LaochenError)?.message ?? error.localizedDescription)")
                try? FileManager.default.removeItem(at: cameraURL)
            }
            if let lost = cam.lostWarning {
                warn("Camera: \(lost) The recording went on and keeps the picture captured until then.")
            }
        }
        if micOK { project.sources.mic = FileSource(file: "mic.wav") }
        if systemOK { project.sources.system = FileSource(file: "system.wav") }

        let events = cursorLog.events(clock: clock, duration: duration)
        let size = probe.size ?? [Int(resolved?.pixelSize.width ?? 0), Int(resolved?.pixelSize.height ?? 0)]
        let area = resolved?.areaRect ?? .zero
        let meta = CursorMeta(captureSize: size, area: [area.minX, area.minY, area.width, area.height],
                              scale: resolved?.scale ?? 1, source: recorder?.source ?? "none",
                              keyEventsCaptured: recorder?.keyEventsCaptured ?? false,
                              cursorShapesCaptured: recorder?.shapesCaptured ?? false)
        try CursorTrack(meta: meta, events: events).jsonlData().write(to: package.url.appendingPathComponent("cursor.jsonl"))
        project.sources.cursor = FileSource(file: "cursor.jsonl")

        try package.save(project)
        try? FileManager.default.removeItem(at: package.url.appendingPathComponent(Self.marker))
        var final = status()
        final.state = .idle
        final.elapsed = duration
        setState(.idle)
        let w = lock.withLock { warnings }
        return RecordingResult(package: package, project: project, status: final, warnings: w)
    }

    // MARK: SCStreamOutput (runs on sampleQueue)

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }
        switch type {
        case .screen: handleVideo(sampleBuffer)
        case .audio: handleAudio(sampleBuffer, mic: false)
        case .microphone: handleAudio(sampleBuffer, mic: true)
        @unknown default: break
        }
    }

    private func handleVideo(_ sample: CMSampleBuffer) {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              CMSampleBufferGetImageBuffer(sample) != nil else { return }
        let pts = sample.presentationTimeStamp.seconds
        if !clock.hasOrigin {
            clock.setOrigin(pts)
            sawFirstFrame = true
            let queued = pending
            pending.removeAll()
            for item in queued { handleAudio(item.sample, mic: item.mic) }
        }
        guard let t = clock.relative(pts), t >= 0 else { return }
        lastVideoSeconds = t
        video?.append(sample, at: t)
    }

    private func handleAudio(_ sample: CMSampleBuffer, mic: Bool) {
        guard options.microphone || options.systemAudio else { return }
        if !clock.hasOrigin {
            if pending.count < 400 { pending.append((sample, mic)) }
            return
        }
        guard let t = clock.relative(sample.presentationTimeStamp.seconds) else { return }
        (mic ? micWriter : systemWriter)?.append(sample, start: t)
    }

    // MARK: SCStreamDelegate

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.lock()
        streamError = error.localizedDescription
        lock.unlock()
    }
}

/// Constructed outside actor isolation; AVAudioEngine invokes this on its own realtime queue.
enum CameraOnlyAudioTap {
    static func callback(clock: RecordingClock, writer: WavTrackWriter) -> AVAudioNodeTapBlock {
        { [weak writer] buffer, when in
            guard let writer, when.hostTime != 0,
                  let t = clock.relative(AVAudioTime.seconds(forHostTime: when.hostTime)) else { return }
            writer.append(buffer, start: t)
        }
    }

    static func install(on input: AVAudioInputNode, format: AVAudioFormat, clock: RecordingClock, writer: WavTrackWriter) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: callback(clock: clock, writer: writer))
    }
}
