import XCTest
@testable import LaochenCore

final class MaskModelTests: XCTestCase {
    func testOldProjectJSONDecodesWithEmptyMasks() throws {
        let p = makeProject()
        var object = try JSONSerialization.jsonObject(with: ProjectCoding.encoder().encode(p)) as! [String: Any]
        object.removeValue(forKey: "masks")
        var counters = object["idCounters"] as! [String: Any]
        counters.removeValue(forKey: "mask")
        object["idCounters"] = counters
        let data = try JSONSerialization.data(withJSONObject: object)
        let old = try ProjectCoding.decoder().decode(Project.self, from: data)
        XCTAssertEqual(old.masks, [])
        XCTAssertEqual(old.idCounters.mask, 0)
        try old.validate()
    }

    func testMaskDefaultsOnMinimalJSON() throws {
        let json = #"{"id":"m1","start":1.0,"end":3.0,"rect":[0.1,0.2,0.3,0.1]}"#
        let decoded = try ProjectCoding.decoder().decode(MaskSegment.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.style, .blur)
        XCTAssertEqual(decoded.intensity, MaskSegment.defaultIntensity)
    }

    func testFadeInOutOpacityAndShortSegmentClamping() throws {
        let m = MaskSegment(id: "m1", start: 2.0, end: 5.0, rect: [0.1, 0.1, 0.3, 0.2])
        XCTAssertEqual(m.opacity(atSourceTime: 1.99), 0, accuracy: 1e-6)
        XCTAssertEqual(m.opacity(atSourceTime: 2.0), 0, accuracy: 1e-6)
        let early = m.opacity(atSourceTime: 2.11) // halfway through 0.22s fade-in
        XCTAssertGreaterThan(early, 0.4)
        XCTAssertLessThan(early, 0.6)
        XCTAssertEqual(m.opacity(atSourceTime: 3.5), 1.0, accuracy: 1e-6)
        let late = m.opacity(atSourceTime: 4.89) // halfway through 0.22s fade-out
        XCTAssertGreaterThan(late, 0.4)
        XCTAssertLessThan(late, 0.6)
        XCTAssertEqual(m.opacity(atSourceTime: 5.0), 0, accuracy: 1e-6)
        XCTAssertEqual(m.opacity(atSourceTime: 5.01), 0, accuracy: 1e-6)

        // Very short segment (0.2s): fade clamps to 0.09s (45%), midpoint reaches full 1.0
        let short = MaskSegment(id: "m2", start: 1.0, end: 1.2, rect: [0.1, 0.1, 0.3, 0.2])
        XCTAssertEqual(short.opacity(atSourceTime: 1.1), 1.0, accuracy: 1e-6)
        XCTAssertGreaterThan(short.opacity(atSourceTime: 1.045), 0.4)
        XCTAssertLessThan(short.opacity(atSourceTime: 1.045), 0.6)
    }

    func testOverlappingMasksAreAllowedAndSorted() throws {
        var p = makeProject(duration: 20)
        try p.run(#"""
        [
          {"op":"mask.add","start":2,"end":8,"rect":[0.6,0.05,0.3,0.1],"style":"mosaic","intensity":0.7,"source":true},
          {"op":"mask.add","start":4,"end":6,"rect":[0.05,0.8,0.25,0.1],"style":"blur","intensity":0.5,"source":true},
          {"op":"mask.add","start":2,"end":5,"rect":[0.1,0.1,0.2,0.1],"source":true}
        ]
        """#)
        XCTAssertEqual(p.masks.count, 3)
        XCTAssertEqual(p.masks.map(\.id), ["m1", "m3", "m2"])
        try p.validate()
        let listings = p.maskListings
        XCTAssertEqual(listings.count, 3)
        XCTAssertEqual(listings[0].timelineStart, 2)
        XCTAssertEqual(listings[0].timelineEnd, 8)
    }

    func testUpdateRemoveAndNeverReuseIds() throws {
        var p = makeProject(duration: 20)
        try p.run(#"[{"op":"mask.add","start":1,"end":5,"rect":[0.1,0.2,0.3,0.2]}]"#)
        XCTAssertEqual(p.masks.first?.id, "m1")
        try p.run(#"[{"op":"mask.update","id":"m1","rect":[0.2,0.3,0.4,0.2],"style":"blur","intensity":0.9,"end":7}]"#)
        let m = try XCTUnwrap(p.masks.first)
        XCTAssertEqual(m.rect, [0.2, 0.3, 0.4, 0.2])
        XCTAssertEqual(m.style, .blur)
        XCTAssertEqual(m.intensity, 0.9)
        XCTAssertEqual(m.end, 7)
        try p.run(#"[{"op":"mask.remove","id":"m1"},{"op":"mask.add","start":2,"end":4,"rect":[0.1,0.1,0.2,0.2]}]"#)
        XCTAssertEqual(p.masks.map(\.id), ["m2"])
    }

    func testValidationRejectsInvalidMasks() throws {
        var p = makeProject(duration: 10)
        XCTAssertThrowsCode(try p.run(#"[{"op":"mask.add","start":5,"end":3,"rect":[0.1,0.1,0.2,0.2]}]"#), .invalidRange)
        XCTAssertThrowsCode(try p.run(#"[{"op":"mask.add","start":1,"end":12,"rect":[0.1,0.1,0.2,0.2]}]"#), .outOfRange)
        XCTAssertThrowsCode(try p.run(#"[{"op":"mask.add","start":1,"end":3,"rect":[0.1,0.1,0.2]}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"mask.add","start":1,"end":3,"rect":[-0.1,0.1,0.2,0.2]}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"mask.add","start":1,"end":3,"rect":[0.1,0.1,0,0.2]}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"mask.add","start":1,"end":3,"rect":[0.8,0.1,0.3,0.2]}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"mask.add","start":1,"end":3,"rect":[0.1,0.1,0.2,0.2],"intensity":0.01}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"mask.add","start":1,"end":3,"rect":[0.1,0.1,0.2,0.2],"intensity":1.5}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"mask.remove","id":"m99"}]"#), .maskNotFound)
        XCTAssertTrue(p.masks.isEmpty, "failed ops leave project unchanged")
    }

    func testUndoRedoViaEditSession() throws {
        var session = EditSession(project: makeProject(duration: 20))
        _ = try session.apply(label: "add mask", ops: [
            .maskAdd(MaskAddOp(start: 2, end: 6, rect: [0.2, 0.2, 0.3, 0.2], style: .mosaic, intensity: 0.6))
        ])
        XCTAssertEqual(session.project.masks.count, 1)
        _ = try session.undo(steps: 1)
        XCTAssertTrue(session.project.masks.isEmpty)
        _ = try session.redo(steps: 1)
        XCTAssertEqual(session.project.masks.count, 1)
        XCTAssertEqual(session.project.masks[0].style, .mosaic)
    }

    func testTimelineToSourceMappingWithSpeedChange() throws {
        var p = makeProject(duration: 20)
        // Speed up source 0...10 to 2x -> occupies timeline 0...5; source 10...20 occupies timeline 5...15.
        try p.run(#"[{"op":"edit.speed","start":0,"end":10,"factor":2,"source":true}]"#)
        try p.run(#"[{"op":"mask.add","start":6,"end":8,"rect":[0.1,0.1,0.2,0.2]}]"#)
        let m = try XCTUnwrap(p.masks.first)
        XCTAssertEqual(m.start, 11, accuracy: 1e-6)
        XCTAssertEqual(m.end, 13, accuracy: 1e-6)
    }

    func testKeyframeInterpolationAndStaticFallback() throws {
        // Static mask (nil keyframes) returns rect everywhere.
        let staticMask = MaskSegment(id: "m1", start: 1, end: 5, rect: [0.1, 0.2, 0.3, 0.2])
        XCTAssertFalse(staticMask.hasKeyframes)
        XCTAssertEqual(staticMask.rect(atSourceTime: 1), [0.1, 0.2, 0.3, 0.2])
        XCTAssertEqual(staticMask.rect(atSourceTime: 3), [0.1, 0.2, 0.3, 0.2])

        // Dynamic mask with 3 keyframes interpolates linearly and clamps outside bounds.
        let dynamic = MaskSegment(
            id: "m2", start: 2, end: 10, rect: [0.1, 0.1, 0.2, 0.2],
            keyframes: [
                MaskKeyframe(time: 3, rect: [0.1, 0.1, 0.2, 0.2]),
                MaskKeyframe(time: 5, rect: [0.3, 0.5, 0.2, 0.2]),
                MaskKeyframe(time: 9, rect: [0.7, 0.5, 0.1, 0.3]),
            ]
        )
        XCTAssertTrue(dynamic.hasKeyframes)
        XCTAssertEqual(dynamic.rect(atSourceTime: 2), [0.1, 0.1, 0.2, 0.2])
        let mid1 = dynamic.rect(atSourceTime: 4)
        XCTAssertEqual(mid1[0], 0.2, accuracy: 1e-6)
        XCTAssertEqual(mid1[1], 0.3, accuracy: 1e-6)
        let mid2 = dynamic.rect(atSourceTime: 7)
        XCTAssertEqual(mid2[0], 0.5, accuracy: 1e-6)
        XCTAssertEqual(mid2[2], 0.15, accuracy: 1e-6)
        XCTAssertEqual(mid2[3], 0.25, accuracy: 1e-6)
        XCTAssertEqual(dynamic.rect(atSourceTime: 10), [0.7, 0.5, 0.1, 0.3])

        // Upsert updates nearby keyframe and inserts new sorted one.
        let updated = dynamic.upsertingKeyframe(at: 5.02, rect: [0.4, 0.4, 0.2, 0.2])
        XCTAssertEqual(updated.count, 3)
        XCTAssertEqual(updated[1].rect, [0.4, 0.4, 0.2, 0.2])
        let inserted = dynamic.upsertingKeyframe(at: 7.0, rect: [0.5, 0.5, 0.15, 0.25])
        XCTAssertEqual(inserted.count, 4)
        XCTAssertEqual(inserted.map(\.time), [3, 5, 7, 9])
        XCTAssertEqual(dynamic.keyframeIndex(near: 5.01), 1)
        XCTAssertNil(dynamic.keyframeIndex(near: 7.0))
    }

    func testEndRectAndKeyframesOpsAndValidation() throws {
        var p = makeProject(duration: 15)
        try p.run(#"[{"op":"mask.add","start":1,"end":5,"rect":[0.1,0.1,0.2,0.2],"endRect":[0.6,0.5,0.2,0.2],"source":true}]"#)
        let m1 = try XCTUnwrap(p.masks.first)
        XCTAssertEqual(m1.keyframes?.count, 2)
        XCTAssertEqual(m1.rect(atSourceTime: 3)[0], 0.35, accuracy: 1e-6)
        XCTAssertEqual(m1.rect(atSourceTime: 3)[1], 0.3, accuracy: 1e-6)

        // Update with multi-point keyframes
        try p.run(#"[{"op":"mask.update","id":"m1","keyframes":[{"time":1,"rect":[0.0,0.0,0.2,0.2]},{"time":3,"rect":[0.4,0.2,0.2,0.2]},{"time":5,"rect":[0.8,0.6,0.2,0.2]}],"source":true}]"#)
        XCTAssertEqual(p.masks.first?.keyframes?.count, 3)
        XCTAssertEqual(p.maskListings.first?.keyframes?.count, 3)

        // Clear keyframes reverts to static
        try p.run(#"[{"op":"mask.update","id":"m1","clearKeyframes":true}]"#)
        XCTAssertNil(p.masks.first?.keyframes)
        XCTAssertFalse(p.masks.first?.hasKeyframes ?? true)

        // Validation rejects invalid keyframes
        XCTAssertThrowsCode(try p.run(#"[{"op":"mask.add","start":2,"end":6,"rect":[0.1,0.1,0.2,0.2],"endRect":[0.5,0.5,0.2,0.2],"keyframes":[{"time":2,"rect":[0.1,0.1,0.2,0.2]}],"source":true}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"mask.add","start":2,"end":6,"rect":[0.1,0.1,0.2,0.2],"keyframes":[{"time":1,"rect":[0.1,0.1,0.2,0.2]}],"source":true}]"#), .outOfRange)
        XCTAssertThrowsCode(try p.run(#"[{"op":"mask.add","start":2,"end":6,"rect":[0.1,0.1,0.2,0.2],"keyframes":[{"time":5,"rect":[0.1,0.1,0.2,0.2]},{"time":3,"rect":[0.2,0.2,0.2,0.2]}],"source":true}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"mask.add","start":2,"end":6,"rect":[0.1,0.1,0.2,0.2],"keyframes":[{"time":3,"rect":[0.9,0.1,0.3,0.2]}],"source":true}]"#), .invalidValue)
    }
}
