import Foundation

// Read-only views of the project, expressed in both time bases. Used by the CLI and later the UI.

public struct ClipListing: Codable, Equatable, Sendable {
    public var id: String
    public var sourceStart: Double
    public var sourceEnd: Double
    public var timelineStart: Double
    public var timelineEnd: Double
    public var speed: Double
}

public struct ZoomListing: Codable, Equatable, Sendable {
    public var id: String
    /// Source time.
    public var start: Double
    public var end: Double
    /// Timeline time of the part that is still visible, nil when fully cut out.
    public var timelineStart: Double?
    public var timelineEnd: Double?
    public var center: [Double]
    public var scale: Double
    public var origin: ZoomOrigin
    public var ease: Ease
}

public struct TiltListing: Codable, Equatable, Sendable {
    public var id: String
    /// Source time.
    public var start: Double
    public var end: Double
    /// Timeline time of the part that is still visible, nil when fully cut out.
    public var timelineStart: Double?
    public var timelineEnd: Double?
    public var rotateX: Double
    public var rotateY: Double
    public var rotateZ: Double
    public var perspective: Double
    public var scale: Double
    public var offsetX: Double
    public var offsetY: Double
    public var ease: Ease
}

public struct MaskListing: Codable, Equatable, Sendable {
    public var id: String
    /// Source time.
    public var start: Double
    public var end: Double
    /// Timeline time of the part that is still visible, nil when fully cut out.
    public var timelineStart: Double?
    public var timelineEnd: Double?
    public var rect: [Double]
    public var style: MaskStyle
    public var intensity: Double
    public var keyframes: [MaskKeyframe]?
}

public struct CameraListing: Codable, Equatable, Sendable {
    public var id: String
    /// Source time.
    public var start: Double
    public var end: Double
    /// Timeline time of the part that is still visible, nil when fully cut out.
    public var timelineStart: Double?
    public var timelineEnd: Double?
    public var mode: CameraMode
}

/// `camera list`: the source, the segments and the look.
public struct CameraListResult: Codable, Equatable, Sendable {
    public var source: CameraSource?
    public var segments: [CameraListing]
    public var layouts: [String: CameraLayout]
    public var mirror: Bool
    public var roundness: Double
}

public struct CutRange: Codable, Equatable, Sendable {
    public var sourceStart: Double
    public var sourceEnd: Double
}

public struct SegmentsListing: Codable, Equatable, Sendable {
    public var timelineDuration: Double
    public var sourceDuration: Double
    public var segments: [TimeMapSegment]
    /// Source ranges that are no longer on the timeline.
    public var cut: [CutRange]
}

public struct SourceToTimelineEntry: Codable, Equatable, Sendable {
    public var source: Double
    public var cut: Bool
    public var timeline: Double?
    public var speed: Double?
    public var clipId: String?
}

public struct TimelineToSourceEntry: Codable, Equatable, Sendable {
    public var timeline: Double
    public var source: Double
    public var speed: Double
    public var clipId: String
}

extension Project {
    public var clipListings: [ClipListing] {
        timeMap.segments.map {
            ClipListing(id: $0.clipId, sourceStart: $0.sourceStart, sourceEnd: $0.sourceEnd,
                        timelineStart: $0.timelineStart, timelineEnd: $0.timelineEnd, speed: $0.speed)
        }
    }

    public var zoomListings: [ZoomListing] {
        let map = timeMap
        return zoomSegments.sorted { $0.start < $1.start }.map { z in
            let spans = map.spans(forSource: z.start, z.end)
            return ZoomListing(id: z.id, start: z.start, end: z.end,
                               timelineStart: spans.first?.timelineStart, timelineEnd: spans.last?.timelineEnd,
                               center: z.center, scale: z.scale, origin: z.origin, ease: z.ease)
        }
    }

    public var tiltListings: [TiltListing] {
        let map = timeMap
        return tiltSegments.sorted { $0.start < $1.start }.map { t in
            let spans = map.spans(forSource: t.start, t.end)
            return TiltListing(id: t.id, start: t.start, end: t.end,
                               timelineStart: spans.first?.timelineStart, timelineEnd: spans.last?.timelineEnd,
                               rotateX: t.rotateX, rotateY: t.rotateY, rotateZ: t.rotateZ,
                               perspective: t.perspective, scale: t.scale, offsetX: t.offsetX, offsetY: t.offsetY, ease: t.ease)
        }
    }

    public var maskListings: [MaskListing] {
        let map = timeMap
        return masks.sorted { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }.map { m in
            let spans = map.spans(forSource: m.start, m.end)
            return MaskListing(id: m.id, start: m.start, end: m.end,
                               timelineStart: spans.first?.timelineStart, timelineEnd: spans.last?.timelineEnd,
                               rect: m.rect, style: m.style, intensity: m.intensity, keyframes: m.keyframes)
        }
    }

    public var cameraListings: [CameraListing] {
        let map = timeMap
        return camera.segments.sorted { $0.start < $1.start }.map { c in
            let spans = map.spans(forSource: c.start, c.end)
            return CameraListing(id: c.id, start: c.start, end: c.end, timelineStart: spans.first?.timelineStart,
                                 timelineEnd: spans.last?.timelineEnd, mode: c.mode)
        }
    }

    public var cameraList: CameraListResult {
        CameraListResult(source: sources.camera, segments: cameraListings, layouts: camera.layouts,
                         mirror: camera.mirror, roundness: camera.roundness)
    }

    public var segmentsListing: SegmentsListing {
        let map = timeMap
        return SegmentsListing(
            timelineDuration: map.duration, sourceDuration: sources.screen.duration, segments: map.segments,
            cut: map.cutRanges(sourceDuration: sources.screen.duration).map { CutRange(sourceStart: $0.lowerBound, sourceEnd: $0.upperBound) }
        )
    }

    public func timelineTimes(forSource times: [Double]) throws -> [SourceToTimelineEntry] {
        let map = timeMap
        return try times.map { s in
            guard s.isFinite, s >= 0, s <= sources.screen.duration + Limits.timeTolerance else {
                throw LaochenError(.outOfRange, "Source time \(fmt(s)) is outside the source (0...\(fmt(sources.screen.duration))).")
            }
            switch map.timeline(forSource: s) {
            case .cut: return SourceToTimelineEntry(source: s, cut: true, timeline: nil, speed: nil, clipId: nil)
            case .at(let t, let speed, let id): return SourceToTimelineEntry(source: s, cut: false, timeline: t, speed: speed, clipId: id)
            }
        }
    }

    public func sourceTimes(forTimeline times: [Double]) throws -> [TimelineToSourceEntry] {
        let map = timeMap
        return try times.map { t in
            guard t.isFinite, t >= 0, let loc = map.source(forTimeline: t) else {
                throw LaochenError(.outOfRange, "Timeline time \(fmt(t)) is outside the timeline (0...\(fmt(map.duration))).")
            }
            return TimelineToSourceEntry(timeline: t, source: loc.source, speed: loc.speed, clipId: loc.clipId)
        }
    }
}

// MARK: - Replaceable tracks listing

public struct TrackOverrideListing: Codable, Equatable, Sendable {
    public var id: String
    public var track: TrackKind
    public var assetId: String
    public var displayName: String
    public var file: String
    public var hasCursor: Bool
    public var start: Double
    public var end: Double
    public var timelineStart: Double?
    public var timelineEnd: Double?
    public var sourceStart: Double
    public var sourceEnd: Double
    public var fit: FitMode
    public var effectiveSpeed: Double
}

public struct TrackSlotInfo: Codable, Equatable, Sendable {
    public var track: TrackKind
    public var originalFile: String?
    public var hasOriginal: Bool
    public var overrides: [TrackOverrideListing]
}

public struct TrackListResult: Codable, Equatable, Sendable {
    public var tracks: [TrackSlotInfo]
    public var mediaAssets: [MediaAsset]
}

extension Project {
    public func trackOverrideListings(for kind: TrackKind) -> [TrackOverrideListing] {
        let map = timeMap
        return trackOverrides[kind].sorted { $0.start < $1.start }.map { ov in
            let asset = mediaAsset(id: ov.assetId)
            let spans = map.spans(forSource: ov.start, ov.end)
            return TrackOverrideListing(
                id: ov.id,
                track: ov.track,
                assetId: ov.assetId,
                displayName: asset?.displayName ?? ov.assetId,
                file: asset?.file ?? "",
                hasCursor: asset?.cursorFile != nil,
                start: ov.start,
                end: ov.end,
                timelineStart: spans.first?.timelineStart,
                timelineEnd: spans.last?.timelineEnd,
                sourceStart: ov.sourceStart,
                sourceEnd: ov.sourceEnd,
                fit: ov.fit,
                effectiveSpeed: ov.effectiveSpeed
            )
        }
    }

    public func trackList(filter: TrackKind? = nil) -> TrackListResult {
        let kinds: [TrackKind] = filter.map { [$0] } ?? TrackKind.allCases
        let slots = kinds.map { kind -> TrackSlotInfo in
            let original: String? = switch kind {
            case .screen: sources.screen.file
            case .camera: sources.camera?.file
            case .mic: sources.mic?.file
            case .system: sources.system?.file
            }
            return TrackSlotInfo(
                track: kind,
                originalFile: original,
                hasOriginal: original != nil,
                overrides: trackOverrideListings(for: kind)
            )
        }
        return TrackListResult(tracks: slots, mediaAssets: mediaAssets)
    }
}
