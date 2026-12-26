import Foundation

// MARK: - Project (PRD section 9)

/// The project model. `project.json` is its serialized form and the single source of truth.
///
/// Zoom segments, tilt segments, and camera segments are anchored to SOURCE time so that cuts and speed
/// changes do not shift them. The timeline is derived from `timeline.clips`.
public struct Project: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var name: String
    public var sources: Sources
    /// The package's primary picture comes from `sources.screen.file` for legacy projects, or from
    /// `camera.mov` for a camera-only recording. The latter is a real video source, never a placeholder.
    public var cameraOnly: Bool
    public var timeline: Timeline
    public var zoomSegments: [ZoomSegment]
    public var tiltSegments: [TiltSegment]
    /// The webcam track: segments (source time), per-aspect layouts and look. Empty without a camera source.
    public var camera: CameraSettings
    /// Privacy masks (mosaic or blur), anchored to source time and normalized screen coordinates. Overlaps allowed.
    public var masks: [MaskSegment]
    public var cursor: CursorSettings
    public var style: StyleSettings
    public var audio: AudioSettings
    public var export: ExportSettings
    public var mediaAssets: [MediaAsset]
    public var trackOverrides: TrackOverrides
    public var idCounters: IDCounters
    public var group: String?

    public init(
        schemaVersion: Int = Project.currentSchemaVersion,
        name: String,
        sources: Sources,
        cameraOnly: Bool = false,
        timeline: Timeline,
        zoomSegments: [ZoomSegment] = [],
        tiltSegments: [TiltSegment] = [],
        camera: CameraSettings = .init(),
        masks: [MaskSegment] = [],
        cursor: CursorSettings = .init(),
        style: StyleSettings = .init(),
        audio: AudioSettings = .init(),
        export: ExportSettings = .init(),
        mediaAssets: [MediaAsset] = [],
        trackOverrides: TrackOverrides = .init(),
        idCounters: IDCounters = .init(),
        group: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.name = name
        self.sources = sources
        self.cameraOnly = cameraOnly
        self.timeline = timeline
        self.zoomSegments = zoomSegments
        self.tiltSegments = tiltSegments
        self.camera = camera
        self.masks = masks
        self.cursor = cursor
        self.style = style
        self.audio = audio
        self.export = export
        self.mediaAssets = mediaAssets
        self.trackOverrides = trackOverrides
        self.idCounters = idCounters
        self.group = group
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, name, group, sources, cameraOnly, timeline, zoomSegments, tiltSegments, camera, masks
        case cursor, style, audio, export, mediaAssets, trackOverrides, idCounters
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        name = try c.decode(String.self, forKey: .name)
        group = try c.decodeIfPresent(String.self, forKey: .group)
        sources = try c.decode(Sources.self, forKey: .sources)
        cameraOnly = try c.decodeIfPresent(Bool.self, forKey: .cameraOnly) ?? false
        timeline = try c.decode(Timeline.self, forKey: .timeline)
        zoomSegments = try c.decodeIfPresent([ZoomSegment].self, forKey: .zoomSegments) ?? []
        tiltSegments = try c.decodeIfPresent([TiltSegment].self, forKey: .tiltSegments) ?? []
        camera = try c.decodeIfPresent(CameraSettings.self, forKey: .camera) ?? .init()
        masks = try c.decodeIfPresent([MaskSegment].self, forKey: .masks) ?? []
        cursor = try c.decodeIfPresent(CursorSettings.self, forKey: .cursor) ?? .init()
        style = try c.decodeIfPresent(StyleSettings.self, forKey: .style) ?? .init()
        audio = try c.decodeIfPresent(AudioSettings.self, forKey: .audio) ?? .init()
        export = try c.decodeIfPresent(ExportSettings.self, forKey: .export) ?? .init()
        mediaAssets = try c.decodeIfPresent([MediaAsset].self, forKey: .mediaAssets) ?? []
        trackOverrides = try c.decodeIfPresent(TrackOverrides.self, forKey: .trackOverrides) ?? .init()
        idCounters = try c.decodeIfPresent(IDCounters.self, forKey: .idCounters) ?? .init()
    }

    /// Creates a project with a single clip covering the whole screen source.
    public static func make(
        name: String,
        screenFile: String = "screen.mov",
        size: [Int]? = nil,
        fps: Double? = nil,
        duration: Double
    ) -> Project {
        var p = Project(
            name: name,
            sources: Sources(screen: ScreenSource(file: screenFile, size: size, fps: fps, duration: duration)),
            timeline: Timeline(clips: [])
        )
        p.timeline.clips = [Clip(id: p.nextId(.clip), sourceStart: 0, sourceEnd: duration, speed: 1)]
        return p
    }

    /// Creates a camera-only project. `camera.mov` is the actual primary video source.
    public static func makeCameraOnly(name: String, size: [Int]? = nil, fps: Double? = nil, duration: Double) -> Project {
        var p = Project(name: name,
                        sources: Sources(screen: ScreenSource(file: "camera.mov", size: size, fps: fps, duration: duration)),
                        cameraOnly: true,
                        timeline: Timeline(clips: []),
                        style: StyleSettings(padding: 0, cornerRadius: 0, shadow: Shadow(radius: 0, opacity: 0, offsetY: 0)))
        p.timeline.clips = [Clip(id: p.nextId(.clip), sourceStart: 0, sourceEnd: duration, speed: 1)]
        return p
    }
}

public struct Sources: Codable, Equatable, Sendable {
    public var screen: ScreenSource
    public var mic: FileSource?
    public var system: FileSource?
    public var cursor: FileSource?
    /// The webcam recording (`camera.mov`), never cropped or mirrored. Nil when the project has no camera.
    public var camera: CameraSource?

    public init(screen: ScreenSource, mic: FileSource? = nil, system: FileSource? = nil, cursor: FileSource? = nil,
                camera: CameraSource? = nil) {
        self.screen = screen
        self.mic = mic
        self.system = system
        self.cursor = cursor
        self.camera = camera
    }
}

public struct CameraSource: Codable, Equatable, Sendable {
    public var file: String
    public var size: [Int]?
    public var fps: Double?

    public init(file: String = "camera.mov", size: [Int]? = nil, fps: Double? = nil) {
        self.file = file
        self.size = size
        self.fps = fps
    }
}

public struct ScreenSource: Codable, Equatable, Sendable {
    public var file: String
    public var size: [Int]?
    public var fps: Double?
    public var duration: Double

    public init(file: String, size: [Int]? = nil, fps: Double? = nil, duration: Double) {
        self.file = file
        self.size = size
        self.fps = fps
        self.duration = duration
    }
}

public struct FileSource: Codable, Equatable, Sendable {
    public var file: String
    public init(file: String) { self.file = file }
}

public struct Timeline: Codable, Equatable, Sendable {
    public var clips: [Clip]
    public init(clips: [Clip]) { self.clips = clips }
}

/// A range of the screen source (and its audio) played at `speed`. Timeline position is
/// derived from clip order and durations.
public struct Clip: Codable, Equatable, Sendable {
    public var id: String
    public var sourceStart: Double
    public var sourceEnd: Double
    public var speed: Double

    public init(id: String, sourceStart: Double, sourceEnd: Double, speed: Double = 1) {
        self.id = id
        self.sourceStart = sourceStart
        self.sourceEnd = sourceEnd
        self.speed = speed
    }

    /// Duration on the timeline.
    public var timelineDuration: Double { (sourceEnd - sourceStart) / speed }
}

public enum Ease: String, Codable, CaseIterable, Sendable {
    case linear, `in`, out, inOut
}

public enum ZoomOrigin: String, Codable, Sendable {
    case auto, manual
}

public struct ZoomSegment: Codable, Equatable, Sendable {
    public var id: String
    /// Source time.
    public var start: Double
    /// Source time.
    public var end: Double
    /// Normalized (0 to 1) center.
    public var center: [Double]
    public var scale: Double
    public var origin: ZoomOrigin
    public var ease: Ease

    public init(id: String, start: Double, end: Double, center: [Double], scale: Double,
                origin: ZoomOrigin = .manual, ease: Ease = .inOut) {
        self.id = id
        self.start = start
        self.end = end
        self.center = center
        self.scale = scale
        self.origin = origin
        self.ease = ease
    }

    private enum CodingKeys: String, CodingKey { case id, start, end, center, scale, origin, ease }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        start = try c.decode(Double.self, forKey: .start)
        end = try c.decode(Double.self, forKey: .end)
        center = try c.decode([Double].self, forKey: .center)
        scale = try c.decode(Double.self, forKey: .scale)
        origin = try c.decodeIfPresent(ZoomOrigin.self, forKey: .origin) ?? .manual
        ease = try c.decodeIfPresent(Ease.self, forKey: .ease) ?? .inOut
    }
}

public struct TiltSegment: Codable, Equatable, Sendable {
    public var id: String
    /// Source time.
    public var start: Double
    /// Source time.
    public var end: Double
    public var rotateX: Double
    public var rotateY: Double
    public var rotateZ: Double
    public var perspective: Double
    public var scale: Double
    public var offsetX: Double
    public var offsetY: Double
    public var ease: Ease

    public init(
        id: String,
        start: Double,
        end: Double,
        rotateX: Double = 0,
        rotateY: Double = 0,
        rotateZ: Double = 0,
        perspective: Double = 0.5,
        scale: Double = 1.0,
        offsetX: Double = 0.0,
        offsetY: Double = 0.0,
        ease: Ease = .inOut
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.rotateX = rotateX
        self.rotateY = rotateY
        self.rotateZ = rotateZ
        self.perspective = perspective
        self.scale = scale
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.ease = ease
    }

    private enum CodingKeys: String, CodingKey {
        case id, start, end, rotateX, rotateY, rotateZ, perspective, scale, offsetX, offsetY, ease
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        start = try c.decode(Double.self, forKey: .start)
        end = try c.decode(Double.self, forKey: .end)
        rotateX = try c.decodeIfPresent(Double.self, forKey: .rotateX) ?? 0
        rotateY = try c.decodeIfPresent(Double.self, forKey: .rotateY) ?? 0
        rotateZ = try c.decodeIfPresent(Double.self, forKey: .rotateZ) ?? 0
        perspective = try c.decodeIfPresent(Double.self, forKey: .perspective) ?? 0.5
        scale = try c.decodeIfPresent(Double.self, forKey: .scale) ?? 1.0
        offsetX = try c.decodeIfPresent(Double.self, forKey: .offsetX) ?? 0.0
        offsetY = try c.decodeIfPresent(Double.self, forKey: .offsetY) ?? 0.0
        ease = try c.decodeIfPresent(Ease.self, forKey: .ease) ?? .inOut
    }
}

// MARK: - Masks (privacy redaction)

public enum MaskStyle: String, Codable, CaseIterable, Sendable {
    case blur, mosaic
}

/// A position/size keyframe for a privacy mask at an absolute source time.
public struct MaskKeyframe: Codable, Equatable, Sendable {
    /// Source time (`mask.start ... mask.end`).
    public var time: Double
    /// Normalized screen rectangle `[x, y, width, height]` in `0...1`.
    public var rect: [Double]

    public init(time: Double, rect: [Double]) {
        self.time = time
        self.rect = rect
    }
}

/// A privacy mask anchored to source time and normalized screen coordinates (`[x, y, w, h]` in `0...1`).
/// Multiple masks may overlap in time. When `keyframes` is nil or empty, the mask stays at its static `rect`.
public struct MaskSegment: Codable, Equatable, Sendable {
    public static let defaultIntensity = 0.5
    public static let intensityRange = 0.05...1.0
    public static let defaultFadeDuration = 0.22
    public static let keyframeSnapTolerance = 0.05

    public var id: String
    /// Source time.
    public var start: Double
    /// Source time.
    public var end: Double
    /// Normalized screen rectangle `[x, y, width, height]` in `0...1` (origin at top-left).
    public var rect: [Double]
    public var style: MaskStyle
    /// Redaction strength (`0.05...1.0`).
    public var intensity: Double
    /// Optional sorted position/size keyframes in source time. When nil or empty, `rect` is used throughout.
    public var keyframes: [MaskKeyframe]?
    /// Disable the inner fades when a mask is split, keeping redaction continuous.
    public var fadeIn: Bool
    public var fadeOut: Bool

    public init(
        id: String,
        start: Double,
        end: Double,
        rect: [Double],
        style: MaskStyle = .blur,
        intensity: Double = MaskSegment.defaultIntensity,
        keyframes: [MaskKeyframe]? = nil,
        fadeIn: Bool = true, fadeOut: Bool = true
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.rect = rect
        self.style = style
        self.intensity = intensity
        self.keyframes = keyframes
        self.fadeIn = fadeIn
        self.fadeOut = fadeOut
    }

    private enum CodingKeys: String, CodingKey { case id, start, end, rect, style, intensity, keyframes, fadeIn, fadeOut }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        start = try c.decode(Double.self, forKey: .start)
        end = try c.decode(Double.self, forKey: .end)
        rect = try c.decode([Double].self, forKey: .rect)
        style = try c.decodeIfPresent(MaskStyle.self, forKey: .style) ?? .blur
        intensity = try c.decodeIfPresent(Double.self, forKey: .intensity) ?? Self.defaultIntensity
        keyframes = try c.decodeIfPresent([MaskKeyframe].self, forKey: .keyframes)
        fadeIn = try c.decodeIfPresent(Bool.self, forKey: .fadeIn) ?? true
        fadeOut = try c.decodeIfPresent(Bool.self, forKey: .fadeOut) ?? true
    }

    /// Whether dynamic position keyframes are enabled for this mask.
    public var hasKeyframes: Bool {
        !(keyframes?.isEmpty ?? true)
    }

    /// Interpolated normalized rectangle `[x, y, w, h]` at `sourceTime`.
    /// Falls back to static `rect` when `keyframes` is nil or empty.
    public func rect(atSourceTime t: Double) -> [Double] {
        guard let kfs = keyframes, !kfs.isEmpty else { return rect }
        guard kfs.count > 1 else {
            return kfs[0].rect.count == 4 ? kfs[0].rect : rect
        }
        if t <= kfs[0].time {
            return kfs[0].rect.count == 4 ? kfs[0].rect : rect
        }
        if let last = kfs.last, t >= last.time {
            return last.rect.count == 4 ? last.rect : rect
        }
        for i in 0..<(kfs.count - 1) {
            let a = kfs[i], b = kfs[i + 1]
            if t >= a.time && t <= b.time {
                guard a.rect.count == 4, b.rect.count == 4 else { return rect }
                let span = b.time - a.time
                guard span > 1e-9 else { return b.rect }
                let u = min(max((t - a.time) / span, 0), 1)
                return [
                    a.rect[0] + (b.rect[0] - a.rect[0]) * u,
                    a.rect[1] + (b.rect[1] - a.rect[1]) * u,
                    a.rect[2] + (b.rect[2] - a.rect[2]) * u,
                    a.rect[3] + (b.rect[3] - a.rect[3]) * u,
                ]
            }
        }
        return rect
    }

    /// Returns a copy of `keyframes` with a keyframe at `sourceTime` added or updated (sorted by time).
    public func upsertingKeyframe(at sourceTime: Double, rect newRect: [Double], tolerance: Double = MaskSegment.keyframeSnapTolerance) -> [MaskKeyframe] {
        let clamped = min(max(sourceTime, start), end)
        var list = keyframes ?? []
        if let idx = list.firstIndex(where: { abs($0.time - clamped) <= tolerance }) {
            list[idx].rect = newRect
        } else {
            list.append(MaskKeyframe(time: clamped, rect: newRect))
        }
        list.sort { $0.time < $1.time }
        return list
    }

    /// Index of the keyframe within `tolerance` seconds of `sourceTime`, if any.
    public func keyframeIndex(near sourceTime: Double, tolerance: Double = MaskSegment.keyframeSnapTolerance) -> Int? {
        guard let kfs = keyframes, !kfs.isEmpty else { return nil }
        return kfs.enumerated()
            .filter { abs($0.element.time - sourceTime) <= tolerance }
            .min { abs($0.element.time - sourceTime) < abs($1.element.time - sourceTime) }?.offset
    }

    /// Smooth fade-in/out opacity (`0...1`) at `sourceTime`, clamping fade duration to at most 45% of segment length.
    public func opacity(atSourceTime t: Double, fadeDuration: Double = MaskSegment.defaultFadeDuration) -> Double {
        let duration = end - start
        guard duration > 0, t >= start - 1e-9, t <= end + 1e-9 else { return 0 }
        let fade = min(max(fadeDuration, 0), duration * 0.45)
        guard fade > 1e-6 else { return 1 }
        func smoothstep(_ u: Double) -> Double {
            let x = min(max(u, 0), 1)
            return x * x * (3 - 2 * x)
        }
        let inOpacity = fadeIn ? smoothstep((t - start) / fade) : 1
        let outOpacity = fadeOut ? smoothstep((end - t) / fade) : 1
        return min(inOpacity, outOpacity)
    }
}

// MARK: - Camera (webcam track)

/// Outside every segment the camera is the small window. `full` replaces the screen card by the camera picture,
/// `hidden` removes the window and keeps the card.
public enum CameraMode: String, Codable, CaseIterable, Sendable {
    case full, hidden
}

public struct CameraSegment: Codable, Equatable, Sendable {
    public var id: String
    /// Source time.
    public var start: Double
    /// Source time.
    public var end: Double
    public var mode: CameraMode

    public init(id: String, start: Double, end: Double, mode: CameraMode = .full) {
        self.id = id
        self.start = start
        self.end = end
        self.mode = mode
    }
}

/// Where the small window sits for one aspect. Nil fields mean "the default, computed at render time".
public struct CameraLayout: Codable, Equatable, Sendable {
    /// Normalized canvas coordinates of the window's center.
    public var center: [Double]?
    /// The window's side as a fraction of the canvas SHORT side (0.1 to 0.6).
    public var size: Double?
    /// The point of the camera picture kept in the middle when the picture must be cropped (0 to 1).
    public var focus: [Double]?

    public init(center: [Double]? = nil, size: Double? = nil, focus: [Double]? = nil) {
        self.center = center
        self.size = size
        self.focus = focus
    }

    public var isEmpty: Bool { center == nil && size == nil && focus == nil }
}

public struct CameraSettings: Codable, Equatable, Sendable {
    public static let defaultRoundness = 0.34
    public static let minSegmentLength = 0.2
    public static let sizeRange = 0.1...0.6

    /// Sorted by start, not overlapping (source time).
    public var segments: [CameraSegment]
    /// Per aspect key (`"3:4"`).
    public var layouts: [String: CameraLayout]
    /// Mirror the picture left to right (the file is never mirrored).
    public var mirror: Bool
    /// Window corner radius divided by its side, 0 to 0.5 (0.5 is a circle).
    public var roundness: Double
    /// Draw a subtle luminous glass border around the small webcam window.
    public var border: Bool
    /// Smoothly shrink the small webcam window while the screen is zoomed in.
    public var shrinkOnZoom: Bool

    public init(segments: [CameraSegment] = [], layouts: [String: CameraLayout] = [:], mirror: Bool = false,
                roundness: Double = CameraSettings.defaultRoundness, border: Bool = true, shrinkOnZoom: Bool = true) {
        self.segments = segments
        self.layouts = layouts
        self.mirror = mirror
        self.roundness = roundness
        self.border = border
        self.shrinkOnZoom = shrinkOnZoom
    }

    private enum CodingKeys: String, CodingKey { case segments, layouts, mirror, roundness, border, shrinkOnZoom }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        segments = try c.decodeIfPresent([CameraSegment].self, forKey: .segments) ?? []
        layouts = try c.decodeIfPresent([String: CameraLayout].self, forKey: .layouts) ?? [:]
        mirror = try c.decodeIfPresent(Bool.self, forKey: .mirror) ?? false
        roundness = try c.decodeIfPresent(Double.self, forKey: .roundness) ?? Self.defaultRoundness
        border = try c.decodeIfPresent(Bool.self, forKey: .border) ?? true
        shrinkOnZoom = try c.decodeIfPresent(Bool.self, forKey: .shrinkOnZoom) ?? true
    }
}

public enum ClickEffect: String, Codable, CaseIterable, Sendable {
    case none, ripple, pulse
}

public struct CursorSettings: Codable, Equatable, Sendable {
    public var visible: Bool
    public var smoothing: Double
    public var size: Double
    public var clickEffect: ClickEffect
    /// Fade the cursor out after a while without pointer input (typing, reading), back in when it moves.
    public var hideWhenIdle: Bool

    public init(visible: Bool = true, smoothing: Double = 0.6, size: Double = 1.2, clickEffect: ClickEffect = .ripple,
                hideWhenIdle: Bool = true) {
        self.visible = visible
        self.smoothing = smoothing
        self.size = size
        self.clickEffect = clickEffect
        self.hideWhenIdle = hideWhenIdle
    }

    private enum CodingKeys: String, CodingKey { case visible, smoothing, size, clickEffect, hideWhenIdle }

    /// Projects written before `hideWhenIdle` existed decode with it on.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        visible = try c.decode(Bool.self, forKey: .visible)
        smoothing = try c.decode(Double.self, forKey: .smoothing)
        size = try c.decode(Double.self, forKey: .size)
        clickEffect = try c.decode(ClickEffect.self, forKey: .clickEffect)
        hideWhenIdle = try c.decodeIfPresent(Bool.self, forKey: .hideWhenIdle) ?? true
    }
}

public struct Background: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case solid, gradient, image }
    public var type: Kind
    public var colors: [String]?
    public var path: String?

    public init(type: Kind, colors: [String]? = nil, path: String? = nil) {
        self.type = type
        self.colors = colors
        self.path = path
    }

    public static func solid(_ color: String) -> Background { .init(type: .solid, colors: [color]) }
    public static func gradient(_ colors: [String]) -> Background { .init(type: .gradient, colors: colors) }
    public static func image(_ path: String) -> Background { .init(type: .image, path: path) }
}

public struct Shadow: Codable, Equatable, Sendable {
    public var radius: Double
    public var opacity: Double
    public var offsetY: Double

    public init(radius: Double = 40, opacity: Double = 0.4, offsetY: Double = 20) {
        self.radius = radius
        self.opacity = opacity
        self.offsetY = offsetY
    }
}

public struct StyleSettings: Codable, Equatable, Sendable {
    public var background: Background
    /// Fraction of the frame (0 to 0.4).
    public var padding: Double
    public var cornerRadius: Double
    public var shadow: Shadow
    /// Padding per aspect key (`"3:4"`) where it differs from the shared `padding`. Decodes to empty.
    public var paddings: [String: Double]

    /// The padding a 3:4 canvas uses until it has an entry of its own: the card nearly fills the width.
    public static let defaultPortraitPadding = 0.008

    public init(background: Background = .gradient(["#3A3F48", "#1C1F24"]), padding: Double = 0.08,
                cornerRadius: Double = 16, shadow: Shadow = .init(), paddings: [String: Double] = [:]) {
        self.background = background
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.shadow = shadow
        self.paddings = paddings
    }

    private enum CodingKeys: String, CodingKey { case background, padding, cornerRadius, shadow, paddings }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        background = try c.decode(Background.self, forKey: .background)
        padding = try c.decode(Double.self, forKey: .padding)
        cornerRadius = try c.decode(Double.self, forKey: .cornerRadius)
        shadow = try c.decode(Shadow.self, forKey: .shadow)
        paddings = try c.decodeIfPresent([String: Double].self, forKey: .paddings) ?? [:]
    }

    /// The padding in effect for an aspect key: its own entry, else 0.008 for 3:4, else the shared value. `nil`
    /// (a canvas that is none of the named aspects) uses the shared value. Every user of padding goes through here.
    public func effectivePadding(aspect: String?) -> Double {
        guard let aspect else { return padding }
        if let own = paddings[aspect] { return own }
        return aspect == "3:4" ? Self.defaultPortraitPadding : padding
    }
}

public struct AudioTrackSettings: Codable, Equatable, Sendable {
    public var gain: Double
    public var muted: Bool
    public init(gain: Double = 0, muted: Bool = false) {
        self.gain = gain
        self.muted = muted
    }
}

public struct AudioSettings: Codable, Equatable, Sendable {
    public var mic: AudioTrackSettings
    public var system: AudioTrackSettings
    public init(mic: AudioTrackSettings = .init(), system: AudioTrackSettings = .init()) {
        self.mic = mic
        self.system = system
    }
}

public struct ExportSettings: Codable, Equatable, Sendable {
    /// The aspects a project can be edited in (width / height).
    /// `"source"` follows the recorded screen source's aspect ratio (16:9 is only its fallback when unknown).
    public static let aspects: [String: Double] = [
        "source": 16.0 / 9.0, "16:9": 16.0 / 9.0, "4:3": 4.0 / 3.0, "1:1": 1, "3:4": 3.0 / 4.0, "9:16": 9.0 / 16.0,
    ]
    /// The aspects in their fixed order (`exportAspects` is stored in this order).
    public static let aspectOrder: [String] = ["source", "16:9", "4:3", "1:1", "3:4", "9:16"]
    public static let codecs: Set<String> = ["hevc", "h264"]

    public var codec: String
    /// The aspect the stage shows.
    public var aspect: String
    public var resolution: [Int]
    public var fps: Double
    /// The aspects one export writes. Decodes to `[aspect]` when absent.
    public var exportAspects: [String]

    public init(codec: String = "hevc", aspect: String = "16:9", resolution: [Int] = [1920, 1080], fps: Double = 60,
                exportAspects: [String]? = nil) {
        self.codec = codec
        self.aspect = aspect
        self.resolution = resolution
        self.fps = fps
        self.exportAspects = exportAspects ?? [aspect]
    }

    private enum CodingKeys: String, CodingKey { case codec, aspect, resolution, fps, exportAspects }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        codec = try c.decode(String.self, forKey: .codec)
        aspect = try c.decode(String.self, forKey: .aspect)
        resolution = try c.decode([Int].self, forKey: .resolution)
        fps = try c.decode(Double.self, forKey: .fps)
        exportAspects = try c.decodeIfPresent([String].self, forKey: .exportAspects) ?? [aspect]
    }

    /// Sorts aspect names into `aspectOrder`; unknown names go last (validation rejects them).
    public static func ordered(_ names: [String]) -> [String] {
        names.sorted { (aspectOrder.firstIndex(of: $0) ?? 99) < (aspectOrder.firstIndex(of: $1) ?? 99) }
    }
}

// MARK: - Stable ids

public struct IDCounters: Codable, Equatable, Sendable {
    public var clip: Int
    public var zoom: Int
    public var tilt: Int
    public var camera: Int
    public var mask: Int
    public var asset: Int
    public var trackOverride: Int
    public init(clip: Int = 0, zoom: Int = 0, tilt: Int = 0, camera: Int = 0, mask: Int = 0,
                asset: Int = 0, trackOverride: Int = 0) {
        self.clip = clip
        self.zoom = zoom
        self.tilt = tilt
        self.camera = camera
        self.mask = mask
        self.asset = asset
        self.trackOverride = trackOverride
    }

    private enum CodingKeys: String, CodingKey { case clip, zoom, tilt, camera, mask, asset, trackOverride }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        clip = try c.decodeIfPresent(Int.self, forKey: .clip) ?? 0
        zoom = try c.decodeIfPresent(Int.self, forKey: .zoom) ?? 0
        tilt = try c.decodeIfPresent(Int.self, forKey: .tilt) ?? 0
        camera = try c.decodeIfPresent(Int.self, forKey: .camera) ?? 0
        mask = try c.decodeIfPresent(Int.self, forKey: .mask) ?? 0
        asset = try c.decodeIfPresent(Int.self, forKey: .asset) ?? 0
        trackOverride = try c.decodeIfPresent(Int.self, forKey: .trackOverride) ?? 0
    }
}

public enum IDKind: Sendable {
    case clip, zoom, tilt, camera, mask, asset, trackOverride

    var prefix: String {
        switch self {
        case .clip: "c"
        case .zoom: "z"
        case .tilt: "t"
        case .camera: "cam"
        case .mask: "m"
        case .asset: "a"
        case .trackOverride: "ov"
        }
    }
}

extension Project {
    /// Allocates a never-reused id such as `c4`, `z2`, `t1`, `m1`, `a1`, `ov1`.
    public mutating func nextId(_ kind: IDKind) -> String {
        let existing: [String] = switch kind {
        case .clip: timeline.clips.map(\.id)
        case .zoom: zoomSegments.map(\.id)
        case .tilt: tiltSegments.map(\.id)
        case .camera: camera.segments.map(\.id)
        case .mask: masks.map(\.id)
        case .asset: mediaAssets.map(\.id)
        case .trackOverride:
            (trackOverrides.screen + trackOverrides.camera + trackOverrides.mic + trackOverrides.system).map(\.id)
        }
        let maxExisting = existing.compactMap { Int($0.dropFirst(kind.prefix.count)) }.max() ?? 0
        let counter: Int
        switch kind {
        case .clip:
            counter = max(idCounters.clip, maxExisting) + 1
            idCounters.clip = counter
        case .zoom:
            counter = max(idCounters.zoom, maxExisting) + 1
            idCounters.zoom = counter
        case .tilt:
            counter = max(idCounters.tilt, maxExisting) + 1
            idCounters.tilt = counter
        case .camera:
            counter = max(idCounters.camera, maxExisting) + 1
            idCounters.camera = counter
        case .mask:
            counter = max(idCounters.mask, maxExisting) + 1
            idCounters.mask = counter
        case .asset:
            counter = max(idCounters.asset, maxExisting) + 1
            idCounters.asset = counter
        case .trackOverride:
            counter = max(idCounters.trackOverride, maxExisting) + 1
            idCounters.trackOverride = counter
        }
        return "\(kind.prefix)\(counter)"
    }
}

// MARK: - JSON coding

public enum ProjectCoding {
    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
