import CoreGraphics

/// Dragging the capture area on the overlay. All rects use the overlay's coordinates (origin top-left).
enum AreaGeometry {
    static let minSize: CGFloat = 48

    enum Handle: CaseIterable { case topLeft, topRight, bottomLeft, bottomRight }

    /// The rect spanned by two points.
    static func rect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// Keeps a rect inside `bounds` and at least `minSize` wide and tall.
    static func clamp(_ r: CGRect, in bounds: CGRect) -> CGRect {
        var out = r
        out.size.width = min(max(out.width, minSize), bounds.width)
        out.size.height = min(max(out.height, minSize), bounds.height)
        out.origin.x = min(max(out.minX, bounds.minX), bounds.maxX - out.width)
        out.origin.y = min(max(out.minY, bounds.minY), bounds.maxY - out.height)
        return out
    }

    /// Moves one corner to `point`; the opposite corner stays.
    static func resize(_ r: CGRect, handle: Handle, to point: CGPoint, in bounds: CGRect) -> CGRect {
        let fixed: CGPoint
        switch handle {
        case .topLeft: fixed = CGPoint(x: r.maxX, y: r.maxY)
        case .topRight: fixed = CGPoint(x: r.minX, y: r.maxY)
        case .bottomLeft: fixed = CGPoint(x: r.maxX, y: r.minY)
        case .bottomRight: fixed = CGPoint(x: r.minX, y: r.minY)
        }
        let p = CGPoint(x: min(max(point.x, bounds.minX), bounds.maxX), y: min(max(point.y, bounds.minY), bounds.maxY))
        var out = rect(from: fixed, to: p)
        // Enforce the minimum size on the side that moves.
        if out.width < minSize { out.size.width = minSize; if p.x < fixed.x { out.origin.x = fixed.x - minSize } }
        if out.height < minSize { out.size.height = minSize; if p.y < fixed.y { out.origin.y = fixed.y - minSize } }
        return clamp(out, in: bounds)
    }

    /// Which corner handle is under `point`, if any.
    static func handle(at point: CGPoint, in r: CGRect, radius: CGFloat = 14) -> Handle? {
        let corners: [(Handle, CGPoint)] = [(.topLeft, CGPoint(x: r.minX, y: r.minY)), (.topRight, CGPoint(x: r.maxX, y: r.minY)),
                                            (.bottomLeft, CGPoint(x: r.minX, y: r.maxY)), (.bottomRight, CGPoint(x: r.maxX, y: r.maxY))]
        return corners.first { hypot($0.1.x - point.x, $0.1.y - point.y) <= radius }?.0
    }

    /// The `area` argument for recording: x, y, width, height in whole points.
    static func captureArea(_ r: CGRect) -> [Double] {
        [r.minX, r.minY, r.width, r.height].map { $0.rounded() }
    }
}
