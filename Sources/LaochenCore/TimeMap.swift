import Foundation

/// One clip placed on the timeline: a source range, the timeline range it occupies and its speed.
public struct TimeMapSegment: Codable, Equatable, Sendable {
    public var clipId: String
    public var sourceStart: Double
    public var sourceEnd: Double
    public var timelineStart: Double
    public var timelineEnd: Double
    public var speed: Double
}

/// A piece of a requested range that falls inside one segment.
public struct TimeMapSpan: Equatable, Sendable {
    public var clipId: String
    public var sourceStart: Double
    public var sourceEnd: Double
    public var timelineStart: Double
    public var timelineEnd: Double
    public var speed: Double
}

public enum TimelineLocation: Equatable, Sendable {
    case at(time: Double, speed: Double, clipId: String)
    /// The source moment was removed from the timeline.
    case cut
}

public struct SourceLocation: Equatable, Sendable {
    public var source: Double
    public var speed: Double
    public var clipId: String
}

/// Which side of a boundary a timeline time belongs to when it sits exactly on a clip edge.
public enum BoundaryEdge: Sendable {
    /// Times on a boundary belong to the clip that starts there (use for range starts).
    case start
    /// Times on a boundary belong to the clip that ends there (use for range ends).
    case end
}

/// Source <-> timeline mapping computed from the clip list. The renderer and the CLI share it.
public struct TimeMap: Sendable {
    static let epsilon = 1e-9

    public let segments: [TimeMapSegment]

    public init(clips: [Clip]) {
        var out: [TimeMapSegment] = []
        var cursor = 0.0
        for clip in clips {
            let length = clip.timelineDuration
            out.append(TimeMapSegment(
                clipId: clip.id,
                sourceStart: clip.sourceStart,
                sourceEnd: clip.sourceEnd,
                timelineStart: cursor,
                timelineEnd: cursor + length,
                speed: clip.speed
            ))
            cursor += length
        }
        segments = out
    }

    public var duration: Double { segments.last?.timelineEnd ?? 0 }

    /// Source time to timeline time, or `.cut` when that moment is not on the timeline.
    public func timeline(forSource s: Double) -> TimelineLocation {
        for seg in segments where s >= seg.sourceStart - Self.epsilon && s < seg.sourceEnd - Self.epsilon {
            return .at(time: seg.timelineStart + (s - seg.sourceStart) / seg.speed, speed: seg.speed, clipId: seg.clipId)
        }
        // The very end of a clip is still a valid position.
        for seg in segments where abs(s - seg.sourceEnd) <= Self.epsilon {
            return .at(time: seg.timelineEnd, speed: seg.speed, clipId: seg.clipId)
        }
        return .cut
    }

    /// Timeline time to source time and speed, or nil when outside `0...duration`.
    public func source(forTimeline t: Double, edge: BoundaryEdge = .start) -> SourceLocation? {
        for seg in segments {
            let inside: Bool
            switch edge {
            case .start: inside = t >= seg.timelineStart - Self.epsilon && t < seg.timelineEnd - Self.epsilon
            case .end: inside = t > seg.timelineStart + Self.epsilon && t <= seg.timelineEnd + Self.epsilon
            }
            if inside {
                let s = seg.sourceStart + (t - seg.timelineStart) * seg.speed
                return SourceLocation(source: min(max(s, seg.sourceStart), seg.sourceEnd), speed: seg.speed, clipId: seg.clipId)
            }
        }
        switch edge {
        case .start:
            if let last = segments.last, abs(t - last.timelineEnd) <= Self.epsilon {
                return SourceLocation(source: last.sourceEnd, speed: last.speed, clipId: last.clipId)
            }
        case .end:
            if let first = segments.first, abs(t - first.timelineStart) <= Self.epsilon {
                return SourceLocation(source: first.sourceStart, speed: first.speed, clipId: first.clipId)
            }
        }
        return nil
    }

    /// The parts of a timeline range `[a, b]` inside each segment, expressed in both time bases.
    public func spans(forTimeline a: Double, _ b: Double) -> [TimeMapSpan] {
        segments.compactMap { seg in
            let lo = max(a, seg.timelineStart), hi = min(b, seg.timelineEnd)
            guard hi - lo > Self.epsilon else { return nil }
            return TimeMapSpan(
                clipId: seg.clipId,
                sourceStart: seg.sourceStart + (lo - seg.timelineStart) * seg.speed,
                sourceEnd: seg.sourceStart + (hi - seg.timelineStart) * seg.speed,
                timelineStart: lo, timelineEnd: hi, speed: seg.speed
            )
        }
    }

    /// The parts of a source range `[a, b]` that are still on the timeline, per segment.
    public func spans(forSource a: Double, _ b: Double) -> [TimeMapSpan] {
        segments.compactMap { seg in
            let lo = max(a, seg.sourceStart), hi = min(b, seg.sourceEnd)
            guard hi - lo > Self.epsilon else { return nil }
            return TimeMapSpan(
                clipId: seg.clipId,
                sourceStart: lo, sourceEnd: hi,
                timelineStart: seg.timelineStart + (lo - seg.sourceStart) / seg.speed,
                timelineEnd: seg.timelineStart + (hi - seg.sourceStart) / seg.speed,
                speed: seg.speed
            )
        }
    }

    /// Source ranges within `0...sourceDuration` that no clip covers.
    public func cutRanges(sourceDuration: Double) -> [ClosedRange<Double>] {
        let covered = segments.map { ($0.sourceStart, $0.sourceEnd) }.sorted { $0.0 < $1.0 }
        var result: [ClosedRange<Double>] = []
        var cursor = 0.0
        for (s, e) in covered {
            if s - cursor > 1e-6 { result.append(cursor...s) }
            cursor = max(cursor, e)
        }
        if sourceDuration - cursor > 1e-6 { result.append(cursor...sourceDuration) }
        return result
    }
}

extension Project {
    public var timeMap: TimeMap { TimeMap(clips: timeline.clips) }
    public var timelineDuration: Double { timeMap.duration }
}
