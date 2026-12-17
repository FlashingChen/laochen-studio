import Foundation

/// Where the camera looks during one auto segment, planned ahead from the recorded cursor.
///
/// The recording is finished, so the camera does not have to chase the pointer: the path is cut into stretches
/// that fit a box inside the zoomed view, and each stretch is one steady shot aimed at where the pointer spends
/// its time. Moving around inside a shot never moves the camera; leaving it starts one move to the next shot.
struct ShotPlan: Sendable {
    struct Shot: Equatable, Sendable {
        var start: Double   // timeline
        var aim: Vec2       // framing center, normalized card coordinates
    }

    private struct Stretch {
        var start: Double, end: Double
        var lo: Vec2, hi: Vec2
        /// The points where the cursor was not flying past. They decide the framing; the rest only the timing.
        var calm: (lo: Vec2, hi: Vec2, sum: Vec2, count: Double)?

        init(_ p: Vec2, at t: Double, calm: Bool) {
            start = t; end = t; lo = p; hi = p
            if calm { settle(p) }
        }

        private mutating func settle(_ p: Vec2) {
            guard let c = calm else { calm = (p, p, p, 1); return }
            calm = (Vec2(min(c.lo.x, p.x), min(c.lo.y, p.y)), Vec2(max(c.hi.x, p.x), max(c.hi.y, p.y)), c.sum + p, c.count + 1)
        }

        /// Adds a point when the stretch still fits a box of side `side`.
        mutating func add(_ p: Vec2, at t: Double, calm: Bool, side: Double) -> Bool {
            let l = Vec2(min(lo.x, p.x), min(lo.y, p.y)), h = Vec2(max(hi.x, p.x), max(hi.y, p.y))
            guard h.x - l.x <= side, h.y - l.y <= side else { return false }
            lo = l; hi = h; end = t
            if calm { settle(p) }
            return true
        }
    }

    let shots: [Shot]

    /// - Parameters:
    ///   - points: the drawn cursor at evenly spaced timeline times, so the mean of a stretch weighs by time.
    ///   - framing: where the camera looks when the plan begins. It is kept while the cursor is comfortable there.
    init(points: [(t: Double, p: Vec2)], scale: Double, framing: Vec2, parameters: CameraParameters) {
        let view = 1 / max(scale, 1)
        var stretches: [Stretch] = []
        for (i, (t, p)) in points.enumerated() {
            var calm = true
            if i > 0, t > points[i - 1].t {
                let d = p - points[i - 1].p
                calm = max(abs(d.x), abs(d.y)) / (t - points[i - 1].t) < parameters.flyingSpeed * view
            }
            if stretches.isEmpty || !stretches[stretches.count - 1].add(p, at: t, calm: calm, side: parameters.shotBox * view) {
                stretches.append(Stretch(p, at: t, calm: calm))
            }
        }
        // A stretch the pointer only rushes through is not a shot: go straight to where it is heading.
        var stays: [Stretch] = []
        var passingSince: Double?
        for (i, s) in stretches.enumerated() {
            let last = i == stretches.count - 1
            if s.end - s.start < parameters.shortestShot, !(last && stays.isEmpty) {
                passingSince = passingSince ?? s.start
                continue
            }
            var s = s
            s.start = passingSince ?? s.start
            passingSince = nil
            stays.append(s)
        }

        var aim = framing
        var out: [Shot] = []
        for s in stays {
            func axis(_ now: Double, lo: Double, hi: Double, mean: Double) -> Double {
                let rest = parameters.restZone / 2 * view, reach = parameters.keepInside / 2 * view
                if lo >= now - rest, hi <= now + rest { return now }
                // Aim at the mean, but never so that a part of the stretch gets close to the view's edge.
                let a = min(max(mean, hi - reach), lo + reach)
                return min(max(a, view / 2), 1 - view / 2)
            }
            let c = s.calm ?? (s.lo, s.hi, s.lo + s.hi, 2)
            let mean = c.sum / c.count
            let next = Vec2(axis(aim.x, lo: c.lo.x, hi: c.hi.x, mean: mean.x), axis(aim.y, lo: c.lo.y, hi: c.hi.y, mean: mean.y))
            if out.isEmpty || next != aim { out.append(Shot(start: s.start, aim: next)) }
            aim = next
        }
        shots = out
    }

    /// The framing in effect at a time, `lead` seconds ahead of the cursor; nil without any cursor data.
    func aim(at t: Double, lead: Double) -> Vec2? {
        (shots.last { $0.start <= t + lead } ?? shots.first)?.aim
    }
}
