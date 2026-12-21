import Foundation

/// Limits shared by validation and the edit operations.
public enum Limits {
    public static let minSpeed = 0.05
    public static let maxSpeed = 100.0
    public static let minZoomScale = 1.0
    public static let maxZoomScale = 8.0
    public static let maxRotation = 60.0
    public static let minTiltScale = 0.4
    public static let maxTiltScale = 4.0
    public static let maxTiltOffset = 1.0
    public static let minCursorSize = 0.25
    public static let maxCursorSize = 4.0
    public static let maxPadding = 0.4
    public static let maxCornerRadius = 200.0
    public static let minGain = -60.0
    public static let maxGain = 12.0
    /// Pieces shorter than this (seconds) are dropped when a clip is cut.
    public static let minClipLength = 1e-4
    /// Tolerance for source-duration bounds.
    public static let timeTolerance = 1e-3
}

extension Project {
    /// Checks every invariant of the project and throws the first violation with a clear code.
    public func validate() throws {
        guard schemaVersion >= 1, schemaVersion <= Project.currentSchemaVersion else {
            throw LaochenError(.unsupportedSchema, "Unsupported schemaVersion \(schemaVersion).",
                               hint: "This build understands schemaVersion \(Project.currentSchemaVersion).")
        }
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw LaochenError(.invalidProject, "Project name is empty.")
        }
        let duration = sources.screen.duration
        guard duration.isFinite, duration > 0 else {
            throw LaochenError(.invalidProject, "Screen source duration must be positive.")
        }
        try validateClips(sourceDuration: duration)
        try validateZooms(sourceDuration: duration)
        try validateTilts(sourceDuration: duration)
        try validateMasks(sourceDuration: duration)
        try validateCamera(sourceDuration: duration)
        try validateTrackOverrides(sourceDuration: duration)
        try validateCursorAndStyle()
        try validateAudio()
        try validateOutput()
    }

    private func validateOutput() throws {
        guard ExportSettings.aspects[export.aspect] != nil else {
            throw LaochenError(.invalidValue, "Unknown aspect \"\(export.aspect)\".", hint: "Use source, 16:9, 4:3, 1:1, 3:4 or 9:16.")
        }
        guard !export.exportAspects.isEmpty else {
            throw LaochenError(.invalidValue, "exportAspects must list at least one aspect.", hint: "Use source, 16:9, 4:3, 1:1, 3:4 or 9:16.")
        }
        for a in export.exportAspects where ExportSettings.aspects[a] == nil {
            throw LaochenError(.invalidValue, "Unknown aspect \"\(a)\" in exportAspects.", hint: "Use source, 16:9, 4:3, 1:1, 3:4 or 9:16.")
        }
        guard Set(export.exportAspects).count == export.exportAspects.count else {
            throw LaochenError(.invalidValue, "exportAspects lists an aspect twice.", hint: "List each aspect once, such as 4:3,3:4.")
        }
        guard ExportSettings.codecs.contains(export.codec) else {
            throw LaochenError(.invalidValue, "Unknown codec \"\(export.codec)\".", hint: "Use hevc or h264.")
        }
        guard export.fps.isFinite, export.fps >= 1, export.fps <= 120, export.fps == export.fps.rounded() else {
            throw LaochenError(.invalidValue, "fps must be a whole number between 1 and 120.", hint: "Use 30 or 60.")
        }
    }

    private func validateClips(sourceDuration: Double) throws {
        guard !timeline.clips.isEmpty else {
            throw LaochenError(.emptyTimeline, "The timeline would have no clips.",
                               hint: "Undo, or restore a checkpoint, to get the footage back.")
        }
        var seen = Set<String>()
        for clip in timeline.clips {
            guard seen.insert(clip.id).inserted else {
                throw LaochenError(.duplicateId, "Duplicate clip id \(clip.id).")
            }
            guard clip.sourceStart.isFinite, clip.sourceEnd.isFinite, clip.sourceStart >= -Limits.timeTolerance,
                  clip.sourceEnd <= sourceDuration + Limits.timeTolerance else {
                throw LaochenError(.outOfRange,
                                   "Clip \(clip.id) range \(fmt(clip.sourceStart))...\(fmt(clip.sourceEnd)) is outside the source (0...\(fmt(sourceDuration))).")
            }
            guard clip.sourceEnd - clip.sourceStart > Limits.minClipLength else {
                throw LaochenError(.invalidRange, "Clip \(clip.id) has no length.")
            }
            guard clip.speed.isFinite, clip.speed >= Limits.minSpeed, clip.speed <= Limits.maxSpeed else {
                throw LaochenError(.invalidValue, "Clip \(clip.id) speed \(fmt(clip.speed)) is outside \(Limits.minSpeed)...\(Limits.maxSpeed).")
            }
        }
    }

    private func validateZooms(sourceDuration: Double) throws {
        var seen = Set<String>()
        for z in zoomSegments {
            guard seen.insert(z.id).inserted else { throw LaochenError(.duplicateId, "Duplicate zoom id \(z.id).") }
            guard z.start.isFinite, z.end.isFinite, z.start >= -Limits.timeTolerance,
                  z.end <= sourceDuration + Limits.timeTolerance else {
                throw LaochenError(.outOfRange, "Zoom \(z.id) is outside the source (0...\(fmt(sourceDuration))).")
            }
            guard z.end > z.start else {
                throw LaochenError(.invalidRange, "Zoom \(z.id) must end after it starts.")
            }
            guard z.center.count == 2, z.center.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }) else {
                throw LaochenError(.invalidValue, "Zoom \(z.id) center must be [x, y] with both between 0 and 1.",
                                   hint: "Use normalized coordinates, for example --at 0.5,0.5.")
            }
            guard z.scale.isFinite, z.scale >= Limits.minZoomScale, z.scale <= Limits.maxZoomScale else {
                throw LaochenError(.invalidValue, "Zoom \(z.id) scale \(fmt(z.scale)) must be between \(Limits.minZoomScale) and \(Limits.maxZoomScale).")
            }
        }
        let sorted = zoomSegments.sorted { $0.start < $1.start }
        for (a, b) in zip(sorted, sorted.dropFirst()) where b.start < a.end - 1e-9 {
            throw LaochenError(.zoomOverlap, "Zoom \(a.id) and \(b.id) overlap in source time.",
                               hint: "Shorten one of them or remove it first.")
        }
    }

    private func validateTilts(sourceDuration: Double) throws {
        var seen = Set<String>()
        for t in tiltSegments {
            guard seen.insert(t.id).inserted else { throw LaochenError(.duplicateId, "Duplicate tilt id \(t.id).") }
            guard t.start.isFinite, t.end.isFinite, t.start >= -Limits.timeTolerance,
                  t.end <= sourceDuration + Limits.timeTolerance else {
                throw LaochenError(.outOfRange, "Tilt \(t.id) is outside the source (0...\(fmt(sourceDuration))).")
            }
            guard t.end > t.start else {
                throw LaochenError(.invalidRange, "Tilt \(t.id) must end after it starts.")
            }
            for (label, v) in [("rotateX", t.rotateX), ("rotateY", t.rotateY), ("rotateZ", t.rotateZ)] {
                guard v.isFinite, abs(v) <= Limits.maxRotation else {
                    throw LaochenError(.invalidValue, "Tilt \(t.id) \(label) must be within +/-\(Limits.maxRotation) degrees.")
                }
            }
            guard t.perspective.isFinite, t.perspective >= 0, t.perspective <= 1 else {
                throw LaochenError(.invalidValue, "Tilt \(t.id) perspective must be between 0 and 1.")
            }
            guard t.scale.isFinite, t.scale >= Limits.minTiltScale, t.scale <= Limits.maxTiltScale else {
                throw LaochenError(.invalidValue, "Tilt \(t.id) scale \(fmt(t.scale)) must be between \(Limits.minTiltScale) and \(Limits.maxTiltScale).")
            }
            for (label, v) in [("offsetX", t.offsetX), ("offsetY", t.offsetY)] {
                guard v.isFinite, abs(v) <= Limits.maxTiltOffset else {
                    throw LaochenError(.invalidValue, "Tilt \(t.id) \(label) must be within +/-\(Limits.maxTiltOffset).")
                }
            }
        }
        let sorted = tiltSegments.sorted { $0.start < $1.start }
        for (a, b) in zip(sorted, sorted.dropFirst()) where b.start < a.end - 1e-9 {
            throw LaochenError(.tiltOverlap, "Tilt \(a.id) and \(b.id) overlap in source time.",
                               hint: "Shorten one of them or remove it first.")
        }
    }

    private func validateMaskRect(_ rect: [Double], label: String) throws {
        guard rect.count == 4, rect.allSatisfy({ $0.isFinite }) else {
            throw LaochenError(.invalidValue, "\(label) must be [x, y, w, h] with 4 finite numbers.",
                               hint: "Use normalized coordinates, for example --rect 0.1,0.2,0.3,0.1.")
        }
        let x = rect[0], y = rect[1], w = rect[2], h = rect[3]
        guard x >= -1e-6, y >= -1e-6, w > 0, h > 0, x + w <= 1 + 1e-6, y + h <= 1 + 1e-6 else {
            throw LaochenError(.invalidValue, "\(label) [\(fmt(x)), \(fmt(y)), \(fmt(w)), \(fmt(h))] must stay inside 0...1 with positive width and height.",
                               hint: "Use normalized coordinates where 0 <= x, y, w > 0, h > 0, x+w <= 1, y+h <= 1.")
        }
    }

    private func validateMasks(sourceDuration: Double) throws {
        var seen = Set<String>()
        for m in masks {
            guard seen.insert(m.id).inserted else { throw LaochenError(.duplicateId, "Duplicate mask id \(m.id).") }
            guard m.start.isFinite, m.end.isFinite, m.start >= -Limits.timeTolerance,
                  m.end <= sourceDuration + Limits.timeTolerance else {
                throw LaochenError(.outOfRange, "Mask \(m.id) is outside the source (0...\(fmt(sourceDuration))).")
            }
            guard m.end > m.start else {
                throw LaochenError(.invalidRange, "Mask \(m.id) must end after it starts.")
            }
            try validateMaskRect(m.rect, label: "Mask \(m.id) rect")
            if let kfs = m.keyframes {
                var prevTime: Double?
                for (idx, kf) in kfs.enumerated() {
                    guard kf.time.isFinite, kf.time >= m.start - Limits.timeTolerance, kf.time <= m.end + Limits.timeTolerance else {
                        throw LaochenError(.outOfRange, "Mask \(m.id) keyframe[\(idx)] time \(fmt(kf.time)) must be within \(fmt(m.start))...\(fmt(m.end)).")
                    }
                    if let prev = prevTime, kf.time < prev - 1e-9 {
                        throw LaochenError(.invalidValue, "Mask \(m.id) keyframes must be sorted by time (\(fmt(prev)) > \(fmt(kf.time))).")
                    }
                    try validateMaskRect(kf.rect, label: "Mask \(m.id) keyframe[\(idx)] rect")
                    prevTime = kf.time
                }
            }
            guard m.intensity.isFinite, MaskSegment.intensityRange.contains(m.intensity) else {
                throw LaochenError(.invalidValue, "Mask \(m.id) intensity \(fmt(m.intensity)) must be between \(fmt(MaskSegment.intensityRange.lowerBound)) and \(fmt(MaskSegment.intensityRange.upperBound)).")
            }
        }
    }

    private func validateCamera(sourceDuration: Double) throws {
        let cam = camera
        guard hasCamera || (cam.segments.isEmpty && cam.layouts.isEmpty) else {
            throw LaochenError(.invalidProject, "The project has camera segments or layouts but no camera source.")
        }
        var seen = Set<String>()
        for s in cam.segments {
            guard seen.insert(s.id).inserted else { throw LaochenError(.duplicateId, "Duplicate camera id \(s.id).") }
            guard s.start.isFinite, s.end.isFinite, s.start >= -Limits.timeTolerance, s.end <= sourceDuration + Limits.timeTolerance else {
                throw LaochenError(.outOfRange, "Camera segment \(s.id) is outside the source (0...\(fmt(sourceDuration))).")
            }
            guard s.end > s.start else { throw LaochenError(.invalidRange, "Camera segment \(s.id) must end after it starts.") }
            guard s.end - s.start >= CameraSettings.minSegmentLength - 1e-6 else {
                throw LaochenError(.invalidRange, "Camera segment \(s.id) is shorter than \(CameraSettings.minSegmentLength) s.",
                                   hint: "Make it at least \(CameraSettings.minSegmentLength) seconds long.")
            }
        }
        let sorted = cam.segments.sorted { $0.start < $1.start }
        for (a, b) in zip(sorted, sorted.dropFirst()) where b.start < a.end - 1e-9 {
            throw LaochenError(.cameraOverlap, "Camera segments \(a.id) and \(b.id) overlap in source time.",
                               hint: "Shorten one of them or remove it first.")
        }
        for (key, layout) in cam.layouts {
            guard ExportSettings.aspects[key] != nil else {
                throw LaochenError(.invalidValue, "Camera layout for unknown aspect \"\(key)\".", hint: "Use source, 16:9, 4:3, 1:1, 3:4 or 9:16.")
            }
            for (label, point) in [("center", layout.center), ("focus", layout.focus)] {
                guard let point else { continue }
                guard point.count == 2, point.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }) else {
                    throw LaochenError(.invalidValue, "Camera \(label) must be [x, y] with both between 0 and 1.",
                                       hint: "Use normalized coordinates, for example --\(label == "center" ? "at" : "focus") 0.5,0.5.")
                }
            }
            if let size = layout.size {
                guard size.isFinite, CameraSettings.sizeRange.contains(size) else {
                    throw LaochenError(.invalidValue, "Camera size must be between \(CameraSettings.sizeRange.lowerBound) and \(CameraSettings.sizeRange.upperBound) (fraction of the canvas short side).")
                }
            }
        }
        guard cam.roundness.isFinite, (0...0.5).contains(cam.roundness) else {
            throw LaochenError(.invalidValue, "Camera roundness must be between 0 and 0.5 (0.5 is a circle).")
        }
    }

    private func validateTrackOverrides(sourceDuration: Double) throws {
        var assetIds = Set<String>()
        for asset in mediaAssets {
            guard assetIds.insert(asset.id).inserted else {
                throw LaochenError(.duplicateId, "Duplicate media asset id \(asset.id).")
            }
            guard !asset.file.isEmpty else {
                throw LaochenError(.invalidProject, "Media asset \(asset.id) has an empty file path.")
            }
            guard asset.duration.isFinite, asset.duration > 0 else {
                throw LaochenError(.invalidProject, "Media asset \(asset.id) duration must be positive.")
            }
        }
        var overrideIds = Set<String>()
        for kind in TrackKind.allCases {
            let list = trackOverrides[kind]
            for ov in list {
                guard overrideIds.insert(ov.id).inserted else {
                    throw LaochenError(.duplicateId, "Duplicate track override id \(ov.id).")
                }
                guard ov.track == kind else {
                    throw LaochenError(.invalidProject, "Track override \(ov.id) is stored under \(kind.rawValue) but has track \(ov.track.rawValue).")
                }
                guard let asset = mediaAsset(id: ov.assetId) else {
                    throw LaochenError(.assetNotFound, "Track override \(ov.id) references missing media asset \(ov.assetId).")
                }
                guard ov.start.isFinite, ov.end.isFinite, ov.start >= -Limits.timeTolerance,
                      ov.end <= sourceDuration + Limits.timeTolerance else {
                    throw LaochenError(.outOfRange, "Track override \(ov.id) is outside the source (0...\(fmt(sourceDuration))).")
                }
                guard ov.end - ov.start > Limits.minClipLength else {
                    throw LaochenError(.invalidRange, "Track override \(ov.id) must end after it starts.")
                }
                guard ov.sourceStart.isFinite, ov.sourceEnd.isFinite, ov.sourceStart >= -Limits.timeTolerance,
                      ov.sourceEnd <= asset.duration + Limits.timeTolerance else {
                    throw LaochenError(.outOfRange, "Track override \(ov.id) asset subrange is outside \(asset.displayName) (0...\(fmt(asset.duration))).")
                }
                guard ov.sourceEnd - ov.sourceStart > Limits.minClipLength else {
                    throw LaochenError(.invalidRange, "Track override \(ov.id) asset subrange must have positive length.")
                }
            }
            let sorted = list.sorted { $0.start < $1.start }
            for (a, b) in zip(sorted, sorted.dropFirst()) where b.start < a.end - 1e-9 {
                throw LaochenError(.overrideOverlap, "Track overrides \(a.id) and \(b.id) overlap on \(kind.rawValue).")
            }
        }
    }

    private func validateCursorAndStyle() throws {
        guard cursor.smoothing.isFinite, (0...1).contains(cursor.smoothing) else {
            throw LaochenError(.invalidValue, "Cursor smoothing must be between 0 and 1.")
        }
        guard cursor.size.isFinite, cursor.size >= Limits.minCursorSize, cursor.size <= Limits.maxCursorSize else {
            throw LaochenError(.invalidValue, "Cursor size must be between \(Limits.minCursorSize) and \(Limits.maxCursorSize).")
        }
        guard style.padding.isFinite, style.padding >= 0, style.padding <= Limits.maxPadding else {
            throw LaochenError(.invalidValue, "Padding must be between 0 and \(Limits.maxPadding) (fraction of the frame).")
        }
        guard style.cornerRadius.isFinite, style.cornerRadius >= 0, style.cornerRadius <= Limits.maxCornerRadius else {
            throw LaochenError(.invalidValue, "Corner radius must be between 0 and \(Limits.maxCornerRadius).")
        }
        for (key, v) in style.paddings {
            guard ExportSettings.aspects[key] != nil else {
                throw LaochenError(.invalidValue, "Padding for unknown aspect \"\(key)\".", hint: "Use source, 16:9, 4:3, 1:1, 3:4 or 9:16.")
            }
            guard v.isFinite, v >= 0, v <= Limits.maxPadding else {
                throw LaochenError(.invalidValue, "Padding for \(key) must be between 0 and \(Limits.maxPadding) (fraction of the frame).")
            }
        }
        let s = style.shadow
        guard s.radius.isFinite, s.radius >= 0, s.radius <= 500, s.opacity.isFinite, (0...1).contains(s.opacity),
              s.offsetY.isFinite, abs(s.offsetY) <= 500 else {
            throw LaochenError(.invalidValue, "Shadow needs radius 0...500, opacity 0...1 and offsetY within +/-500.")
        }
        try validateBackground(style.background)
    }

    private func validateAudio() throws {
        for (name, t) in [("mic", audio.mic), ("system", audio.system)] {
            guard t.gain.isFinite, t.gain >= Limits.minGain, t.gain <= Limits.maxGain else {
                throw LaochenError(.invalidValue, "\(name) gain must be between \(Int(Limits.minGain)) and \(Int(Limits.maxGain)) dB.")
            }
        }
    }

    private func validateBackground(_ bg: Background) throws {
        func isHex(_ s: String) -> Bool {
            let digits = s.dropFirst()
            return s.hasPrefix("#") && (digits.count == 6 || digits.count == 8) && digits.allSatisfy(\.isHexDigit)
        }
        switch bg.type {
        case .solid:
            guard let c = bg.colors, c.count == 1, isHex(c[0]) else {
                throw LaochenError(.invalidValue, "A solid background needs exactly one #rrggbb color.")
            }
        case .gradient:
            guard let c = bg.colors, c.count >= 2, c.count <= 8, c.allSatisfy(isHex) else {
                throw LaochenError(.invalidValue, "A gradient background needs 2 to 8 #rrggbb colors.")
            }
        case .image:
            guard let p = bg.path, !p.isEmpty else {
                throw LaochenError(.invalidValue, "An image background needs a path.")
            }
        }
    }
}

func fmt(_ v: Double) -> String {
    let s = String(format: "%.3f", v)
    var out = s
    while out.hasSuffix("0") { out.removeLast() }
    if out.hasSuffix(".") { out.removeLast() }
    return out
}
