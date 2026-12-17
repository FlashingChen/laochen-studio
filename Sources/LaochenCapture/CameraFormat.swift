import Foundation

/// One format a camera offers, reduced to what the choice needs (no AVFoundation, so it is testable).
public struct CameraFormatCandidate: Equatable, Sendable {
    public var width: Int
    public var height: Int
    /// (min, max) frame rates the format supports.
    public var frameRates: [ClosedRange<Double>]

    public init(width: Int, height: Int, frameRates: [ClosedRange<Double>] = [1...30]) {
        self.width = width
        self.height = height
        self.frameRates = frameRates
    }

    var maxRate: Double { frameRates.map(\.upperBound).max() ?? 0 }
}

public struct CameraFormatChoice: Equatable, Sendable {
    /// Index into the candidate list.
    public var index: Int
    public var width: Int
    public var height: Int
    public var fps: Double
}

/// Which camera format to record: the largest 4:3 one up to 1920x1440 (full mode then needs almost no
/// cropping in 4:3 and 3:4), else the largest up to 1920x1080. Frame rate: the highest up to 30.
public enum CameraFormatChooser {
    public static let maxFPS = 30.0
    /// Aspect tolerance for "4:3".
    static let ratioTolerance = 0.02
    /// A 4:3 format smaller than this (short side) loses against a larger 16:9 one: a 640x480 face is not worth it.
    static let minUsefulShortSide = 720

    public static func choose(_ formats: [CameraFormatCandidate]) -> CameraFormatChoice? {
        let valid = formats.enumerated().filter { $0.element.width > 0 && $0.element.height > 0 && $0.element.maxRate > 0 }
        func isFourThree(_ f: CameraFormatCandidate) -> Bool {
            abs(Double(f.width) / Double(f.height) / (4.0 / 3.0) - 1) <= ratioTolerance
        }
        let fourThree = valid.filter {
            isFourThree($0.element) && $0.element.width <= 1920 && $0.element.height <= 1440
                && min($0.element.width, $0.element.height) >= minUsefulShortSide
        }
        let pool = fourThree.isEmpty ? valid.filter { $0.element.width <= 1920 && $0.element.height <= 1080 } : fourThree
        // Largest picture; at equal size the higher usable rate; then the first listed.
        guard let best = pool.max(by: { a, b in
            let pa = a.element.width * a.element.height, pb = b.element.width * b.element.height
            if pa != pb { return pa < pb }
            let ra = rate(for: a.element), rb = rate(for: b.element)
            if ra != rb { return ra < rb }
            return a.offset > b.offset
        }) else { return nil }
        return CameraFormatChoice(index: best.offset, width: best.element.width, height: best.element.height,
                                  fps: rate(for: best.element))
    }

    /// The frame rate to ask for: 30 when the format supports it, else the closest rate it has (preferring a lower one when
    /// none is above).
    static func rate(for f: CameraFormatCandidate) -> Double {
        if f.frameRates.contains(where: { $0.contains(maxFPS) }) { return maxFPS }
        // Below 30 only: its highest. With none below, the lowest rate above it.
        let below = f.frameRates.filter { $0.upperBound < maxFPS }.map(\.upperBound).max()
        let above = f.frameRates.filter { $0.lowerBound > maxFPS }.map(\.lowerBound).min()
        return below ?? above ?? min(maxFPS, f.maxRate)
    }
}
