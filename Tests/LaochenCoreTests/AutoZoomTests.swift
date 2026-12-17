import XCTest
@testable import LaochenCore

/// Builds synthetic cursor tracks. Positions are normalized.
func track(_ events: [CursorEvent]) -> CursorTrack { CursorTrack(events: events.sorted { $0.t < $1.t }) }

func clicks(_ times: [Double], at p: (Double, Double)) -> [CursorEvent] {
    times.map { .click(t: $0, nx: p.0, ny: p.1) }
}

/// `count` key presses, `gap` seconds apart, starting at `start`.
func typing(start: Double, count: Int, gap: Double = 0.15, mods: [String] = []) -> [CursorEvent] {
    (0..<count).map { .key(t: start + Double($0) * gap, mods: mods) }
}

final class AutoZoomTests: XCTestCase {
    func testSingleClickMakesOneSegmentWithDefaults() {
        let drafts = AutoZoom.drafts(track: track(clicks([5.0], at: (0.5, 0.5))), duration: 60)
        XCTAssertEqual(drafts.count, 1)
        let d = drafts[0]
        XCTAssertEqual(d.start, 4.6, accuracy: 1e-9, "pre-roll 0.4 s")
        XCTAssertEqual(d.end - d.start, 1.2, accuracy: 1e-9, "0.4 s pre-roll + 0.8 s post-roll is exactly the 1.2 s minimum")
        XCTAssertEqual(d.scale, 2.0)
        XCTAssertEqual(d.center, [0.5, 0.5])
    }

    func testClickWithPostRollLongerThanMinimum() {
        var p = AutoZoomParameters()
        p.postRoll = 2.0
        let d = AutoZoom.drafts(track: track(clicks([5.0], at: (0.5, 0.5))), duration: 60, params: p)[0]
        XCTAssertEqual(d.end, 7.0, accuracy: 1e-9)
    }

    func testClicksCloseInTimeAndSpaceMerge() {
        let events = clicks([5.0], at: (0.40, 0.40)) + clicks([6.0], at: (0.50, 0.46)) + clicks([7.2], at: (0.45, 0.42))
        let drafts = AutoZoom.drafts(track: track(events), duration: 60)
        XCTAssertEqual(drafts.count, 1)
        XCTAssertEqual(drafts[0].start, 4.6, accuracy: 1e-9)
        XCTAssertEqual(drafts[0].end, 8.0, accuracy: 1e-9, "last click 7.2 + post-roll 0.8")
        XCTAssertEqual(drafts[0].center[0], 0.45, accuracy: 1e-6, "centroid of the three clicks")
        XCTAssertEqual(drafts[0].center[1], 0.4266667, accuracy: 1e-5)
    }

    func testTimeGapAtLeastMergeGapSplits() {
        let events = clicks([5.0], at: (0.4, 0.4)) + clicks([10.0], at: (0.45, 0.4))
        XCTAssertEqual(AutoZoom.drafts(track: track(events), duration: 60).count, 2)
    }

    func testFarApartClicksStaySeparateEvenWhenClose() {
        // The first cluster (5.0, 5.5) runs to 6.3; the click at 6.6 is far away and would start at 6.2.
        let events = clicks([5.0, 5.5], at: (0.1, 0.1)) + clicks([6.6], at: (0.9, 0.9))
        let drafts = AutoZoom.drafts(track: track(events), duration: 60)
        XCTAssertEqual(drafts.count, 2)
        XCTAssertEqual(drafts[0].end, 6.2, accuracy: 1e-9, "the earlier segment is shortened to where the next starts")
        XCTAssertLessThanOrEqual(drafts[0].end, drafts[1].start + 1e-9, "no overlap")
        XCTAssertGreaterThanOrEqual(drafts[0].end - drafts[0].start, 1.2 - 1e-6)
        XCTAssertGreaterThanOrEqual(drafts[1].end - drafts[1].start, 1.2 - 1e-6)
    }

    func testOverlappingNeighboursThatCannotBothKeepMinimumDropTheLater() {
        // Far apart and only 0.3 s apart: the first cannot shrink below 1.2 s, the second would be too short.
        let events = clicks([5.0], at: (0.1, 0.1)) + clicks([5.3], at: (0.9, 0.9))
        let drafts = AutoZoom.drafts(track: track(events), duration: 60)
        XCTAssertEqual(drafts.count, 1)
    }

    func testTypingBurstZoomsAtThePointerPosition() {
        let events = [CursorEvent.move(t: 1, nx: 0.3, ny: 0.7)] + typing(start: 4.0, count: 8)
        let drafts = AutoZoom.drafts(track: track(events), duration: 60)
        XCTAssertEqual(drafts.count, 1)
        XCTAssertEqual(drafts[0].start, 3.6, accuracy: 1e-9)
        XCTAssertEqual(drafts[0].end, 4.0 + 7 * 0.15 + 0.8, accuracy: 1e-9)
        XCTAssertEqual(drafts[0].center[0], 0.3, accuracy: 1e-9)
        XCTAssertEqual(drafts[0].center[1], 0.7, accuracy: 1e-9)
    }

    func testShortcutsAndShortBurstsDoNotZoom() {
        let shortcuts = typing(start: 2, count: 6, mods: ["cmd"])
        XCTAssertTrue(AutoZoom.drafts(track: track(shortcuts), duration: 60).isEmpty)
        XCTAssertTrue(AutoZoom.drafts(track: track(typing(start: 2, count: 2)), duration: 60).isEmpty, "needs 3 keys")
        // Typing pauses split bursts: 2 + 2 keys never reach 3.
        let split = typing(start: 2, count: 2) + typing(start: 5, count: 2)
        XCTAssertTrue(AutoZoom.drafts(track: track(split), duration: 60).isEmpty)
    }

    func testCenterIsClampedSoTheZoomedRectStaysInFrame() {
        let corner = AutoZoom.drafts(track: track(clicks([5], at: (0.02, 0.98))), duration: 60)[0]
        XCTAssertEqual(corner.center[0], 0.25, accuracy: 1e-9, "half of 1/scale")
        XCTAssertEqual(corner.center[1], 0.75, accuracy: 1e-9)
        for d in [corner] {
            let half = 0.5 / d.scale
            XCTAssertGreaterThanOrEqual(d.center[0] - half, -1e-9)
            XCTAssertLessThanOrEqual(d.center[1] + half, 1 + 1e-9)
        }
    }

    func testScaleShrinksToFitSpreadActivityAndSkipsWhenItCannot() {
        // Two clicks 0.3 apart horizontally: bounding box 0.3 -> scale min(2, 0.85/0.3 = 2.83) = 2.
        // 0.45 apart (within cluster distance of the centroid) -> 0.85/0.45 = 1.88 -> shrinks below 2.
        var p = AutoZoomParameters()
        p.maxClusterDistance = 0.5
        let wide = clicks([5], at: (0.2, 0.5)) + clicks([5.5], at: (0.65, 0.5))
        let d = AutoZoom.drafts(track: track(wide), duration: 60, params: p)
        XCTAssertEqual(d.count, 1)
        XCTAssertEqual(d[0].scale, 1.88, accuracy: 1e-9)
        // 0.7 apart -> fit scale 1.21 < minScale 1.4 -> no zoom.
        p.maxClusterDistance = 1
        let tooWide = clicks([5], at: (0.1, 0.5)) + clicks([5.5], at: (0.8, 0.5))
        XCTAssertTrue(AutoZoom.drafts(track: track(tooWide), duration: 60, params: p).isEmpty)
    }

    func testEventsOutsideTheCapturedAreaAreIgnored() {
        let outside = clicks([3], at: (1.5, 0.5)) + clicks([4], at: (-0.4, 0.5))
        XCTAssertTrue(AutoZoom.drafts(track: track(outside), duration: 60).isEmpty)
        XCTAssertEqual(AutoZoom.drafts(track: track(clicks([3], at: (1.02, 0.5))), duration: 60)[0].center[0], 0.75, accuracy: 1e-9,
                       "a click just outside the edge still counts, clamped to the frame")
    }

    func testClickReleasesAreNotActivity() {
        let up = [CursorEvent.click(t: 3, nx: 0.5, ny: 0.5, down: false)]
        XCTAssertTrue(AutoZoom.drafts(track: track(up), duration: 60).isEmpty)
    }

    func testSegmentsStayInsideTheRecording() {
        let events = clicks([0.1], at: (0.5, 0.5)) + clicks([59.9], at: (0.5, 0.5))
        let drafts = AutoZoom.drafts(track: track(events), duration: 60)
        XCTAssertEqual(drafts.count, 2)
        XCTAssertEqual(drafts[0].start, 0)
        XCTAssertEqual(drafts[1].end, 60)
        XCTAssertGreaterThanOrEqual(drafts[1].end - drafts[1].start, 1.2 - 1e-6, "start moves back to keep the minimum length")
        XCTAssertTrue(AutoZoom.drafts(track: track(clicks([0.5], at: (0.5, 0.5))), duration: 0.8).isEmpty, "recording shorter than the minimum")
    }

    func testIsDeterministicAndEmptyTrackGivesNothing() {
        let events = clicks([2, 2.5, 9], at: (0.3, 0.3)) + typing(start: 15, count: 6)
        XCTAssertEqual(AutoZoom.drafts(track: track(events), duration: 60), AutoZoom.drafts(track: track(events), duration: 60))
        XCTAssertTrue(AutoZoom.drafts(track: track([]), duration: 60).isEmpty)
    }

    func testParametersValidateAndDecodeWithDefaults() throws {
        var p = AutoZoomParameters()
        p.scale = 20
        XCTAssertThrowsCode(try p.validate(), .invalidValue)
        let decoded = try JSONDecoder().decode(AutoZoomParameters.self, from: Data(#"{"scale": 1.8}"#.utf8))
        XCTAssertEqual(decoded.scale, 1.8)
        XCTAssertEqual(decoded.preRoll, 0.4)
        XCTAssertEqual(decoded.mergeGap, 1.5)
    }

    // MARK: Plan against a project

    private func project() -> Project { makeProject(duration: 60) }

    func testPlanAddsAutoZoomsThatValidate() throws {
        var session = EditSession(project: project())
        let t = track(clicks([5], at: (0.3, 0.3)) + clicks([20], at: (0.7, 0.6)))
        let plan = try session.project.autoZoomPlan(track: t)
        XCTAssertEqual(plan.added.count, 2)
        XCTAssertTrue(plan.removed.isEmpty)
        try session.apply(label: "auto", ops: plan.ops)
        XCTAssertEqual(session.project.zoomSegments.count, 2)
        XCTAssertTrue(session.project.zoomSegments.allSatisfy { $0.origin == .auto })
        try session.project.validate()
        // One undo step takes them all away.
        try session.undo()
        XCTAssertTrue(session.project.zoomSegments.isEmpty)
    }

    func testRegenerateReplacesOnlyAutoAndKeepsManual() throws {
        var session = EditSession(project: project())
        try session.apply(ops: ops(#"[{"op":"zoom.add","start":4,"end":9,"at":[0.5,0.5],"scale":3,"source":true}]"#))
        let manual = session.project.zoomSegments[0]
        XCTAssertEqual(manual.origin, .manual)
        // An old auto zoom far away that the new track no longer supports.
        try session.apply(ops: ops(#"[{"op":"zoom.add","start":40,"end":43,"at":[0.2,0.2],"scale":2,"source":true,"origin":"auto"}]"#))

        let t = track(clicks([5], at: (0.3, 0.3)) + clicks([20], at: (0.7, 0.6)))
        let plan = try session.project.autoZoomPlan(track: t)
        XCTAssertEqual(plan.removed.count, 1, "only the old auto segment is replaced")
        // The click at 5 s sits inside the manual zoom (4...9): its draft is trimmed away or kept outside it.
        try session.apply(ops: plan.ops)
        XCTAssertTrue(session.project.zoomSegments.contains(manual), "manual segment untouched")
        let autos = session.project.zoomSegments.filter { $0.origin == .auto }
        XCTAssertEqual(autos.count, 1, "the draft around 5 s is blocked by the manual segment; the one at 20 s remains")
        XCTAssertEqual(autos[0].start, 19.6, accuracy: 1e-9)
        try session.project.validate()
    }

    func testRegenerateWithRangeLeavesOtherAutoSegmentsAlone() throws {
        var session = EditSession(project: project())
        let t = track(clicks([5], at: (0.3, 0.3)) + clicks([20], at: (0.7, 0.6)) + clicks([40], at: (0.5, 0.5)))
        try session.apply(ops: try session.project.autoZoomPlan(track: t).ops)
        XCTAssertEqual(session.project.zoomSegments.count, 3)
        let before = session.project.zoomSegments
        let ids = Dictionary(uniqueKeysWithValues: before.map { ($0.start.rounded(), $0.id) })

        let plan = try session.project.autoZoomPlan(track: t, sourceRange: 15...30)
        XCTAssertEqual(plan.removed, [ids[20]!], "only the segment intersecting the range")
        XCTAssertEqual(plan.added.count, 1)
        try session.apply(ops: plan.ops)
        XCTAssertEqual(session.project.zoomSegments.count, 3)
        XCTAssertTrue(session.project.zoomSegments.contains { $0.id == ids[5]! })
        XCTAssertTrue(session.project.zoomSegments.contains { $0.id == ids[40]! })
    }

    func testRegenerateIsStableWhenRunTwice() throws {
        var session = EditSession(project: project())
        let t = track(clicks([5, 5.5], at: (0.3, 0.3)) + typing(start: 30, count: 5))
        try session.apply(ops: try session.project.autoZoomPlan(track: t).ops)
        let first = session.project.zoomSegments.map { ($0.start, $0.end, $0.center, $0.scale) }
        try session.apply(ops: try session.project.autoZoomPlan(track: t).ops)
        let second = session.project.zoomSegments.map { ($0.start, $0.end, $0.center, $0.scale) }
        XCTAssertEqual(first.count, second.count)
        for (a, b) in zip(first, second) {
            XCTAssertEqual(a.0, b.0); XCTAssertEqual(a.1, b.1); XCTAssertEqual(a.2, b.2); XCTAssertEqual(a.3, b.3)
        }
    }

    func testManualSegmentsInTheMiddleSplitADraft() throws {
        var session = EditSession(project: project())
        try session.apply(ops: ops(#"[{"op":"zoom.add","start":10,"end":11,"at":[0.5,0.5],"scale":2,"source":true}]"#))
        // One long activity from 5 s to 16 s (clicks 1.2 s apart merge into one draft 4.6...16.8).
        let t = track(clicks(stride(from: 5.0, through: 16.0, by: 1.2).map { $0 }, at: (0.5, 0.5)))
        let plan = try session.project.autoZoomPlan(track: t)
        XCTAssertEqual(plan.added.count, 2, "the draft is split around the manual segment")
        try session.apply(ops: plan.ops)
        try session.project.validate()
        XCTAssertEqual(session.project.zoomSegments.count, 3)
    }

    func testSourceRangeConversion() throws {
        var p = project()
        try p.run(#"[{"op":"edit.delete-range","start":10,"end":20}]"#)
        // Timeline 10...15 is source 20...25.
        let r = try p.sourceRange(start: 10, end: 15, source: false)
        XCTAssertEqual(r.lowerBound, 20, accuracy: 1e-9)
        XCTAssertEqual(r.upperBound, 25, accuracy: 1e-9)
        XCTAssertEqual(try p.sourceRange(start: 1, end: 2, source: true), 1...2)
        XCTAssertThrowsCode(try p.sourceRange(start: 5, end: 5, source: false), .invalidRange)
        XCTAssertThrowsCode(try p.sourceRange(start: 500, end: 600, source: false), .outOfRange)
    }
}
