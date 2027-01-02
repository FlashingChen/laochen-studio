import Foundation
import LaochenCore

/// A cursor sprite in card-local pixels (origin at the card center, y down).
public struct CursorSprite: Equatable, Sendable {
    public var shape: CursorShape
    /// Where the sprite quad is centered.
    public var center: Vec2
    /// Half the side length of the (square) sprite quad.
    public var halfSize: Double
    /// Rotation in radians (y down, positive = clockwise on screen) about `pivot`, the pointer position.
    public var rotation: Double = 0
    public var pivot: Vec2 = .zero
    /// 0...1 (hidden while idle).
    public var opacity: Double = 1
}

public struct ClickSprite: Equatable, Sendable {
    public var effect: ClickEffect
    public var center: Vec2
    public var halfSize: Double
    /// 0...1 through the effect.
    public var progress: Double
}

/// One sub-frame exposure of the cursor for motion blur: the sprite and the card transform at that instant.
public struct CursorSample: Sendable {
    public var sprite: CursorSprite
    public var localToCanvas: Matrix3
}

public enum CursorShape: String, CaseIterable, Sendable {
    case arrow, ibeam, hand, crosshair

    public init(recorded name: String) {
        switch name {
        case "ibeam": self = .ibeam
        case "pointingHand", "openHand", "closedHand": self = .hand
        case "crosshair": self = .crosshair
        default: self = .arrow
        }
    }

    /// Hotspot (the pixel that sits on the pointer position) in 0...1 texture coordinates.
    public var hotspot: Vec2 {
        switch self {
        case .arrow: Vec2(0.10, 0.08)
        case .ibeam: Vec2(0.5, 0.5)
        case .hand: Vec2(0.435, 0.09)
        case .crosshair: Vec2(0.5, 0.5)
        }
    }
}

/// One active privacy mask for a frame, in normalized screen coordinates (`0...1`, origin top-left).
public struct MaskDraw: Equatable, Sendable {
    public var id: String
    /// `(x, y, width, height)` in normalized screen coordinates.
    public var rect: SIMD4<Double>
    public var style: MaskStyle
    public var intensity: Double
    /// Smooth fade-in/out opacity (`0...1`).
    public var opacity: Double

    public init(id: String, rect: SIMD4<Double>, style: MaskStyle, intensity: Double, opacity: Double = 1.0) {
        self.id = id
        self.rect = rect
        self.style = style
        self.intensity = intensity
        self.opacity = opacity
    }
}

/// Everything the Metal side needs to draw one frame. Pure data: `(project, time) -> FrameDescription`.
public struct FrameDescription: Sendable {
    public var timelineTime: Double
    public var sourceTime: Double
    public var speed: Double
    public var canvas: CanvasSize
    public var background: Background
    /// Card size in canvas pixels at zoom 1 (before tilt).
    public var cardSize: Vec2
    public var cornerRadius: Double
    public var shadowRadius: Double
    public var shadowOpacity: Double
    public var shadowOffsetY: Double
    public var zoom: ZoomState
    public var tilt: TiltState
    public var camera: Camera
    /// Card-local pixels to canvas pixels.
    public var localToCanvas: Matrix3
    public var canvasToLocal: Matrix3
    public var cursor: CursorSprite?
    public var clicks: [ClickSprite]
    /// Cursor position in normalized card coordinates (smoothed), if any.
    public var cursorPosition: Vec2?
    /// Motion blur: the card's canvas-to-local transform at evenly spread instants across the shutter. One entry
    /// (the frame's own transform) when the card does not move.
    public var cardSamples: [Matrix3]
    /// Motion blur of the cursor: its exposures across the shutter (one when still, none when hidden).
    public var cursorSamples: [CursorSample]
    /// Opacity of the card, its shadow, the cursor and the clicks: the card fades out while the webcam grows to full.
    public var cardOpacity: Double = 1
    /// The webcam on top of everything. Nil without a (readable) camera, or while it is hidden.
    public var webcam: WebcamSprite?
    /// Active privacy masks at `sourceTime`, applied to the screen texture before zoom and 3D tilt.
    public var masks: [MaskDraw] = []
}

/// Turns a project (and its cursor track) into `FrameDescription`s. Cheap to keep around; rebuild when the
/// project changes. Contains the whole frame composition so preview, PNG and export cannot disagree.
public struct FrameComposer: Sendable {
    public static let clickEffectDuration = 0.55
    /// Cursor sprite side as a fraction of the card height at `cursor.size == 1`.
    public static let cursorSide = 0.033
    /// Largest cursor tilt while moving (radians) and the speed (card widths per second) that gives most of it.
    public static let cursorMaxTilt = 12.0 * .pi / 180
    public static let cursorTiltSpeed = 0.9
    /// Motion blur: one sub-sample per this many pixels of movement during the shutter, up to the maximum.
    public static let blurPixelsPerSample = 1.5
    public static let maxCardSamples = 16
    public static let maxCursorSamples = 24
    /// Exposure as a fraction of the frame time. Physically 0.5 (180 degrees) smears screen text too much.
    public static let shutterFraction = 0.35
    /// Default shutter: `shutterFraction` at 60 fps.
    public static let defaultShutter = shutterFraction / 60

    public let project: Project
    public let timeMap: TimeMap
    let zooms: ZoomTimeline
    let camera: CameraPath
    let tilts: TiltTrack
    let path: CursorPath?
    /// The webcam track, nil when the project has no camera source.
    let overlay: CameraOverlay?

    public init(project: Project, cursor: CursorTrack?) {
        self.project = project
        timeMap = project.timeMap
        zooms = ZoomTimeline(segments: project.zoomSegments, timeMap: timeMap)
        tilts = TiltTrack(segments: project.tiltSegments, timeMap: timeMap)
        overlay = project.hasCamera ? CameraOverlay(settings: project.camera, timeMap: timeMap) : nil
        if let cursor, !cursor.events.isEmpty {
            let p = CursorPath(track: cursor, smoothing: project.cursor.smoothing)
            path = p.isEmpty ? nil : p
        } else {
            path = nil
        }
        camera = CameraPath(zooms: zooms, timeMap: timeMap, cursor: path)
    }

    public var timelineDuration: Double { timeMap.duration }

    /// The geometry of one instant: camera, tilt, card transform and cursor.
    struct Pose {
        var source: Double
        var speed: Double
        var zoom: ZoomState
        var tilt: TiltState
        var camera: Camera
        var h: Matrix3
        var hInv: Matrix3
        var cursorPos: Vec2?
        var cursor: CursorSprite?
    }

    func pose(at t: Double, canvas: CanvasSize, cardSize: Vec2) throws -> Pose {
        guard let loc = timeMap.source(forTimeline: t) ?? timeMap.source(forTimeline: t, edge: .end) else {
            throw LaochenError(.emptyTimeline, "The timeline is empty.")
        }
        let source = loc.source
        let zoom = camera.isEmpty ? .none : camera.state(atTimeline: t)
        let tilt = tilts.state(atTimeline: t)
        let cursorPos = path?.position(at: source)

        // Zoom focus. On canvases narrower than the card, blend toward the cursor so the pointer stays in view
        // while zoomed (vertical and square output).
        var focus = zoom.center
        if canvas.aspect < 1.3, let cursorPos {
            let c = Vec2(min(max(cursorPos.x, 0), 1), min(max(cursorPos.y, 0), 1))
            focus = zoom.center + (c - zoom.center) * 0.5
        }
        let focusLocal = Vec2((focus.x - 0.5) * cardSize.x, (focus.y - 0.5) * cardSize.y)
        let projectedFocus = TiltTrack.project(focusLocal, tilt: tilt, cardWidth: cardSize.x) ?? focusLocal
        let cam = Camera.solve(canvas: canvas, cardSize: cardSize, zoom: zoom, projectedFocus: projectedFocus)

        // card-local -> canvas: zoom and 3D tilt scale multiply naturally; plane offset shifts the composed card.
        let totalScale = cam.scale * tilt.scale
        let tiltShift = Vec2(tilt.offsetX * Double(canvas.width), tilt.offsetY * Double(canvas.height))
        let totalShift = cam.shift * tilt.scale + tiltShift
        let half = cardSize / 2
        let corners = [Vec2(-half.x, -half.y), Vec2(half.x, -half.y), Vec2(half.x, half.y), Vec2(-half.x, half.y)]
        let center = Vec2(Double(canvas.width) / 2,
                          Double(canvas.height) / 2 + CardLayout.verticalOffset(canvas: canvas, cardHeight: cardSize.y, scale: totalScale, shiftY: cam.shift.y * tilt.scale))
        let projected: [Vec2] = corners.map {
            let q = TiltTrack.project($0, tilt: tilt, cardWidth: cardSize.x) ?? Vec2(repeating: 0)
            return center + q * totalScale + totalShift
        }
        guard let h = Matrix3.homography(from: corners, to: projected), let hInv = h.inverse() else {
            throw LaochenError(.renderFailed, "The card transform is degenerate at \(f3(t)) s.")
        }

        var sprite: CursorSprite?
        if project.cursor.visible, let path, let pos = cursorPos, pos.x > -0.1, pos.x < 1.1, pos.y > -0.1, pos.y < 1.1 {
            let opacity = project.cursor.hideWhenIdle ? path.idleOpacity(at: source) : 1
            if opacity > 0.002 {
                let local = Vec2((pos.x - 0.5) * cardSize.x, (pos.y - 0.5) * cardSize.y)
                let shape = CursorShape(recorded: path.shape(at: source))
                let press = path.pressAmount(at: source)
                let side = Self.cursorSide * cardSize.y * project.cursor.size * (1 - 0.12 * press)
                let hs = shape.hotspot
                let spriteCenter = local + Vec2((0.5 - hs.x) * side, (0.5 - hs.y) * side)
                // The arrow leans back a little against its horizontal motion, like it is being pulled by the tip.
                let vx = path.velocity(at: source).x
                let rotation = shape == .arrow ? Self.cursorMaxTilt * tanh(vx / Self.cursorTiltSpeed) : 0
                sprite = CursorSprite(shape: shape, center: spriteCenter, halfSize: side / 2,
                                      rotation: rotation, pivot: local, opacity: opacity)
            }
        }
        return Pose(source: source, speed: loc.speed, zoom: zoom, tilt: tilt,
                    camera: Camera(scale: totalScale, shift: totalShift), h: h, hInv: hInv,
                    cursorPos: cursorPos, cursor: sprite)
    }

    /// Composes one frame. `shutter` is the exposure time in timeline seconds used for motion blur (0 = none).
    /// `cameraSize` is the size of the camera picture; nil (no readable camera) draws no webcam and keeps the card.
    public func compose(timelineTime requested: Double, canvas: CanvasSize, sourceSize: CGSize, cameraSize: CGSize? = nil,
                        shutter: Double = FrameComposer.defaultShutter) throws -> FrameDescription {
        let duration = timeMap.duration
        guard requested.isFinite, requested >= -1e-9, requested <= duration + 1e-6 else {
            throw LaochenError(.outOfRange, "Time \(f3(requested)) is outside the timeline (0...\(f3(duration))).")
        }
        let t = min(max(requested, 0), duration)
        let style = project.style
        let unit = canvas.styleUnit
        let sourceAspect = sourceSize.height > 0 ? Double(sourceSize.width / sourceSize.height) : 16.0 / 9.0
        let fillsCanvas = project.cameraOnly
        let padding = fillsCanvas ? 0 : style.effectivePadding(aspect: canvas.aspectKey)
        let cardSize = CardLayout.cardSize(canvas: canvas, padding: padding, sourceAspect: sourceAspect, fillsCanvas: fillsCanvas)
        let main = try pose(at: t, canvas: canvas, cardSize: cardSize)

        // Motion blur: measure how far the card corners and the cursor travel during the shutter, and take one
        // sub-sample per `blurPixelsPerSample` pixels of travel.
        var cardSamples = [main.hInv]
        var cursorSamples: [CursorSample] = main.cursor.map { [CursorSample(sprite: $0, localToCanvas: main.h)] } ?? []
        if shutter > 0, duration > 0 {
            func clampT(_ x: Double) -> Double { min(max(x, 0), duration) }
            let a = try pose(at: clampT(t - shutter / 2), canvas: canvas, cardSize: cardSize)
            let b = try pose(at: clampT(t + shutter / 2), canvas: canvas, cardSize: cardSize)
            let half = cardSize / 2
            var travel = 0.0
            for c in [Vec2(-half.x, -half.y), Vec2(half.x, -half.y), Vec2(half.x, half.y), Vec2(-half.x, half.y)] {
                if let p = a.h.apply(c), let q = b.h.apply(c) { travel = max(travel, Self.length(q - p)) }
            }
            let n = min(Self.maxCardSamples, Int(ceil(travel / Self.blurPixelsPerSample)))
            var subPoses: [Int: Pose] = [:]
            func sub(_ i: Int, of count: Int) throws -> Pose {
                try pose(at: clampT(t + shutter * ((Double(i) + 0.5) / Double(count) - 0.5)), canvas: canvas, cardSize: cardSize)
            }
            if n > 1 {
                cardSamples = []
                for i in 0..<n { let p = try sub(i, of: n); subPoses[i] = p; cardSamples.append(p.hInv) }
            }
            if let ca = a.cursor, let cb = b.cursor, let pa = a.h.apply(ca.pivot), let pb = b.h.apply(cb.pivot) {
                let tip = Self.length(pb - pa) + abs(cb.rotation - ca.rotation) * cb.halfSize * 2
                let m = min(Self.maxCursorSamples, Int(ceil(tip / Self.blurPixelsPerSample)))
                if m > 1 {
                    cursorSamples = []
                    for i in 0..<m {
                        let p = try (m == n ? subPoses[i] : nil) ?? sub(i, of: m)
                        if let s = p.cursor { cursorSamples.append(CursorSample(sprite: s, localToCanvas: p.h)) }
                    }
                }
            }
        }

        // Click effects, through the frame's own transform.
        var clicks: [ClickSprite] = []
        if project.cursor.visible, project.cursor.clickEffect != .none, main.cursorPos != nil, let path {
            let window = Self.clickEffectDuration * max(main.speed, 1)
            for click in path.recentClicks(at: main.source, window: window) {
                guard let p = path.position(at: click.time) else { continue }
                let age = click.age / max(main.speed, 1e-6)
                guard age < Self.clickEffectDuration else { continue }
                let at = Vec2((p.x - 0.5) * cardSize.x, (p.y - 0.5) * cardSize.y)
                clicks.append(ClickSprite(effect: project.cursor.clickEffect, center: at,
                                          halfSize: 0.075 * cardSize.y * pow(project.cursor.size, 0.5),
                                          progress: age / Self.clickEffectDuration))
            }
        }

        var cardOpacity = 1.0
        var webcam: WebcamSprite?
        if let overlay, let cameraSize, cameraSize.width > 0, cameraSize.height > 0 {
            let state = overlay.state(atTimeline: t)
            cardOpacity = state.cardOpacity
            webcam = webcamSprite(overlay, at: t, canvas: canvas, cardSize: cardSize, cameraSize: cameraSize, shutter: shutter)
        }

        let activeMasks: [MaskDraw] = project.masks.compactMap { m in
            let r = m.rect(atSourceTime: main.source)
            guard r.count == 4 else { return nil }
            let opacity = m.opacity(atSourceTime: main.source)
            guard opacity > 1e-4 else { return nil }
            return MaskDraw(id: m.id, rect: SIMD4(r[0], r[1], r[2], r[3]),
                            style: m.style, intensity: m.intensity, opacity: opacity)
        }

        return FrameDescription(
            timelineTime: t, sourceTime: main.source, speed: main.speed, canvas: canvas, background: style.background,
            cardSize: cardSize, cornerRadius: fillsCanvas ? 0 : style.cornerRadius * unit,
            shadowRadius: fillsCanvas ? 0 : style.shadow.radius * unit,
            shadowOpacity: fillsCanvas ? 0 : style.shadow.opacity, shadowOffsetY: fillsCanvas ? 0 : style.shadow.offsetY * unit,
            zoom: main.zoom, tilt: main.tilt, camera: main.camera, localToCanvas: main.h, canvasToLocal: main.hInv,
            cursor: main.cursor, clicks: clicks, cursorPosition: main.cursorPos,
            cardSamples: cardSamples, cursorSamples: cursorSamples, cardOpacity: cardOpacity, webcam: webcam,
            masks: activeMasks)
    }

    /// The webcam with its motion-blur exposures: one per `blurPixelsPerSample` pixels its edges (or the picture
    /// inside it) travel during the shutter.
    func webcamSprite(_ overlay: CameraOverlay, at t: Double, canvas: CanvasSize, cardSize: Vec2, cameraSize: CGSize,
                      shutter: Double) -> WebcamSprite? {
        let aspect = Double(cameraSize.width / cameraSize.height)
        let radius = project.style.cornerRadius * canvas.styleUnit
        let duration = timeMap.duration
        func pose(_ time: Double) -> WebcamPose {
            let clamped = min(max(time, 0), duration)
            let camScale = camera.isEmpty ? 1.0 : camera.state(atTimeline: clamped).effectiveScale
            return overlay.pose(overlay.state(atTimeline: clamped), canvas: canvas, cardSize: cardSize,
                                cameraAspect: aspect, cardRadius: radius, zoomScale: camScale)
        }
        let main = pose(t)
        guard main.opacity > 0.002 else { return nil }
        var samples = [main]
        if shutter > 0, duration > 0 {
            let a = pose(t - shutter / 2), b = pose(t + shutter / 2)
            func travel(_ p: WebcamPose, _ q: WebcamPose) -> Double {
                // Content moves with the crop: a crop edge moving by d (picture units) moves the picture by d x scale.
                let scaleX = q.rect.width / max(q.crop.width, 1e-9), scaleY = q.rect.height / max(q.crop.height, 1e-9)
                let content = max(abs(q.crop.x - p.crop.x) * scaleX, abs(q.crop.y - p.crop.y) * scaleY)
                let edges = max(abs(q.rect.x - p.rect.x), abs(q.rect.maxX - p.rect.maxX),
                                abs(q.rect.y - p.rect.y), abs(q.rect.maxY - p.rect.maxY))
                return max(content, edges)
            }
            let n = min(Self.maxCardSamples, Int(ceil(travel(a, b) / Self.blurPixelsPerSample)))
            if n > 1 {
                samples = (0..<n).map { i in pose(t + shutter * ((Double(i) + 0.5) / Double(n) - 0.5)) }
            }
        }
        let style = project.style
        let unit = canvas.styleUnit
        return WebcamSprite(pose: main, samples: samples, mirror: project.camera.mirror, border: overlay.border,
                            shadowRadius: style.shadow.radius * unit,
                            shadowOpacity: style.shadow.opacity, shadowOffsetY: style.shadow.offsetY * unit)
    }

    static func length(_ v: Vec2) -> Double { (v.x * v.x + v.y * v.y).squareRoot() }
}

func f3(_ v: Double) -> String { String(format: "%.3f", v) }
