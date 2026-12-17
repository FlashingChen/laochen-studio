import Foundation
import LaochenCore

public struct TiltState: Equatable, Sendable {
    public var rotateX: Double
    public var rotateY: Double
    public var rotateZ: Double
    public var perspective: Double

    public static let flat = TiltState(rotateX: 0, rotateY: 0, rotateZ: 0, perspective: 0.5)
    public var isFlat: Bool { rotateX == 0 && rotateY == 0 && rotateZ == 0 }
}

/// Tilt keyframes (source time). Between two keyframes the EARLIER keyframe's `ease` shapes the blend;
/// before the first and after the last the card holds that keyframe's pose. No keyframes = flat.
public struct TiltTrack: Sendable {
    let keyframes: [TiltKeyframe]

    public init(keyframes: [TiltKeyframe]) {
        self.keyframes = keyframes.sorted { $0.time < $1.time }
    }

    public func state(atSource s: Double) -> TiltState {
        guard let first = keyframes.first, let last = keyframes.last else { return .flat }
        func pose(_ k: TiltKeyframe) -> TiltState {
            TiltState(rotateX: k.rotateX, rotateY: k.rotateY, rotateZ: k.rotateZ, perspective: k.perspective)
        }
        if s <= first.time { return pose(first) }
        if s >= last.time { return pose(last) }
        var lo = 0, hi = keyframes.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if keyframes[mid].time <= s { lo = mid } else { hi = mid }
        }
        let a = keyframes[lo], b = keyframes[hi]
        let u = Easing.apply(a.ease, (s - a.time) / (b.time - a.time))
        return TiltState(rotateX: Easing.lerp(a.rotateX, b.rotateX, u), rotateY: Easing.lerp(a.rotateY, b.rotateY, u),
                         rotateZ: Easing.lerp(a.rotateZ, b.rotateZ, u), perspective: Easing.lerp(a.perspective, b.perspective, u))
    }

    /// Local card coordinates (pixels from the card center, y down) to the plane after the 3D rotation and
    /// perspective projection, still relative to the card center. Pure; the Metal side only receives the matrix.
    public static func project(_ p: Vec2, tilt: TiltState, cardWidth: Double) -> Vec2? {
        func rad(_ d: Double) -> Double { d * .pi / 180 }
        // Rotate in the card plane (Z), then tilt back/forward (X: positive = top recedes), then turn (Y: positive = right recedes).
        let cz = cos(rad(tilt.rotateZ)), sz = sin(rad(tilt.rotateZ))
        var x = p.x * cz - p.y * sz, y = p.x * sz + p.y * cz, z = 0.0
        let cx = cos(rad(tilt.rotateX)), sx = sin(rad(tilt.rotateX))
        (y, z) = (y * cx - z * sx, y * sx + z * cx)
        let cy = cos(rad(tilt.rotateY)), sy = sin(rad(tilt.rotateY))
        (x, z) = (x * cy + z * sy, -x * sy + z * cy)
        guard tilt.perspective > 0 else { return Vec2(x, y) }
        let d = cardWidth * (1 + 8 * pow(1 - min(tilt.perspective, 1), 2))
        let denom = d - z
        guard denom > d * 0.05 else { return nil }
        let k = d / denom
        return Vec2(x * k, y * k)
    }
}
