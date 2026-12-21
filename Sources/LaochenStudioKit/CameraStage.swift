import CoreGraphics
import Foundation
import LaochenCore
import LaochenRender

/// Geometry of the webcam on the stage, for direct manipulation: where the small window and the full picture are
/// in stage points, which corner grips and snaps they have, and the ops a drag on them produces. Pure (no views).
///
/// It asks the renderer's own rules (`CameraOverlay.state` / `pose`, the same call the composer makes) for every
/// rectangle, so a handle sits exactly on what is drawn. Layouts are stored per aspect: every op names the
/// aspect of the canvas on the stage, so dragging on 3:4 never moves the window of 4:3.
struct CameraStage {
    enum Corner: CaseIterable { case topLeft, topRight, bottomRight, bottomLeft }

    /// What a click on the webcam can do right now.
    enum Interaction: Equatable {
        /// Hidden (or fading out), or no camera: the webcam is not a target.
        case none
        /// Settled small window: move, resize, double-click for full.
        case window
        /// Settled full picture: drag moves the crop, double-click leaves full.
        case full
        /// Growing or shrinking: only the double-click works.
        case transition
    }

    /// The lines a snapping move sits on, in stage points.
    struct Guides: Equatable {
        var x: Double?
        var y: Double?
        var isEmpty: Bool { x == nil && y == nil }
    }

    /// Distance (stage points) within which a moved window snaps.
    static let snapDistance = 6.0
    /// Pointer travel (stage points) before a press on the window becomes a drag.
    static let dragSlop = 3.0

    let stage: StageLayout
    let overlay: CameraOverlay
    /// The layout key the renderer reads for this canvas, and the one every op writes.
    let key: String
    let layout: CameraLayout?
    let cameraAspect: Double
    let mirror: Bool
    let roundness: Double
    /// The style's card radius on this canvas (canvas pixels), as the composer passes it.
    let cardRadius: Double

    /// Nil when the project has no camera.
    init?(stage: StageLayout, project: Project) {
        guard project.hasCamera else { return nil }
        self.stage = stage
        overlay = CameraOverlay(settings: project.camera, timeMap: project.timeMap)
        key = CameraOverlay.aspectKey(for: stage.canvas)
        layout = project.camera.layouts[key]
        let camSize = project.sources.camera?.size ?? project.trackOverrides.camera.compactMap { project.mediaAsset(id: $0.assetId)?.size }.first
        if let s = camSize, s.count == 2, s[0] > 0, s[1] > 0 { cameraAspect = Double(s[0]) / Double(s[1]) } else { cameraAspect = 4.0 / 3.0 }
        mirror = project.camera.mirror
        roundness = project.camera.roundness
        cardRadius = project.style.cornerRadius * stage.canvas.styleUnit
    }

    // MARK: Poses

    private var sx: Double { Double(stage.size.width) / Double(stage.canvas.width) }
    private var sy: Double { Double(stage.size.height) / Double(stage.canvas.height) }

    func state(atTimeline t: Double) -> WebcamState { overlay.state(atTimeline: min(max(t, 0), overlay.timelineDuration)) }

    /// The webcam at a state (canvas pixels): the very pose the composer draws.
    func pose(_ s: WebcamState) -> WebcamPose {
        overlay.pose(s, canvas: stage.canvas, cardSize: stage.cardSize, cameraAspect: cameraAspect, cardRadius: cardRadius)
    }

    static var fullState: WebcamState {
        var s = WebcamState.window
        s.full = 1
        return s
    }

    /// A canvas-pixel rectangle in stage points.
    func points(_ r: WebcamRect) -> CGRect {
        CGRect(x: r.x * sx, y: r.y * sy, width: r.width * sx, height: r.height * sy)
    }

    /// The small window in stage points, wherever the playhead is (the layout's place for this aspect).
    var windowRect: CGRect { points(pose(.window).rect) }
    var windowRadius: CGFloat { CGFloat(pose(.window).cornerRadius * sx) }
    /// The full picture in stage points (settled), and the part of the camera picture it shows.
    var fullRect: CGRect { points(pose(Self.fullState).rect) }
    var fullCrop: WebcamRect { pose(Self.fullState).crop }

    func interaction(atTimeline t: Double) -> Interaction {
        let s = state(atTimeline: t)
        if s.hidden > 0.02 { return .none }
        if s.full >= 1 - 1e-6 { return .full }
        if s.full > 1e-6 { return .transition }
        return .window
    }

    /// Where the webcam is on the stage at a time (the hit area for the double-click), in stage points.
    func rect(atTimeline t: Double) -> CGRect { points(pose(state(atTimeline: t)).rect) }

    /// True when the full picture is cropped by more than a hair (1%), so dragging it has something to move.
    var fullCanMoveFocus: Bool { let c = fullCrop; return c.width < 0.99 || c.height < 0.99 }

    // MARK: Corner grips

    /// Where the grip of a corner sits: on the rounded outline (the diagonal point of the corner arc), so it touches
    /// the shape instead of floating off a rounded corner.
    func gripCenter(_ c: Corner, in r: CGRect, radius: CGFloat) -> CGPoint {
        let inset = radius * (1 - 1 / 2.0.squareRoot())
        switch c {
        case .topLeft: return CGPoint(x: r.minX + inset, y: r.minY + inset)
        case .topRight: return CGPoint(x: r.maxX - inset, y: r.minY + inset)
        case .bottomRight: return CGPoint(x: r.maxX - inset, y: r.maxY - inset)
        case .bottomLeft: return CGPoint(x: r.minX + inset, y: r.maxY - inset)
        }
    }

    static func cornerPoint(_ c: Corner, of r: CGRect) -> CGPoint {
        switch c {
        case .topLeft: return CGPoint(x: r.minX, y: r.minY)
        case .topRight: return CGPoint(x: r.maxX, y: r.minY)
        case .bottomRight: return CGPoint(x: r.maxX, y: r.maxY)
        case .bottomLeft: return CGPoint(x: r.minX, y: r.maxY)
        }
    }

    // MARK: Moving the window

    private func round4(_ v: Double) -> Double { (v * 10_000).rounded() / 10_000 }

    /// The window rectangle after dragging `start` by `translation`: kept on the canvas, snapped lightly to the
    /// card's left and right edges (to the window's left edge, center or right edge) and to the canvas center.
    func moved(_ start: CGRect, by translation: CGSize, snap: Bool) -> (rect: CGRect, guides: Guides) {
        let w = Double(stage.size.width), h = Double(stage.size.height)
        var x = Double(start.minX + translation.width), y = Double(start.minY + translation.height)
        let side = Double(start.width)
        x = min(max(x, 0), max(w - side, 0))
        y = min(max(y, 0), max(h - side, 0))
        var guides = Guides()
        if snap {
            let card = stage.cardRect
            // (offset of the window's edge or center from its left, the line it snaps to)
            let xs: [(Double, Double)] = [(0, Double(card.minX)), (side, Double(card.maxX)), (side / 2, w / 2)]
            var best: (delta: Double, line: Double)?
            for (offset, line) in xs {
                let d = line - (x + offset)
                if abs(d) <= Self.snapDistance, best == nil || abs(d) < abs(best!.delta) { best = (d, line) }
            }
            if let best { x += best.delta; guides.x = best.line }
            let dy = h / 2 - (y + side / 2)
            if abs(dy) <= Self.snapDistance { y += dy; guides.y = h / 2 }
            x = min(max(x, 0), max(w - side, 0))
            y = min(max(y, 0), max(h - side, 0))
        }
        return (CGRect(x: x, y: y, width: side, height: side), guides)
    }

    /// The op for a window at `rect` (stage points) keeping its size: only the center changes.
    func centerOps(_ rect: CGRect) -> [EditOp] {
        let w = Double(stage.size.width), h = Double(stage.size.height)
        return [.cameraSet(CameraSetOp(aspect: key, center: [round4(Double(rect.midX) / w), round4(Double(rect.midY) / h)]))]
    }

    func moveOps(from start: CGRect, translation: CGSize, snap: Bool = true) -> (ops: [EditOp], guides: Guides) {
        let m = moved(start, by: translation, snap: snap)
        return (centerOps(m.rect), m.guides)
    }

    // MARK: Resizing the window

    /// The window after dragging one corner by `translation`: the opposite corner stays, the shape stays square,
    /// the side stays within the size limits and on the canvas.
    func resized(_ start: CGRect, corner: Corner, translation: CGSize) -> CGRect {
        let w = Double(stage.size.width), h = Double(stage.size.height)
        let short = min(w, h)
        let right = corner == .topRight || corner == .bottomRight
        let bottom = corner == .bottomLeft || corner == .bottomRight
        let anchor = Self.cornerPoint(opposite(corner), of: start)
        let grabbed = Self.cornerPoint(corner, of: start)
        let target = CGPoint(x: grabbed.x + translation.width, y: grabbed.y + translation.height)
        let dx = Double(target.x - anchor.x) * (right ? 1 : -1)
        let dy = Double(target.y - anchor.y) * (bottom ? 1 : -1)
        let roomX = right ? w - Double(anchor.x) : Double(anchor.x)
        let roomY = bottom ? h - Double(anchor.y) : Double(anchor.y)
        let lo = CameraSettings.sizeRange.lowerBound * short, hi = CameraSettings.sizeRange.upperBound * short
        let limit = min(hi, roomX, roomY)
        let side = min(max(max(dx, dy), lo), limit)
        let x = right ? Double(anchor.x) : Double(anchor.x) - side
        let y = bottom ? Double(anchor.y) : Double(anchor.y) - side
        return CGRect(x: x, y: y, width: side, height: side)
    }

    func opposite(_ c: Corner) -> Corner {
        switch c {
        case .topLeft: .bottomRight
        case .topRight: .bottomLeft
        case .bottomRight: .topLeft
        case .bottomLeft: .topRight
        }
    }

    func resizeOps(from start: CGRect, corner: Corner, translation: CGSize) -> [EditOp] {
        let r = resized(start, corner: corner, translation: translation)
        let w = Double(stage.size.width), h = Double(stage.size.height)
        let short = min(w, h)
        let size = min(max(round4(Double(r.width) / short), CameraSettings.sizeRange.lowerBound), CameraSettings.sizeRange.upperBound)
        return [.cameraSet(CameraSetOp(aspect: key, center: [round4(Double(r.midX) / w), round4(Double(r.midY) / h)], size: size))]
    }

    // MARK: Moving the crop of the full picture

    /// Dragging the full picture: the picture follows the pointer, so the point of it kept in the middle (`focus`)
    /// moves the other way. `startFocus` is the middle of the crop as it is drawn. Nil when nothing is cropped.
    func focusOps(startFocus: Vec2, translation: CGSize) -> [EditOp]? {
        guard fullCanMoveFocus else { return nil }
        let crop = fullCrop
        let rect = fullRect
        let flip = mirror ? -1.0 : 1.0
        let fx = startFocus.x - Double(translation.width) * flip * crop.width / max(Double(rect.width), 1e-9)
        let fy = startFocus.y - Double(translation.height) * crop.height / max(Double(rect.height), 1e-9)
        func clamp(_ f: Double, _ extent: Double) -> Double { extent >= 1 ? 0.5 : min(max(f, extent / 2), 1 - extent / 2) }
        return [.cameraSet(CameraSetOp(aspect: key, focus: [round4(clamp(fx, crop.width)), round4(clamp(fy, crop.height))]))]
    }
}
