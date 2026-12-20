import CoreGraphics
import LaochenCore
import LaochenRender
@testable import LaochenStudioKit
import XCTest

/// The webcam in the editor. Geometry (CameraStage), the lane (TimelineScene, CameraLane) and the model.
private func cameraProject(aspect: String = "3:4", layouts: [String: CameraLayout] = [:], mirror: Bool = false,
                           cameraSize: [Int] = [1760, 1328], duration: Double = 20, withCamera: Bool = true,
                           segments: [CameraSegment]? = nil) throws -> Project {
    var p = Project.make(name: "C", size: [1920, 1080], fps: 30, duration: duration)
    if withCamera {
        p.sources.camera = CameraSource(file: "camera.mov", size: cameraSize, fps: 30)
        p.camera = CameraSettings(segments: segments ?? [CameraSegment(id: "cam1", start: 3, end: 7, mode: .full),
                                                         CameraSegment(id: "cam2", start: 9, end: 10.5, mode: .hidden)],
                                  layouts: layouts, mirror: mirror)
    }
    try p.apply(.outputSet(OutputSetOp(aspect: aspect)))
    return p
}

private func ops(_ json: String) throws -> [EditOp] { try EditOp.decodeList(from: Data("{\"ops\": \(json)}".utf8)) }

// MARK: - Geometry

final class CameraStageTests: XCTestCase {
    private let stages: [(String, CGSize)] = [("4:3", CGSize(width: 720, height: 540)), ("3:4", CGSize(width: 540, height: 720)),
                                              ("16:9", CGSize(width: 960, height: 540))]

    private func camera(_ p: Project, _ size: CGSize) throws -> CameraStage {
        try XCTUnwrap(CameraStage(stage: StageLayout(size: size, project: p), project: p))
    }

    private func setting(_ ops: [EditOp]) throws -> CameraSetOp {
        guard case .cameraSet(let s)? = ops.first else { throw XCTSkip("not a camera.set") }
        return s
    }

    func testNoCameraNoStage() throws {
        let p = try cameraProject(withCamera: false)
        XCTAssertNil(CameraStage(stage: StageLayout(size: CGSize(width: 540, height: 720), project: p), project: p))
    }

    /// The handles are computed from the renderer's own rules: the rectangle the composer draws, in stage points.
    func testHandleRectsEqualTheDrawnRects() throws {
        let layouts: [CameraLayout?] = [nil, CameraLayout(center: [0.3, 0.4], size: 0.3)]
        for (aspect, size) in stages {
            for layout in layouts {
                let p = try cameraProject(aspect: aspect, layouts: layout.map { [aspect: $0] } ?? [:], mirror: true)
                let cam = try camera(p, size)
                let composer = FrameComposer(project: p, cursor: nil)
                for scale in [1.0, 2.0] {
                    let canvas = CanvasSize(width: Int(size.width * scale), height: Int(size.height * scale))
                    func drawn(_ t: Double) throws -> WebcamPose {
                        let d = try composer.compose(timelineTime: t, canvas: canvas, sourceSize: CGSize(width: 1920, height: 1080),
                                                     cameraSize: CGSize(width: 1760, height: 1328), shutter: 0)
                        return try XCTUnwrap(d.webcam, "\(aspect) t=\(t)").pose
                    }
                    let w = try drawn(1)   // small window
                    let r = cam.windowRect
                    XCTAssertEqual(Double(r.minX) * scale, w.rect.x, accuracy: 1e-6, "\(aspect) window x")
                    XCTAssertEqual(Double(r.minY) * scale, w.rect.y, accuracy: 1e-6, "\(aspect) window y")
                    XCTAssertEqual(Double(r.width) * scale, w.rect.width, accuracy: 1e-6, "\(aspect) window w")
                    XCTAssertEqual(Double(r.height) * scale, w.rect.height, accuracy: 1e-6)
                    XCTAssertEqual(Double(cam.windowRadius) * scale, w.cornerRadius, accuracy: 1e-6, "\(aspect) radius")
                    let f = try drawn(5)   // settled full
                    let fr = cam.fullRect
                    XCTAssertEqual(Double(fr.minX) * scale, f.rect.x, accuracy: 1e-6, "\(aspect) full x")
                    XCTAssertEqual(Double(fr.minY) * scale, f.rect.y, accuracy: 1e-6, "\(aspect) full y")
                    XCTAssertEqual(Double(fr.width) * scale, f.rect.width, accuracy: 1e-6)
                    XCTAssertEqual(Double(fr.height) * scale, f.rect.height, accuracy: 1e-6)
                    XCTAssertEqual(cam.fullCrop.x, f.crop.x, accuracy: 1e-9)
                    XCTAssertEqual(cam.fullCrop.height, f.crop.height, accuracy: 1e-9)
                }
            }
        }
    }

    func testInteractionFollowsTheState() throws {
        let p = try cameraProject()
        let cam = try camera(p, CGSize(width: 540, height: 720))
        XCTAssertEqual(cam.interaction(atTimeline: 1), .window)
        XCTAssertEqual(cam.interaction(atTimeline: 5), .full)
        XCTAssertEqual(cam.interaction(atTimeline: 3.3), .transition)
        XCTAssertEqual(cam.interaction(atTimeline: 9.7), .none, "hidden: not a target")
        XCTAssertEqual(cam.interaction(atTimeline: 9.05), .none, "fading out already")
        XCTAssertEqual(cam.interaction(atTimeline: 15), .window)
        XCTAssertEqual(cam.rect(atTimeline: 1), cam.windowRect)
    }

    func testGripsSitOnTheRoundedOutline() throws {
        let cam = try camera(try cameraProject(), CGSize(width: 540, height: 720))
        let r = cam.windowRect, radius = cam.windowRadius
        for c in CameraStage.Corner.allCases {
            let g = cam.gripCenter(c, in: r, radius: radius)
            XCTAssertTrue(r.insetBy(dx: -0.001, dy: -0.001).contains(g))
            let corner = CameraStage.cornerPoint(c, of: r)
            let d = hypot(g.x - corner.x, g.y - corner.y)
            XCTAssertEqual(d, Double(radius) * (2.0.squareRoot() - 1), accuracy: 1e-6, "on the arc, not at the square corner")
        }
    }

    // MARK: Drag

    func testMoveFollowsThePointerAndStaysOnTheCanvas() throws {
        let p = try cameraProject()
        let cam = try camera(p, CGSize(width: 540, height: 720))
        let start = cam.windowRect
        let m = cam.moved(start, by: CGSize(width: -100, height: 80), snap: false)
        XCTAssertEqual(m.rect.minX, start.minX - 100, accuracy: 1e-9)
        XCTAssertEqual(m.rect.minY, start.minY + 80, accuracy: 1e-9)
        XCTAssertEqual(m.rect.width, start.width)
        XCTAssertTrue(m.guides.isEmpty)
        let far = cam.moved(start, by: CGSize(width: -9999, height: -9999), snap: false).rect
        XCTAssertEqual(far.minX, 0); XCTAssertEqual(far.minY, 0)
        let far2 = cam.moved(start, by: CGSize(width: 9999, height: 9999), snap: false).rect
        XCTAssertEqual(far2.maxX, 540, accuracy: 1e-9); XCTAssertEqual(far2.maxY, 720, accuracy: 1e-9)
    }

    func testMoveSnapsToCardEdgesAndCanvasCenter() throws {
        let p = try cameraProject()
        let stage = StageLayout(size: CGSize(width: 540, height: 720), project: p)
        let cam = try XCTUnwrap(CameraStage(stage: stage, project: p))
        let card = stage.cardRect
        let start = cam.windowRect
        // Left edge 3 pt from the card's left edge: snaps onto it.
        let toLeft = card.minX - start.minX + 3
        let l = cam.moved(start, by: CGSize(width: toLeft, height: 0), snap: true)
        XCTAssertEqual(l.rect.minX, card.minX, accuracy: 1e-9)
        XCTAssertEqual(l.guides.x ?? -1, Double(card.minX), accuracy: 1e-9)
        // Right edge 4 pt short of the card's right edge.
        let toRight = card.maxX - start.maxX - 4
        let r = cam.moved(start, by: CGSize(width: toRight, height: 0), snap: true)
        XCTAssertEqual(r.rect.maxX, card.maxX, accuracy: 1e-9)
        // Center 5 pt from the canvas center.
        let toCenter = 270 - start.midX - 5
        let c = cam.moved(start, by: CGSize(width: toCenter, height: 0), snap: true)
        XCTAssertEqual(c.rect.midX, 270, accuracy: 1e-9)
        let cy = cam.moved(start, by: CGSize(width: 0, height: 360 - start.midY + 5), snap: true)
        XCTAssertEqual(cy.rect.midY, 360, accuracy: 1e-9)
        XCTAssertEqual(cy.guides.y ?? -1, 360, accuracy: 1e-9)
        // Light: 12 pt away does not snap. Option (snap off) never snaps.
        let far = cam.moved(start, by: CGSize(width: toLeft + 12, height: 0), snap: true)
        XCTAssertEqual(far.rect.minX, card.minX + 15, accuracy: 1e-9)
        XCTAssertTrue(far.guides.isEmpty)
        XCTAssertEqual(cam.moved(start, by: CGSize(width: toLeft, height: 0), snap: false).rect.minX, card.minX + 3, accuracy: 1e-9)
    }

    func testMoveOpsWriteOnlyTheStageAspect() throws {
        var p = try cameraProject(aspect: "3:4")
        let cam = try camera(p, CGSize(width: 540, height: 720))
        let before43 = try camera(try cameraProject(aspect: "4:3"), CGSize(width: 720, height: 540)).windowRect
        let r = cam.moveOps(from: cam.windowRect, translation: CGSize(width: -120, height: 40), snap: false)
        let set = try setting(r.ops)
        XCTAssertEqual(set.aspect, "3:4")
        XCTAssertNil(set.size)
        for o in r.ops { try p.apply(o) }
        XCTAssertNotNil(p.camera.layouts["3:4"]?.center)
        XCTAssertNil(p.camera.layouts["4:3"], "the other aspect keeps its own place")
        // The window the 3:4 stage now shows is where it was dragged.
        let moved = try camera(p, CGSize(width: 540, height: 720)).windowRect
        XCTAssertEqual(moved.minX, cam.windowRect.minX - 120, accuracy: 0.5)
        // The 4:3 stage is untouched.
        let after43 = try camera(try {
            var q = p; try q.apply(.outputSet(OutputSetOp(aspect: "4:3"))); return q
        }(), CGSize(width: 720, height: 540)).windowRect
        XCTAssertEqual(after43, before43)
        try p.validate()
    }

    func testCornerResizeKeepsTheOppositeCornerAndTheSquare() throws {
        let cam = try camera(try cameraProject(), CGSize(width: 540, height: 720))
        let s = cam.windowRect
        let side = s.width
        // Dragging the bottom-left corner outward: top-right stays.
        let r = cam.resized(s, corner: .bottomLeft, translation: CGSize(width: -30, height: 20))
        XCTAssertEqual(r.maxX, s.maxX, accuracy: 1e-9); XCTAssertEqual(r.minY, s.minY, accuracy: 1e-9)
        XCTAssertEqual(r.width, r.height, accuracy: 1e-9)
        XCTAssertEqual(r.width, side + 30, accuracy: 1e-9, "the larger travel decides")
        // Top-left, inward: shrinks toward the bottom-right corner.
        let t = cam.resized(s, corner: .topLeft, translation: CGSize(width: 20, height: 10))
        XCTAssertEqual(t.maxX, s.maxX, accuracy: 1e-9); XCTAssertEqual(t.maxY, s.maxY, accuracy: 1e-9)
        XCTAssertEqual(t.width, side - 10, accuracy: 1e-9)
        // Limits: 0.1...0.6 of the short side, and the canvas.
        let tiny = cam.resized(s, corner: .topLeft, translation: CGSize(width: 9999, height: 9999))
        XCTAssertEqual(tiny.width, 0.1 * 540, accuracy: 1e-9)
        let huge = cam.resized(s, corner: .bottomLeft, translation: CGSize(width: -9999, height: 0))
        XCTAssertLessThanOrEqual(huge.width, 0.6 * 540 + 1e-9)
        XCTAssertGreaterThanOrEqual(huge.minX, 0)
        let edge = cam.resized(s, corner: .bottomRight, translation: CGSize(width: 9999, height: 9999))
        XCTAssertLessThanOrEqual(edge.maxX, 540 + 1e-9)
        XCTAssertLessThanOrEqual(edge.maxY, 720 + 1e-9)
    }

    func testResizeOpsCarrySizeAndCenterForTheAspect() throws {
        var p = try cameraProject(aspect: "3:4")
        let cam = try camera(p, CGSize(width: 540, height: 720))
        let o = cam.resizeOps(from: cam.windowRect, corner: .bottomLeft, translation: CGSize(width: -54, height: 0))
        let set = try setting(o)
        XCTAssertEqual(set.aspect, "3:4")
        XCTAssertEqual(set.size ?? 0, 0.27 + 0.1, accuracy: 1e-3)
        for x in o { try p.apply(x) }
        let after = try camera(p, CGSize(width: 540, height: 720)).windowRect
        XCTAssertEqual(after.width, cam.windowRect.width + 54, accuracy: 0.5)
        XCTAssertEqual(after.maxX, cam.windowRect.maxX, accuracy: 0.5, "the opposite corner stayed")
        XCTAssertEqual(after.minY, cam.windowRect.minY, accuracy: 0.5)
    }

    // MARK: Focus

    func testFocusDragMovesTheCropTheOtherWay() throws {
        // 16:9 stage, 4:3 camera: the full picture is the canvas, cropped top and bottom.
        let p = try cameraProject(aspect: "16:9")
        let cam = try camera(p, CGSize(width: 960, height: 540))
        XCTAssertTrue(cam.fullCanMoveFocus)
        let crop = cam.fullCrop
        let down = try XCTUnwrap(cam.focusOps(startFocus: crop.center, translation: CGSize(width: 0, height: 50)))
        let f = try XCTUnwrap(try setting(down).focus)
        XCTAssertEqual(f[0], 0.5, accuracy: 1e-9, "nothing to move sideways")
        XCTAssertEqual(f[1], 0.5 - 50 * crop.height / 540, accuracy: 1e-3)
        let far = try XCTUnwrap(cam.focusOps(startFocus: crop.center, translation: CGSize(width: 0, height: -9999)))
        XCTAssertEqual(try XCTUnwrap(setting(far).focus)[1], 1 - crop.height / 2, accuracy: 1e-3, "kept inside the picture")
        var q = p
        for o in down { try q.apply(o) }
        XCTAssertEqual(q.camera.layouts["16:9"]?.focus?[1] ?? 0, f[1], accuracy: 1e-9)
        try q.validate()
    }

    func testFocusDragFlipsSidewaysWhenMirrored() throws {
        // 4:3 stage, 16:9 camera: cropped left and right.
        for mirror in [false, true] {
            let p = try cameraProject(aspect: "4:3", mirror: mirror, cameraSize: [1920, 1080])
            let cam = try camera(p, CGSize(width: 720, height: 540))
            let crop = cam.fullCrop
            XCTAssertEqual(crop.width, 0.75, accuracy: 1e-6)
            let o = try XCTUnwrap(cam.focusOps(startFocus: crop.center, translation: CGSize(width: 40, height: 0)))
            let fx = try XCTUnwrap(setting(o).focus)[0]
            let expected = 0.5 - (mirror ? -1 : 1) * 40 * 0.75 / 720
            XCTAssertEqual(fx, expected, accuracy: 1e-3, "mirror \(mirror)")
        }
    }

    func testNoFocusDragWithoutSlack() throws {
        for (aspect, size) in [("3:4", CGSize(width: 540, height: 720)), ("4:3", CGSize(width: 720, height: 540))] {
            let cam = try camera(try cameraProject(aspect: aspect), size)
            XCTAssertFalse(cam.fullCanMoveFocus, aspect)
            XCTAssertNil(cam.focusOps(startFocus: Vec2(0.5, 0.5), translation: CGSize(width: 30, height: 30)))
        }
    }
}

// MARK: - Lane

final class CameraLaneTests: XCTestCase {
    private func scene(_ p: Project) -> TimelineScene { TimelineScene.build(project: p, track: nil) }
    private func viewport(_ s: TimelineScene) -> TimelineViewport { TimelineViewport(width: 1296, duration: s.duration) }
    private let laneY = TimelineMetrics.cameraY + TimelineMetrics.cameraH / 2

    func testLaneExistsOnlyWithACamera() throws {
        let withCam = scene(try cameraProject())
        XCTAssertTrue(withCam.hasCamera)
        XCTAssertEqual(withCam.cameras.map(\.id), ["cam1", "cam2"])
        XCTAssertEqual(withCam.height, TimelineMetrics.height + TimelineMetrics.cameraRowExtra)
        let none = scene(try cameraProject(withCamera: false))
        XCTAssertFalse(none.hasCamera)
        XCTAssertTrue(none.cameras.isEmpty)
        XCTAssertEqual(none.height, TimelineMetrics.height, "the timeline is exactly as tall as before")
        XCTAssertGreaterThan(TimelineMetrics.cameraY, TimelineMetrics.markerCenterY, "the camera lane sits under the keyframe row")
        XCTAssertLessThanOrEqual(TimelineMetrics.cameraY + TimelineMetrics.cameraH, withCam.height)
        let v = viewport(none)
        XCTAssertEqual(none.hit(at: CGPoint(x: v.x(5), y: laneY), viewport: v), .empty, "no lane, no camera hits")
        XCTAssertNil(none.newCameraSlot(at: 5))
    }

    func testHitTesting() throws {
        let s = scene(try cameraProject())
        let v = viewport(s)
        func hit(_ t: Double, dx: Double = 0, y: Double? = nil) -> TimelineHit { s.hit(at: CGPoint(x: v.x(t) + dx, y: y ?? laneY), viewport: v) }
        XCTAssertEqual(hit(5), .cameraBody("cam1"))
        XCTAssertEqual(hit(3), .cameraEdge("cam1", .start))
        XCTAssertEqual(hit(7), .cameraEdge("cam1", .end))
        XCTAssertEqual(hit(3, dx: 5), .cameraEdge("cam1", .start))
        XCTAssertEqual(hit(9.75), .cameraBody("cam2"))
        XCTAssertEqual(hit(12), .cameraLane)
        XCTAssertEqual(hit(1), .cameraLane)
        XCTAssertEqual(hit(5, y: TimelineMetrics.markerCenterY), .tiltLane, "the keyframe row is still above")
        XCTAssertEqual(hit(5, y: TimelineMetrics.zoomY + 10), .zoomLane)
        XCTAssertEqual(hit(21), .empty, "past the end of the timeline")
    }

    func testGhostSlot() throws {
        let s = scene(try cameraProject())
        XCTAssertEqual(s.newCameraSlot(at: 12), 12...15, "3 s from the click")
        XCTAssertEqual(s.newCameraSlot(at: 8), 7...9, "shortened to the free stretch between two segments")
        XCTAssertEqual(s.newCameraSlot(at: 19), 17...20, "slid left to fit before the end")
        XCTAssertNil(s.newCameraSlot(at: 5), "on a segment")
        XCTAssertEqual(s.newCameraSlot(from: 11, to: 14), 11...14)
        XCTAssertEqual(s.newCameraSlot(from: 11, to: 2), 10.5...11, "a drag stops at the neighbour")
        XCTAssertNil(s.newCameraSlot(from: 8, to: 8.1), "too short")
        let tight = scene(try cameraProject(segments: [CameraSegment(id: "cam1", start: 2, end: 8, mode: .full),
                                                       CameraSegment(id: "cam2", start: 8.2, end: 12, mode: .full)]))
        XCTAssertNil(tight.newCameraSlot(at: 8.1), "no room for the shortest segment")
    }

    // MARK: Ops next to neighbours, cuts and speed

    private func apply(_ p: Project, _ ops: [EditOp]?, file: StaticString = #filePath, line: UInt = #line) throws -> Project {
        var q = p
        for o in try XCTUnwrap(ops, file: file, line: line) { try q.apply(o) }
        try q.validate()
        return q
    }

    func testAddStopsAtNeighbours() throws {
        let p = try cameraProject()
        let q = try apply(p, CameraLane.addOps(project: p, slot: 12...15))
        XCTAssertEqual(q.camera.segments.map(\.id), ["cam1", "cam2", "cam3"])
        XCTAssertEqual(q.camera.segments.last?.mode, .full)
        XCTAssertEqual(q.camera.segments.last?.start ?? 0, 12, accuracy: 1e-9)
        // A slot that runs into the next segment is cut down to the gap.
        let r = try apply(p, CameraLane.addOps(project: p, slot: 7.5...12))
        XCTAssertEqual(r.camera.segments.first { $0.id == "cam3" }?.end ?? 0, 9, accuracy: 1e-9)
        // Starting inside a segment: nothing, never an error.
        XCTAssertNil(CameraLane.addOps(project: p, slot: 5...8))
    }

    func testAddAcrossACutAndNextToHiddenSegments() throws {
        var p = try cameraProject(segments: [CameraSegment(id: "cam1", start: 3, end: 5, mode: .full)])
        try p.apply(.deleteRange(DeleteRangeOp(start: 12, end: 14, source: true, ripple: true)))
        // Timeline 11...14 is source 11...16: it crosses the cut and still validates.
        let q = try apply(p, CameraLane.addOps(project: p, slot: 11...14))
        let added = try XCTUnwrap(q.camera.segments.last)
        XCTAssertEqual(added.start, 11, accuracy: 1e-9); XCTAssertEqual(added.end, 16, accuracy: 1e-9)
        let pieces = TimelineScene.build(project: q, track: nil).cameras.last?.pieces
        XCTAssertEqual(pieces?.count, 2, "drawn in two pieces, like a zoom over a cut")
        // A segment hidden inside the cut is invisible but still a neighbour.
        var h = p
        try h.apply(.cameraAdd(CameraAddOp(start: 12.5, end: 13.5, mode: .hidden, source: true)))
        let w = try apply(h, CameraLane.addOps(project: h, slot: 11...14))
        XCTAssertEqual(w.camera.segments.first { $0.id == "cam3" }?.end ?? 0, 12.5, accuracy: 1e-9)
    }

    func testMoveAndResizeStopAtNeighboursAndNeverFail() throws {
        var p = try cameraProject()
        try p.apply(.deleteRange(DeleteRangeOp(start: 12, end: 13, source: true, ripple: true)))
        try p.apply(.speed(SpeedOp(start: 14, end: 18, factor: 4, source: true)))
        let duration = p.timelineDuration
        for id in ["cam1", "cam2"] {
            for t in stride(from: -1.0, through: duration + 1, by: 0.137) {
                _ = try apply(p, CameraLane.moveOps(project: p, id: id, toTimelineStart: t))
                for edge in [ZoomEdge.start, .end] {
                    if let o = CameraLane.resizeOps(project: p, id: id, edge: edge, toTimeline: t) { _ = try apply(p, o) }
                }
            }
        }
        for t in stride(from: 0.0, through: duration, by: 0.173) {
            if let slot = scene(p).newCameraSlot(at: t), let o = CameraLane.addOps(project: p, slot: slot) { _ = try apply(p, o) }
        }
        // Dragged far right, cam1 stops where cam2 begins; far left it stops at 0.
        let right = try apply(p, CameraLane.moveOps(project: p, id: "cam1", toTimelineStart: duration))
        XCTAssertEqual(right.camera.segments.first { $0.id == "cam1" }?.end ?? 0, 9, accuracy: 1e-9)
        let left = try apply(p, CameraLane.moveOps(project: p, id: "cam1", toTimelineStart: 0))
        XCTAssertEqual(left.camera.segments.first { $0.id == "cam1" }?.start ?? -1, 0, accuracy: 1e-9)
        // Its length is kept (source seconds).
        XCTAssertEqual((right.camera.segments[0].end - right.camera.segments[0].start), 4, accuracy: 1e-9)
        // Resizing the end past the next segment stops at it; the start stops at the previous one.
        let grown = try apply(p, CameraLane.resizeOps(project: p, id: "cam1", edge: .end, toTimeline: 11))
        XCTAssertEqual(grown.camera.segments[0].end, 9, accuracy: 1e-9)
        let shrunk = try apply(p, CameraLane.resizeOps(project: p, id: "cam1", edge: .end, toTimeline: 0))
        XCTAssertEqual(shrunk.camera.segments[0].end - shrunk.camera.segments[0].start, CameraLane.minLength, accuracy: 1e-9)
        let leftward = try apply(p, CameraLane.resizeOps(project: p, id: "cam2", edge: .start, toTimeline: 0))
        XCTAssertEqual(leftward.camera.segments[1].start, 7, accuracy: 1e-9)
    }

    func testMoveOnASpeededUpClipUsesSourceTime() throws {
        var p = try cameraProject(segments: [CameraSegment(id: "cam1", start: 2, end: 4, mode: .full)])
        try p.apply(.speed(SpeedOp(start: 10, end: 18, factor: 4, source: true)))
        // Timeline 10 is source 10; timeline 11 is source 14 (4x). Dropping the segment start at timeline 11 puts it at 14.
        let q = try apply(p, CameraLane.moveOps(project: p, id: "cam1", toTimelineStart: 11))
        XCTAssertEqual(q.camera.segments[0].start, 14, accuracy: 1e-6)
        XCTAssertEqual(q.camera.segments[0].end - q.camera.segments[0].start, 2, accuracy: 1e-9, "source length kept")
        // The 3 s default is 3 timeline seconds = 12 source seconds on the fast clip, cut down to the stretch.
        let s = scene(p)
        let slot = try XCTUnwrap(s.newCameraSlot(at: 10.5))
        let added = try apply(p, CameraLane.addOps(project: p, slot: slot))
        XCTAssertGreaterThan(added.camera.segments.count, 1)
    }

    func testToggleFull() throws {
        let p = try cameraProject()
        let s = scene(p)
        // Inside a full segment: it goes.
        let removed = try apply(p, CameraLane.toggleFullOps(project: p, atTimeline: 5, slot: s.newCameraSlot(at: 5)))
        XCTAssertEqual(removed.camera.segments.map(\.id), ["cam2"])
        // Inside a hidden one: it becomes full.
        let shown = try apply(p, CameraLane.toggleFullOps(project: p, atTimeline: 10, slot: nil))
        XCTAssertEqual(shown.camera.segments.last?.mode, .full)
        // Free: a 3 s full segment from the playhead.
        let added = try apply(p, CameraLane.toggleFullOps(project: p, atTimeline: 12, slot: s.newCameraSlot(at: 12)))
        XCTAssertEqual(added.camera.segments.count, 3)
        XCTAssertEqual(added.camera.segments.last?.end ?? 0, 15, accuracy: 1e-9)
        // No camera: nothing.
        let none = try cameraProject(withCamera: false)
        XCTAssertNil(CameraLane.toggleFullOps(project: none, atTimeline: 5, slot: 5...8))
    }
}

// MARK: - Model

@MainActor
final class CameraEditorModelTests: XCTestCase {
    private func session(_ project: Project) throws -> ProjectSession {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("laochen-cam-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let pkg = try ProjectPackage.create(at: dir.appendingPathComponent("T.laochen"), project: project)
        let (p, loaded) = try ProjectPackage.open(at: pkg.url)
        return ProjectSession(package: p, project: loaded)
    }

    private func model(_ p: Project) throws -> (EditorModel, ProjectSession) {
        let s = try session(p)
        return (EditorModel(session: s, host: AppModel()), s)
    }

    func testOneSelectionAtATimeIncludingCamera() throws {
        var p = try cameraProject()
        try p.apply(.zoomAdd(ZoomAddOp(start: 12, end: 14, at: [0.5, 0.5], scale: 2, source: true)))
        try p.apply(.tiltAdd(TiltAddOp(start: 16, end: 18, rotateX: 5, rotateY: 0, source: true)))
        let (m, s) = try model(p)
        let zid = s.project.zoomSegments[0].id, tid = s.project.tiltSegments[0].id
        m.selectZoom(zid)
        m.selectCamera("cam1")
        XCTAssertEqual(m.selectedCameraId, "cam1")
        XCTAssertNil(m.selectedZoomId, "a camera segment drops the zoom selection")
        XCTAssertEqual(m.tab, .camera)
        XCTAssertGreaterThanOrEqual(m.playback.time, 3); XCTAssertLessThanOrEqual(m.playback.time, 7)
        m.selectTilt(tid)
        XCTAssertNil(m.selectedCameraId); XCTAssertEqual(m.selectedTiltId, tid)
        m.selectCamera("cam2")
        XCTAssertNil(m.selectedTiltId)
        m.selectZoom(zid)
        XCTAssertNil(m.selectedCameraId)
        m.selectCameraWindow()
        XCTAssertTrue(m.cameraWindowSelected); XCTAssertNil(m.selectedZoomId)
        m.selectClip(m.scene.clips[0].id)
        XCTAssertFalse(m.cameraWindowSelected, "a clip drops the window selection")
        m.selectCamera("cam1")
        m.selectRange(2...3)
        XCTAssertNil(m.selectedCameraId)
        m.selectCameraWindow()
        XCTAssertTrue(m.escape(), "Escape drops the window selection")
        XCTAssertFalse(m.cameraWindowSelected)
        XCTAssertFalse(m.escape())
        m.shutdown()
    }

    func testNoCameraNoSelectionNoLane() throws {
        let (m, _) = try model(try cameraProject(withCamera: false))
        XCTAssertFalse(m.hasCamera)
        XCTAssertFalse(m.scene.hasCamera)
        m.selectCameraWindow()
        XCTAssertFalse(m.cameraWindowSelected)
        m.toggleFullAtPlayhead()
        XCTAssertFalse(m.canUndo)
        m.shutdown()
    }

    func testDeleteRemovesTheSelectedSegmentInOneStep() throws {
        let (m, s) = try model(try cameraProject())
        m.selectCamera("cam1")
        m.deleteSelection()
        XCTAssertEqual(s.project.camera.segments.map(\.id), ["cam2"])
        XCTAssertNil(m.selectedCameraId)
        XCTAssertEqual(s.edit.history.undo.count, 1)
        m.undo()
        XCTAssertEqual(s.project.camera.segments.map(\.id), ["cam1", "cam2"])
        m.shutdown()
    }

    func testLaneDragsAreOneUndoStepEach() throws {
        let (m, s) = try model(try cameraProject())
        m.cameraMoveChanged(id: "cam1", to: 1)
        m.cameraMoveChanged(id: "cam1", to: 1.5)
        XCTAssertEqual(s.project.camera.segments[0].start, 3, "a drag is a draft")
        XCTAssertEqual(s.displayProject.camera.segments[0].start, 1.5, accuracy: 1e-9)
        m.cameraMoveEnded(id: "cam1", to: 1.5)
        XCTAssertEqual(s.project.camera.segments[0].start, 1.5, accuracy: 1e-9)
        XCTAssertEqual(s.edit.history.undo.count, 1)
        for t in [5.0, 5.5, 6.0, 6.5] { m.cameraResizeChanged(id: "cam1", edge: .end, to: t) }
        m.cameraResizeEnded(id: "cam1", edge: .end, to: 6.5)
        XCTAssertEqual(s.edit.history.undo.count, 2)
        // Drawing a new segment: one step, selected.
        m.addCamera(over: 12...15)
        XCTAssertEqual(s.edit.history.undo.count, 3)
        XCTAssertEqual(m.selectedCameraId, "cam3")
        m.setCameraMode("cam3", .hidden)
        XCTAssertEqual(s.project.camera.segments.last?.mode, .hidden)
        XCTAssertEqual(s.edit.history.undo.count, 4)
        m.shutdown()
    }

    func testDoubleClickTogglesFullAtThePlayhead() throws {
        let (m, s) = try model(try cameraProject())
        m.seek(to: 12)
        m.toggleFullAtPlayhead()
        XCTAssertEqual(s.project.camera.segments.count, 3)
        XCTAssertEqual(s.project.camera.segments.last?.start ?? 0, 12, accuracy: 1e-9)
        XCTAssertEqual(s.project.camera.segments.last?.end ?? 0, 15, accuracy: 1e-9)
        XCTAssertEqual(s.edit.history.undo.count, 1)
        XCTAssertEqual(m.selectedCameraId, "cam3")
        XCTAssertEqual(m.playback.time, 12.6, accuracy: 0.02, "the playhead goes to where full has settled, so the stage shows it")
        m.seek(to: 13)
        m.toggleFullAtPlayhead()
        XCTAssertEqual(s.project.camera.segments.map(\.id), ["cam1", "cam2"], "double-click inside a full segment leaves full")
        XCTAssertNil(m.selectedCameraId)
        XCTAssertEqual(s.edit.history.undo.count, 2)
        m.undo(); m.undo()
        XCTAssertEqual(s.project.camera.segments.map(\.id), ["cam1", "cam2"])
        XCTAssertFalse(m.canUndo)
        m.shutdown()
    }

    func testStageDragIsOneUndoStepAndEscapeFreeAspect() throws {
        let p = try cameraProject(aspect: "3:4")
        let (m, s) = try model(p)
        let layout = StageLayout(size: CGSize(width: 540, height: 720), project: m.project)
        let cam = try XCTUnwrap(CameraStage(stage: layout, project: m.project))
        let start = cam.windowRect
        m.selectCameraWindow()
        for dx in stride(from: -10.0, through: -90.0, by: -20) {
            m.stageEdit("Camera", cam.moveOps(from: start, translation: CGSize(width: dx, height: 0), snap: false).ops, ended: false)
        }
        XCTAssertNil(s.project.camera.layouts["3:4"], "nothing saved during the drag")
        XCTAssertNotNil(s.displayProject.camera.layouts["3:4"], "the stage shows the draft")
        m.stageEdit("Camera", cam.moveOps(from: start, translation: CGSize(width: -90, height: 0), snap: false).ops, ended: true)
        XCTAssertNotNil(s.project.camera.layouts["3:4"]?.center)
        XCTAssertNil(s.project.camera.layouts["4:3"])
        XCTAssertEqual(s.edit.history.undo.count, 1)
        XCTAssertEqual(s.edit.history.undo.first?.author, .user)
        m.undo()
        XCTAssertNil(s.project.camera.layouts["3:4"])
        m.shutdown()
    }

    func testResetLayoutIsOneStep() throws {
        let (m, s) = try model(try cameraProject(layouts: ["3:4": CameraLayout(center: [0.3, 0.3], size: 0.4)]))
        m.commit("Camera", EditorOps.cameraReset(aspect: "3:4"))
        XCTAssertNil(s.project.camera.layouts["3:4"])
        XCTAssertEqual(s.edit.history.undo.count, 1)
        m.shutdown()
    }

    func testEditorOpsBorderShrinkOnZoomAndFocus() throws {
        let (m, s) = try model(try cameraProject(aspect: "3:4"))
        m.commit("Camera", EditorOps.camera(border: false, shrinkOnZoom: false))
        XCTAssertFalse(s.project.camera.border)
        XCTAssertFalse(s.project.camera.shrinkOnZoom)
        XCTAssertEqual(s.edit.history.undo.count, 1)

        m.dragChange(EditorOps.cameraFocus(aspect: "3:4", [0.25, 0.4]))
        XCTAssertNil(s.project.camera.layouts["3:4"]?.focus, "draft does not commit")
        XCTAssertEqual(s.displayProject.camera.layouts["3:4"]?.focus, [0.25, 0.4])
        m.dragEnd("Camera focus", EditorOps.cameraFocus(aspect: "3:4", [0.3, 0.4]))
        XCTAssertEqual(s.project.camera.layouts["3:4"]?.focus, [0.3, 0.4])
        XCTAssertEqual(s.edit.history.undo.count, 2)
        m.shutdown()
    }
}
