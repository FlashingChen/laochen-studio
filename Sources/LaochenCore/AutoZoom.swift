import Foundation

// MARK: - Parameters

/// Tunables of the auto-zoom heuristic. Every value has a default; `zoom regenerate` can override them.
public struct AutoZoomParameters: Equatable, Codable, Sendable {
    /// Seconds a segment starts before its first click or typing burst.
    public var preRoll: Double = 0.4
    /// Seconds a segment stays after its last activity.
    public var postRoll: Double = 0.8
    /// Shortest segment. Shorter ones are stretched, or dropped when the recording is too short.
    public var minDuration: Double = 1.2
    /// Activity closer in time than this joins the same segment (when it is also close in space).
    public var mergeGap: Double = 1.5
    /// Largest distance, as a fraction of the frame, between a new activity and the segment's centroid for it to join.
    public var maxClusterDistance: Double = 0.3
    /// Preferred zoom scale.
    public var scale: Double = 2.0
    /// A cluster that does not fit at this scale is not zoomed at all.
    public var minScale: Double = 1.4
    /// The activity's bounding box may fill at most this fraction of the zoomed view.
    public var fitMargin: Double = 0.85
    /// Key presses closer together than this (seconds) form one typing burst.
    public var typingGap: Double = 1.0
    /// A typing burst needs at least this many key presses (shortcuts with cmd or control do not count).
    public var minTypingKeys: Int = 3

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case preRoll, postRoll, minDuration, mergeGap, maxClusterDistance, scale, minScale, fitMargin, typingGap, minTypingKeys
    }

    /// Missing keys keep their defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AutoZoomParameters()
        preRoll = try c.decodeIfPresent(Double.self, forKey: .preRoll) ?? d.preRoll
        postRoll = try c.decodeIfPresent(Double.self, forKey: .postRoll) ?? d.postRoll
        minDuration = try c.decodeIfPresent(Double.self, forKey: .minDuration) ?? d.minDuration
        mergeGap = try c.decodeIfPresent(Double.self, forKey: .mergeGap) ?? d.mergeGap
        maxClusterDistance = try c.decodeIfPresent(Double.self, forKey: .maxClusterDistance) ?? d.maxClusterDistance
        scale = try c.decodeIfPresent(Double.self, forKey: .scale) ?? d.scale
        minScale = try c.decodeIfPresent(Double.self, forKey: .minScale) ?? d.minScale
        fitMargin = try c.decodeIfPresent(Double.self, forKey: .fitMargin) ?? d.fitMargin
        typingGap = try c.decodeIfPresent(Double.self, forKey: .typingGap) ?? d.typingGap
        minTypingKeys = try c.decodeIfPresent(Int.self, forKey: .minTypingKeys) ?? d.minTypingKeys
    }

    public func validate() throws {
        func check(_ ok: Bool, _ message: String) throws {
            if !ok { throw LaochenError(.invalidValue, message) }
        }
        try check(preRoll.isFinite && preRoll >= 0 && preRoll <= 10, "preRoll must be between 0 and 10 seconds.")
        try check(postRoll.isFinite && postRoll >= 0 && postRoll <= 30, "postRoll must be between 0 and 30 seconds.")
        try check(minDuration.isFinite && minDuration > 0 && minDuration <= 60, "minDuration must be between 0 and 60 seconds.")
        try check(mergeGap.isFinite && mergeGap >= 0 && mergeGap <= 60, "mergeGap must be between 0 and 60 seconds.")
        try check(maxClusterDistance.isFinite && maxClusterDistance > 0 && maxClusterDistance <= 2, "maxClusterDistance must be between 0 and 2.")
        try check(scale.isFinite && scale >= Limits.minZoomScale && scale <= Limits.maxZoomScale,
                  "scale must be between \(Limits.minZoomScale) and \(Limits.maxZoomScale).")
        try check(minScale.isFinite && minScale >= Limits.minZoomScale && minScale <= scale, "minScale must be between 1 and scale.")
        try check(fitMargin.isFinite && fitMargin > 0 && fitMargin <= 1, "fitMargin must be between 0 and 1.")
        try check(typingGap.isFinite && typingGap > 0 && typingGap <= 60, "typingGap must be between 0 and 60 seconds.")
        try check(minTypingKeys >= 1, "minTypingKeys must be at least 1.")
    }
}

/// A zoom the heuristic proposes. Times are source times.
public struct ZoomDraft: Codable, Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var center: [Double]
    public var scale: Double
}

// MARK: - Heuristic

public enum AutoZoom {
    /// One click, or one typing burst, with the pointer position it happened at.
    struct Activity {
        var start: Double
        var end: Double
        var x: Double
        var y: Double
    }

    /// Deterministic: the same track, duration and parameters always give the same drafts.
    /// The drafts never overlap each other and every one is at least `minDuration` long.
    public static func drafts(track: CursorTrack, duration: Double, params: AutoZoomParameters = .init()) -> [ZoomDraft] {
        guard duration > 0 else { return [] }
        let activities = self.activities(track: track, params: params)
        let clusters = self.clusters(activities, params: params)
        var drafts = clusters.compactMap { draft(for: $0, duration: duration, params: params) }
        drafts = resolveOverlaps(drafts, minDuration: params.minDuration)
        return drafts
    }

    // MARK: Activities

    static func activities(track: CursorTrack, params: AutoZoomParameters) -> [Activity] {
        let positions = PositionIndex(track.events)
        let margin = 0.05
        func inFrame(_ x: Double, _ y: Double) -> Bool { x >= -margin && x <= 1 + margin && y >= -margin && y <= 1 + margin }
        func clamp01(_ v: Double) -> Double { min(max(v, 0), 1) }

        var out: [Activity] = []
        for e in track.events where e.type == .click && e.state != "up" {
            guard let x = e.nx, let y = e.ny, inFrame(x, y) else { continue }
            out.append(Activity(start: e.t, end: e.t, x: clamp01(x), y: clamp01(y)))
        }

        // Typing bursts: keys without cmd/control, joined while the gap stays under typingGap.
        let keys = track.events.filter { e in
            e.type == .key && !(e.mods ?? []).contains(where: { $0 == "cmd" || $0 == "control" })
        }
        var burst: [CursorEvent] = []
        func flush() {
            defer { burst.removeAll() }
            guard burst.count >= params.minTypingKeys, let first = burst.first, let last = burst.last else { return }
            let p = positions.position(at: first.t)
            guard inFrame(p.x, p.y) else { return }
            out.append(Activity(start: first.t, end: last.t, x: clamp01(p.x), y: clamp01(p.y)))
        }
        for k in keys {
            if let last = burst.last, k.t - last.t >= params.typingGap { flush() }
            burst.append(k)
        }
        flush()

        return out.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
    }

    // MARK: Clustering

    struct Cluster {
        var start: Double
        var end: Double
        var xs: [Double]
        var ys: [Double]
        var centroidX: Double { xs.reduce(0, +) / Double(xs.count) }
        var centroidY: Double { ys.reduce(0, +) / Double(ys.count) }
    }

    static func clusters(_ activities: [Activity], params: AutoZoomParameters) -> [Cluster] {
        var result: [Cluster] = []
        for a in activities {
            if var c = result.last {
                let gap = a.start - c.end
                let dx = a.x - c.centroidX, dy = a.y - c.centroidY
                if gap < params.mergeGap, (dx * dx + dy * dy).squareRoot() <= params.maxClusterDistance {
                    c.end = max(c.end, a.end)
                    c.xs.append(a.x)
                    c.ys.append(a.y)
                    result[result.count - 1] = c
                    continue
                }
            }
            result.append(Cluster(start: a.start, end: a.end, xs: [a.x], ys: [a.y]))
        }
        return result
    }

    // MARK: Segment from a cluster

    static func draft(for c: Cluster, duration: Double, params: AutoZoomParameters) -> ZoomDraft? {
        var start = max(0, c.start - params.preRoll)
        var end = min(duration, c.end + params.postRoll)
        if end - start < params.minDuration {
            end = min(duration, start + params.minDuration)
            if end - start < params.minDuration { start = max(0, end - params.minDuration) }
        }
        start = ms(start)
        end = ms(end)
        guard end - start >= params.minDuration - 1e-6 else { return nil }

        // Zoom as far as preferred, but keep the whole activity inside the zoomed view.
        let spanX = (c.xs.max() ?? 0) - (c.xs.min() ?? 0)
        let spanY = (c.ys.max() ?? 0) - (c.ys.min() ?? 0)
        let span = max(spanX, spanY, 1e-6)
        var scale = min(params.scale, params.fitMargin / span)
        guard scale >= params.minScale else { return nil }
        scale = min(max((scale * 100).rounded(.down) / 100, Limits.minZoomScale), Limits.maxZoomScale)

        // Center on the centroid, kept so the zoomed rectangle stays inside the frame.
        let half = 0.5 / scale
        let cx = min(max(c.centroidX, half), 1 - half)
        let cy = min(max(c.centroidY, half), 1 - half)
        return ZoomDraft(start: start, end: end, center: [round5(cx), round5(cy)], scale: scale)
    }

    /// Neighbouring clusters that are far apart in space but close in time can overlap once pre- and
    /// post-roll are added. The earlier one is shortened; if that makes it too short the later one
    /// starts where the earlier ends; if that makes the later one too short it is dropped.
    static func resolveOverlaps(_ drafts: [ZoomDraft], minDuration: Double) -> [ZoomDraft] {
        var out: [ZoomDraft] = []
        for var d in drafts {
            if var prev = out.last, d.start < prev.end {
                if d.start - prev.start >= minDuration - 1e-6 {
                    prev.end = d.start
                    out[out.count - 1] = prev
                } else {
                    d.start = prev.end
                    if d.end - d.start < minDuration - 1e-6 { continue }
                }
            }
            out.append(d)
        }
        return out
    }

    // MARK: Helpers

    static func ms(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
    static func round5(_ v: Double) -> Double { (v * 100_000).rounded() / 100_000 }

    /// Last known pointer position at a time.
    struct PositionIndex {
        private var times: [Double] = []
        private var points: [(x: Double, y: Double)] = []

        init(_ events: [CursorEvent]) {
            for e in events where (e.type == .move || e.type == .click || e.type == .scroll) {
                if let x = e.nx, let y = e.ny {
                    times.append(e.t)
                    points.append((x, y))
                }
            }
        }

        func position(at t: Double) -> (x: Double, y: Double) {
            guard !times.isEmpty else { return (0.5, 0.5) }
            var lo = 0, hi = times.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if times[mid] <= t { lo = mid + 1 } else { hi = mid }
            }
            return points[max(lo - 1, 0)]
        }
    }
}

// MARK: - Applying to a project

public struct AutoZoomPlan: Equatable, Sendable {
    /// `zoom.remove` ops for the auto segments being replaced, then `zoom.add` ops (origin auto).
    public var ops: [EditOp]
    public var removed: [String]
    public var added: [ZoomDraft]
}

extension Project {
    /// Plans a regeneration of the auto zoom segments. Manual segments are never touched or overlapped.
    /// With `sourceRange`, only auto segments intersecting it are replaced and only drafts intersecting it are added.
    public func autoZoomPlan(track: CursorTrack, params: AutoZoomParameters = .init(),
                             sourceRange: ClosedRange<Double>? = nil) throws -> AutoZoomPlan {
        try params.validate()
        func intersects(_ s: Double, _ e: Double) -> Bool {
            guard let r = sourceRange else { return true }
            return s < r.upperBound && e > r.lowerBound
        }
        let removing = zoomSegments.filter { $0.origin == .auto && intersects($0.start, $0.end) }
        let removingIds = Set(removing.map(\.id))
        let blocked = zoomSegments.filter { !removingIds.contains($0.id) }.map { ($0.start, $0.end) }.sorted { $0.0 < $1.0 }

        var added: [ZoomDraft] = []
        for d in AutoZoom.drafts(track: track, duration: sources.screen.duration, params: params) where intersects(d.start, d.end) {
            var pieces = [(d.start, d.end)]
            for b in blocked {
                pieces = pieces.flatMap { p -> [(Double, Double)] in
                    if b.1 <= p.0 || b.0 >= p.1 { return [p] }
                    var out: [(Double, Double)] = []
                    if b.0 > p.0 { out.append((p.0, b.0)) }
                    if b.1 < p.1 { out.append((b.1, p.1)) }
                    return out
                }
            }
            for p in pieces where p.1 - p.0 >= params.minDuration - 1e-6 {
                added.append(ZoomDraft(start: p.0, end: p.1, center: d.center, scale: d.scale))
            }
        }

        let ops: [EditOp] = removing.map { .zoomRemove(ZoomRemoveOp(id: $0.id)) }
            + added.map { .zoomAdd(ZoomAddOp(start: $0.start, end: $0.end, at: $0.center, scale: $0.scale, source: true, origin: .auto)) }
        return AutoZoomPlan(ops: ops, removed: removing.map(\.id), added: added)
    }

    /// Converts a user time range to a source range through the time map (`source == true` means it already is one).
    public func sourceRange(start: Double, end: Double, source: Bool) throws -> ClosedRange<Double> {
        guard start.isFinite, end.isFinite, start >= 0, end > start else {
            throw LaochenError(.invalidRange, "end (\(fmt(end))) must be greater than start (\(fmt(start))).")
        }
        if source { return start...end }
        let spans = timeMap.spans(forTimeline: start, min(end, timelineDuration))
        guard let first = spans.first, let last = spans.last else {
            throw LaochenError(.outOfRange, "Range \(fmt(start))...\(fmt(end)) is outside the timeline (0...\(fmt(timelineDuration))).",
                               hint: "Use --source if these are source times.")
        }
        return first.sourceStart...last.sourceEnd
    }
}
