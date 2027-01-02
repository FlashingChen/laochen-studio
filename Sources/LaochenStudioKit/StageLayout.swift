import CoreGraphics
import Foundation
import LaochenCore
import LaochenRender

/// Geometry of the stage for direct manipulation: the flat, unzoomed card in stage points, the framing box of a
/// zoom segment, and the ops a drag on them produces. Pure (no views), so it is tested like the timeline math.
/// It uses the renderer's own layout and camera (`CardLayout`, `ZoomFraming`), so handles sit on what is drawn.
struct StageLayout {
    let size: CGSize
    let canvas: CanvasSize
    let sourceAspect: Double
    let cardSize: Vec2
    let style: StyleSettings
    let isCameraOnly: Bool

    /// Inset of the corner-radius grip from the card corner, in points.
    static let radiusGripInset: CGFloat = 16
    /// Zoom scales reachable by dragging the framing box.
    static let minFramingScale = 1.1

    init(size: CGSize, project: Project) {
        self.size = size
        canvas = CanvasSize(width: max(Int(size.width.rounded()), 2), height: max(Int(size.height.rounded()), 2))
        if let s = project.sources.screen.size, s.count == 2, s[1] > 0 { sourceAspect = Double(s[0]) / Double(s[1]) } else { sourceAspect = 16.0 / 9.0 }
        style = project.style
        isCameraOnly = project.cameraOnly
        cardSize = CardLayout.cardSize(canvas: canvas, padding: project.cameraOnly ? 0 : project.style.effectivePadding(aspect: canvas.aspectKey),
                                      sourceAspect: sourceAspect, fillsCanvas: project.cameraOnly)
    }

    // MARK: Card

    /// The flat card in stage points (what the stage shows with no zoom and no tilt).
    var cardRect: CGRect {
        let sx = size.width / CGFloat(canvas.width), sy = size.height / CGFloat(canvas.height)
        let w = CGFloat(cardSize.x) * sx, h = CGFloat(cardSize.y) * sy
        let c = CardLayout.flatCenter(canvas: canvas, cardSize: cardSize)   // the renderer's own card position
        return CGRect(x: CGFloat(c.x) * sx - w / 2, y: CGFloat(c.y) * sy - h / 2, width: w, height: h)
    }

    /// Corner radius in stage points.
    var cornerRadius: CGFloat {
        isCameraOnly ? 0 : CGFloat(style.cornerRadius * canvas.styleUnit) * size.width / CGFloat(canvas.width)
    }

    func cardPoint(_ p: CGPoint) -> Vec2 {
        let r = cardRect
        return Vec2(Double((p.x - r.minX) / r.width), Double((p.y - r.minY) / r.height))
    }

    func stagePoint(_ n: Vec2) -> CGPoint {
        let r = cardRect
        return CGPoint(x: r.minX + CGFloat(n.x) * r.width, y: r.minY + CGFloat(n.y) * r.height)
    }

    func contains(cardPoint n: Vec2) -> Bool { n.x >= 0 && n.x <= 1 && n.y >= 0 && n.y <= 1 }

    // MARK: Zoom framing

    /// The settled view of a zoom, in stage points.
    func framingRect(center: Vec2, scale: Double) -> CGRect {
        let r = ZoomFraming.visibleRect(center: center, scale: scale, canvas: canvas, cardSize: cardSize)
        let a = stagePoint(Vec2(r.minX, r.minY)), b = stagePoint(Vec2(r.maxX, r.maxY))
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }

    func framingRect(_ z: ZoomSegment) -> CGRect { framingRect(center: Self.center(z), scale: z.scale) }

    static func center(_ z: ZoomSegment) -> Vec2 { z.center.count == 2 ? Vec2(z.center[0], z.center[1]) : Vec2(0.5, 0.5) }

    /// Dragging the framing box: its center follows the pointer, kept where the view stays on the card.
    func moveOps(_ z: ZoomSegment, from start: Vec2, translation: CGSize) -> [EditOp] {
        let r = cardRect
        let c = start + Vec2(Double(translation.width / r.width), Double(translation.height / r.height))
        let clamped = ZoomFraming.clampCenter(c, scale: z.scale, canvas: canvas, cardSize: cardSize)
        return [.zoomUpdate(ZoomUpdateOp(id: z.id, at: [clamped.x, clamped.y]))]
    }

    /// Moving the framing box so it is centered on a point of the card.
    func recenterOps(_ z: ZoomSegment, at p: CGPoint) -> [EditOp] {
        moveOps(z, from: cardPoint(p), translation: .zero)
    }

    /// Dragging a corner of the framing box: the box grows or shrinks about its center, keeping its aspect.
    func scaleOps(_ z: ZoomSegment, corner p: CGPoint) -> [EditOp] {
        let c = Self.center(z)
        let n = cardPoint(p)
        let unit = ZoomFraming.visibleRect(center: Vec2(0.5, 0.5), scale: 2, canvas: canvas, cardSize: cardSize)
        let aspect = unit.height > 0 ? unit.width / unit.height : 1   // box width / height, in card units
        let width = max(2 * abs(n.x - c.x), 2 * abs(n.y - c.y) * aspect)
        let s = max(ZoomFraming.scale(forVisibleWidth: width, canvas: canvas, cardSize: cardSize), Self.minFramingScale)
        return scaleOps(z, scale: s)
    }

    /// A new scale for a zoom, re-clamping its center so the view stays on the card.
    func scaleOps(_ z: ZoomSegment, scale: Double) -> [EditOp] {
        let s = min(max(scale, Self.minFramingScale), Limits.maxZoomScale)
        let c = ZoomFraming.clampCenter(Self.center(z), scale: s, canvas: canvas, cardSize: cardSize)
        return [.zoomUpdate(ZoomUpdateOp(id: z.id, at: [c.x, c.y], scale: (s * 100).rounded() / 100))]
    }

    // MARK: Padding and radius

    enum Edge: CaseIterable { case left, right, top, bottom }

    func gripCenter(_ e: Edge) -> CGPoint {
        let r = cardRect
        switch e {
        case .left: return CGPoint(x: r.minX, y: r.midY)
        case .right: return CGPoint(x: r.maxX, y: r.midY)
        case .top: return CGPoint(x: r.midX, y: r.minY)
        case .bottom: return CGPoint(x: r.midX, y: r.maxY)
        }
    }

    /// Dragging a card edge: the card is resized symmetrically so that edge follows the pointer.
    func paddingOps(edge: Edge, to p: CGPoint) -> [EditOp] {
        let horizontal = edge == .left || edge == .right
        let sx = Double(CGFloat(canvas.width) / size.width), sy = Double(CGFloat(canvas.height) / size.height)
        let r = cardRect
        let extent = horizontal ? 2 * abs(Double(p.x - r.midX)) * sx : 2 * abs(Double(p.y - r.midY)) * sy
        let pad = CardLayout.padding(forExtent: extent, horizontal: horizontal, canvas: canvas, sourceAspect: sourceAspect)
        return [.styleSet(StyleSetOp(padding: (pad * 1000).rounded() / 1000))]
    }

    /// Where the corner-radius grip sits: inside the top-left corner, moving inward as the radius grows.
    var radiusGrip: CGPoint {
        let r = cardRect
        let d = cornerRadius * 0.5 + Self.radiusGripInset
        return CGPoint(x: r.minX + d, y: r.minY + d)
    }

    /// Dragging the radius grip along the diagonal.
    func radiusOps(to p: CGPoint) -> [EditOp] {
        let r = cardRect
        let d = ((p.x - r.minX) + (p.y - r.minY)) / 2 - Self.radiusGripInset
        let points = max(d, 0) * 2
        let unitPoints = CGFloat(canvas.styleUnit) * size.width / CGFloat(canvas.width)
        let value = min(Double(points / max(unitPoints, 1e-6)), 80)
        return [.styleSet(StyleSetOp(cornerRadius: value.rounded()))]
    }

    // MARK: When the stage shows the flat card

    /// True when the frame at `timelineTime` shows the card unzoomed and untilted, so card handles line up.
    static func showsFlatCard(_ p: Project, timelineTime t: Double) -> Bool {
        let map = p.timeMap
        let zooms = ZoomTimeline(segments: p.zoomSegments, timeMap: map)
        let settle = 1.3   // bridged gaps (CameraParameters.bridgeGap) and the zoom-out settle
        if zooms.entries.contains(where: { t >= $0.start - 0.05 && t <= $0.end + settle }) { return false }
        let tilt = TiltTrack(segments: p.tiltSegments, timeMap: map).state(atTimeline: t)
        return abs(tilt.rotateX) < 0.5 && abs(tilt.rotateY) < 0.5 && abs(tilt.rotateZ) < 0.5
            && abs(tilt.scale - 1.0) < 1e-3 && abs(tilt.offsetX) < 1e-3 && abs(tilt.offsetY) < 1e-3
    }
}
