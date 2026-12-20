import AppKit
import CoreGraphics
import Foundation
import LaochenCore
import LaochenRender
import Observation

enum ExportResolution: Int, CaseIterable, Identifiable {
    case p1080 = 1080, p1440 = 1440, p2160 = 2160
    var id: Int { rawValue }
    var title: String { self == .p2160 ? "4K" : "\(rawValue)p" }
    /// Argument for `OutputSizing.parseResolution`.
    var argument: String { self == .p2160 ? "4k" : "\(rawValue)p" }
}

/// The Export sheet: choices, a size estimate, a preview through the renderer, and one export job.
/// Jobs run in the host's `ExportManager`, the same one `laochen export` uses.
@MainActor
@Observable
final class ExportModel {
    enum Phase: Equatable { case idle, running, done, failed(String) }

    static let outputDirectoryKey = "laochen.export.outputDirectory"
    static var defaultOutputDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/Laochen Studio", isDirectory: true)
    }

    // The aspects to export, codec and fps are the project's output format: a choice here is saved (one undo step).
    // The stage aspect (`export.aspect`) is not touched. Any change puts a finished export back to "Export".
    /// Selected aspects in `AspectRatio` order; never empty.
    private(set) var aspects: [AspectRatio] = [.widescreen] {
        didSet { if aspects != oldValue { renderPreview(); save(OutputSetOp(exportAspects: aspects.map(\.rawValue))) } }
    }
    var codec: ExportCodec = .hevc { didSet { if codec != oldValue { save(OutputSetOp(codec: codec.rawValue)) } } }
    var resolution: ExportResolution = .p1080 { didSet { if resolution != oldValue { settingsChanged() } } }
    var fps = 60 { didSet { if fps != oldValue { save(OutputSetOp(fps: Double(fps))) } } }
    var outputName: String = "" { didSet { if outputName != oldValue { settingsChanged() } } }
    var outputDirectory: URL = defaultOutputDirectory {
        didSet {
            guard outputDirectory != oldValue else { return }
            settingsChanged()
            guard !loading, persistsOutputDirectory else { return }
            defaults.set(outputDirectory.path, forKey: Self.outputDirectoryKey)
        }
    }
    @ObservationIgnored private var loading = true
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let persistsOutputDirectory: Bool
    private(set) var phase: Phase = .idle
    private(set) var progress = 0.0
    private(set) var previewImages: [AspectRatio: CGImage] = [:]
    private(set) var outputURLs: [URL] = []

    @ObservationIgnored private let session: ProjectSession
    @ObservationIgnored private let host: AppModel
    @ObservationIgnored private let cursorTrack: CursorTrack?
    @ObservationIgnored private let time: Double
    @ObservationIgnored private let still = StillRenderer()
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var job: ExportJob?

    init(
        session: ProjectSession,
        host: AppModel,
        time: Double,
        cursorTrack: CursorTrack?,
        outputDirectory: URL? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.session = session
        self.host = host
        self.time = time
        self.cursorTrack = cursorTrack
        self.defaults = defaults
        self.persistsOutputDirectory = (outputDirectory == nil)
        self.outputName = session.project.name
        self.outputDirectory = outputDirectory ?? Self.savedOutputDirectory(defaults: defaults)
        aspects = Self.selection(session.project.export)
        codec = ExportCodec(rawValue: session.project.export.codec) ?? .hevc
        fps = session.project.export.fps >= 45 ? 60 : 30
        loading = false
        renderPreview()
    }

    static func savedOutputDirectory(defaults: UserDefaults = .standard, fileManager: FileManager = .default) -> URL {
        if let path = defaults.string(forKey: outputDirectoryKey), !path.isEmpty {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: url.path, isDirectory: &isDir) {
                if isDir.boolValue && fileManager.isWritableFile(atPath: url.path) {
                    return url
                }
            } else {
                var ancestor = url.deletingLastPathComponent()
                while !fileManager.fileExists(atPath: ancestor.path) && ancestor.path != "/" {
                    ancestor.deleteLastPathComponent()
                }
                if fileManager.isWritableFile(atPath: ancestor.path) {
                    return url
                }
            }
        }
        return defaultOutputDirectory
    }

    var outputDirectoryLabel: String {
        let name = outputDirectory.lastPathComponent
        return name.isEmpty ? outputDirectory.path : name
    }

    func chooseOutputDirectory() {
        guard phase != .running else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = outputDirectory
        panel.prompt = "选择"
        panel.message = "选择导出位置"
        if panel.runModal() == .OK, let url = panel.url {
            outputDirectory = url
        }
    }

    private func save(_ op: OutputSetOp) {
        settingsChanged()
        guard !loading else { return }
        _ = try? session.apply(label: "输出设置", ops: [.outputSet(op)], dryRun: false, author: .user)
    }

    private func settingsChanged() {
        guard !loading, phase != .running else { return }
        if phase != .idle { phase = .idle; progress = 0 }
    }

    var sourceSize: [Int]? { session.project.sources.screen.size }

    func canvas(for aspect: AspectRatio) -> CanvasSize {
        OutputSizing.canvas(aspect: aspect, shortSide: resolution.rawValue, sourceSize: sourceSize)
    }

    /// The saved export aspects as a valid, ordered selection (falls back to the stage aspect).
    static func selection(_ export: ExportSettings) -> [AspectRatio] {
        let list = export.exportAspects.compactMap { AspectRatio(rawValue: $0) }
        let chosen = list.isEmpty ? [AspectRatio(rawValue: export.aspect) ?? .widescreen] : list
        return AspectRatio.allCases.filter { chosen.contains($0) }
    }

    func isSelected(_ a: AspectRatio) -> Bool { aspects.contains(a) }

    /// Clicking toggles an aspect; the last one cannot be removed.
    func toggle(_ a: AspectRatio) {
        guard phase != .running else { return }
        if aspects.contains(a) {
            guard aspects.count > 1 else { return }
            aspects.removeAll { $0 == a }
        } else {
            aspects = AspectRatio.allCases.filter { aspects.contains($0) || $0 == a }
        }
    }

    /// For snapshots and tests: replaces the selection.
    func select(_ list: [AspectRatio]) {
        guard !list.isEmpty else { return }
        aspects = AspectRatio.allCases.filter { list.contains($0) }
    }

    var isBusy: Bool { phase == .running }

    // MARK: Estimate

    /// Rough output size: pixels per second times a bits-per-pixel guess for screen content.
    static func estimateBytes(canvas: CanvasSize, fps: Int, codec: ExportCodec, duration: Double) -> Double {
        let bpp = codec == .h264 ? 0.08 : 0.05
        return Double(canvas.width * canvas.height) * Double(fps) * bpp * max(duration, 0) / 8
    }

    var estimatedBytes: Double {
        aspects.reduce(0) {
            $0 + Self.estimateBytes(canvas: canvas(for: $1), fps: fps, codec: codec, duration: session.project.timelineDuration)
        }
    }

    /// "174" and "MB" (or "1.20" and "GB").
    static func sizeText(bytes: Double) -> (number: String, unit: String) {
        let mb = bytes / 1_000_000
        if mb >= 1000 { return (String(format: "%.2f", mb / 1000), "GB") }
        return (mb < 10 ? String(format: "%.1f", mb) : String(Int(mb.rounded())), "MB")
    }

    var sizeFraction: Double { min(1, estimatedBytes / 1_200_000_000) }

    // MARK: Output path

    /// Replaces path-separator characters, strips a trailing `.mp4` (case-insensitive), and trims whitespace so `AVAssetWriter` always gets a valid filename.
    static func sanitizeFileName(_ name: String) -> String {
        var cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasSuffix(".mp4") {
            cleaned = String(cleaned.dropLast(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleaned.isEmpty ? "Export" : cleaned
    }

    /// One file per aspect: `<name> 4x3.mp4`, `<name> 3x4.mp4`. When any of them exists all get the same number
    /// (`<name> 4x3 2.mp4`), so a pair stays a pair.
    static func uniqueURLs(directory: URL, name: String, aspects: [AspectRatio], exists: (URL) -> Bool) -> [URL] {
        let safeName = sanitizeFileName(name)
        var n = 1
        while true {
            let urls = aspects.map { a -> URL in
                let tag = a.rawValue.replacingOccurrences(of: ":", with: "x")
                return directory.appendingPathComponent(n == 1 ? "\(safeName) \(tag).mp4" : "\(safeName) \(tag) \(n).mp4")
            }
            if !urls.contains(where: exists) { return urls }
            n += 1
        }
    }

    // MARK: Preview

    func renderPreview() {
        previewTask?.cancel()
        let project = session.project
        let url = session.package.url
        let track = cursorTrack
        let t = time
        let wanted = aspects
        previewTask = Task { [weak self] in
            guard let self else { return }
            for a in wanted {
                let size = OutputSizing.canvas(aspect: a, shortSide: 540, sourceSize: project.sources.screen.size)
                let image = try? await self.still.image(project: project, packageURL: url, cursorTrack: track, time: t, canvas: size)
                if Task.isCancelled { return }
                if let image { self.previewImages[a] = image }
            }
        }
    }

    // MARK: Export

    func start(run: @escaping ExportManager.Runner = ExportManager.defaultRunner) {
        guard phase != .running else { return }
        let project = session.project
        let folder = outputDirectory
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let baseName = outputName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? project.name : outputName
            let urls = Self.uniqueURLs(directory: folder, name: baseName, aspects: aspects) { FileManager.default.fileExists(atPath: $0.path) }
            let items = zip(aspects, urls).map { ExportItemPlan(aspect: $0.rawValue, output: $1, canvas: canvas(for: $0)) }
            let plan = ExportPlan(items: items, codec: codec, fps: fps)
            let job = try host.exports.start(project: project, packageURL: session.package.url, plan: plan, run: run)
            self.job = job
            outputURLs = urls
            progress = 0
            phase = .running
            poll(job)
        } catch {
            phase = .failed((error as? LaochenError)?.message ?? error.localizedDescription)
        }
    }

    func cancel() {
        job?.cancel.cancel()
    }

    private func poll(_ job: ExportJob) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                let s = job.status()
                guard let self else { return }
                self.progress = s.fraction
                switch s.state {
                case .running: break
                case .finished:
                    self.progress = 1
                    self.phase = .done
                    return
                case .cancelled:
                    self.phase = .idle; self.progress = 0
                    return
                case .failed:
                    self.phase = .failed(s.error?.message ?? "导出失败。")
                    return
                }
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    func reveal() {
        let existing = outputURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(existing)
    }

    /// For snapshots only.
    func setSnapshotPhase(_ p: Phase, progress: Double) { phase = p; self.progress = progress }

    func shutdown() { previewTask?.cancel(); pollTask?.cancel() }
}
