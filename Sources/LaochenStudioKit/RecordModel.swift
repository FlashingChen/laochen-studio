import AppKit
import AVFoundation
import LaochenCapture
import LaochenCore
import Observation

/// The record HUD: source, audio toggles, countdown, and the one running recording. It uses the same
/// `RecordingController` as `laochen record`, so permissions and errors behave identically.
@MainActor
@Observable
final class RecordModel {
    enum Source: Int, CaseIterable { case display, window, area }
    enum Phase: Equatable { case idle, countdown(Int), starting, recording, paused, stopping }

    struct Problem: Equatable {
        /// `input`: key events cannot be recorded (no Input Monitoring / Accessibility), so typing makes no zooms.
        enum Kind: Equatable { case screen, microphone, camera, input, other }
        var kind: Kind
        var message: String

        /// The System Settings pane that fixes it.
        var settingsURL: URL? {
            switch kind {
            case .screen: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
            case .microphone: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
            case .camera: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")
            case .input: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
            case .other: nil
            }
        }
    }

    var source: Source = .display {
        didSet {
            guard source != oldValue else { return }
            if source == .window { Task { await refreshTargets() } }
            onSourceChanged?(source)
        }
    }
    var mic = false { didSet { updateMeter() } }
    var systemAudio = false
    /// The camera toggle. On: the camera runs for the floating preview (and is recorded). Off: it is never touched.
    var camera = false { didSet { if camera != oldValue { cameraToggled() } } }
    var cameras: [CameraTarget] = []
    /// Camera device id; nil is the default camera.
    var cameraID: String? { didSet { if cameraID != oldValue, camera { cameraToggled(restart: true) } } }
    private(set) var cameraLive = false
    @ObservationIgnored fileprivate var cameraSnapshot = false
    var windows: [WindowTarget] = []
    var displays: [DisplayTarget] = []
    /// The display recorded in `display` mode: by default the one the HUD opened on (where the pointer was).
    var selectedDisplay: UInt32? {
        didSet { if selectedDisplay != oldValue { onDisplayChanged?(selectedDisplay) } }
    }
    var selectedWindow: UInt32?
    var areaRect: CGRect?
    var areaDisplay: UInt32?
    fileprivate(set) var phase: Phase = .idle
    fileprivate(set) var elapsed = 0.0
    private(set) var problem: Problem?
    private(set) var micLevel = 0.0

    @ObservationIgnored let host: AppModel
    @ObservationIgnored var onFinished: ((ProjectSession) -> Void)?
    @ObservationIgnored var onSourceChanged: ((Source) -> Void)?
    @ObservationIgnored var onDisplayChanged: ((UInt32?) -> Void)?
    /// The live camera preview should be shown (true) or removed (false).
    @ObservationIgnored var onCameraPreview: ((Bool) -> Void)?
    @ObservationIgnored private var cameraTask: Task<Void, Never>?
    @ObservationIgnored private var cameraLoss: UUID?
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private let meter = MicLevelMonitor()

    init(host: AppModel) { self.host = host }

    var isRecording: Bool { phase == .recording || phase == .paused }
    var canRecord: Bool {
        guard phase == .idle else { return false }
        switch source {
        case .display: return true
        case .window: return selectedWindow != nil
        case .area: return areaRect != nil
        }
    }

    // MARK: Targets

    func refreshTargets() async {
        cameras = CameraDevices.list()
        do {
            let list = try await CaptureTargets.list()
            windows = list.windows.filter { $0.onScreen && !($0.title ?? "").isEmpty || $0.app != nil }
            displays = list.displays
            if let d = selectedDisplay, !displays.contains(where: { $0.id == d }) { selectedDisplay = nil }
            if selectedWindow == nil || !windows.contains(where: { $0.id == selectedWindow }) { selectedWindow = windows.first?.id }
            if case .screen? = problem?.kind { problem = nil }
            if problem == nil, !inputNoticeDismissed, !PermissionStatus.current().canTapEvents {
                problem = Problem(kind: .input, message: "Typing is not recorded, so it makes no zooms. Grant Input Monitoring, then quit and reopen the app.")
            }
        } catch let e as LaochenError {
            problem = Self.problem(from: e)
        } catch {
            problem = Problem(kind: .other, message: error.localizedDescription)
        }
    }

    static func problem(from e: LaochenError) -> Problem {
        if e.code == .permissionDenied {
            let kind: Problem.Kind = e.message.localizedCaseInsensitiveContains("camera") ? .camera
                : e.message.localizedCaseInsensitiveContains("microphone") ? .microphone : .screen
            return Problem(kind: kind, message: e.message)
        }
        return Problem(kind: .other, message: e.message)
    }

    func dismissProblem() {
        if problem?.kind == .input { inputNoticeDismissed = true }
        problem = nil
    }

    @ObservationIgnored private var inputNoticeDismissed = false

    /// Opens the pane that fixes the problem; for Input Monitoring it also asks macOS to list the app there.
    func fixProblem() {
        guard let p = problem, let url = p.settingsURL else { return }
        if p.kind == .input { _ = CGRequestListenEventAccess() }
        NSWorkspace.shared.open(url)
    }

    // MARK: Record

    func record() {
        guard canRecord else { return }
        problem = nil
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
            problem = Problem(kind: .screen, message: "Screen recording permission is not granted.")
            return
        }
        countdownTask?.cancel()
        countdownTask = Task { [weak self] in
            guard let self else { return }
            if self.mic {
                if await !Permissions.ensureMicrophone() {
                    self.problem = Problem(kind: .microphone, message: "Microphone permission is not granted.")
                    return
                }
            }
            if self.camera {
                if await !Permissions.ensureCamera() {
                    self.problem = Problem(kind: .camera, message: "Camera permission is not granted.")
                    self.camera = false
                    return
                }
            }
            self.meter.stop()
            for n in [3, 2, 1] {
                self.phase = .countdown(n)
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { self.phase = .idle; return }
            }
            self.phase = .starting
            do {
                let params = self.startParams()
                let status = try await self.host.recording.start(params)
                self.elapsed = status.elapsed
                self.phase = .recording
                self.poll()
            } catch let e as LaochenError {
                self.problem = Self.problem(from: e)
                self.phase = .idle
            } catch {
                self.problem = Problem(kind: .other, message: error.localizedDescription)
                self.phase = .idle
            }
        }
    }

    func cancelCountdown() {
        guard case .countdown = phase else { return }
        countdownTask?.cancel()
        phase = .idle
    }

    private func startParams() -> RecordingController.StartParams {
        var p: RecordingController.StartParams
        switch source {
        case .display: p = .init(display: selectedDisplay, mic: mic, systemAudio: systemAudio)
        case .window: p = .init(window: selectedWindow.map(String.init), mic: mic, systemAudio: systemAudio)
        case .area: p = .init(display: areaDisplay, area: areaRect.map(AreaGeometry.captureArea), mic: mic, systemAudio: systemAudio)
        }
        p.camera = camera
        p.cameraDevice = cameraID
        p.fromGUI = true
        return p
    }

    // MARK: Camera preview

    private func cameraToggled(restart: Bool = false) {
        guard !cameraSnapshot else { return } // snapshots never start a camera
        // One change at a time: a cancelled start finishes letting go before the next one opens the camera.
        let previous = cameraTask
        previous?.cancel()
        cameraTask = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled || !self.camera else { return }
            if restart || !self.camera { await self.stopCameraPreview() }
            if self.camera, !Task.isCancelled { await self.startCameraPreview() }
        }
    }

    private func startCameraPreview() async {
        // The person turned the camera on, so macOS may ask once.
        guard await Permissions.ensureCamera() else {
            problem = Problem(kind: .camera, message: "Camera permission is not granted.")
            camera = false
            return
        }
        do {
            _ = try await CameraCapture.shared.start(deviceID: cameraID, user: .preview)
            if Task.isCancelled || !camera { await CameraCapture.shared.stop(user: .preview); return }
            cameraLive = true
            cameraLoss = CameraCapture.shared.onLoss { [weak self] message in
                Task { @MainActor in
                    guard let self, self.phase == .idle else { return }
                    self.problem = Problem(kind: .other, message: "Camera: \(message)")
                    self.camera = false
                }
            }
            onCameraPreview?(true)
        } catch {
            if Task.isCancelled { return } // a newer change decides
            problem = (error as? LaochenError).map(Self.problem) ?? Problem(kind: .other, message: error.localizedDescription)
            camera = false
        }
    }

    private func stopCameraPreview() async {
        guard cameraLive else { return }
        cameraLive = false
        if let id = cameraLoss { CameraCapture.shared.removeLossHandler(id); cameraLoss = nil }
        onCameraPreview?(false)
        await CameraCapture.shared.stop(user: .preview)
    }

    /// The HUD goes away: the camera is switched off (the toggle too), so it never stays on by accident.
    func releaseCamera() {
        if camera { camera = false } else { cameraToggled() }
    }

    func togglePause() {
        do {
            if phase == .recording { _ = try host.recording.pause(); phase = .paused }
            else if phase == .paused { _ = try host.recording.resume(); phase = .recording }
        } catch let e as LaochenError { problem = Self.problem(from: e) } catch {}
    }

    func stop() {
        guard isRecording else { return }
        phase = .stopping
        pollTask?.cancel()
        Task { [weak self] in
            guard let self else { return }
            do {
                let outcome = try await self.host.recording.stop()
                self.phase = .idle
                self.elapsed = 0
                self.onFinished?(outcome.project)
            } catch let e as LaochenError {
                self.problem = Self.problem(from: e)
                self.phase = .idle
            } catch {
                self.problem = Problem(kind: .other, message: error.localizedDescription)
                self.phase = .idle
            }
        }
    }

    /// Follows a recording that was started elsewhere (the CLI), and keeps the elapsed time fresh.
    func poll() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let s = self.host.recording.status()
                switch s.state {
                case .recording where self.phase == .idle || self.phase == .paused || self.phase == .recording:
                    self.phase = .recording; self.elapsed = s.elapsed
                case .paused:
                    self.phase = .paused; self.elapsed = s.elapsed
                case .idle where self.phase == .recording || self.phase == .paused:
                    self.phase = .idle
                default: break
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    func stopPolling() { pollTask?.cancel() }

    // MARK: Level meter

    func updateMeter() {
        meter.onLevel = { [weak self] level in Task { @MainActor in self?.micLevel = level } }
        if mic, phase == .idle, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized { meter.start() }
        else { meter.stop(); micLevel = 0 }
    }
}

/// Input level of the default microphone while the HUD is idle, so the mic toggle shows a live meter.
final class MicLevelMonitor: @unchecked Sendable {
    private var engine: AVAudioEngine?
    var onLevel: (@Sendable (Double) -> Void)?

    func start() {
        guard engine == nil else { return }
        let e = AVAudioEngine()
        let input = e.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { return }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let data = buffer.floatChannelData?[0] else { return }
            let n = Int(buffer.frameLength)
            var sum: Float = 0
            for i in 0..<n { sum += data[i] * data[i] }
            let rms = sqrt(sum / Float(max(n, 1)))
            self?.onLevel?(min(1, Double(rms) * 8))
        }
        do { try e.start(); engine = e } catch { input.removeTap(onBus: 0) }
    }

    func stop() {
        guard let e = engine else { return }
        e.inputNode.removeTap(onBus: 0)
        e.stop()
        engine = nil
    }
}

extension RecordModel {
    /// For snapshots only: shows the camera toggle without starting a camera.
    func setSnapshotCamera(_ on: Bool, cameras: [CameraTarget]) {
        cameraSnapshot = true
        self.cameras = cameras
        camera = on
    }

    /// For snapshots only: shows a phase without starting a recording.
    func setSnapshotPhase(_ p: Phase, elapsed: Double = 0) { phase = p; self.elapsed = elapsed }
}
