import CoreGraphics
import XCTest
import LaochenCore
@testable import LaochenStudioKit

@MainActor
final class ClipTrimTests: XCTestCase {
    private func cutProject(duration: Double = 20) throws -> Project {
        var p = Project.make(name: "Trim", size: [1920, 1080], fps: 60, duration: duration)
        try p.apply(.deleteRange(DeleteRangeOp(start: 8, end: 12, source: true, ripple: true)))
        return p
    }

    private func apply(_ ops: [EditOp], to p: inout Project) throws {
        for op in ops { try p.apply(op) }
    }

    private func onlyTrim(_ ops: [EditOp]?) -> TrimOp? {
        guard ops?.count == 1, case .trim(let op)? = ops?.first else { return nil }
        return op
    }

    func testClipEdgeHitTargetsAndNarrowProtection() throws {
        let p = try cutProject()
        let scene = TimelineScene.build(project: p, track: nil)
        let v = TimelineViewport(width: 1296, duration: scene.duration)
        let y = TimelineMetrics.clipY + TimelineMetrics.clipH / 2
        XCTAssertEqual(scene.clips.count, 2)
        let c0 = scene.clips[0], c1 = scene.clips[1]
        XCTAssertEqual(scene.hit(at: CGPoint(x: v.x(c0.start) + 3, y: y), viewport: v), .clipEdge(id: c0.id, edge: .start))
        XCTAssertEqual(scene.hit(at: CGPoint(x: v.x(c0.end) - 3, y: y), viewport: v), .clipEdge(id: c0.id, edge: .end))
        XCTAssertEqual(scene.hit(at: CGPoint(x: v.x(c1.start) + 3, y: y), viewport: v), .clipEdge(id: c1.id, edge: .start))
        // Shared cut: interior-side pixels select each side's own handle, while the body stays clickable.
        XCTAssertEqual(scene.hit(at: CGPoint(x: v.x(c0.end) - 1, y: y), viewport: v), .clipEdge(id: c0.id, edge: .end))
        XCTAssertEqual(scene.hit(at: CGPoint(x: v.x(c1.start) + 1, y: y), viewport: v), .clipEdge(id: c1.id, edge: .start))
        XCTAssertEqual(scene.hit(at: CGPoint(x: v.x(4), y: y), viewport: v), .clip(c0.id))

        var narrow = p
        narrow.timeline.clips = [Clip(id: "tiny", sourceStart: 0, sourceEnd: 1), Clip(id: "rest", sourceStart: 1, sourceEnd: 20)]
        let tinyScene = TimelineScene.build(project: narrow, track: nil)
        let tinyV = TimelineViewport(width: 200, duration: tinyScene.duration)
        let tinyW = tinyV.x(1) - tinyV.x(0)
        XCTAssertEqual(tinyScene.hit(at: CGPoint(x: tinyV.x(0) + tinyW * 0.125, y: y), viewport: tinyV), .clipEdge(id: "tiny", edge: .start))
        XCTAssertEqual(tinyScene.hit(at: CGPoint(x: tinyV.x(0) + tinyW / 2, y: y), viewport: tinyV), .clip("tiny"))

        // Badges keep priority even if a clip is short.
        var sped = p
        sped.timeline.clips = [Clip(id: "fast", sourceStart: 0, sourceEnd: 8, speed: 2)]
        let fastScene = TimelineScene.build(project: sped, track: nil)
        let fastV = TimelineViewport(width: 1296, duration: fastScene.duration)
        let badge = TimelineScene.badgeRect(x0: fastV.x(0), x1: fastV.x(4), width: TimelineScene.speedBadgeWidth)!
        XCTAssertEqual(fastScene.hit(at: CGPoint(x: badge.midX, y: badge.midY), viewport: fastV), .speedBadge("fast"))
    }

    func testLosslessExtensionShrinkAndNeighbourClamps() throws {
        let p = try cutProject()
        let first = p.timeline.clips[0], second = p.timeline.clips[1]

        // Pull deleted source 8...12 back out from the left clip's right edge.
        let recoverLeft = onlyTrim(TimelineScene.clipResizeOps(project: p, clipId: first.id, edge: .end, deltaTimeline: 2))
        XCTAssertEqual(recoverLeft?.end ?? 0, 10, accuracy: 1e-9)
        var extended = p
        try apply([.trim(recoverLeft!)], to: &extended)
        XCTAssertEqual(extended.timeline.clips[0].sourceEnd, 10, accuracy: 1e-9)
        XCTAssertEqual(extended.timeline.clips[1].sourceStart, 12, accuracy: 1e-9)

        // Recover from the right clip's left edge, clamped at the previous clip's source end (8), never replaying it.
        let recoverRight = onlyTrim(TimelineScene.clipResizeOps(project: p, clipId: second.id, edge: .start, deltaTimeline: -10))
        XCTAssertEqual(recoverRight?.start ?? 0, 8, accuracy: 1e-9)
        let clampRight = onlyTrim(TimelineScene.clipResizeOps(project: p, clipId: first.id, edge: .end, deltaTimeline: 100))
        XCTAssertEqual(clampRight?.end ?? 0, 12, accuracy: 1e-9)

        // Source 0 and sourceDuration outer limits, plus minimum duration when shortening inward.
        let startZero = onlyTrim(TimelineScene.clipResizeOps(project: p, clipId: first.id, edge: .start, deltaTimeline: -100))
        XCTAssertEqual(startZero?.start ?? -1, 0, accuracy: 1e-9)
        let endMax = onlyTrim(TimelineScene.clipResizeOps(project: p, clipId: second.id, edge: .end, deltaTimeline: 100))
        XCTAssertEqual(endMax?.end ?? 0, 20, accuracy: 1e-9)
        let minStart = onlyTrim(TimelineScene.clipResizeOps(project: p, clipId: first.id, edge: .start, deltaTimeline: 100))
        XCTAssertEqual(minStart?.start ?? 0, first.sourceEnd - TimelineMetrics.minClipTrimDuration, accuracy: 1e-9)
        let minEnd = onlyTrim(TimelineScene.clipResizeOps(project: p, clipId: first.id, edge: .end, deltaTimeline: -100))
        XCTAssertEqual(minEnd?.end ?? 0, first.sourceStart + TimelineMetrics.minClipTrimDuration, accuracy: 1e-9)

        // Ordinary inward shortening also works.
        let shortenLeft = onlyTrim(TimelineScene.clipResizeOps(project: p, clipId: second.id, edge: .start, deltaTimeline: 1.5))
        XCTAssertEqual(shortenLeft?.start ?? 0, second.sourceStart + 1.5, accuracy: 1e-9)
    }

    func testSpeedConversionUsesSourceDelta() throws {
        var p = Project.make(name: "Speed", size: [1920, 1080], fps: 60, duration: 30)
        p.timeline.clips = [Clip(id: "twoX", sourceStart: 2, sourceEnd: 8, speed: 2)]
        let twoRight = onlyTrim(TimelineScene.clipResizeOps(project: p, clipId: "twoX", edge: .end, deltaTimeline: 1.5))
        XCTAssertEqual(twoRight?.end ?? 0, 11, accuracy: 1e-9)
        let twoLeft = onlyTrim(TimelineScene.clipResizeOps(project: p, clipId: "twoX", edge: .start, deltaTimeline: 1))
        XCTAssertEqual(twoLeft?.start ?? 0, 4, accuracy: 1e-9)

        p.timeline.clips = [Clip(id: "halfX", sourceStart: 2, sourceEnd: 8, speed: 0.5)]
        let halfRight = onlyTrim(TimelineScene.clipResizeOps(project: p, clipId: "halfX", edge: .end, deltaTimeline: 2))
        XCTAssertEqual(halfRight?.end ?? 0, 9, accuracy: 1e-9)
        let halfLeft = onlyTrim(TimelineScene.clipResizeOps(project: p, clipId: "halfX", edge: .start, deltaTimeline: 2))
        XCTAssertEqual(halfLeft?.start ?? 0, 3, accuracy: 1e-9)
    }

    func testRecoveredRangeReprojectsHiddenEffect() throws {
        var p = try cutProject()
        try p.apply(.zoomAdd(ZoomAddOp(start: 9, end: 10.5, at: [0.5, 0.5], scale: 2, source: true)))
        let before = TimelineScene.build(project: p, track: nil)
        XCTAssertTrue(before.zooms.isEmpty, "a zoom entirely inside the cut is not on the timeline yet")

        let ops = TimelineScene.clipResizeOps(project: p, clipId: p.timeline.clips[0].id, edge: .end, deltaTimeline: 4)
        try apply(ops!, to: &p)
        let after = TimelineScene.build(project: p, track: nil)
        XCTAssertEqual(after.zooms.count, 1)
        XCTAssertEqual(after.zooms[0].start, 9, accuracy: 1e-9)
        XCTAssertEqual(p.timeMap.spans(forSource: 9, 10.5).count, 1)
    }

    func testEditorModelDraftPreviewCommitAndSingleUndo() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("laochen-clip-trim-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let initial = try cutProject()
        let pkg = try ProjectPackage.create(at: dir.appendingPathComponent("Trim.laochen"), project: initial)
        let (openedPkg, loaded) = try ProjectPackage.open(at: pkg.url)
        let session = ProjectSession(package: openedPkg, project: loaded)
        let model = EditorModel(session: session, host: AppModel())
        let id = initial.timeline.clips[0].id

        model.clipResizeChanged(id: id, edge: .end, deltaTimeline: 1)
        model.clipResizeChanged(id: id, edge: .end, deltaTimeline: 3)
        XCTAssertEqual(session.displayProject.timeline.clips[0].sourceEnd, 11, accuracy: 1e-9)
        XCTAssertEqual(session.project.timeline.clips[0].sourceEnd, 8, accuracy: 1e-9)
        XCTAssertFalse(session.edit.canUndo)

        model.clipResizeEnded(id: id, edge: .end, deltaTimeline: 3)
        XCTAssertEqual(session.project.timeline.clips[0].sourceEnd, 11, accuracy: 1e-9)
        XCTAssertEqual(session.edit.history.undo.count, 1)
        XCTAssertEqual(model.playback.time, 11 - 0.001, accuracy: 0.01, "stage stays on the recovered right edge")

        model.undo()
        XCTAssertEqual(session.project.timeline.clips[0].sourceEnd, 8, accuracy: 1e-9)
        XCTAssertFalse(session.edit.canUndo)
    }
}
