import Foundation

// MARK: - Replaceable Tracks & Media Pool

/// The fixed core media tracks that support whole-track and range-level replacement.
/// (Not an arbitrary multi-track NLE: these four slots are the entire replaceable surface.)
public enum TrackKind: String, Codable, CaseIterable, Sendable {
    case screen, camera, mic, system

    public var isVideo: Bool { self == .screen || self == .camera }
    public var isAudio: Bool { self == .mic || self == .system }

    public static func parse(_ text: String) throws -> TrackKind {
        guard let kind = TrackKind(rawValue: text.lowercased().trimmingCharacters(in: .whitespaces)) else {
            throw LaochenError(.invalidValue, "Unknown track \"\(text)\".",
                               hint: "Use screen, camera, mic, or system.")
        }
        return kind
    }
}

/// How an imported media subrange fits into its project source-time slot `[start, end]`.
public enum FitMode: String, Codable, CaseIterable, Sendable {
    /// Smoothly change playback speed so `[sourceStart, sourceEnd]` fills `[start, end]` exactly.
    case speed
    /// Play at 1x from `sourceStart`. Longer media is trimmed at slot end; shorter media ends cleanly.
    case trim
    /// Play at 1x from `sourceStart`. Longer media is trimmed; shorter media freezes the last frame (silence for audio).
    case hold

    public static func parse(_ text: String) throws -> FitMode {
        guard let mode = FitMode(rawValue: text.lowercased().trimmingCharacters(in: .whitespaces)) else {
            throw LaochenError(.invalidValue, "Unknown fit mode \"\(text)\".",
                               hint: "Use speed, trim, or hold.")
        }
        return mode
    }
}

public enum MediaAssetKind: String, Codable, CaseIterable, Sendable {
    case video, audio
}

/// Metadata for an immutable file cloned/copied into the package's `media/` directory.
public struct MediaAsset: Codable, Equatable, Sendable {
    public var id: String
    /// Package-relative path inside `media/`, e.g. `media/a1-demo.mov`.
    public var file: String
    public var kind: MediaAssetKind
    public var displayName: String
    public var duration: Double
    public var size: [Int]?
    public var fps: Double?
    public var hasAudio: Bool?
    /// Optional package-relative path to a companion `cursor.jsonl` imported from a `.laochen` package.
    public var cursorFile: String?
    /// Original file or `.laochen` package name.
    public var originName: String?

    public init(
        id: String,
        file: String,
        kind: MediaAssetKind,
        displayName: String,
        duration: Double,
        size: [Int]? = nil,
        fps: Double? = nil,
        hasAudio: Bool? = nil,
        cursorFile: String? = nil,
        originName: String? = nil
    ) {
        self.id = id
        self.file = file
        self.kind = kind
        self.displayName = displayName
        self.duration = duration
        self.size = size
        self.fps = fps
        self.hasAudio = hasAudio
        self.cursorFile = cursorFile
        self.originName = originName
    }
}

/// What time inside a replacement asset corresponds to a project source time.
public enum AssetTimeMapping: Equatable, Sendable {
    /// Sample the asset at `time` (with effective playback rate `rate` relative to project source time).
    case sample(time: Double, rate: Double, holding: Bool)
    /// The asset ended before the end of the slot (`trim` mode with shorter media).
    case ended
}

/// A non-overlapping replacement clip anchored to project SOURCE time.
/// Anchoring to source time matches zoom, tilt, mask, and camera segments so cuts and clip speed
/// changes never shift or desync overrides from motion tracks.
public struct TrackOverride: Codable, Equatable, Sendable {
    public var id: String
    public var track: TrackKind
    public var assetId: String
    /// Slot start in project source time.
    public var start: Double
    /// Slot end in project source time.
    public var end: Double
    /// Start inside the asset (seconds).
    public var sourceStart: Double
    /// End inside the asset (seconds).
    public var sourceEnd: Double
    public var fit: FitMode

    public init(
        id: String,
        track: TrackKind,
        assetId: String,
        start: Double,
        end: Double,
        sourceStart: Double,
        sourceEnd: Double,
        fit: FitMode = .speed
    ) {
        self.id = id
        self.track = track
        self.assetId = assetId
        self.start = start
        self.end = end
        self.sourceStart = sourceStart
        self.sourceEnd = sourceEnd
        self.fit = fit
    }

    public var slotDuration: Double { max(0, end - start) }
    public var mediaDuration: Double { max(0, sourceEnd - sourceStart) }

    /// Effective speed multiplier of the asset relative to project source time (used for `speed` fit).
    public var effectiveSpeed: Double {
        switch fit {
        case .speed:
            let sd = slotDuration
            return sd > 1e-9 ? mediaDuration / sd : 1.0
        case .trim, .hold:
            return 1.0
        }
    }

    /// Maps a project source time inside `[start, end]` to the corresponding asset time.
    public func assetTime(atSourceTime s: Double) -> AssetTimeMapping {
        let local = max(0, min(slotDuration, s - start))
        let mDur = mediaDuration
        switch fit {
        case .speed:
            let rate = effectiveSpeed
            let t = min(sourceEnd, sourceStart + local * rate)
            return .sample(time: t, rate: rate, holding: false)
        case .trim:
            if local <= mDur + 1e-9 {
                return .sample(time: min(sourceEnd, sourceStart + local), rate: 1.0, holding: false)
            }
            return .ended
        case .hold:
            if local <= mDur + 1e-9 {
                return .sample(time: min(sourceEnd, sourceStart + local), rate: 1.0, holding: false)
            }
            return .sample(time: sourceEnd, rate: 0.0, holding: true)
        }
    }

    /// Maps an asset time inside `[sourceStart, sourceEnd]` back to project source time.
    /// Returns nil when outside the visible portion of the asset for this slot.
    public func projectSourceTime(forAssetTime assetTime: Double) -> Double? {
        guard assetTime >= sourceStart - 1e-9, assetTime <= sourceEnd + 1e-9 else { return nil }
        let offset = max(0, assetTime - sourceStart)
        switch fit {
        case .speed:
            let rate = effectiveSpeed
            guard rate > 1e-9 else { return nil }
            let s = start + offset / rate
            return s <= end + 1e-9 ? min(max(s, start), end) : nil
        case .trim, .hold:
            let s = start + offset
            return s <= end + 1e-9 ? s : nil
        }
    }
}

/// Per-track replacement overrides (each array sorted by `start` and non-overlapping).
public struct TrackOverrides: Codable, Equatable, Sendable {
    public var screen: [TrackOverride]
    public var camera: [TrackOverride]
    public var mic: [TrackOverride]
    public var system: [TrackOverride]

    public init(
        screen: [TrackOverride] = [],
        camera: [TrackOverride] = [],
        mic: [TrackOverride] = [],
        system: [TrackOverride] = []
    ) {
        self.screen = screen
        self.camera = camera
        self.mic = mic
        self.system = system
    }

    private enum CodingKeys: String, CodingKey { case screen, camera, mic, system }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        screen = try c.decodeIfPresent([TrackOverride].self, forKey: .screen) ?? []
        camera = try c.decodeIfPresent([TrackOverride].self, forKey: .camera) ?? []
        mic = try c.decodeIfPresent([TrackOverride].self, forKey: .mic) ?? []
        system = try c.decodeIfPresent([TrackOverride].self, forKey: .system) ?? []
    }

    public var isEmpty: Bool {
        screen.isEmpty && camera.isEmpty && mic.isEmpty && system.isEmpty
    }

    public subscript(_ kind: TrackKind) -> [TrackOverride] {
        get {
            switch kind {
            case .screen: screen
            case .camera: camera
            case .mic: mic
            case .system: system
            }
        }
        set {
            switch kind {
            case .screen: screen = newValue
            case .camera: camera = newValue
            case .mic: mic = newValue
            case .system: system = newValue
            }
        }
    }
}

// MARK: - Project helpers

extension Project {
    /// True when the project has either an original camera recording or at least one camera replacement override.
    public var hasCamera: Bool {
        sources.camera != nil || !trackOverrides.camera.isEmpty
    }

    public func mediaAsset(id: String) -> MediaAsset? {
        mediaAssets.first { $0.id == id }
    }

    /// Returns the active override covering `sourceTime` on `track`, if any.
    public func trackOverride(for track: TrackKind, atSourceTime sourceTime: Double) -> TrackOverride? {
        trackOverrides[track].first {
            sourceTime >= $0.start - 1e-9 && sourceTime < $0.end - 1e-9
        } ?? trackOverrides[track].last {
            abs(sourceTime - $0.end) <= 1e-9
        }
    }

    /// Removes or splits existing overrides on `track` that overlap `[start, end]`, keeping left/right remainders.
    mutating func carveTrackOverrides(for track: TrackKind, start: Double, end: Double) {
        var kept: [TrackOverride] = []
        for ov in trackOverrides[track] {
            if ov.end <= start + Limits.minClipLength || ov.start >= end - Limits.minClipLength {
                kept.append(ov)
                continue
            }
            let rate = ov.effectiveSpeed
            if ov.start < start - Limits.minClipLength {
                var left = ov
                let leftDur = start - ov.start
                left.end = start
                switch ov.fit {
                case .speed:
                    left.sourceEnd = min(ov.sourceEnd, ov.sourceStart + leftDur * rate)
                case .trim, .hold:
                    left.sourceEnd = min(ov.sourceEnd, ov.sourceStart + leftDur)
                }
                if left.sourceEnd > left.sourceStart + Limits.minClipLength {
                    kept.append(left)
                }
            }
            if ov.end > end + Limits.minClipLength {
                var right = ov
                right.id = nextId(.trackOverride)
                let skipDur = end - ov.start
                right.start = end
                switch ov.fit {
                case .speed:
                    right.sourceStart = min(ov.sourceEnd, ov.sourceStart + skipDur * rate)
                case .trim, .hold:
                    right.sourceStart = min(ov.sourceEnd, ov.sourceStart + skipDur)
                }
                if right.sourceEnd > right.sourceStart + Limits.minClipLength {
                    kept.append(right)
                }
            }
        }
        trackOverrides[track] = kept.sorted { $0.start < $1.start }
    }

    /// Splices the base cursor track with cursor tracks from any screen replacement overrides.
    /// Intervals replaced by an external video WITHOUT a companion `cursor.jsonl` intentionally emit NO cursor
    /// events so the old screen's pointer and clicks never bleed onto new footage.
    public func effectiveCursorTrack(
        baseCursor: CursorTrack?,
        loadAssetCursor: (MediaAsset) -> CursorTrack?
    ) -> CursorTrack {
        let overrides = trackOverrides.screen.sorted { $0.start < $1.start }
        if overrides.isEmpty {
            return baseCursor ?? CursorTrack()
        }

        var mergedEvents: [CursorEvent] = []
        var skipped = baseCursor?.skippedLines ?? 0

        // Uncovered gaps keep the base cursor track.
        if let base = baseCursor {
            var cursor = 0.0
            let duration = sources.screen.duration
            for ov in overrides {
                if ov.start > cursor + 1e-9 {
                    let lo = cursor, hi = ov.start
                    for e in base.events where e.t >= lo - 1e-9 && e.t < hi - 1e-9 {
                        mergedEvents.append(e)
                    }
                }
                cursor = max(cursor, ov.end)
            }
            if cursor < duration - 1e-9 {
                for e in base.events where e.t >= cursor - 1e-9 && e.t <= duration + 1e-9 {
                    mergedEvents.append(e)
                }
            }
        }

        // Covered intervals use ONLY the replacement asset's cursor (if it has one).
        for ov in overrides {
            guard let asset = mediaAsset(id: ov.assetId),
                  let assetTrack = loadAssetCursor(asset) else {
                continue
            }
            skipped += assetTrack.skippedLines
            for var e in assetTrack.events {
                guard let mapped = ov.projectSourceTime(forAssetTime: e.t) else { continue }
                e.t = mapped
                mergedEvents.append(e)
            }
        }

        mergedEvents.sort { $0.t < $1.t }
        return CursorTrack(meta: baseCursor?.meta, events: mergedEvents, skippedLines: skipped)
    }
}

// MARK: - Media Pool Package Helpers

extension ProjectPackage {
    public static let mediaFolderName = "media"
    public var mediaURL: URL { url.appendingPathComponent(Self.mediaFolderName, isDirectory: true) }

    /// Ensures the package `media/` directory exists.
    public func ensureMediaDirectory() throws {
        do {
            try FileManager.default.createDirectory(at: mediaURL, withIntermediateDirectories: true)
        } catch {
            throw LaochenError(.ioError, "Could not create media directory in \(url.path): \(error.localizedDescription)")
        }
    }

    /// Clones (APFS COW) or copies a file into `media/<fileName>` and returns its package-relative path.
    public func importMediaFile(from sourceURL: URL, as fileName: String) throws -> String {
        try ensureMediaDirectory()
        let dest = mediaURL.appendingPathComponent(fileName)
        let fm = FileManager.default
        if fm.fileExists(atPath: dest.path) {
            return "\(Self.mediaFolderName)/\(fileName)"
        }
        do {
            try fm.copyItem(at: sourceURL, to: dest)
        } catch {
            throw LaochenError(.ioError, "Could not import \(sourceURL.lastPathComponent) into media/: \(error.localizedDescription)")
        }
        return "\(Self.mediaFolderName)/\(fileName)"
    }

    /// Reads the base cursor track, returning nil if missing/unreadable.
    public func loadBaseCursorTrack(for project: Project) -> CursorTrack? {
        guard let file = project.sources.cursor?.file else { return nil }
        guard let data = try? Data(contentsOf: url.appendingPathComponent(file)) else { return nil }
        return CursorTrack.parse(data)
    }

    /// Reads a media asset's companion cursor track, returning nil if none exists.
    public func loadCursorTrack(for asset: MediaAsset) -> CursorTrack? {
        guard let file = asset.cursorFile else { return nil }
        guard let data = try? Data(contentsOf: url.appendingPathComponent(file)) else { return nil }
        return CursorTrack.parse(data)
    }

    /// Loads the effective cursor track spliced across the base screen and all screen replacement overrides.
    public func loadEffectiveCursorTrack(for project: Project) -> CursorTrack? {
        let base = loadBaseCursorTrack(for: project)
        let hasAnyOverrideCursor = project.trackOverrides.screen.contains { ov in
            project.mediaAsset(id: ov.assetId)?.cursorFile != nil
        }
        if base == nil && project.trackOverrides.screen.isEmpty {
            return nil
        }
        if base == nil && !hasAnyOverrideCursor {
            return CursorTrack()
        }
        return project.effectiveCursorTrack(baseCursor: base) { asset in
            loadCursorTrack(for: asset)
        }
    }

    /// Safe filename component for cloned media files.
    public static func sanitizeMediaName(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let collapsed = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return collapsed.isEmpty ? "media" : String(collapsed.prefix(48))
    }
}
