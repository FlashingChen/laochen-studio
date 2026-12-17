import XCTest
@testable import LaochenCore

final class TimeMapTests: XCTestCase {
    func testIdentityMap() {
        let map = makeProject(duration: 10).timeMap
        XCTAssertEqual(map.duration, 10, accuracy: 1e-9)
        XCTAssertEqual(map.segments.count, 1)
        XCTAssertEqual(map.source(forTimeline: 4.5)?.source ?? -1, 4.5, accuracy: 1e-9)
        guard case .at(let t, let speed, _) = map.timeline(forSource: 4.5) else { return XCTFail("expected at") }
        XCTAssertEqual(t, 4.5, accuracy: 1e-9)
        XCTAssertEqual(speed, 1)
    }

    func testCutAndRippleMapping() throws {
        var p = makeProject(duration: 100)
        try p.run(#"[{"op":"edit.delete-range","start":20,"end":30,"source":true}]"#)
        let map = p.timeMap
        XCTAssertEqual(map.duration, 90, accuracy: 1e-9)
        XCTAssertEqual(map.segments.count, 2)
        // Inside the cut.
        XCTAssertEqual(map.timeline(forSource: 25), .cut)
        // Before the cut is unchanged, after it shifts back by 10.
        guard case .at(let before, _, _) = map.timeline(forSource: 15), case .at(let after, _, _) = map.timeline(forSource: 35) else {
            return XCTFail("expected mapped times")
        }
        XCTAssertEqual(before, 15, accuracy: 1e-9)
        XCTAssertEqual(after, 25, accuracy: 1e-9)
        // And back the other way.
        XCTAssertEqual(map.source(forTimeline: 25)?.source ?? -1, 35, accuracy: 1e-9)
        XCTAssertEqual(map.source(forTimeline: 19.5)?.source ?? -1, 19.5, accuracy: 1e-9)
    }

    func testSpeedMapping() throws {
        var p = makeProject(duration: 100)
        try p.run(#"[{"op":"edit.speed","start":40,"end":50,"factor":2,"source":true}]"#)
        let map = p.timeMap
        XCTAssertEqual(map.duration, 95, accuracy: 1e-9)
        // Source 45 is halfway into a 2x segment that starts on the timeline at 40: 40 + 5/2.
        guard case .at(let t, let speed, _) = map.timeline(forSource: 45) else { return XCTFail("expected at") }
        XCTAssertEqual(t, 42.5, accuracy: 1e-9)
        XCTAssertEqual(speed, 2)
        let back = try XCTUnwrap(map.source(forTimeline: 42.5))
        XCTAssertEqual(back.source, 45, accuracy: 1e-9)
        XCTAssertEqual(back.speed, 2)
        XCTAssertEqual(map.source(forTimeline: 60)?.source ?? -1, 65, accuracy: 1e-9)
    }

    func testBoundariesAndOutOfRange() throws {
        var p = makeProject(duration: 10)
        try p.run(#"[{"op":"edit.split","time":4}]"#)
        let map = p.timeMap
        // A boundary belongs to the clip that starts there, unless it is a range end.
        XCTAssertEqual(map.source(forTimeline: 4, edge: .start)?.clipId, map.segments[1].clipId)
        XCTAssertEqual(map.source(forTimeline: 4, edge: .end)?.clipId, map.segments[0].clipId)
        XCTAssertEqual(map.source(forTimeline: 10)?.source ?? -1, 10, accuracy: 1e-9)
        XCTAssertNil(map.source(forTimeline: 10.5))
        XCTAssertNil(map.source(forTimeline: -1))
        XCTAssertEqual(map.timeline(forSource: 10), .at(time: 10, speed: 1, clipId: map.segments[1].clipId))
    }

    func testSegmentsListingAndCutRanges() throws {
        var p = makeProject(duration: 100)
        try p.run(#"[{"op":"edit.delete-range","start":0,"end":5,"source":true},{"op":"edit.delete-range","start":50,"end":60,"source":true}]"#)
        let listing = p.segmentsListing
        XCTAssertEqual(listing.cut, [CutRange(sourceStart: 0, sourceEnd: 5), CutRange(sourceStart: 50, sourceEnd: 60)])
        XCTAssertEqual(listing.segments.count, 2)
        XCTAssertEqual(listing.timelineDuration, 85, accuracy: 1e-9)
        let entries = try p.timelineTimes(forSource: [2, 55, 70])
        XCTAssertEqual(entries.map(\.cut), [true, true, false])
        XCTAssertEqual(try XCTUnwrap(entries[2].timeline), 55, accuracy: 1e-9)
        XCTAssertThrowsCode(try p.timelineTimes(forSource: [101]), .outOfRange)
        XCTAssertThrowsCode(try p.sourceTimes(forTimeline: [86]), .outOfRange)
    }
}
