import Foundation
import LaochenCore

/// The state of the zoom at one moment.
public struct ZoomState: Equatable, Sendable {
    /// 0...1 how far the camera has travelled from the full view to the segment's framing.
    public var amount: Double
    /// The zoom scale the camera is heading for, or zooming out from (`1` when none). `Camera.solve` uses it for the
    /// settled framing, so `CameraPath` changes it smoothly.
    public var targetScale: Double
    /// Normalized card coordinates the camera looks at.
    public var center: Vec2
    public var segmentId: String?
    /// The current magnification of the card content, 1 when idle. Zoom `s` shows `1/s` of the card width.
    public var magnification: Double

    public init(amount: Double, targetScale: Double, center: Vec2, segmentId: String?, magnification: Double? = nil) {
        self.amount = amount
        self.targetScale = targetScale
        self.center = center
        self.segmentId = segmentId
        self.magnification = magnification ?? (1 + (targetScale - 1) * amount)
    }

    public static let none = ZoomState(amount: 0, targetScale: 1, center: Vec2(0.5, 0.5), segmentId: nil)

    /// The effective magnification of the card content, 1 when idle.
    public var effectiveScale: Double { magnification }
}

public struct ZoomParameters: Equatable, Sendable {
    /// Seconds (on the timeline) to ease in, and the same to ease out. Shortened to half of a short segment.
    public var rampDuration = 0.5
    public init(rampDuration: Double = 0.5) { self.rampDuration = rampDuration }
}

/// Zoom segments mapped from source time onto the timeline, so camera moves take the same wall time at any
/// clip speed. `state(atTimeline:)` is the plain schedule (ramps inside each segment); the camera the renderer
/// uses is `CameraPath`, which turns this schedule into one continuous move.
public struct ZoomTimeline: Sendable {
    public struct Entry: Sendable, Equatable {
        public var id: String
        public var start: Double   // timeline
        public var end: Double
        public var scale: Double
        public var center: Vec2
        public var ease: Ease
        public var origin: ZoomOrigin
    }

    public let entries: [Entry]
    public let parameters: ZoomParameters

    public init(segments: [ZoomSegment], timeMap: TimeMap, parameters: ZoomParameters = .init()) {
        self.parameters = parameters
        entries = segments.compactMap { z in
            let spans = timeMap.spans(forSource: z.start, z.end)
            guard let first = spans.first, let last = spans.last, last.timelineEnd - first.timelineStart > 1e-6,
                  z.center.count == 2 else { return nil }
            return Entry(id: z.id, start: first.timelineStart, end: last.timelineEnd, scale: z.scale,
                         center: Vec2(z.center[0], z.center[1]), ease: z.ease, origin: z.origin)
        }.sorted { $0.start < $1.start }
    }

    public func state(atTimeline t: Double) -> ZoomState {
        for e in entries where t >= e.start && t <= e.end {
            let ramp = max(min(parameters.rampDuration, (e.end - e.start) / 2), 1e-6)
            let rampIn = Easing.apply(e.ease, (t - e.start) / ramp)
            let rampOut = 1 - Easing.apply(e.ease, (t - (e.end - ramp)) / ramp)
            return ZoomState(amount: min(rampIn, rampOut), targetScale: e.scale, center: e.center, segmentId: e.id)
        }
        return .none
    }
}
