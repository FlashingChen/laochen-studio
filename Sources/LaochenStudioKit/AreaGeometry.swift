import CoreGraphics
import LaochenCapture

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

    /// The corner point for a handle on `r`.
    static func point(of handle: Handle, in r: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: CGPoint(x: r.minX, y: r.minY)
        case .topRight: CGPoint(x: r.maxX, y: r.minY)
        case .bottomLeft: CGPoint(x: r.minX, y: r.maxY)
        case .bottomRight: CGPoint(x: r.maxX, y: r.maxY)
        }
    }

    /// Places the `W × H` pill above the selection when there is room, else below or inside the top edge.
    static func sizePillFrame(for r: CGRect, in bounds: CGRect, pillSize: CGSize) -> CGRect {
        let gap: CGFloat = 10
        let edgePad: CGFloat = 8
        let y: CGFloat
        if r.minY - gap - pillSize.height >= bounds.minY + edgePad {
            y = r.minY - gap - pillSize.height
        } else if r.maxY + gap + pillSize.height <= bounds.maxY - edgePad {
            y = r.maxY + gap
        } else {
            y = min(max(r.minY + gap, bounds.minY + edgePad), bounds.maxY - pillSize.height - edgePad)
        }
        let x = min(max(r.midX - pillSize.width / 2, bounds.minX + edgePad), bounds.maxX - pillSize.width - edgePad)
        return CGRect(origin: CGPoint(x: x, y: y), size: pillSize)
    }

    /// The `area` argument for recording: x, y, width, height in whole points.
    static func captureArea(_ r: CGRect) -> [Double] {
        [r.minX, r.minY, r.width, r.height].map { $0.rounded() }
    }
}

/// Pure coordinate conversion and front-to-back hit-testing for the visual window picker.
/// Window frames from `CaptureTargets` use global top-left CG coordinates (origin at primary display's top-left).
enum WindowPickerGeometry {
    /// Converts an AppKit `NSScreen.frame` (global bottom-left) into CG global top-left coordinates.
    static func cgFrame(for appKitFrame: CGRect, mainDisplayHeight: CGFloat) -> CGRect {
        CGRect(x: appKitFrame.minX,
               y: mainDisplayHeight - appKitFrame.maxY,
               width: appKitFrame.width,
               height: appKitFrame.height)
    }

    /// Converts an AppKit global bottom-left point (e.g. `NSEvent.mouseLocation`) to CG global top-left.
    static func cgPoint(fromAppKit appKitPoint: CGPoint, mainDisplayHeight: CGFloat) -> CGPoint {
        CGPoint(x: appKitPoint.x, y: mainDisplayHeight - appKitPoint.y)
    }

    /// Converts a window rect in CG global top-left coordinates into a screen overlay's flipped local coordinates.
    static func localRect(forGlobalCGRect rect: CGRect, onScreenCGFrame screenFrame: CGRect) -> CGRect {
        CGRect(x: rect.minX - screenFrame.minX,
               y: rect.minY - screenFrame.minY,
               width: rect.width,
               height: rect.height)
    }

    /// Converts a point in a screen overlay's flipped local coordinates into CG global top-left coordinates.
    static func globalCGPoint(fromLocalFlippedPoint point: CGPoint, onScreenCGFrame screenFrame: CGRect) -> CGPoint {
        CGPoint(x: screenFrame.minX + point.x, y: screenFrame.minY + point.y)
    }

    /// Extracts a `CGRect` from a `WindowTarget.frame` array `[x, y, width, height]`.
    static func windowRect(_ window: WindowTarget) -> CGRect? {
        guard window.frame.count == 4 else { return nil }
        let w = window.frame[2], h = window.frame[3]
        guard w > 0, h > 0 else { return nil }
        return CGRect(x: window.frame[0], y: window.frame[1], width: w, height: h)
    }

    /// Returns the frontmost on-screen window containing `globalPoint`. `windows` must be ordered front-to-back.
    static func hitTest(globalPoint: CGPoint, windows: [WindowTarget]) -> WindowTarget? {
        for window in windows {
            guard window.onScreen, let rect = windowRect(window) else { continue }
            if rect.contains(globalPoint) { return window }
        }
        return nil
    }

    /// Centers a badge inside `visibleRect`, clamped so it stays inside `bounds` and fits smaller windows.
    static func badgeFrame(in visibleRect: CGRect, bounds: CGRect, preferredSize: CGSize) -> CGRect {
        let pad: CGFloat = 12
        let w = min(preferredSize.width, max(120, bounds.width - 2 * pad))
        let h = min(preferredSize.height, max(56, bounds.height - 2 * pad))
        let x = min(max(visibleRect.midX - w / 2, bounds.minX + pad), bounds.maxX - w - pad)
        let y = min(max(visibleRect.midY - h / 2, bounds.minY + pad), bounds.maxY - h - pad)
        return CGRect(x: x, y: y, width: w, height: h)
    }
}
