import Foundation

// MARK: - Parameters

public enum IdleMode: String, Codable, Sendable {
    case speedUp = "speed-up"
    case cut
}

/// Tunables of idle detection. Idle means no recorded input (mouse, click, scroll, key), per PRD IDLE-3.
public struct IdleParameters: Equatable, Codable, Sendable {
    public var mode: IdleMode = .speedUp
    /// A stretch counts as idle when no input happens for longer than this many seconds.
    public var minDuration: Double = 2.0
    /// Speed used in `speed-up` mode.
    public var factor: Double = 8
    /// Seconds around the last and next input that stay at normal speed, so the edit does not clip the action.
    public var padding: Double = 0.25
    /// Pieces shorter than this (seconds) are left alone.
    public var minRange: Double = 0.1

    public init(mode: IdleMode = .speedUp, minDuration: Double = 2.0, factor: Double = 8, padding: Double = 0.25) {
        self.mode = mode
        self.minDuration = minDuration
        self.factor = factor
        self.padding = padding
    }

    public func validate() throws {
        guard minDuration.isFinite, minDuration > 0, minDuration <= 3600 else {
            throw LaochenError(.invalidValue, "min-duration must be a positive number of seconds.")
        }
        guard factor.isFinite, factor >= Limits.minSpeed, factor <= Limits.maxSpeed else {
            throw LaochenError(.invalidValue, "factor \(fmt(factor)) must be between \(Limits.minSpeed) and \(Limits.maxSpeed).")
        }
        guard padding.isFinite, padding >= 0, padding <= 10 else {
            throw LaochenError(.invalidValue, "padding must be between 0 and 10 seconds.")
        }
    }
}

/// One idle stretch, in source time and (when still on the timeline) timeline time.
public struct IdleRange: Codable, Equatable, Sendable {
    public var sourceStart: Double
    public var sourceEnd: Double
    public var timelineStart: Double?
    public var timelineEnd: Double?
    /// Timeline seconds this range takes now.
    public var duration: Double
    /// Timeline seconds it will take after the edit (0 when cut).
    public var resultingDuration: Double
}

public struct IdlePlan: Equatable, Sendable {
    public var ranges: [IdleRange]
    public var ops: [EditOp]
    public var mode: IdleMode
    public var savedSeconds: Double
}

// MARK: - Detection

public enum IdleDetector {
    /// Source-time ranges with no input for longer than `minDuration`. The recording start and end count as
    /// boundaries without padding; every boundary that is real input is padded.
    public static func ranges(track: CursorTrack, duration: Double, params: IdleParameters) -> [ClosedRange<Double>] {
        guard duration > 0 else { return [] }
        var activity = track.activityTimes.filter { $0 > 0 && $0 < duration }
        activity.sort()
        var out: [ClosedRange<Double>] = []
        var previous: Double = 0
        var previousIsInput = false
        func close(at next: Double, nextIsInput: Bool) {
            if next - previous > params.minDuration {
                let lo = previous + (previousIsInput ? params.padding : 0)
                let hi = next - (nextIsInput ? params.padding : 0)
                if hi - lo >= params.minRange { out.append(lo...hi) }
            }
        }
        for t in activity {
            close(at: t, nextIsInput: true)
            previous = t
            previousIsInput = true
        }
        close(at: duration, nextIsInput: false)
        return out
    }
}

extension Project {
    /// Plans idle compression as ordinary edit ops: `edit.speed` or `edit.delete-range`, all in source time,
    /// so the batch is one undo step. `sourceRange` limits the search. Footage already cut out is ignored, and
    /// in speed-up mode clips already at least as fast as `factor` are left alone.
    public func idlePlan(track: CursorTrack, params: IdleParameters = .init(),
                         sourceRange: ClosedRange<Double>? = nil) throws -> IdlePlan {
        try params.validate()
        let detected = IdleDetector.ranges(track: track, duration: sources.screen.duration, params: params)
        let map = timeMap
        var ranges: [IdleRange] = []
        var ops: [EditOp] = []
        var saved = 0.0
        for r in detected {
            var lo = r.lowerBound, hi = r.upperBound
            if let limit = sourceRange {
                lo = max(lo, limit.lowerBound)
                hi = min(hi, limit.upperBound)
            }
            guard hi - lo >= params.minRange else { continue }
            for span in map.spans(forSource: lo, hi) where span.sourceEnd - span.sourceStart >= params.minRange {
                if params.mode == .speedUp, span.speed >= params.factor { continue }
                let before = span.timelineEnd - span.timelineStart
                let after = params.mode == .cut ? 0 : (span.sourceEnd - span.sourceStart) / params.factor
                saved += before - after
                ranges.append(IdleRange(sourceStart: span.sourceStart, sourceEnd: span.sourceEnd,
                                        timelineStart: span.timelineStart, timelineEnd: span.timelineEnd,
                                        duration: before, resultingDuration: after))
                switch params.mode {
                case .speedUp:
                    ops.append(.speed(SpeedOp(start: span.sourceStart, end: span.sourceEnd, factor: params.factor, source: true)))
                case .cut:
                    ops.append(.deleteRange(DeleteRangeOp(start: span.sourceStart, end: span.sourceEnd, source: true)))
                }
            }
        }
        return IdlePlan(ranges: ranges, ops: ops, mode: params.mode, savedSeconds: saved)
    }
}
