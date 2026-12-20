import XCTest
@testable import LaochenCore

final class MomentsTests: XCTestCase {
    func testClickDeduplicationWithinWindowAndIgnoresUps() {
        let project = makeProject(duration: 20)
        let cursor = CursorTrack(events: [
            .click(t: 1.0, nx: 0.2, ny: 0.3, button: "left", down: true),
            .click(t: 1.08, nx: 0.21, ny: 0.31, button: "left", down: false),
            .click(t: 1.25, nx: 0.22, ny: 0.32, button: "left", down: true),
            .click(t: 1.30, nx: 0.22, ny: 0.32, button: "left", down: false),
            .click(t: 3.0, nx: 0.8, ny: 0.7, button: "right", down: true),
            .click(t: 3.05, nx: 0.8, ny: 0.7, button: "right", down: false),
        ])

        let moments = ProjectMoments.extract(project: project, cursor: cursor, kind: .click, dedupeWindow: 0.6)
        XCTAssertEqual(moments.count, 2)

        XCTAssertEqual(moments[0].kind, "click")
        XCTAssertEqual(moments[0].sourceTime, 1.0, accuracy: 1e-9)
        XCTAssertEqual(moments[0].timelineTime ?? -1, 1.0, accuracy: 1e-9)
        XCTAssertEqual(moments[0].x ?? -1, 0.2, accuracy: 1e-9)
        XCTAssertEqual(moments[0].y ?? -1, 0.3, accuracy: 1e-9)
        XCTAssertEqual(moments[0].button, "left")
        XCTAssertEqual(moments[0].clickCount, 2)

        XCTAssertEqual(moments[1].sourceTime, 3.0, accuracy: 1e-9)
        XCTAssertEqual(moments[1].button, "right")
        XCTAssertEqual(moments[1].clickCount, 1)
    }

    func testDualTimeMappingAndCutOutMoments() throws {
        var project = makeProject(duration: 20)
        // Cut 2...6 (4 s removed), speed up 10...14 at 2x (takes 2 s on timeline).
        try project.run(#"""
            [
                {"op": "edit.delete-range", "start": 2, "end": 6, "source": true},
                {"op": "edit.speed", "start": 10, "end": 14, "factor": 2, "source": true},
                {"op": "zoom.add", "start": 8, "end": 12, "at": [0.4, 0.6], "scale": 2.5, "source": true},
                {"op": "zoom.add", "start": 3, "end": 5, "at": [0.5, 0.5], "scale": 2.0, "source": true},
                {"op": "tilt.add", "start": 12, "end": 16, "rotateY": 15, "scale": 1.2, "source": true}
            ]
            """#)

        let cursor = CursorTrack(events: [
            .click(t: 1.0, nx: 0.1, ny: 0.1, down: true),   // kept: timeline 1.0
            .click(t: 4.0, nx: 0.5, ny: 0.5, down: true),   // cut: timeline nil
            .click(t: 12.0, nx: 0.7, ny: 0.8, down: true),  // kept in 2x clip: 0..2 (2s) + 6..10 (4s) + (12-10)/2 (1s) = 7.0
        ])

        let all = ProjectMoments.extract(project: project, cursor: cursor, kind: .all)
        XCTAssertEqual(all.count, 6)

        let keptClick = try XCTUnwrap(all.first { $0.kind == "click" && abs($0.sourceTime - 12.0) < 1e-6 })
        XCTAssertEqual(keptClick.timelineTime ?? -1, 7.0, accuracy: 1e-9)

        let cutClick = try XCTUnwrap(all.first { $0.kind == "click" && abs($0.sourceTime - 4.0) < 1e-6 })
        XCTAssertNil(cutClick.timelineTime)

        let keptZoom = try XCTUnwrap(all.first { $0.kind == "zoom" && $0.id == "z1" })
        // Source 8...10 @1x -> timeline 4...6; source 10...12 @2x -> timeline 6...7
        XCTAssertEqual(keptZoom.timelineTime ?? -1, 4.0, accuracy: 1e-9)
        XCTAssertEqual(keptZoom.timelineEnd ?? -1, 7.0, accuracy: 1e-9)
        XCTAssertEqual(keptZoom.x ?? -1, 0.4, accuracy: 1e-9)
        XCTAssertEqual(keptZoom.y ?? -1, 0.6, accuracy: 1e-9)
        XCTAssertEqual(keptZoom.scale ?? -1, 2.5, accuracy: 1e-9)

        let cutZoom = try XCTUnwrap(all.first { $0.kind == "zoom" && $0.id == "z2" })
        XCTAssertNil(cutZoom.timelineTime)
        XCTAssertNil(cutZoom.timelineEnd)

        let tilt = try XCTUnwrap(all.first { $0.kind == "tilt" && $0.id == "t1" })
        // Source 12...14 @2x -> timeline 7...8; source 14...16 @1x -> timeline 8...10
        XCTAssertEqual(tilt.timelineTime ?? -1, 7.0, accuracy: 1e-9)
        XCTAssertEqual(tilt.timelineEnd ?? -1, 10.0, accuracy: 1e-9)
        XCTAssertEqual(tilt.scale ?? -1, 1.2, accuracy: 1e-9)

        // Timeline range filter excludes cut items (timelineTime == nil).
        let tlFiltered = ProjectMoments.extract(project: project, cursor: cursor, kind: .all, from: 0, to: 15, source: false)
        XCTAssertFalse(tlFiltered.contains { $0.timelineTime == nil })
        XCTAssertEqual(tlFiltered.count, 4)

        // Source range filter includes cut items inside the source range.
        let srcFiltered = ProjectMoments.extract(project: project, cursor: cursor, kind: .all, from: 2.5, to: 5.5, source: true)
        XCTAssertEqual(srcFiltered.count, 2)
        XCTAssertTrue(srcFiltered.allSatisfy { $0.timelineTime == nil })

        // Kind filter
        let onlyTilts = ProjectMoments.extract(project: project, cursor: cursor, kind: .tilt)
        XCTAssertEqual(onlyTilts.map(\.kind), ["tilt"])

        // Chronological sorting by timelineTime ?? sourceTime
        let sortKeys = all.map { $0.timelineTime ?? $0.sourceTime }
        XCTAssertEqual(sortKeys, sortKeys.sorted())
    }
}
