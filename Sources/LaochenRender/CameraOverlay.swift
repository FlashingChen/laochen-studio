import Foundation
import LaochenCore

// The webcam on the canvas. Pure rules, no Metal: `(project camera settings, time map, canvas) -> WebcamPose`.
// "Camera" and "CameraPath" already mean the zoom camera in this module, so everything here says Webcam / CameraOverlay.

/// A rectangle (top-left origin, y down). In canvas pixels for a window, in 0...1 picture units for a crop.
public struct WebcamRect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var center: Vec2 { Vec2(x + width / 2, y + height / 2) }
    public var aspect: Double { width / max(height, 1e-12) }

    public init(center: Vec2, width: Double, height: Double) {
        self.init(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
    }

    static func lerp(_ a: WebcamRect, _ b: WebcamRect, _ t: Double) -> WebcamRect {
        WebcamRect(center: a.center + (b.center - a.center) * t,
                   width: a.width + (b.width - a.width) * t, height: a.height + (b.height - a.height) * t)
    }
}

/// One instant of the webcam: where it is, how round, which part of the picture it shows.
public struct WebcamPose: Equatable, Sendable {
    /// Canvas pixels.
    public var rect: WebcamRect
    /// Canvas pixels.
    public var cornerRadius: Double
    /// The part of the camera picture shown, in 0...1 picture units. Its pixel aspect equals `rect.aspect`, so the
    /// picture is never distorted.
    public var crop: WebcamRect
    /// 0...1.
    public var opacity: Double
    /// Multiplies the style shadow (radius and offset): the window casts a smaller shadow than the card.
    public var shadowScale: Double
    /// 0...1 opacity of the webcam window border (fades out smoothly in full mode or when border is disabled).
    public var borderOpacity: Double = 1
}

/// What the Metal side draws for the webcam: the pose, its motion-blur exposures and the style shadow.
public struct WebcamSprite: Equatable, Sendable {
    public var pose: WebcamPose
    /// Exposures across the shutter (the frame's own pose when the webcam is still).
    public var samples: [WebcamPose]
    public var mirror: Bool
    public var border: Bool = true
    public var shadowRadius: Double
    public var shadowOpacity: Double
    public var shadowOffsetY: Double
}

/// How far the webcam is through its moves at one moment, both already eased.
public struct WebcamState: Equatable, Sendable {
    /// 0 = small window, 1 = full.
    public var full: Double
    /// 0 = visible, 1 = hidden.
    public var hidden: Double

    public static let window = WebcamState(full: 0, hidden: 0)

    /// The screen card, its shadow, the cursor and the clicks fade out while the window grows.
    public var cardOpacity: Double { 1 - CameraOverlay.smoothstep(0, CameraOverlay.cardFadeEnd, full) }
}

/// Camera segments mapped from source time onto the timeline, and the rules that place the webcam on a canvas.
public struct CameraOverlay: Sendable {
    public struct Entry: Equatable, Sendable {
        public var id: String
        /// Timeline time.
        public var start: Double
        public var end: Double
        public var mode: CameraMode
    }

    /// Side of the default window as a fraction of the canvas short side.
    public static let defaultSize = 0.27
    /// Default window on a canvas taller than wide: its right edge is this far (x canvas width) from the canvas edge,
    /// this share of its height is above the card's top edge (the rest overlaps the card), and it keeps this top margin.
    public static let rightMargin = 0.05
    public static let aboveCardShare = 0.62
    public static let topMargin = 0.03
    /// Default window in the corner: margin to the canvas edges (x short side).
    public static let cornerMargin = 0.04
    /// The longest move into or out of full, and into or out of hidden (seconds, timeline time).
    public static let fullRamp = 0.6
    public static let hiddenRamp = 0.3
    /// The hidden window shrinks to this scale while it fades.
    public static let hiddenScale = 0.9
    /// When fully zoomed in with `shrinkOnZoom`, the small window shrinks to this scale.
    public static let zoomShrinkScale = 0.72
    /// The card is gone when the window has covered this part of its (eased) move.
    public static let cardFadeEnd = 0.6

    public let entries: [Entry]
    public let timelineDuration: Double
    public let layouts: [String: CameraLayout]
    public let mirror: Bool
    public let roundness: Double
    public let border: Bool
    public let shrinkOnZoom: Bool

    public init(settings: CameraSettings, timeMap: TimeMap) {
        timelineDuration = timeMap.duration
        layouts = settings.layouts
        mirror = settings.mirror
        roundness = settings.roundness
        border = settings.border
        shrinkOnZoom = settings.shrinkOnZoom
        var mapped: [Entry] = settings.segments.compactMap { s in
            let spans = timeMap.spans(forSource: s.start, s.end)
            guard let first = spans.first, let last = spans.last, last.timelineEnd - first.timelineStart > 1e-6 else { return nil }
            return Entry(id: s.id, start: first.timelineStart, end: last.timelineEnd, mode: s.mode)
        }.sorted { $0.start < $1.start }
        // Touching segments of one mode are one segment: no move out and back in between them.
        var merged: [Entry] = []
        for e in mapped {
            if var last = merged.last, last.mode == e.mode, e.start - last.end <= 1e-6 {
                last.end = max(last.end, e.end)
                merged[merged.count - 1] = last
            } else {
                merged.append(e)
            }
        }
        mapped = merged
        entries = mapped
    }

    public var isEmpty: Bool { entries.isEmpty }

    // MARK: Time

    static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Smootherstep (zero first and second derivative at both ends).
    static func smootherstep(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        return t * t * t * (t * (t * 6 - 15) + 10)
    }

    /// The webcam's state at a timeline time.
    ///
    /// Into full over `D = min(0.6, length / 2)` from the segment start and back over its last `D`; a segment that
    /// starts at timeline 0 is already full there and one that reaches the end stays full. Hidden is the same
    /// with 0.3 s and a fade.
    public func state(atTimeline t: Double) -> WebcamState {
        let eps = 1e-6
        var full = 0.0, hidden = 0.0
        for e in entries where t >= e.start - eps && t <= e.end + eps {
            let length = e.end - e.start
            let ramp = max(min(e.mode == .full ? Self.fullRamp : Self.hiddenRamp, length / 2), 1e-9)
            let rise = e.start <= eps ? 1 : (t - e.start) / ramp
            let fall = e.end >= timelineDuration - eps ? 1 : (e.end - t) / ramp
            let eased = Self.smootherstep(min(rise, fall))
            if e.mode == .full { full = max(full, eased) } else { hidden = max(hidden, eased) }
        }
        return WebcamState(full: full, hidden: hidden)
    }

    // MARK: Geometry

    /// The key of the layout for a canvas: the nearest named aspect.
    public static func aspectKey(for canvas: CanvasSize) -> String {
        AspectRatio.nearest(width: canvas.width, height: canvas.height).rawValue
    }

    /// The small window. `cardSize` is the flat, unzoomed screen card (placed by `CardLayout.flatCenter`); zoom and
    /// tilt never move the window.
    ///
    /// On a canvas taller than wide it sits at the top right, straddling the card's top edge: right edge 0.05 x canvas
    /// width from the canvas edge, 62% of its height above the card, pushed down when that would bring its top closer
    /// than 0.03 x width to the canvas top. On every other canvas it is in the bottom right corner over the card
    /// (margin 0.04 x short side). A layout with `center` places it there instead (kept on the canvas); `size`
    /// changes its side.
    public static func windowRect(canvas: CanvasSize, cardSize: Vec2, layout: CameraLayout?) -> WebcamRect {
        let w = Double(canvas.width), h = Double(canvas.height)
        let short = min(w, h)
        let fraction = layout?.size ?? defaultSize
        let side = min(max(fraction, CameraSettings.sizeRange.lowerBound), CameraSettings.sizeRange.upperBound) * short
        if let c = layout?.center, c.count == 2 {
            let cx = min(max(c[0] * w, side / 2), max(w - side / 2, side / 2))
            let cy = min(max(c[1] * h, side / 2), max(h - side / 2, side / 2))
            return WebcamRect(center: Vec2(cx, cy), width: side, height: side)
        }
        if h > w {
            let cardTop = CardLayout.flatCenter(canvas: canvas, cardSize: cardSize).y - cardSize.y / 2
            let top = max(cardTop - aboveCardShare * side, topMargin * w)
            return WebcamRect(x: w - rightMargin * w - side, y: top, width: side, height: side)
        }
        let m = cornerMargin * short
        return WebcamRect(x: w - m - side, y: h - m - side, width: side, height: side)
    }

    /// The full picture. On a canvas wider than tall it is the whole canvas with square corners. Otherwise it spans
    /// the canvas width, as tall as the camera's own shape allows (never more than the canvas), centered on the flat
    /// card's center (`centerY`, canvas pixels; the canvas center by default) and kept on the canvas, with the card's
    /// corner radius: the background shows above and below.
    public static func fullRect(canvas: CanvasSize, cameraAspect: Double, cardRadius: Double,
                                centerY: Double? = nil) -> (rect: WebcamRect, radius: Double) {
        let w = Double(canvas.width), h = Double(canvas.height)
        if w > h { return (WebcamRect(x: 0, y: 0, width: w, height: h), 0) }
        let height = min(h, w / max(cameraAspect, 1e-6))
        let cy = min(max(centerY ?? h / 2, height / 2), h - height / 2)
        return (WebcamRect(x: 0, y: cy - height / 2, width: w, height: height), cardRadius)
    }

    /// The part of the camera picture a rectangle of a given aspect shows ("cover"): as much of the picture as fits,
    /// centered on `focus` and kept inside the picture. The returned crop is in 0...1 picture units and has the
    /// pixel aspect `rectAspect`.
    public static func crop(cameraAspect: Double, rectAspect: Double, focus: [Double]?) -> WebcamRect {
        let width: Double, height: Double
        if rectAspect >= cameraAspect {
            width = 1
            height = cameraAspect / max(rectAspect, 1e-9)
        } else {
            height = 1
            width = rectAspect / max(cameraAspect, 1e-9)
        }
        let f = (focus?.count == 2 ? focus! : [0.5, 0.5])
        let x = min(max(f[0] - width / 2, 0), 1 - width)
        let y = min(max(f[1] - height / 2, 0), 1 - height)
        return WebcamRect(x: x, y: y, width: width, height: height)
    }

    /// The webcam at one state on a canvas.
    public func pose(_ s: WebcamState, canvas: CanvasSize, cardSize: Vec2, cameraAspect: Double, cardRadius: Double,
                     zoomScale: Double = 1.0) -> WebcamPose {
        let layout = layouts[Self.aspectKey(for: canvas)]
        let window = Self.windowRect(canvas: canvas, cardSize: cardSize, layout: layout)
        let (full, fullRadius) = Self.fullRect(canvas: canvas, cameraAspect: cameraAspect, cardRadius: cardRadius,
                                               centerY: CardLayout.flatCenter(canvas: canvas, cardSize: cardSize).y)
        let e = s.full
        var rect = WebcamRect.lerp(window, full, e)
        let windowRadius = roundness * window.width
        let radius = windowRadius + (fullRadius - windowRadius) * e
        let zt = (shrinkOnZoom && zoomScale > 1.0) ? Self.smoothstep(1.0, 2.0, zoomScale) : 0.0
        let zoomFactor = 1 - (1 - Self.zoomShrinkScale) * zt * (1 - e)
        let hiddenFactor = s.hidden > 0 ? (1 - (1 - Self.hiddenScale) * s.hidden) : 1.0
        let k = zoomFactor * hiddenFactor
        if k != 1.0 {
            rect = WebcamRect(center: rect.center, width: rect.width * k, height: rect.height * k)
        }
        let shadowWindow = window.height / max(cardSize.y, 1)
        return WebcamPose(rect: rect, cornerRadius: radius * k,
                          crop: Self.crop(cameraAspect: cameraAspect, rectAspect: rect.aspect, focus: layout?.focus),
                          opacity: 1 - s.hidden, shadowScale: (shadowWindow + (1 - shadowWindow) * e) * zoomFactor,
                          borderOpacity: border ? (1 - e) : 0)
    }
}
