import LaochenCore
import LaochenIPC
@testable import LaochenStudioKit
import XCTest

@MainActor
final class MaskIPCTests: XCTestCase {
    private func makeHost() throws -> (AppModel, Router, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("laochen-mask-ipc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let pkgURL = dir.appendingPathComponent("Demo.laochen")
        let project = Project.make(name: "Demo", size: [1920, 1080], fps: 60, duration: 20)
        _ = try ProjectPackage.create(at: pkgURL, project: project)
        let host = AppModel()
        _ = try host.open(path: pkgURL.path)
        let router = Router(model: host, quit: {})
        return (host, router, dir)
    }

    func testMaskIPCRoundTripAndProjectDump() async throws {
        let (host, router, dir) = try makeHost()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Add first mask (mosaic)
        let add1 = await router.handle(IPCRequest(id: "1", method: "mask.add", params: [
            "start": 2, "end": 8, "rect": [0.6, 0.05, 0.3, 0.1], "style": "mosaic", "intensity": 0.7, "source": true
        ]))
        XCTAssertNil(add1.error, "\(String(describing: add1.error))")

        // Add overlapping second mask (blur)
        let add2 = await router.handle(IPCRequest(id: "2", method: "mask.add", params: [
            "start": 4, "end": 10, "rect": [0.05, 0.8, 0.25, 0.1], "style": "blur", "intensity": 0.5, "source": true
        ]))
        XCTAssertNil(add2.error, "\(String(describing: add2.error))")

        // List masks
        let list = await router.handle(IPCRequest(id: "3", method: "mask.list"))
        XCTAssertNil(list.error)
        let masks = list.result?["masks"]?.arrayValue ?? []
        XCTAssertEqual(masks.count, 2)

        // Update first mask
        let upd = await router.handle(IPCRequest(id: "4", method: "mask.update", params: [
            "id": "m1", "style": "blur", "intensity": 0.85, "rect": [0.55, 0.05, 0.35, 0.12]
        ]))
        XCTAssertNil(upd.error)
        XCTAssertEqual(try host.session(for: nil).project.masks.first { $0.id == "m1" }?.style, .blur)

        // project.dump includes masks
        let dump = await router.handle(IPCRequest(id: "5", method: "project.dump"))
        XCTAssertNil(dump.error)
        XCTAssertEqual(dump.result?["masks"]?.arrayValue?.count, 2)

        // Remove mask
        let rem = await router.handle(IPCRequest(id: "6", method: "mask.remove", params: ["id": "m2"]))
        XCTAssertNil(rem.error)
        XCTAssertEqual(try host.session(for: nil).project.masks.count, 1)

        // Undo restores removed mask
        let undo = await router.handle(IPCRequest(id: "7", method: "undo"))
        XCTAssertNil(undo.error)
        XCTAssertEqual(try host.session(for: nil).project.masks.count, 2)
    }

    func testTimelineMaskLaneOverlapsAndMoveResize() throws {
        var p = Project.make(name: "TL", size: [1920, 1080], fps: 60, duration: 20)
        p.masks = [
            MaskSegment(id: "m1", start: 2, end: 8, rect: [0.1, 0.1, 0.2, 0.2], style: .mosaic, intensity: 0.6),
            MaskSegment(id: "m2", start: 5, end: 11, rect: [0.6, 0.6, 0.2, 0.2], style: .blur, intensity: 0.5),
        ]
        let scene = TimelineScene.build(project: p, track: nil)
        XCTAssertEqual(scene.masks.count, 2)
        XCTAssertEqual(scene.masks[0].rowCount, 2)
        XCTAssertEqual(scene.masks[1].rowCount, 2)
        XCTAssertNotEqual(scene.masks[0].row, scene.masks[1].row)

        // Anchor & drag slot allow overlaps
        XCTAssertNotNil(scene.maskAnchor(at: 6))
        XCTAssertEqual(scene.newMaskSlot(from: 6, to: 9), 6...9)

        // Move & resize clamp only to source bounds, not neighboring masks
        let moveOps = try XCTUnwrap(TimelineScene.moveMaskOps(project: p, maskId: "m1", toTimelineStart: 6))
        _ = try p.apply(moveOps[0])
        XCTAssertEqual(p.masks.first { $0.id == "m1" }?.start, 6)

        let resizeOps = try XCTUnwrap(TimelineScene.resizeMaskOps(project: p, maskId: "m2", edge: .end, toTimeline: 15))
        _ = try p.apply(resizeOps[0])
        XCTAssertEqual(p.masks.first { $0.id == "m2" }?.end, 15)
    }

    func testExclusiveAuxTrackTogglesAndDynamicHeight() throws {
        var p = Project.make(name: "Aux", size: [1920, 1080], fps: 60, duration: 20)
        p.sources.camera = CameraSource(file: "camera.mov", size: [1280, 720], fps: 30)
        let collapsed = TimelineScene.build(project: p, track: nil)
        XCTAssertNil(collapsed.visibleAuxTrack)
        XCTAssertEqual(collapsed.height, TimelineMetrics.compactHeight)

        let withTilt = TimelineScene.build(project: p, track: nil, activeAuxTrack: .tilt)
        XCTAssertEqual(withTilt.visibleAuxTrack, .tilt)
        XCTAssertEqual(withTilt.height, TimelineMetrics.compactHeight + TimelineMetrics.auxRowExtra)

        let withMask = TimelineScene.build(project: p, track: nil, activeAuxTrack: .mask)
        XCTAssertEqual(withMask.visibleAuxTrack, .mask)
        XCTAssertEqual(withMask.height, TimelineMetrics.compactHeight + TimelineMetrics.auxRowExtra)

        let withCamera = TimelineScene.build(project: p, track: nil, activeAuxTrack: .camera)
        XCTAssertEqual(withCamera.visibleAuxTrack, .camera)
        XCTAssertEqual(withCamera.height, TimelineMetrics.compactHeight + TimelineMetrics.auxRowExtra)

        // EditorModel exclusivity and toggle-off
        let host = AppModel()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("laochen-aux-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pkgURL = dir.appendingPathComponent("Aux.laochen")
        let session = try ProjectPackage.create(at: pkgURL, project: p)
        let editor = EditorModel(session: try host.open(path: session.url.path), host: host)
        XCTAssertNil(editor.activeAuxTrack)
        XCTAssertFalse(editor.hasVisibleAuxTrack)
        editor.toggleAuxTrack(.tilt)
        XCTAssertEqual(editor.activeAuxTrack, .tilt)
        editor.toggleAuxTrack(.mask)
        XCTAssertEqual(editor.activeAuxTrack, .mask, "opening mask must close tilt")
        editor.toggleAuxTrack(.mask)
        XCTAssertNil(editor.activeAuxTrack, "clicking open track collapses all")
    }
}
