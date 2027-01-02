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
    enum Source: Int, CaseIterable { case display, window, area, cameraOnly }
    enum Phase: Equatable { case idle, countdown(Int), starting, recording, paused, stopping }

    struct Problem: Equatable {
        /// `input`: key events cannot be recorded (no Input Monitoring / Accessibility); mouse/click auto-zoom still works.
        enum Kind: Equatable { case screen, microphone, camera, input, accessibility, other }
        var kind: Kind
        var message: String

        /// The System Settings pane that fixes it.
        var settingsURL: URL? {
            switch kind {
            case .screen: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
            case .microphone: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
            case .camera: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")
            case .input: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
            case .accessibility: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
            case .other: nil
            }
        }

        /// True for macOS TCC list-based permissions where users can drag the `.app` directly into System Settings.
        var supportsAppDrop: Bool {
            switch kind {
            case .screen, .input, .accessibility: true
            case .microphone, .camera, .other: false
            }
        }
    }

    var source: Source = .display {
        didSet {
            guard source != oldValue else { return }
            savePrefs()
            if source == .window { Task { await refreshTargets() } }
            if source == .cameraOnly { camera = true; systemAudio = false }
            onSourceChanged?(source)
            onLayoutChanged?()
        }
    }
    var mic = false {
        didSet {
            if mic != oldValue { savePrefs() }
            updateMeter()
        }
    }
    var systemAudio = false {
        didSet {
            if systemAudio != oldValue { savePrefs() }
        }
    }
    /// The camera preference. On: the camera runs for the floating preview (and is recorded). Off: it is never touched.
    /// Suspending the preview when hiding the HUD does not mutate this preference.
    var camera = false {
        didSet {
            if camera != oldValue {
                savePrefs()
                cameraToggled()
                onLayoutChanged?()
            }
        }
    }
    var cameras: [CameraTarget] = [] { didSet { onLayoutChanged?() } }
    /// Camera device id; nil is the default camera.
    var cameraID: String? {
        didSet {
            if cameraID != oldValue {
                savePrefs()
                if camera { cameraToggled(restart: true) }
            }
        }
    }
    private(set) var cameraLive = false
    /// Expands the full-frame live camera preview and device picker drawer above the HUD capsule while idle.
    var cameraDrawerOpen = false {
        didSet {
            guard cameraDrawerOpen != oldValue else { return }
            onLayoutChanged?()
        }
    }
    @ObservationIgnored fileprivate var cameraSnapshot = false
    var isCameraSnapshot: Bool { cameraSnapshot }
    var windows: [WindowTarget] = []
    var displays: [DisplayTarget] = [] { didSet { onLayoutChanged?() } }
    /// The display recorded in `display` mode: by default the one the HUD opened on (where the pointer was).
    var selectedDisplay: UInt32? {
        didSet { if selectedDisplay != oldValue { onDisplayChanged?(selectedDisplay) } }
    }
    var selectedWindow: UInt32? {
        didSet { if selectedWindow != oldValue { onTargetsUpdated?() } }
    }
    /// The window currently under the pointer in the on-screen visual window picker.
    var hoveredWindow: UInt32?
    var areaRect: CGRect?
    var areaDisplay: UInt32?
    fileprivate(set) var phase: Phase = .idle {
        didSet {
            guard phase != oldValue else { return }
            if phase != .idle && cameraDrawerOpen {
                cameraDrawerOpen = false
            }
            if !(phase == .idle && suppressIdleOverlay) {
                onPhaseChanged?(phase)
            }
            onLayoutChanged?()
        }
    }
    fileprivate(set) var elapsed = 0.0
    private(set) var problem: Problem? {
        didSet { if problem != oldValue { onLayoutChanged?() } }
    }
    private(set) var micLevel = 0.0

    @ObservationIgnored let host: AppModel
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored var onFinished: ((ProjectSession) -> Void)?
    @ObservationIgnored var onSourceChanged: ((Source) -> Void)?
    @ObservationIgnored var onDisplayChanged: ((UInt32?) -> Void)?
    @ObservationIgnored var onPhaseChanged: ((Phase) -> Void)?
    @ObservationIgnored var onTargetsUpdated: (() -> Void)?
    @ObservationIgnored var onLayoutChanged: (() -> Void)?
    /// The live camera preview should be shown (true) or removed (false).
    @ObservationIgnored var onCameraPreview: ((Bool) -> Void)?
    @ObservationIgnored private var suppressIdleOverlay = false
    @ObservationIgnored private(set) var cameraPreviewSuspended = false
    @ObservationIgnored private var cameraTask: Task<Void, Never>?
    @ObservationIgnored private var cameraLoss: UUID?
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var targetRefreshGeneration = 0
    @ObservationIgnored private let meter = MicLevelMonitor()

    init(host: AppModel, defaults: UserDefaults = .standard) {
        self.host = host
        self.defaults = defaults
        if RecordingDefaults.remembering || defaults !== UserDefaults.standard {
            let prefs = RecordHUDPrefs.load(defaults)
            self.mic = prefs.mic
            self.systemAudio = prefs.systemAudio
            self.camera = prefs.camera
            self.cameraID = prefs.cameraID
            self.source = Source(rawValue: prefs.source) ?? .display
        }
    }

    private func savePrefs() {
        guard !cameraSnapshot else { return }
        RecordHUDPrefs(mic: mic, systemAudio: systemAudio, camera: camera, cameraID: cameraID, source: source.rawValue)
            .save(defaults)
    }

    /// True when the on-screen visual display picker overlay should be shown.
    var shouldShowDisplayPickers: Bool {
        source == .display && phase == .idle && displays.count > 1
    }

    var isRecording: Bool { phase == .recording || phase == .paused }
    var canRecord: Bool {
        guard phase == .idle else { return false }
        switch source {
        case .display: return true
        case .window: return windows.contains { $0.id == selectedWindow }
        case .area: return areaRect != nil
        case .cameraOnly: return true
        }
    }

    /// Clears stale transient errors when reopening the HUD while idle (permission checks run again in `refreshTargets`).
    func prepareForShow() {
        suppressIdleOverlay = false
        if phase == .idle {
            hoveredWindow = nil
            if let p = problem, p.kind == .other {
                problem = nil
            }
        }
    }

    static func filterOnScreenWindows(_ windows: [WindowTarget]) -> [WindowTarget] {
        windows.filter { $0.onScreen && (!($0.title ?? "").isEmpty || $0.app != nil) }
    }

    /// Height of the floating camera preview drawer card (`width: 340`).
    static func cameraDrawerHeight(cameraCount: Int) -> CGFloat {
        let listRows = min(max(cameraCount, 0), 3)
        let listHeight: CGFloat = listRows > 0 ? (8 + CGFloat(listRows) * 30 + CGFloat(max(0, listRows - 1)) * 2) : 0
        // Padding (12 + 12) + header (24) + gap (10) + 16:9 preview (178) + optional device list
        return 24 + 24 + 10 + 178 + listHeight
    }

    static func appBundleURL(bundleURL: URL = Bundle.main.bundleURL) -> URL? {
        bundleURL.pathExtension == "app" ? bundleURL : nil
    }

    func revealAppInFinder() {
        guard let url = Self.appBundleURL() else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Computes the vertical space needed for the HUD window so it never covers the screen with invisible dead space.
    func hudPanelHeight() -> CGFloat {
        let base: CGFloat
        switch phase {
        case .idle: base = 56
        case .countdown, .starting: base = 64
        case .recording, .paused, .stopping: base = 48
        }
        var extra: CGFloat = 0
        if let p = problem { extra += p.supportsAppDrop ? 98 : 50 }
        if phase == .idle, source == .window { extra += 52 }
        if phase == .idle, cameraDrawerOpen { extra += Self.cameraDrawerHeight(cameraCount: cameras.count) + 12 }
        // Bottom padding (16) + top shadow/animation breathing room (22).
        return base + extra + 38
    }

    /// Toggles the expandable full-frame camera preview drawer above the HUD.
    /// Automatically turns the camera on when opening if at least one camera is available.
    func toggleCameraDrawer() {
        if cameraDrawerOpen {
            cameraDrawerOpen = false
        } else {
            guard phase == .idle else { return }
            cameraDrawerOpen = true
            if !camera, !cameras.isEmpty {
                camera = true
            }
        }
    }

    // MARK: Targets

    func refreshTargets() async {
        targetRefreshGeneration += 1
        let generation = targetRefreshGeneration
        let availableCameras = CameraDevices.list()
        if cameras != availableCameras { cameras = availableCameras }
        do {
            let list = try await CaptureTargets.list()
            guard !Task.isCancelled, generation == targetRefreshGeneration else { return }
            let windowsChanged = updateWindows(list.windows)
            let displaysChanged = displays != list.displays
            if displaysChanged { displays = list.displays }
            if let d = selectedDisplay, !displays.contains(where: { $0.id == d }) { selectedDisplay = nil }
            if case .screen? = problem?.kind { problem = nil }
            if problem == nil, !inputNoticeDismissed, !PermissionStatus.current().canTapEvents {
                problem = Problem(kind: .input, message: "未授予输入监控权限时仅无法记录按键输入，鼠标移动、点击及基于点击的自动缩放仍正常工作。如需记录按键，请授予输入监控或辅助功能权限，然后退出并重新打开应用。")
            }
            if windowsChanged || displaysChanged { onTargetsUpdated?() }
        } catch let e as LaochenError {
            guard !Task.isCancelled, generation == targetRefreshGeneration else { return }
            problem = Self.problem(from: e)
        } catch {
            guard !Task.isCancelled, generation == targetRefreshGeneration else { return }
            problem = Problem(kind: .other, message: error.localizedDescription)
        }
    }

    /// Preserve an explicit choice across temporary omissions in ScreenCaptureKit snapshots.
    @discardableResult
    func updateWindows(_ targets: [WindowTarget]) -> Bool {
        let next = Self.filterOnScreenWindows(targets)
        let changed = windows != next
        if changed { windows = next }
        if selectedWindow == nil { selectedWindow = windows.first?.id }
        if let h = hoveredWindow, !windows.contains(where: { $0.id == h }) { hoveredWindow = nil }
        return changed
    }

    static func problem(from e: LaochenError) -> Problem {
        if e.code == .permissionDenied {
            let kind: Problem.Kind = e.message.localizedCaseInsensitiveContains("camera") ? .camera
                : e.message.localizedCaseInsensitiveContains("microphone") ? .microphone
                : e.message.localizedCaseInsensitiveContains("accessibility") ? .accessibility : .screen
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
            problem = Problem(kind: .screen, message: "未授予屏幕录制权限。")
            return
        }
        countdownTask?.cancel()
        countdownTask = Task { [weak self] in
            guard let self else { return }
            if self.mic {
                if await !Permissions.ensureMicrophone() {
                    self.problem = Problem(kind: .microphone, message: "未授予麦克风权限。")
                    return
                }
            }
            if self.camera {
                if await !Permissions.ensureCamera() {
                    self.problem = Problem(kind: .camera, message: "未授予摄像头权限。")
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

    func startParams() -> RecordingController.StartParams {
        var p: RecordingController.StartParams
        switch source {
        case .display: p = .init(display: selectedDisplay, mic: mic, systemAudio: systemAudio)
        case .window: p = .init(window: selectedWindow.map(String.init), mic: mic, systemAudio: systemAudio)
        case .area: p = .init(display: areaDisplay, area: areaRect.map(AreaGeometry.captureArea), mic: mic, systemAudio: systemAudio)
        case .cameraOnly: p = .init(cameraOnly: true, mic: mic, systemAudio: false)
        }
        p.camera = camera
        p.cameraDevice = cameraID
        p.fromGUI = true
        p.group = host.recording.defaultGUIGroup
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
            guard let self else { return }
            if restart || !self.camera || self.cameraPreviewSuspended { await self.stopCameraPreview() }
            if self.camera, !self.cameraPreviewSuspended, !Task.isCancelled { await self.startCameraPreview() }
        }
    }

    private func startCameraPreview() async {
        // The person turned the camera on, so macOS may ask once.
        guard await Permissions.ensureCamera() else {
            problem = Problem(kind: .camera, message: "未授予摄像头权限。")
            camera = false
            return
        }
        if Task.isCancelled || !camera || cameraPreviewSuspended { return }
        do {
            _ = try await CameraCapture.shared.start(deviceID: cameraID, user: .preview)
            if Task.isCancelled || !camera || cameraPreviewSuspended {
                await CameraCapture.shared.stop(user: .preview)
                return
            }
            cameraLive = true
            cameraLoss = CameraCapture.shared.onLoss { [weak self] message in
                Task { @MainActor in
                    guard let self, self.phase == .idle, !self.cameraPreviewSuspended else { return }
                    self.problem = Problem(kind: .other, message: "摄像头：\(message)")
                    self.camera = false
                }
            }
            onCameraPreview?(true)
        } catch {
            if Task.isCancelled || cameraPreviewSuspended { return } // a newer change decides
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

    /// Suspends the active camera preview session when the HUD hides (LED turns off immediately)
    /// without mutating the user's saved `camera` preference.
    func suspendCameraPreview() {
        cameraPreviewSuspended = true
        guard !cameraSnapshot else { return }
        let previous = cameraTask
        previous?.cancel()
        cameraTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await self.stopCameraPreview()
        }
    }

    /// Restarts the live camera preview when the HUD reopens if the user kept `camera == true`.
    func resumeCameraPreviewIfNeeded() {
        cameraPreviewSuspended = false
        guard !cameraSnapshot, camera, phase == .idle, !cameraLive else { return }
        cameraToggled()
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
                self.suppressIdleOverlay = true
                self.phase = .idle
                self.suppressIdleOverlay = false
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

    /// For snapshots only: shows a permission or error card without probing TCC.
    func setSnapshotProblem(_ p: Problem?) { problem = p }
}
