import XCTest
@testable import LaochenCore

final class EditTests: XCTestCase {
    // MARK: split

    func testSplitTimeline() throws {
        var p = makeProject(duration: 10)
        let r = try p.run(#"[{"op":"edit.split","time":4}]"#)
        XCTAssertEqual(p.timeline.clips.map(\.id), ["c1", "c2"])
        XCTAssertEqual(p.timeline.clips[0].sourceEnd, 4)
        XCTAssertEqual(p.timeline.clips[1].sourceStart, 4)
        XCTAssertEqual(r[0].ids, ["c1", "c2"])
        XCTAssertEqual(p.timelineDuration, 10, accuracy: 1e-9)
    }

    func testSplitSourceTimeAfterCut() throws {
        var p = makeProject(duration: 100)
        try p.run(#"[{"op":"edit.delete-range","start":20,"end":30,"source":true}]"#)
        try p.run(#"[{"op":"edit.split","time":50,"source":true}]"#)
        XCTAssertEqual(p.timeline.clips.count, 3)
        XCTAssertThrowsCode(try p.run(#"[{"op":"edit.split","time":25,"source":true}]"#), .timeCut)
    }

    func testSplitRejectsBoundariesAndOutOfRange() throws {
        var p = makeProject(duration: 10)
        XCTAssertThrowsCode(try p.run(#"[{"op":"edit.split","time":0}]"#), .invalidTime)
        XCTAssertThrowsCode(try p.run(#"[{"op":"edit.split","time":10}]"#), .invalidTime)
        XCTAssertThrowsCode(try p.run(#"[{"op":"edit.split","time":11}]"#), .outOfRange)
        XCTAssertThrowsCode(try p.run(#"[{"op":"edit.split","time":-1}]"#), .invalidTime)
        try p.run(#"[{"op":"edit.split","time":5}]"#)
        XCTAssertThrowsCode(try p.run(#"[{"op":"edit.split","time":5}]"#), .invalidTime)
    }

    // MARK: delete-range

    func testDeleteRangeTimelineRipples() throws {
        var p = makeProject(duration: 100)
        try p.run(#"[{"op":"edit.delete-range","start":10,"end":20}]"#)
        XCTAssertEqual(p.timelineDuration, 90, accuracy: 1e-9)
        XCTAssertEqual(p.timeline.clips.count, 2)
        XCTAssertEqual(p.timeline.clips[1].sourceStart, 20)
    }

    func testDeleteRangeSourceAcrossSplitClips() throws {
        var p = makeProject(duration: 100)
        try p.run(#"[{"op":"edit.split","time":40},{"op":"edit.delete-range","start":30,"end":60,"source":true}]"#)
        XCTAssertEqual(p.timelineDuration, 70, accuracy: 1e-9)
        XCTAssertEqual(p.timeline.clips.map { [$0.sourceStart, $0.sourceEnd] }, [[0, 30], [60, 100]])
    }

    func testDeleteRangeTimelineAcrossSpeedChange() throws {
        var p = makeProject(duration: 100)
        try p.run(#"[{"op":"edit.speed","start":0,"end":20,"factor":2,"source":true}]"#)
        // Timeline: 0..10 is source 0..20 at 2x, then 10..90 is source 20..100.
        try p.run(#"[{"op":"edit.delete-range","start":5,"end":15}]"#)
        XCTAssertEqual(p.timelineDuration, 80, accuracy: 1e-9)
        // 5s of timeline at 2x = source 10..20 gone, plus 5s at 1x = source 20..25 gone.
        XCTAssertEqual(p.timeline.clips.map { [$0.sourceStart, $0.sourceEnd, $0.speed] }, [[0, 10, 2], [25, 100, 1]])
    }

    func testDeleteRangeErrors() throws {
        var p = makeProject(duration: 100)
        XCTAssertThrowsCode(try p.run(#"[{"op":"edit.delete-range","start":20,"end":10}]"#), .invalidRange)
        XCTAssertThrowsCode(try p.run(#"[{"op":"edit.delete-range","start":20,"end":120}]"#), .outOfRange)
        XCTAssertThrowsCode(try p.run(#"[{"op":"edit.delete-range","start":0,"end":100}]"#), .emptyTimeline)
        XCTAssertThrowsCode(try p.run(#"[{"op":"edit.delete-range","start":1,"end":2,"ripple":false}]"#), .notSupported)
        try p.run(#"[{"op":"edit.delete-range","start":10,"end":20,"source":true}]"#)
        XCTAssertThrowsCode(try p.run(#"[{"op":"edit.delete-range","start":12,"end":18,"source":true}]"#), .nothingToDelete)
    }

    // MARK: trim

    func testTrim() throws {
        var p = makeProject(duration: 100)
        try p.run(#"[{"op":"edit.trim","clip":"c1","start":5,"end":50}]"#)
        XCTAssertEqual(p.timelineDuration, 45, accuracy: 1e-9)
        // Non-destructive: extending back out is allowed.
        try p.run(#"[{"op":"edit.trim","clip":"c1","end":80}]"#)
        XCTAssertEqual(p.timeline.clips[0].sourceEnd, 80)
        XCTAssertThrowsCode(try p.run(#"[{"op":"edit.trim","clip":"c9","start":1}]"#), .clipNotFound)
        XCTAssertThrowsCode(try p.run(#"[{"op":"edit.trim","clip":"c1"}]"#), .missingArgument)
        XCTAssertThrowsCode(try p.run(#"[{"op":"edit.trim","clip":"c1","start":60,"end":50}]"#), .invalidRange)
        XCTAssertThrowsCode(try p.run(#"[{"op":"edit.trim","clip":"c1","end":101}]"#), .outOfRange)
    }

    // MARK: speed

    func testSpeedSplitsClipInThree() throws {
        var p = makeProject(duration: 100)
        let r = try p.run(#"[{"op":"edit.speed","start":40,"end":50,"factor":2}]"#)
        XCTAssertEqual(p.timeline.clips.map { [$0.sourceStart, $0.sourceEnd, $0.speed] }, [[0, 40, 1], [40, 50, 2], [50, 100, 1]])
        XCTAssertEqual(r[0].ids, ["c2"])
        XCTAssertEqual(p.timelineDuration, 95, accuracy: 1e-9)
    }

    func testSpeedAtClipEdgeAndAcrossClips() throws {
        var p = makeProject(duration: 100)
        try p.run(#"[{"op":"edit.split","time":50},{"op":"edit.speed","start":40,"end":60,"factor":0.5}]"#)
        XCTAssertEqual(p.timeline.clips.map { [$0.sourceStart, $0.sourceEnd, $0.speed] },
                       [[0, 40, 1], [40, 50, 0.5], [50, 60, 0.5], [60, 100, 1]])
        XCTAssertEqual(p.timelineDuration, 100 + 20, accuracy: 1e-9)
        try p.run(#"[{"op":"edit.speed","start":0,"end":40,"factor":4,"source":true}]"#)
        XCTAssertEqual(p.timeline.clips[0].speed, 4)
        XCTAssertEqual(p.timeline.clips.count, 4)
    }

    func testSpeedValidation() throws {
        var p = makeProject(duration: 100)
        XCTAssertThrowsCode(try p.run(#"[{"op":"edit.speed","start":1,"end":2,"factor":0}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"edit.speed","start":1,"end":2,"factor":1000}]"#), .invalidValue)
    }

    // MARK: zoom

    func testZoomLifecycleAndStableAnchoring() throws {
        var p = makeProject(duration: 100)
        let r = try p.run(#"[{"op":"zoom.add","start":50,"end":60,"at":[0.4,0.3],"scale":2}]"#)
        XCTAssertEqual(r[0].ids, ["z1"])
        XCTAssertEqual(p.zoomSegments[0].origin, .manual)
        // Cutting earlier footage must not move the zoom in source time; only its timeline time shifts.
        try p.run(#"[{"op":"edit.delete-range","start":0,"end":10,"source":true}]"#)
        XCTAssertEqual(p.zoomSegments[0].start, 50)
        XCTAssertEqual(try XCTUnwrap(p.zoomListings[0].timelineStart), 40, accuracy: 1e-9)
        // Timeline times convert to source times.
        try p.run(#"[{"op":"zoom.update","id":"z1","start":45,"end":55,"scale":3}]"#)
        XCTAssertEqual(p.zoomSegments[0].start, 55, accuracy: 1e-9)
        XCTAssertEqual(p.zoomSegments[0].end, 65, accuracy: 1e-9)
        XCTAssertEqual(p.zoomSegments[0].scale, 3)
        try p.run(#"[{"op":"zoom.remove","id":"z1"}]"#)
        XCTAssertTrue(p.zoomSegments.isEmpty)
        // Ids are never reused.
        let again = try p.run(#"[{"op":"zoom.add","start":1,"end":2,"at":[0.5,0.5],"scale":2,"source":true}]"#)
        XCTAssertEqual(again[0].ids, ["z2"])
    }

    func testZoomOnCutSourceReportsNoTimeline() throws {
        var p = makeProject(duration: 100)
        try p.run(#"[{"op":"zoom.add","start":10,"end":12,"at":[0.5,0.5],"scale":2}]"#)
        try p.run(#"[{"op":"edit.delete-range","start":5,"end":20,"source":true}]"#)
        XCTAssertNil(p.zoomListings[0].timelineStart)
        XCTAssertEqual(p.zoomSegments.count, 1)
    }

    func testZoomValidation() throws {
        var p = makeProject(duration: 100)
        XCTAssertThrowsCode(try p.run(#"[{"op":"zoom.add","start":5,"end":5,"at":[0.5,0.5],"scale":2}]"#), .invalidRange)
        XCTAssertThrowsCode(try p.run(#"[{"op":"zoom.add","start":5,"end":6,"at":[1.5,0.5],"scale":2}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"zoom.add","start":5,"end":6,"at":[0.5],"scale":2}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"zoom.add","start":5,"end":6,"at":[0.5,0.5],"scale":0.5}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"zoom.add","start":5,"end":600,"at":[0.5,0.5],"scale":2}]"#), .outOfRange)
        XCTAssertThrowsCode(try p.run(#"[{"op":"zoom.update","id":"z9","scale":2}]"#), .zoomNotFound)
        XCTAssertThrowsCode(try p.run(#"[{"op":"zoom.remove","id":"z9"}]"#), .zoomNotFound)
        try p.run(#"[{"op":"zoom.add","start":5,"end":10,"at":[0.5,0.5],"scale":2}]"#)
        XCTAssertThrowsCode(try p.run(#"[{"op":"zoom.add","start":8,"end":12,"at":[0.5,0.5],"scale":2}]"#), .zoomOverlap)
        XCTAssertThrowsCode(try p.run(#"[{"op":"zoom.update","id":"z1"}]"#), .missingArgument)
    }

    func testZoomUpdateOriginToggle() throws {
        var p = makeProject(duration: 100)
        try p.run(#"[{"op":"zoom.add","start":5,"end":10,"at":[0.4,0.6],"scale":2,"origin":"auto"}]"#)
        XCTAssertEqual(p.zoomSegments[0].origin, .auto)

        try p.run(#"[{"op":"zoom.update","id":"z1","origin":"manual"}]"#)
        XCTAssertEqual(p.zoomSegments[0].origin, .manual)
        XCTAssertEqual(p.zoomSegments[0].center, [0.4, 0.6])

        try p.apply(.zoomUpdate(ZoomUpdateOp(id: "z1", origin: .auto)))
        XCTAssertEqual(p.zoomSegments[0].origin, .auto)

        XCTAssertThrowsCode(try p.run(#"[{"op":"zoom.update","id":"z1","origin":"bogus"}]"#), .invalidOp)
    }

    // MARK: tilt

    func testTiltLifecycle() throws {
        var p = makeProject(duration: 100)
        let r = try p.run(#"[{"op":"tilt.add","start":4,"end":8,"rotateX":8,"rotateY":-12}]"#)
        XCTAssertEqual(r[0].ids, ["t1"])
        XCTAssertEqual(p.tiltSegments[0].perspective, 0.5)
        XCTAssertEqual(p.tiltSegments[0].scale, 1.0)
        XCTAssertEqual(p.tiltSegments[0].offsetX, 0.0)
        XCTAssertEqual(p.tiltSegments[0].offsetY, 0.0)
        XCTAssertEqual(p.tiltSegments[0].ease, .inOut)

        try p.run(#"[{"op":"tilt.update","id":"t1","rotateZ":3,"scale":0.85,"offsetX":0.15,"offsetY":-0.2,"ease":"linear","start":5,"end":9}]"#)
        XCTAssertEqual(p.tiltSegments[0].rotateZ, 3)
        XCTAssertEqual(p.tiltSegments[0].scale, 0.85)
        XCTAssertEqual(p.tiltSegments[0].offsetX, 0.15)
        XCTAssertEqual(p.tiltSegments[0].offsetY, -0.2)
        XCTAssertEqual(p.tiltSegments[0].start, 5)
        XCTAssertEqual(p.tiltSegments[0].end, 9)

        XCTAssertThrowsCode(try p.run(#"[{"op":"tilt.add","start":7,"end":11,"rotateX":1,"rotateY":1}]"#), .tiltOverlap)
        XCTAssertThrowsCode(try p.run(#"[{"op":"tilt.add","start":10,"end":12,"rotateX":70,"rotateY":1}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"tilt.add","start":10,"end":12,"scale":0.2}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"tilt.add","start":10,"end":12,"scale":5.0}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"tilt.add","start":10,"end":12,"offsetX":1.5}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"tilt.add","start":10,"end":12,"offsetY":-1.2}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"tilt.add","start":12,"end":10,"rotateX":1}]"#), .invalidRange)
        XCTAssertThrowsCode(try p.run(#"[{"op":"tilt.add","start":10,"end":150,"rotateX":1}]"#), .outOfRange)
        XCTAssertThrowsCode(try p.run(#"[{"op":"tilt.update","id":"t4","rotateX":1}]"#), .tiltNotFound)

        try p.run(#"[{"op":"tilt.remove","id":"t1"}]"#)
        XCTAssertTrue(p.tiltSegments.isEmpty)
        XCTAssertThrowsCode(try p.run(#"[{"op":"tilt.remove","id":"t1"}]"#), .tiltNotFound)
    }

    func testLegacyProjectWithTiltKeyframesDecodesCleanly() throws {
        let json = """
        {"schemaVersion":1,"name":"Legacy",
         "sources":{"screen":{"file":"screen.mov","duration":20}},
         "timeline":{"clips":[{"id":"c1","sourceStart":0,"sourceEnd":20,"speed":1}]},
         "tiltKeyframes":[{"id":"t1","time":4,"rotateX":10,"rotateY":-10,"rotateZ":0,"perspective":0.5,"ease":"inOut"}]}
        """
        let p = try ProjectCoding.decoder().decode(Project.self, from: Data(json.utf8))
        try p.validate()
        XCTAssertTrue(p.tiltSegments.isEmpty)
    }

    // MARK: output

    func testOutputSetKeepsSizeInStepWithAspect() throws {
        var p = makeProject()
        try p.run(#"[{"op":"output.set","aspect":"9:16"}]"#)
        XCTAssertEqual(p.export.aspect, "9:16")
        XCTAssertEqual(p.export.resolution, [1080, 1920])
        try p.run(#"[{"op":"output.set","aspect":"1:1","codec":"h264","fps":30}]"#)
        XCTAssertEqual(p.export.resolution, [1080, 1080])
        XCTAssertEqual(p.export.codec, "h264")
        XCTAssertEqual(p.export.fps, 30)
        XCTAssertThrowsCode(try p.run(#"[{"op":"output.set","aspect":"5:4"}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"output.set","codec":"vp9"}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"output.set","fps":0}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"output.set"}]"#), .missingArgument)
    }

    func testOutputSetExportAspects() throws {
        var p = makeProject()
        XCTAssertEqual(p.export.exportAspects, ["16:9"])
        // Only the aspect changes and exportAspects was exactly [old aspect]: it follows.
        try p.run(#"[{"op":"output.set","aspect":"4:3"}]"#)
        XCTAssertEqual(p.export.aspect, "4:3")
        XCTAssertEqual(p.export.exportAspects, ["4:3"])
        XCTAssertEqual(p.export.resolution, [1440, 1080])
        // A list is stored in case order, whatever the input order.
        try p.run(#"[{"op":"output.set","exportAspects":["3:4","4:3"]}]"#)
        XCTAssertEqual(p.export.exportAspects, ["4:3", "3:4"])
        XCTAssertEqual(p.export.aspect, "4:3", "the stage aspect does not change")
        // Not exactly [aspect] any more: a new stage aspect leaves the list alone.
        try p.run(#"[{"op":"output.set","aspect":"3:4"}]"#)
        XCTAssertEqual(p.export.aspect, "3:4")
        XCTAssertEqual(p.export.exportAspects, ["4:3", "3:4"])
        XCTAssertEqual(p.export.resolution, [1080, 1440])
        // aspect and the list together: the list wins.
        try p.run(#"[{"op":"output.set","aspect":"1:1","exportAspects":["16:9"]}]"#)
        XCTAssertEqual(p.export.exportAspects, ["16:9"])
        // A single-element list that differs from the aspect does not follow.
        try p.run(#"[{"op":"output.set","aspect":"9:16"}]"#)
        XCTAssertEqual(p.export.exportAspects, ["16:9"])
        // Rules: non-empty, known, no duplicates; a failed op changes nothing.
        let before = p.export
        XCTAssertThrowsCode(try p.run(#"[{"op":"output.set","exportAspects":[]}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"output.set","exportAspects":["4:3","4:3"]}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"output.set","exportAspects":["4:3","5:4"]}]"#), .invalidValue)
        XCTAssertEqual(p.export, before)
        var bad = p
        bad.export.exportAspects = []
        XCTAssertThrowsCode(try bad.validate(), .invalidValue)
        bad.export.exportAspects = ["4:3", "4:3"]
        XCTAssertThrowsCode(try bad.validate(), .invalidValue)
    }

    func testOutputSetSourceAspect() throws {
        var p = makeProject()
        p.sources.screen.size = [3024, 1964]
        try p.apply(.outputSet(OutputSetOp(aspect: "source")))
        XCTAssertEqual(p.export.aspect, "source")
        XCTAssertEqual(p.export.exportAspects, ["source"])
        XCTAssertEqual(p.export.resolution, [1662, 1080])

        var portrait = makeProject()
        portrait.sources.screen.size = [1964, 3024]
        try portrait.apply(.outputSet(OutputSetOp(aspect: "source")))
        XCTAssertEqual(portrait.export.resolution, [1080, 1662])

        var unknown = makeProject()
        unknown.sources.screen.size = nil
        try unknown.apply(.outputSet(OutputSetOp(aspect: "source")))
        XCTAssertEqual(unknown.export.resolution, [1920, 1080])

        // Ordering puts "source" first.
        try p.apply(.outputSet(OutputSetOp(exportAspects: ["3:4", "source", "4:3"])))
        XCTAssertEqual(p.export.exportAspects, ["source", "4:3", "3:4"])

        // Valid as a per-aspect padding key.
        try p.apply(.styleSet(StyleSetOp(padding: 0.05, aspect: "source")))
        XCTAssertEqual(p.style.paddings["source"], 0.05)

        // Valid as a camera layout key when a camera source exists.
        p.sources.camera = CameraSource(file: "camera.mov", size: [1280, 720])
        try p.apply(.cameraSet(CameraSetOp(aspect: "source", center: [0.8, 0.8])))
        XCTAssertEqual(p.camera.layouts["source"]?.center, [0.8, 0.8])
    }

    func testOldProjectWithoutExportAspectsDecodes() throws {
        let old = #"{"codec":"h264","aspect":"9:16","resolution":[1080,1920],"fps":30}"#
        let e = try JSONDecoder().decode(ExportSettings.self, from: Data(old.utf8))
        XCTAssertEqual(e.exportAspects, ["9:16"])
        XCTAssertEqual(e.aspect, "9:16")
        // And it round-trips with the field.
        let again = try JSONDecoder().decode(ExportSettings.self, from: try JSONEncoder().encode(e))
        XCTAssertEqual(again, e)
        // A whole project: strip the field from a fresh encode.
        let p = makeProject()
        var obj = try JSONSerialization.jsonObject(with: try ProjectCoding.encoder().encode(p)) as! [String: Any]
        var ex = obj["export"] as! [String: Any]
        XCTAssertNotNil(ex["exportAspects"])
        ex.removeValue(forKey: "exportAspects")
        obj["export"] = ex
        let decoded = try ProjectCoding.decoder().decode(Project.self, from: try JSONSerialization.data(withJSONObject: obj))
        XCTAssertEqual(decoded.export.exportAspects, ["16:9"])
        XCTAssertEqual(decoded, p)
    }

    // MARK: cursor and style

    func testCursorAndStyle() throws {
        var p = makeProject()
        try p.run(#"[{"op":"cursor.set","smoothing":0.9,"size":2,"clickEffect":"pulse","visible":false}]"#)
        XCTAssertEqual(p.cursor, CursorSettings(visible: false, smoothing: 0.9, size: 2, clickEffect: .pulse))
        XCTAssertThrowsCode(try p.run(#"[{"op":"cursor.set","smoothing":2}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"cursor.set"}]"#), .missingArgument)
        try p.run(#"[{"op":"cursor.set","hideWhenIdle":false}]"#)
        XCTAssertFalse(p.cursor.hideWhenIdle)
        // Projects saved before the field existed decode with it on.
        let old = try JSONDecoder().decode(CursorSettings.self, from: Data(#"{"visible":true,"smoothing":0.6,"size":1.2,"clickEffect":"ripple"}"#.utf8))
        XCTAssertTrue(old.hideWhenIdle)

        try p.run(##"[{"op":"style.set","background":{"type":"solid","colors":["#112233"]},"padding":0.1,"cornerRadius":24,"shadow":{"radius":10}}]"##)
        XCTAssertEqual(p.style.background, .solid("#112233"))
        XCTAssertEqual(p.style.padding, 0.1)
        XCTAssertEqual(p.style.shadow.radius, 10)
        XCTAssertEqual(p.style.shadow.opacity, 0.4)
        XCTAssertThrowsCode(try p.run(#"[{"op":"style.set","padding":0.9}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"style.set","background":{"type":"solid","colors":["red"]}}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"style.set","background":{"type":"image","path":"/nope/missing.png"}}]"#), .imageNotFound)
    }

    // MARK: decoding

    func testStrictOpDecoding() throws {
        XCTAssertThrowsCode(try ops(#"[{"op":"edit.nope"}]"#), .invalidOp)
        XCTAssertThrowsCode(try ops(#"[{"time":1}]"#), .invalidOp)
        XCTAssertThrowsCode(try ops(#"[{"op":"edit.split","time":1,"sorce":true}]"#), .invalidOp)
        XCTAssertThrowsCode(try ops(#"[{"op":"edit.split"}]"#), .invalidOp)
        XCTAssertThrowsCode(try ops(#"[{"op":"edit.split","time":"soon"}]"#), .invalidOp)
        XCTAssertEqual(EditOp.knownNames.count, 24)
    }

    func testIdsAreStableAcrossEdits() throws {
        var p = makeProject(duration: 100)
        try p.run(#"[{"op":"edit.split","time":10},{"op":"edit.split","time":20}]"#)
        XCTAssertEqual(p.timeline.clips.map(\.id), ["c1", "c2", "c3"])
        try p.run(#"[{"op":"edit.delete-range","start":10,"end":20}]"#)
        XCTAssertEqual(p.timeline.clips.map(\.id), ["c1", "c3"])
        try p.run(#"[{"op":"edit.split","time":50}]"#)
        XCTAssertEqual(p.timeline.clips.map(\.id), ["c1", "c3", "c4"])
    }
}
