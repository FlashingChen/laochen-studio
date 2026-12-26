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

    func testEditorAddsAndSelectsConcurrentMasks() throws {
        let (host, _, dir) = try makeHost()
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = try host.session(for: nil)
        let editor = EditorModel(session: session, host: host)
        for _ in 0..<3 { editor.addMask(over: 2...8) }
        let masks = session.project.masks
        XCTAssertEqual(masks.count, 3)
        XCTAssertEqual(Set(masks.map(\.id)).count, 3)
        XCTAssertEqual(Set(masks.map { $0.rect[0] }).count, 3)
        editor.selectMask(masks[0].id)
        XCTAssertEqual(editor.selectedMaskId, masks[0].id)
        editor.removeMask(masks[1].id)
        XCTAssertEqual(session.project.masks.count, 2)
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

    func testMultiSelectAuxTracksAndDynamicHeight() throws {
        var p = Project.make(name: "Aux", size: [1920, 1080], fps: 60, duration: 20)
        p.sources.camera = CameraSource(file: "camera.mov", size: [1280, 720], fps: 30)

        // Default: all 3 collapsed
        let collapsed = TimelineScene.build(project: p, track: nil)
        XCTAssertTrue(collapsed.orderedVisibleAuxTracks.isEmpty)
        XCTAssertEqual(collapsed.height, TimelineMetrics.compactHeight)

        // Single track: tilt
        let withTilt = TimelineScene.build(project: p, track: nil, visibleAuxTracks: [.tilt])
        XCTAssertEqual(withTilt.orderedVisibleAuxTracks, [.tilt])
        XCTAssertEqual(withTilt.auxRowY(for: .tilt), TimelineMetrics.auxY)
        XCTAssertNil(withTilt.auxRowY(for: .mask))
        XCTAssertEqual(withTilt.height, TimelineMetrics.compactHeight + TimelineMetrics.auxRowExtra)

        // Two tracks: tilt + mask shown simultaneously in fixed order
        let withTiltAndMask = TimelineScene.build(project: p, track: nil, visibleAuxTracks: [.mask, .tilt])
        XCTAssertEqual(withTiltAndMask.orderedVisibleAuxTracks, [.tilt, .mask])
        XCTAssertEqual(withTiltAndMask.auxRowY(for: .tilt), TimelineMetrics.auxY)
        XCTAssertEqual(withTiltAndMask.auxRowY(for: .mask), TimelineMetrics.auxY + TimelineMetrics.auxRowExtra)
        XCTAssertEqual(withTiltAndMask.height, TimelineMetrics.compactHeight + 2 * TimelineMetrics.auxRowExtra)

        // All 3 tracks open simultaneously
        let withAll = TimelineScene.build(project: p, track: nil, visibleAuxTracks: [.camera, .mask, .tilt])
        XCTAssertEqual(withAll.orderedVisibleAuxTracks, [.tilt, .mask, .camera])
        XCTAssertEqual(withAll.auxRowY(for: .camera), TimelineMetrics.auxY + 2 * TimelineMetrics.auxRowExtra)
        XCTAssertEqual(withAll.height, TimelineMetrics.compactHeight + 3 * TimelineMetrics.auxRowExtra)

        // EditorModel multi-select toggling and unchecking
        let host = AppModel()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("laochen-aux-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pkgURL = dir.appendingPathComponent("Aux.laochen")
        let session = try ProjectPackage.create(at: pkgURL, project: p)
        let editor = EditorModel(session: try host.open(path: session.url.path), host: host)
        XCTAssertTrue(editor.visibleAuxTracks.isEmpty)
        XCTAssertEqual(editor.visibleAuxTrackCount, 0)
        editor.toggleAuxTrack(.tilt)
        XCTAssertEqual(editor.visibleAuxTracks, [.tilt])
        editor.toggleAuxTrack(.mask)
        XCTAssertEqual(editor.visibleAuxTracks, [.tilt, .mask], "opening mask keeps tilt open")
        XCTAssertEqual(editor.visibleAuxTrackCount, 2)
        editor.toggleAuxTrack(.camera)
        XCTAssertEqual(editor.visibleAuxTracks, [.tilt, .mask, .camera])
        XCTAssertEqual(editor.visibleAuxTrackCount, 3)
        editor.toggleAuxTrack(.tilt)
        XCTAssertEqual(editor.visibleAuxTracks, [.mask, .camera], "unchecking tilt keeps others open")
        editor.toggleAuxTrack(.mask)
        editor.toggleAuxTrack(.camera)
        XCTAssertTrue(editor.visibleAuxTracks.isEmpty)
    }

    func testMaskKeyframeIPCRoundTrip() async throws {
        let (host, router, dir) = try makeHost()
        defer { try? FileManager.default.removeItem(at: dir) }

        let add = await router.handle(IPCRequest(id: "1", method: "mask.add", params: [
            "start": 2, "end": 8,
            "rect": [0.1, 0.1, 0.2, 0.1],
            "endRect": [0.6, 0.7, 0.2, 0.1],
            "style": "blur", "intensity": 0.7, "source": true
        ]))
        XCTAssertNil(add.error, "\(String(describing: add.error))")

        let list1 = await router.handle(IPCRequest(id: "2", method: "mask.list"))
        XCTAssertNil(list1.error)
        let firstMask = try XCTUnwrap(list1.result?["masks"]?.arrayValue?.first)
        XCTAssertEqual(firstMask["keyframes"]?.arrayValue?.count, 2)

        let upd = await router.handle(IPCRequest(id: "3", method: "mask.update", params: [
            "id": "m1",
            "keyframes": [
                ["time": 2, "rect": [0.1, 0.1, 0.2, 0.1]],
                ["time": 5, "rect": [0.4, 0.3, 0.2, 0.1]],
                ["time": 8, "rect": [0.7, 0.6, 0.2, 0.1]],
            ],
            "source": true
        ]))
        XCTAssertNil(upd.error, "\(String(describing: upd.error))")
        XCTAssertEqual(try host.session(for: nil).project.masks.first?.keyframes?.count, 3)

        let clear = await router.handle(IPCRequest(id: "4", method: "mask.update", params: [
            "id": "m1", "clearKeyframes": true
        ]))
        XCTAssertNil(clear.error, "\(String(describing: clear.error))")
        XCTAssertNil(try host.session(for: nil).project.masks.first?.keyframes)
    }

    func testAuxTracksAutoExpandForExistingSegmentsOnly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("laochen-aux-auto-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var p = Project.make(name: "Existing", size: [1920, 1080], fps: 60, duration: 20)
        p.sources.camera = CameraSource(file: "camera.mov", size: [1280, 720], fps: 30)
        p.tiltSegments = [TiltSegment(id: "t1", start: 1, end: 4, rotateX: 8, rotateY: -6, rotateZ: 0)]
        p.masks = [MaskSegment(id: "m1", start: 2, end: 6, rect: [0.1, 0.1, 0.2, 0.2])]
        // No camera segments -> camera lane stays collapsed.

        let pkgURL = dir.appendingPathComponent("Existing.laochen")
        let session = try ProjectPackage.create(at: pkgURL, project: p)
        let host = AppModel()
        let editor = EditorModel(session: try host.open(path: session.url.path), host: host)

        XCTAssertEqual(editor.visibleAuxTracks, [.tilt, .mask])
        XCTAssertEqual(editor.visibleAuxTrackCount, 2)

        // User can still freely toggle any track off and on.
        editor.toggleAuxTrack(.tilt)
        XCTAssertEqual(editor.visibleAuxTracks, [.mask])
        editor.toggleAuxTrack(.camera)
        XCTAssertEqual(editor.visibleAuxTracks, [.mask, .camera])
    }
}
