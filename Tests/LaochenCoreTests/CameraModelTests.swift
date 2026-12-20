import XCTest
@testable import LaochenCore

final class CameraModelTests: XCTestCase {
    private func projectWithCamera(duration: Double = 20) -> Project {
        var p = makeProject(duration: duration)
        p.sources.camera = CameraSource(file: "camera.mov", size: [1760, 1328], fps: 30)
        return p
    }

    func testOldProjectJSONDecodesWithDefaults() throws {
        let p = makeProject()
        var object = try JSONSerialization.jsonObject(with: ProjectCoding.encoder().encode(p)) as! [String: Any]
        object.removeValue(forKey: "camera")
        var counters = object["idCounters"] as! [String: Any]
        counters.removeValue(forKey: "camera")
        object["idCounters"] = counters
        let data = try JSONSerialization.data(withJSONObject: object)
        let old = try ProjectCoding.decoder().decode(Project.self, from: data)
        XCTAssertNil(old.sources.camera)
        XCTAssertEqual(old.camera, CameraSettings())
        XCTAssertEqual(old.camera.roundness, 0.34)
        XCTAssertFalse(old.camera.mirror)
        XCTAssertTrue(old.camera.border)
        XCTAssertTrue(old.camera.shrinkOnZoom)
        XCTAssertEqual(old.idCounters.camera, 0)
        try old.validate()
    }

    func testCameraSettingsBackwardCompatibleBorderAndShrinkOnZoom() throws {
        // Older JSON that has `camera` with only mirror/roundness still defaults border & shrinkOnZoom to true.
        let json = #"{"mirror":true,"roundness":0.25}"#
        let decoded = try ProjectCoding.decoder().decode(CameraSettings.self, from: Data(json.utf8))
        XCTAssertTrue(decoded.mirror)
        XCTAssertEqual(decoded.roundness, 0.25)
        XCTAssertTrue(decoded.border)
        XCTAssertTrue(decoded.shrinkOnZoom)

        var p = projectWithCamera()
        XCTAssertTrue(p.camera.border)
        XCTAssertTrue(p.camera.shrinkOnZoom)
        try p.run(#"[{"op":"camera.set","border":false,"shrinkOnZoom":false}]"#)
        XCTAssertFalse(p.camera.border)
        XCTAssertFalse(p.camera.shrinkOnZoom)
        let roundTripped = try ProjectCoding.decoder().decode(Project.self, from: ProjectCoding.encoder().encode(p))
        XCTAssertFalse(roundTripped.camera.border)
        XCTAssertFalse(roundTripped.camera.shrinkOnZoom)
        try p.run(#"[{"op":"camera.set","border":true}]"#)
        XCTAssertTrue(p.camera.border)
        XCTAssertFalse(p.camera.shrinkOnZoom, "toggling one leaves the other unchanged")
        try p.run(#"[{"op":"camera.set","shrinkOnZoom":true}]"#)
        XCTAssertTrue(p.camera.shrinkOnZoom)
    }

    func testCameraRoundTrips() throws {
        var p = projectWithCamera()
        try p.run(#"[{"op":"camera.add","start":2,"end":5},{"op":"camera.set","aspect":"3:4","center":[0.3,0.2],"size":0.3,"mirror":true}]"#)
        let back = try ProjectCoding.decoder().decode(Project.self, from: ProjectCoding.encoder().encode(p))
        XCTAssertEqual(back, p)
        XCTAssertEqual(back.camera.layouts["3:4"]?.center, [0.3, 0.2])
    }

    func testOpsFailWithoutCameraSource() throws {
        var p = makeProject()
        for json in [#"[{"op":"camera.add","start":1,"end":3}]"#, #"[{"op":"camera.set","mirror":true}]"#,
                     #"[{"op":"camera.remove","id":"cam1"}]"#, #"[{"op":"camera.update","id":"cam1","mode":"hidden"}]"#] {
            XCTAssertThrowsCode(try p.run(json), .notSupported)
        }
    }

    func testAddUpdateRemoveAndIds() throws {
        var p = projectWithCamera()
        try p.run(#"[{"op":"camera.add","start":8,"end":10,"mode":"hidden"},{"op":"camera.add","start":1,"end":3}]"#)
        XCTAssertEqual(p.camera.segments.map(\.id), ["cam2", "cam1"])
        XCTAssertEqual(p.camera.segments.map(\.start), [1, 8], "kept sorted by start")
        XCTAssertEqual(p.camera.segments[0].mode, .full, "mode defaults to full")
        try p.run(#"[{"op":"camera.update","id":"cam2","mode":"full","end":4}]"#)
        XCTAssertEqual(p.camera.segments.first { $0.id == "cam2" }?.end, 4)
        try p.run(#"[{"op":"camera.remove","id":"cam2"},{"op":"camera.add","start":12,"end":14}]"#)
        XCTAssertEqual(p.camera.segments.map(\.id), ["cam1", "cam3"], "ids are never reused")
        XCTAssertThrowsCode(try p.run(#"[{"op":"camera.remove","id":"cam9"}]"#), .cameraNotFound)
        XCTAssertThrowsCode(try p.run(#"[{"op":"camera.update","id":"cam1"}]"#), .missingArgument)
    }

    func testSegmentRules() throws {
        var p = projectWithCamera(duration: 10)
        try p.run(#"[{"op":"camera.add","start":2,"end":4}]"#)
        XCTAssertThrowsCode(try p.run(#"[{"op":"camera.add","start":3,"end":5}]"#), .cameraOverlap)
        try p.run(#"[{"op":"camera.add","start":4,"end":6}]"#)        // touching is fine
        XCTAssertThrowsCode(try p.run(#"[{"op":"camera.add","start":7,"end":7.1}]"#), .invalidRange)   // shorter than 0.2 s
        XCTAssertThrowsCode(try p.run(#"[{"op":"camera.add","start":7,"end":6}]"#), .invalidRange)
        XCTAssertThrowsCode(try p.run(#"[{"op":"camera.add","start":8,"end":11}]"#), .outOfRange)
        XCTAssertEqual(p.camera.segments.count, 2, "failed ops change nothing")
    }

    func testSourceTimeAndCuts() throws {
        var p = projectWithCamera(duration: 10)
        try p.run(#"[{"op":"edit.delete-range","start":0,"end":2}]"#)       // timeline 0 is now source 2
        try p.run(#"[{"op":"camera.add","start":1,"end":3}]"#)             // timeline times -> source 3...5
        XCTAssertEqual(p.camera.segments[0].start, 3, accuracy: 1e-9)
        try p.run(#"[{"op":"camera.add","start":6,"end":7,"source":true}]"#)
        XCTAssertEqual(p.camera.segments[1].start, 6)
        let listing = p.cameraListings
        XCTAssertEqual(listing[0].timelineStart ?? -1, 1, accuracy: 1e-9)
    }

    func testLayoutAndLookValidation() throws {
        var p = projectWithCamera()
        XCTAssertThrowsCode(try p.run(#"[{"op":"camera.set","size":0.9}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"camera.set","size":0.05}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"camera.set","center":[1.2,0.5]}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"camera.set","focus":[0.5]}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"camera.set","roundness":0.7}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"camera.set","aspect":"5:4","size":0.3}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"camera.set"}]"#), .missingArgument)
        XCTAssertThrowsCode(try p.run(#"[{"op":"camera.set","aspect":"3:4"}]"#), .missingArgument)
        XCTAssertThrowsCode(try p.run(#"[{"op":"camera.set","bogus":1}]"#), .invalidOp)
        // The layout goes to the given aspect, else to the project's current one.
        try p.run(#"[{"op":"camera.set","aspect":"4:3","size":0.3},{"op":"camera.set","center":[0.5,0.2]}]"#)
        XCTAssertEqual(p.camera.layouts["4:3"]?.size, 0.3)
        XCTAssertEqual(p.camera.layouts[p.export.aspect]?.center, [0.5, 0.2])
        try p.run(#"[{"op":"camera.set","aspect":"4:3","reset":true,"mirror":true}]"#)
        XCTAssertNil(p.camera.layouts["4:3"])
        XCTAssertTrue(p.camera.mirror)
    }

    func testValidationRejectsCameraWithoutSource() throws {
        var p = makeProject()
        p.camera.segments = [CameraSegment(id: "cam1", start: 1, end: 2)]
        XCTAssertThrowsCode(try p.validate(), .invalidProject)
    }

    func testTracksAndInfoReportCamera() throws {
        var p = projectWithCamera()
        try p.run(#"[{"op":"camera.add","start":1,"end":3}]"#)
        let dir = try makeTempDirectory()
        let pkg = try ProjectPackage.create(at: dir.appendingPathComponent("A.laochen"), project: p)
        XCTAssertNil(pkg.tracks(for: p).camera, "file missing on disk -> null")
        FileManager.default.createFile(atPath: pkg.url.appendingPathComponent("camera.mov").path, contents: Data([0]))
        XCTAssertNotNil(pkg.tracks(for: p).camera)
        XCTAssertEqual(p.cameraList.segments.count, 1)
        XCTAssertEqual(p.cameraList.source?.size, [1760, 1328])
    }
}

final class PaddingPerAspectTests: XCTestCase {
    func testEffectivePadding() {
        var s = StyleSettings()
        XCTAssertEqual(s.effectivePadding(aspect: "16:9"), 0.08)
        XCTAssertEqual(s.effectivePadding(aspect: "3:4"), 0.008)
        XCTAssertEqual(s.effectivePadding(aspect: nil), 0.08)
        s.paddings["3:4"] = 0.05; s.paddings["1:1"] = 0.1
        XCTAssertEqual(s.effectivePadding(aspect: "3:4"), 0.05)
        XCTAssertEqual(s.effectivePadding(aspect: "1:1"), 0.1)
        XCTAssertEqual(s.effectivePadding(aspect: "4:3"), 0.08)
    }

    func testOldStyleDecodesWithoutPaddings() throws {
        let json = ##"{"background":{"type":"solid","colors":["#000000"]},"padding":0.1,"cornerRadius":16,"shadow":{"radius":40,"opacity":0.4,"offsetY":20}}"##
        let s = try JSONDecoder().decode(StyleSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.paddings, [:])
        XCTAssertEqual(s.effectivePadding(aspect: "16:9"), 0.1)
    }

    func testStyleSetPaddingRouting() throws {
        var p = makeProject()
        // Stage on 16:9 without an entry: the shared value.
        try p.run(#"[{"op":"style.set","padding":0.1}]"#)
        XCTAssertEqual(p.style.padding, 0.1); XCTAssertTrue(p.style.paddings.isEmpty)
        // With an aspect: that aspect's entry.
        try p.run(#"[{"op":"style.set","padding":0.02,"aspect":"4:3"}]"#)
        XCTAssertEqual(p.style.paddings["4:3"], 0.02); XCTAssertEqual(p.style.padding, 0.1)
        // Stage on 3:4: its entry, shared value untouched.
        try p.run(#"[{"op":"output.set","aspect":"3:4"},{"op":"style.set","padding":0.03}]"#)
        XCTAssertEqual(p.style.paddings["3:4"], 0.03); XCTAssertEqual(p.style.padding, 0.1)
        // Stage on an aspect that has an entry.
        try p.run(#"[{"op":"output.set","aspect":"4:3"},{"op":"style.set","padding":0.04}]"#)
        XCTAssertEqual(p.style.paddings["4:3"], 0.04)
        XCTAssertThrowsCode(try p.run(#"[{"op":"style.set","padding":0.04,"aspect":"5:4"}]"#), .invalidValue)
        XCTAssertThrowsCode(try p.run(#"[{"op":"style.set","aspect":"4:3","cornerRadius":3}]"#), .missingArgument)
        XCTAssertThrowsCode(try p.run(#"[{"op":"style.set","padding":0.9,"aspect":"4:3"}]"#), .invalidValue)
    }
}
