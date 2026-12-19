import Foundation
import LaochenCore
@testable import LaochenStudioKit
import XCTest

/// Timing probe for a timeline drag on a real package (copied first). Skipped unless `LAOCHEN_PERF_PKG` is set.
@MainActor
final class EditorPerfProbeTests: XCTestCase {
    private func ms(_ n: Int, _ body: () throws -> Void) rethrows -> Double {
        let t0 = CFAbsoluteTimeGetCurrent()
        for _ in 0..<n { try body() }
        return (CFAbsoluteTimeGetCurrent() - t0) * 1000 / Double(n)
    }

    func testDragProbe() throws {
        guard let path = ProcessInfo.processInfo.environment["LAOCHEN_PERF_PKG"] else { throw XCTSkip("LAOCHEN_PERF_PKG not set") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let copy = dir.appendingPathComponent("p.laochen")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: copy)
        let (pkg, project) = try ProjectPackage.open(at: copy)
        let track = try? pkg.loadCursorTrack(for: project)
        print("DRAG scene.build \(String(format: "%.2f", ms(20) { _ = TimelineScene.build(project: project, track: track) })) ms")
        print("DRAG idlePlan \(String(format: "%.2f", ms(20) { _ = try? project.idlePlan(track: track!, params: IdleParameters()) })) ms")
        print("DRAG listCheckpoints \(String(format: "%.2f", ms(20) { _ = try? pkg.listCheckpoints() })) ms")
        let host = AppModel(recentsURL: dir.appendingPathComponent("recents.json"))
        let session = try host.open(path: copy.path)
        let z = try XCTUnwrap(session.project.zoomSegments.first)
        var k = 0
        print("DRAG previewDraft \(String(format: "%.2f", try ms(20) { k += 1; try session.previewDraft(ops: [.zoomUpdate(ZoomUpdateOp(id: z.id, end: z.end + Double(k % 5) * 0.01, source: true))]) })) ms")
        let editor = EditorModel(session: session, host: host)
        // A drag tick as the editor sees it: draft, then the observation hop and projectChanged.
        let tick = try ms(20) {
            k += 1
            editor.timelineResizeChanged(id: z.id, edge: .end, to: z.end - 0.2 + Double(k % 7) * 0.02)
            RunLoop.main.run(until: Date().addingTimeInterval(0.001))
        }
        print("DRAG editor tick (incl. 1 ms runloop) \(String(format: "%.2f", tick)) ms")
        editor.shutdown()
    }
}
