import Foundation
import LaochenCore

/// The cursor as the renderer draws it: a smoothed path through the recorded positions, the shape in
/// effect and the click presses. Everything is a pure function of source time.
public struct CursorPath: Sendable {
    public static let step = 1.0 / 240.0

    struct Sample: Sendable { var t: Double; var p: Vec2 }

    let raw: [Sample]
    let smoothed: [Sample]
    let shapesStorage: [(t: Double, shape: String)]
    public let downs: [Double]
    let ups: [Double]
    /// Times of pointer activity: every recorded position change and every press.
    let activity: [Double]
    public let smoothing: Double

    public var isEmpty: Bool { raw.isEmpty }

    public init(track: CursorTrack, smoothing: Double) {
        self.smoothing = smoothing
        var raw: [Sample] = []
        for e in track.events where e.hasPosition && (e.type == .move || e.type == .click || e.type == .scroll) {
            let p = Vec2(e.nx!, e.ny!)
            if let last = raw.last, last.t == e.t {
                raw[raw.count - 1].p = p
            } else {
                raw.append(Sample(t: e.t, p: p))
            }
        }
        self.raw = raw
        var shapeList: [(t: Double, shape: String)] = []
        for e in track.events where e.type == .cursor { if let s = e.shape { shapeList.append((e.t, s)) } }
        self.shapesStorage = shapeList
        downs = track.events.filter { $0.type == .click && ($0.state ?? "down") == "down" }.map(\.t)
        ups = track.events.filter { $0.type == .click && $0.state == "up" }.map(\.t)
        var acts: [Double] = []
        var prev: Vec2?
        for s in raw {
            if let p = prev, abs(p.x - s.p.x) < 1e-5, abs(p.y - s.p.y) < 1e-5 { continue }
            acts.append(s.t)
            prev = s.p
        }
        activity = (acts + downs).sorted()
        smoothed = smoothing > 0 ? Self.simulate(raw, smoothing: smoothing) : raw
    }

    /// Spring frequency (rad/s) for a smoothing value in (0, 1]: about 0.012 s of lag at 0.1 up to 0.2 s at 1.
    public static func omega(forSmoothing s: Double) -> Double { 80 * pow(0.06, min(max(s, 0), 1)) }

    /// Critically damped spring following the piecewise-linear raw path, sampled every `step` seconds.
    static func simulate(_ raw: [Sample], smoothing: Double) -> [Sample] {
        guard let first = raw.first, let last = raw.last else { return [] }
        let w = omega(forSmoothing: smoothing)
        var out: [Sample] = []
        var x = first.p, v = Vec2.zero
        var t = first.t
        let end = last.t + 1.5
        var idx = 0
        out.reserveCapacity(Int((end - t) / step) + 2)
        while t <= end {
            while idx + 1 < raw.count && raw[idx + 1].t <= t { idx += 1 }
            let target = Self.interpolate(raw, at: t, hint: idx, holdGap: holdGap)
            out.append(Sample(t: t, p: x))
            // exact step of a critically damped spring toward a constant target
            let rel = x - target
            let e = exp(-w * step)
            let tmp = (v + rel * w) * step
            x = target + (rel + tmp) * e
            v = (v - (v + rel * w) * (w * step)) * e
            t += step
        }
        out.append(Sample(t: t, p: x))
        return out
    }

    /// Recorded moves arrive at about 120 Hz while the pointer moves; a longer gap means it stood still (or an
    /// agent teleported it), so the raw path holds its position until the next sample instead of drifting.
    static let holdGap = 0.1

    static func interpolate(_ s: [Sample], at t: Double, hint: Int? = nil, holdGap: Double = .infinity) -> Vec2 {
        guard let first = s.first, let last = s.last else { return .zero }
        if t <= first.t { return first.p }
        if t >= last.t { return last.p }
        var lo = hint ?? 0, hi = s.count - 1
        if lo >= s.count - 1 || s[lo].t > t { lo = 0 }
        if s[lo + 1].t > t { hi = lo + 1 } else {
            while hi - lo > 1 {
                let mid = (lo + hi) / 2
                if s[mid].t <= t { lo = mid } else { hi = mid }
            }
        }
        let a = s[lo], b = s[hi]
        if b.t - a.t > holdGap { return a.p }
        let u = b.t > a.t ? (t - a.t) / (b.t - a.t) : 0
        return a.p + (b.p - a.p) * u
    }

    /// Smoothed position in normalized card coordinates, nil when the recording has no pointer data.
    public func position(at source: Double) -> Vec2? {
        guard !smoothed.isEmpty else { return nil }
        return Self.interpolate(smoothed, at: source, holdGap: Self.holdGap)   // smoothed samples are 1/240 s apart
    }

    /// Velocity of the smoothed cursor in normalized card units per second.
    public func velocity(at source: Double) -> Vec2 {
        let h = 1.0 / 60
        guard let a = position(at: source - h), let b = position(at: source + h) else { return .zero }
        return (b - a) / (2 * h)
    }

    /// 0...1 visibility when the cursor hides while idle: fully visible within `after` seconds of the last
    /// pointer activity, then fading out over `fadeOut`; fading back in over `fadeIn` before the next activity.
    public func idleOpacity(at source: Double, after: Double = 2.0, fadeOut: Double = 0.35, fadeIn: Double = 0.12) -> Double {
        guard !activity.isEmpty else { return 1 }
        var lo = 0, hi = activity.count   // first index with activity > source
        while lo < hi { let mid = (lo + hi) / 2; if activity[mid] <= source { lo = mid + 1 } else { hi = mid } }
        let last = lo > 0 ? activity[lo - 1] : (raw.first?.t ?? source)
        let next = lo < activity.count ? activity[lo] : Double.infinity
        func smooth(_ x: Double) -> Double { let t = min(max(x, 0), 1); return t * t * (3 - 2 * t) }
        let out = 1 - smooth((source - last - after) / fadeOut)
        let into = 1 - smooth((next - source) / fadeIn)
        return max(out, into)
    }

    /// The recorded cursor shape name at a time (default `arrow`).
    public func shape(at source: Double) -> String {
        var result = "arrow"
        for s in shapesStorage { if s.t <= source { result = s.shape } else { break } }
        return result
    }

    /// 0...1 how pressed the button is (1 while held, and at least `minHold` after a down).
    public func pressAmount(at source: Double, minHold: Double = 0.12) -> Double {
        for d in downs.reversed() where d <= source {
            let up = ups.first { $0 > d } ?? .infinity
            let nextDown = downs.first { $0 > d } ?? .infinity
            let releaseAt = min(max(up, d + minHold), nextDown)
            return source < releaseAt ? 1 : 0
        }
        return 0
    }

    /// Click presses within `window` source seconds before `source`, with their age.
    public func recentClicks(at source: Double, window: Double) -> [(time: Double, age: Double)] {
        downs.filter { $0 <= source && source - $0 < window }.map { (time: $0, age: source - $0) }
    }
}
