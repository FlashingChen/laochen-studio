import XCTest
@testable import LaochenCore

final class IdleTests: XCTestCase {
    /// Moves at the given times, so everything between them is idle.
    private func activity(_ times: [Double]) -> CursorTrack {
        track(times.map { CursorEvent.move(t: $0, nx: 0.5, ny: 0.5) })
    }

    func testDetectsLongGapsWithPadding() {
        let r = IdleDetector.ranges(track: activity([0.5, 1, 1.5, 8, 8.5, 9]), duration: 10, params: IdleParameters())
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r[0].lowerBound, 1.75, accuracy: 1e-9, "last input 1.5 + 0.25 padding")
        XCTAssertEqual(r[0].upperBound, 7.75, accuracy: 1e-9, "next input 8 - 0.25 padding")
    }

    func testGapsAtMostMinDurationAreNotIdle() {
        // 2.0 s gap exactly: not longer than min-duration.
        XCTAssertTrue(IdleDetector.ranges(track: activity([1, 3, 5, 7, 9]), duration: 10, params: IdleParameters()).isEmpty)
        var p = IdleParameters()
        p.minDuration = 1.5
        XCTAssertEqual(IdleDetector.ranges(track: activity([1, 3, 5, 7, 9]), duration: 10, params: p).count, 4)
    }

    func testStartAndEndOfTheRecordingAreUnpaddedBoundaries() {
        let r = IdleDetector.ranges(track: activity([5]), duration: 10, params: IdleParameters())
        XCTAssertEqual(r.count, 2)
        XCTAssertEqual(r[0].lowerBound, 0)
        XCTAssertEqual(r[0].upperBound, 4.75, accuracy: 1e-9)
        XCTAssertEqual(r[1].lowerBound, 5.25, accuracy: 1e-9)
        XCTAssertEqual(r[1].upperBound, 10)
    }

    func testNoInputAtAllMeansWholeRecordingIsIdle() {
        let r = IdleDetector.ranges(track: track([]), duration: 30, params: IdleParameters())
        XCTAssertEqual(r, [0...30])
    }

    func testCursorShapeChangesAreNotActivity() {
        let t = track([CursorEvent(t: 5, type: .cursor, shape: "ibeam"), .move(t: 1, nx: 0, ny: 0), .move(t: 9, nx: 0, ny: 0)])
        let r = IdleDetector.ranges(track: t, duration: 10, params: IdleParameters())
        XCTAssertEqual(r.count, 1, "the shape change at 5 s does not split the idle stretch")
    }

    func testKeysClicksAndScrollCountAsActivity() {
        let t = track([
            .key(t: 4), .click(t: 6, nx: 0.5, ny: 0.5), CursorEvent(t: 8, type: .scroll, nx: 0.5, ny: 0.5, dx: 0, dy: 3),
        ])
        var p = IdleParameters()
        p.minDuration = 1.5
        // Gaps: 0-4, 4-6, 6-8, 8-10, all longer than 1.5 s.
        XCTAssertEqual(IdleDetector.ranges(track: t, duration: 10, params: p).count, 4)
    }

    // MARK: Plans and edits

    private let sparse = track([.move(t: 1, nx: 0.5, ny: 0.5), .move(t: 1.5, nx: 0.5, ny: 0.5), .click(t: 20, nx: 0.5, ny: 0.5), .move(t: 20.5, nx: 0.5, ny: 0.5)])

    func testSpeedUpPlanAppliesAsOneUndoStep() throws {
        var session = EditSession(project: makeProject(duration: 30))
        let plan = try session.project.idlePlan(track: sparse, params: IdleParameters())
        XCTAssertEqual(plan.ranges.count, 2)
        XCTAssertEqual(plan.ranges[0].sourceStart, 1.75, accuracy: 1e-9)
        XCTAssertEqual(plan.ranges[0].sourceEnd, 19.75, accuracy: 1e-9)
        XCTAssertEqual(plan.ranges[1].sourceStart, 20.75, accuracy: 1e-9)
        XCTAssertEqual(plan.ranges[1].sourceEnd, 30, accuracy: 1e-9)

        let before = session.project.timelineDuration
        let report = try session.apply(label: "edit idle", ops: plan.ops)
        XCTAssertTrue(report.changed)
        let expected = before - plan.savedSeconds
        XCTAssertEqual(session.project.timelineDuration, expected, accuracy: 1e-6)
        XCTAssertLessThan(session.project.timelineDuration, 15)
        XCTAssertTrue(session.project.timeline.clips.contains { $0.speed == 8 })
        XCTAssertEqual(session.history.undo.count, 1, "one undo step for the whole batch")
        try session.undo()
        XCTAssertEqual(session.project.timelineDuration, before, accuracy: 1e-9)
        XCTAssertEqual(session.project.timeline.clips.count, 1)
    }

    func testCutPlanRemovesTheFootage() throws {
        var session = EditSession(project: makeProject(duration: 30))
        let plan = try session.project.idlePlan(track: sparse, params: IdleParameters(mode: .cut))
        try session.apply(ops: plan.ops)
        // Kept: 0...1.75, 19.75...20.75 and nothing after (the tail is idle too).
        XCTAssertEqual(session.project.timelineDuration, 1.75 + 1.0, accuracy: 1e-6)
        XCTAssertEqual(plan.savedSeconds, 30 - 2.75, accuracy: 1e-6)
    }

    func testRunningTwiceDoesNothingMoreInSpeedUpMode() throws {
        var session = EditSession(project: makeProject(duration: 30))
        try session.apply(ops: try session.project.idlePlan(track: sparse).ops)
        let again = try session.project.idlePlan(track: sparse)
        XCTAssertTrue(again.ranges.isEmpty)
        XCTAssertTrue(again.ops.isEmpty)
    }

    func testIgnoresFootageAlreadyCut() throws {
        var p = makeProject(duration: 30)
        try p.run(#"[{"op":"edit.delete-range","start":5,"end":15,"source":true}]"#)
        let plan = try p.idlePlan(track: sparse)
        XCTAssertEqual(plan.ranges.count, 3, "idle 1.75...5, 15...19.75 and 20.75...30")
        for r in plan.ranges { XCTAssertFalse(r.sourceStart >= 5 && r.sourceEnd <= 15) }
        var session = EditSession(project: p)
        try session.apply(ops: plan.ops)
        try session.project.validate()
    }

    func testRangeLimitsTheSearch() throws {
        let p = makeProject(duration: 30)
        let plan = try p.idlePlan(track: sparse, sourceRange: 10...25)
        XCTAssertEqual(plan.ranges.count, 2)
        XCTAssertEqual(plan.ranges[0].sourceStart, 10, accuracy: 1e-9)
        XCTAssertEqual(plan.ranges[0].sourceEnd, 19.75, accuracy: 1e-9)
        XCTAssertEqual(plan.ranges[1].sourceEnd, 25, accuracy: 1e-9)
    }

    func testListingHasTimelineTimesAndSavings() throws {
        let p = makeProject(duration: 30)
        let plan = try p.idlePlan(track: sparse, params: IdleParameters(factor: 6))
        let first = plan.ranges[0]
        XCTAssertEqual(first.timelineStart ?? -1, 1.75, accuracy: 1e-9)
        XCTAssertEqual(first.duration, 18, accuracy: 1e-9)
        XCTAssertEqual(first.resultingDuration, 3, accuracy: 1e-9)
    }

    func testParameterValidation() {
        XCTAssertThrowsCode(try makeProject().idlePlan(track: sparse, params: IdleParameters(factor: 500)), .invalidValue)
        XCTAssertThrowsCode(try makeProject().idlePlan(track: sparse, params: IdleParameters(minDuration: 0)), .invalidValue)
    }

    func testCuttingEverythingIsRejectedByValidation() throws {
        var session = EditSession(project: makeProject(duration: 30))
        let plan = try session.project.idlePlan(track: track([]), params: IdleParameters(mode: .cut))
        XCTAssertThrowsCode(try session.apply(ops: plan.ops), .emptyTimeline)
        XCTAssertEqual(session.project.timeline.clips.count, 1, "left unchanged")
    }
}
