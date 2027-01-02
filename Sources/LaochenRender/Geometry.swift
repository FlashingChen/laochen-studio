import Foundation
import LaochenCore

public typealias Vec2 = SIMD2<Double>

// MARK: - 3x3 matrices and homographies

/// Row-major 3x3 matrix acting on homogeneous 2D points.
public struct Matrix3: Equatable, Sendable {
    public var m: [Double]  // 9 values, row-major

    public init(_ m: [Double]) {
        precondition(m.count == 9)
        self.m = m
    }

    public static let identity = Matrix3([1, 0, 0, 0, 1, 0, 0, 0, 1])

    public subscript(row: Int, col: Int) -> Double { m[row * 3 + col] }

    public static func * (a: Matrix3, b: Matrix3) -> Matrix3 {
        var out = [Double](repeating: 0, count: 9)
        for r in 0..<3 { for c in 0..<3 { for k in 0..<3 { out[r * 3 + c] += a[r, k] * b[k, c] } } }
        return Matrix3(out)
    }

    /// Applies the matrix to a point and divides by w. Nil when the point maps to or behind the horizon.
    public func apply(_ p: Vec2) -> Vec2? {
        let x = self[0, 0] * p.x + self[0, 1] * p.y + self[0, 2]
        let y = self[1, 0] * p.x + self[1, 1] * p.y + self[1, 2]
        let w = self[2, 0] * p.x + self[2, 1] * p.y + self[2, 2]
        guard w > 1e-9 else { return nil }
        return Vec2(x / w, y / w)
    }

    public func inverse() -> Matrix3? {
        let a = m
        let det = a[0] * (a[4] * a[8] - a[5] * a[7]) - a[1] * (a[3] * a[8] - a[5] * a[6]) + a[2] * (a[3] * a[7] - a[4] * a[6])
        guard abs(det) > 1e-18 else { return nil }
        let d = 1 / det
        return Matrix3([
            (a[4] * a[8] - a[5] * a[7]) * d, (a[2] * a[7] - a[1] * a[8]) * d, (a[1] * a[5] - a[2] * a[4]) * d,
            (a[5] * a[6] - a[3] * a[8]) * d, (a[0] * a[8] - a[2] * a[6]) * d, (a[2] * a[3] - a[0] * a[5]) * d,
            (a[3] * a[7] - a[4] * a[6]) * d, (a[1] * a[6] - a[0] * a[7]) * d, (a[0] * a[4] - a[1] * a[3]) * d,
        ])
    }

    /// The homography taking four source points to four destination points (direct linear transform).
    public static func homography(from src: [Vec2], to dst: [Vec2]) -> Matrix3? {
        guard src.count == 4, dst.count == 4 else { return nil }
        var a = [[Double]](repeating: [Double](repeating: 0, count: 9), count: 8)
        for i in 0..<4 {
            let (x, y) = (src[i].x, src[i].y), (u, v) = (dst[i].x, dst[i].y)
            a[2 * i] = [x, y, 1, 0, 0, 0, -u * x, -u * y, u]
            a[2 * i + 1] = [0, 0, 0, x, y, 1, -v * x, -v * y, v]
        }
        for col in 0..<8 {
            var pivot = col
            for r in col..<8 where abs(a[r][col]) > abs(a[pivot][col]) { pivot = r }
            guard abs(a[pivot][col]) > 1e-12 else { return nil }
            a.swapAt(col, pivot)
            for r in 0..<8 where r != col {
                let f = a[r][col] / a[col][col]
                if f == 0 { continue }
                for c in col..<9 { a[r][c] -= f * a[col][c] }
            }
        }
        let h = (0..<8).map { a[$0][8] / a[$0][$0] } + [1]
        return Matrix3(h)
    }
}

// MARK: - Canvas and aspect

public enum AspectRatio: String, CaseIterable, Sendable {
    case source = "source"
    case widescreen = "16:9"
    case standard = "4:3"
    case square = "1:1"
    case portrait = "3:4"
    case vertical = "9:16"

    public var displayName: String {
        self == .source ? "原比例" : rawValue
    }

    public var ratio: Double {
        switch self {
        case .source: 16.0 / 9.0
        case .widescreen: 16.0 / 9.0
        case .standard: 4.0 / 3.0
        case .square: 1
        case .portrait: 3.0 / 4.0
        case .vertical: 9.0 / 16.0
        }
    }

    public func ratio(sourceSize: [Int]?) -> Double {
        if self == .source {
            if let s = sourceSize, s.count == 2, s[0] > 0, s[1] > 0 {
                return Double(s[0]) / Double(s[1])
            }
            return 16.0 / 9.0
        }
        return self.ratio
    }

    public static func parse(_ text: String) throws -> AspectRatio {
        guard let a = AspectRatio(rawValue: text.trimmingCharacters(in: .whitespaces)) else {
            throw LaochenError(.invalidValue, "Unknown aspect \"\(text)\".", hint: "Use source, 16:9, 4:3, 1:1, 3:4 or 9:16.")
        }
        return a
    }

    /// The nearest named fixed aspect for a size (never `.source`).
    public static func nearest(width: Int, height: Int) -> AspectRatio {
        let r = Double(width) / Double(max(height, 1))
        return allCases.filter { $0 != .source }.min { abs($0.ratio - r) < abs($1.ratio - r) }!
    }
}

public struct CanvasSize: Equatable, Hashable, Sendable, Codable {
    public var width: Int
    public var height: Int
    public init(width: Int, height: Int) { self.width = width; self.height = height }
    public var aspect: Double { Double(width) / Double(height) }

    /// Scale factor from the 1080p-class reference the style numbers (corner radius, shadow) are written for.
    /// It follows the SHORT side (1080 = 1), so 4:3 and 3:4 at the same named size use the same style numbers.
    public var styleUnit: Double { Double(min(width, height)) / 1080 }
}

/// Output size rules for `render` and `export`.
public enum OutputSizing {
    public enum Resolution: Equatable, Sendable {
        /// A named height such as 1080p. It is the SHORT side of the canvas, so 9:16 at 1080p is 1080x1920.
        case shortSide(Int)
        case exact(width: Int, height: Int)
    }

    public static func parseResolution(_ text: String) throws -> Resolution {
        let t = text.lowercased().trimmingCharacters(in: .whitespaces)
        switch t {
        case "720p": return .shortSide(720)
        case "1080p": return .shortSide(1080)
        case "1440p", "2k": return .shortSide(1440)
        case "4k", "2160p": return .shortSide(2160)
        default: break
        }
        let parts = t.split(separator: "x").compactMap { Int($0) }
        guard parts.count == 2, t.split(separator: "x").count == 2, parts[0] >= 16, parts[1] >= 16, parts[0] <= 8192, parts[1] <= 8192 else {
            throw LaochenError(.invalidValue, "Cannot read resolution \"\(text)\".",
                               hint: "Use WxH such as 1920x1080 (16 to 8192), or 720p, 1080p, 1440p, 4k.")
        }
        return .exact(width: parts[0], height: parts[1])
    }

    public static func even(_ v: Double) -> Int { max(2, Int((v / 2).rounded()) * 2) }

    public static func canvas(aspect: AspectRatio, shortSide: Int, sourceSize: [Int]? = nil) -> CanvasSize {
        switch aspect {
        case .source:
            let r = aspect.ratio(sourceSize: sourceSize)
            if r >= 1 {
                return CanvasSize(width: even(Double(shortSide) * r), height: even(Double(shortSide)))
            } else {
                return CanvasSize(width: even(Double(shortSide)), height: even(Double(shortSide) / r))
            }
        case .widescreen: return CanvasSize(width: even(Double(shortSide) * 16 / 9), height: even(Double(shortSide)))
        case .standard: return CanvasSize(width: even(Double(shortSide) * 4 / 3), height: even(Double(shortSide)))
        case .square: return CanvasSize(width: even(Double(shortSide)), height: even(Double(shortSide)))
        case .portrait: return CanvasSize(width: even(Double(shortSide)), height: even(Double(shortSide) * 4 / 3))
        case .vertical: return CanvasSize(width: even(Double(shortSide)), height: even(Double(shortSide) * 16 / 9))
        }
    }

    /// Resolves the canvas for an export or a render.
    /// - `aspect` and `resolution` are what the user asked for (nil = use the project's export settings).
    /// - `width` is the `render --width` override: the height follows from the aspect.
    public static func resolve(aspect: String?, resolution: String?, width: Int? = nil, defaults: ExportSettings,
                               sourceSize: [Int]? = nil) throws -> CanvasSize {
        let explicitAspect = try aspect.map(AspectRatio.parse)
        let defaultAspect = AspectRatio(rawValue: defaults.aspect) ?? .widescreen
        let chosen = explicitAspect ?? defaultAspect
        let chosenRatio = chosen.ratio(sourceSize: sourceSize)
        if let width {
            guard width >= 16, width <= 8192 else { throw LaochenError(.invalidValue, "Width must be between 16 and 8192.") }
            return CanvasSize(width: even(Double(width)), height: even(Double(width) / chosenRatio))
        }
        if let resolution {
            switch try parseResolution(resolution) {
            case .shortSide(let s): return canvas(aspect: chosen, shortSide: s, sourceSize: sourceSize)
            case .exact(let w, let h):
                if let explicitAspect, abs(Double(w) / Double(h) - chosenRatio) / chosenRatio > 0.02 {
                    throw LaochenError(.invalidValue, "Resolution \(w)x\(h) does not match aspect \(explicitAspect.rawValue).",
                                       hint: "Drop --aspect, or use a size with that aspect, or a named size such as 1080p.")
                }
                return CanvasSize(width: even(Double(w)), height: even(Double(h)))
            }
        }
        let base = defaults.resolution.count == 2 ? defaults.resolution : [1920, 1080]
        // The stored size wins only when it has the chosen aspect (a stored 9:16 aspect with a stale 1920x1080 size
        // must still export 9:16).
        if abs(Double(base[0]) / Double(base[1]) - chosenRatio) / chosenRatio < 0.02 {
            return CanvasSize(width: even(Double(base[0])), height: even(Double(base[1])))
        }
        return canvas(aspect: chosen, shortSide: min(base[0], base[1]), sourceSize: sourceSize)
    }
}

// MARK: - Card layout and camera

extension CanvasSize {
    /// The named aspect this canvas has (within 2%), nil for any other shape. Per-aspect settings (padding) use it.
    public var aspectKey: String? {
        let a = AspectRatio.nearest(width: width, height: height)
        return abs(aspect - a.ratio) / a.ratio < 0.02 ? a.rawValue : nil
    }
}

public enum CardLayout {
    /// Where the flat card's center sits on a 3:4 canvas, as a fraction of the canvas height (more room below).
    public static let portraitCenter = 0.453

    /// The fraction of the canvas height the flat card's center sits at.
    public static func centerFraction(canvas: CanvasSize) -> Double { canvas.aspectKey == "3:4" ? portraitCenter : 0.5 }

    /// The vertical offset (canvas pixels, negative = up) of the composition on top of `Camera.solve`: it moves the
    /// flat card to `centerFraction`, limited to what keeps a card `scale` times its size inside the canvas, so it is
    /// continuous in the scale and vanishes once a zoom makes the card cover the canvas height. `shiftY` is the
    /// camera's own vertical shift: the offset never pushes the card further out than the camera already has.
    public static func verticalOffset(canvas: CanvasSize, cardHeight: Double, scale: Double, shiftY: Double = 0) -> Double {
        let h = Double(canvas.height)
        let wanted = (centerFraction(canvas: canvas) - 0.5) * h
        if wanted == 0 { return 0 }
        let room = max(0, (h - cardHeight * scale) / 2)
        let off = min(max(wanted, -room), room)
        let bound = max(room, abs(shiftY))
        return min(max(off, -bound - shiftY), bound - shiftY)
    }

    /// The flat card's center in canvas pixels.
    public static func flatCenter(canvas: CanvasSize, cardSize: Vec2) -> Vec2 {
        Vec2(Double(canvas.width) / 2, Double(canvas.height) / 2 + verticalOffset(canvas: canvas, cardHeight: cardSize.y, scale: 1))
    }

    /// The unzoomed screen card: the source aspect fitted in the canvas minus padding, centered.
    /// Padding is a fraction of the canvas' SHORT side on every edge.
    /// With `fillsCanvas`, the card covers the whole canvas at the source aspect (center-cropped by the canvas)
    /// instead of fitting inside it. `padding` is ignored in that mode so no wallpaper gap can open up.
    public static func cardSize(canvas: CanvasSize, padding: Double, sourceAspect: Double, fillsCanvas: Bool = false) -> Vec2 {
        if fillsCanvas {
            let w = Double(canvas.width), h = Double(canvas.height)
            if w / h > sourceAspect { return Vec2(w, w / sourceAspect) }
            return Vec2(h * sourceAspect, h)
        }
        let pad = padding * Double(min(canvas.width, canvas.height))
        let aw = max(Double(canvas.width) - 2 * pad, 1), ah = max(Double(canvas.height) - 2 * pad, 1)
        if aw / ah > sourceAspect { return Vec2(ah * sourceAspect, ah) }
        return Vec2(aw, aw / sourceAspect)
    }
}

/// Camera zoom on the composition (card, shadow and cursor; the background stays put).
public struct Camera: Equatable, Sendable {
    /// Uniform scale around the canvas center.
    public var scale: Double
    /// Extra translation in canvas pixels, applied after scaling.
    public var shift: Vec2

    public static let identity = Camera(scale: 1, shift: .zero)

    /// Solves the camera for a zoom state.
    ///
    /// A magnification of `s` shows `1/s` of the card width when the card is fitted to the canvas, so the settled
    /// scale is `s` times the factor that makes the card fill the canvas. On the way there the log of the scale is
    /// proportional to the log of the magnification, and the shift is proportional to the scale: every point of
    /// the card moves on a straight line between the full view and the settled framing, with one speed profile.
    /// Only the settled shift is clamped (a card bigger than the canvas keeps covering it, a smaller one stays
    /// inside it). Clamping the shift during the move would pin the card to the center at the moment it is
    /// exactly as big as the canvas, which looks like the zoom-out getting stuck.
    public static func solve(canvas: CanvasSize, cardSize: Vec2, zoom: ZoomState, projectedFocus: Vec2) -> Camera {
        let m = zoom.magnification
        guard m > 1 + 1e-9 else { return .identity }
        let cw = Double(canvas.width), ch = Double(canvas.height)
        let fill = max(1, min(cw / cardSize.x, ch / cardSize.y))
        let target = max(zoom.targetScale, 1)
        // Barely zoomed targets only take part of the fill factor, so a scale near 1 stays near the full view.
        let reference = log(max(target, 1.3))
        func scale(_ magnification: Double) -> Double { magnification * pow(fill, log(magnification) / reference) }
        let s = scale(m), settled = scale(target)
        let limitX = abs(cardSize.x / 2 * settled - cw / 2)
        let limitY = abs(cardSize.y / 2 * settled - ch / 2)
        let end = Vec2(min(max(-projectedFocus.x * settled, -limitX), limitX),
                       min(max(-projectedFocus.y * settled, -limitY), limitY))
        return Camera(scale: s, shift: end * ((s - 1) / max(settled - 1, 0.1)))
    }

    static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }
}
