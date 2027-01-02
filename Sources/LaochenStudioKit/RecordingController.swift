import Foundation
import LaochenCapture
import LaochenCore

/// Starts, queries and stops the one recording the host may run at a time, and turns a finished
/// recording into an open project with auto-zoom applied.
@MainActor
final class RecordingController {
    struct StartParams: Decodable {
        var display: UInt32?
        var window: String?
        var area: [Double]?
        var cameraOnly: Bool?
        var mic: Bool?
        var micDevice: String?
        var systemAudio: Bool?
        var camera: Bool?
        /// Camera device id; nil or "default" is the default camera.
        var cameraDevice: String?
        /// Set by the HUD: the new project starts with what the person last chose in the editor.
        var fromGUI: Bool?
        var out: String?
        var codec: String?
        var fps: Int?
        var group: String?
    }

    private let model: AppModel
    private var session: RecordingSession?
    private var appliesDefaults = false
    private(set) var pendingGroup: String?
    /// Logical folder selected in the library when 录制 was clicked; consumed by the next recording start.
    var defaultGUIGroup: String?

    init(model: AppModel) { self.model = model }

    var isActive: Bool { session != nil }
    /// The package being recorded into, while a recording runs.
    var packagePath: String? { session.map { AppModel.key($0.package.url) } }

    func status() -> RecordingStatus { session?.status() ?? .idle }

    // MARK: Start

    static func validatedGroup(_ group: String?) throws -> String? {
        guard let group else { return nil }
        let trimmed = group.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return try ProjectGroupNaming.validate(trimmed)
    }

    func start(_ p: StartParams, group: String? = nil) async throws -> RecordingStatus {
        guard session == nil else {
            throw LaochenError(.alreadyRecording, "A recording is already running (\(session?.package.url.path ?? "")).",
                               hint: "Run `laochen record stop` first.")
        }
        let validatedGroup = try Self.validatedGroup(group ?? p.group)
        defaultGUIGroup = nil
        let cameraOnly = p.cameraOnly ?? false
        if cameraOnly && (p.display != nil || p.window != nil || p.area != nil) {
            throw LaochenError(.invalidValue, "--camera-only cannot be combined with --display, --window, or --area.",
                               hint: "Remove the screen target options or omit --camera-only.")
        }
        if cameraOnly && (p.systemAudio ?? false) {
            throw LaochenError(.invalidValue, "--system-audio cannot be used with --camera-only because it requires screen capture.")
        }
        let target: CaptureTargetSpec
        if let window = p.window {
            guard p.area == nil, p.display == nil else {
                throw LaochenError(.invalidValue, "--window cannot be combined with --display or --area.")
            }
            target = .window(window)
        } else if let a = p.area {
            guard a.count == 4, a.allSatisfy(\.isFinite) else {
                throw LaochenError(.invalidValue, "--area needs x,y,w,h as four numbers.", hint: "Example: --area 100,100,1280,720 (points from the display's top-left).")
            }
            target = .area(x: a[0], y: a[1], width: a[2], height: a[3], display: p.display)
        } else {
            target = .display(id: p.display)
        }
        let fps = p.fps ?? 60
        guard (1...120).contains(fps) else { throw LaochenError(.invalidValue, "fps must be between 1 and 120.") }
        let codec = (p.codec ?? "hevc").lowercased()
        guard codec == "hevc" || codec == "h264" else { throw LaochenError(.invalidValue, "codec must be hevc or h264.") }

        let options = RecordingOptions(target: target, cameraOnly: cameraOnly, microphone: p.mic ?? false,
                                       microphoneDeviceID: p.micDevice.flatMap { $0 == "default" || $0.isEmpty ? nil : $0 },
                                       systemAudio: p.systemAudio ?? false, camera: cameraOnly || (p.camera ?? false),
                                       cameraDeviceID: p.cameraDevice.flatMap { $0 == "default" || $0.isEmpty ? nil : $0 },
                                       codec: codec, fps: fps,
                                       output: try Self.outputURL(p.out))
        let s = RecordingSession(options: options)
        session = s
        appliesDefaults = p.fromGUI ?? false
        pendingGroup = validatedGroup
        do {
            try await s.start()
        } catch {
            session = nil
            pendingGroup = nil
            throw error
        }
        return s.status()
    }

    private static func outputURL(_ out: String?) throws -> URL {
        let fm = FileManager.default
        var url: URL
        if let out, !out.isEmpty {
            url = URL(fileURLWithPath: out)
        } else {
            let folder = ProjectsFolder.current
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd HH.mm.ss"
            url = folder.appendingPathComponent("Recording \(f.string(from: Date()))")
        }
        if url.pathExtension != ProjectPackage.packageExtension { url.appendPathExtension(ProjectPackage.packageExtension) }
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            throw LaochenError(.ioError, "Could not create \(url.deletingLastPathComponent().path): \(error.localizedDescription)")
        }
        return url
    }

    // MARK: Pause / resume

    func pause() throws -> RecordingStatus {
        guard let session else { throw LaochenError(.notRecording, "No recording is running.") }
        try session.pause()
        return session.status()
    }

    func resume() throws -> RecordingStatus {
        guard let session else { throw LaochenError(.notRecording, "No recording is running.") }
        try session.resume()
        return session.status()
    }

    // MARK: Stop

    struct StopOutcome {
        var project: ProjectSession
        var status: RecordingStatus
        var warnings: [String]
        var autoZoom: ZoomRegenerateReport?
    }

    func stop() async throws -> StopOutcome {
        guard let session else { throw LaochenError(.notRecording, "No recording is running.", hint: "Run `laochen record start`.") }
        let requestedGroup = pendingGroup
        let result: RecordingResult
        do {
            result = try await session.stop()
        } catch {
            self.session = nil
            self.pendingGroup = nil
            throw error
        }
        self.session = nil
        self.pendingGroup = nil
        let project = try model.open(path: result.package.url.path)
        var warnings = result.warnings
        if let requestedGroup {
            try applyGroup(requestedGroup, to: project)
        }
        var autoZoom: ZoomRegenerateReport?
        let defaults = appliesDefaults ? RecordingDefaults.load() : nil
        if defaults?.background == nil,
           let wallpaper = defaults?.resolvedWallpaperURL() ?? Wallpapers.current() {
            do { try project.setWallpaper(wallpaper, label: "background", author: .cli) }
            catch { warnings.append("Could not use the desktop picture as background: \((error as? LaochenError)?.message ?? "\(error)")") }
        }
        if let defaults {
            let ops = defaults.ops(for: project.project)
            if !ops.isEmpty {
                do { _ = try project.apply(label: "recording defaults", ops: ops, dryRun: false, author: .cli) }
                catch let e as LaochenError { warnings.append("Could not apply the last chosen aspect and camera look: \(e.message)") }
            }
        }
        do {
            autoZoom = try project.regenerateZooms(range: nil, params: AutoZoomParameters(), label: "auto-zoom")
        } catch let e as LaochenError {
            warnings.append("Auto-zoom failed: \(e.message)")
        }
        return StopOutcome(project: project, status: result.status, warnings: warnings, autoZoom: autoZoom)
    }

    @discardableResult
    func applyGroup(_ group: String?, to project: ProjectSession) throws -> Bool {
        guard let normalized = try Self.validatedGroup(group) else { return false }
        try project.setGroup(normalized)
        model.libraryChanged()
        return true
    }
}
