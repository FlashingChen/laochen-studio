import XCTest
import simd
import LaochenCore
@testable import LaochenRender

final class EasingTests: XCTestCase {
    func testEndpointsAndMonotonic() {
        for ease in Ease.allCases {
            XCTAssertEqual(Easing.apply(ease, 0), 0, accuracy: 1e-12)
            XCTAssertEqual(Easing.apply(ease, 1), 1, accuracy: 1e-12)
            XCTAssertEqual(Easing.apply(ease, -3), 0)
            XCTAssertEqual(Easing.apply(ease, 7), 1)
            var last = 0.0
            for i in 1...100 {
                let v = Easing.apply(ease, Double(i) / 100)
                XCTAssertGreaterThanOrEqual(v, last - 1e-12, "\(ease) is monotonic")
                last = v
            }
        }
        XCTAssertEqual(Easing.apply(.inOut, 0.5), 0.5, accuracy: 1e-12)
        XCTAssertLessThan(Easing.apply(.in, 0.5), 0.5)
        XCTAssertGreaterThan(Easing.apply(.out, 0.5), 0.5)
    }
}

final class ZoomTests: XCTestCase {
    private func timeline(_ clips: [Clip], _ zooms: [ZoomSegment]) -> ZoomTimeline {
        ZoomTimeline(segments: zooms, timeMap: TimeMap(clips: clips))
    }

    func testRampsInHoldsAndRampsOut() {
        let z = ZoomSegment(id: "z1", start: 2, end: 6, center: [0.3, 0.6], scale: 2, ease: .linear)
        let t = timeline([Clip(id: "c1", sourceStart: 0, sourceEnd: 10)], [z])
        XCTAssertEqual(t.state(atTimeline: 1.9), .none)
        XCTAssertEqual(t.state(atTimeline: 2.0).amount, 0, accuracy: 1e-9)
        XCTAssertEqual(t.state(atTimeline: 2.25).amount, 0.5, accuracy: 1e-9, "halfway through the 0.5 s ramp")
        XCTAssertEqual(t.state(atTimeline: 3.0).amount, 1, accuracy: 1e-9)
        XCTAssertEqual(t.state(atTimeline: 5.75).amount, 0.5, accuracy: 1e-9)
        XCTAssertEqual(t.state(atTimeline: 6.0).amount, 0, accuracy: 1e-9)
        XCTAssertEqual(t.state(atTimeline: 6.1), .none)
        let mid = t.state(atTimeline: 4)
        XCTAssertEqual(mid.targetScale, 2)
        XCTAssertEqual(mid.effectiveScale, 2, accuracy: 1e-9)
        XCTAssertEqual(mid.center, Vec2(0.3, 0.6))
        XCTAssertEqual(t.state(atTimeline: 2.25).effectiveScale, 1.5, accuracy: 1e-9)
    }

    func testShortSegmentUsesHalfItsLengthAsRamp() {
        let z = ZoomSegment(id: "z1", start: 1, end: 1.6, center: [0.5, 0.5], scale: 3, ease: .linear)
        let t = timeline([Clip(id: "c1", sourceStart: 0, sourceEnd: 10)], [z])
        XCTAssertEqual(t.state(atTimeline: 1.3).amount, 1, accuracy: 1e-9)
        XCTAssertEqual(t.state(atTimeline: 1.15).amount, 0.5, accuracy: 1e-9)
    }

    func testSegmentIsMappedThroughCutsAndSpeed() {
        // Source 0...10 with 2...4 cut, and 6...8 at 4x: timeline = 2 + 2 + 0.5 + 2 = 6.5 s.
        let clips = [Clip(id: "c1", sourceStart: 0, sourceEnd: 2), Clip(id: "c2", sourceStart: 4, sourceEnd: 6),
                     Clip(id: "c3", sourceStart: 6, sourceEnd: 8, speed: 4), Clip(id: "c4", sourceStart: 8, sourceEnd: 10)]
        // A zoom from source 1 to 5 loses its cut middle: visible timeline 1...(2+1)=3.
        let z1 = ZoomSegment(id: "z1", start: 1, end: 5, center: [0.5, 0.5], scale: 2, ease: .linear)
        let t = timeline(clips, [z1])
        XCTAssertEqual(t.state(atTimeline: 0.9), .none)
        XCTAssertEqual(t.state(atTimeline: 2.0).amount, 1, accuracy: 1e-9, "full zoom well inside")
        XCTAssertEqual(t.state(atTimeline: 3.05), .none)
        // A zoom over the 4x clip lasts 0.5 s on the timeline, so its ramps are 0.25 s whatever the speed.
        let z2 = ZoomSegment(id: "z2", start: 6, end: 8, center: [0.5, 0.5], scale: 2, ease: .linear)
        let t2 = timeline(clips, [z2])
        XCTAssertEqual(t2.state(atTimeline: 4.0 + 0.25).amount, 1, accuracy: 1e-9)
        XCTAssertEqual(t2.state(atTimeline: 4.0 + 0.125).amount, 0.5, accuracy: 1e-9)
    }

    func testCameraClampsToTheCard() {
        let canvas = CanvasSize(width: 1920, height: 1080)
        let card = CardLayout.cardSize(canvas: canvas, padding: 0.08, sourceAspect: 16.0 / 9.0)
        // Focus on the bottom right corner at full 2x zoom.
        let focusLocal = Vec2(0.5 * card.x, 0.5 * card.y)
        let zoom = ZoomState(amount: 1, targetScale: 2, center: Vec2(1, 1), segmentId: "z")
        let cam = Camera.solve(canvas: canvas, cardSize: card, zoom: zoom, projectedFocus: focusLocal)
        let fill = min(1920 / card.x, 1080 / card.y)
        XCTAssertEqual(cam.scale, 2 * fill, accuracy: 1e-9, "zoom 2 shows half of the card width")
        // The zoomed card's right and bottom edges must not move inside the canvas.
        let right = 960 + card.x / 2 * cam.scale + cam.shift.x
        let bottom = 540 + card.y / 2 * cam.scale + cam.shift.y
        XCTAssertGreaterThanOrEqual(right, 1920 - 1e-6)
        XCTAssertGreaterThanOrEqual(bottom, 1080 - 1e-6)
        XCTAssertEqual(right, 1920, accuracy: 1e-6, "clamped exactly to the edge")
        // A centered focus stays centered.
        let centered = Camera.solve(canvas: canvas, cardSize: card, zoom: ZoomState(amount: 1, targetScale: 2, center: Vec2(0.5, 0.5), segmentId: "z"), projectedFocus: .zero)
        XCTAssertEqual(centered.shift, .zero)
        XCTAssertEqual(Camera.solve(canvas: canvas, cardSize: card, zoom: .none, projectedFocus: focusLocal), .identity)
    }

    func testCameraFocusReachesCenterWhenThereIsRoom() {
        let canvas = CanvasSize(width: 1920, height: 1080)
        let card = CardLayout.cardSize(canvas: canvas, padding: 0.08, sourceAspect: 16.0 / 9.0)
        let focus = Vec2(-0.1 * card.x, 0.05 * card.y)
        let zoom = ZoomState(amount: 1, targetScale: 2, center: Vec2(0.4, 0.55), segmentId: "z")
        let cam = Camera.solve(canvas: canvas, cardSize: card, zoom: zoom, projectedFocus: focus)
        // The focus point lands on the canvas center.
        let landed = Vec2(960, 540) + focus * cam.scale + cam.shift
        XCTAssertEqual(landed.x, 960, accuracy: 1e-6)
        XCTAssertEqual(landed.y, 540, accuracy: 1e-6)
    }
}

final class TiltTests: XCTestCase {
    private func timeMap(duration: Double = 20, speed: Double = 1) -> TimeMap {
        let clip = Clip(id: "c1", sourceStart: 0, sourceEnd: duration, speed: speed)
        return TimeMap(clips: [clip])
    }

    func testNoSegmentsIsFlat() {
        let track = TiltTrack(segments: [], timeMap: timeMap())
        XCTAssertEqual(track.state(atTimeline: 3), .flat)
        XCTAssertTrue(TiltState.flat.isFlat)
    }

    func testSegmentTransitionsInHoldsAndExitsToFlat() {
        let seg = TiltSegment(id: "t1", start: 2, end: 6, rotateX: 10, rotateY: -20, rotateZ: 4,
                              perspective: 0.6, scale: 0.8, offsetX: 0.1, offsetY: -0.05, ease: .linear)
        let track = TiltTrack(segments: [seg], timeMap: timeMap(), parameters: TiltParameters(transitionDuration: 0.5, bridgeGap: 0.15))

        // Outside segment -> flat
        XCTAssertEqual(track.state(atTimeline: 1.0), .flat)
        XCTAssertEqual(track.state(atTimeline: 2.0), .flat)
        XCTAssertEqual(track.state(atTimeline: 6.0), .flat)
        XCTAssertEqual(track.state(atTimeline: 7.0), .flat)

        // Mid-entry (t = 2.25) -> halfway from flat to pose
        let midIn = track.state(atTimeline: 2.25)
        XCTAssertEqual(midIn.rotateX, 5, accuracy: 1e-9)
        XCTAssertEqual(midIn.rotateY, -10, accuracy: 1e-9)
        XCTAssertEqual(midIn.scale, 0.9, accuracy: 1e-9)
        XCTAssertEqual(midIn.offsetX, 0.05, accuracy: 1e-9)
        XCTAssertEqual(midIn.offsetY, -0.025, accuracy: 1e-9)

        // Hold body (t = 4.0)
        let hold = track.state(atTimeline: 4.0)
        XCTAssertEqual(hold.rotateX, 10, accuracy: 1e-9)
        XCTAssertEqual(hold.rotateY, -20, accuracy: 1e-9)
        XCTAssertEqual(hold.scale, 0.8, accuracy: 1e-9)
        XCTAssertEqual(hold.offsetX, 0.1, accuracy: 1e-9)
        XCTAssertEqual(hold.offsetY, -0.05, accuracy: 1e-9)

        // Mid-exit (t = 5.75) -> halfway from pose back to flat
        let midOut = track.state(atTimeline: 5.75)
        XCTAssertEqual(midOut.rotateX, 5, accuracy: 1e-9)
        XCTAssertEqual(midOut.scale, 0.9, accuracy: 1e-9)
    }

    func testShortSegmentPeaksSmoothly() {
        let seg = TiltSegment(id: "t1", start: 2, end: 2.4, rotateX: 20, rotateY: 0, scale: 0.8, ease: .linear)
        let track = TiltTrack(segments: [seg], timeMap: timeMap(), parameters: TiltParameters(transitionDuration: 0.45, bridgeGap: 0.15))
        // Length 0.4 < 2 * 0.45 -> ramps are 0.2 s each, peaking at t = 2.2.
        XCTAssertEqual(track.state(atTimeline: 2.2).rotateX, 20, accuracy: 1e-9)
        XCTAssertEqual(track.state(atTimeline: 2.1).rotateX, 10, accuracy: 1e-9)
        XCTAssertEqual(track.state(atTimeline: 2.3).rotateX, 10, accuracy: 1e-9)
        XCTAssertEqual(track.state(atTimeline: 2.4), .flat)
    }

    func testAdjacentAndCloseSegmentsBlendDirectlyWithoutSnappingToFlat() {
        let a = TiltSegment(id: "t1", start: 2, end: 5, rotateX: 10, rotateY: -10, scale: 0.85, ease: .linear)
        let b = TiltSegment(id: "t2", start: 5.1, end: 8, rotateX: -12, rotateY: 14, scale: 1.15, ease: .linear)
        let track = TiltTrack(segments: [b, a], timeMap: timeMap(), parameters: TiltParameters(transitionDuration: 0.4, bridgeGap: 0.15))

        // At the gap midpoint (t = 5.05), it must blend halfway between a and b, never dipping toward flat (0, 0, 1.0).
        let mid = track.state(atTimeline: 5.05)
        XCTAssertEqual(mid.rotateX, -1, accuracy: 1e-9)
        XCTAssertEqual(mid.rotateY, 2, accuracy: 1e-9)
        XCTAssertEqual(mid.scale, 1.0, accuracy: 1e-9)
        // Verify inside the end of a (t = 4.9) it is already moving toward b, not toward flat (rotateY > -10).
        let nearEndA = track.state(atTimeline: 4.9)
        XCTAssertGreaterThan(nearEndA.rotateY, -10)
        XCTAssertLessThan(nearEndA.rotateX, 10)
    }

    func testProjectionIsIdentityWhenFlatAndSkewsWhenTilted() {
        let corner = Vec2(300, -150)
        XCTAssertEqual(TiltTrack.project(corner, tilt: .flat, cardWidth: 600)!, corner)
        // Positive rotateY: the right edge recedes, so it looks smaller than the left edge.
        let tilt = TiltState(rotateX: 0, rotateY: 30, rotateZ: 0, perspective: 0.6)
        let right = TiltTrack.project(Vec2(300, -150), tilt: tilt, cardWidth: 600)!
        let left = TiltTrack.project(Vec2(-300, -150), tilt: tilt, cardWidth: 600)!
        XCTAssertLessThan(abs(right.y), abs(left.y))
        XCTAssertLessThan(abs(right.x), 300)
        // Positive rotateX: the top recedes.
        let up = TiltState(rotateX: 25, rotateY: 0, rotateZ: 0, perspective: 0.6)
        XCTAssertLessThan(abs(TiltTrack.project(Vec2(300, -150), tilt: up, cardWidth: 600)!.x),
                          abs(TiltTrack.project(Vec2(300, 150), tilt: up, cardWidth: 600)!.x))
        // rotateZ is a plain rotation.
        let z = TiltTrack.project(Vec2(100, 0), tilt: TiltState(rotateX: 0, rotateY: 0, rotateZ: 90, perspective: 0), cardWidth: 600)!
        XCTAssertEqual(z.x, 0, accuracy: 1e-9)
        XCTAssertEqual(z.y, 100, accuracy: 1e-9)
    }

    func testFrameComposerMultipliesZoomAndTiltScaleAndAppliesOffset() throws {
        var p = Project.make(name: "Compose", size: [1920, 1080], duration: 10)
        p.zoomSegments = [ZoomSegment(id: "z1", start: 1, end: 5, center: [0.5, 0.5], scale: 2.0)]
        p.tiltSegments = [TiltSegment(id: "t1", start: 1, end: 5, rotateX: 0, rotateY: 0, scale: 0.5, offsetX: 0.1, offsetY: -0.1)]
        let composer = FrameComposer(project: p, cursor: nil)
        let canvas = CanvasSize(width: 1920, height: 1080)
        let source = CGSize(width: 1920, height: 1080)

        let combined = try composer.compose(timelineTime: 3.0, canvas: canvas, sourceSize: source, shutter: 0)
        // Zoom-only scale at 2x when card fills canvas after zoom: 2.0 * fill. Multiplied by tilt.scale (0.5):
        var zoomOnly = p
        zoomOnly.tiltSegments = []
        let zDesc = try FrameComposer(project: zoomOnly, cursor: nil).compose(timelineTime: 3.0, canvas: canvas, sourceSize: source, shutter: 0)
        XCTAssertEqual(combined.camera.scale, zDesc.camera.scale * 0.5, accuracy: 1e-6)
        // Center of card shifts by (offsetX * width, offsetY * height).
        let centerCanvas = try XCTUnwrap(combined.localToCanvas.apply(.zero))
        XCTAssertEqual(centerCanvas.x, 960 + 0.1 * 1920, accuracy: 1.0)
        XCTAssertEqual(centerCanvas.y, 540 - 0.1 * 1080, accuracy: 1.0)
    }

    func testHomographyMapsTheCorners() throws {
        let src = [Vec2(-3, -2), Vec2(3, -2), Vec2(3, 2), Vec2(-3, 2)]
        let dst = [Vec2(10, 20), Vec2(110, 5), Vec2(120, 90), Vec2(0, 80)]
        let h = try XCTUnwrap(Matrix3.homography(from: src, to: dst))
        for (s, d) in zip(src, dst) {
            let p = try XCTUnwrap(h.apply(s))
            XCTAssertEqual(p.x, d.x, accuracy: 1e-6)
            XCTAssertEqual(p.y, d.y, accuracy: 1e-6)
        }
        let back = try XCTUnwrap(h.inverse())
        let q = try XCTUnwrap(back.apply(dst[2]))
        XCTAssertEqual(q.x, 3, accuracy: 1e-6)
        XCTAssertEqual(q.y, 2, accuracy: 1e-6)
    }
}

final class CursorPathTests: XCTestCase {
    private func track(_ events: [CursorEvent]) -> CursorTrack { CursorTrack(meta: nil, events: events) }

    private var teleport: CursorTrack {
        var e: [CursorEvent] = []
        for i in 0...120 { e.append(.move(t: Double(i) / 60, nx: 0.1, ny: 0.1)) }            // rest until 2.0 s
        for i in 0...120 { e.append(.move(t: 2.0 + 0.008 + Double(i) / 60, nx: 0.9, ny: 0.8)) } // teleport in 8 ms
        return track(e)
    }

    func testRawFollowsTheRecordedJump() {
        let path = CursorPath(track: teleport, smoothing: 0)
        XCTAssertEqual(path.position(at: 1.99)!.x, 0.1, accuracy: 1e-9)
        XCTAssertEqual(path.position(at: 2.1)!.x, 0.9, accuracy: 1e-9)
    }

    func testSmoothingTurnsATeleportIntoContinuousMotion() throws {
        let path = CursorPath(track: teleport, smoothing: 0.6)
        var last = try XCTUnwrap(path.position(at: 1.9))
        var maxStep = 0.0
        var moved = false
        var t = 1.9
        while t < 4 {
            t += 1.0 / 240
            let p = try XCTUnwrap(path.position(at: t))
            maxStep = max(maxStep, simd_length(p - last))
            if p.x > 0.3 && p.x < 0.7 { moved = true }
            last = p
        }
        XCTAssertTrue(moved, "passes through the middle instead of jumping")
        XCTAssertLessThan(maxStep, 0.8 / 240 * CursorPath.omega(forSmoothing: 0.6) * 0.5, "bounded speed: no step is a jump")
        XCTAssertLessThan(maxStep, 0.05, "a 0.8-wide teleport is spread over many frames")
        XCTAssertEqual(last.x, 0.9, accuracy: 0.01, "settles on the target")
        XCTAssertEqual(last.y, 0.8, accuracy: 0.01)
        // No overshoot: critically damped.
        var t2 = 2.0
        while t2 < 4 { t2 += 1.0 / 240; XCTAssertLessThanOrEqual(path.position(at: t2)!.x, 0.9 + 1e-6) }
    }

    func testStrongerSmoothingLagsMore() throws {
        let light = CursorPath(track: teleport, smoothing: 0.2).position(at: 2.1)!.x
        let heavy = CursorPath(track: teleport, smoothing: 0.9).position(at: 2.1)!.x
        XCTAssertGreaterThan(light, heavy)
        XCTAssertGreaterThan(CursorPath.omega(forSmoothing: 0.2), CursorPath.omega(forSmoothing: 0.9))
    }

    func testShapesAndClicks() {
        let events: [CursorEvent] = [
            .move(t: 0, nx: 0.5, ny: 0.5),
            CursorEvent(t: 1, type: .cursor, shape: "ibeam"), CursorEvent(t: 3, type: .cursor, shape: "pointingHand"),
            .click(t: 2, nx: 0.5, ny: 0.5, down: true), .click(t: 2.05, nx: 0.5, ny: 0.5, down: false),
        ]
        let path = CursorPath(track: track(events.sorted { $0.t < $1.t }), smoothing: 0.5)
        XCTAssertEqual(path.shape(at: 0.5), "arrow")
        XCTAssertEqual(path.shape(at: 1.5), "ibeam")
        XCTAssertEqual(path.shape(at: 3.5), "pointingHand")
        XCTAssertEqual(CursorShape(recorded: "pointingHand"), .hand)
        XCTAssertEqual(CursorShape(recorded: "resizeLeftRight"), .arrow)
        XCTAssertEqual(path.pressAmount(at: 2.02), 1)
        XCTAssertEqual(path.pressAmount(at: 2.1), 1, "held for at least 0.12 s so a quick click is visible")
        XCTAssertEqual(path.pressAmount(at: 2.2), 0)
        XCTAssertEqual(path.recentClicks(at: 2.3, window: 0.5).count, 1)
        XCTAssertEqual(path.recentClicks(at: 3.0, window: 0.5).count, 0)
    }
}

final class AspectTests: XCTestCase {
    func testResolutionRules() throws {
        let d = ExportSettings(codec: "hevc", aspect: "16:9", resolution: [1920, 1080], fps: 60)
        XCTAssertEqual(try OutputSizing.resolve(aspect: nil, resolution: nil, defaults: d), CanvasSize(width: 1920, height: 1080))
        XCTAssertEqual(try OutputSizing.resolve(aspect: "9:16", resolution: nil, defaults: d), CanvasSize(width: 1080, height: 1920))
        XCTAssertEqual(try OutputSizing.resolve(aspect: "1:1", resolution: nil, defaults: d), CanvasSize(width: 1080, height: 1080))
        XCTAssertEqual(try OutputSizing.resolve(aspect: "9:16", resolution: "4k", defaults: d), CanvasSize(width: 2160, height: 3840))
        XCTAssertEqual(try OutputSizing.resolve(aspect: nil, resolution: "1440p", defaults: d), CanvasSize(width: 2560, height: 1440))
        XCTAssertEqual(try OutputSizing.resolve(aspect: nil, resolution: "1280x720", defaults: d), CanvasSize(width: 1280, height: 720))
        XCTAssertEqual(try OutputSizing.resolve(aspect: "9:16", resolution: nil, width: 720, defaults: d), CanvasSize(width: 720, height: 1280))
        XCTAssertEqual(try OutputSizing.resolve(aspect: nil, resolution: nil, width: 1281, defaults: d), CanvasSize(width: 1282, height: 720), "even dimensions")
        XCTAssertThrowsCode(try OutputSizing.resolve(aspect: "9:16", resolution: "1920x1080", defaults: d), .invalidValue)
        XCTAssertThrowsCode(try OutputSizing.resolve(aspect: "5:4", resolution: nil, defaults: d), .invalidValue)
        XCTAssertThrowsCode(try OutputSizing.resolve(aspect: nil, resolution: "huge", defaults: d), .invalidValue)
    }

    func testCardFitsTheCanvas() {
        // 16:9 source in a 16:9 canvas: padding on all sides.
        let wide = CardLayout.cardSize(canvas: CanvasSize(width: 1920, height: 1080), padding: 0.1, sourceAspect: 16.0 / 9.0)
        XCTAssertEqual(wide.y, 1080 - 2 * 108, accuracy: 1e-9)
        XCTAssertEqual(wide.x / wide.y, 16.0 / 9.0, accuracy: 1e-9)
        // The same source in 9:16 fits the width and keeps its aspect; background above and below.
        let tall = CardLayout.cardSize(canvas: CanvasSize(width: 1080, height: 1920), padding: 0.1, sourceAspect: 16.0 / 9.0)
        XCTAssertEqual(tall.x, 1080 - 2 * 108, accuracy: 1e-9)
        XCTAssertEqual(tall.x / tall.y, 16.0 / 9.0, accuracy: 1e-9)
        XCTAssertLessThan(tall.y, 1920 / 2)
        // Square.
        let square = CardLayout.cardSize(canvas: CanvasSize(width: 1080, height: 1080), padding: 0, sourceAspect: 16.0 / 9.0)
        XCTAssertEqual(square.x, 1080, accuracy: 1e-9)
        // A tall source in a wide canvas is limited by height.
        let narrow = CardLayout.cardSize(canvas: CanvasSize(width: 1920, height: 1080), padding: 0, sourceAspect: 0.5)
        XCTAssertEqual(narrow.y, 1080, accuracy: 1e-9)
        XCTAssertEqual(narrow.x, 540, accuracy: 1e-9)
    }
}

final class TimeMappingTests: XCTestCase {
    func testTimelineToSourceFrameTimeWithSpeedAndCuts() throws {
        var project = Project.make(name: "T", size: [1920, 1080], fps: 60, duration: 12)
        try project.run(#"[{"op":"edit.speed","start":10,"end":11,"factor":4,"source":true},{"op":"edit.delete-range","start":1,"end":2,"source":true}]"#)
        let composer = FrameComposer(project: project, cursor: nil)
        let size = CGSize(width: 1920, height: 1080)
        let canvas = CanvasSize(width: 640, height: 360)
        func source(_ t: Double) throws -> Double { try composer.compose(timelineTime: t, canvas: canvas, sourceSize: size).sourceTime }
        XCTAssertEqual(try source(0.5), 0.5, accuracy: 1e-9)
        XCTAssertEqual(try source(1.5), 2.5, accuracy: 1e-9, "after the cut")
        // Source 10...11 at 4x lasts 0.25 s on the timeline starting at 9.0.
        XCTAssertEqual(try source(9.0), 10.0, accuracy: 1e-9)
        XCTAssertEqual(try source(9.125), 10.5, accuracy: 1e-9)
        XCTAssertEqual(try source(9.25), 11.0, accuracy: 1e-9)
        XCTAssertEqual(try composer.compose(timelineTime: 9.1, canvas: canvas, sourceSize: size).speed, 4)
        XCTAssertEqual(composer.timelineDuration, 10.25, accuracy: 1e-9)
        XCTAssertEqual(try source(10.25), 12.0, accuracy: 1e-6, "the very end maps to the end of the source")
        XCTAssertThrowsCode(try source(10.5), .outOfRange)
        XCTAssertThrowsCode(try source(-0.5), .outOfRange)
    }

    func testExportFrameCountAndRangeValidation() {
        XCTAssertEqual(Exporter.frameCount(duration: 10.1, fps: 60), 606)
        XCTAssertEqual(Exporter.frameCount(duration: 1, fps: 30), 30)
        XCTAssertEqual(Exporter.frameCount(duration: 0.001, fps: 30), 1)
    }

    func testClickEffectLastsALimitedTimeOnTheTimeline() throws {
        let events: [CursorEvent] = [.move(t: 0, nx: 0.5, ny: 0.5), .click(t: 5, nx: 0.5, ny: 0.5), .click(t: 5.05, nx: 0.5, ny: 0.5, down: false)]
        var project = Project.make(name: "T", size: [1920, 1080], fps: 60, duration: 12)
        project.cursor.clickEffect = .ripple
        let composer = FrameComposer(project: project, cursor: CursorTrack(meta: nil, events: events))
        let size = CGSize(width: 1920, height: 1080), canvas = CanvasSize(width: 640, height: 360)
        XCTAssertEqual(try composer.compose(timelineTime: 5.2, canvas: canvas, sourceSize: size).clicks.count, 1)
        XCTAssertEqual(try composer.compose(timelineTime: 5.2, canvas: canvas, sourceSize: size).clicks[0].progress, 0.2 / 0.55, accuracy: 1e-9)
        XCTAssertEqual(try composer.compose(timelineTime: 6.0, canvas: canvas, sourceSize: size).clicks.count, 0)
        XCTAssertEqual(try composer.compose(timelineTime: 4.9, canvas: canvas, sourceSize: size).clicks.count, 0)
        project.cursor.visible = false
        let hidden = FrameComposer(project: project, cursor: CursorTrack(meta: nil, events: events))
        let d = try hidden.compose(timelineTime: 5.2, canvas: canvas, sourceSize: size)
        XCTAssertNil(d.cursor)
        XCTAssertTrue(d.clicks.isEmpty)
    }
}

final class TwoAspectTests: XCTestCase {
    func testCanvasSizesOf43And34() {
        XCTAssertEqual(OutputSizing.canvas(aspect: .standard, shortSide: 1080), CanvasSize(width: 1440, height: 1080))
        XCTAssertEqual(OutputSizing.canvas(aspect: .portrait, shortSide: 1080), CanvasSize(width: 1080, height: 1440))
        XCTAssertEqual(OutputSizing.canvas(aspect: .standard, shortSide: 1440), CanvasSize(width: 1920, height: 1440))
        XCTAssertEqual(OutputSizing.canvas(aspect: .portrait, shortSide: 1440), CanvasSize(width: 1440, height: 1920))
        XCTAssertEqual(OutputSizing.canvas(aspect: .standard, shortSide: 2160), CanvasSize(width: 2880, height: 2160))
        XCTAssertEqual(AspectRatio.allCases.map(\.rawValue), ["source", "16:9", "4:3", "1:1", "3:4", "9:16"])
        XCTAssertEqual(AspectRatio.source.displayName, "原比例")
        XCTAssertEqual(AspectRatio.widescreen.displayName, "16:9")
        XCTAssertEqual(AspectRatio.portrait.displayName, "3:4")
        XCTAssertEqual(try AspectRatio.parse(" 4:3 "), .standard)
        XCTAssertEqual(try AspectRatio.parse(" source "), .source)
        XCTAssertEqual(AspectRatio.nearest(width: 1440, height: 1080), .standard)
        XCTAssertEqual(AspectRatio.nearest(width: 1080, height: 1440), .portrait)
        XCTAssertNotEqual(AspectRatio.nearest(width: 3024, height: 1964), .source)
        XCTAssertNotEqual(AspectRatio.nearest(width: 1662, height: 1080), .source)
        let d = ExportSettings(codec: "hevc", aspect: "16:9", resolution: [1920, 1080], fps: 60)
        XCTAssertEqual(try OutputSizing.resolve(aspect: "4:3", resolution: nil, defaults: d), CanvasSize(width: 1440, height: 1080))
        XCTAssertEqual(try OutputSizing.resolve(aspect: "3:4", resolution: "1440p", defaults: d), CanvasSize(width: 1440, height: 1920))
    }

    func testSourceAspectSizingAndPlan() throws {
        // 3024x1964 (~1.5397) scaled to shortSide 1080 -> 1662x1080 (even).
        let c = OutputSizing.canvas(aspect: .source, shortSide: 1080, sourceSize: [3024, 1964])
        XCTAssertEqual(c, CanvasSize(width: 1662, height: 1080))
        XCTAssertEqual(c.width % 2, 0)
        XCTAssertEqual(c.height % 2, 0)
        XCTAssertEqual(Double(c.width) / Double(c.height), 3024.0 / 1964.0, accuracy: 0.002)

        // Portrait source scaled to shortSide 1080 -> 1080x1662.
        XCTAssertEqual(OutputSizing.canvas(aspect: .source, shortSide: 1080, sourceSize: [1964, 3024]),
                       CanvasSize(width: 1080, height: 1662))

        // Nil / invalid sourceSize falls back to 16:9.
        XCTAssertEqual(OutputSizing.canvas(aspect: .source, shortSide: 1080, sourceSize: nil),
                       CanvasSize(width: 1920, height: 1080))
        XCTAssertEqual(OutputSizing.canvas(aspect: .source, shortSide: 1080, sourceSize: [0, 1080]),
                       CanvasSize(width: 1920, height: 1080))
        XCTAssertEqual(AspectRatio.source.ratio(sourceSize: [3024, 1964]), 3024.0 / 1964.0, accuracy: 1e-9)
        XCTAssertEqual(AspectRatio.source.ratio(sourceSize: nil), 16.0 / 9.0, accuracy: 1e-9)
        XCTAssertEqual(AspectRatio.standard.ratio(sourceSize: [3024, 1964]), 4.0 / 3.0, accuracy: 1e-9)

        // OutputSizing.resolve with sourceSize (including stale stored resolution).
        let stale = ExportSettings(codec: "hevc", aspect: "source", resolution: [1920, 1080], fps: 60)
        XCTAssertEqual(try OutputSizing.resolve(aspect: nil, resolution: nil, defaults: stale, sourceSize: [3024, 1964]),
                       CanvasSize(width: 1662, height: 1080))
        XCTAssertEqual(try OutputSizing.resolve(aspect: "source", resolution: "1440p", defaults: stale, sourceSize: [3024, 1964]),
                       CanvasSize(width: 2218, height: 1440))
        XCTAssertEqual(try OutputSizing.resolve(aspect: "source", resolution: nil, width: 1280, defaults: stale, sourceSize: [3024, 1964]),
                       CanvasSize(width: 1280, height: 832))
        XCTAssertEqual(try OutputSizing.resolve(aspect: "source", resolution: "1662x1080", defaults: stale, sourceSize: [3024, 1964]),
                       CanvasSize(width: 1662, height: 1080))
        XCTAssertThrowsCode(try OutputSizing.resolve(aspect: "source", resolution: "1920x1080", defaults: stale, sourceSize: [3024, 1964]), .invalidValue)

        // ExportPlan.resolve uses project.sources.screen.size and sorts .source first.
        let p = Project.make(name: "MacBook", size: [3024, 1964], fps: 60, duration: 10)
        let out = URL(fileURLWithPath: "/tmp/x/demo.mp4")
        let single = try ExportPlan.resolve(project: p, output: out, codec: nil, aspect: "source", aspects: nil,
                                            resolution: nil, fps: nil, range: nil)
        XCTAssertEqual(single.items.map(\.aspect), ["source"])
        XCTAssertEqual(single.items.map(\.output.lastPathComponent), ["demo.mp4"])
        XCTAssertEqual(single.items[0].canvas, CanvasSize(width: 1662, height: 1080))

        let multi = try ExportPlan.resolve(project: p, output: out, codec: nil, aspect: nil, aspects: ["3:4", "source"],
                                           resolution: nil, fps: nil, range: nil)
        XCTAssertEqual(multi.items.map(\.aspect), ["source", "3:4"])
        XCTAssertEqual(multi.items.map(\.output.lastPathComponent), ["demo-source.mp4", "demo-3x4.mp4"])
        XCTAssertEqual(multi.items.map(\.canvas), [CanvasSize(width: 1662, height: 1080), CanvasSize(width: 1080, height: 1440)])
    }

    func testStyleUnitFollowsTheShortSide() {
        XCTAssertEqual(CanvasSize(width: 1920, height: 1080).styleUnit, 1, accuracy: 1e-12)
        XCTAssertEqual(CanvasSize(width: 1080, height: 1920).styleUnit, 1, accuracy: 1e-12)
        XCTAssertEqual(CanvasSize(width: 1080, height: 1080).styleUnit, 1, accuracy: 1e-12)
        XCTAssertEqual(CanvasSize(width: 1440, height: 1080).styleUnit, 1, accuracy: 1e-12)
        XCTAssertEqual(CanvasSize(width: 1080, height: 1440).styleUnit, 1, accuracy: 1e-12)
        XCTAssertEqual(CanvasSize(width: 1920, height: 1440).styleUnit, 4.0 / 3.0, accuracy: 1e-12)
        XCTAssertEqual(CanvasSize(width: 1280, height: 720).styleUnit, 2.0 / 3.0, accuracy: 1e-12, "same as before for 16:9")
        XCTAssertEqual(CanvasSize(width: 720, height: 1280).styleUnit, 2.0 / 3.0, accuracy: 1e-12)
    }

    func testFileNaming() {
        let out = URL(fileURLWithPath: "/tmp/x/demo.mp4")
        XCTAssertEqual(ExportPlan.itemURL(output: out, aspect: "4:3", multiple: false).path, "/tmp/x/demo.mp4")
        XCTAssertEqual(ExportPlan.itemURL(output: out, aspect: "4:3", multiple: true).path, "/tmp/x/demo-4x3.mp4")
        XCTAssertEqual(ExportPlan.itemURL(output: out, aspect: "3:4", multiple: true).path, "/tmp/x/demo-3x4.mp4")
        XCTAssertEqual(ExportPlan.itemURL(output: URL(fileURLWithPath: "/tmp/x/demo"), aspect: "9:16", multiple: true).path, "/tmp/x/demo-9x16")
    }

    func testPlanResolve() throws {
        var p = Project.make(name: "T", size: [1920, 1080], fps: 60, duration: 10)
        let out = URL(fileURLWithPath: "/tmp/x/demo.mp4")
        func plan(aspect: String? = nil, aspects: [String]? = nil, resolution: String? = nil) throws -> ExportPlan {
            try ExportPlan.resolve(project: p, output: out, codec: nil, aspect: aspect, aspects: aspects, resolution: resolution, fps: nil, range: nil)
        }
        // Default: the project's export aspects (one: the file name is used as is).
        let one = try plan()
        XCTAssertEqual(one.items.map(\.output.lastPathComponent), ["demo.mp4"])
        XCTAssertEqual(one.items[0].canvas, CanvasSize(width: 1920, height: 1080))
        // Several, given out of order: case order, suffixes, same fps and codec.
        let two = try plan(aspects: ["3:4", "4:3"])
        XCTAssertEqual(two.items.map(\.aspect), ["4:3", "3:4"])
        XCTAssertEqual(two.items.map(\.output.lastPathComponent), ["demo-4x3.mp4", "demo-3x4.mp4"])
        XCTAssertEqual(two.items.map(\.canvas), [CanvasSize(width: 1440, height: 1080), CanvasSize(width: 1080, height: 1440)])
        XCTAssertEqual(try plan(aspects: ["4:3", "3:4"], resolution: "1440p").items.map(\.canvas),
                       [CanvasSize(width: 1920, height: 1440), CanvasSize(width: 1440, height: 1920)])
        // One name in the list is still one file.
        XCTAssertEqual(try plan(aspects: ["3:4"]).items.map(\.output.lastPathComponent), ["demo.mp4"])
        // The project's setting drives the default.
        p.export.exportAspects = ["4:3", "3:4"]
        XCTAssertEqual(try plan().items.map(\.output.lastPathComponent), ["demo-4x3.mp4", "demo-3x4.mp4"])
        // Errors.
        XCTAssertThrowsCode(try plan(aspect: "4:3", aspects: ["3:4"]), .invalidValue)
        XCTAssertThrowsCode(try plan(aspects: ["4:3", "4:3"]), .invalidValue)
        XCTAssertThrowsCode(try plan(aspects: []), .invalidValue)
        XCTAssertThrowsCode(try plan(aspects: ["4:3", "7:5"]), .invalidValue)
        do {
            _ = try plan(aspects: ["4:3", "3:4"], resolution: "1440x1080")
            XCTFail("exact size with several aspects must fail")
        } catch let e as LaochenError {
            XCTAssertEqual(e.code, .invalidValue)
            XCTAssertTrue(e.hint?.contains("1080p") == true)
        }
        // An exact size is fine for one aspect.
        XCTAssertEqual(try plan(aspect: "4:3", resolution: "1440x1080").items[0].canvas, CanvasSize(width: 1440, height: 1080))
    }
}
