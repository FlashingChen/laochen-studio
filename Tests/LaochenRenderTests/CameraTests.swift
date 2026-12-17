import Foundation
import LaochenCore
@testable import LaochenRender
import XCTest

final class CameraPathTests: XCTestCase {
    private let clip = [Clip(id: "c1", sourceStart: 0, sourceEnd: 20)]

    private func path(_ zooms: [ZoomSegment], cursor: CursorTrack? = nil) -> CameraPath {
        let map = TimeMap(clips: clip)
        let cp = cursor.map { CursorPath(track: $0, smoothing: 0) }
        return CameraPath(zooms: ZoomTimeline(segments: zooms, timeMap: map), timeMap: map, cursor: cp)
    }

    func testZoomsInHoldsAndZoomsOut() {
        let p = path([ZoomSegment(id: "z1", start: 2, end: 6, center: [0.3, 0.6], scale: 2)])
        XCTAssertEqual(p.state(atTimeline: 1.9).magnification, 1, accuracy: 1e-6, "still before the segment")
        XCTAssertNil(p.state(atTimeline: 1.9).segmentId)
        let mid = p.state(atTimeline: 4)
        XCTAssertEqual(mid.magnification, 2, accuracy: 0.01)
        XCTAssertEqual(mid.amount, 1, accuracy: 0.01)
        XCTAssertEqual(mid.center.x, 0.3, accuracy: 0.01)
        XCTAssertEqual(mid.center.y, 0.6, accuracy: 0.01)
        XCTAssertEqual(mid.segmentId, "z1")
        let entering = p.state(atTimeline: 2.25).magnification
        XCTAssertGreaterThan(entering, 1.1)
        XCTAssertLessThan(entering, 1.9, "a move, not a cut")
        XCTAssertLessThan(p.state(atTimeline: 6.0).magnification, 1.6, "mostly out by the segment end")
        XCTAssertEqual(p.state(atTimeline: 7.0).magnification, 1, accuracy: 0.01)
    }

    func testNoJumpsAnywhere() {
        let p = path([ZoomSegment(id: "z1", start: 1, end: 3, center: [0.2, 0.2], scale: 2.5),
                      ZoomSegment(id: "z2", start: 3.4, end: 5, center: [0.8, 0.7], scale: 1.6, ease: .out),
                      ZoomSegment(id: "z3", start: 9, end: 10, center: [0.5, 0.9], scale: 3)])
        var prev = p.state(atTimeline: 0)
        var t = 1.0 / 240
        while t < 20 {
            let s = p.state(atTimeline: t)
            XCTAssertLessThan(abs(log(s.magnification) - log(prev.magnification)), 0.03, "magnification jumps at \(t)")
            XCTAssertLessThan(abs(s.center.x - prev.center.x) + abs(s.center.y - prev.center.y), 0.03, "focus jumps at \(t)")
            XCTAssertLessThan(abs(s.amount - prev.amount), 0.05, "focus pull jumps at \(t)")
            prev = s
            t += 1.0 / 240
        }
    }

    func testCloseSegmentsAreBridged() {
        let close = path([ZoomSegment(id: "z1", start: 1, end: 3, center: [0.3, 0.3], scale: 2),
                          ZoomSegment(id: "z2", start: 3.5, end: 6, center: [0.7, 0.7], scale: 2)])
        var lowest = Double.infinity
        for i in 0...40 { lowest = min(lowest, close.state(atTimeline: 2.5 + Double(i) * 0.05).magnification) }
        XCTAssertGreaterThan(lowest, 1.8, "pans from one to the next without zooming out")
        XCTAssertEqual(close.state(atTimeline: 5).center.x, 0.7, accuracy: 0.01)

        let far = path([ZoomSegment(id: "z1", start: 1, end: 3, center: [0.3, 0.3], scale: 2),
                        ZoomSegment(id: "z2", start: 6, end: 8, center: [0.7, 0.7], scale: 2)])
        XCTAssertEqual(far.state(atTimeline: 5).magnification, 1, accuracy: 0.01, "zooms out over a long gap")
    }

    func testZoomsOutAimedAtTheNextSegment() {
        // While fully out, the camera already aims at the next segment, so it grows from there.
        let p = path([ZoomSegment(id: "z1", start: 1, end: 2, center: [0.8, 0.8], scale: 2),
                      ZoomSegment(id: "z2", start: 6, end: 8, center: [0.25, 0.3], scale: 2)])
        let before = p.state(atTimeline: 5.99)
        XCTAssertEqual(before.center.x, 0.25, accuracy: 0.02)
        XCTAssertEqual(before.center.y, 0.3, accuracy: 0.02)
    }

    func testAutoSegmentsFollowTheCursorManualOnesDoNot() {
        // The pointer walks from the center to the right edge during the segment.
        var events: [CursorEvent] = []
        for i in 0...200 { events.append(.move(t: Double(i) * 0.05, nx: min(0.5 + Double(i) * 0.01, 0.98), ny: 0.5)) }
        let track = CursorTrack(meta: nil, events: events)
        let auto = path([ZoomSegment(id: "z1", start: 0.5, end: 8, center: [0.5, 0.5], scale: 2, origin: .auto)], cursor: track)
        let manual = path([ZoomSegment(id: "z1", start: 0.5, end: 8, center: [0.5, 0.5], scale: 2, origin: .manual)], cursor: track)
        XCTAssertGreaterThan(auto.state(atTimeline: 6).center.x, 0.7, "follows the pointer")
        XCTAssertLessThanOrEqual(auto.state(atTimeline: 6).center.x, 0.75 + 1e-9, "never shows past the card edge at 2x")
        XCTAssertEqual(manual.state(atTimeline: 6).center.x, 0.5, accuracy: 0.01, "manual framing is kept")
    }

    /// Largest distance between the cursor and the camera's aim, in half views (above 1 = out of view).
    private func worstOffset(_ p: CameraPath, _ c: CursorPath, scale: Double, _ range: ClosedRange<Double>) -> Double {
        stride(from: range.lowerBound, through: range.upperBound, by: 1.0 / 120).map { t in
            let f = p.state(atTimeline: t).center, q = c.position(at: t)!
            return max(abs(q.x - f.x), abs(q.y - f.y)) * 2 * scale
        }.max() ?? 0
    }

    func testFollowKeepsAFastCursorInView() {
        // Rests, crosses 60% of the screen in 0.4 s, rests.
        var events: [CursorEvent] = []
        for i in 0...720 {
            let t = Double(i) / 120, u = min(max((t - 3) / 0.4, 0), 1)
            events.append(.move(t: t, nx: 0.25 + 0.6 * u * u * (3 - 2 * u), ny: 0.5))
        }
        let track = CursorTrack(meta: nil, events: events)
        let p = path([ZoomSegment(id: "z1", start: 0.5, end: 6, center: [0.25, 0.5], scale: 2, origin: .auto)], cursor: track)
        XCTAssertLessThan(worstOffset(p, CursorPath(track: track, smoothing: 0), scale: 2, 2...5), 1, "never leaves the view")
        XCTAssertEqual(p.state(atTimeline: 2.8).center.x, 0.25, accuracy: 1e-3, "does not move long before the cursor")
        XCTAssertEqual(p.state(atTimeline: 3.9).center.x, p.state(atTimeline: 5).center.x, accuracy: 0.01, "has arrived")
    }

    func testShotsFrameWhereTheCursorStays() {
        func plan(_ xs: [(seconds: Double, x: Double)]) -> [ShotPlan.Shot] {
            var t = 0.0, points: [(t: Double, p: Vec2)] = []
            for s in xs { for _ in 0..<Int(s.seconds * 120) { points.append((t, Vec2(s.x, 0.5))); t += 1.0 / 120 } }
            return ShotPlan(points: points, scale: 2, framing: Vec2(0.3, 0.5), parameters: .init()).shots
        }
        XCTAssertEqual(plan([(1, 0.3), (0.1, 0.4), (1, 0.3)]).count, 1, "a flick inside the view is ignored")
        let away = plan([(1, 0.3), (0.1, 0.6), (1, 0.7)])
        XCTAssertEqual(away.count, 2)
        XCTAssertEqual(away[1].start, 1, accuracy: 0.02, "leaves as the cursor leaves")
        XCTAssertEqual(away[1].aim.x, 0.7, accuracy: 0.02, "one move to where the cursor ends up")
        XCTAssertEqual(plan([(1, 0.3), (0.06, 0.6), (0.06, 0.9), (1, 0.7)]).count, 2, "no shots of places passed through")
    }

    func testClosingInOnAManualSegmentWaitsForTheCursor() {
        // The cursor works at 0.3 until 4 s and then goes to 0.75; the second segment starts at 4.4 s.
        let events = (0...900).map { i -> CursorEvent in
            let t = Double(i) / 120, u = min(max((t - 4) / 0.3, 0), 1)
            return .move(t: t, nx: 0.3 + 0.45 * u, ny: 0.5)
        }
        let p = path([ZoomSegment(id: "z1", start: 1, end: 3.5, center: [0.3, 0.5], scale: 2),
                      ZoomSegment(id: "z2", start: 4.4, end: 7, center: [0.75, 0.5], scale: 2)],
                     cursor: CursorTrack(meta: nil, events: events))
        XCTAssertEqual(p.state(atTimeline: 3.8).center.x, 0.3, accuracy: 1e-3, "still framing the cursor")
        XCTAssertEqual(p.state(atTimeline: 3.8).magnification, 2, accuracy: 0.01)
        XCTAssertEqual(p.state(atTimeline: 5.2).center.x, 0.75, accuracy: 0.01)
    }

    func testSmallMovementsDoNotMoveTheCamera() {
        // Wiggles over half of the zoomed view.
        let events = (0...960).map { i -> CursorEvent in
            let t = Double(i) / 120
            return .move(t: t, nx: 0.5 + 0.12 * sin(t * 5), ny: 0.5 + 0.12 * cos(t * 4))
        }
        let p = path([ZoomSegment(id: "z1", start: 1, end: 4, center: [0.5, 0.5], scale: 2, origin: .auto),
                      ZoomSegment(id: "z2", start: 4.5, end: 7, center: [0.55, 0.45], scale: 2, origin: .auto)],
                     cursor: CursorTrack(meta: nil, events: events))
        for t in stride(from: 1.0, to: 6.5, by: 0.05) {
            XCTAssertEqual(p.state(atTimeline: t).center.x, 0.5, accuracy: 1e-6, "moved at \(t)")
            XCTAssertEqual(p.state(atTimeline: t).center.y, 0.5, accuracy: 1e-6, "moved at \(t)")
        }
    }

    func testDeterministic() {
        let z = [ZoomSegment(id: "z1", start: 1, end: 3, center: [0.2, 0.7], scale: 2.2)]
        XCTAssertEqual(path(z).state(atTimeline: 1.337), path(z).state(atTimeline: 1.337))
    }
}

final class ComposerMotionTests: XCTestCase {
    private let canvas = CanvasSize(width: 1280, height: 720)
    private let source = CGSize(width: 1280, height: 720)

    private func project(zoom: Bool) -> Project {
        var p = Project.make(name: "t", duration: 10)
        if zoom { p.zoomSegments = [ZoomSegment(id: "z1", start: 2, end: 6, center: [0.2, 0.3], scale: 2.5)] }
        return p
    }

    func testMotionBlurOnlyWhileMoving() throws {
        let c = FrameComposer(project: project(zoom: true), cursor: nil)
        XCTAssertEqual(try c.compose(timelineTime: 1, canvas: canvas, sourceSize: source).cardSamples.count, 1, "still camera")
        XCTAssertEqual(try c.compose(timelineTime: 4, canvas: canvas, sourceSize: source).cardSamples.count, 1, "settled zoom")
        let moving = try c.compose(timelineTime: 2.15, canvas: canvas, sourceSize: source)
        XCTAssertGreaterThan(moving.cardSamples.count, 1, "zooming in blurs")
        XCTAssertLessThanOrEqual(moving.cardSamples.count, FrameComposer.maxCardSamples)
        XCTAssertEqual(try c.compose(timelineTime: 2.15, canvas: canvas, sourceSize: source, shutter: 0).cardSamples.count, 1)
    }

    /// The zoom moves in one go: every card corner speeds up once and slows down once, with no stall between.
    func testZoomInAndOutHaveOneSpeedPeak() throws {
        for (center, scale) in [([0.8, 0.7], 2.0), ([0.2, 0.3], 2.5), ([0.5, 0.5], 1.5), ([0.95, 0.05], 4.0)] {
            var p = Project.make(name: "t", duration: 10)
            p.zoomSegments = [ZoomSegment(id: "z1", start: 2, end: 6, center: center, scale: scale)]
            let c = FrameComposer(project: p, cursor: nil)
            for range in [2.0...3.5, 5.6...7.5] {
                for corner in [Vec2(-1, -1), Vec2(1, -1), Vec2(1, 1), Vec2(-1, 1)] {
                    var speeds: [Double] = []
                    var last: Vec2?
                    for t in stride(from: range.lowerBound, through: range.upperBound, by: 1.0 / 60) {
                        let d = try c.compose(timelineTime: t, canvas: canvas, sourceSize: source, shutter: 0)
                        let q = d.localToCanvas.apply(Vec2(corner.x * d.cardSize.x / 2, corner.y * d.cardSize.y / 2))!
                        if let l = last { speeds.append(FrameComposer.length(q - l)) }
                        last = q
                    }
                    let peak = speeds.indices.max { speeds[$0] < speeds[$1] }!
                    for i in 1..<speeds.count {
                        if i <= peak { XCTAssertGreaterThanOrEqual(speeds[i], speeds[i - 1] - 0.05, "stall, zoom \(scale) at \(center)") }
                        else { XCTAssertLessThanOrEqual(speeds[i], speeds[i - 1] + 0.05, "second push, zoom \(scale) at \(center)") }
                    }
                }
            }
        }
    }

    func testCursorHidesWhenIdleAndTiltsWhenMoving() throws {
        // Moves right quickly until 1 s, then nothing until a move at 6 s.
        var events: [CursorEvent] = []
        for i in 0...20 { events.append(.move(t: Double(i) * 0.05, nx: 0.2 + Double(i) * 0.02, ny: 0.5)) }
        events.append(.move(t: 6, nx: 0.5, ny: 0.5))
        let track = CursorTrack(meta: nil, events: events)
        var p = project(zoom: false)
        p.cursor.smoothing = 0.3
        let c = FrameComposer(project: p, cursor: track)
        let moving = try c.compose(timelineTime: 0.5, canvas: canvas, sourceSize: source)
        XCTAssertEqual(moving.cursor?.opacity ?? 0, 1, accuracy: 1e-9)
        XCTAssertGreaterThan(moving.cursor?.rotation ?? 0, 0.02, "leans while moving right")
        XCTAssertGreaterThan(moving.cursorSamples.count, 1, "fast pointer is blurred")
        XCTAssertEqual(try c.compose(timelineTime: 2.5, canvas: canvas, sourceSize: source).cursor?.opacity ?? 0, 1, accuracy: 1e-9,
                       "visible shortly after the last move")
        XCTAssertNil(try c.compose(timelineTime: 4, canvas: canvas, sourceSize: source).cursor, "hidden while idle")
        XCTAssertEqual(try c.compose(timelineTime: 6, canvas: canvas, sourceSize: source).cursor?.opacity ?? 0, 1, accuracy: 1e-9,
                       "back when it moves")

        p.cursor.hideWhenIdle = false
        let keep = FrameComposer(project: p, cursor: track)
        XCTAssertEqual(try keep.compose(timelineTime: 4, canvas: canvas, sourceSize: source).cursor?.opacity ?? 0, 1, accuracy: 1e-9)
        let still = try keep.compose(timelineTime: 4, canvas: canvas, sourceSize: source)
        XCTAssertEqual(still.cursor?.rotation ?? 1, 0, accuracy: 1e-6)
        XCTAssertEqual(still.cursorSamples.count, 1)
    }
}

final class ZoomFramingTests: XCTestCase {
    private let canvas = CanvasSize(width: 1920, height: 1080)
    private var card: Vec2 { CardLayout.cardSize(canvas: canvas, padding: 0.08, sourceAspect: 16.0 / 9.0) }

    func testVisibleRectIsOneOverScaleAndClampsAtEdges() {
        let r = ZoomFraming.visibleRect(center: Vec2(0.5, 0.5), scale: 2, canvas: canvas, cardSize: card)
        XCTAssertEqual(r.width, 0.5, accuracy: 1e-9)
        XCTAssertEqual(r.height, 0.5, accuracy: 1e-9)
        XCTAssertEqual(r.center.x, 0.5, accuracy: 1e-9)
        let corner = ZoomFraming.visibleRect(center: Vec2(0.1, 0.1), scale: 2, canvas: canvas, cardSize: card)
        XCTAssertEqual(corner.minX, 0, accuracy: 1e-9)
        XCTAssertEqual(corner.minY, 0, accuracy: 1e-9)
        XCTAssertEqual(corner.width, 0.5, accuracy: 1e-9, "the camera clamps; the view keeps its size")
        XCTAssertEqual(ZoomFraming.clampCenter(Vec2(0.1, 0.95), scale: 2, canvas: canvas, cardSize: card), Vec2(0.25, 0.75))
    }

    func testScaleForWidthRoundTrips() {
        for s in [1.4, 2.0, 3.3] {
            let w = ZoomFraming.visibleRect(center: Vec2(0.5, 0.5), scale: s, canvas: canvas, cardSize: card).width
            XCTAssertEqual(ZoomFraming.scale(forVisibleWidth: w, canvas: canvas, cardSize: card), s, accuracy: 1e-6)
        }
        XCTAssertEqual(ZoomFraming.scale(forVisibleWidth: 5, canvas: canvas, cardSize: card), 1)
    }

    func testVerticalCanvasShowsOneOverScaleOfTheWidth() {
        let v = CanvasSize(width: 1080, height: 1920)
        let c = CardLayout.cardSize(canvas: v, padding: 0.08, sourceAspect: 16.0 / 9.0)
        let r = ZoomFraming.visibleRect(center: Vec2(0.5, 0.5), scale: 2, canvas: v, cardSize: c)
        XCTAssertEqual(r.width, 0.5, accuracy: 1e-9)
        XCTAssertEqual(r.height, 1, accuracy: 1e-9, "the whole height fits")
    }

    func testPaddingForExtentRoundTrips() {
        for p in [0.0, 0.05, 0.12, 0.3] {
            let s = CardLayout.cardSize(canvas: canvas, padding: p, sourceAspect: 16.0 / 9.0)
            XCTAssertEqual(CardLayout.padding(forExtent: s.x, horizontal: true, canvas: canvas, sourceAspect: 16.0 / 9.0), p, accuracy: 1e-6)
            XCTAssertEqual(CardLayout.padding(forExtent: s.y, horizontal: false, canvas: canvas, sourceAspect: 16.0 / 9.0), p, accuracy: 1e-6)
        }
        XCTAssertEqual(CardLayout.padding(forExtent: 99999, horizontal: true, canvas: canvas, sourceAspect: 16.0 / 9.0), 0)
        XCTAssertEqual(CardLayout.padding(forExtent: 1, horizontal: true, canvas: canvas, sourceAspect: 16.0 / 9.0), Limits.maxPadding)
    }
}
