import XCTest
@testable import LaochenCore

final class SessionTests: XCTestCase {
    private func session(duration: Double = 100) -> EditSession { EditSession(project: makeProject(duration: duration)) }

    func testUndoRedo() throws {
        var s = session()
        let original = s.project
        try s.apply(ops: ops(#"[{"op":"edit.delete-range","start":10,"end":20}]"#))
        let edited = s.project
        XCTAssertNotEqual(original, edited)
        XCTAssertTrue(s.canUndo)
        XCTAssertFalse(s.canRedo)

        XCTAssertEqual(try s.undo(), ["edit.delete-range"])
        XCTAssertEqual(s.project, original)
        XCTAssertTrue(s.canRedo)

        XCTAssertEqual(try s.redo(), ["edit.delete-range"])
        XCTAssertEqual(s.project, edited)

        XCTAssertThrowsCode(try s.redo(), .nothingToRedo)
        try s.undo()
        XCTAssertThrowsCode(try s.undo(), .nothingToUndo)
    }

    func testNewEditClearsRedo() throws {
        var s = session()
        try s.apply(ops: ops(#"[{"op":"edit.split","time":10}]"#))
        try s.undo()
        XCTAssertTrue(s.canRedo)
        try s.apply(ops: ops(#"[{"op":"edit.split","time":20}]"#))
        XCTAssertFalse(s.canRedo)
    }

    func testMultiStepUndoAndHistory() throws {
        var s = session()
        let t0 = Date(timeIntervalSince1970: 1000)
        try s.apply(label: "one", ops: ops(#"[{"op":"edit.split","time":10}]"#), now: t0)
        try s.apply(label: "two", ops: ops(#"[{"op":"edit.split","time":20}]"#), now: t0)
        try s.apply(label: "three", ops: ops(#"[{"op":"edit.split","time":30}]"#), now: t0)
        XCTAssertEqual(s.history.undo.map(\.label), ["three", "two", "one"])
        XCTAssertEqual(try s.undo(steps: 2), ["three", "two"])
        XCTAssertEqual(s.project.timeline.clips.count, 2)
        XCTAssertEqual(s.history.redo.map(\.label), ["two", "three"])
        XCTAssertEqual(try s.redo(steps: 5), ["two", "three"])
        XCTAssertEqual(s.project.timeline.clips.count, 4)
        XCTAssertThrowsCode(try s.undo(steps: 0), .invalidValue)
    }

    func testBatchIsOneUndoStep() throws {
        var s = session()
        let before = s.project
        let report = try s.apply(label: "rough cut", ops: ops("""
        [{"op":"edit.delete-range","start":10,"end":20,"source":true},
         {"op":"edit.speed","start":30,"end":40,"factor":2,"source":true},
         {"op":"zoom.add","start":50,"end":55,"at":[0.5,0.5],"scale":2,"source":true}]
        """))
        XCTAssertEqual(report.ops.count, 3)
        XCTAssertTrue(report.changed)
        XCTAssertEqual(s.history.undo.count, 1)
        XCTAssertEqual(s.history.undo[0].label, "rough cut")
        try s.undo()
        XCTAssertEqual(s.project, before)
    }

    func testApplyIsAtomic() throws {
        var s = session()
        try s.apply(ops: ops(#"[{"op":"edit.split","time":5}]"#))
        let before = s.project
        let depth = s.history.undo.count
        // The third op is invalid: nothing from the first two may stick.
        XCTAssertThrowsCode(try s.apply(ops: ops("""
        [{"op":"edit.delete-range","start":10,"end":20},
         {"op":"zoom.add","start":1,"end":2,"at":[0.5,0.5],"scale":2},
         {"op":"zoom.remove","id":"z99"}]
        """)), .zoomNotFound)
        XCTAssertEqual(s.project, before)
        XCTAssertEqual(s.history.undo.count, depth)
        XCTAssertFalse(s.canRedo)
    }

    func testFailureMessageNamesTheOp() throws {
        let s = session()
        do {
            _ = try s.dryRun(ops: ops(#"[{"op":"edit.split","time":5},{"op":"zoom.remove","id":"z1"}]"#))
            XCTFail("expected failure")
        } catch let e as LaochenError {
            XCTAssertTrue(e.message.contains("ops[1]"), e.message)
            XCTAssertTrue(e.message.contains("nothing was applied"), e.message)
        }
    }

    func testOpsSeeEarlierOpsInTheSameBatch() throws {
        var s = session()
        // After the delete, timeline 10 is source 20; the zoom must land there.
        try s.apply(ops: ops(#"[{"op":"edit.delete-range","start":0,"end":10,"source":true},{"op":"zoom.add","start":0,"end":5,"at":[0.5,0.5],"scale":2}]"#))
        XCTAssertEqual(s.project.zoomSegments[0].start, 10, accuracy: 1e-9)
    }

    func testDryRunChangesNothing() throws {
        var s = session()
        let before = s.project
        let report = try s.dryRun(ops: ops(#"[{"op":"edit.delete-range","start":10,"end":20}]"#))
        XCTAssertTrue(report.dryRun)
        XCTAssertTrue(report.changed)
        XCTAssertEqual(report.before.timelineDuration, 100, accuracy: 1e-9)
        XCTAssertEqual(report.after.timelineDuration, 90, accuracy: 1e-9)
        XCTAssertEqual(s.project, before)
        XCTAssertFalse(s.canUndo)
    }

    func testNoOpBatchDoesNotPushHistory() throws {
        var s = session()
        try s.apply(ops: ops(#"[{"op":"cursor.set","smoothing":0.3}]"#))
        let depth = s.history.undo.count
        let report = try s.apply(ops: ops(#"[{"op":"cursor.set","smoothing":0.3}]"#))
        XCTAssertFalse(report.changed)
        XCTAssertEqual(s.history.undo.count, depth)
    }

    func testEmptyBatchIsRejected() {
        var s = session()
        XCTAssertThrowsCode(try s.apply(ops: []), .invalidOp)
    }

    func testReplaceIsUndoable() throws {
        var s = session()
        let original = s.project
        var other = original
        try other.run(#"[{"op":"edit.delete-range","start":0,"end":50}]"#)
        try s.replace(with: other, label: "restore checkpoint \"x\"")
        XCTAssertEqual(s.project, other)
        try s.undo()
        XCTAssertEqual(s.project, original)
        var broken = original
        broken.timeline.clips = []
        XCTAssertThrowsCode(try s.replace(with: broken, label: "bad"), .emptyTimeline)
    }
}
