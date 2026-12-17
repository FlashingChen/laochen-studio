import XCTest
import LaochenCore
@testable import LaochenStudioKit

final class RecordingDefaultsTests: XCTestCase {
    private var suite: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        suiteName = "laochen-defaults-\(UUID().uuidString)"
        suite = UserDefaults(suiteName: suiteName)
        RecordingDefaults.remembering = true
    }

    override func tearDown() { suite.removePersistentDomain(forName: suiteName) }

    private func project(camera: Bool) -> Project {
        var p = Project.make(name: "R", size: [1920, 1080], fps: 60, duration: 10)
        if camera { p.sources.camera = CameraSource(file: "camera.mov", size: [1760, 1328], fps: 30) }
        return p
    }

    private func run(_ p: inout Project, _ json: String) throws {
        for op in try EditOp.decodeList(from: Data("{\"ops\": \(json)}".utf8)) { _ = try p.apply(op) }
    }

    func testNothingStoredGivesNoOps() {
        XCTAssertTrue(RecordingDefaults.load(suite).ops(for: project(camera: true)).isEmpty)
    }

    func testOnlyPersonEditsOfOutputAndCameraAreRemembered() throws {
        var p = project(camera: true)
        try run(&p, #"[{"op":"output.set","aspect":"3:4","exportAspects":["4:3","3:4"]},{"op":"camera.set","aspect":"3:4","center":[0.7,0.2],"size":0.3,"mirror":true,"roundness":0.5}]"#)
        RecordingDefaults.remember(after: [.cameraSet(CameraSetOp(mirror: true))], author: .agent, project: p, defaults: suite)
        XCTAssertNil(suite.data(forKey: RecordingDefaults.key), "agent edits are not remembered")
        RecordingDefaults.remember(after: [.styleSet(StyleSetOp(padding: 0.1))], author: .user, project: p, defaults: suite)
        XCTAssertNil(suite.data(forKey: RecordingDefaults.key), "other ops are not remembered")
        RecordingDefaults.remember(after: [.cameraSet(CameraSetOp(mirror: true))], author: .user, project: p, defaults: suite)
        let stored = RecordingDefaults.load(suite)
        XCTAssertEqual(stored.aspect, "3:4")
        XCTAssertEqual(stored.exportAspects, ["4:3", "3:4"])
        XCTAssertEqual(stored.layouts?["3:4"]?.size, 0.3)
        XCTAssertEqual(stored.mirror, true)
        XCTAssertEqual(stored.roundness, 0.5)

        // A new recording with a camera gets all of it; one without gets only the aspects.
        var withCamera = project(camera: true)
        for op in stored.ops(for: withCamera) { _ = try withCamera.apply(op) }
        XCTAssertEqual(withCamera.export.aspect, "3:4")
        XCTAssertEqual(withCamera.export.exportAspects, ["4:3", "3:4"])
        XCTAssertEqual(withCamera.camera.layouts["3:4"]?.center, [0.7, 0.2])
        XCTAssertTrue(withCamera.camera.mirror)
        XCTAssertEqual(withCamera.camera.roundness, 0.5)

        let without = project(camera: false)
        let ops = stored.ops(for: without)
        XCTAssertEqual(ops.count, 1)
        var copy = without
        for op in ops { _ = try copy.apply(op) }
        XCTAssertEqual(copy.export.aspect, "3:4")
    }

    func testProjectWithoutCameraNeverOverwritesCameraChoices() throws {
        var stored = RecordingDefaults()
        stored.mirror = true
        stored.roundness = 0.5
        let next = stored.updated(from: project(camera: false))
        XCTAssertEqual(next.mirror, true)
        XCTAssertEqual(next.roundness, 0.5)
    }

    func testUnknownAspectsInStoredValuesAreIgnored() {
        var stored = RecordingDefaults()
        stored.aspect = "5:7"
        stored.exportAspects = ["5:7"]
        XCTAssertTrue(stored.ops(for: project(camera: false)).isEmpty)
    }
}
