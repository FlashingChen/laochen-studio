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

    // The aspects to export, codec and fps are the project's output format: a choice here is saved (one undo step).
    // The stage aspect (`export.aspect`) is not touched. Any change puts a finished export back to "Export".
    /// Selected aspects in `AspectRatio` order; never empty.
    private(set) var aspects: [AspectRatio] = [.widescreen] {
        didSet { if aspects != oldValue { renderPreview(); save(OutputSetOp(exportAspects: aspects.map(\.rawValue))) } }
    }
    var codec: ExportCodec = .hevc { didSet { if codec != oldValue { save(OutputSetOp(codec: codec.rawValue)) } } }
    var resolution: ExportResolution = .p1080 { didSet { if resolution != oldValue { settingsChanged() } } }
    var fps = 60 { didSet { if fps != oldValue { save(OutputSetOp(fps: Double(fps))) } } }
    @ObservationIgnored private var loading = true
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

    init(session: ProjectSession, host: AppModel, time: Double, cursorTrack: CursorTrack?) {
        self.session = session
        self.host = host
        self.time = time
        self.cursorTrack = cursorTrack
        aspects = Self.selection(session.project.export)
        codec = ExportCodec(rawValue: session.project.export.codec) ?? .hevc
        fps = session.project.export.fps >= 45 ? 60 : 30
        loading = false
        renderPreview()
    }

    private func save(_ op: OutputSetOp) {
        settingsChanged()
        guard !loading else { return }
        _ = try? session.apply(label: "Output", ops: [.outputSet(op)], dryRun: false, author: .user)
    }

    private func settingsChanged() {
        guard !loading, phase != .running else { return }
        if phase != .idle { phase = .idle; progress = 0 }
    }

    func canvas(for aspect: AspectRatio) -> CanvasSize { OutputSizing.canvas(aspect: aspect, shortSide: resolution.rawValue) }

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

    /// One file per aspect: `<name> 4x3.mp4`, `<name> 3x4.mp4`. When any of them exists all get the same number
    /// (`<name> 4x3 2.mp4`), so a pair stays a pair.
    static func uniqueURLs(directory: URL, name: String, aspects: [AspectRatio], exists: (URL) -> Bool) -> [URL] {
        var n = 1
        while true {
            let urls = aspects.map { a -> URL in
                let tag = a.rawValue.replacingOccurrences(of: ":", with: "x")
                return directory.appendingPathComponent(n == 1 ? "\(name) \(tag).mp4" : "\(name) \(tag) \(n).mp4")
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
                let size = OutputSizing.canvas(aspect: a, shortSide: 540)
                let image = try? await self.still.image(project: project, packageURL: url, cursorTrack: track, time: t, canvas: size)
                if Task.isCancelled { return }
                if let image { self.previewImages[a] = image }
            }
        }
    }

    // MARK: Export

    func start() {
        guard phase != .running else { return }
        let project = session.project
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/Laochen Studio", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let urls = Self.uniqueURLs(directory: folder, name: project.name, aspects: aspects) { FileManager.default.fileExists(atPath: $0.path) }
            let items = zip(aspects, urls).map { ExportItemPlan(aspect: $0.rawValue, output: $1, canvas: canvas(for: $0)) }
            let plan = ExportPlan(items: items, codec: codec, fps: fps)
            let job = try host.exports.start(project: project, packageURL: session.package.url, plan: plan)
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
                    self.phase = .failed(s.error?.message ?? "Export failed.")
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
