import Foundation

// MARK: - Op payloads (names mirror the CLI: `edit.delete-range`, `zoom.add`, ...)

protocol OpPayload: Decodable, Equatable, Sendable {
    static var opName: String { get }
    /// Every key the op accepts (besides `op`). Unknown keys are rejected so typos are not silently ignored.
    static var keys: Set<String> { get }
}

public struct SplitOp: OpPayload {
    public var time: Double
    public var source: Bool?
    static let opName = "edit.split"
    static let keys: Set<String> = ["time", "source"]
    public init(time: Double, source: Bool? = nil) { self.time = time; self.source = source }
}

public struct DeleteRangeOp: OpPayload {
    public var start: Double
    public var end: Double
    public var source: Bool?
    public var ripple: Bool?
    static let opName = "edit.delete-range"
    static let keys: Set<String> = ["start", "end", "source", "ripple"]
    public init(start: Double, end: Double, source: Bool? = nil, ripple: Bool? = nil) {
        self.start = start; self.end = end; self.source = source; self.ripple = ripple
    }
}

public struct TrimOp: OpPayload {
    public var clip: String
    /// New source start (source time).
    public var start: Double?
    /// New source end (source time).
    public var end: Double?
    static let opName = "edit.trim"
    static let keys: Set<String> = ["clip", "start", "end"]
    public init(clip: String, start: Double? = nil, end: Double? = nil) { self.clip = clip; self.start = start; self.end = end }
}

public struct SpeedOp: OpPayload {
    public var start: Double
    public var end: Double
    public var factor: Double
    public var source: Bool?
    static let opName = "edit.speed"
    static let keys: Set<String> = ["start", "end", "factor", "source"]
    public init(start: Double, end: Double, factor: Double, source: Bool? = nil) {
        self.start = start; self.end = end; self.factor = factor; self.source = source
    }
}

public struct ZoomAddOp: OpPayload {
    public var start: Double
    public var end: Double
    public var at: [Double]
    public var scale: Double
    public var ease: Ease?
    public var source: Bool?
    /// `auto` marks a segment `zoom regenerate` may replace. Defaults to `manual`.
    public var origin: ZoomOrigin?
    static let opName = "zoom.add"
    static let keys: Set<String> = ["start", "end", "at", "scale", "ease", "source", "origin"]
    public init(start: Double, end: Double, at: [Double], scale: Double, ease: Ease? = nil, source: Bool? = nil,
                origin: ZoomOrigin? = nil) {
        self.start = start; self.end = end; self.at = at; self.scale = scale; self.ease = ease; self.source = source
        self.origin = origin
    }
}

public struct ZoomUpdateOp: OpPayload {
    public var id: String
    public var start: Double?
    public var end: Double?
    public var at: [Double]?
    public var scale: Double?
    public var ease: Ease?
    public var origin: ZoomOrigin?
    public var source: Bool?
    static let opName = "zoom.update"
    static let keys: Set<String> = ["id", "start", "end", "at", "scale", "ease", "origin", "source"]
    public init(id: String, start: Double? = nil, end: Double? = nil, at: [Double]? = nil,
                scale: Double? = nil, ease: Ease? = nil, origin: ZoomOrigin? = nil, source: Bool? = nil) {
        self.id = id; self.start = start; self.end = end; self.at = at; self.scale = scale; self.ease = ease
        self.origin = origin; self.source = source
    }
}

public struct ZoomRemoveOp: OpPayload {
    public var id: String
    static let opName = "zoom.remove"
    static let keys: Set<String> = ["id"]
    public init(id: String) { self.id = id }
}

public struct TiltAddOp: OpPayload {
    public var start: Double
    public var end: Double
    public var rotateX: Double?
    public var rotateY: Double?
    public var rotateZ: Double?
    public var perspective: Double?
    public var scale: Double?
    public var offsetX: Double?
    public var offsetY: Double?
    public var ease: Ease?
    public var source: Bool?
    static let opName = "tilt.add"
    static let keys: Set<String> = ["start", "end", "rotateX", "rotateY", "rotateZ", "perspective", "scale", "offsetX", "offsetY", "ease", "source"]
    public init(
        start: Double,
        end: Double,
        rotateX: Double? = nil,
        rotateY: Double? = nil,
        rotateZ: Double? = nil,
        perspective: Double? = nil,
        scale: Double? = nil,
        offsetX: Double? = nil,
        offsetY: Double? = nil,
        ease: Ease? = nil,
        source: Bool? = nil
    ) {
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
        self.source = source
    }
}

public struct TiltUpdateOp: OpPayload {
    public var id: String
    public var start: Double?
    public var end: Double?
    public var rotateX: Double?
    public var rotateY: Double?
    public var rotateZ: Double?
    public var perspective: Double?
    public var scale: Double?
    public var offsetX: Double?
    public var offsetY: Double?
    public var ease: Ease?
    public var source: Bool?
    static let opName = "tilt.update"
    static let keys: Set<String> = ["id", "start", "end", "rotateX", "rotateY", "rotateZ", "perspective", "scale", "offsetX", "offsetY", "ease", "source"]
    public init(
        id: String,
        start: Double? = nil,
        end: Double? = nil,
        rotateX: Double? = nil,
        rotateY: Double? = nil,
        rotateZ: Double? = nil,
        perspective: Double? = nil,
        scale: Double? = nil,
        offsetX: Double? = nil,
        offsetY: Double? = nil,
        ease: Ease? = nil,
        source: Bool? = nil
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
        self.source = source
    }
}

public struct TiltRemoveOp: OpPayload {
    public var id: String
    static let opName = "tilt.remove"
    static let keys: Set<String> = ["id"]
    public init(id: String) { self.id = id }
}

public struct MaskAddOp: OpPayload {
    public var start: Double
    public var end: Double
    /// Normalized screen rectangle `[x, y, width, height]` in `0...1`.
    public var rect: [Double]
    /// Optional end rectangle `[x, y, width, height]` to generate start/end keyframes automatically.
    public var endRect: [Double]?
    /// Optional multi-point keyframes (`[{time, rect}, ...]`). Times use `source` flag like `start`/`end`.
    public var keyframes: [MaskKeyframe]?
    public var style: MaskStyle?
    public var intensity: Double?
    public var fadeIn: Bool?
    public var fadeOut: Bool?
    public var source: Bool?
    static let opName = "mask.add"
    static let keys: Set<String> = ["start", "end", "rect", "endRect", "keyframes", "style", "intensity", "fadeIn", "fadeOut", "source"]
    public init(start: Double, end: Double, rect: [Double], endRect: [Double]? = nil, keyframes: [MaskKeyframe]? = nil,
                style: MaskStyle? = nil, intensity: Double? = nil, fadeIn: Bool? = nil, fadeOut: Bool? = nil, source: Bool? = nil) {
        self.start = start
        self.end = end
        self.rect = rect
        self.endRect = endRect
        self.keyframes = keyframes
        self.style = style
        self.intensity = intensity
        self.fadeIn = fadeIn
        self.fadeOut = fadeOut
        self.source = source
    }
}

public struct MaskUpdateOp: OpPayload {
    public var id: String
    public var start: Double?
    public var end: Double?
    public var rect: [Double]?
    public var endRect: [Double]?
    public var keyframes: [MaskKeyframe]?
    public var clearKeyframes: Bool?
    public var style: MaskStyle?
    public var intensity: Double?
    public var fadeIn: Bool?
    public var fadeOut: Bool?
    public var source: Bool?
    static let opName = "mask.update"
    static let keys: Set<String> = ["id", "start", "end", "rect", "endRect", "keyframes", "clearKeyframes", "style", "intensity", "fadeIn", "fadeOut", "source"]
    public init(id: String, start: Double? = nil, end: Double? = nil, rect: [Double]? = nil,
                endRect: [Double]? = nil, keyframes: [MaskKeyframe]? = nil, clearKeyframes: Bool? = nil,
                style: MaskStyle? = nil, intensity: Double? = nil, fadeIn: Bool? = nil, fadeOut: Bool? = nil, source: Bool? = nil) {
        self.id = id
        self.start = start
        self.end = end
        self.rect = rect
        self.endRect = endRect
        self.keyframes = keyframes
        self.clearKeyframes = clearKeyframes
        self.style = style
        self.intensity = intensity
        self.fadeIn = fadeIn
        self.fadeOut = fadeOut
        self.source = source
    }
}

public struct MaskRemoveOp: OpPayload {
    public var id: String
    static let opName = "mask.remove"
    static let keys: Set<String> = ["id"]
    public init(id: String) { self.id = id }
}

public struct CameraAddOp: OpPayload {
    public var start: Double
    public var end: Double
    /// `full` (default) or `hidden`.
    public var mode: CameraMode?
    public var source: Bool?
    static let opName = "camera.add"
    static let keys: Set<String> = ["start", "end", "mode", "source"]
    public init(start: Double, end: Double, mode: CameraMode? = nil, source: Bool? = nil) {
        self.start = start; self.end = end; self.mode = mode; self.source = source
    }
}

public struct CameraUpdateOp: OpPayload {
    public var id: String
    public var start: Double?
    public var end: Double?
    public var mode: CameraMode?
    public var source: Bool?
    static let opName = "camera.update"
    static let keys: Set<String> = ["id", "start", "end", "mode", "source"]
    public init(id: String, start: Double? = nil, end: Double? = nil, mode: CameraMode? = nil, source: Bool? = nil) {
        self.id = id; self.start = start; self.end = end; self.mode = mode; self.source = source
    }
}

public struct CameraRemoveOp: OpPayload {
    public var id: String
    static let opName = "camera.remove"
    static let keys: Set<String> = ["id"]
    public init(id: String) { self.id = id }
}

/// Where the small window sits (per aspect) and how it looks (all aspects).
public struct CameraSetOp: OpPayload {
    /// The aspect the layout fields are for. Default: the project's current `export.aspect`.
    public var aspect: String?
    public var center: [Double]?
    public var size: Double?
    public var focus: [Double]?
    /// Drop the aspect's layout (back to the default place) before applying the other fields.
    public var reset: Bool?
    public var mirror: Bool?
    public var roundness: Double?
    public var border: Bool?
    public var shrinkOnZoom: Bool?
    static let opName = "camera.set"
    static let keys: Set<String> = ["aspect", "center", "size", "focus", "reset", "mirror", "roundness", "border", "shrinkOnZoom"]
    public init(aspect: String? = nil, center: [Double]? = nil, size: Double? = nil, focus: [Double]? = nil,
                reset: Bool? = nil, mirror: Bool? = nil, roundness: Double? = nil, border: Bool? = nil,
                shrinkOnZoom: Bool? = nil) {
        self.aspect = aspect; self.center = center; self.size = size; self.focus = focus
        self.reset = reset; self.mirror = mirror; self.roundness = roundness
        self.border = border; self.shrinkOnZoom = shrinkOnZoom
    }
}

public struct CursorSetOp: OpPayload {
    public var smoothing: Double?
    public var size: Double?
    public var clickEffect: ClickEffect?
    public var visible: Bool?
    public var hideWhenIdle: Bool?
    static let opName = "cursor.set"
    static let keys: Set<String> = ["smoothing", "size", "clickEffect", "visible", "hideWhenIdle"]
    public init(smoothing: Double? = nil, size: Double? = nil, clickEffect: ClickEffect? = nil, visible: Bool? = nil,
                hideWhenIdle: Bool? = nil) {
        self.smoothing = smoothing; self.size = size; self.clickEffect = clickEffect; self.visible = visible
        self.hideWhenIdle = hideWhenIdle
    }
}

/// The output format the project is edited and exported in: the stage shows this aspect.
public struct OutputSetOp: OpPayload {
    public var aspect: String?
    public var codec: String?
    public var fps: Double?
    /// The aspects one export writes (the stage aspect is separate).
    public var exportAspects: [String]?
    static let opName = "output.set"
    static let keys: Set<String> = ["aspect", "codec", "fps", "exportAspects"]
    public init(aspect: String? = nil, codec: String? = nil, fps: Double? = nil, exportAspects: [String]? = nil) {
        self.aspect = aspect; self.codec = codec; self.fps = fps; self.exportAspects = exportAspects
    }
}

public struct ShadowPatch: Codable, Equatable, Sendable {
    public var radius: Double?
    public var opacity: Double?
    public var offsetY: Double?
    public init(radius: Double? = nil, opacity: Double? = nil, offsetY: Double? = nil) {
        self.radius = radius; self.opacity = opacity; self.offsetY = offsetY
    }
}

public struct StyleSetOp: OpPayload {
    public var background: Background?
    public var padding: Double?
    public var cornerRadius: Double?
    public var shadow: ShadowPatch?
    /// With `padding`: write that aspect's padding. Without it, `padding` goes to the stage aspect's entry when it
    /// is 3:4 or already has one, else to the shared value.
    public var aspect: String?
    static let opName = "style.set"
    static let keys: Set<String> = ["background", "padding", "cornerRadius", "shadow", "aspect"]
    public init(background: Background? = nil, padding: Double? = nil, cornerRadius: Double? = nil, shadow: ShadowPatch? = nil,
                aspect: String? = nil) {
        self.background = background; self.padding = padding; self.cornerRadius = cornerRadius; self.shadow = shadow
        self.aspect = aspect
    }
}

public struct AudioPatch: Codable, Equatable, Sendable {
    /// Gain in dB (-60 to 12).
    public var gain: Double?
    public var muted: Bool?
    public init(gain: Double? = nil, muted: Bool? = nil) { self.gain = gain; self.muted = muted }
}

public struct AudioSetOp: OpPayload {
    public var mic: AudioPatch?
    public var system: AudioPatch?
    static let opName = "audio.set"
    static let keys: Set<String> = ["mic", "system"]
    public init(mic: AudioPatch? = nil, system: AudioPatch? = nil) { self.mic = mic; self.system = system }
}

/// Replaces a core media track (`screen`, `camera`, `mic`, `system`) over a slot range using an already-imported `MediaAsset`.
public struct TrackReplaceOp: OpPayload {
    public var track: TrackKind
    public var assetId: String
    /// Slot start (nil with `end == nil` replaces the whole track `0...sourceDuration`).
    public var start: Double?
    /// Slot end.
    public var end: Double?
    /// If true, `start` and `end` are source times; otherwise timeline times.
    public var source: Bool?
    /// Optional subrange start inside the asset (seconds, default 0).
    public var sourceStart: Double?
    /// Optional subrange end inside the asset (seconds, default asset.duration).
    public var sourceEnd: Double?
    /// Fit mode (`speed`, `trim`, `hold`). Defaults to `speed`.
    public var fit: FitMode?
    static let opName = "track.replace"
    static let keys: Set<String> = ["track", "assetId", "start", "end", "source", "sourceStart", "sourceEnd", "fit"]
    public init(
        track: TrackKind,
        assetId: String,
        start: Double? = nil,
        end: Double? = nil,
        source: Bool? = nil,
        sourceStart: Double? = nil,
        sourceEnd: Double? = nil,
        fit: FitMode? = nil
    ) {
        self.track = track
        self.assetId = assetId
        self.start = start
        self.end = end
        self.source = source
        self.sourceStart = sourceStart
        self.sourceEnd = sourceEnd
        self.fit = fit
    }
}

public struct TrackRevertOp: OpPayload {
    public var id: String
    static let opName = "track.revert"
    static let keys: Set<String> = ["id"]
    public init(id: String) { self.id = id }
}

public struct TrackClearOp: OpPayload {
    public var track: TrackKind
    static let opName = "track.clear"
    static let keys: Set<String> = ["track"]
    public init(track: TrackKind) { self.track = track }
}

// MARK: - EditOp

/// One edit operation. Decoded from `{ "op": "edit.split", ... }` as used in `laochen apply` files.
public enum EditOp: Decodable, Equatable, Sendable {
    case split(SplitOp)
    case deleteRange(DeleteRangeOp)
    case trim(TrimOp)
    case speed(SpeedOp)
    case zoomAdd(ZoomAddOp)
    case zoomUpdate(ZoomUpdateOp)
    case zoomRemove(ZoomRemoveOp)
    case tiltAdd(TiltAddOp)
    case tiltUpdate(TiltUpdateOp)
    case tiltRemove(TiltRemoveOp)
    case maskAdd(MaskAddOp)
    case maskUpdate(MaskUpdateOp)
    case maskRemove(MaskRemoveOp)
    case cameraAdd(CameraAddOp)
    case cameraUpdate(CameraUpdateOp)
    case cameraRemove(CameraRemoveOp)
    case cameraSet(CameraSetOp)
    case cursorSet(CursorSetOp)
    case styleSet(StyleSetOp)
    case audioSet(AudioSetOp)
    case outputSet(OutputSetOp)
    case trackReplace(TrackReplaceOp)
    case trackRevert(TrackRevertOp)
    case trackClear(TrackClearOp)

    public static let knownNames: [String] = [
        SplitOp.opName, DeleteRangeOp.opName, TrimOp.opName, SpeedOp.opName,
        ZoomAddOp.opName, ZoomUpdateOp.opName, ZoomRemoveOp.opName,
        TiltAddOp.opName, TiltUpdateOp.opName, TiltRemoveOp.opName,
        MaskAddOp.opName, MaskUpdateOp.opName, MaskRemoveOp.opName,
        CameraAddOp.opName, CameraUpdateOp.opName, CameraRemoveOp.opName, CameraSetOp.opName,
        CursorSetOp.opName, StyleSetOp.opName, AudioSetOp.opName, OutputSetOp.opName,
        TrackReplaceOp.opName, TrackRevertOp.opName, TrackClearOp.opName,
    ]

    public var name: String {
        switch self {
        case .split: SplitOp.opName
        case .deleteRange: DeleteRangeOp.opName
        case .trim: TrimOp.opName
        case .speed: SpeedOp.opName
        case .zoomAdd: ZoomAddOp.opName
        case .zoomUpdate: ZoomUpdateOp.opName
        case .zoomRemove: ZoomRemoveOp.opName
        case .tiltAdd: TiltAddOp.opName
        case .tiltUpdate: TiltUpdateOp.opName
        case .tiltRemove: TiltRemoveOp.opName
        case .maskAdd: MaskAddOp.opName
        case .maskUpdate: MaskUpdateOp.opName
        case .maskRemove: MaskRemoveOp.opName
        case .cameraAdd: CameraAddOp.opName
        case .cameraUpdate: CameraUpdateOp.opName
        case .cameraRemove: CameraRemoveOp.opName
        case .cameraSet: CameraSetOp.opName
        case .cursorSet: CursorSetOp.opName
        case .styleSet: StyleSetOp.opName
        case .audioSet: AudioSetOp.opName
        case .outputSet: OutputSetOp.opName
        case .trackReplace: TrackReplaceOp.opName
        case .trackRevert: TrackRevertOp.opName
        case .trackClear: TrackClearOp.opName
        }
    }

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ s: String) { stringValue = s }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        guard let name = try c.decodeIfPresent(String.self, forKey: AnyKey("op")) else {
            throw LaochenError(.invalidOp, "Missing \"op\" field.", hint: "Known ops: \(Self.knownNames.joined(separator: ", ")).")
        }
        func payload<P: OpPayload>(_: P.Type) throws -> P {
            let unknown = Set(c.allKeys.map(\.stringValue)).subtracting(P.keys).subtracting(["op"])
            if let key = unknown.sorted().first {
                throw LaochenError(.invalidOp, "Unknown field \"\(key)\" for \(name).",
                                   hint: "\(name) accepts: \(P.keys.sorted().joined(separator: ", ")).")
            }
            return try P(from: decoder)
        }
        switch name {
        case SplitOp.opName: self = .split(try payload(SplitOp.self))
        case DeleteRangeOp.opName: self = .deleteRange(try payload(DeleteRangeOp.self))
        case TrimOp.opName: self = .trim(try payload(TrimOp.self))
        case SpeedOp.opName: self = .speed(try payload(SpeedOp.self))
        case ZoomAddOp.opName: self = .zoomAdd(try payload(ZoomAddOp.self))
        case ZoomUpdateOp.opName: self = .zoomUpdate(try payload(ZoomUpdateOp.self))
        case ZoomRemoveOp.opName: self = .zoomRemove(try payload(ZoomRemoveOp.self))
        case TiltAddOp.opName: self = .tiltAdd(try payload(TiltAddOp.self))
        case TiltUpdateOp.opName: self = .tiltUpdate(try payload(TiltUpdateOp.self))
        case TiltRemoveOp.opName: self = .tiltRemove(try payload(TiltRemoveOp.self))
        case MaskAddOp.opName: self = .maskAdd(try payload(MaskAddOp.self))
        case MaskUpdateOp.opName: self = .maskUpdate(try payload(MaskUpdateOp.self))
        case MaskRemoveOp.opName: self = .maskRemove(try payload(MaskRemoveOp.self))
        case CameraAddOp.opName: self = .cameraAdd(try payload(CameraAddOp.self))
        case CameraUpdateOp.opName: self = .cameraUpdate(try payload(CameraUpdateOp.self))
        case CameraRemoveOp.opName: self = .cameraRemove(try payload(CameraRemoveOp.self))
        case CameraSetOp.opName: self = .cameraSet(try payload(CameraSetOp.self))
        case CursorSetOp.opName: self = .cursorSet(try payload(CursorSetOp.self))
        case StyleSetOp.opName: self = .styleSet(try payload(StyleSetOp.self))
        case AudioSetOp.opName: self = .audioSet(try payload(AudioSetOp.self))
        case OutputSetOp.opName: self = .outputSet(try payload(OutputSetOp.self))
        case TrackReplaceOp.opName: self = .trackReplace(try payload(TrackReplaceOp.self))
        case TrackRevertOp.opName: self = .trackRevert(try payload(TrackRevertOp.self))
        case TrackClearOp.opName: self = .trackClear(try payload(TrackClearOp.self))
        default:
            throw LaochenError(.invalidOp, "Unknown op \"\(name)\".", hint: "Known ops: \(Self.knownNames.joined(separator: ", ")).")
        }
    }

    /// Decodes an `ops` array, turning decoding failures into `invalid_op` errors that name the op index.
    public static func decodeList(from data: Data) throws -> [EditOp] {
        struct Wrapper: Decodable {
            let ops: [Slot]
            struct Slot: Decodable {
                let result: Result<EditOp, LaochenError>
                init(from decoder: Decoder) throws {
                    do { result = .success(try EditOp(from: decoder)) }
                    catch let e as LaochenError { result = .failure(e) }
                    catch let e as DecodingError { result = .failure(LaochenError(.invalidOp, describe(e))) }
                }
            }
        }
        let wrapper: Wrapper
        do { wrapper = try JSONDecoder().decode(Wrapper.self, from: data) }
        catch let e as DecodingError { throw LaochenError(.invalidOp, describe(e)) }
        return try wrapper.ops.enumerated().map { index, slot in
            switch slot.result {
            case .success(let op): return op
            case .failure(let e): throw e.prefixed("ops[\(index)]")
            }
        }
    }
}

func describe(_ error: DecodingError) -> String {
    func path(_ ctx: DecodingError.Context) -> String {
        let p = ctx.codingPath.map(\.stringValue).filter { !$0.hasPrefix("Index ") }.joined(separator: ".")
        return p.isEmpty ? "" : " (field \"\(p)\")"
    }
    switch error {
    case .keyNotFound(let key, _): return "Missing required field \"\(key.stringValue)\"."
    case .typeMismatch(_, let ctx): return "Wrong type\(path(ctx)): \(ctx.debugDescription)"
    case .valueNotFound(_, let ctx): return "Missing value\(path(ctx))."
    case .dataCorrupted(let ctx): return "Invalid JSON\(path(ctx)): \(ctx.debugDescription)"
    @unknown default: return "Invalid input."
    }
}
