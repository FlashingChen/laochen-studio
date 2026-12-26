import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import LaochenCore

// MARK: - Which frames are written, and when (pure)

/// Decides which camera frames go into camera.mov and at what time on the recording clock.
/// The camera starts before the screen, so frames arrive before time zero is known: the last one of them is
/// written at 0 (the picture the recording starts with). Times must increase; the first frame is always at 0.
struct CameraFrameGate<Frame> {
    private var held: Frame?
    private var last: Double?

    var hasWritten: Bool { last != nil }

    /// A frame that arrived before the recording clock had an origin.
    mutating func hold(_ frame: Frame) {
        if last == nil { held = frame }
    }

    /// A frame at `t` seconds on the recording clock (negative = before the first video frame).
    /// Returns what to write now, in order.
    mutating func offer(_ frame: Frame, at t: Double) -> [(frame: Frame, time: Double)] {
        if t < 0 {
            if last == nil { held = frame }
            return []
        }
        var out: [(frame: Frame, time: Double)] = []
        if last == nil {
            if let h = held, t > 0 { out.append((h, 0)); last = 0 }
            held = nil
            if out.isEmpty {
                // Nothing came before zero: this frame is the first and opens the file at 0.
                out.append((frame, 0)); last = 0
                return out
            }
        }
        if let l = last, t <= l { return out }
        out.append((frame, t)); last = t
        return out
    }

    /// At the end: a frame still held (nothing was written yet) goes in at 0.
    mutating func flush() -> (frame: Frame, time: Double)? {
        guard last == nil, let h = held else { return nil }
        held = nil; last = 0
        return (h, 0)
    }
}

// MARK: - camera.mov

/// Writes camera.mov from camera sample buffers. The writer is created from the first real buffer's size
/// (never from what the format claimed), and frames are mapped from the host clock onto the recording clock.
final class CameraTrackWriter: @unchecked Sendable {
    private let url: URL
    private let clock: RecordingClock
    private let fps: Int
    private let codec: String
    private let lock = NSLock()

    private var writer: ScreenFileWriter?
    private var gate = CameraFrameGate<CMSampleBuffer>()
    private var size: CGSize?
    private var sizeMismatches = 0
    private var failureMessage: String?
    private var written = 0

    init(url: URL, clock: RecordingClock, fps: Int, codec: String = "hevc") {
        self.url = url
        self.clock = clock
        self.fps = fps
        self.codec = codec
    }

    /// Pixel size of the first buffer that arrived, nil before any frame.
    var firstFrameSize: CGSize? { lock.withLock { size } }
    var failure: String? { lock.withLock { failureMessage } }
    var frames: Int { lock.withLock { written } }
    /// Frames dropped because their size differed from the first one's.
    var mismatchedFrames: Int { lock.withLock { sizeMismatches } }

    /// One sample; `hostTime` is its time on the host clock in seconds.
    func handle(_ sample: CMSampleBuffer, hostTime: Double) {
        guard let pixels = CMSampleBufferGetImageBuffer(sample) else { return }
        let frameSize = CGSize(width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels))
        lock.lock(); defer { lock.unlock() }
        guard failureMessage == nil else { return }
        if size == nil {
            size = frameSize
            do {
                writer = try ScreenFileWriter(url: url, size: frameSize, codec: codec, fps: fps)
            } catch {
                failureMessage = (error as? LaochenError)?.message ?? error.localizedDescription
                return
            }
        }
        guard frameSize == size else { sizeMismatches += 1; return }
        let toWrite: [(frame: CMSampleBuffer, time: Double)]
        if !clock.hasOrigin {
            gate.hold(sample)
            toWrite = []
        } else if let t = clock.relative(hostTime) {
            toWrite = gate.offer(sample, at: t)
        } else {
            return // paused: the stretch is removed
        }
        for item in toWrite {
            writer?.append(item.frame, at: item.time)
            written += 1
        }
    }

    /// Closes the file at `duration` seconds (the screen video's length; the last picture is held to there).
    /// Returns false when no frame was written.
    func finish(duration: Double) async throws -> Bool {
        let w: ScreenFileWriter? = lock.withLock {
            if let held = gate.flush() { writer?.append(held.frame, at: held.time); written += 1 }
            return written > 0 ? writer : nil
        }
        guard let w else { cancel(); return false }
        try await w.finish(duration: duration)
        return true
    }

    func cancel() {
        lock.withLock {
            writer?.cancel()
            writer = nil
        }
    }
}

// MARK: - Devices

public struct CameraTarget: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var isDefault: Bool
    /// The format a recording would use, for example "1760x1328 @ 30".
    public var format: String?

    public init(id: String, name: String, isDefault: Bool, format: String? = nil) {
        self.id = id; self.name = name; self.isDefault = isDefault; self.format = format
    }
}

public enum CameraDevices {
    /// Cameras the Mac offers. Reading this never asks for permission and never turns a camera on.
    public static func list() -> [CameraTarget] {
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera, .deskViewCamera],
            mediaType: .video, position: .unspecified)
        let defaultID = AVCaptureDevice.default(for: .video)?.uniqueID
        return session.devices.map { d in
            let choice = CameraFormatChooser.choose(candidates(of: d))
            let text = choice.map { "\($0.width)x\($0.height) @ \(Int($0.fps))" }
            return CameraTarget(id: d.uniqueID, name: d.localizedName, isDefault: d.uniqueID == defaultID, format: text)
        }
    }

    static func candidates(of device: AVCaptureDevice) -> [CameraFormatCandidate] {
        device.formats.map { f in
            let dims = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return CameraFormatCandidate(width: Int(dims.width), height: Int(dims.height),
                                         frameRates: f.videoSupportedFrameRateRanges.map { $0.minFrameRate...$0.maxFrameRate })
        }
    }

    /// A frame duration the format really supports, as close to `fps` as it gets. AVFoundation raises an exception
    /// (a crash) for a duration even slightly outside a range, and cameras report rates like 29.97 or 30.00003.
    static func frameDuration(fps: Double, ranges: [(min: CMTime, max: CMTime)]) -> CMTime {
        let wanted = CMTime(value: 1, timescale: CMTimeScale(max(fps.rounded(), 1)))
        let clamped = ranges.map { CMTimeMinimum(CMTimeMaximum(wanted, $0.min), $0.max) }
        return clamped.min { abs(($0 - wanted).seconds) < abs(($1 - wanted).seconds) } ?? wanted
    }

    static func device(id: String?) -> AVCaptureDevice? {
        if let id, let d = AVCaptureDevice(uniqueID: id), d.hasMediaType(.video) { return d }
        return id == nil ? AVCaptureDevice.default(for: .video) : nil
    }
}

// MARK: - The one capture session

/// The one AVCaptureSession for the camera, shared by the live preview and the recording: both use the same
/// session, device and format, so nothing fights over the device. It runs while at least one user needs it and
/// stops (camera light off) when the last one leaves.
public final class CameraCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    public static let shared = CameraCapture()

    public enum User: Hashable, Sendable { case preview, recording }

    public struct Running: Equatable, Sendable {
        public var deviceID: String
        public var deviceName: String
        /// What the format choice asked for.
        public var requested: CGSize
        public var fps: Double
        /// The size of the first buffer that really arrived.
        public var delivered: CGSize
    }

    public typealias Sink = @Sendable (CMSampleBuffer, Double) -> Void

    private let queue = DispatchQueue(label: "laochen.capture.camera.samples", qos: .userInteractive)
    private let configQueue = DispatchQueue(label: "laochen.capture.camera.config", qos: .userInitiated)
    private let lock = NSLock()

    // Guarded by `lock`.
    private var session: AVCaptureSession?
    private var running: Running?
    private var users: Set<User> = []
    private var sink: Sink?
    private var syncClock: CMClock?
    private var firstSize: CGSize?
    private var observers: [NSObjectProtocol] = []
    private var lossHandlers: [UUID: @Sendable (String) -> Void] = [:]

    public var isRunning: Bool { lock.withLock { running != nil } }
    public var current: Running? { lock.withLock { running } }

    // MARK: Start and stop

    /// Starts the camera (or joins the running session) for `user`. Never asks for permission: use
    /// `Permissions.ensureCamera()` first when a person has asked for the camera.
    /// Waits up to `timeout` seconds for the first picture; on any failure nothing is left running.
    public func start(deviceID: String?, user: User, timeout: Double = 3) async throws -> Running {
        guard PermissionStatus.cameraState() == "granted" else { throw Permissions.cameraDenied() }
        _ = try await onConfig { try self.begin(deviceID: deviceID, user: user) }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let r = lock.withLock({ running }), lock.withLock({ firstSize }) != nil { return r }
            if Task.isCancelled { break }
            try? await Task.sleep(for: .milliseconds(30))
        }
        await stop(user: user)
        if Task.isCancelled { throw CancellationError() }
        throw LaochenError(.captureFailed, "The camera started but sent no picture within \(Int(timeout)) seconds.",
                           hint: "Another app may be using it, or the camera is covered or switched off. Try again, or record without --camera.")
    }

    /// `user` no longer needs the camera. The session stops when nobody does.
    public func stop(user: User) async {
        await onConfigVoid { self.end(user: user) }
    }

    /// Stops everything now (app quit). Blocks briefly.
    public func shutdown() {
        configQueue.sync { self.teardown() }
    }

    private func onConfig<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
            configQueue.async { c.resume(with: Result { try work() }) }
        }
    }

    private func onConfigVoid(_ work: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            configQueue.async { work(); c.resume() }
        }
    }

    // On configQueue.
    private func begin(deviceID: String?, user: User) throws -> Bool {
        if let r = lock.withLock({ running }) {
            let others = lock.withLock { users.subtracting([user]) }
            if deviceID == nil || deviceID == r.deviceID {
                lock.withLock { _ = users.insert(user) }
                return true
            }
            guard others.isEmpty else {
                throw LaochenError(.captureFailed, "The camera is already in use with another device (\(r.deviceName)).")
            }
            teardown()
        }
        guard let device = CameraDevices.device(id: deviceID) else {
            throw LaochenError(.targetNotFound, deviceID.map { "No camera with id \($0)." } ?? "This Mac has no camera.",
                               hint: "See `laochen record list-targets` for camera ids.")
        }
        let formats = device.formats
        guard let choice = CameraFormatChooser.choose(CameraDevices.candidates(of: device)) else {
            throw LaochenError(.captureFailed, "\(device.localizedName) offers no usable video format.")
        }
        let session = AVCaptureSession()
        let input: AVCaptureDeviceInput
        do { input = try AVCaptureDeviceInput(device: device) }
        catch { throw LaochenError(.captureFailed, "Could not open \(device.localizedName): \(error.localizedDescription)") }
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        // BGRA: the writer converts to Rec. 709 itself, so the file does not depend on the camera's own matrix.
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            throw LaochenError(.captureFailed, "The camera session rejected \(device.localizedName).")
        }
        session.addInput(input)
        session.addOutput(output)
        // (macOS has no inputPriority preset: the format below is set under a lock held until startRunning returns.)
        session.commitConfiguration()
        if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false // the file is never mirrored
        }
        output.setSampleBufferDelegate(self, queue: queue)

        // The device stays locked until startRunning has returned: the session may otherwise put its own format back.
        do {
            try device.lockForConfiguration()
            device.activeFormat = formats[choice.index]
            let duration = CameraDevices.frameDuration(fps: choice.fps, ranges: formats[choice.index].videoSupportedFrameRateRanges
                .map { ($0.minFrameDuration, $0.maxFrameDuration) })
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
        } catch {
            output.setSampleBufferDelegate(nil, queue: nil)
            throw LaochenError(.captureFailed, "Could not set the camera format on \(device.localizedName): \(error.localizedDescription)")
        }
        let r = Running(deviceID: device.uniqueID, deviceName: device.localizedName,
                        requested: CGSize(width: choice.width, height: choice.height), fps: choice.fps, delivered: .zero)
        lock.withLock {
            self.session = session
            self.running = r
            self.users = [user]
            self.firstSize = nil
            self.syncClock = session.synchronizationClock
        }
        observe(session: session, device: device)
        session.startRunning()
        device.unlockForConfiguration()
        // The session may pick its clock only when it starts. No sink is attached yet, so no written frame used the old one.
        lock.withLock { self.syncClock = session.synchronizationClock }
        return true
    }

    // On configQueue.
    private func end(user: User) {
        let empty: Bool = lock.withLock {
            users.remove(user)
            return users.isEmpty
        }
        if empty { teardown() }
    }

    // On configQueue.
    private func teardown() {
        let (session, observers): (AVCaptureSession?, [NSObjectProtocol]) = lock.withLock {
            let s = self.session
            let o = self.observers
            self.session = nil; running = nil; users = []; sink = nil; firstSize = nil; syncClock = nil; self.observers = []
            return (s, o)
        }
        for o in observers { NotificationCenter.default.removeObserver(o) }
        guard let session else { return }
        session.stopRunning()
        for out in session.outputs { (out as? AVCaptureVideoDataOutput)?.setSampleBufferDelegate(nil, queue: nil) }
        session.beginConfiguration()
        for input in session.inputs { session.removeInput(input) }
        for out in session.outputs { session.removeOutput(out) }
        session.commitConfiguration()
        queue.sync {} // no callback is still running
    }

    // MARK: Samples

    /// Receives every picture with its host-clock time, on the sample queue. Nil removes it and waits until
    /// the last callback has returned.
    public func setSink(_ new: Sink?) {
        lock.withLock { sink = new }
        if new == nil { queue.sync {} }
    }

    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard sampleBuffer.isValid, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let (sink, clock, needsSize) = lock.withLock { (self.sink, self.syncClock, self.firstSize == nil) }
        if needsSize {
            let size = CGSize(width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels))
            lock.withLock {
                firstSize = size
                running?.delivered = size
            }
        }
        guard let sink else { return }
        sink(sampleBuffer, Self.hostSeconds(sampleBuffer.presentationTimeStamp, from: clock))
    }

    /// A time stamped on the capture session's synchronization clock, as seconds on the host clock (the clock the
    /// screen stream and `RecordingClock` use).
    static func hostSeconds(_ pts: CMTime, from clock: CMClock?) -> Double {
        let host = CMClockGetHostTimeClock()
        guard let clock else { return pts.seconds }
        return CMSyncConvertTime(pts, from: clock, to: host).seconds
    }

    // MARK: Preview and loss

    /// A preview layer on the running session, mirrored like a mirror. Nil when the camera is not running.
    public func makePreviewLayer() -> AVCaptureVideoPreviewLayer? {
        guard let session = lock.withLock({ self.session }) else { return nil }
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        if let c = layer.connection, c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = true
        }
        return layer
    }

    /// Called (on any thread) with a message when the camera is lost while running.
    @discardableResult
    public func onLoss(_ handler: @escaping @Sendable (String) -> Void) -> UUID {
        let id = UUID()
        lock.withLock { lossHandlers[id] = handler }
        return id
    }

    public func removeLossHandler(_ id: UUID) { lock.withLock { lossHandlers[id] = nil } }

    private func observe(session: AVCaptureSession, device: AVCaptureDevice) {
        let center = NotificationCenter.default
        let name = device.localizedName
        let id = ObjectIdentifier(session)
        let a = center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: device, queue: nil) { [weak self] _ in
            self?.lost("\(name) was disconnected.", session: id)
        }
        let b = center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] n in
            let e = (n.userInfo?[AVCaptureSessionErrorKey] as? NSError)?.localizedDescription ?? "unknown error"
            self?.lost("\(name) stopped: \(e)", session: id)
        }
        lock.withLock { observers = [a, b] }
    }

    private func lost(_ message: String, session id: ObjectIdentifier) {
        let handlers = lock.withLock { Array(lossHandlers.values) }
        for h in handlers { h(message) }
        // A dead session must not be joined later: the next start opens the camera afresh.
        configQueue.async { [weak self] in
            guard let self, let s = self.lock.withLock({ self.session }), ObjectIdentifier(s) == id else { return }
            self.teardown()
        }
    }
}

// MARK: - One recording's camera

/// The camera of one recording: attaches to the shared capture session, writes camera.mov, and always lets go
/// of the camera when the recording ends, however it ends.
public final class CameraRecorder: @unchecked Sendable {
    private let deviceID: String?
    private let writer: CameraTrackWriter
    private let lock = NSLock()
    private var lossID: UUID?
    private var lostMessage: String?
    private var attached = false
    private var info: CameraCapture.Running?

    init(deviceID: String?, url: URL, clock: RecordingClock, fps: Int = 30, codec: String = "hevc") {
        self.deviceID = deviceID
        self.writer = CameraTrackWriter(url: url, clock: clock, fps: fps, codec: codec)
    }

    /// The camera was lost while recording (the recording went on).
    var lostWarning: String? { lock.withLock { lostMessage } }
    var running: CameraCapture.Running? { lock.withLock { info } }
    var frames: Int { writer.frames }

    /// Starts (or joins) the camera and returns once the first picture has arrived and camera.mov is open.
    /// Throws with the camera released if anything fails. Must run before the screen stream starts.
    func start() async throws {
        let capture = CameraCapture.shared
        lossID = capture.onLoss { [weak self] message in
            guard let self else { return }
            self.lock.withLock { if self.lostMessage == nil { self.lostMessage = message } }
        }
        do {
            let r = try await capture.start(deviceID: deviceID, user: .recording)
            lock.withLock { info = r; attached = true }
            let writer = self.writer
            capture.setSink { sample, host in writer.handle(sample, hostTime: host) }
            // The writer is created from the first buffer that reaches it.
            let deadline = Date().addingTimeInterval(3)
            while writer.firstFrameSize == nil, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
            if let failure = writer.failure { throw LaochenError(.captureFailed, "camera.mov: \(failure)") }
            guard writer.firstFrameSize != nil else {
                throw LaochenError(.captureFailed, "The camera sent no picture within 3 seconds.",
                                   hint: "Another app may be using it. Try again, or record without --camera.")
            }
        } catch {
            await abort()
            throw (error as? LaochenError) ?? LaochenError(.captureFailed, "Could not start the camera: \(error.localizedDescription)")
        }
    }

    /// Stops feeding the file and lets go of the camera (its light goes off unless the live preview still uses it).
    /// Safe to call twice.
    func release() async {
        let wasAttached: Bool = lock.withLock { let a = attached; attached = false; return a }
        if wasAttached {
            CameraCapture.shared.setSink(nil)
            await CameraCapture.shared.stop(user: .recording)
        }
        if let id = lossID { CameraCapture.shared.removeLossHandler(id); lossID = nil }
    }

    /// Closes camera.mov at `duration`. Returns false (and removes the file) when nothing was written.
    func finish(duration: Double) async throws -> Bool {
        await release()
        return try await writer.finish(duration: duration)
    }

    /// Drops everything: the camera is released and camera.mov removed.
    func abort() async {
        await release()
        writer.cancel()
    }

    var size: CGSize? { writer.firstFrameSize }
    var mismatchedFrames: Int { writer.mismatchedFrames }
}
