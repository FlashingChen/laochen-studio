import Foundation
import LaochenCore

/// What a settled zoom shows, and the reverse, for editing zooms directly on the stage. Pure; it uses the same
/// `Camera.solve` as the renderer, so the framing box is exactly what the video shows once the zoom has settled.
public enum ZoomFraming {
    /// A rectangle in normalized card coordinates (0...1, y down).
    public struct Rect: Equatable, Sendable {
        public var minX: Double, minY: Double, maxX: Double, maxY: Double
        public init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
            self.minX = minX; self.minY = minY; self.maxX = maxX; self.maxY = maxY
        }
        public var width: Double { maxX - minX }
        public var height: Double { maxY - minY }
        public var center: Vec2 { Vec2((minX + maxX) / 2, (minY + maxY) / 2) }
    }

    /// The part of the (flat) card a zoom of `scale` centered on `center` shows once settled, clipped to the card.
    public static func visibleRect(center: Vec2, scale: Double, canvas: CanvasSize, cardSize: Vec2) -> Rect {
        let zoom = ZoomState(amount: 1, targetScale: scale, center: center, segmentId: nil, magnification: max(scale, 1))
        let focus = Vec2((center.x - 0.5) * cardSize.x, (center.y - 0.5) * cardSize.y)
        let cam = Camera.solve(canvas: canvas, cardSize: cardSize, zoom: zoom, projectedFocus: focus)
        let mid = Vec2(Double(canvas.width) / 2,
                       Double(canvas.height) / 2 + CardLayout.verticalOffset(canvas: canvas, cardHeight: cardSize.y, scale: cam.scale, shiftY: cam.shift.y))
        func toCard(_ q: Vec2) -> Vec2 {
            let local = (q - mid - cam.shift) / cam.scale
            return Vec2(local.x / cardSize.x + 0.5, local.y / cardSize.y + 0.5)
        }
        let a = toCard(.zero), b = toCard(Vec2(Double(canvas.width), Double(canvas.height)))
        return Rect(minX: max(a.x, 0), minY: max(a.y, 0), maxX: min(b.x, 1), maxY: min(b.y, 1))
    }

    /// The scale whose settled view is `width` of the card wide (normalized), within the zoom limits.
    public static func scale(forVisibleWidth width: Double, canvas: CanvasSize, cardSize: Vec2) -> Double {
        let lo0 = 1.0, hi0 = Limits.maxZoomScale
        func w(_ s: Double) -> Double { visibleRect(center: Vec2(0.5, 0.5), scale: s, canvas: canvas, cardSize: cardSize).width }
        if width >= w(lo0) { return lo0 }
        if width <= w(hi0) { return hi0 }
        var lo = lo0, hi = hi0
        for _ in 0..<50 {
            let mid = (lo + hi) / 2
            if w(mid) > width { lo = mid } else { hi = mid }
        }
        return (lo + hi) / 2
    }

    /// Keeps a zoom center where its settled view stays inside the card (what the camera does when it clamps).
    public static func clampCenter(_ c: Vec2, scale: Double, canvas: CanvasSize, cardSize: Vec2) -> Vec2 {
        let r = visibleRect(center: Vec2(0.5, 0.5), scale: scale, canvas: canvas, cardSize: cardSize)
        let hx = min(r.width / 2, 0.5), hy = min(r.height / 2, 0.5)
        return Vec2(min(max(c.x, hx), 1 - hx), min(max(c.y, hy), 1 - hy))
    }
}

extension CardLayout {
    /// The padding (fraction of the canvas' short side) that makes the unzoomed card `extent` canvas pixels wide
    /// (`horizontal`) or tall, within 0...`Limits.maxPadding`.
    public static func padding(forExtent extent: Double, horizontal: Bool, canvas: CanvasSize, sourceAspect: Double) -> Double {
        func size(_ p: Double) -> Double {
            let s = cardSize(canvas: canvas, padding: p, sourceAspect: sourceAspect)
            return horizontal ? s.x : s.y
        }
        var lo = 0.0, hi = Limits.maxPadding
        if extent >= size(lo) { return lo }
        if extent <= size(hi) { return hi }
        for _ in 0..<50 {
            let mid = (lo + hi) / 2
            if size(mid) > extent { lo = mid } else { hi = mid }
        }
        return (lo + hi) / 2
    }
}
