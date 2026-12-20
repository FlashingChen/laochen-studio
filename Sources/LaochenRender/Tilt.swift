import Foundation
import LaochenCore

public struct TiltState: Equatable, Sendable {
    public var rotateX: Double
    public var rotateY: Double
    public var rotateZ: Double
    public var perspective: Double
    public var scale: Double
    public var offsetX: Double
    public var offsetY: Double

    public init(
        rotateX: Double = 0,
        rotateY: Double = 0,
        rotateZ: Double = 0,
        perspective: Double = 0.5,
        scale: Double = 1.0,
        offsetX: Double = 0.0,
        offsetY: Double = 0.0
    ) {
        self.rotateX = rotateX
        self.rotateY = rotateY
        self.rotateZ = rotateZ
        self.perspective = perspective
        self.scale = scale
        self.offsetX = offsetX
        self.offsetY = offsetY
    }

    public static let flat = TiltState()

    public var isFlat: Bool {
        abs(rotateX) < 1e-6 && abs(rotateY) < 1e-6 && abs(rotateZ) < 1e-6 &&
        abs(scale - 1.0) < 1e-6 && abs(offsetX) < 1e-6 && abs(offsetY) < 1e-6
    }

    public static func lerp(_ a: TiltState, _ b: TiltState, _ t: Double) -> TiltState {
        TiltState(
            rotateX: Easing.lerp(a.rotateX, b.rotateX, t),
            rotateY: Easing.lerp(a.rotateY, b.rotateY, t),
            rotateZ: Easing.lerp(a.rotateZ, b.rotateZ, t),
            perspective: Easing.lerp(a.perspective, b.perspective, t),
            scale: Easing.lerp(a.scale, b.scale, t),
            offsetX: Easing.lerp(a.offsetX, b.offsetX, t),
            offsetY: Easing.lerp(a.offsetY, b.offsetY, t)
        )
    }
}

public struct TiltParameters: Equatable, Sendable {
    /// Seconds (on the timeline) to ease into/out of a segment pose, clamped to half the segment's duration.
    public var transitionDuration: Double
    /// Maximum timeline gap between two segments that still blends directly without returning to flat.
    public var bridgeGap: Double

    public init(transitionDuration: Double = 0.45, bridgeGap: Double = 0.15) {
        self.transitionDuration = transitionDuration
        self.bridgeGap = bridgeGap
    }
}

/// 3D Motion segments mapped from source time onto the timeline.
///
/// Outside any segment the card is flat. Entering a segment eases smoothly into its pose and holds;
/// leaving eases back to flat. Adjacent or closely spaced segments blend directly between poses.
public struct TiltTrack: Sendable {
    public struct Entry: Equatable, Sendable {
        public var id: String
        public var start: Double
        public var end: Double
        public var pose: TiltState
        public var ease: Ease
        var holdStart: Double
        var holdEnd: Double
        var bridgedPrev: Bool
        var bridgedNext: Bool
    }

    public let entries: [Entry]
    public let parameters: TiltParameters

    public init(segments: [TiltSegment], timeMap: TimeMap, parameters: TiltParameters = .init()) {
        self.parameters = parameters
        let mapped: [(id: String, start: Double, end: Double, pose: TiltState, ease: Ease)] = segments.compactMap { s in
            let spans = timeMap.spans(forSource: s.start, s.end)
            guard let first = spans.first, let last = spans.last, last.timelineEnd - first.timelineStart > 1e-6 else { return nil }
            let pose = TiltState(
                rotateX: s.rotateX, rotateY: s.rotateY, rotateZ: s.rotateZ,
                perspective: s.perspective, scale: s.scale, offsetX: s.offsetX, offsetY: s.offsetY
            )
            return (s.id, first.timelineStart, last.timelineEnd, pose, s.ease)
        }.sorted { $0.start < $1.start }

        var built: [Entry] = []
        built.reserveCapacity(mapped.count)
        let trans = max(parameters.transitionDuration, 1e-6)
        let gapLimit = max(parameters.bridgeGap, 0)

        for i in mapped.indices {
            let cur = mapped[i]
            let len = cur.end - cur.start
            let bridgedPrev = i > 0 && (cur.start - mapped[i - 1].end) <= gapLimit + 1e-9
            let bridgedNext = i + 1 < mapped.count && (mapped[i + 1].start - cur.end) <= gapLimit + 1e-9
            var inLen = bridgedPrev ? min(trans / 2, len / 2) : min(trans, len / 2)
            var outLen = bridgedNext ? min(trans / 2, len / 2) : min(trans, len / 2)
            if inLen + outLen > len {
                let factor = len / (inLen + outLen)
                inLen *= factor
                outLen *= factor
            }
            built.append(Entry(
                id: cur.id, start: cur.start, end: cur.end, pose: cur.pose, ease: cur.ease,
                holdStart: cur.start + inLen, holdEnd: cur.end - outLen,
                bridgedPrev: bridgedPrev, bridgedNext: bridgedNext
            ))
        }
        self.entries = built
    }

    public func state(atTimeline t: Double) -> TiltState {
        guard !entries.isEmpty else { return .flat }
        for i in entries.indices {
            let e = entries[i]
            if t < e.start {
                if i > 0 && e.bridgedPrev {
                    let prev = entries[i - 1]
                    let span = max(e.holdStart - prev.holdEnd, 1e-9)
                    let u = Easing.apply(e.ease, (t - prev.holdEnd) / span)
                    return TiltState.lerp(prev.pose, e.pose, u)
                }
                return .flat
            }
            if t <= e.end {
                if t >= e.holdStart && t <= e.holdEnd {
                    return e.pose
                }
                if t < e.holdStart {
                    if e.bridgedPrev && i > 0 {
                        let prev = entries[i - 1]
                        let span = max(e.holdStart - prev.holdEnd, 1e-9)
                        let u = Easing.apply(e.ease, (t - prev.holdEnd) / span)
                        return TiltState.lerp(prev.pose, e.pose, u)
                    }
                    let span = max(e.holdStart - e.start, 1e-9)
                    let u = Easing.apply(e.ease, (t - e.start) / span)
                    return TiltState.lerp(.flat, e.pose, u)
                }
                if e.bridgedNext && i + 1 < entries.count {
                    let next = entries[i + 1]
                    let span = max(next.holdStart - e.holdEnd, 1e-9)
                    let u = Easing.apply(next.ease, (t - e.holdEnd) / span)
                    return TiltState.lerp(e.pose, next.pose, u)
                }
                let span = max(e.end - e.holdEnd, 1e-9)
                let u = Easing.apply(e.ease, (t - e.holdEnd) / span)
                return TiltState.lerp(e.pose, .flat, u)
            }
        }
        return .flat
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
