import Foundation
import LaochenCore

/// The ops behind the camera lane of the timeline. Camera segments live in source time and the camera ops reject
/// overlaps, so every function here clamps in SOURCE time against all segments (also those a cut hides) and
/// returns nil, never an invalid op, when there is no room. The lane behaves like the zoom lane.
enum CameraLane {
    /// Length of a segment made by a click or a double-click.
    static let newLength = 3.0
    /// The shortest segment the lane makes (the model's own limit is 0.2 s).
    static let minLength = 0.3

    private static let eps = 1e-9

    /// Free stretch of source time around `s`, between the neighbouring segments. Nil when `s` is inside one.
    static func freeStretch(_ p: Project, aroundSource s: Double, excluding id: String? = nil) -> ClosedRange<Double>? {
        let others = p.camera.segments.filter { $0.id != id }
        if others.contains(where: { s > $0.start + eps && s < $0.end - eps }) { return nil }
        let lo = others.map(\.end).filter { $0 <= s + eps }.max() ?? 0
        let hi = others.map(\.start).filter { $0 >= s - eps }.min() ?? p.sources.screen.duration
        return lo...max(lo, hi)
    }

    /// A new segment over a timeline range, cut down to the free source stretch it starts in. Nil without room.
    static func addOps(project p: Project, slot: ClosedRange<Double>, mode: CameraMode = .full) -> [EditOp]? {
        guard p.sources.camera != nil,
              let a = p.timeMap.source(forTimeline: min(max(slot.lowerBound, 0), p.timelineDuration), edge: .start),
              let b = p.timeMap.source(forTimeline: min(max(slot.upperBound, 0), p.timelineDuration), edge: .end),
              let free = freeStretch(p, aroundSource: a.source) else { return nil }
        let lo = max(a.source, free.lowerBound), hi = min(b.source, free.upperBound)
        guard hi - lo >= CameraSettings.minSegmentLength + 1e-6 else { return nil }
        return [.cameraAdd(CameraAddOp(start: lo, end: hi, mode: mode, source: true))]
    }

    /// Moves a whole segment so it starts at timeline time `t`, keeping its source length, between its neighbours.
    static func moveOps(project p: Project, id: String, toTimelineStart t: Double) -> [EditOp]? {
        guard let c = p.camera.segments.first(where: { $0.id == id }),
              let loc = p.timeMap.source(forTimeline: min(max(t, 0), p.timelineDuration), edge: .start) else { return nil }
        let len = c.end - c.start
        let others = p.camera.segments.filter { $0.id != id }
        let prevEnd = others.filter { $0.end <= c.start + eps }.map(\.end).max() ?? 0
        let nextStart = others.filter { $0.start >= c.end - eps }.map(\.start).min() ?? p.sources.screen.duration
        guard nextStart - prevEnd >= len - 1e-9 else { return nil }
        let s = min(max(loc.source, prevEnd), nextStart - len)
        return [.cameraUpdate(CameraUpdateOp(id: id, start: s, end: s + len, source: true))]
    }

    /// Drags one edge to a timeline time: stops at the neighbour and keeps the minimum length.
    static func resizeOps(project p: Project, id: String, edge: ZoomEdge, toTimeline t: Double) -> [EditOp]? {
        guard let c = p.camera.segments.first(where: { $0.id == id }),
              let loc = p.timeMap.source(forTimeline: min(max(t, 0), p.timelineDuration), edge: edge == .start ? .start : .end) else { return nil }
        let others = p.camera.segments.filter { $0.id != id }
        let prevEnd = others.filter { $0.end <= c.start + eps }.map(\.end).max() ?? 0
        let nextStart = others.filter { $0.start >= c.end - eps }.map(\.start).min() ?? p.sources.screen.duration
        switch edge {
        case .start:
            let v = min(max(loc.source, prevEnd), c.end - minLength)
            guard v < c.end - CameraSettings.minSegmentLength else { return nil }
            return [.cameraUpdate(CameraUpdateOp(id: id, start: v, source: true))]
        case .end:
            let v = max(min(loc.source, nextStart), c.start + minLength)
            guard v <= nextStart + eps, v > c.start + CameraSettings.minSegmentLength else { return nil }
            return [.cameraUpdate(CameraUpdateOp(id: id, end: v, source: true))]
        }
    }

    /// The segment a timeline time falls in (its source time inside the segment), if any.
    static func segment(_ p: Project, atTimeline t: Double) -> CameraSegment? {
        guard let s = p.timeMap.source(forTimeline: min(max(t, 0), p.timelineDuration), edge: .start)?.source else { return nil }
        return p.camera.segments.first { s >= $0.start - eps && s < $0.end - eps }
            ?? p.camera.segments.first { abs(s - $0.end) <= 1e-6 }
    }

    /// What a double-click on the webcam does at the playhead: leave the full segment there, make a hidden one full,
    /// or add a full segment from `slot` (the free stretch of the lane at the playhead). Nil when nothing fits.
    static func toggleFullOps(project p: Project, atTimeline t: Double, slot: ClosedRange<Double>?) -> [EditOp]? {
        guard p.sources.camera != nil else { return nil }
        if let c = segment(p, atTimeline: t) {
            if c.mode == .full { return [.cameraRemove(CameraRemoveOp(id: c.id))] }
            return [.cameraUpdate(CameraUpdateOp(id: c.id, mode: .full))]
        }
        guard let slot else { return nil }
        return addOps(project: p, slot: slot, mode: .full)
    }
}
