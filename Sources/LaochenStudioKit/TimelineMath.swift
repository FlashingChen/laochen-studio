import CoreGraphics
import Foundation
import LaochenCore
import LaochenRender

/// Auxiliary timeline lanes that are collapsed by default and can be toggled on in any combination.
enum AuxiliaryTrack: String, CaseIterable, Equatable, Sendable {
    case tilt, mask, camera

    static let displayOrder: [AuxiliaryTrack] = [.tilt, .mask, .camera]
}

/// Row layout of the timeline view (points, y down). Matches the design: ruler, clips (with mixed wave strip),
/// zoom lane, and at most one expanded auxiliary lane (3D tilt, mask, or camera).
enum TimelineMetrics {
    /// Core height with all auxiliary lanes collapsed (Video/Audio + Zoom).
    static let compactHeight = 160.0
    /// Height added when one auxiliary lane is expanded (3D tilt, mask, or camera).
    static let auxRowExtra = 30.0
    static let height = compactHeight + auxRowExtra
    /// The track headers (icon, name, count) on the left.
    static let gutter = 112.0
    static let rightInset = 24.0
    static let rulerY = 8.0
    /// The video row: the filmstrip on top, the mixed mic + system waveform in a strip under it.
    static let clipY = 34.0, clipH = 66.0, filmH = 42.0
    static let zoomY = 116.0, zoomH = 28.0
    /// Shared slot for the single currently expanded auxiliary track (3D tilt, mask, or camera).
    static let auxY = 152.0, auxH = 24.0
    static let tiltY = auxY, tiltH = auxH
    static let maskY = auxY, maskH = auxH
    static let cameraY = auxY, cameraH = auxH
    static let cameraRowExtra = auxRowExtra
    static let markerCenterY = 104.0
    /// Half the height of the tallest waveform bar in the clip's wave strip.
    static let waveHalf = 10.0
    static let edgeGrab = 7.0
    /// Minimum source duration left when trimming a clip edge in the GUI.
    static let minClipTrimDuration = 0.1
    static let minZoomDuration = 0.3
    static let minTiltDuration = 0.3
    static let minMaskDuration = 0.2
    /// Length of a zoom, tilt or mask made by a click on an empty lane.
    static let newZoomLength = 2.0
    static let newTiltLength = 2.0
    static let newMaskLength = 2.0
    /// Pointer travel (points) that turns a press into a drag.
    static let dragSlop = 3.0
}

/// Maps timeline seconds to view x and back. `zoom` 1 fits the whole timeline in the view.
struct TimelineViewport: Equatable {
    var width: Double
    var duration: Double
    var zoom = 1.0
    var scrollX = 0.0

    static let maxZoom = 60.0

    var contentWidth: Double { max(1, width - TimelineMetrics.gutter - TimelineMetrics.rightInset) }
    var fitPPS: Double { duration > 0 ? contentWidth / duration : 1 }
    var pps: Double { fitPPS * zoom }
    var maxScroll: Double { max(0, duration * pps - contentWidth) }

    func x(_ t: Double) -> Double { TimelineMetrics.gutter + t * pps - scrollX }
    func time(forX x: Double) -> Double { (x - TimelineMetrics.gutter + scrollX) / pps }

    mutating func clamp() {
        zoom = min(max(zoom, 1), Self.maxZoom)
        scrollX = min(max(scrollX, 0), maxScroll)
    }

    /// Zooms around a view x so the time under it stays put.
    mutating func zoom(by factor: Double, anchorX: Double) {
        let anchorTime = time(forX: anchorX)
        zoom *= factor
        zoom = min(max(zoom, 1), Self.maxZoom)
        scrollX = anchorTime * pps - (anchorX - TimelineMetrics.gutter)
        clamp()
    }

    /// Scrolls so `t` is visible (follows the playhead during playback).
    mutating func reveal(_ t: Double) {
        let x = self.x(t)
        let lo = TimelineMetrics.gutter + 24, hi = width - TimelineMetrics.rightInset - 24
        if x < lo { scrollX += x - lo } else if x > hi { scrollX += x - hi }
        clamp()
    }
}

enum ZoomEdge: Equatable { case start, end }
typealias ResizeEdge = ZoomEdge

enum TimelineHit: Equatable {
    case zoomEdge(String, ZoomEdge)
    case zoomBody(String)
    /// Free space on the zoom lane: hovering shows a dot, pressing and dragging draws a zoom from it.
    case zoomLane
    case tiltEdge(String, ZoomEdge)
    case tiltBody(String)
    /// Free space on the 3D tilt lane: hovering shows a dot, pressing and dragging draws a 3D segment from it.
    case tiltLane
    case maskEdge(String, ZoomEdge)
    case maskBody(String)
    /// Free space on the mask lane: hovering shows a dot, pressing and dragging draws a mask (overlaps allowed).
    case maskLane
    case cameraEdge(String, ZoomEdge)
    case cameraBody(String)
    /// Free space on the camera lane: like the zoom lane, a drag draws a full segment.
    case cameraLane
    /// The badge on a detected idle stretch: a click speeds it up.
    case idleBadge(Int)
    /// The speed label on a sped-up clip: a click puts it back to normal speed.
    case speedBadge(String)
    case clipEdge(id: String, edge: ResizeEdge)
    case clip(String)
    case empty
}

/// What the timeline shows, in timeline seconds. Built from a project (and its cursor track); no UI types.
struct TimelineScene: Equatable {
    struct ClipItem: Equatable {
        var id: String
        var start: Double, end: Double
        var sourceStart: Double, sourceEnd: Double
        var speed: Double
        var isSpedUp: Bool { speed > 1.0001 }
    }
    struct ZoomItem: Equatable {
        var id: String
        /// One piece per clip the segment crosses (a cut inside a zoom splits it visually).
        var pieces: [ClosedRange<Double>]
        var origin: ZoomOrigin
        var scale: Double
        var start: Double { pieces.first?.lowerBound ?? 0 }
        var end: Double { pieces.last?.upperBound ?? 0 }
    }
    struct TiltItem: Equatable {
        var id: String
        /// One piece per clip the segment crosses (a cut inside a segment splits it visually).
        var pieces: [ClosedRange<Double>]
        var rotateX: Double
        var rotateY: Double
        var scale: Double
        var start: Double { pieces.first?.lowerBound ?? 0 }
        var end: Double { pieces.last?.upperBound ?? 0 }
    }
    struct MaskItem: Equatable {
        var id: String
        var pieces: [ClosedRange<Double>]
        var rect: [Double]
        var style: MaskStyle
        var intensity: Double
        /// Visual sub-row index (0 or 1) when overlapping masks share the lane.
        var row: Int = 0
        var rowCount: Int = 1
        var start: Double { pieces.first?.lowerBound ?? 0 }
        var end: Double { pieces.last?.upperBound ?? 0 }
    }
    struct CameraItem: Equatable {
        var id: String
        /// One piece per clip the segment crosses, like a zoom.
        var pieces: [ClosedRange<Double>]
        var mode: CameraMode
        var start: Double { pieces.first?.lowerBound ?? 0 }
        var end: Double { pieces.last?.upperBound ?? 0 }
    }
    /// A stretch where nothing happens (no pointer or key input), not yet sped up or cut.
    struct IdleItem: Equatable {
        var start: Double, end: Double
        var sourceStart: Double, sourceEnd: Double
    }
    /// Visual badge for a replaced track interval on the timeline.
    struct OverrideBadge: Equatable {
        var id: String
        var track: TrackKind
        var label: String
        var fit: FitMode
        var pieces: [ClosedRange<Double>]
        var start: Double { pieces.first?.lowerBound ?? 0 }
        var end: Double { pieces.last?.upperBound ?? 0 }
    }

    var duration: Double
    var clips: [ClipItem]
    /// Timeline times where the source jumps (a cut).
    var cuts: [Double]
    var zooms: [ZoomItem]
    var tilts: [TiltItem]
    var masks: [MaskItem] = []
    var clicks: [Double]
    var keys: [Double]
    var idle: [IdleItem] = []
    /// The camera lane: only when the project has a camera source or camera override (the lane is absent otherwise).
    var hasCamera = false
    var cameras: [CameraItem] = []
    /// Replaced intervals on the screen track (drawn as subtle source badges on clips).
    var screenOverrides: [OverrideBadge] = []
    /// Which auxiliary lanes (3D tilt, mask, camera) are currently expanded. Empty by default (all 3 collapsed).
    var visibleAuxTracks: Set<AuxiliaryTrack> = []

    /// Effective expanded auxiliary tracks in fixed vertical order (Video/Audio + Zoom -> [Tilt] -> [Mask] -> [Camera]).
    var orderedVisibleAuxTracks: [AuxiliaryTrack] {
        AuxiliaryTrack.displayOrder.filter { track in
            visibleAuxTracks.contains(track) && (track != .camera || hasCamera)
        }
    }

    /// Dynamic top Y coordinate of an auxiliary track in view points, or nil when collapsed.
    func auxRowY(for track: AuxiliaryTrack) -> Double? {
        guard let idx = orderedVisibleAuxTracks.firstIndex(of: track) else { return nil }
        return TimelineMetrics.auxY + Double(idx) * TimelineMetrics.auxRowExtra
            + (track == .camera && orderedVisibleAuxTracks.contains(.mask) ? maskExtraHeight : 0)
    }

    var maskRowCount: Int { max(1, (masks.map(\.row).max() ?? 0) + 1) }
    var maskExtraHeight: Double { Double(maskRowCount - 1) * TimelineMetrics.auxRowExtra }
    func auxHeight(for track: AuxiliaryTrack) -> Double {
        TimelineMetrics.auxH + (track == .mask ? maskExtraHeight : 0)
    }
    var rowShift: Double { Double(orderedVisibleAuxTracks.count) * TimelineMetrics.auxRowExtra + (orderedVisibleAuxTracks.contains(.mask) ? maskExtraHeight : 0) }
    var height: Double { TimelineMetrics.compactHeight + rowShift }
    /// The wave strip at the bottom of the video row (mic and system audio mixed into one waveform).
    static var waveRect: (y: Double, h: Double) {
        (TimelineMetrics.clipY + TimelineMetrics.filmH, TimelineMetrics.clipH - TimelineMetrics.filmH)
    }

    static func build(project p: Project, track: CursorTrack?, visibleAuxTracks: Set<AuxiliaryTrack> = []) -> TimelineScene {
        let map = p.timeMap
        let clips = map.segments.map {
            ClipItem(id: $0.clipId, start: $0.timelineStart, end: $0.timelineEnd,
                     sourceStart: $0.sourceStart, sourceEnd: $0.sourceEnd, speed: $0.speed)
        }
        var cuts: [Double] = []
        for (a, b) in zip(map.segments, map.segments.dropFirst()) where abs(b.sourceStart - a.sourceEnd) > 1e-6 {
            cuts.append(a.timelineEnd)
        }
        func joinedPieces(_ spans: [TimeMapSpan]) -> [ClosedRange<Double>] {
            var result: [ClosedRange<Double>] = []
            for span in spans {
                if let last = result.last, span.timelineStart <= last.upperBound + 1e-6 {
                    result[result.count - 1] = last.lowerBound...max(last.upperBound, span.timelineEnd)
                } else {
                    result.append(span.timelineStart...span.timelineEnd)
                }
            }
            return result
        }
        let zooms: [ZoomItem] = p.zoomSegments.sorted { $0.start < $1.start }.compactMap { z in
            let spans = map.spans(forSource: z.start, z.end)
            guard !spans.isEmpty else { return nil }
            return ZoomItem(id: z.id, pieces: joinedPieces(spans), origin: z.origin, scale: z.scale)
        }
        let tilts: [TiltItem] = p.tiltSegments.sorted { $0.start < $1.start }.compactMap { t in
            let spans = map.spans(forSource: t.start, t.end)
            guard !spans.isEmpty else { return nil }
            return TiltItem(id: t.id, pieces: spans.map { $0.timelineStart...$0.timelineEnd },
                            rotateX: t.rotateX, rotateY: t.rotateY, scale: t.scale)
        }
        var rawMasks: [MaskItem] = p.masks.sorted { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }.compactMap { m in
            let spans = map.spans(forSource: m.start, m.end)
            guard !spans.isEmpty else { return nil }
            return MaskItem(id: m.id, pieces: spans.map { $0.timelineStart...$0.timelineEnd },
                            rect: m.rect, style: m.style, intensity: m.intensity)
        }
        // Assign visual sub-rows for overlapping masks (2 rows max in the lane so every overlapping mask is clickable).
        if rawMasks.count > 1 {
            var laneEnds: [Double] = []
            for i in rawMasks.indices {
                if let r = laneEnds.firstIndex(where: { $0 <= rawMasks[i].start + 1e-6 }) {
                    rawMasks[i].row = r
                    laneEnds[r] = rawMasks[i].end
                } else {
                    rawMasks[i].row = laneEnds.count
                    laneEnds.append(rawMasks[i].end)
                }
            }
            for i in rawMasks.indices { rawMasks[i].rowCount = laneEnds.count }
        }
        var clicks: [Double] = [], keys: [Double] = []
        for e in track?.events ?? [] {
            switch e.type {
            case .click where e.state != "up":
                if case .at(let t, _, _) = map.timeline(forSource: e.t) { clicks.append(t) }
            case .key:
                if case .at(let t, _, _) = map.timeline(forSource: e.t) { keys.append(t) }
            default: break
            }
        }
        var idle: [IdleItem] = []
        if let track, let plan = try? p.idlePlan(track: track, params: IdleParameters()) {
            idle = plan.ranges.compactMap { r in
                guard let a = r.timelineStart, let b = r.timelineEnd else { return nil }
                return IdleItem(start: a, end: b, sourceStart: r.sourceStart, sourceEnd: r.sourceEnd)
            }
        }
        let cameras: [CameraItem] = !p.hasCamera ? [] : p.camera.segments.sorted { $0.start < $1.start }.compactMap { c in
            let spans = map.spans(forSource: c.start, c.end)
            guard !spans.isEmpty else { return nil }
            return CameraItem(id: c.id, pieces: joinedPieces(spans), mode: c.mode)
        }
        let screenOverrides: [OverrideBadge] = p.trackOverrides.screen.sorted { $0.start < $1.start }.compactMap { ov in
            let spans = map.spans(forSource: ov.start, ov.end)
            guard !spans.isEmpty else { return nil }
            let name = p.mediaAsset(id: ov.assetId)?.displayName ?? ov.assetId
            return OverrideBadge(id: ov.id, track: .screen, label: name, fit: ov.fit,
                                 pieces: spans.map { $0.timelineStart...$0.timelineEnd })
        }
        return TimelineScene(duration: map.duration, clips: clips, cuts: cuts, zooms: zooms, tilts: tilts, masks: rawMasks, clicks: clicks, keys: keys,
                             idle: idle, hasCamera: p.hasCamera, cameras: cameras, screenOverrides: screenOverrides, visibleAuxTracks: visibleAuxTracks)
    }

    // MARK: Hit testing

    /// What is under `point` (view coordinates).
    func hit(at point: CGPoint, viewport v: TimelineViewport) -> TimelineHit {
        let y = Double(point.y), px = Double(point.x)
        if y >= TimelineMetrics.zoomY - 4, y <= TimelineMetrics.zoomY + TimelineMetrics.zoomH + 4 {
            // Edges win over the body so a short segment can still be resized.
            for z in zooms {
                let a = v.x(z.start), b = v.x(z.end)
                guard px >= a - TimelineMetrics.edgeGrab, px <= b + TimelineMetrics.edgeGrab else { continue }
                let nearStart = abs(px - a) <= TimelineMetrics.edgeGrab, nearEnd = abs(px - b) <= TimelineMetrics.edgeGrab
                if nearStart && nearEnd { return .zoomEdge(z.id, abs(px - a) <= abs(px - b) ? .start : .end) }
                if nearStart { return .zoomEdge(z.id, .start) }
                if nearEnd { return .zoomEdge(z.id, .end) }
                if z.pieces.contains(where: { px >= v.x($0.lowerBound) && px <= v.x($0.upperBound) }) { return .zoomBody(z.id) }
            }
            let t = v.time(forX: px)
            if t >= 0, t <= duration { return .zoomLane }
        }
        for aux in orderedVisibleAuxTracks {
            guard let rowY = auxRowY(for: aux), y >= rowY - 3, y <= rowY + auxHeight(for: aux) + 3 else { continue }
            switch aux {
            case .mask:
                // Check from top-most / later items first so clicking an overlapping mask picks a predictable one.
                for m in masks.reversed() {
                    let rowTop = rowY + Double(m.row) * TimelineMetrics.auxRowExtra
                    if y < rowTop || y > rowTop + TimelineMetrics.auxH { continue }
                    let a = v.x(m.start), b = v.x(m.end)
                    guard px >= a - TimelineMetrics.edgeGrab, px <= b + TimelineMetrics.edgeGrab else { continue }
                    let nearStart = abs(px - a) <= TimelineMetrics.edgeGrab, nearEnd = abs(px - b) <= TimelineMetrics.edgeGrab
                    if nearStart && nearEnd { return .maskEdge(m.id, abs(px - a) <= abs(px - b) ? .start : .end) }
                    if nearStart { return .maskEdge(m.id, .start) }
                    if nearEnd { return .maskEdge(m.id, .end) }
                    if m.pieces.contains(where: { px >= v.x($0.lowerBound) && px <= v.x($0.upperBound) }) { return .maskBody(m.id) }
                }
                let t = v.time(forX: px)
                if t >= 0, t <= duration { return .maskLane }
            case .tilt:
                for t in tilts {
                    let a = v.x(t.start), b = v.x(t.end)
                    guard px >= a - TimelineMetrics.edgeGrab, px <= b + TimelineMetrics.edgeGrab else { continue }
                    let nearStart = abs(px - a) <= TimelineMetrics.edgeGrab, nearEnd = abs(px - b) <= TimelineMetrics.edgeGrab
                    if nearStart && nearEnd { return .tiltEdge(t.id, abs(px - a) <= abs(px - b) ? .start : .end) }
                    if nearStart { return .tiltEdge(t.id, .start) }
                    if nearEnd { return .tiltEdge(t.id, .end) }
                    if t.pieces.contains(where: { px >= v.x($0.lowerBound) && px <= v.x($0.upperBound) }) { return .tiltBody(t.id) }
                }
                let t = v.time(forX: px)
                if t >= 0, t <= duration { return .tiltLane }
            case .camera:
                for c in cameras {
                    let a = v.x(c.start), b = v.x(c.end)
                    guard px >= a - TimelineMetrics.edgeGrab, px <= b + TimelineMetrics.edgeGrab else { continue }
                    let nearStart = abs(px - a) <= TimelineMetrics.edgeGrab, nearEnd = abs(px - b) <= TimelineMetrics.edgeGrab
                    if nearStart && nearEnd { return .cameraEdge(c.id, abs(px - a) <= abs(px - b) ? .start : .end) }
                    if nearStart { return .cameraEdge(c.id, .start) }
                    if nearEnd { return .cameraEdge(c.id, .end) }
                    if c.pieces.contains(where: { px >= v.x($0.lowerBound) && px <= v.x($0.upperBound) }) { return .cameraBody(c.id) }
                }
                let t = v.time(forX: px)
                if t >= 0, t <= duration { return .cameraLane }
            }
        }
        if y >= TimelineMetrics.clipY, y <= TimelineMetrics.clipY + TimelineMetrics.clipH {
            for (i, item) in idle.enumerated() {
                if let r = Self.badgeRect(x0: v.x(item.start), x1: v.x(item.end), width: Self.idleBadgeWidth), r.contains(point) {
                    return .idleBadge(i)
                }
            }
            for c in clips where c.isSpedUp {
                if let r = Self.badgeRect(x0: v.x(c.start), x1: v.x(c.end), width: Self.speedBadgeWidth), r.contains(point) {
                    return .speedBadge(c.id)
                }
            }
            // Keep handles inside their own block: adjacent clips sharing a cut never steal each other's edge.
            for c in clips {
                let a = v.x(c.start), b = v.x(c.end)
                guard px >= a, px <= b else { continue }
                let grab = min(TimelineMetrics.edgeGrab, (b - a) * 0.25)
                let nearStart = px <= a + grab, nearEnd = px >= b - grab
                if nearStart && nearEnd {
                    return .clipEdge(id: c.id, edge: abs(px - a) <= abs(px - b) ? .start : .end)
                }
                if nearStart { return .clipEdge(id: c.id, edge: .start) }
                if nearEnd { return .clipEdge(id: c.id, edge: .end) }
            }
            let t = v.time(forX: px)
            if let c = clips.first(where: { t >= $0.start && t < $0.end }) ?? (t == duration ? clips.last : nil) { return .clip(c.id) }
        }
        return .empty
    }

    // MARK: Lane helpers (zoom, tilt, camera)

    private func laneGap(at t: Double, spans: [(start: Double, end: Double)]) -> ClosedRange<Double>? {
        guard t >= 0, t <= duration, !spans.contains(where: { t > $0.start && t < $0.end }) else { return nil }
        let lo = spans.map(\.end).filter { $0 <= t + 1e-9 }.max() ?? 0
        let hi = spans.map(\.start).filter { $0 >= t - 1e-9 }.min() ?? duration
        return lo...max(lo, hi)
    }

    private func laneSlot(at t: Double, spans: [(start: Double, end: Double)], minLength: Double, defaultLength: Double) -> ClosedRange<Double>? {
        guard let g = laneGap(at: t, spans: spans), g.upperBound - g.lowerBound >= minLength - 1e-9 else { return nil }
        let len = min(defaultLength, g.upperBound - g.lowerBound)
        let start = min(max(t, g.lowerBound), g.upperBound - len)
        return start...(start + len)
    }

    private func laneAnchor(at t: Double, spans: [(start: Double, end: Double)], minLength: Double) -> Double? {
        guard let g = laneGap(at: t, spans: spans), g.upperBound - g.lowerBound >= minLength - 1e-9 else { return nil }
        return min(max(t, g.lowerBound), g.upperBound)
    }

    private func laneDraggedSlot(from a: Double, to b: Double, spans: [(start: Double, end: Double)], minLength: Double) -> ClosedRange<Double>? {
        guard let g = laneGap(at: a, spans: spans) else { return nil }
        let lo = max(min(a, b), g.lowerBound), hi = min(max(a, b), g.upperBound)
        guard hi - lo >= minLength - 1e-9 else { return nil }
        return lo...hi
    }

    /// The free stretch of the zoom lane around `t` (between the neighbouring segments), nil on a segment.
    func zoomGap(at t: Double) -> ClosedRange<Double>? {
        laneGap(at: t, spans: zooms.map { ($0.start, $0.end) })
    }

    /// Where a click at `t` puts a new zoom: it starts there and lasts `newZoomLength`, slid left or shortened
    /// to fit the free stretch. Nil when there is no room for the shortest zoom.
    func newZoomSlot(at t: Double) -> ClosedRange<Double>? {
        laneSlot(at: t, spans: zooms.map { ($0.start, $0.end) }, minLength: TimelineMetrics.minZoomDuration, defaultLength: TimelineMetrics.newZoomLength)
    }

    /// Where a press on the empty zoom lane at `t` would anchor a new zoom (the hover dot): `t` itself when the free
    /// stretch there can hold the shortest zoom, else nil (on a segment, or no room).
    func zoomAnchor(at t: Double) -> Double? {
        laneAnchor(at: t, spans: zooms.map { ($0.start, $0.end) }, minLength: TimelineMetrics.minZoomDuration)
    }

    /// The free stretch of the tilt lane around `t`, nil on a segment.
    func tiltGap(at t: Double) -> ClosedRange<Double>? {
        laneGap(at: t, spans: tilts.map { ($0.start, $0.end) })
    }

    func newTiltSlot(at t: Double) -> ClosedRange<Double>? {
        laneSlot(at: t, spans: tilts.map { ($0.start, $0.end) }, minLength: TimelineMetrics.minTiltDuration, defaultLength: TimelineMetrics.newTiltLength)
    }

    /// The tilt lane's hover dot, like `zoomAnchor`.
    func tiltAnchor(at t: Double) -> Double? {
        laneAnchor(at: t, spans: tilts.map { ($0.start, $0.end) }, minLength: TimelineMetrics.minTiltDuration)
    }

    /// The mask lane's hover dot: masks allow overlaps, so any point on the timeline is a valid anchor.
    func maskAnchor(at t: Double) -> Double? {
        guard t >= 0, t <= duration, duration >= TimelineMetrics.minMaskDuration - 1e-9 else { return nil }
        return min(max(t, 0), duration)
    }

    /// The camera lane's hover dot, like `zoomAnchor`.
    func cameraAnchor(at t: Double) -> Double? {
        guard hasCamera else { return nil }
        return laneAnchor(at: t, spans: cameras.map { ($0.start, $0.end) }, minLength: CameraLane.minLength)
    }

    // MARK: Snapping

    /// Times an edge snaps to while dragging: the ends of the timeline, cuts and clip edges, the playhead, other
    /// zoom, tilt, and camera segments' edges. The dragged item's own edges are left out.
    func snapTargets(playhead: Double?, excludingZoom zoomId: String? = nil, excludingCamera cameraId: String? = nil,
                     excludingTilt tiltId: String? = nil, excludingMask maskId: String? = nil) -> [Double] {
        var out: [Double] = [0, duration]
        if let playhead { out.append(playhead) }
        for c in clips { out += [c.start, c.end] }
        for z in zooms where z.id != zoomId { out += [z.start, z.end] }
        for c in cameras where c.id != cameraId { out += [c.start, c.end] }
        for t in tilts where t.id != tiltId { out += [t.start, t.end] }
        for m in masks where m.id != maskId { out += [m.start, m.end] }
        return out.sorted()
    }

    /// Pointer travel (points) within which an edge snaps.
    static let snapDistance = 7.0

    /// `t` pulled onto the nearest target within `snapDistance` points, and that target (nil: no snap).
    static func snap(_ t: Double, to targets: [Double], viewport v: TimelineViewport) -> (time: Double, guide: Double?) {
        guard v.pps > 0 else { return (t, nil) }
        let limit = snapDistance / v.pps
        guard let best = targets.min(by: { abs($0 - t) < abs($1 - t) }), abs(best - t) <= limit else { return (t, nil) }
        return (best, best)
    }

    /// A whole segment being moved: its start or its end, whichever is nearer a target, snaps.
    static func snapMove(start: Double, length: Double, to targets: [Double], viewport v: TimelineViewport) -> (start: Double, guide: Double?) {
        let a = snap(start, to: targets, viewport: v), b = snap(start + length, to: targets, viewport: v)
        switch (a.guide, b.guide) {
        case (nil, nil): return (start, nil)
        case (let g?, nil): return (g, g)
        case (nil, let g?): return (g - length, g)
        case (let ga?, let gb?): return abs(ga - start) <= abs(gb - (start + length)) ? (ga, ga) : (gb - length, gb)
        }
    }

    /// A zoom drawn by dragging from `a` to `b`, kept inside the free stretch where the drag began.
    func newZoomSlot(from a: Double, to b: Double) -> ClosedRange<Double>? {
        laneDraggedSlot(from: a, to: b, spans: zooms.map { ($0.start, $0.end) }, minLength: TimelineMetrics.minZoomDuration)
    }

    /// A tilt segment drawn by dragging from `a` to `b`, kept inside the free stretch where the drag began.
    func newTiltSlot(from a: Double, to b: Double) -> ClosedRange<Double>? {
        laneDraggedSlot(from: a, to: b, spans: tilts.map { ($0.start, $0.end) }, minLength: TimelineMetrics.minTiltDuration)
    }

    /// The op adding a zoom over a timeline range, looking at `center`.
    static func addZoomOps(_ slot: ClosedRange<Double>, center: [Double], scale: Double = 2) -> [EditOp] {
        [.zoomAdd(ZoomAddOp(start: slot.lowerBound, end: slot.upperBound, at: center, scale: scale, origin: .manual))]
    }

    /// The op adding a 3D tilt segment over a timeline range with a gentle default 3D pose.
    static func addTiltOps(
        _ slot: ClosedRange<Double>,
        rotateX: Double = 8,
        rotateY: Double = -10,
        rotateZ: Double = 0,
        perspective: Double = 0.5,
        scale: Double = 0.92,
        offsetX: Double = 0,
        offsetY: Double = 0
    ) -> [EditOp] {
        [.tiltAdd(TiltAddOp(
            start: slot.lowerBound, end: slot.upperBound,
            rotateX: rotateX, rotateY: rotateY, rotateZ: rotateZ,
            perspective: perspective, scale: scale, offsetX: offsetX, offsetY: offsetY, ease: .inOut
        ))]
    }

    private static func clampedMoveStart(
        project p: Project,
        current: (start: Double, end: Double),
        others: [(start: Double, end: Double)],
        toTimelineStart t: Double
    ) -> (start: Double, end: Double)? {
        guard let loc = p.timeMap.source(forTimeline: min(max(t, 0), p.timelineDuration), edge: .start) else { return nil }
        let len = current.end - current.start
        let prevEnd = others.filter { $0.end <= current.start + 1e-9 }.map(\.end).max() ?? 0
        let nextStart = others.filter { $0.start >= current.end - 1e-9 }.map(\.start).min() ?? p.sources.screen.duration
        guard nextStart - prevEnd >= len - 1e-9 else { return nil }
        let s = min(max(loc.source, prevEnd), nextStart - len)
        return (s, s + len)
    }

    private static func clampedResizeEdge(
        project p: Project,
        current: (start: Double, end: Double),
        others: [(start: Double, end: Double)],
        edge: ZoomEdge,
        toTimeline t: Double,
        minLength: Double
    ) -> (start: Double?, end: Double?)? {
        guard let loc = p.timeMap.source(forTimeline: min(max(t, 0), p.timelineDuration), edge: edge == .start ? .start : .end) else { return nil }
        let prevEnd = others.filter { $0.end <= current.start + 1e-9 }.map(\.end).max() ?? 0
        let nextStart = others.filter { $0.start >= current.end - 1e-9 }.map(\.start).min() ?? p.sources.screen.duration
        switch edge {
        case .start:
            let v = min(max(loc.source, prevEnd), current.end - minLength)
            return (v, nil)
        case .end:
            let v = max(min(loc.source, nextStart), current.start + minLength)
            return (nil, v)
        }
    }

    /// Ops moving a whole segment so it starts at timeline time `t`, keeping its source length, clamped between
    /// its neighbours and the source. Nil when the time is not on the timeline.
    static func moveOps(project p: Project, zoomId: String, toTimelineStart t: Double) -> [EditOp]? {
        guard let z = p.zoomSegments.first(where: { $0.id == zoomId }),
              let r = clampedMoveStart(project: p, current: (z.start, z.end),
                                       others: p.zoomSegments.filter { $0.id != zoomId }.map { ($0.start, $0.end) },
                                       toTimelineStart: t) else { return nil }
        return [.zoomUpdate(ZoomUpdateOp(id: zoomId, start: r.start, end: r.end, source: true))]
    }

    /// Candidate ops for dragging a zoom edge to a timeline time, clamped so segments never overlap
    /// and keep a minimum length. Nil when the time is not on the timeline.
    static func resizeOps(project p: Project, zoomId: String, edge: ZoomEdge, toTimeline t: Double) -> [EditOp]? {
        guard let z = p.zoomSegments.first(where: { $0.id == zoomId }),
              let r = clampedResizeEdge(project: p, current: (z.start, z.end),
                                        others: p.zoomSegments.filter { $0.id != zoomId }.map { ($0.start, $0.end) },
                                        edge: edge, toTimeline: t, minLength: TimelineMetrics.minZoomDuration) else { return nil }
        return [.zoomUpdate(ZoomUpdateOp(id: zoomId, start: r.start, end: r.end, source: true))]
    }

    static func moveTiltOps(project p: Project, tiltId: String, toTimelineStart t: Double) -> [EditOp]? {
        guard let seg = p.tiltSegments.first(where: { $0.id == tiltId }),
              let r = clampedMoveStart(project: p, current: (seg.start, seg.end),
                                       others: p.tiltSegments.filter { $0.id != tiltId }.map { ($0.start, $0.end) },
                                       toTimelineStart: t) else { return nil }
        return [.tiltUpdate(TiltUpdateOp(id: tiltId, start: r.start, end: r.end, source: true))]
    }

    static func resizeTiltOps(project p: Project, tiltId: String, edge: ZoomEdge, toTimeline t: Double) -> [EditOp]? {
        guard let seg = p.tiltSegments.first(where: { $0.id == tiltId }),
              let r = clampedResizeEdge(project: p, current: (seg.start, seg.end),
                                        others: p.tiltSegments.filter { $0.id != tiltId }.map { ($0.start, $0.end) },
                                        edge: edge, toTimeline: t, minLength: TimelineMetrics.minTiltDuration) else { return nil }
        return [.tiltUpdate(TiltUpdateOp(id: tiltId, start: r.start, end: r.end, source: true))]
    }

    /// A mask drawn by dragging from `a` to `b`. Overlaps are allowed, so it is clamped only to the timeline bounds.
    func newMaskSlot(from a: Double, to b: Double) -> ClosedRange<Double>? {
        let lo = max(min(a, b), 0), hi = min(max(a, b), duration)
        guard hi - lo >= TimelineMetrics.minMaskDuration - 1e-9 else { return nil }
        return lo...hi
    }

    /// The op adding a mask over a timeline range with a default centered box.
    static func addMaskOps(
        _ slot: ClosedRange<Double>,
        rect: [Double] = [0.35, 0.35, 0.30, 0.16],
        style: MaskStyle = .blur,
        intensity: Double = MaskSegment.defaultIntensity
    ) -> [EditOp] {
        [.maskAdd(MaskAddOp(start: slot.lowerBound, end: slot.upperBound, rect: rect, style: style, intensity: intensity))]
    }

    static func moveMaskOps(project p: Project, maskId: String, toTimelineStart t: Double) -> [EditOp]? {
        guard let m = p.masks.first(where: { $0.id == maskId }),
              let loc = p.timeMap.source(forTimeline: min(max(t, 0), p.timelineDuration), edge: .start) else { return nil }
        let len = m.end - m.start
        let maxStart = max(0, p.sources.screen.duration - len)
        let s = min(max(loc.source, 0), maxStart)
        return [.maskUpdate(MaskUpdateOp(id: maskId, start: s, end: s + len, source: true))]
    }

    static func resizeMaskOps(project p: Project, maskId: String, edge: ZoomEdge, toTimeline t: Double) -> [EditOp]? {
        guard let m = p.masks.first(where: { $0.id == maskId }),
              let loc = p.timeMap.source(forTimeline: min(max(t, 0), p.timelineDuration), edge: edge == .start ? .start : .end) else { return nil }
        switch edge {
        case .start:
            let v = min(max(loc.source, 0), m.end - TimelineMetrics.minMaskDuration)
            return [.maskUpdate(MaskUpdateOp(id: maskId, start: v, source: true))]
        case .end:
            let v = max(min(loc.source, p.sources.screen.duration), m.start + TimelineMetrics.minMaskDuration)
            return [.maskUpdate(MaskUpdateOp(id: maskId, end: v, source: true))]
        }
    }

    // MARK: Camera lane

    /// The free stretch of the camera lane around `t` (between the neighbouring segments), nil on a segment.
    func cameraGap(at t: Double) -> ClosedRange<Double>? {
        guard hasCamera, t >= 0, t <= duration, !cameras.contains(where: { t > $0.start && t < $0.end }) else { return nil }
        let lo = cameras.map(\.end).filter { $0 <= t + 1e-9 }.max() ?? 0
        let hi = cameras.map(\.start).filter { $0 >= t - 1e-9 }.min() ?? duration
        return lo...max(lo, hi)
    }

    /// Where a click at `t` puts a new full segment: it starts there and lasts `CameraLane.newLength`, slid left or
    /// shortened to fit the free stretch. Nil when there is no room for the shortest segment.
    func newCameraSlot(at t: Double) -> ClosedRange<Double>? {
        guard let g = cameraGap(at: t), g.upperBound - g.lowerBound >= CameraLane.minLength - 1e-9 else { return nil }
        let len = min(CameraLane.newLength, g.upperBound - g.lowerBound)
        let start = min(max(t, g.lowerBound), g.upperBound - len)
        return start...(start + len)
    }

    /// A segment drawn by dragging from `a` to `b`, kept inside the free stretch where the drag began.
    func newCameraSlot(from a: Double, to b: Double) -> ClosedRange<Double>? {
        guard let g = cameraGap(at: a) else { return nil }
        let lo = max(min(a, b), g.lowerBound), hi = min(max(a, b), g.upperBound)
        guard hi - lo >= CameraLane.minLength - 1e-9 else { return nil }
        return lo...hi
    }

    // MARK: Jumping between cuts

    /// The next (or previous) place where the picture jumps: a clip edge, a cut, or either end of the timeline.
    func edge(from t: Double, forward: Bool) -> Double {
        var edges = [0, duration] + cuts
        for c in clips { edges.append(c.start); edges.append(c.end) }
        let sorted = Set(edges.map { ($0 * 1000).rounded() / 1000 }).filter { $0 >= 0 && $0 <= duration }.sorted()
        if forward { return sorted.first { $0 > t + 0.01 } ?? duration }
        return sorted.last { $0 < t - 0.01 } ?? 0
    }

    // MARK: Idle and speed badges

    static let idleBadgeWidth = 64.0
    static let speedBadgeWidth = 40.0

    /// A badge centred on a clip-row span, or nil when the span is too narrow to show it.
    static func badgeRect(x0: Double, x1: Double, width: Double) -> CGRect? {
        guard x1 - x0 >= width + 8 else { return nil }
        return CGRect(x: (x0 + x1) / 2 - width / 2, y: TimelineMetrics.clipY + TimelineMetrics.filmH / 2 - 9, width: width, height: 18)
    }

    /// Speeds an idle stretch up (the `edit idle` default factor), one undo step.
    static func speedUpOps(_ item: IdleItem) -> [EditOp] {
        [.speed(SpeedOp(start: item.sourceStart, end: item.sourceEnd, factor: IdleParameters().factor, source: true))]
    }

    /// Puts a sped-up clip back to normal speed.
    static func normalSpeedOps(_ clip: ClipItem) -> [EditOp] {
        [.speed(SpeedOp(start: clip.sourceStart, end: clip.sourceEnd, factor: 1, source: true))]
    }

    // MARK: Filmstrip

    struct FilmTile: Equatable {
        /// View x range of the tile (the last one of a clip may be cut short).
        var x0: Double, x1: Double
        /// The source frame shown, quantized to 0.1 s so tiles reuse thumbnails while scrolling.
        var sourceMillis: Int
    }

    /// Thumbnail tiles of a clip, anchored at the clip's start so they do not swim while scrolling, limited to
    /// the visible x range. Each shows the source frame under its middle.
    static func filmTiles(clip c: ClipItem, viewport v: TimelineViewport, tileWidth w: Double,
                          visibleX: ClosedRange<Double>) -> [FilmTile] {
        let a = v.x(c.start), b = v.x(c.end)
        guard w > 1, b > a else { return [] }
        var tiles: [FilmTile] = []
        var k = max(0, Int(((visibleX.lowerBound - a) / w).rounded(.down)))
        while true {
            let x0 = a + Double(k) * w
            guard x0 < b, x0 <= visibleX.upperBound else { break }
            let x1 = min(x0 + w, b)
            let t = min(max(v.time(forX: (x0 + min(x0 + w, b)) / 2), c.start), c.end)
            let s = min(max(c.sourceStart + (t - c.start) * c.speed, c.sourceStart), c.sourceEnd)
            tiles.append(FilmTile(x0: x0, x1: x1, sourceMillis: Int((s * 10).rounded()) * 100))
            k += 1
        }
        return tiles
    }

    /// Timeline range of a clip, for delete-with-ripple.
    func range(ofClip id: String) -> ClosedRange<Double>? {
        clips.first { $0.id == id }.map { $0.start...$0.end }
    }

    /// The clip containing a timeline time.
    func clip(at t: Double) -> ClipItem? { clips.first { t >= $0.start && t < $0.end } ?? clips.last { t <= $0.end } }

    /// Ripple trim start of the clip under `t` to `t` (shortcut Q).
    func trimLeftOps(at t: Double) -> (ops: [EditOp], seekTo: Double)? {
        guard let clip = clip(at: t), t > clip.start + 0.01 else { return nil }
        let end = min(t, clip.end)
        return ([.deleteRange(DeleteRangeOp(start: clip.start, end: end, source: false, ripple: true))], clip.start)
    }

    /// Ripple trim end of the clip under `t` to `t` (shortcut W).
    func trimRightOps(at t: Double) -> (ops: [EditOp], seekTo: Double)? {
        guard let clip = clip(at: t), t < clip.end - 0.01 else { return nil }
        let start = max(t, clip.start)
        let newDuration = max(0, duration - (clip.end - start))
        return ([.deleteRange(DeleteRangeOp(start: start, end: clip.end, source: false, ripple: true))], min(start, newDuration))
    }

    /// Trims one clip's source edge by a pointer delta in timeline seconds. Kept in source space so deleted
    /// intervals between adjacent clips can be pulled back without re-playing a neighbour's footage.
    static func clipResizeOps(
        project p: Project,
        clipId: String,
        edge: ResizeEdge,
        deltaTimeline: Double
    ) -> [EditOp]? {
        guard deltaTimeline.isFinite,
              let idx = p.timeline.clips.firstIndex(where: { $0.id == clipId }) else { return nil }
        let clips = p.timeline.clips
        let clip = clips[idx]
        let minLength = TimelineMetrics.minClipTrimDuration
        let deltaSource = deltaTimeline * clip.speed
        let sourceDuration = p.sources.screen.duration
        switch edge {
        case .start:
            let prev = idx > 0 ? clips[idx - 1] : nil
            let lower = prev.map { $0.sourceEnd <= clip.sourceStart ? max(0, $0.sourceEnd) : 0 } ?? 0
            let upper = clip.sourceEnd - minLength
            guard upper >= lower - 1e-9 else { return nil }
            let newStart = min(max(clip.sourceStart + deltaSource, lower), max(lower, upper))
            return [.trim(TrimOp(clip: clipId, start: newStart))]
        case .end:
            let next = idx + 1 < clips.count ? clips[idx + 1] : nil
            let upper = next.map { $0.sourceStart >= clip.sourceEnd ? min(sourceDuration, $0.sourceStart) : sourceDuration }
                ?? sourceDuration
            let lower = clip.sourceStart + minLength
            guard upper >= lower - 1e-9 else { return nil }
            let newEnd = max(min(clip.sourceEnd + deltaSource, upper), lower)
            return [.trim(TrimOp(clip: clipId, end: newEnd))]
        }
    }
}

/// Selection on the timeline: a clip, or a dragged range, plus the selected zoom segment.
struct TimelineSelection: Equatable {
    var clipId: String?
    var range: ClosedRange<Double>?

    var isEmpty: Bool { clipId == nil && range == nil }

    /// The ripple-delete op for the selection (range wins over clip). Nil when nothing usable is selected.
    func deleteOps(scene: TimelineScene) -> [EditOp]? {
        if let r = range, r.upperBound - r.lowerBound > 0.001 {
            return [.deleteRange(DeleteRangeOp(start: r.lowerBound, end: r.upperBound, source: false, ripple: true))]
        }
        if let id = clipId, let r = scene.range(ofClip: id) {
            return [.deleteRange(DeleteRangeOp(start: r.lowerBound, end: r.upperBound, source: false, ripple: true))]
        }
        return nil
    }
}

/// Value to op builders shared by the sidebar, so each control is one small testable function.
enum EditorOps {
    static func zoomScale(_ id: String, _ v: Double) -> [EditOp] { [.zoomUpdate(ZoomUpdateOp(id: id, scale: v))] }
    static func zoomEase(_ id: String, _ e: Ease) -> [EditOp] { [.zoomUpdate(ZoomUpdateOp(id: id, ease: e))] }
    static func zoomOrigin(_ id: String, _ origin: ZoomOrigin) -> [EditOp] { [.zoomUpdate(ZoomUpdateOp(id: id, origin: origin))] }
    static func zoomCenter(_ id: String, _ center: [Double], manual: Bool = true) -> [EditOp] {
        [.zoomUpdate(ZoomUpdateOp(id: id, at: center, origin: manual ? .manual : nil))]
    }

    /// Sets a segment's length by moving its end (source seconds), within the next segment and the source.
    static func zoomDuration(_ p: Project, id: String, seconds: Double) -> [EditOp]? {
        guard let z = p.zoomSegments.first(where: { $0.id == id }) else { return nil }
        let nextStart = p.zoomSegments.filter { $0.id != id && $0.start >= z.end - 1e-9 }.map(\.start).min() ?? p.sources.screen.duration
        let end = min(z.start + max(seconds, TimelineMetrics.minZoomDuration), nextStart, p.sources.screen.duration)
        guard end - z.start >= TimelineMetrics.minZoomDuration - 1e-9 else { return nil }
        return [.zoomUpdate(ZoomUpdateOp(id: id, end: end, source: true))]
    }

    static func camera(mirror: Bool? = nil, roundness: Double? = nil, border: Bool? = nil, shrinkOnZoom: Bool? = nil) -> [EditOp] {
        [.cameraSet(CameraSetOp(mirror: mirror, roundness: roundness, border: border, shrinkOnZoom: shrinkOnZoom))]
    }

    static func cameraFocus(aspect: String, _ focus: [Double]) -> [EditOp] {
        [.cameraSet(CameraSetOp(aspect: aspect, focus: focus))]
    }

    /// Back to the default place and size of the window for one aspect.
    static func cameraReset(aspect: String) -> [EditOp] {
        [.cameraSet(CameraSetOp(aspect: aspect, reset: true))]
    }

    static func cursor(smoothing: Double? = nil, size: Double? = nil, effect: ClickEffect? = nil, visible: Bool? = nil,
                       hideWhenIdle: Bool? = nil) -> [EditOp] {
        [.cursorSet(CursorSetOp(smoothing: smoothing, size: size, clickEffect: effect, visible: visible, hideWhenIdle: hideWhenIdle))]
    }

    static func style(background: Background? = nil, padding: Double? = nil, radius: Double? = nil, shadow: ShadowPatch? = nil) -> [EditOp] {
        [.styleSet(StyleSetOp(background: background, padding: padding, cornerRadius: radius, shadow: shadow))]
    }

    static func tiltUpdate(
        _ id: String,
        rotateX: Double? = nil,
        rotateY: Double? = nil,
        rotateZ: Double? = nil,
        perspective: Double? = nil,
        scale: Double? = nil,
        offsetX: Double? = nil,
        offsetY: Double? = nil,
        ease: Ease? = nil
    ) -> [EditOp] {
        [.tiltUpdate(TiltUpdateOp(
            id: id, rotateX: rotateX, rotateY: rotateY, rotateZ: rotateZ,
            perspective: perspective, scale: scale, offsetX: offsetX, offsetY: offsetY, ease: ease
        ))]
    }

    static func maskUpdate(
        _ id: String,
        rect: [Double]? = nil,
        keyframes: [MaskKeyframe]? = nil,
        clearKeyframes: Bool? = nil,
        style: MaskStyle? = nil,
        intensity: Double? = nil
    ) -> [EditOp] {
        [.maskUpdate(MaskUpdateOp(id: id, rect: rect, keyframes: keyframes, clearKeyframes: clearKeyframes, style: style, intensity: intensity))]
    }

    /// The zoom center that follows the recorded cursor: the mean pointer position over the segment.
    static func followCursor(track: CursorTrack, start: Double, end: Double) -> [Double]? {
        let pts = track.events.filter { $0.t >= start && $0.t <= end && $0.hasPosition && ($0.type == .move || $0.type == .click) }
        guard !pts.isEmpty else { return nil }
        let x = pts.compactMap(\.nx).reduce(0, +) / Double(pts.count)
        let y = pts.compactMap(\.ny).reduce(0, +) / Double(pts.count)
        return [min(max(x, 0), 1), min(max(y, 0), 1)]
    }

    /// Last recorded pointer position at or before `sourceTime` (within optional `earliest`), normalized 0...1.
    static func cursorPosition(in track: CursorTrack, at sourceTime: Double, earliest: Double = -.infinity) -> [Double]? {
        let events = track.events
        guard !events.isEmpty else { return nil }
        var lo = 0, hi = events.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if events[mid].t <= sourceTime { lo = mid + 1 } else { hi = mid }
        }
        var i = lo - 1
        while i >= 0 {
            let e = events[i]
            if e.t < earliest { return nil }
            if e.hasPosition, e.type == .move || e.type == .click || e.type == .scroll, let nx = e.nx, let ny = e.ny {
                return [min(max(nx, 0), 1), min(max(ny, 0), 1)]
            }
            i -= 1
        }
        return nil
    }
}
