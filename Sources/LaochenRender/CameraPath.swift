import Foundation
import LaochenCore

/// Tunables of the camera. The values are judged by eye on real recordings; keep them in one place.
public struct CameraParameters: Equatable, Sendable {
    /// Simulation steps per timeline second. States in between are interpolated.
    public var sampleRate = 120.0
    /// The zoom-out starts this long before a segment's end (at most 40% of the segment), so most of the move is
    /// done when the segment ends.
    public var outLead = 0.35
    /// Segments closer than this pan straight from one to the next instead of zooming out in between.
    public var bridgeGap = 1.2
    /// Auto segments (`ShotPlan`), all as fractions of the zoomed view's size. One shot covers a stretch of cursor
    /// path that fits a box this big.
    public var shotBox = 0.55
    /// The framing is not touched while the cursor stays in this middle part of it.
    public var restZone = 0.6
    /// A new framing keeps the whole stretch inside this middle part of the view.
    public var keepInside = 0.84
    /// Stretches shorter than this (seconds) are the cursor passing through.
    public var shortestShot = 0.2
    /// The cursor is flying past, not working, above this speed (zoomed view widths per second).
    public var flyingSpeed = 1.5
    /// The move to a new shot starts this long before the cursor leaves the old one, which hides the spring's lag.
    public var followLead = 0.15
    /// Fastest spring (rad/s) of the framing, used as the cursor gets to the edge of the view.
    public var followOmegaMax = 22.0
    /// Between two close segments the first framing is kept while the cursor is in this middle part of it.
    public var holdZone = 0.8

    public init() {}

    /// Spring frequency in rad/s for a segment's ease: a critically damped spring is 95% of the way after about
    /// `4.74 / omega` seconds and starts and lands without a jolt.
    public static func omega(for ease: Ease) -> Double {
        switch ease {
        case .inOut: 12     // "Soft": about 0.4 s
        case .out: 17       // "Snap": about 0.28 s
        case .linear: 14
        case .in: 9
        }
    }
}

/// The camera as one continuous move over the whole timeline.
///
/// Zoom segments are targets, not ramps: a critically damped spring chases the target magnification (in log
/// space, so every doubling takes the same time) and the framing center. Segments close together are bridged: the camera pans from one to the next without zooming
/// out. Inside an auto segment the camera makes a few steady shots planned ahead from the recorded cursor
/// (`ShotPlan`) instead of chasing the pointer.
/// Simulated once at `sampleRate`, so any frame is a pure function of the project and the time.
public struct CameraPath: Sendable {
    struct Sample: Sendable {
        var z: Double        // ln(magnification)
        var w: Double        // 0...1 how far the move has come
        var f: Vec2          // framing center, normalized card coordinates
        var r: Double        // ln(target scale), smoothed so a pan between segments of different scales has no jump
        var segment: Int32   // target entry index, -1 when none
    }

    let samples: [Sample]
    let step: Double
    let ids: [String]
    public let parameters: CameraParameters

    public init(zooms: ZoomTimeline, timeMap: TimeMap, cursor: CursorPath?, parameters: CameraParameters = .init()) {
        self.parameters = parameters
        let step = 1 / parameters.sampleRate
        self.step = step
        let entries = zooms.entries
        ids = entries.map(\.id)
        let duration = timeMap.duration
        guard !entries.isEmpty, duration > 0 else { samples = []; return }

        func activeEnd(_ e: ZoomTimeline.Entry) -> Double { e.end - min(parameters.outLead, (e.end - e.start) * 0.4) }
        func clampFocus(_ c: Vec2, _ scale: Double) -> Vec2 {
            let half = 0.5 / max(scale, 1)
            guard half < 0.5 else { return Vec2(0.5, 0.5) }
            return Vec2(min(max(c.x, half), 1 - half), min(max(c.y, half), 1 - half))
        }

        /// The drawn cursor at a timeline time, kept on the card.
        func cursorPoint(_ t: Double) -> Vec2? {
            guard let cursor, let loc = timeMap.source(forTimeline: min(t, duration))
                    ?? timeMap.source(forTimeline: duration, edge: .end),
                  let c = cursor.position(at: loc.source) else { return nil }
            return Vec2(min(max(c.x, 0), 1), min(max(c.y, 0), 1))
        }
        func bridged(to i: Int) -> Bool {
            i > 0 && i < entries.count && entries[i].start - entries[i - 1].end < parameters.bridgeGap
        }
        func plan(_ i: Int, from start: Double, framing: Vec2) -> ShotPlan? {
            let e = entries[i]
            guard e.origin == .auto, cursor != nil else { return nil }
            // Staying zoomed in into another auto segment: look far enough past the end not to miss a cursor that
            // leaves just before it.
            let more = bridged(to: i + 1) && entries[i + 1].origin == .auto ? 2 * (parameters.shortestShot + parameters.followLead) : 0
            let count = max(Int((min(activeEnd(e) + more, duration) - start) / step), 0)
            let points = (0...count).compactMap { i -> (t: Double, p: Vec2)? in
                let t = start + Double(i) * step
                return cursorPoint(t).map { (t, $0) }
            }
            return ShotPlan(points: points, scale: e.scale, framing: framing, parameters: parameters)
        }
        /// Where a zoom that starts from the full view goes first.
        func opening(_ i: Int) -> Vec2 {
            let e = entries[i]
            let c = clampFocus(e.center, e.scale)
            return plan(i, from: e.start, framing: c)?.shots.first?.aim ?? c
        }

        var out: [Sample] = []
        out.reserveCapacity(Int(duration / step) + 3)
        var z = 0.0, vz = 0.0, w = 0.0, vw = 0.0
        // The first segment's framing is the aim from the start, so a zoom at time 0 grows from its point too.
        var upcoming = (index: 0, aim: opening(0))
        var f = upcoming.aim, vf = Vec2.zero
        var lz = log(entries[0].scale), vr = 0.0
        var sticky = f
        var shots: ShotPlan?
        var target = -1, lastTarget = -1
        var omega = CameraParameters.omega(for: entries[0].ease)
        var t = 0.0
        var next = 0   // first entry whose active window has not ended

        while true {
            // Which segment the camera is heading for.
            while next < entries.count && t >= activeEnd(entries[next]) { next += 1 }
            var chosen = -1
            if next < entries.count && t >= entries[next].start {
                chosen = next
            } else if bridged(to: next) {
                chosen = next   // between two close segments: pan on to the next one
                // ... but not while the cursor is still at work in the first one's picture. (Two auto segments
                // need no such wait, the shots decide.)
                if target == next - 1, entries[target].origin != .auto || entries[next].origin != .auto,
                   let c = cursorPoint(t + parameters.followLead) {
                    let reach = parameters.holdZone * 0.5 / max(entries[target].scale, 1)
                    if abs(c.x - sticky.x) <= reach, abs(c.y - sticky.y) <= reach { chosen = target }
                }
            }
            if chosen != target {
                // From one auto segment to the next, a framing that still suits the cursor is kept.
                let keeps = target >= 0 && chosen >= 0 && cursor != nil
                    && entries[target].origin == .auto && entries[chosen].origin == .auto
                target = chosen
                if chosen >= 0 {
                    let e = entries[chosen]
                    sticky = clampFocus(keeps ? sticky : e.center, e.scale)
                    shots = plan(chosen, from: t, framing: sticky)
                    lastTarget = chosen
                    omega = CameraParameters.omega(for: e.ease)
                }
            }

            var zT = 0.0, wT = 0.0, fT = f, rT = lz
            var omegaF = omega
            if target >= 0 {
                let e = entries[target]
                if let shots, let aim = shots.aim(at: t, lead: parameters.followLead) {
                    sticky = aim
                    if let p = cursorPoint(t) {
                        // Hurry while the cursor is ahead of the camera and close to the edge of the view.
                        let view = clampFocus(f, e.scale), half = 0.5 / max(e.scale, 1)
                        func ahead(_ p: Double, _ now: Double, _ goal: Double) -> Double {
                            (p - now) * (goal - now) > 0 ? abs(p - now) / half : 0
                        }
                        let off = max(ahead(p.x, view.x, aim.x), ahead(p.y, view.y, aim.y))
                        omegaF += max(parameters.followOmegaMax - omega, 0) * Camera.smoothstep(parameters.restZone, 1.1, off)
                    }
                }
                zT = log(e.scale); wT = 1; fT = sticky; rT = zT
            } else if next < entries.count, w < 0.02, z < 0.01 {
                // Zoomed out: aim at the next segment already, so its zoom grows from that point instead of
                // sweeping across the screen. Invisible while fully out (the focus only matters when zoomed).
                if upcoming.index != next { upcoming = (next, opening(next)) }
                fT = upcoming.aim
                rT = log(entries[next].scale)
            }

            out.append(Sample(z: z, w: w, f: f, r: lz, segment: Int32(w > 0.01 ? lastTarget : -1)))
            if t >= duration { break }

            Self.spring(&z, &vz, toward: zT, omega: omega, dt: step)
            Self.spring(&w, &vw, toward: wT, omega: omega, dt: step)
            Self.spring(&f.x, &vf.x, toward: fT.x, omega: omegaF, dt: step)
            Self.spring(&f.y, &vf.y, toward: fT.y, omega: omegaF, dt: step)
            Self.spring(&lz, &vr, toward: rT, omega: omega, dt: step)
            t = min(t + step, duration)
        }
        samples = out
    }

    /// Exact step of a critically damped spring toward a constant target.
    static func spring(_ x: inout Double, _ v: inout Double, toward target: Double, omega w: Double, dt: Double) {
        let rel = x - target
        let e = exp(-w * dt)
        let tmp = (v + rel * w) * dt
        x = target + (rel + tmp) * e
        v = (v - (v + rel * w) * (w * dt)) * e
    }

    public var isEmpty: Bool { samples.isEmpty }

    public func state(atTimeline t: Double) -> ZoomState {
        guard let last = samples.last else { return .none }
        let x = max(t, 0) / step
        let i = min(Int(x), samples.count - 1)
        let a = samples[i]
        let b = i + 1 < samples.count ? samples[i + 1] : last
        let u = min(max(x - Double(i), 0), 1)
        let z = a.z + (b.z - a.z) * u
        let w = a.w + (b.w - a.w) * u
        let f = a.f + (b.f - a.f) * u
        let seg = u < 0.5 ? a.segment : b.segment
        return ZoomState(amount: min(max(w, 0), 1), targetScale: exp(a.r + (b.r - a.r) * u), center: f,
                         segmentId: seg >= 0 ? ids[Int(seg)] : nil, magnification: max(exp(z), 1))
    }
}
