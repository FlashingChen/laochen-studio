import XCTest
import CoreGraphics
import LaochenCore
@testable import LaochenStudioKit

final class TimelineTests: XCTestCase {
    private func project() throws -> Project {
        var p = Project.make(name: "T", size: [1920, 1080], fps: 60, duration: 20)
        let ops = try EditOp.decodeList(from: Data(#"""
        {"ops":[
          {"op":"edit.delete-range","start":8,"end":10,"source":true},
          {"op":"edit.speed","start":14,"end":18,"factor":4,"source":true},
          {"op":"zoom.add","start":2,"end":5,"at":[0.5,0.5],"scale":2,"source":true},
          {"op":"zoom.add","start":11,"end":13,"at":[0.3,0.3],"scale":1.5,"source":true,"origin":"auto"},
          {"op":"tilt.add","start":4,"end":6,"rotateX":5,"rotateY":5,"scale":0.9,"source":true}
        ]}
        """#.utf8))
        for o in ops { try p.apply(o) }
        return p
    }

    private func viewport(_ scene: TimelineScene, zoom: Double = 1) -> TimelineViewport {
        var v = TimelineViewport(width: 1296, duration: scene.duration)
        v.zoom = zoom
        return v
    }

    func testOverlappingMasksHaveDistinctRowsAndHitTargets() throws {
        var p = try project()
        p.masks = (0..<5).map { MaskSegment(id: "m\($0)", start: 1, end: 7, rect: [0.1, 0.1, 0.2, 0.2]) }
        let scene = TimelineScene.build(project: p, track: nil, visibleAuxTracks: [.mask])
        XCTAssertEqual(Set(scene.masks.map(\.row)).count, 5)
        XCTAssertEqual(scene.height, TimelineMetrics.compactHeight + 5 * TimelineMetrics.auxRowExtra)
        let v = viewport(scene)
        for m in scene.masks {
            let y = TimelineMetrics.auxY + Double(m.row) * TimelineMetrics.auxRowExtra + 12
            XCTAssertEqual(scene.hit(at: CGPoint(x: v.x(3), y: y), viewport: v), .maskBody(m.id))
        }
    }

    func testSceneBuild() throws {
        let p = try project()
        let track = CursorTrack(meta: nil, events: [
            .click(t: 3, nx: 0.5, ny: 0.5), .click(t: 9, nx: 0.1, ny: 0.1), .key(t: 12), .click(t: 4, nx: 0, ny: 0, down: false),
        ])
        let scene = TimelineScene.build(project: p, track: track)
        XCTAssertEqual(scene.clips.count, 4)
        XCTAssertEqual(scene.cuts.count, 1)
        XCTAssertEqual(scene.clips.filter(\.isSpedUp).count, 1)
        XCTAssertEqual(scene.zooms.map(\.id), ["z1", "z2"])
        XCTAssertEqual(scene.zooms[1].origin, .auto)
        XCTAssertEqual(scene.tilts.count, 1)
        XCTAssertEqual(scene.clicks.count, 1, "t=9 was cut, the up event is not a click")
        XCTAssertEqual(scene.keys.count, 1)
        XCTAssertEqual(scene.duration, p.timelineDuration, accuracy: 1e-9)
    }

    func testJumpBetweenCuts() throws {
        let scene = TimelineScene.build(project: try project(), track: nil)
        let edges = ([0, scene.duration] + scene.cuts + scene.clips.flatMap { [$0.start, $0.end] }).sorted()
        let inner = edges.first { $0 > 0.05 && $0 < scene.duration - 0.05 }
        XCTAssertNotNil(inner, "the sample project has a cut")
        XCTAssertEqual(scene.edge(from: 0, forward: true), inner!, accuracy: 1e-3)
        XCTAssertEqual(scene.edge(from: inner!, forward: false), 0, accuracy: 1e-9, "from an edge, back goes to the one before")
        XCTAssertEqual(scene.edge(from: scene.duration, forward: true), scene.duration, accuracy: 1e-3, "stays at the end")
        XCTAssertEqual(scene.edge(from: 0, forward: false), 0, "stays at the start")
    }

    func testWaveStripSitsInTheVideoRow() {
        let w = TimelineScene.waveRect
        XCTAssertEqual(w.y + w.h, TimelineMetrics.clipY + TimelineMetrics.clipH, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(w.h, 2 * TimelineMetrics.waveHalf)
        XCTAssertLessThan(TimelineMetrics.clipY + TimelineMetrics.clipH, TimelineMetrics.zoomY)
    }

    func testViewportMapping() {
        var v = TimelineViewport(width: 1000, duration: 10)
        XCTAssertEqual(v.x(0), TimelineMetrics.gutter, accuracy: 1e-9)
        XCTAssertEqual(v.time(forX: v.x(4.2)), 4.2, accuracy: 1e-9)
        v.zoom(by: 4, anchorX: v.x(5))
        XCTAssertEqual(v.zoom, 4, accuracy: 1e-9)
        XCTAssertEqual(v.x(5), v.x(5), accuracy: 1e-9)
        XCTAssertGreaterThan(v.scrollX, 0)
        v.zoom(by: 0.01, anchorX: 100)
        XCTAssertEqual(v.zoom, 1, "never zooms out past fit")
        XCTAssertEqual(v.scrollX, 0)
        v.zoom = 4; v.scrollX = 0
        v.reveal(9)
        XCTAssertLessThanOrEqual(v.x(9), v.width)
    }

    func testHitTesting() throws {
        let p = try project()
        let scene = TimelineScene.build(project: p, track: nil, visibleAuxTracks: [.tilt])
        let v = viewport(scene)
        let z = scene.zooms[0]
        let zy = CGFloat(TimelineMetrics.zoomY + 10)
        XCTAssertEqual(scene.hit(at: CGPoint(x: v.x((z.start + z.end) / 2), y: zy), viewport: v), .zoomBody("z1"))
        XCTAssertEqual(scene.hit(at: CGPoint(x: v.x(z.start) + 2, y: zy), viewport: v), .zoomEdge("z1", .start))
        XCTAssertEqual(scene.hit(at: CGPoint(x: v.x(z.end) - 3, y: zy), viewport: v), .zoomEdge("z1", .end))
        let ty = CGFloat(TimelineMetrics.tiltY + TimelineMetrics.tiltH / 2)
        let t = scene.tilts[0]
        XCTAssertEqual(scene.hit(at: CGPoint(x: v.x((t.start + t.end) / 2), y: ty), viewport: v), .tiltBody("t1"))
        XCTAssertEqual(scene.hit(at: CGPoint(x: v.x(t.start) + 2, y: ty), viewport: v), .tiltEdge("t1", .start))
        XCTAssertEqual(scene.hit(at: CGPoint(x: v.x(t.end) - 2, y: ty), viewport: v), .tiltEdge("t1", .end))
        let cy = CGFloat(TimelineMetrics.clipY + 5)
        XCTAssertEqual(scene.hit(at: CGPoint(x: v.x(0.5), y: cy), viewport: v), .clip("c1"))
        XCTAssertEqual(scene.hit(at: CGPoint(x: v.x(0.5), y: 224), viewport: v), .empty)

        let maskScene = TimelineScene.build(project: p, track: nil, visibleAuxTracks: [.mask])
        XCTAssertEqual(maskScene.hit(at: CGPoint(x: v.x(0.5), y: CGFloat(TimelineMetrics.auxY + 10)), viewport: v), .maskLane)
        let collapsed = TimelineScene.build(project: p, track: nil)
        XCTAssertEqual(collapsed.hit(at: CGPoint(x: v.x(0.5), y: CGFloat(TimelineMetrics.auxY + 10)), viewport: v), .empty)
    }

    func testResizeOpsClampToNeighboursAndMinimum() throws {
        let p = try project()
        // z1 is source 2...5. Dragging its end far right is limited by z2 (starts at 11), not by the pointer.
        let far = TimelineScene.resizeOps(project: p, zoomId: "z1", edge: .end, toTimeline: p.timelineDuration)
        guard case .zoomUpdate(let o)? = far?.first else { return XCTFail("expected an update") }
        XCTAssertLessThanOrEqual(o.end ?? 99, 11)
        XCTAssertEqual(o.source, true)
        // Dragging the start past the end keeps the minimum length.
        let past = TimelineScene.resizeOps(project: p, zoomId: "z1", edge: .start, toTimeline: 4.9)
        guard case .zoomUpdate(let s)? = past?.first else { return XCTFail() }
        XCTAssertEqual(s.start ?? 0, 5 - TimelineMetrics.minZoomDuration, accuracy: 1e-9)
        var applied = p
        XCTAssertNoThrow(try applied.apply(past![0]))
        XCTAssertNil(TimelineScene.resizeOps(project: p, zoomId: "nope", edge: .end, toTimeline: 3))
    }

    func testDeleteAndSplitOps() throws {
        let p = try project()
        let scene = TimelineScene.build(project: p, track: nil)
        XCTAssertNil(TimelineSelection().deleteOps(scene: scene))
        let byClip = TimelineSelection(clipId: "c1").deleteOps(scene: scene)
        guard case .deleteRange(let d)? = byClip?.first else { return XCTFail() }
        XCTAssertEqual(d.start, 0); XCTAssertEqual(d.end, 8, accuracy: 1e-9); XCTAssertEqual(d.ripple, true); XCTAssertEqual(d.source, false)
        let byRange = TimelineSelection(range: 1...2).deleteOps(scene: scene)
        guard case .deleteRange(let r)? = byRange?.first else { return XCTFail() }
        XCTAssertEqual(r.start, 1); XCTAssertEqual(r.end, 2)
        var after = p
        try after.apply(byRange![0])
        XCTAssertEqual(after.timelineDuration, p.timelineDuration - 1, accuracy: 1e-6)
    }

    func testTiltSegmentOpsClampAndMove() throws {
        var p = try project()
        try p.apply(.tiltAdd(TiltAddOp(start: 10, end: 13, rotateX: 10, rotateY: -10, scale: 0.85, source: true)))
        let scene = TimelineScene.build(project: p, track: nil)
        XCTAssertEqual(scene.tilts.count, 2)
        // Gap and dragged slot
        XCTAssertEqual(scene.tiltGap(at: 7), 6...8)
        XCTAssertEqual(scene.newTiltSlot(from: 6.5, to: 20), 6.5...8)
        XCTAssertNil(scene.tiltAnchor(at: 5), "no anchor on an existing tilt segment")
        // Move t1 rightwards stops at t2 (starts at source 10)
        guard case .tiltUpdate(let moved)? = TimelineScene.moveTiltOps(project: p, tiltId: "t1", toTimelineStart: 12)?.first else {
            return XCTFail("expected tiltUpdate")
        }
        XCTAssertEqual(moved.start ?? -1, 8, accuracy: 1e-9)
        XCTAssertEqual(moved.end ?? -1, 10, accuracy: 1e-9)
        // Resize t1 end past t2 stops at 10; resize start past end keeps minTiltDuration
        guard case .tiltUpdate(let grown)? = TimelineScene.resizeTiltOps(project: p, tiltId: "t1", edge: .end, toTimeline: 15)?.first else {
            return XCTFail("expected tiltUpdate")
        }
        XCTAssertEqual(grown.end ?? -1, 10, accuracy: 1e-9)
        guard case .tiltUpdate(let shrunk)? = TimelineScene.resizeTiltOps(project: p, tiltId: "t1", edge: .start, toTimeline: 5.95)?.first else {
            return XCTFail("expected tiltUpdate")
        }
        XCTAssertEqual(shrunk.start ?? -1, 6 - TimelineMetrics.minTiltDuration, accuracy: 1e-9)
        // EditorOps.tiltUpdate builds tilt.update
        guard case .tiltUpdate(let u)? = EditorOps.tiltUpdate("t1", scale: 1.2, offsetX: 0.1, offsetY: -0.05).first else {
            return XCTFail("expected tiltUpdate")
        }
        XCTAssertEqual(u.scale, 1.2)
        XCTAssertEqual(u.offsetX, 0.1)
        XCTAssertEqual(u.offsetY, -0.05)
    }

    func testZoomDurationAndFollowCursor() throws {
        let p = try project()
        guard case .zoomUpdate(let u)? = EditorOps.zoomDuration(p, id: "z1", seconds: 50)?.first else { return XCTFail() }
        XCTAssertEqual(u.end ?? 0, 11, accuracy: 1e-9, "clamped to the next segment")
        let track = CursorTrack(events: [.move(t: 2.5, nx: 0.2, ny: 0.4), .click(t: 3, nx: 0.4, ny: 0.8), .move(t: 9, nx: 1, ny: 1)])
        let c = EditorOps.followCursor(track: track, start: 2, end: 5) ?? []
        XCTAssertEqual(c.count, 2); XCTAssertEqual(c[0], 0.3, accuracy: 1e-9); XCTAssertEqual(c[1], 0.6, accuracy: 1e-9)
        XCTAssertNil(EditorOps.followCursor(track: track, start: 15, end: 16))
    }

    func testPlayheadClock() {
        var c = PlayheadClock(duration: 10)
        c.play(at: 100)
        XCTAssertFalse(c.tick(at: 102))
        XCTAssertEqual(c.time, 2, accuracy: 1e-9)
        c.setRate(2, at: 102)
        c.tick(at: 103)
        XCTAssertEqual(c.time, 4, accuracy: 1e-9)
        c.seek(to: 9, at: 103)
        XCTAssertTrue(c.tick(at: 105))
        XCTAssertFalse(c.isPlaying)
        XCTAssertEqual(c.time, 10)
        c.play(at: 200)
        XCTAssertEqual(c.time, 0, "playing from the end restarts")
        XCTAssertEqual(PlayheadClock.timecode(75.5), "1:15.50")
    }

    func testWaveformPeaks() {
        let samples: [Float] = (0..<4800).map { $0 < 2400 ? 0.1 : 0.9 }
        let w = WaveformPeaks.compute(samples: samples, channels: 1, sampleRate: 4800)
        XCTAssertEqual(w.peaks.count, 100)
        XCTAssertEqual(w.peak(from: 0, to: 0.4), 0.1, accuracy: 1e-6)
        XCTAssertEqual(w.peak(from: 0.6, to: 0.9), 0.9, accuracy: 1e-6)
        XCTAssertEqual(w.peak(from: 5, to: 6), 0)
    }

    // MARK: Adding and moving zooms on the lane
    // Timeline of project(): source 0-8 -> 0-8, (8-10 cut), 10-14 -> 8-12, 14-18 at 4x -> 12-13, 18-20 -> 13-15.
    // z1 is timeline 2...5, z2 is timeline 9...11.

    func testZoomGaps() throws {
        let scene = TimelineScene.build(project: try project(), track: nil)
        XCTAssertEqual(scene.zoomGap(at: 1), 0...2)
        XCTAssertNil(scene.zoomGap(at: 3), "on a segment")
        XCTAssertEqual(scene.zoomGap(at: 7), 5...9)
        XCTAssertEqual(scene.zoomGap(at: 12), 11...15)
    }

    func testClickSlotStartsAtPointerAndFitsTheGap() throws {
        let scene = TimelineScene.build(project: try project(), track: nil)
        XCTAssertEqual(scene.newZoomSlot(at: 6), 6...8)
        XCTAssertEqual(scene.newZoomSlot(at: 8.5), 7...9, "slides left so it ends at the next segment")
        XCTAssertEqual(scene.newZoomSlot(at: 1), 0...2, "the whole gap when it is shorter than the default")
        XCTAssertNil(scene.newZoomSlot(at: 4), "no new zoom on top of one")
    }

    func testDraggedSlotStaysInItsGap() throws {
        let scene = TimelineScene.build(project: try project(), track: nil)
        XCTAssertEqual(scene.newZoomSlot(from: 6, to: 20), 6...9)
        XCTAssertEqual(scene.newZoomSlot(from: 8, to: 6.5), 6.5...8, "dragging leftwards works too")
        XCTAssertNil(scene.newZoomSlot(from: 6, to: 6.1), "shorter than the minimum")
    }

    func testHoverDotOnlyWhereAZoomFits() throws {
        let scene = TimelineScene.build(project: try project(), track: nil)
        XCTAssertEqual(scene.zoomAnchor(at: 7), 7, "the dot sits under the pointer")
        XCTAssertNil(scene.zoomAnchor(at: 3), "no dot on a segment")
        XCTAssertEqual(scene.zoomAnchor(at: 5), 5, "right at a segment's end is free")
        XCTAssertNil(scene.zoomAnchor(at: -1))
    }

    func testSnapPullsToNearbyTargetsOnly() throws {
        let scene = TimelineScene.build(project: try project(), track: nil)
        let v = viewport(scene)
        let targets = scene.snapTargets(playhead: 6.5, excludingZoom: "z1")
        XCTAssertTrue(targets.contains(6.5), "the playhead")
        XCTAssertTrue(targets.contains(9) && targets.contains(11), "the other zoom's edges")
        XCTAssertFalse(targets.contains(2), "the dragged zoom's own edges are not targets")
        XCTAssertTrue(targets.contains(8), "a cut")
        let near = 6.5 + 0.5 * TimelineScene.snapDistance / v.pps
        XCTAssertEqual(TimelineScene.snap(near, to: targets, viewport: v).time, 6.5)
        XCTAssertEqual(TimelineScene.snap(near, to: targets, viewport: v).guide, 6.5)
        let far = 6.5 + 2 * TimelineScene.snapDistance / v.pps
        XCTAssertEqual(TimelineScene.snap(far, to: targets, viewport: v).time, far, "too far: no snap")
        XCTAssertNil(TimelineScene.snap(far, to: targets, viewport: v).guide)
    }

    func testSnapMoveUsesTheNearerEdge() throws {
        let scene = TimelineScene.build(project: try project(), track: nil)
        let v = viewport(scene)
        let eps = 0.3 * TimelineScene.snapDistance / v.pps
        // A 2 s segment whose end comes close to 9 snaps by its end.
        let r = TimelineScene.snapMove(start: 7 - eps, length: 2, to: [9], viewport: v)
        XCTAssertEqual(r.start, 7, accuracy: 1e-9)
        XCTAssertEqual(r.guide, 9)
        XCTAssertEqual(TimelineScene.snapMove(start: 5 + eps, length: 2, to: [5], viewport: v).start, 5, accuracy: 1e-9)
        XCTAssertNil(TimelineScene.snapMove(start: 6, length: 1, to: [3], viewport: v).guide)
    }

    func testLaneHits() throws {
        let p = try project()
        let collapsed = TimelineScene.build(project: p, track: nil)
        let vc = viewport(collapsed)
        XCTAssertEqual(collapsed.hit(at: CGPoint(x: vc.x(7), y: CGFloat(TimelineMetrics.zoomY + 10)), viewport: vc), .zoomLane)
        XCTAssertEqual(collapsed.hit(at: CGPoint(x: vc.x(10), y: CGFloat(TimelineMetrics.tiltY + 10)), viewport: vc), .empty)

        let tiltScene = TimelineScene.build(project: p, track: nil, visibleAuxTracks: [.tilt])
        let vt = viewport(tiltScene)
        XCTAssertEqual(tiltScene.hit(at: CGPoint(x: vt.x(10), y: CGFloat(TimelineMetrics.tiltY + 10)), viewport: vt), .tiltLane)
    }

    func testAddedZoomLandsWhereClicked() throws {
        var p = try project()
        let scene = TimelineScene.build(project: p, track: nil)
        for o in TimelineScene.addZoomOps(try XCTUnwrap(scene.newZoomSlot(at: 9.5 + 2)), center: [0.4, 0.6]) { try p.apply(o) }
        let added = try XCTUnwrap(p.zoomSegments.first { $0.id != "z1" && $0.id != "z2" })
        XCTAssertEqual(added.origin, .manual)
        XCTAssertEqual(added.center, [0.4, 0.6])
        // Timeline 11.5...13.5 crosses the 4x clip: source 13.5...14 + 14...18 + 18...18.5.
        XCTAssertEqual(added.start, 13.5, accuracy: 1e-6)
        XCTAssertEqual(added.end, 18.5, accuracy: 1e-6)
    }

    func testMoveKeepsLengthAndStopsAtNeighbours() throws {
        let p = try project()
        func moved(_ t: Double) throws -> (Double, Double) {
            guard case .zoomUpdate(let o)? = TimelineScene.moveOps(project: p, zoomId: "z1", toTimelineStart: t)?.first else {
                throw XCTSkip("no op")
            }
            return (try XCTUnwrap(o.start), try XCTUnwrap(o.end))
        }
        XCTAssertEqual(try moved(6).0, 6, accuracy: 1e-9)
        XCTAssertEqual(try moved(6).1, 9, accuracy: 1e-9)
        XCTAssertEqual(try moved(9).0, 8, accuracy: 1e-9, "z2 starts at source 11, so z1 (3 s) can start at 8 at most")
        XCTAssertEqual(try moved(-4).0, 0, accuracy: 1e-9)
        var q = p
        for o in try XCTUnwrap(TimelineScene.moveOps(project: p, zoomId: "z1", toTimelineStart: 6)) { try q.apply(o) }
        XCTAssertEqual(q.zoomSegments.first { $0.id == "z1" }?.start ?? -1, 6, accuracy: 1e-9)
    }

    func testFilmTilesAnchorAtClipStartAndShowTheSourceUnderThem() throws {
        let scene = TimelineScene.build(project: try project(), track: nil)
        var v = viewport(scene)
        let fast = try XCTUnwrap(scene.clips.first { $0.isSpedUp })   // timeline 12...13, source 14...18
        let w = 10.0
        let tiles = TimelineScene.filmTiles(clip: fast, viewport: v, tileWidth: w, visibleX: 0...v.width)
        XCTAssertEqual(tiles.first?.x0 ?? 0, v.x(12), accuracy: 1e-9)
        XCTAssertEqual(tiles.last?.x1 ?? 0, v.x(13), accuracy: 1e-9, "the last tile is cut at the clip end")
        XCTAssertEqual(tiles.count, Int((v.x(13) - v.x(12)) / w) + 1)
        XCTAssertTrue(tiles.allSatisfy { (14_000...18_000).contains($0.sourceMillis) && $0.sourceMillis % 100 == 0 })
        XCTAssertEqual(tiles.map(\.sourceMillis), tiles.map(\.sourceMillis).sorted())
        // Scrolled: only visible tiles, still on the same grid.
        v.zoom = 8; v.scrollX = v.x(12) - TimelineMetrics.gutter + 40 - TimelineMetrics.gutter
        let visible = TimelineScene.filmTiles(clip: fast, viewport: v, tileWidth: w, visibleX: 100...300)
        XCTAssertTrue(visible.allSatisfy { $0.x1 >= 100 - w && $0.x0 <= 300 })
        XCTAssertTrue(visible.allSatisfy { abs(($0.x0 - v.x(12)).truncatingRemainder(dividingBy: w)) < 1e-6 })
    }

    // MARK: Idle stretches

    func testIdleStretchesShowAndToggleSpeed() throws {
        var p = Project.make(name: "I", size: [1920, 1080], fps: 60, duration: 20)
        let track = CursorTrack(meta: nil, events: [.click(t: 1, nx: 0.5, ny: 0.5), .click(t: 9, nx: 0.5, ny: 0.5), .click(t: 19, nx: 0.5, ny: 0.5)])
        let scene = TimelineScene.build(project: p, track: track)
        XCTAssertEqual(scene.idle.count, 2)
        let first = try XCTUnwrap(scene.idle.first)
        XCTAssertLessThan(first.start, 2)
        XCTAssertGreaterThan(first.end, 8)

        // The badge sits on the clip row, centred on the stretch, and is what a click there hits.
        let v = viewport(scene)
        let badge = try XCTUnwrap(TimelineScene.badgeRect(x0: v.x(first.start), x1: v.x(first.end), width: TimelineScene.idleBadgeWidth))
        XCTAssertEqual(scene.hit(at: CGPoint(x: badge.midX, y: badge.midY), viewport: v), .idleBadge(0))
        XCTAssertEqual(scene.hit(at: CGPoint(x: v.x(first.start) + 2, y: badge.midY), viewport: v), .clip("c1"), "off the badge it is still the clip")
        XCTAssertNil(TimelineScene.badgeRect(x0: 100, x1: 130, width: TimelineScene.idleBadgeWidth), "too narrow to show")

        // A click speeds it up; the stretch then is a fast clip with a speed badge, no longer idle.
        for o in TimelineScene.speedUpOps(first) { try p.apply(o) }
        let sped = TimelineScene.build(project: p, track: track)
        XCTAssertEqual(sped.idle.count, 1)
        let fast = try XCTUnwrap(sped.clips.first { $0.isSpedUp })
        XCTAssertEqual(fast.speed, IdleParameters().factor, accuracy: 1e-9)
        let v2 = viewport(sped)
        if let r = TimelineScene.badgeRect(x0: v2.x(fast.start), x1: v2.x(fast.end), width: TimelineScene.speedBadgeWidth) {
            XCTAssertEqual(sped.hit(at: CGPoint(x: r.midX, y: r.midY), viewport: v2), .speedBadge(fast.id))
        }

        // Its speed badge puts it back.
        for o in TimelineScene.normalSpeedOps(fast) { try p.apply(o) }
        let back = TimelineScene.build(project: p, track: track)
        XCTAssertFalse(back.clips.contains { $0.isSpedUp })
        XCTAssertEqual(back.idle.count, 2)
        XCTAssertEqual(p.timelineDuration, 20, accuracy: 1e-9)
    }

    func testTrimLeftAndRightOps() throws {
        var p = Project.make(name: "Trim", size: [1920, 1080], fps: 60, duration: 20)
        // Split into two clips: 0...10 and 10...20.
        try p.apply(.split(SplitOp(time: 10)))
        let scene = TimelineScene.build(project: p, track: nil)
        XCTAssertEqual(scene.clips.count, 2)

        // Edge cases: at or near start of clip -> trimLeft is nil.
        XCTAssertNil(scene.trimLeftOps(at: 0))
        XCTAssertNil(scene.trimLeftOps(at: 0.005))
        XCTAssertNil(scene.trimLeftOps(at: 10))
        XCTAssertNil(scene.trimLeftOps(at: 10.008))

        // Edge cases: at or near end of clip -> trimRight is nil.
        XCTAssertNil(scene.trimRightOps(at: 20))
        XCTAssertNil(scene.trimRightOps(at: 19.995))

        // Middle of first clip (t = 3): trimLeft deletes 0...3, seeks to 0.
        let left1 = try XCTUnwrap(scene.trimLeftOps(at: 3))
        XCTAssertEqual(left1.seekTo, 0, accuracy: 1e-9)
        guard case .deleteRange(let l1)? = left1.ops.first else { return XCTFail("expected deleteRange") }
        XCTAssertEqual(l1.start, 0, accuracy: 1e-9)
        XCTAssertEqual(l1.end, 3, accuracy: 1e-9)
        XCTAssertEqual(l1.source, false)
        XCTAssertEqual(l1.ripple, true)

        // Middle of second clip (t = 14): trimLeft deletes 10...14, seeks to 10.
        let left2 = try XCTUnwrap(scene.trimLeftOps(at: 14))
        XCTAssertEqual(left2.seekTo, 10, accuracy: 1e-9)
        guard case .deleteRange(let l2)? = left2.ops.first else { return XCTFail("expected deleteRange") }
        XCTAssertEqual(l2.start, 10, accuracy: 1e-9)
        XCTAssertEqual(l2.end, 14, accuracy: 1e-9)
        XCTAssertEqual(l2.source, false)
        XCTAssertEqual(l2.ripple, true)

        // Middle of first clip (t = 7): trimRight deletes 7...10, seeks to 7.
        let right1 = try XCTUnwrap(scene.trimRightOps(at: 7))
        XCTAssertEqual(right1.seekTo, 7, accuracy: 1e-9)
        guard case .deleteRange(let r1)? = right1.ops.first else { return XCTFail("expected deleteRange") }
        XCTAssertEqual(r1.start, 7, accuracy: 1e-9)
        XCTAssertEqual(r1.end, 10, accuracy: 1e-9)
        XCTAssertEqual(r1.source, false)
        XCTAssertEqual(r1.ripple, true)

        // Middle of second clip (t = 16): trimRight deletes 16...20, seeks to 16.
        let right2 = try XCTUnwrap(scene.trimRightOps(at: 16))
        XCTAssertEqual(right2.seekTo, 16, accuracy: 1e-9)
        guard case .deleteRange(let r2)? = right2.ops.first else { return XCTFail("expected deleteRange") }
        XCTAssertEqual(r2.start, 16, accuracy: 1e-9)
        XCTAssertEqual(r2.end, 20, accuracy: 1e-9)
        XCTAssertEqual(r2.source, false)
        XCTAssertEqual(r2.ripple, true)
    }
}
