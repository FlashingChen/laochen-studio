import XCTest
import LaochenCore
import LaochenRender
@testable import LaochenStudioKit

/// Final state of a fake runner: every output is written, then the item's behaviour is decided by `script`.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var open = false
    private(set) var started: [String] = []
    func markStarted(_ name: String) { lock.lock(); started.append(name); lock.unlock() }
    var startedNames: [String] { lock.lock(); defer { lock.unlock() }; return started }
    func release() { lock.lock(); open = true; lock.unlock() }
    var isOpen: Bool { lock.lock(); defer { lock.unlock() }; return open }
}

private func result(_ o: ExportOptions) -> ExportResult {
    let json = """
    {"path":"\(o.output.path)","width":\(o.canvas.width),"height":\(o.canvas.height),"fps":\(o.fps),"codec":"hevc","frames":300,
     "duration":10,"hasAudio":true,"bytes":10,"seconds":1,"speedFactor":10,"framesPerSecond":300}
    """
    return try! JSONDecoder().decode(ExportResult.self, from: Data(json.utf8))
}

final class TwoAspectExportTests: XCTestCase {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("laochen-exp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func plan(_ dir: URL, _ aspects: [String]) throws -> ExportPlan {
        let project = Project.make(name: "T", size: [1920, 1080], fps: 60, duration: 10)
        return try ExportPlan.resolve(project: project, output: dir.appendingPathComponent("demo.mp4"), codec: nil, aspect: nil,
                                      aspects: aspects, resolution: nil, fps: 30, range: nil)
    }

    private func wait(_ job: ExportJob) async throws {
        for _ in 0..<500 {
            if job.status().state != .running { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("the job did not end")
    }

    private var project: Project { Project.make(name: "T", size: [1920, 1080], fps: 60, duration: 10) }

    func testSuccessWritesEveryItemOnce() async throws {
        let dir = try tempDir()
        let manager = ExportManager()
        let gate = Gate()
        let job = try manager.start(project: project, packageURL: dir, plan: try plan(dir, ["4:3", "3:4"])) { _, _, o, _, progress in
            gate.markStarted(o.output.lastPathComponent)
            progress(ExportProgress(framesDone: 150, totalFrames: 300, fraction: 0.5, elapsed: 1))
            try Data("x".utf8).write(to: o.output)
            return result(o)
        }
        try await wait(job)
        let s = job.status()
        XCTAssertEqual(s.state, .finished)
        XCTAssertEqual(gate.startedNames, ["demo-4x3.mp4", "demo-3x4.mp4"], "one after another, in aspect order")
        XCTAssertEqual(s.items.map(\.state), [.finished, .finished])
        XCTAssertEqual(s.items.map(\.aspect), ["4:3", "3:4"])
        XCTAssertEqual(s.items.map { "\($0.width)x\($0.height)" }, ["1440x1080", "1080x1440"])
        XCTAssertTrue(s.items.allSatisfy { $0.result != nil })
        XCTAssertEqual(s.fraction, 1)
        XCTAssertEqual(s.output, dir.appendingPathComponent("demo-3x4.mp4").path, "top-level fields describe the last item")
        XCTAssertEqual(s.result?.path, s.output)
        XCTAssertEqual(s.width, 1080); XCTAssertEqual(s.height, 1440)
        XCTAssertNil(s.error)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("demo-4x3.mp4").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("demo-3x4.mp4").path))
        // The status encodes (it is the IPC answer).
        let json = try JSONEncoder().encode(s)
        XCTAssertTrue(String(decoding: json, as: UTF8.self).contains("\"items\""))
    }

    func testFractionCoversTheWholeJobAndItemsShowWaiting() async throws {
        let dir = try tempDir()
        let manager = ExportManager()
        let gate = Gate()
        let job = try manager.start(project: project, packageURL: dir, plan: try plan(dir, ["4:3", "3:4"])) { _, _, o, _, progress in
            try Data("x".utf8).write(to: o.output)
            if o.output.lastPathComponent == "demo-3x4.mp4" {
                progress(ExportProgress(framesDone: 150, totalFrames: 300, fraction: 0.5, elapsed: 1))
                while !gate.isOpen { try await Task.sleep(for: .milliseconds(5)) }
            }
            return result(o)
        }
        for _ in 0..<300 where job.status().items[1].state != .running { try await Task.sleep(for: .milliseconds(10)) }
        for _ in 0..<300 where job.status().framesDone == 0 { try await Task.sleep(for: .milliseconds(10)) }
        let mid = job.status()
        XCTAssertEqual(mid.state, .running)
        XCTAssertEqual(mid.items.map(\.state), [.finished, .running])
        XCTAssertEqual(mid.fraction, 0.75, accuracy: 1e-9)
        XCTAssertEqual(mid.output, dir.appendingPathComponent("demo-3x4.mp4").path, "the item in progress")
        XCTAssertEqual(mid.framesDone, 150)
        gate.release()
        try await wait(job)
        XCTAssertEqual(job.status().state, .finished)
    }

    func testFailureKeepsFinishedFilesAndAnOlderExport() async throws {
        let dir = try tempDir()
        let manager = ExportManager()
        let gate = Gate()
        try Data("old".utf8).write(to: dir.appendingPathComponent("demo-1x1.mp4"))
        let job = try manager.start(project: project, packageURL: dir, plan: try plan(dir, ["4:3", "1:1", "3:4"])) { _, _, o, _, _ in
            gate.markStarted(o.output.lastPathComponent)
            if o.output.lastPathComponent == "demo-1x1.mp4" { throw LaochenError(.exportFailed, "disk full") }
            try Data("x".utf8).write(to: o.output)
            return result(o)
        }
        try await wait(job)
        let s = job.status()
        XCTAssertEqual(s.state, .failed)
        XCTAssertEqual(s.items.map(\.state), [.finished, .failed, .cancelled], "the rest never runs")
        XCTAssertEqual(gate.startedNames, ["demo-4x3.mp4", "demo-1x1.mp4"])
        XCTAssertEqual(s.error?.message, "disk full")
        XCTAssertEqual(s.output, dir.appendingPathComponent("demo-1x1.mp4").path)
        XCTAssertNil(s.result)
        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("demo-4x3.mp4").path), "finished files stay")
        XCTAssertEqual(try? Data(contentsOf: dir.appendingPathComponent("demo-1x1.mp4")), Data("old".utf8), "a run that fails before writing leaves the older export")
        XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("demo-3x4.mp4").path))
    }

    func testCancelStopsTheRest() async throws {
        let dir = try tempDir()
        let manager = ExportManager()
        let gate = Gate()
        let job = try manager.start(project: project, packageURL: dir, plan: try plan(dir, ["4:3", "3:4", "9:16"])) { _, _, o, cancel, _ in
            gate.markStarted(o.output.lastPathComponent)
            if o.output.lastPathComponent == "demo-3x4.mp4" {
                while !cancel.isCancelled { try await Task.sleep(for: .milliseconds(5)) }
                throw LaochenError(.exportCancelled, "The export was cancelled.")
            }
            try Data("x".utf8).write(to: o.output)
            return result(o)
        }
        for _ in 0..<300 where job.status().items[1].state != .running { try await Task.sleep(for: .milliseconds(10)) }
        job.cancel.cancel()
        try await wait(job)
        let s = job.status()
        XCTAssertEqual(s.state, .cancelled)
        XCTAssertEqual(s.items.map(\.state), [.finished, .cancelled, .cancelled])
        XCTAssertEqual(gate.startedNames, ["demo-4x3.mp4", "demo-3x4.mp4"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("demo-4x3.mp4").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("demo-3x4.mp4").path))
        XCTAssertEqual(s.error?.code, "export_cancelled")
    }

    func testRunningCheckCoversEveryOutput() async throws {
        let dir = try tempDir()
        let manager = ExportManager()
        let gate = Gate()
        let slow: ExportManager.Runner = { _, _, o, _, _ in
            while !gate.isOpen { try await Task.sleep(for: .milliseconds(5)) }
            return result(o)
        }
        let first = try manager.start(project: project, packageURL: dir, plan: try plan(dir, ["4:3", "3:4"]), run: slow)
        // Overlaps the SECOND file of the running job only.
        let overlap = try ExportPlan.resolve(project: project, output: dir.appendingPathComponent("demo-3x4.mp4"), codec: nil, aspect: "3:4",
                                             aspects: nil, resolution: nil, fps: 30, range: nil)
        XCTAssertThrowsError(try manager.start(project: project, packageURL: dir, plan: overlap, run: slow)) {
            XCTAssertEqual(($0 as? LaochenError)?.code, .exportFailed)
        }
        let other = try ExportPlan.resolve(project: project, output: dir.appendingPathComponent("other.mp4"), codec: nil, aspect: "3:4",
                                           aspects: nil, resolution: nil, fps: 30, range: nil)
        let second = try manager.start(project: project, packageURL: dir, plan: other, run: slow)
        gate.release()
        try await wait(first); try await wait(second)
        // Once finished the path is free again.
        let again = try manager.start(project: project, packageURL: dir, plan: overlap) { _, _, o, _, _ in result(o) }
        try await wait(again)
        XCTAssertEqual(again.status().state, .finished)
    }

    func testSingleAspectKeepsTheOldShape() async throws {
        let dir = try tempDir()
        let manager = ExportManager()
        let job = try manager.start(project: project, packageURL: dir, plan: try plan(dir, ["9:16"])) { _, _, o, _, _ in result(o) }
        try await wait(job)
        let s = job.status()
        XCTAssertEqual(s.items.count, 1)
        XCTAssertEqual(s.output, dir.appendingPathComponent("demo.mp4").path)
        XCTAssertEqual(s.result?.path, s.output)
        XCTAssertEqual(s.fraction, 1)
    }
}

@MainActor
final class ExportSelectionTests: XCTestCase {
    func testSelectionFromSettings() {
        var e = ExportSettings()
        XCTAssertEqual(ExportModel.selection(e), [.widescreen])
        e.exportAspects = ["3:4", "4:3"]
        XCTAssertEqual(ExportModel.selection(e), [.standard, .portrait], "ordered")
        e.exportAspects = []
        e.aspect = "9:16"
        XCTAssertEqual(ExportModel.selection(e), [.vertical], "falls back to the stage aspect")
    }

    func testToggleKeepsOneAndLeavesTheStageAlone() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("laochen-sel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let project = Project.make(name: "T", size: [1920, 1080], fps: 60, duration: 10)
        let pkg = try ProjectPackage.create(at: dir.appendingPathComponent("T.laochen"), project: project)
        let (p, loaded) = try ProjectPackage.open(at: pkg.url)
        let session = ProjectSession(package: p, project: loaded)
        let model = ExportModel(session: session, host: AppModel(), time: 0, cursorTrack: nil)
        defer { model.shutdown() }
        XCTAssertEqual(model.aspects, [.widescreen])
        model.toggle(.widescreen)
        XCTAssertEqual(model.aspects, [.widescreen], "the last one cannot be removed")
        model.toggle(.portrait)
        model.toggle(.standard)
        XCTAssertEqual(model.aspects, [.widescreen, .standard, .portrait])
        model.toggle(.widescreen)
        XCTAssertEqual(model.aspects, [.standard, .portrait])
        XCTAssertEqual(session.project.export.exportAspects, ["4:3", "3:4"], "saved with output.set")
        XCTAssertEqual(session.project.export.aspect, "16:9", "the stage aspect did not change")
        XCTAssertEqual(model.canvas(for: .standard), CanvasSize(width: 1440, height: 1080))
        let one = ExportModel.estimateBytes(canvas: model.canvas(for: .standard), fps: 60, codec: .hevc, duration: 10)
        let two = ExportModel.estimateBytes(canvas: model.canvas(for: .portrait), fps: 60, codec: .hevc, duration: 10)
        XCTAssertEqual(model.estimatedBytes, one + two, accuracy: 1, "the estimate is the sum")
    }
}
