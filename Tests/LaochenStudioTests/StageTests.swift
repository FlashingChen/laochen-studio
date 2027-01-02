import CoreGraphics
import LaochenCore
import LaochenRender
@testable import LaochenStudioKit
import XCTest

final class StageLayoutTests: XCTestCase {
    private let size = CGSize(width: 960, height: 540)

    private func project() -> Project {
        var p = Project.make(name: "t", size: [1920, 1080], duration: 10)
        p.zoomSegments = [ZoomSegment(id: "z1", start: 2, end: 4, center: [0.5, 0.5], scale: 2)]
        return p
    }

    private func update(_ ops: [EditOp]) -> ZoomUpdateOp? {
        if case .zoomUpdate(let u)? = ops.first { return u }
        return nil
    }

    private func style(_ ops: [EditOp]) -> StyleSetOp? {
        if case .styleSet(let s)? = ops.first { return s }
        return nil
    }

    func testCardRectAndPointMapping() {
        let l = StageLayout(size: size, project: project())
        let r = l.cardRect
        XCTAssertEqual(r.midX, 480, accuracy: 1e-6)
        XCTAssertEqual(r.midY, 270, accuracy: 1e-6)
        XCTAssertLessThan(r.width, 960)
        let n = l.cardPoint(CGPoint(x: 300, y: 200))
        let back = l.stagePoint(n)
        XCTAssertEqual(back.x, 300, accuracy: 1e-6)
        XCTAssertEqual(back.y, 200, accuracy: 1e-6)
    }

    func testFramingBoxMovesAndScales() throws {
        let p = project()
        let l = StageLayout(size: size, project: p)
        let z = p.zoomSegments[0]
        let box = l.framingRect(z)
        XCTAssertEqual(box.width, l.cardRect.width / 2, accuracy: 0.5, "2x shows half the card")

        // Drag right by a tenth of the card: the center follows.
        let moved = try XCTUnwrap(update(l.moveOps(z, from: Vec2(0.5, 0.5), translation: CGSize(width: l.cardRect.width / 10, height: 0))))
        XCTAssertEqual(moved.at?[0] ?? 0, 0.6, accuracy: 1e-6)
        // Dragging far off the card stops at the edge (the view stays on the card).
        let far = try XCTUnwrap(update(l.moveOps(z, from: Vec2(0.5, 0.5), translation: CGSize(width: 5000, height: -5000))))
        XCTAssertEqual(far.at?[0] ?? 0, 0.75, accuracy: 1e-6)
        XCTAssertEqual(far.at?[1] ?? 0, 0.25, accuracy: 1e-6)

        // Grabbing a corner where it is keeps the scale; pulling it to the card corner zooms out fully.
        let same = try XCTUnwrap(update(l.scaleOps(z, corner: CGPoint(x: box.maxX, y: box.maxY))))
        XCTAssertEqual(same.scale ?? 0, 2, accuracy: 0.02)
        let out = try XCTUnwrap(update(l.scaleOps(z, corner: CGPoint(x: l.cardRect.maxX, y: l.cardRect.maxY))))
        XCTAssertEqual(out.scale ?? 0, StageLayout.minFramingScale, accuracy: 1e-9)
        let pinched = try XCTUnwrap(update(l.scaleOps(z, scale: 99)))
        XCTAssertEqual(pinched.scale, Limits.maxZoomScale)
    }

    func testPaddingAndRadiusGripsStartAtTheCurrentValues() throws {
        var p = project()
        p.style.padding = 0.1
        p.style.cornerRadius = 24
        let l = StageLayout(size: size, project: p)
        for e in StageLayout.Edge.allCases {
            let s = try XCTUnwrap(style(l.paddingOps(edge: e, to: l.gripCenter(e))))
            XCTAssertEqual(s.padding ?? -1, 0.1, accuracy: 0.002, "\(e)")
        }
        let r = try XCTUnwrap(style(l.radiusOps(to: l.radiusGrip)))
        XCTAssertEqual(r.cornerRadius ?? -1, 24, accuracy: 1)
        // Pulling an edge outward shrinks the padding.
        let wider = try XCTUnwrap(style(l.paddingOps(edge: .right, to: CGPoint(x: l.gripCenter(.right).x + 20, y: 270))))
        XCTAssertLessThan(wider.padding ?? 1, 0.1)
    }

    func testFlatCardOnlyAwayFromZoomsAndTilt() throws {
        var p = project()
        XCTAssertTrue(StageLayout.showsFlatCard(p, timelineTime: 0.5))
        XCTAssertFalse(StageLayout.showsFlatCard(p, timelineTime: 3))
        XCTAssertFalse(StageLayout.showsFlatCard(p, timelineTime: 4.5), "still zooming out")
        XCTAssertTrue(StageLayout.showsFlatCard(p, timelineTime: 7))
        p.tiltSegments = [TiltSegment(id: "t1", start: 6, end: 8, rotateX: 0, rotateY: 10)]
        XCTAssertFalse(StageLayout.showsFlatCard(p, timelineTime: 7))
    }

    /// In 3:4 the flat card sits at 45.3% of the height and has its own padding; the stage handles must sit on what
    /// the renderer draws, flat and while a zoom is settled.
    func testPortraitStageMatchesTheRenderer() throws {
        var p = Project.make(name: "t", size: [3022, 1726], duration: 20)
        p.export.aspect = "3:4"
        p.zoomSegments = [ZoomSegment(id: "z1", start: 2, end: 14, center: [0.3, 0.4], scale: 2)]
        let stage = CGSize(width: 540, height: 720)
        let l = StageLayout(size: stage, project: p)
        XCTAssertEqual(l.cardRect.midY, 0.453 * 720, accuracy: 1e-6)
        XCTAssertEqual(l.cardRect.width / 540, 1 - 2 * 0.008, accuracy: 1e-3, "3:4 padding")
        let canvas = l.canvas
        let composer = FrameComposer(project: p, cursor: nil)
        let source = CGSize(width: 3022, height: 1726)
        func stageEdges(_ d: FrameDescription, _ n: Vec2) -> CGPoint {
            let local = Vec2((n.x - 0.5) * d.cardSize.x, (n.y - 0.5) * d.cardSize.y)
            let c = d.localToCanvas.apply(local)!
            return CGPoint(x: c.x * stage.width / Double(canvas.width), y: c.y * stage.height / Double(canvas.height))
        }
        // Flat card (before the zoom).
        let flat = try composer.compose(timelineTime: 0.5, canvas: canvas, sourceSize: source, shutter: 0)
        let a = stageEdges(flat, Vec2(0, 0)), b = stageEdges(flat, Vec2(1, 1))
        XCTAssertEqual(a.x, l.cardRect.minX, accuracy: 0.01); XCTAssertEqual(a.y, l.cardRect.minY, accuracy: 0.01)
        XCTAssertEqual(b.x, l.cardRect.maxX, accuracy: 0.01); XCTAssertEqual(b.y, l.cardRect.maxY, accuracy: 0.01)
        // Settled zoom: the framing box's corners are where the drawn card's points land.
        let zoomed = try composer.compose(timelineTime: 8, canvas: canvas, sourceSize: source, shutter: 0)
        let r = ZoomFraming.visibleRect(center: Vec2(0.3, 0.4), scale: 2, canvas: canvas, cardSize: l.cardSize)
        let drawnA = stageEdges(zoomed, Vec2(r.minX, r.minY)), drawnB = stageEdges(zoomed, Vec2(r.maxX, r.maxY))
        // The visible rect is what the canvas shows: left and right land on the canvas edges, and the card is shorter
        // than the canvas at this zoom, so top and bottom are the drawn card's edges, inside the canvas.
        XCTAssertEqual(drawnA.x, 0, accuracy: 1.5)
        XCTAssertEqual(drawnB.x, 540, accuracy: 1.5)
        XCTAssertGreaterThan(drawnA.y, 0); XCTAssertLessThan(drawnB.y, 720)
        // Grips round trip in 3:4: top and bottom edges give back the padding in effect.
        for e in StageLayout.Edge.allCases {
            let s = try XCTUnwrap(style(l.paddingOps(edge: e, to: l.gripCenter(e))))
            XCTAssertEqual(s.padding ?? -1, 0.008, accuracy: 0.002, "\(e)")
        }
    }

    func testCameraOnlyStageGeometryMatchesCenterCroppedRenderForMasksAndZoom() throws {
        var p = Project.makeCameraOnly(name: "CO", size: [640, 360], fps: 30, duration: 10)
        p.style.padding = 0.15
        p.style.cornerRadius = 30
        p.zoomSegments = [ZoomSegment(id: "z1", start: 2, end: 10, center: [0.4, 0.55], scale: 2)]
        let composer = FrameComposer(project: p, cursor: nil)
        for (size, source) in [(CGSize(width: 400, height: 300), CGSize(width: 640, height: 360)),
                               (CGSize(width: 270, height: 480), CGSize(width: 640, height: 360))] {
            let layout = StageLayout(size: size, project: p)
            XCTAssertTrue(layout.isCameraOnly)
            XCTAssertEqual(layout.cornerRadius, 0)
            XCTAssertGreaterThanOrEqual(layout.cardRect.width, size.width - 1e-6)
            XCTAssertGreaterThanOrEqual(layout.cardRect.height, size.height - 1e-6)
            XCTAssertEqual(layout.cardRect.midX, size.width / 2, accuracy: 1e-6)
            XCTAssertEqual(layout.cardRect.midY, size.height / 2, accuracy: 1e-6)

            func stagePoint(_ d: FrameDescription, _ n: Vec2) -> CGPoint {
                let local = Vec2((n.x - 0.5) * d.cardSize.x, (n.y - 0.5) * d.cardSize.y)
                let c = d.localToCanvas.apply(local)!
                return CGPoint(x: c.x * size.width / CGFloat(layout.canvas.width),
                               y: c.y * size.height / CGFloat(layout.canvas.height))
            }
            let flat = try composer.compose(timelineTime: 0.5, canvas: layout.canvas, sourceSize: source, shutter: 0)
            // A source-normalized mask rectangle maps to the exact same stage rectangle through the renderer.
            for n in [Vec2(0.125, 0.2), Vec2(0.875, 0.8), Vec2(0.5, 0.5)] {
                let drawn = stagePoint(flat, n)
                let overlay = layout.stagePoint(n)
                XCTAssertEqual(drawn.x, overlay.x, accuracy: 0.01)
                XCTAssertEqual(drawn.y, overlay.y, accuracy: 0.01)
            }
            // The zoom framing box also coincides with the settled rendered view on all four canvas edges.
            let z = p.zoomSegments[0]
            let r = ZoomFraming.visibleRect(center: StageLayout.center(z), scale: z.scale, canvas: layout.canvas, cardSize: layout.cardSize)
            let box = layout.framingRect(z)
            let zoomed = try composer.compose(timelineTime: 4, canvas: layout.canvas, sourceSize: source, shutter: 0)
            let a = stagePoint(zoomed, Vec2(r.minX, r.minY))
            let b = stagePoint(zoomed, Vec2(r.maxX, r.maxY))
            XCTAssertEqual(a.x, 0, accuracy: 1); XCTAssertEqual(a.y, 0, accuracy: 1)
            XCTAssertEqual(b.x, size.width, accuracy: 1); XCTAssertEqual(b.y, size.height, accuracy: 1)
            XCTAssertEqual(box.minX, layout.stagePoint(Vec2(r.minX, r.minY)).x, accuracy: 1e-6)
            XCTAssertEqual(box.maxY, layout.stagePoint(Vec2(r.maxX, r.maxY)).y, accuracy: 1e-6)
        }
    }
}
