import CoreGraphics
import Foundation

/// Cursor artwork drawn from vector paths at runtime (no bundled assets). Each image is a square RGBA
/// bitmap, premultiplied, BGRA byte order, with the glyph in a 100x100 design grid (y down).
public enum CursorArtwork {
    public static let size = 256

    public static func bitmap(for shape: CursorShape) -> [UInt8] {
        let n = size
        var data = [UInt8](repeating: 0, count: n * n * 4)
        data.withUnsafeMutableBytes { raw in
            let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            guard let ctx = CGContext(data: raw.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info) else { return }
            ctx.translateBy(x: 0, y: CGFloat(n))
            ctx.scaleBy(x: CGFloat(n) / 100, y: -CGFloat(n) / 100)
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            switch shape {
            case .arrow: drawArrow(ctx)
            case .ibeam: drawIBeam(ctx)
            case .hand: drawHand(ctx)
            case .crosshair: drawCrosshair(ctx)
            }
        }
        return data
    }

    private static func shadow(_ ctx: CGContext) {
        // The shadow offset is in device space, which is y-up here: negative = down on screen.
        ctx.setShadow(offset: CGSize(width: 0.6 * 2.56, height: -1.6 * 2.56), blur: 3.2 * 2.56,
                      color: CGColor(gray: 0, alpha: 0.45))
    }

    private static let black = CGColor(gray: 0.04, alpha: 1)
    private static let white = CGColor(gray: 1, alpha: 1)

    private static func drawArrow(_ ctx: CGContext) {
        // The classic pointer: tip at the top left, tail to the lower right.
        let pts: [(Double, Double)] = [(0, 0), (0, 17), (4.2, 13.2), (7.2, 20), (10.3, 18.6), (7.3, 12), (13, 12)]
        let k = 3.6, ox = 10.0, oy = 8.0
        let path = CGMutablePath()
        for (i, p) in pts.enumerated() {
            let pt = CGPoint(x: ox + p.0 * k, y: oy + p.1 * k)
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        path.closeSubpath()
        ctx.saveGState()
        shadow(ctx)
        ctx.setStrokeColor(white)
        ctx.setLineWidth(7)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()
        ctx.setFillColor(black)
        ctx.addPath(path)
        ctx.fillPath()
    }

    private static func drawIBeam(_ ctx: CGContext) {
        func lines(_ width: CGFloat, _ color: CGColor, cap: CGLineCap) {
            ctx.setLineWidth(width)
            ctx.setStrokeColor(color)
            ctx.setLineCap(cap)
            ctx.move(to: CGPoint(x: 50, y: 12)); ctx.addLine(to: CGPoint(x: 50, y: 88))
            ctx.move(to: CGPoint(x: 38, y: 12)); ctx.addLine(to: CGPoint(x: 62, y: 12))
            ctx.move(to: CGPoint(x: 38, y: 88)); ctx.addLine(to: CGPoint(x: 62, y: 88))
            ctx.strokePath()
        }
        ctx.saveGState()
        shadow(ctx)
        lines(9, white, cap: .round)
        ctx.restoreGState()
        lines(4, black, cap: .butt)
    }

    private static func drawCrosshair(_ ctx: CGContext) {
        func cross(_ width: CGFloat, _ color: CGColor) {
            ctx.setLineWidth(width)
            ctx.setStrokeColor(color)
            ctx.move(to: CGPoint(x: 50, y: 18)); ctx.addLine(to: CGPoint(x: 50, y: 82))
            ctx.move(to: CGPoint(x: 18, y: 50)); ctx.addLine(to: CGPoint(x: 82, y: 50))
            ctx.strokePath()
        }
        ctx.saveGState()
        shadow(ctx)
        cross(8, white)
        ctx.restoreGState()
        cross(3.5, black)
    }

    private static func drawHand(_ ctx: CGContext) {
        func rr(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double) -> CGPath {
            CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
        }
        let parts = [
            rr(36, 9, 14, 50, 7),      // index finger
            rr(49, 38, 12.5, 30, 6.2), // middle
            rr(61, 42, 12.5, 28, 6.2), // ring
            rr(73, 48, 12, 24, 6),     // little
            rr(28, 50, 58, 40, 15),    // palm
            rr(20, 58, 20, 15, 7.5),   // thumb
        ]
        let all = CGMutablePath()
        for p in parts { all.addPath(p) }
        ctx.saveGState()
        shadow(ctx)
        ctx.setStrokeColor(black)
        ctx.setLineWidth(7)
        ctx.addPath(all)
        ctx.strokePath()
        ctx.restoreGState()
        ctx.setStrokeColor(black)
        ctx.setLineWidth(7)
        ctx.addPath(all)
        ctx.strokePath()
        ctx.setFillColor(white)
        ctx.addPath(all)
        ctx.fillPath()
        // finger grooves
        ctx.setStrokeColor(black)
        ctx.setLineWidth(2)
        for x in [49.0, 61.0, 73.0] {
            ctx.move(to: CGPoint(x: x, y: 60)); ctx.addLine(to: CGPoint(x: x, y: 76))
        }
        ctx.strokePath()
    }
}
