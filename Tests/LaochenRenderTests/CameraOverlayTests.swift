import XCTest
import LaochenCore
@testable import LaochenRender

final class CameraOverlayTests: XCTestCase {
    private let cameraAspect = 1760.0 / 1328.0
    private let portrait = CanvasSize(width: 1080, height: 1440)
    private let landscape43 = CanvasSize(width: 1440, height: 1080)
    private let wide = CanvasSize(width: 1920, height: 1080)

    private func card(_ canvas: CanvasSize, sourceAspect: Double = 16.0 / 9.0) -> Vec2 {
        CardLayout.cardSize(canvas: canvas, padding: 0.08, sourceAspect: sourceAspect)
    }

    private func overlay(_ segments: [(Double, Double, CameraMode)], duration: Double = 20, clips: [Clip]? = nil,
                         layouts: [String: CameraLayout] = [:]) -> CameraOverlay {
        var p = Project.make(name: "T", size: [1920, 1080], fps: 30, duration: duration)
        if let clips { p.timeline.clips = clips }
        let settings = CameraSettings(segments: segments.enumerated().map { CameraSegment(id: "cam\($0.offset + 1)", start: $0.element.0, end: $0.element.1, mode: $0.element.2) },
                                      layouts: layouts)
        return CameraOverlay(settings: settings, timeMap: p.timeMap)
    }

    // MARK: Rectangles

    func testDefaultWindowIn34StraddlesTheCardsTopEdgeAtTheTopRight() {
        // 3:4 canvas, the padding of 3:4 (0.008) and two screen shapes: 16:10 (3022x1726) and 4:3 (1440x1080).
        for sourceAspect in [3022.0 / 1726.0, 4.0 / 3.0] {
            let pad = StyleSettings().effectivePadding(aspect: "3:4")
            let c = CardLayout.cardSize(canvas: portrait, padding: pad, sourceAspect: sourceAspect)
            let cardTop = CardLayout.flatCenter(canvas: portrait, cardSize: c).y - c.y / 2
            let r = CameraOverlay.windowRect(canvas: portrait, cardSize: c, layout: nil)
            XCTAssertEqual(r.width, 0.27 * 1080, accuracy: 1e-9)
            XCTAssertEqual(r.height, r.width, accuracy: 1e-9)
            XCTAssertEqual(1080 - r.maxX, 0.05 * 1080, accuracy: 1e-9, "right edge 0.05 x width from the canvas edge")
            XCTAssertEqual(cardTop - r.y, 0.62 * r.height, accuracy: 1e-9, "62% above the card top")
            XCTAssertLessThan(r.y, cardTop); XCTAssertGreaterThan(r.maxY, cardTop, "straddles the top edge")
            XCTAssertGreaterThanOrEqual(r.y, 0.03 * 1080); XCTAssertLessThanOrEqual(r.maxY, 1440)
        }
    }

    func testDefaultWindowIsPushedDownToTheTopMargin() {
        let tallCard = CardLayout.cardSize(canvas: portrait, padding: 0.008, sourceAspect: 0.75)   // 1062 x 1416
        let r = CameraOverlay.windowRect(canvas: portrait, cardSize: tallCard, layout: nil)
        XCTAssertEqual(r.y, 0.03 * 1080, accuracy: 1e-9)
    }

    func testThe34CardCenterIsAt453OfTheHeightAndOtherAspectsAreCentered() {
        let c = CardLayout.cardSize(canvas: portrait, padding: 0.008, sourceAspect: 16.0 / 9.0)
        XCTAssertEqual(CardLayout.flatCenter(canvas: portrait, cardSize: c).y, 0.453 * 1440, accuracy: 1e-9)
        XCTAssertEqual(CardLayout.flatCenter(canvas: CanvasSize(width: 1080, height: 1920), cardSize: c).y, 960)
        XCTAssertEqual(CardLayout.flatCenter(canvas: landscape43, cardSize: c).y, 540)
        // The offset is limited by the room the card leaves, continuous in the scale, and gone when the card covers the height.
        var last = CardLayout.verticalOffset(canvas: portrait, cardHeight: c.y, scale: 1)
        var s = 1.0
        while s < 4 {
            s += 0.001
            let o = CardLayout.verticalOffset(canvas: portrait, cardHeight: c.y, scale: s)
            XCTAssertLessThan(abs(o - last), 0.5, "continuous at scale \(s)")
            XCTAssertLessThanOrEqual(abs(o), max(0, (1440 - c.y * s) / 2) + 1e-9)
            last = o
        }
        XCTAssertEqual(last, 0)
        let tooTall = CardLayout.verticalOffset(canvas: portrait, cardHeight: 1400, scale: 1)
        XCTAssertEqual(tooTall, -20, accuracy: 1e-9, "a card taller than the room: the same limit")
    }

    func testDefaultWindowIn43And169IsInTheBottomRightCorner() {
        for canvas in [landscape43, wide, CanvasSize(width: 1080, height: 1080)] {
            let r = CameraOverlay.windowRect(canvas: canvas, cardSize: card(canvas), layout: nil)
            let short = Double(min(canvas.width, canvas.height))
            XCTAssertEqual(r.width, 0.27 * short, accuracy: 1e-9)
            XCTAssertEqual(Double(canvas.width) - r.maxX, 0.04 * short, accuracy: 1e-9, "\(canvas)")
            XCTAssertEqual(Double(canvas.height) - r.maxY, 0.04 * short, accuracy: 1e-9, "\(canvas)")
        }
    }

    func testLayoutMovesAndResizesTheWindowAndKeepsItOnTheCanvas() {
        let r = CameraOverlay.windowRect(canvas: portrait, cardSize: card(portrait),
                                         layout: CameraLayout(center: [0.5, 0.25], size: 0.4))
        XCTAssertEqual(r.width, 0.4 * 1080, accuracy: 1e-9)
        XCTAssertEqual(r.center.x, 540, accuracy: 1e-9)
        XCTAssertEqual(r.center.y, 360, accuracy: 1e-9)
        let edge = CameraOverlay.windowRect(canvas: portrait, cardSize: card(portrait), layout: CameraLayout(center: [0, 1]))
        XCTAssertEqual(edge.x, 0, accuracy: 1e-9)
        XCTAssertEqual(edge.maxY, 1440, accuracy: 1e-9)
    }

    func testFullRects() {
        let (p, pr) = CameraOverlay.fullRect(canvas: portrait, cameraAspect: cameraAspect, cardRadius: 16)
        XCTAssertEqual(p.x, 0); XCTAssertEqual(p.width, 1080)
        XCTAssertEqual(p.height, 1080 / cameraAspect, accuracy: 1e-9)
        XCTAssertEqual(p.center.y, 720, accuracy: 1e-9, "vertically centered")
        let onCard = CameraOverlay.fullRect(canvas: portrait, cameraAspect: cameraAspect, cardRadius: 16, centerY: 0.453 * 1440).rect
        XCTAssertEqual(onCard.center.y, 0.453 * 1440, accuracy: 1e-9, "centered on the card")
        let pinned = CameraOverlay.fullRect(canvas: portrait, cameraAspect: cameraAspect, cardRadius: 16, centerY: 10).rect
        XCTAssertEqual(pinned.y, 0, accuracy: 1e-9, "kept on the canvas")
        XCTAssertEqual(pr, 16)
        XCTAssertGreaterThan(p.y, 0, "background above and below")
        for canvas in [landscape43, wide] {
            let (r, radius) = CameraOverlay.fullRect(canvas: canvas, cameraAspect: cameraAspect, cardRadius: 16)
            XCTAssertEqual(r, WebcamRect(x: 0, y: 0, width: Double(canvas.width), height: Double(canvas.height)))
            XCTAssertEqual(radius, 0)
        }
        // A very wide camera on a portrait canvas is never taller than the canvas.
        let (tall, _) = CameraOverlay.fullRect(canvas: portrait, cameraAspect: 0.3, cardRadius: 16)
        XCTAssertEqual(tall.height, 1440)
    }

    // MARK: Crop

    func testCropNeverDistortsThePicture() {
        let o = overlay([(0, 20, .full)])
        for canvas in [portrait, landscape43, wide, CanvasSize(width: 1080, height: 1080), CanvasSize(width: 1080, height: 1920)] {
            for cam in [cameraAspect, 16.0 / 9.0, 1.0, 0.75] {
                for k in 0...50 {
                    let state = WebcamState(full: Double(k) / 50, hidden: 0)
                    let pose = o.pose(state, canvas: canvas, cardSize: card(canvas), cameraAspect: cam, cardRadius: 16)
                    let pixelRatio = (pose.crop.width * cam) / pose.crop.height   // crop aspect in picture pixels
                    XCTAssertEqual(pixelRatio, pose.rect.aspect, accuracy: 1e-9, "\(canvas) cam \(cam) p \(k)")
                    XCTAssertGreaterThanOrEqual(pose.crop.x, -1e-12); XCTAssertGreaterThanOrEqual(pose.crop.y, -1e-12)
                    XCTAssertLessThanOrEqual(pose.crop.maxX, 1 + 1e-12); XCTAssertLessThanOrEqual(pose.crop.maxY, 1 + 1e-12)
                }
            }
        }
    }

    func testCropFollowsFocusAndStaysInsideThePicture() {
        let a = CameraOverlay.crop(cameraAspect: cameraAspect, rectAspect: 1, focus: [0.5, 0.5])
        XCTAssertEqual(a.center.x, 0.5, accuracy: 1e-12)
        XCTAssertEqual(a.height, 1)
        let left = CameraOverlay.crop(cameraAspect: cameraAspect, rectAspect: 1, focus: [0, 0.5])
        XCTAssertEqual(left.x, 0, accuracy: 1e-12, "clamped to the picture")
        let right = CameraOverlay.crop(cameraAspect: cameraAspect, rectAspect: 1, focus: [1, 0.5])
        XCTAssertEqual(right.maxX, 1, accuracy: 1e-12)
        XCTAssertEqual(CameraOverlay.crop(cameraAspect: cameraAspect, rectAspect: cameraAspect, focus: [0.2, 0.9]),
                       WebcamRect(x: 0, y: 0, width: 1, height: 1), "nothing to crop when the shapes match")
    }

    // MARK: Time

    func testSegmentStateRampsAndPlateau() {
        let o = overlay([(5, 10, .full)])
        XCTAssertEqual(o.state(atTimeline: 4.9).full, 0)
        XCTAssertEqual(o.state(atTimeline: 5).full, 0, accuracy: 1e-9)
        XCTAssertEqual(o.state(atTimeline: 5.3).full, 0.5, accuracy: 1e-9, "smootherstep is 0.5 half way")
        XCTAssertEqual(o.state(atTimeline: 5.6).full, 1, accuracy: 1e-9)
        XCTAssertEqual(o.state(atTimeline: 7).full, 1)
        XCTAssertEqual(o.state(atTimeline: 9.7).full, 0.5, accuracy: 1e-9)
        XCTAssertEqual(o.state(atTimeline: 10).full, 0, accuracy: 1e-9)
        XCTAssertEqual(o.state(atTimeline: 12).full, 0)
    }

    func testShortSegmentUsesHalfItsLength() {
        let o = overlay([(5, 5.4, .full)])
        XCTAssertEqual(o.state(atTimeline: 5.2).full, 1, accuracy: 1e-9, "D = 0.2: full exactly in the middle")
        XCTAssertEqual(o.state(atTimeline: 5.1).full, 0.5, accuracy: 1e-9)
    }

    func testSegmentAtTheStartIsAlreadyFullAndOneAtTheEndStaysFull() {
        let o = overlay([(0, 4, .full), (16, 20, .full)])
        XCTAssertEqual(o.state(atTimeline: 0).full, 1)
        XCTAssertEqual(o.state(atTimeline: 3.7).full, 0.5, accuracy: 0.2)   // ramps out
        XCTAssertEqual(o.state(atTimeline: 4).full, 0, accuracy: 1e-9)
        XCTAssertEqual(o.state(atTimeline: 20).full, 1)
        XCTAssertEqual(o.state(atTimeline: 19.99).full, 1)
        XCTAssertEqual(o.state(atTimeline: 16).full, 0, accuracy: 1e-9)
    }

    func testTouchingFullSegmentsAreOne() {
        let o = overlay([(4, 8, .full), (8, 12, .full)])
        XCTAssertEqual(o.entries.count, 1)
        XCTAssertEqual(o.state(atTimeline: 8).full, 1)
        let split = overlay([(4, 8, .full), (8, 12, .hidden)])
        XCTAssertEqual(split.entries.count, 2)
    }

    func testCutsAndSpeedMapSegmentsOntoTheTimeline() {
        // Source 0...10 at 1x, 10...20 at 4x: the timeline is 10 + 2.5 s.
        let clips = [Clip(id: "c1", sourceStart: 0, sourceEnd: 10, speed: 1), Clip(id: "c2", sourceStart: 10, sourceEnd: 20, speed: 4)]
        let o = overlay([(8, 14, .full)], clips: clips)
        XCTAssertEqual(o.entries.count, 1)
        XCTAssertEqual(o.entries[0].start, 8, accuracy: 1e-9)
        XCTAssertEqual(o.entries[0].end, 11, accuracy: 1e-9, "2 s at 1x + 4 s at 4x")
        XCTAssertEqual(o.state(atTimeline: 8.3).full, 0.5, accuracy: 1e-9, "the move takes 0.6 s of timeline time")
        XCTAssertEqual(o.state(atTimeline: 10.7).full, 0.5, accuracy: 1e-9)
        // A cut in the middle of a segment: source 4...6 removed.
        let cut = [Clip(id: "c1", sourceStart: 0, sourceEnd: 4, speed: 1), Clip(id: "c2", sourceStart: 6, sourceEnd: 20, speed: 1)]
        let c = overlay([(2, 10, .full)], clips: cut)
        XCTAssertEqual(c.entries[0].start, 2, accuracy: 1e-9)
        XCTAssertEqual(c.entries[0].end, 8, accuracy: 1e-9)
        XCTAssertEqual(c.state(atTimeline: 4).full, 1, accuracy: 1e-9, "full through the cut")
        // A segment that lies entirely in the cut is not on the timeline.
        XCTAssertTrue(overlay([(4.5, 5.5, .full)], clips: cut).isEmpty)
    }

    func testHiddenFadesOverHalfASecondAtMost() {
        let o = overlay([(5, 8, .hidden)])
        XCTAssertEqual(o.state(atTimeline: 5.15).hidden, 0.5, accuracy: 1e-9)
        XCTAssertEqual(o.state(atTimeline: 6).hidden, 1)
        let pose = o.pose(WebcamState(full: 0, hidden: 1), canvas: portrait, cardSize: card(portrait), cameraAspect: cameraAspect, cardRadius: 16)
        XCTAssertEqual(pose.opacity, 0)
        let half = o.pose(WebcamState(full: 0, hidden: 0.5), canvas: portrait, cardSize: card(portrait), cameraAspect: cameraAspect, cardRadius: 16)
        XCTAssertEqual(half.rect.width / CameraOverlay.windowRect(canvas: portrait, cardSize: card(portrait), layout: nil).width, 0.95, accuracy: 1e-9)
        XCTAssertEqual(WebcamState(full: 0, hidden: 1).cardOpacity, 1, "the card stays")
    }

    func testCardFadesOutOverTheFirstSixtyPercent() {
        XCTAssertEqual(WebcamState(full: 0, hidden: 0).cardOpacity, 1)
        XCTAssertEqual(WebcamState(full: 0.6, hidden: 0).cardOpacity, 0, accuracy: 1e-12)
        XCTAssertEqual(WebcamState(full: 1, hidden: 0).cardOpacity, 0)
        var last = 1.0
        for k in 0...100 {
            let v = WebcamState(full: Double(k) / 100, hidden: 0).cardOpacity
            XCTAssertLessThanOrEqual(v, last + 1e-12); last = v
        }
    }

    // MARK: Continuity

    /// No jump between neighbouring 120 Hz samples, through every kind of edge (ramps, touching segments,
    /// a segment at the start and at the end), in every aspect.
    func testTheWebcamMovesContinuously() {
        let o = overlay([(0, 3, .full), (3, 5, .hidden), (6, 7.4, .full), (8, 11, .full), (11, 12, .hidden), (17, 20, .full)])
        for canvas in [portrait, landscape43, wide] {
            let c = card(canvas)
            var prev: WebcamPose?
            var t = 0.0
            while t <= 20 {
                let pose = o.pose(o.state(atTimeline: t), canvas: canvas, cardSize: c, cameraAspect: cameraAspect, cardRadius: 16)
                for v in [pose.rect.x, pose.rect.y, pose.rect.width, pose.rect.height, pose.cornerRadius, pose.opacity, pose.crop.x, pose.crop.width, pose.shadowScale] {
                    XCTAssertTrue(v.isFinite)
                }
                if let prev {
                    let step = max(abs(pose.rect.x - prev.rect.x), abs(pose.rect.maxX - prev.rect.maxX),
                                   abs(pose.rect.y - prev.rect.y), abs(pose.rect.maxY - prev.rect.maxY))
                    XCTAssertLessThan(step, 0.025 * Double(canvas.width), "rect jump at t=\(t) in \(canvas)")
                    XCTAssertLessThan(abs(pose.cornerRadius - prev.cornerRadius), 3, "radius jump at t=\(t)")
                    XCTAssertLessThan(abs(pose.opacity - prev.opacity), 0.07, "opacity jump at t=\(t)")
                    XCTAssertLessThan(abs(pose.crop.width - prev.crop.width), 0.03, "crop jump at t=\(t)")
                    XCTAssertLessThan(abs(o.state(atTimeline: t).cardOpacity - o.state(atTimeline: t - 1.0 / 120).cardOpacity), 0.1)
                }
                prev = pose
                t += 1.0 / 120
            }
        }
    }

    func testFullEndsExactlyOnTheFullRect() {
        let o = overlay([(2, 10, .full)])
        let pose = o.pose(o.state(atTimeline: 5), canvas: portrait, cardSize: card(portrait), cameraAspect: cameraAspect, cardRadius: 16)
        let (full, radius) = CameraOverlay.fullRect(canvas: portrait, cameraAspect: cameraAspect, cardRadius: 16)
        let cardCentre = CardLayout.flatCenter(canvas: portrait, cardSize: card(portrait)).y
        XCTAssertEqual(pose.rect.center.y, cardCentre, accuracy: 1e-9, "full is centered on the card's center in 3:4")
        XCTAssertEqual(pose.rect.height, full.height, accuracy: 1e-9)
        XCTAssertEqual(pose.cornerRadius, radius, accuracy: 1e-9)
        XCTAssertEqual(pose.crop, WebcamRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertEqual(pose.shadowScale, 1, accuracy: 1e-12)
        let start = o.pose(.window, canvas: portrait, cardSize: card(portrait), cameraAspect: cameraAspect, cardRadius: 16)
        XCTAssertEqual(start.cornerRadius, 0.34 * start.rect.width, accuracy: 1e-9)
        XCTAssertEqual(start.shadowScale, start.rect.height / card(portrait).y, accuracy: 1e-9)
    }

    func testAspectKeyPicksTheLayout() {
        XCTAssertEqual(CameraOverlay.aspectKey(for: portrait), "3:4")
        XCTAssertEqual(CameraOverlay.aspectKey(for: CanvasSize(width: 540, height: 720)), "3:4")
        XCTAssertEqual(CameraOverlay.aspectKey(for: landscape43), "4:3")
        let o = overlay([], layouts: ["3:4": CameraLayout(size: 0.5)])
        let a = o.pose(.window, canvas: portrait, cardSize: card(portrait), cameraAspect: cameraAspect, cardRadius: 16)
        let b = o.pose(.window, canvas: landscape43, cardSize: card(landscape43), cameraAspect: cameraAspect, cardRadius: 16)
        XCTAssertEqual(a.rect.width, 0.5 * 1080, accuracy: 1e-9)
        XCTAssertEqual(b.rect.width, 0.27 * 1080, accuracy: 1e-9, "the 4:3 layout is separate")
    }

    func testStyleUnitFollowsTheShortSide() {
        // Regression guard for the aspects the webcam shadow and radius scale with.
        XCTAssertEqual(portrait.styleUnit, 1)
        XCTAssertEqual(landscape43.styleUnit, 1)
    }

    func testShrinkOnZoomAndBorderOpacity() {
        let p = Project.make(name: "T", size: [1920, 1080], fps: 30, duration: 20)
        let c = card(wide)

        // Default: shrinkOnZoom = true, border = true.
        let on = CameraOverlay(settings: CameraSettings(border: true, shrinkOnZoom: true), timeMap: p.timeMap)
        let unzoomed = on.pose(.window, canvas: wide, cardSize: c, cameraAspect: cameraAspect, cardRadius: 16, zoomScale: 1.0)
        let midZoom = on.pose(.window, canvas: wide, cardSize: c, cameraAspect: cameraAspect, cardRadius: 16, zoomScale: 1.5)
        let fullZoom = on.pose(.window, canvas: wide, cardSize: c, cameraAspect: cameraAspect, cardRadius: 16, zoomScale: 2.0)
        let extraZoom = on.pose(.window, canvas: wide, cardSize: c, cameraAspect: cameraAspect, cardRadius: 16, zoomScale: 3.0)

        XCTAssertEqual(fullZoom.rect.width, unzoomed.rect.width * CameraOverlay.zoomShrinkScale, accuracy: 1e-9)
        XCTAssertEqual(fullZoom.rect.height, unzoomed.rect.height * CameraOverlay.zoomShrinkScale, accuracy: 1e-9)
        XCTAssertEqual(fullZoom.cornerRadius, unzoomed.cornerRadius * CameraOverlay.zoomShrinkScale, accuracy: 1e-9)
        XCTAssertEqual(extraZoom.rect.width, fullZoom.rect.width, accuracy: 1e-9, "clamped after zoom 2.0")
        XCTAssertLessThan(midZoom.rect.width, unzoomed.rect.width)
        XCTAssertGreaterThan(midZoom.rect.width, fullZoom.rect.width)
        XCTAssertEqual(midZoom.rect.width, unzoomed.rect.width * (1 - (1 - CameraOverlay.zoomShrinkScale) * 0.5), accuracy: 1e-9)
        XCTAssertEqual(fullZoom.rect.center.x, unzoomed.rect.center.x, accuracy: 1e-9)
        XCTAssertEqual(fullZoom.rect.center.y, unzoomed.rect.center.y, accuracy: 1e-9)
        XCTAssertEqual(unzoomed.borderOpacity, 1.0, accuracy: 1e-9)

        // Full mode is unaffected by zoom shrink, and fades the border out.
        let fullState = WebcamState(full: 1, hidden: 0)
        let fullNormal = on.pose(fullState, canvas: wide, cardSize: c, cameraAspect: cameraAspect, cardRadius: 16, zoomScale: 1.0)
        let fullWhileZoomed = on.pose(fullState, canvas: wide, cardSize: c, cameraAspect: cameraAspect, cardRadius: 16, zoomScale: 2.5)
        XCTAssertEqual(fullWhileZoomed.rect, fullNormal.rect)
        XCTAssertEqual(fullWhileZoomed.borderOpacity, 0, accuracy: 1e-9)

        // With shrinkOnZoom = false and border = false.
        let off = CameraOverlay(settings: CameraSettings(border: false, shrinkOnZoom: false), timeMap: p.timeMap)
        let noShrink = off.pose(.window, canvas: wide, cardSize: c, cameraAspect: cameraAspect, cardRadius: 16, zoomScale: 2.5)
        XCTAssertEqual(noShrink.rect, unzoomed.rect)
        XCTAssertEqual(noShrink.cornerRadius, unzoomed.cornerRadius)
        XCTAssertEqual(noShrink.borderOpacity, 0, accuracy: 1e-9)
    }

    func testFrameComposerSyncsWebcamShrinkAndBorderFlag() throws {
        var p = Project.make(name: "T", size: [1920, 1080], fps: 60, duration: 10)
        p.sources.camera = CameraSource(file: "camera.mov", size: [1760, 1328], fps: 30)
        p.camera = CameraSettings(border: false, shrinkOnZoom: true)
        p.zoomSegments = [ZoomSegment(id: "z1", start: 2, end: 8, center: [0.5, 0.5], scale: 2.2)]
        let composer = FrameComposer(project: p, cursor: nil)
        let src = CGSize(width: 1920, height: 1080), cam = CGSize(width: 1760, height: 1328)
        let before = try XCTUnwrap(try composer.compose(timelineTime: 0.5, canvas: wide, sourceSize: src, cameraSize: cam, shutter: 0).webcam)
        let zoomed = try XCTUnwrap(try composer.compose(timelineTime: 5.0, canvas: wide, sourceSize: src, cameraSize: cam, shutter: 0).webcam)
        XCTAssertFalse(before.border)
        XCTAssertFalse(zoomed.border)
        XCTAssertEqual(zoomed.pose.rect.width, before.pose.rect.width * CameraOverlay.zoomShrinkScale, accuracy: 1e-2)

        p.camera.border = true
        let withBorder = try XCTUnwrap(try FrameComposer(project: p, cursor: nil)
            .compose(timelineTime: 0.5, canvas: wide, sourceSize: src, cameraSize: cam, shutter: 0).webcam)
        XCTAssertTrue(withBorder.border)
        XCTAssertEqual(withBorder.pose.borderOpacity, 1.0, accuracy: 1e-9)
    }

    /// The card moves smoothly into a zoom on a 3:4 canvas with the vertical offset: no jump or kink in its edges.
    func testPortraitCardMovesSmoothlyThroughAZoom() throws {
        var p = Project.make(name: "T", size: [3022, 1726], fps: 60, duration: 20)
        p.export.aspect = "3:4"
        p.zoomSegments = [ZoomSegment(id: "z1", start: 3, end: 12, center: [0.7, 0.3], scale: 2.5)]
        let composer = FrameComposer(project: p, cursor: nil)
        let source = CGSize(width: 3022, height: 1726)
        var tops: [Double] = [], bottoms: [Double] = []
        var t = 2.5
        while t <= 5.5 {
            let d = try composer.compose(timelineTime: t, canvas: portrait, sourceSize: source, shutter: 0)
            let half = d.cardSize / 2
            tops.append(d.localToCanvas.apply(Vec2(0, -half.y))!.y)
            bottoms.append(d.localToCanvas.apply(Vec2(0, half.y))!.y)
            t += 1.0 / 120
        }
        let cardHeight = 1080 * (1 - 2 * 0.008) * 1726 / 3022
        XCTAssertEqual(tops[0], 0.453 * 1440 - cardHeight / 2, accuracy: 1.5, "flat card at 45.3%")
        XCTAssertEqual((tops[0] + bottoms[0]) / 2, 0.453 * 1440, accuracy: 1.5)
        func maxSecondDifference(_ v: [Double]) -> Double {
            zip(zip(v, v.dropFirst()), v.dropFirst(2)).map { abs($0.0.0 - 2 * $0.0.1 + $0.1) }.max() ?? 0
        }
        for v in [tops, bottoms] {
            let step = zip(v, v.dropFirst()).map { abs($1 - $0) }.max()!
            XCTAssertLessThan(step, 25, "no jump")
            XCTAssertLessThan(maxSecondDifference(v), 6, "no kink")
        }
    }
}
