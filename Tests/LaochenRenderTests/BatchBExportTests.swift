import XCTest
import LaochenCore
@testable import LaochenRender

final class BatchBExportTests: XCTestCase {
    func testAtomicReplacePreservesExistingOnMissingTemp() throws {
        let dir = try makeTempDirectory()
        let dest = dir.appendingPathComponent("demo.mp4")
        let sentinel = Data("EXISTING-MP4".utf8)
        try sentinel.write(to: dest)

        let missingTemp = dir.appendingPathComponent(".demo.mp4.tmp-missing.mp4")
        XCTAssertThrowsError(try Exporter.replaceAtomically(at: dest, with: missingTemp))
        XCTAssertEqual(try Data(contentsOf: dest), sentinel)
    }

    func testAtomicReplaceOverwritesOnSuccessAndRemovesTemp() throws {
        let dir = try makeTempDirectory()
        let dest = dir.appendingPathComponent("demo.mp4")
        let temp = dir.appendingPathComponent(".demo.mp4.tmp-123.mp4")
        try Data("OLD".utf8).write(to: dest)
        try Data("NEW-VIDEO".utf8).write(to: temp)

        try Exporter.replaceAtomically(at: dest, with: temp)
        XCTAssertEqual(try Data(contentsOf: dest), Data("NEW-VIDEO".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: temp.path))
    }

    func testExportCancelPreservesExistingMP4AndCleansTempFiles() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        let dir = try makeTempDirectory()
        let (pkg, project) = try Fixture.makePackage(in: dir)
        let out = dir.appendingPathComponent("existing.mp4")
        let sentinel = Data("ORIGINAL-GOOD-MP4".utf8)
        try sentinel.write(to: out)

        let cancel = CancellationFlag()
        cancel.cancel()
        let options = ExportOptions(
            output: out,
            codec: .h264,
            canvas: CanvasSize(width: 320, height: 180),
            fps: 30
        )

        do {
            _ = try await Exporter.export(project: project, packageURL: pkg, options: options, cancel: cancel) { _ in }
            XCTFail("Expected cancelled error")
        } catch let error as LaochenError {
            XCTAssertEqual(error.code, .exportCancelled)
        }

        XCTAssertEqual(try Data(contentsOf: out), sentinel)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains(".tmp-") }
        XCTAssertTrue(leftovers.isEmpty, "Expected no temp leftovers, got: \(leftovers)")
    }

    func testGifExportReportsProgressAndReplacesAtomically() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        let dir = try makeTempDirectory()
        let (pkg, project) = try Fixture.makePackage(in: dir)
        let out = dir.appendingPathComponent("out.gif")
        try Data("OLD-GIF".utf8).write(to: out)

        let recorder = ProgressRecorder()
        let result = try await GifExporter.export(
            project: project,
            packageURL: pkg,
            out: out,
            range: 0...0.5,
            width: 320,
            fps: 6,
            layer: .clean
        ) { p in
            recorder.record(p)
        }

        XCTAssertEqual(result.format, "gif")
        XCTAssertEqual(result.width, 320)
        XCTAssertGreaterThan(result.bytes, 0)
        XCTAssertNotEqual(try Data(contentsOf: out), Data("OLD-GIF".utf8))
        let updates = recorder.updates
        XCTAssertGreaterThanOrEqual(updates.count, 2)
        XCTAssertEqual(updates.last?.fraction ?? 0, 1.0, accuracy: 1e-9)
        XCTAssertEqual(updates.last?.framesDone, result.frames)
    }

    func testGifExportCancelPreservesExistingFileAndCleansTemp() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        let dir = try makeTempDirectory()
        let (pkg, project) = try Fixture.makePackage(in: dir)
        let out = dir.appendingPathComponent("keep.gif")
        let sentinel = Data("ORIGINAL-GIF".utf8)
        try sentinel.write(to: out)

        let cancel = CancellationFlag()
        cancel.cancel()
        do {
            _ = try await GifExporter.export(
                project: project,
                packageURL: pkg,
                out: out,
                range: 0...0.5,
                width: 320,
                fps: 6,
                layer: .clean,
                cancel: cancel
            )
            XCTFail("Expected cancelled error")
        } catch let error as LaochenError {
            XCTAssertEqual(error.code, .exportCancelled)
        }

        XCTAssertEqual(try Data(contentsOf: out), sentinel)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains(".tmp-") }
        XCTAssertTrue(leftovers.isEmpty, "Expected no temp leftovers, got: \(leftovers)")
    }

    func testResolveGifValidatesAndBuildsPlan() throws {
        let project = Project.make(name: "Demo", size: [1920, 1080], fps: 60, duration: 5)
        let out = URL(fileURLWithPath: "/tmp/demo.gif")
        let plan = try ExportPlan.resolveGif(project: project, output: out, aspect: "16:9", width: 900, fps: 12, layer: .composed)
        XCTAssertEqual(plan.items.count, 1)
        XCTAssertEqual(plan.items[0].canvas.width, 900)
        XCTAssertEqual(plan.gif?.width, 900)
        XCTAssertEqual(plan.gif?.fps, 12)
        XCTAssertEqual(plan.options(for: plan.items[0]).gif?.layer, .composed)

        XCTAssertThrowsError(try ExportPlan.resolveGif(project: project, output: out, aspect: nil, width: 100, fps: 12))
        XCTAssertThrowsError(try ExportPlan.resolveGif(project: project, output: out, aspect: nil, width: 900, fps: 60))
    }
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ExportProgress] = []
    func record(_ p: ExportProgress) { lock.lock(); items.append(p); lock.unlock() }
    var updates: [ExportProgress] { lock.lock(); defer { lock.unlock() }; return items }
}
