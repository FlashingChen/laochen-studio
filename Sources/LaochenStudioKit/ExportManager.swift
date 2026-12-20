import Foundation
import LaochenCore
import LaochenRender

/// Runs exports as background tasks so the host keeps answering other requests. Each job works on a snapshot
/// of the project taken when it started; later edits do not change a running export. One job writes every aspect
/// of its plan, one file after another, from the same snapshot, range, fps and codec.
final class ExportJob: @unchecked Sendable {
    enum State: String, Codable, Sendable { case running, finished, failed, cancelled }
    enum ItemState: String, Codable, Sendable { case waiting, running, finished, failed, cancelled }

    struct Item: Codable, Equatable, Sendable {
        var aspect: String
        var output: String
        var width: Int
        var height: Int
        var state: ItemState
        var result: ExportResult?
    }

    /// The top-level fields describe the item in progress, or the last one; `fraction` is the whole job's.
    struct Status: Codable, Equatable, Sendable {
        var job: String
        var state: State
        var output: String
        var framesDone: Int
        var totalFrames: Int
        var fraction: Double
        var elapsed: Double
        var width: Int
        var height: Int
        var fps: Int
        var codec: String
        var result: ExportResult?
        var error: IPCErrorInfo?
        var items: [Item]
    }

    struct IPCErrorInfo: Codable, Equatable, Sendable {
        var code: String
        var message: String
        var hint: String?
    }

    let id: String
    let plan: ExportPlan
    let cancel = CancellationFlag()
    private let lock = NSLock()
    private var state = State.running
    private var items: [Item]
    private var current = 0
    private var progress = ExportProgress(framesDone: 0, totalFrames: 0, fraction: 0, elapsed: 0)
    private var error: IPCErrorInfo?
    private let started = Date()
    private var finishedAt: Date?

    init(id: String, plan: ExportPlan) {
        self.id = id
        self.plan = plan
        items = plan.items.map {
            Item(aspect: $0.aspect, output: $0.output.path, width: $0.canvas.width, height: $0.canvas.height, state: .waiting, result: nil)
        }
    }

    /// Every output path of the job.
    var outputs: [URL] { plan.items.map(\.output) }

    func begin(_ i: Int) {
        lock.lock()
        current = i
        items[i].state = .running
        progress = ExportProgress(framesDone: 0, totalFrames: 0, fraction: 0, elapsed: 0)
        lock.unlock()
    }

    func update(_ p: ExportProgress) { lock.lock(); progress = p; lock.unlock() }

    func finishItem(_ i: Int, _ r: ExportResult) {
        lock.lock()
        items[i].state = .finished
        items[i].result = r
        progress.framesDone = progress.totalFrames
        progress.fraction = 1
        lock.unlock()
    }

    /// Every item finished.
    func complete() {
        lock.lock(); state = .finished; finishedAt = Date(); lock.unlock()
    }

    /// Item `i` failed or was cancelled; the items after it never run and count as cancelled.
    func fail(at i: Int, _ e: LaochenError) {
        lock.lock()
        let cancelled = e.code == .exportCancelled
        if items[i].state != .finished { items[i].state = cancelled ? .cancelled : .failed }
        for k in (i + 1)..<max(items.count, i + 1) where items[k].state == .waiting { items[k].state = .cancelled }
        current = i
        state = cancelled ? .cancelled : .failed
        error = IPCErrorInfo(code: e.code.rawValue, message: e.message, hint: e.hint)
        finishedAt = Date()
        lock.unlock()
    }

    func status() -> Status {
        lock.lock(); defer { lock.unlock() }
        let n = Double(items.count)
        let done = Double(items.filter { $0.state == .finished }.count)
        let inProgress = items[current].state == .running ? progress.fraction : 0
        let fraction = state == .finished ? 1 : min(1, (done + inProgress) / n)
        let item = items[current]
        let lastResult = items.last(where: { $0.result != nil })?.result
        return Status(job: id, state: state, output: item.output, framesDone: progress.framesDone,
                      totalFrames: progress.totalFrames, fraction: fraction,
                      elapsed: (finishedAt ?? Date()).timeIntervalSince(started),
                      width: item.width, height: item.height, fps: plan.fps,
                      codec: plan.gif != nil ? "gif" : plan.codec.rawValue,
                      result: state == .finished ? lastResult : nil, error: error, items: items)
    }
}

final class ExportManager: @unchecked Sendable {
    /// Writes one file. Tests replace it; the host uses `Exporter.export` (or `GifExporter.export` for GIF plans).
    typealias Runner = @Sendable (Project, URL, ExportOptions, CancellationFlag, @escaping @Sendable (ExportProgress) -> Void) async throws -> ExportResult

    static let defaultRunner: Runner = { project, url, options, cancel, progress in
        if let gif = options.gif {
            let started = Date()
            let r = try await GifExporter.export(
                project: project,
                packageURL: url,
                out: options.output,
                range: options.range,
                aspect: gif.aspect,
                width: gif.width,
                fps: gif.fps,
                layer: gif.layer,
                cancel: cancel,
                progress: progress
            )
            let seconds = Date().timeIntervalSince(started)
            return ExportResult(
                path: r.out,
                width: r.width,
                height: r.height,
                fps: max(1, Int(r.fps.rounded())),
                codec: "gif",
                frames: r.frames,
                duration: r.duration,
                hasAudio: false,
                audioNote: "GIF has no audio",
                bytes: r.bytes,
                seconds: seconds,
                speedFactor: r.duration / max(seconds, 1e-6),
                framesPerSecond: Double(r.frames) / max(seconds, 1e-6)
            )
        }
        return try await Exporter.export(project: project, packageURL: url, options: options, cancel: cancel, progress: progress)
    }

    private let lock = NSLock()
    private var jobs: [String: ExportJob] = [:]
    private var order: [String] = []
    private var counter = 0

    func start(project: Project, packageURL: URL, plan: ExportPlan, run: @escaping Runner = ExportManager.defaultRunner) throws -> ExportJob {
        guard !plan.items.isEmpty else { throw LaochenError(.exportFailed, "Nothing to export: no aspect was given.") }
        lock.lock()
        let wanted = Set(plan.items.map(\.output))
        let busy = jobs.values.first { $0.status().state == .running && !wanted.isDisjoint(with: $0.outputs) }
        if let busy {
            lock.unlock()
            let path = busy.outputs.first { wanted.contains($0) }?.path ?? plan.items[0].output.path
            throw LaochenError(.exportFailed, "An export to \(path) is already running.",
                               hint: "Wait for it, or run `laochen export status`.")
        }
        counter += 1
        let job = ExportJob(id: "e\(counter)", plan: plan)
        jobs[job.id] = job
        order.append(job.id)
        lock.unlock()
        Task.detached {
            for (i, item) in plan.items.enumerated() {
                if job.cancel.isCancelled {
                    job.fail(at: i, LaochenError(.exportCancelled, "The export was cancelled."))
                    return
                }
                job.begin(i)
                do {
                    let result = try await run(project, packageURL, plan.options(for: item), job.cancel) { job.update($0) }
                    job.finishItem(i, result)
                } catch {
                    let e = (error as? LaochenError) ?? LaochenError(.exportFailed, "\(error)")
                    // The exporter removes its own partial file. Do not delete here: a run that fails before
                    // writing anything must leave an older export at this path alone.
                    job.fail(at: i, e)
                    return
                }
            }
            job.complete()
        }
        return job
    }

    func job(_ id: String?) throws -> ExportJob {
        lock.lock(); defer { lock.unlock() }
        guard let key = id ?? order.last, let job = jobs[key] else {
            throw LaochenError(.exportNotFound, id.map { "No export job \"\($0)\"." } ?? "No export has been started.",
                               hint: "Start one with `laochen export --out video.mp4`.")
        }
        return job
    }

    var hasRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return jobs.values.contains { $0.status().state == .running }
    }
}
