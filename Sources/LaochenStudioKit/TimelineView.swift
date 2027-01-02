import AppKit
import LaochenCore
import SwiftUI

struct TimelineActions {
    var seek: (Double) -> Void = { _ in }
    var selectZoom: (String?) -> Void = { _ in }
    var resizeChanged: (String, ZoomEdge, Double) -> Void = { _, _, _ in }
    var resizeEnded: (String, ZoomEdge, Double) -> Void = { _, _, _ in }
    var selectClip: (String?) -> Void = { _ in }
    var clipResizeChanged: (String, ResizeEdge, Double) -> Void = { _, _, _ in }
    var clipResizeEnded: (String, ResizeEdge, Double) -> Void = { _, _, _ in }
    var selectRange: (ClosedRange<Double>?) -> Void = { _ in }
    var selectTilt: (String?) -> Void = { _ in }
    var tiltResizeChanged: (String, ZoomEdge, Double) -> Void = { _, _, _ in }
    var tiltResizeEnded: (String, ZoomEdge, Double) -> Void = { _, _, _ in }
    /// A click or drag on the empty zoom lane: add a zoom over this timeline range.
    var addZoom: (ClosedRange<Double>) -> Void = { _ in }
    /// Dragging a segment's body: it should start at this timeline time.
    var moveChanged: (String, Double) -> Void = { _, _ in }
    var moveEnded: (String, Double) -> Void = { _, _ in }
    /// A click or drag on the empty 3D tilt lane: add a 3D tilt segment over this timeline range.
    var addTilt: (ClosedRange<Double>) -> Void = { _ in }
    var speedUpIdle: (Int) -> Void = { _ in }
    var normalSpeed: (String) -> Void = { _ in }
    /// The pointer hovers the timeline while paused: preview this time on the stage (nil: back to the playhead).
    var skim: (Double?) -> Void = { _ in }
    var removeZoom: (String) -> Void = { _ in }
    var removeTilt: (String) -> Void = { _ in }
    var deleteSelection: () -> Void = {}
    var split: () -> Void = {}
    var trimLeft: () -> Void = {}
    var trimRight: () -> Void = {}
    var copyEffect: () -> Void = {}
    var pasteEffect: () -> Void = {}
    var duplicateEffect: () -> Void = {}
    var canCutEffect: () -> Bool = { false }
    var canPasteEffect: () -> Bool = { false }
    var canDuplicateEffect: () -> Bool = { false }
    var togglePlay: () -> Void = {}
    /// Dragging a 3D tilt segment's body: it should start at this timeline time.
    var tiltMoveChanged: (String, Double) -> Void = { _, _ in }
    var tiltMoveEnded: (String, Double) -> Void = { _, _ in }
    // Privacy mask lane (Track 4): overlaps allowed.
    var selectMask: (String?) -> Void = { _ in }
    var maskResizeChanged: (String, ZoomEdge, Double) -> Void = { _, _, _ in }
    var maskResizeEnded: (String, ZoomEdge, Double) -> Void = { _, _, _ in }
    var maskMoveChanged: (String, Double) -> Void = { _, _ in }
    var maskMoveEnded: (String, Double) -> Void = { _, _ in }
    var addMask: (ClosedRange<Double>) -> Void = { _ in }
    var setMaskStyle: (String, MaskStyle) -> Void = { _, _ in }
    var removeMask: (String) -> Void = { _ in }
    // The camera lane behaves like the zoom lane.
    var selectCamera: (String?) -> Void = { _ in }
    var cameraResizeChanged: (String, ZoomEdge, Double) -> Void = { _, _, _ in }
    var cameraResizeEnded: (String, ZoomEdge, Double) -> Void = { _, _, _ in }
    var cameraMoveChanged: (String, Double) -> Void = { _, _ in }
    var cameraMoveEnded: (String, Double) -> Void = { _, _ in }
    var addCamera: (ClosedRange<Double>) -> Void = { _ in }
    var setCameraMode: (String, CameraMode) -> Void = { _, _ in }
    var removeCamera: (String) -> Void = { _ in }
    var replaceTrack: (TrackKind, Double?, Double?, Bool) -> Void = { _, _, _, _ in }
    var revertTrackOverride: (String) -> Void = { _ in }
    /// The pointer zoomed the timeline (pinch, Command-scroll): the new `TimelineViewport.zoom`.
    var zoomChanged: (Double) -> Void = { _ in }
}

/// The timeline, drawn with Core Graphics. One view: rows of clips, zoom segments, tilt keyframes and click
/// markers, two waveforms, and a playhead pill on its own layer. Layout and hit-testing live in `TimelineMath`.
final class TimelineCanvasView: NSView {
    var scene = TimelineScene(duration: 0, clips: [], cuts: [], zooms: [], tilts: [], clicks: [], keys: []) {
        didSet {
            guard scene != oldValue else { return }
            viewport.duration = scene.duration
            viewport.clamp()
            // Dragging a segment or keyframe changes only the lanes: leave the filmstrip, ruler and waveforms alone.
            var rest = scene, before = oldValue
            rest.zooms = []; rest.tilts = []; rest.masks = []; rest.cameras = []
            before.zooms = []; before.tilts = []; before.masks = []; before.cameras = []
            if rest == before { setNeedsDisplay(lanesRect) } else { needsDisplay = true }
        }
    }
    var selection = TimelineSelection() { didSet { if selection != oldValue { needsDisplay = true } } }
    var selectedZoomId: String? { didSet { if selectedZoomId != oldValue { needsDisplay = true } } }
    var selectedTiltId: String? { didSet { if selectedTiltId != oldValue { needsDisplay = true } } }
    var selectedMaskId: String? { didSet { if selectedMaskId != oldValue { needsDisplay = true } } }
    var selectedCameraId: String? { didSet { if selectedCameraId != oldValue { needsDisplay = true } } }
    // SwiftUI sets these on every update: redraw only when they really change.
    var micPeaks: WaveformPeaks? { didSet { if micPeaks != oldValue { needsDisplay = true } } }
    var systemPeaks: WaveformPeaks? { didSet { if systemPeaks != oldValue { needsDisplay = true } } }
    var hasMic = false { didSet { if hasMic != oldValue { needsDisplay = true } } }
    var hasSystem = false { didSet { if hasSystem != oldValue { needsDisplay = true } } }
    /// The playhead source, read by the view's own display link: playback never goes through SwiftUI, so a playing
    /// editor does not re-run its views 60 times a second.
    var clock: (() -> (time: Double, playing: Bool))?
    /// `screen.mov` and its width / height, for the filmstrip on the video track.
    var video: (url: URL, aspect: Double)? {
        didSet {
            guard video?.url != oldValue?.url || video?.aspect != oldValue?.aspect else { return }
            filmstrip = video.map { Filmstrip(url: $0.url, thumbnailHeight: CGFloat(TimelineMetrics.filmH) * 2) }
            filmstrip?.onUpdate = { [weak self] in self?.setNeedsDisplay(self?.clipRowRect ?? .zero) }
            needsDisplay = true
        }
    }
    private var filmstrip: Filmstrip?
    private var clipRowRect: CGRect { CGRect(x: 0, y: TimelineMetrics.clipY - 2, width: bounds.width, height: TimelineMetrics.clipH + 4) }
    var isPlaying = false {
        didSet { if isPlaying && !oldValue { clearHover() } }
    }
    var actions = TimelineActions()
    private(set) var viewport = TimelineViewport(width: 800, duration: 0)

    var playhead = 0.0 {
        didSet {
            guard playhead != oldValue else { return }
            if isPlaying && mode == .idle {
                let before = viewport.scrollX
                viewport.reveal(playhead)
                if viewport.scrollX != before { needsDisplay = true }
            }
            positionPlayhead()
        }
    }

    private enum Mode: Equatable {
        case idle
        case scrub
        case resize(String, ZoomEdge)
        case clipResize(String, ResizeEdge, Double)
        /// Pressed on a clip or empty space; becomes `scrub` past the drag slop, else it was a click (seek/select).
        case pendingScrub(startTime: Double, startX: Double)
        /// Pressed on a zoom body; becomes `move` past the drag slop, else it was a click (select).
        case pendingMove(String, grab: Double, startX: Double)
        case move(String, grab: Double)
        /// Pressed on the empty zoom lane; a click adds a default zoom, a drag draws one.
        case pendingCreate(startTime: Double, startX: Double)
        case create(startTime: Double)
        case tiltResize(String, ZoomEdge)
        case pendingTiltMove(String, grab: Double, startX: Double)
        case tiltMove(String, grab: Double)
        case pendingTiltCreate(startTime: Double, startX: Double)
        case tiltCreate(startTime: Double)
        case maskResize(String, ZoomEdge)
        case pendingMaskMove(String, grab: Double, startX: Double)
        case maskMove(String, grab: Double)
        case pendingMaskCreate(startTime: Double, startX: Double)
        case maskCreate(startTime: Double)
        case cameraResize(String, ZoomEdge)
        case pendingCameraMove(String, grab: Double, startX: Double)
        case cameraMove(String, grab: Double)
        case pendingCameraCreate(startTime: Double, startX: Double)
        case cameraCreate(startTime: Double)
    }
    /// Snapshot tool only: pointer states that need a real mouse otherwise (hover dot, a zoom being drawn, a snap guide).
    struct SnapshotPose { var dot: Double?; var draft: ClosedRange<Double>?; var guide: Double?; var hover: String? }
    static var snapshotPose: SnapshotPose?

    private var mode = Mode.idle
    enum Lane: Equatable { case zoom, tilt, mask, camera }
    /// Hovering free space on the zoom, tilt, mask or camera lane shows a dot where a new segment would start; pressing there
    /// and dragging draws one. Nothing is added by a plain click.
    private var hoverDot: (lane: Lane, time: Double)? {
        didSet { if hoverDot?.lane != oldValue?.lane || hoverDot?.time != oldValue?.time { setNeedsDisplay(lanesRect) } }
    }
    /// The zoom being drawn by a drag.
    private var ghostZoom: ClosedRange<Double>? { didSet { if ghostZoom != oldValue { setNeedsDisplay(lanesRect) } } }
    /// The 3D tilt segment being drawn by a drag.
    private var ghostTilt: ClosedRange<Double>? { didSet { if ghostTilt != oldValue { setNeedsDisplay(lanesRect) } } }
    /// The privacy mask being drawn by a drag.
    private var ghostMask: ClosedRange<Double>? { didSet { if ghostMask != oldValue { setNeedsDisplay(lanesRect) } } }
    /// The camera segment being drawn by a drag.
    private var ghostCamera: ClosedRange<Double>? { didSet { if ghostCamera != oldValue { setNeedsDisplay(lanesRect) } } }
    /// The time an edge snapped to during a drag, drawn as a guide line.
    private var snapGuide: Double? { didSet { if snapGuide != oldValue { positionGuide() } } }
    /// The segment under the pointer: a little stronger, with its grips showing.
    private var hoverSegment: String? { didSet { if hoverSegment != oldValue { setNeedsDisplay(lanesRect) } } }
    private var hoverClipId: String? {
        didSet { if hoverClipId != oldValue { setNeedsDisplay(CGRect(x: 0, y: CGFloat(TimelineMetrics.clipY) - 2, width: bounds.width, height: CGFloat(TimelineMetrics.clipH) + 4)) } }
    }
    private var lastClipResizeTime = 0.0
    private var clipResizeMoved = false
    /// The zoom lane down to the last visible auxiliary lane: what hover feedback redraws (not the filmstrip or the waveforms).
    private var lanesRect: CGRect {
        let bottom = scene.height - 4
        return CGRect(x: 0, y: TimelineMetrics.zoomY - 3, width: bounds.width, height: bottom - TimelineMetrics.zoomY + 3)
    }
    /// A camera, tilt or mask edge was pressed and then dragged (a plain press must not commit anything).
    private var cameraDragged = false
    private var tiltDragged = false
    private var maskDragged = false
    private var lastMoveStart = 0.0
    private var hoverBadge: TimelineHit? { didSet { if hoverBadge != oldValue { setNeedsDisplay(clipRowRect) } } }
    private var skimTime: Double? {
        didSet {
            guard skimTime != oldValue else { return }
            actions.skim(skimTime)
            positionSkim()
        }
    }

    private func positionSkim() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let t = skimTime {
            let x = CGFloat(viewport.x(t))
            skimLayer.isHidden = false
            skimLayer.frame = CGRect(x: x - 0.5, y: 22, width: 1, height: bounds.height - 26)
            // The time under the pointer, in a small tag on the ruler.
            let text = PlayheadClock.timecode(t)
            skimLabel.string = text
            let w = CGFloat(text.count) * 6.6 + 12
            skimLabel.frame = CGRect(x: min(max(x - w / 2, CGFloat(TimelineMetrics.gutter)), bounds.width - w - 4), y: 3, width: w, height: 17)
            skimLabel.isHidden = false
        } else {
            skimLayer.isHidden = true
            skimLabel.isHidden = true
        }
        CATransaction.commit()
    }

    private func positionGuide() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let t = snapGuide {
            guideLayer.isHidden = false
            guideLayer.frame = CGRect(x: viewport.x(t) - 0.5, y: 30, width: 1, height: bounds.height - 34)
        } else {
            guideLayer.isHidden = true
        }
        CATransaction.commit()
    }
    private var lastResizeTime = 0.0
    private let playheadLayer = CALayer()
    private let lineLayer = CALayer()
    private let pillLayer = CALayer()
    private let skimLayer = CALayer()
    private let skimLabel = CATextLayer()
    private let guideLayer = CALayer()
    /// Clips `playedImageLayer` (the played-color waveforms) at the playhead.
    private let playedClip = CALayer()
    private let playedImageLayer = CALayer()
    private var tracking: NSTrackingArea?
    private var link: CADisplayLink?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        buildPlayhead()
        setAccessibilityRole(.group)
        setAccessibilityLabel("时间轴")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Playhead layer

    private func buildPlayhead() {
        lineLayer.backgroundColor = Self.accent.cgColor
        lineLayer.cornerRadius = 0.75
        pillLayer.backgroundColor = Self.accent.cgColor
        pillLayer.cornerRadius = 3
        playheadLayer.addSublayer(lineLayer)
        playheadLayer.addSublayer(pillLayer)
        skimLayer.backgroundColor = Self.ink.withAlphaComponent(0.35).cgColor
        skimLayer.isHidden = true
        skimLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        skimLabel.fontSize = 10
        skimLabel.alignmentMode = .center
        skimLabel.foregroundColor = NSColor.white.cgColor
        skimLabel.backgroundColor = Self.ink.withAlphaComponent(0.78).cgColor
        skimLabel.cornerRadius = 4
        skimLabel.isHidden = true
        guideLayer.backgroundColor = Self.accent.withAlphaComponent(0.8).cgColor
        guideLayer.isHidden = true
        playedClip.masksToBounds = true
        playedClip.addSublayer(playedImageLayer)
        layer?.addSublayer(playedClip)
        layer?.addSublayer(skimLayer)
        layer?.addSublayer(guideLayer)
        layer?.addSublayer(playheadLayer)
        layer?.addSublayer(skimLabel)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard let window else { return }
        skimLabel.contentsScale = window.backingScaleFactor
        if let pose = Self.snapshotPose {
            hoverDot = pose.dot.map { (.zoom, $0) }
            ghostZoom = pose.draft
            snapGuide = pose.guide
            hoverSegment = pose.hover
        }
        let l = displayLink(target: self, selector: #selector(frameTick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        skimLabel.contentsScale = window?.backingScaleFactor ?? 2
    }

    @objc private func frameTick(_ l: CADisplayLink) { syncClock() }

    /// Pulls the playhead from the clock (display link, and once per SwiftUI update for snapshots).
    func syncClock() {
        guard let (t, playing) = clock?() else { return }
        if playing != isPlaying { isPlaying = playing }
        playhead = t
    }

    private func positionPlayhead() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let x = CGFloat(viewport.x(playhead))
        playheadLayer.frame = CGRect(x: x - 15, y: 0, width: 30, height: bounds.height)
        // Flipped view: layer y is from the top for sublayers of a flipped layer-backed view.
        // A small head above the ruler labels' baseline, so it never covers a time label for long.
        pillLayer.frame = CGRect(x: 10, y: 4, width: 10, height: 14)
        lineLayer.frame = CGRect(x: 14.25, y: 12, width: 1.5, height: bounds.height - 16)
        playheadLayer.isHidden = scene.duration <= 0 || x < CGFloat(TimelineMetrics.gutter) - 2 || x > bounds.width
        let wave = waveformRect
        let clipX = CGFloat(TimelineMetrics.gutter) - 4
        playedClip.frame = CGRect(x: clipX, y: wave.minY, width: max(0, min(x, bounds.width) - clipX), height: wave.height)
        playedImageLayer.frame = CGRect(x: wave.minX - clipX, y: 0, width: wave.width, height: wave.height)
        CATransaction.commit()
    }

    /// Zoom set from outside (the slider over the timeline), anchored at the playhead.
    func setZoom(_ zoom: Double) {
        guard abs(zoom - viewport.zoom) > 1e-6 else { return }
        let anchor = min(max(viewport.x(playhead), TimelineMetrics.gutter), Double(bounds.width) - TimelineMetrics.rightInset)
        viewport.zoom(by: zoom / viewport.zoom, anchorX: anchor)
        needsDisplay = true
        positionPlayhead()
        positionSkim()
        positionGuide()
    }

    override func layout() {
        super.layout()
        viewport.width = bounds.width
        viewport.clamp()
        positionPlayhead()
        positionGuide()
        positionSkim()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    // MARK: Colors

    private static func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
    }
    private static let ink = rgb(0x1D1D1F)
    private static let accent = rgb(0x007AFF)
    private static let muted = rgb(0x5E5E63)
    /// Zoom segments (system purple) and their label ink.
    private static let zoom = rgb(0xAF52DE)
    private static let zoomInk = rgb(0x8E3DB8)
    /// 3D tilt segments (calm teal) and their label ink.
    private static let tilt = rgb(0x0D8A8A)
    private static let tiltInk = rgb(0x0B6B6B)
    /// Privacy masks (warm amber) and their label ink.
    private static let mask = rgb(0xA37551)
    private static let maskInk = rgb(0x79583F)
    /// Empty lanes and the clip's wave strip.
    private static let lane = rgb(0xF0F4F9)
    private static let clipFill = rgb(0xE9EEF6)

    /// The wave strip of the video row, across the whole width.
    private var waveformRect: CGRect {
        let w = TimelineScene.waveRect
        return CGRect(x: TimelineMetrics.gutter, y: w.y, width: bounds.width, height: w.h)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let v = viewport
        if dirtyRect.minX < CGFloat(TimelineMetrics.gutter) { drawGutter() }
        ctx.saveGState()
        ctx.clip(to: CGRect(x: TimelineMetrics.gutter - 4, y: 0, width: bounds.width - TimelineMetrics.gutter + 4 - 8, height: bounds.height))
        if dirtyRect.minY < CGFloat(TimelineMetrics.clipY) { drawRuler(ctx, v) }
        // Playback dirties only the waveform rows: skip the filmstrip (the costly part) when it is not touched.
        if dirtyRect.intersects(clipRowRect.insetBy(dx: 0, dy: -2)) {
            drawClips(ctx, v)
        }
        drawLanes(ctx, v)
        drawZooms(ctx, v)
        for aux in scene.orderedVisibleAuxTracks {
            switch aux {
            case .tilt: drawTilts(ctx, v)
            case .mask: drawMasks(ctx, v)
            case .camera: drawCameras(ctx, v)
            }
        }
        drawGhosts(ctx, v)
        drawMarkers(ctx, v)
        if dirtyRect.intersects(waveformRect) {
            drawWaveforms(ctx, v, played: false)
            renderPlayedWaveforms()
        }
        ctx.restoreGState()
    }

    /// The mixed mic + system waveform in each clip's wave strip: the unplayed look in the view, the played look
    /// into `playedLayer`.
    private func drawWaveforms(_ ctx: CGContext, _ v: TimelineViewport, played: Bool) {
        drawWaveform(ctx, v, color: Self.ink.withAlphaComponent(played ? 0.55 : 0.2))
    }

    /// The played part of the waveforms is an image in a layer clipped at the playhead, so playback moves a layer
    /// edge instead of redrawing the timeline every frame.
    private func renderPlayedWaveforms() {
        let rect = waveformRect
        let scale = window?.backingScaleFactor ?? 2
        let w = Int((rect.width * scale).rounded(.up)), h = Int((rect.height * scale).rounded(.up))
        guard w > 0, h > 0, hasMic || hasSystem,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            playedImageLayer.contents = nil
            return
        }
        // View coordinates (y down) inside the bitmap.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
        ctx.clip(to: CGRect(x: TimelineMetrics.gutter - 4, y: rect.minY, width: bounds.width - TimelineMetrics.gutter + 4 - 8, height: rect.height))
        drawWaveforms(ctx, viewport, played: true)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playedImageLayer.contents = ctx.makeImage()
        playedImageLayer.contentsScale = scale
        CATransaction.commit()
        positionPlayhead()
    }

    /// Tinted SF Symbols rasterized once (at 2x) per name, size and color: drawing a symbol image re-runs font
    /// rendering every time, which made each timeline redraw expensive.
    private static var symbolCache: [String: (image: CGImage, size: CGSize)] = [:]

    private func symbol(_ name: String, size: CGFloat, color: NSColor) -> (image: CGImage, size: CGSize)? {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        let key = "\(name)|\(size)|\(rgb.redComponent)|\(rgb.greenComponent)|\(rgb.blueComponent)|\(rgb.alphaComponent)"
        if let hit = Self.symbolCache[key] { return hit }
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .medium)) else { return nil }
        let scale: CGFloat = 2
        let w = Int((base.size.width * scale).rounded(.up)), h = Int((base.size.height * scale).rounded(.up))
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ns
        let rect = CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h))
        base.draw(in: rect)
        color.set()
        rect.fill(using: .sourceIn)
        NSGraphicsContext.restoreGraphicsState()
        guard let image = ctx.makeImage() else { return nil }
        let entry = (image, base.size)
        Self.symbolCache[key] = entry
        return entry
    }

    /// The timeline's few text styles.
    enum TextStyle: Hashable {
        case ruler, badge, mono, label, small, header
        var font: NSFont {
            switch self {
            case .header: .systemFont(ofSize: 12, weight: .medium)
            case .ruler: .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
            case .badge: .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
            case .mono: .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
            case .label: .systemFont(ofSize: 10.5, weight: .medium)
            case .small: .systemFont(ofSize: 10.5, weight: .regular)
            }
        }
    }

    /// Labels rasterized once (at 2x) per text, style and color: typesetting every label on every redraw was the
    /// main cost of a timeline redraw while dragging.
    private static var textCache: [String: (image: CGImage, size: CGSize)] = [:]

    private func text(_ string: String, _ style: TextStyle, _ color: NSColor) -> (image: CGImage, size: CGSize)? {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        let key = "\(string)|\(style)|\(rgb.redComponent)|\(rgb.greenComponent)|\(rgb.blueComponent)|\(rgb.alphaComponent)"
        if let hit = Self.textCache[key] { return hit }
        let attrs: [NSAttributedString.Key: Any] = [.font: style.font, .foregroundColor: color]
        let size = (string as NSString).size(withAttributes: attrs)
        let scale: CGFloat = 2
        let w = Int((size.width * scale).rounded(.up)), h = Int((size.height * scale).rounded(.up))
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        (string as NSString).draw(at: .zero, withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
        guard let image = ctx.makeImage() else { return nil }
        if Self.textCache.count > 800 { Self.textCache.removeAll() }
        let entry = (image, size)
        Self.textCache[key] = entry
        return entry
    }

    /// Draws a label with its top-left at `origin`; returns its size.
    @discardableResult
    private func drawText(_ string: String, _ style: TextStyle, _ color: NSColor, at origin: CGPoint) -> CGSize {
        guard let t = text(string, style, color), let ctx = NSGraphicsContext.current?.cgContext else { return .zero }
        drawFlipped(t.image, in: CGRect(origin: origin, size: t.size), ctx: ctx)
        return t.size
    }

    private func textSize(_ string: String, _ style: TextStyle, _ color: NSColor) -> CGSize {
        text(string, style, color)?.size ?? .zero
    }

    private func drawIcon(_ name: String, centerY: CGFloat, centerX: CGFloat, size: CGFloat, color: NSColor) {
        guard let img = symbol(name, size: size, color: color), let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = CGRect(x: centerX - img.size.width / 2, y: centerY - img.size.height / 2, width: img.size.width, height: img.size.height)
        drawFlipped(img.image, in: r, ctx: ctx)
    }

    /// Track headers: icon, name and how many items the lane holds.
    private func drawGutter() {
        var rows: [(icon: String, name: String, count: Int?, y: CGFloat)] = [
            ("film", "视频", nil, CGFloat(TimelineMetrics.clipY + TimelineMetrics.clipH / 2)),
            ("plus.magnifyingglass", "缩放", scene.zooms.count, CGFloat(TimelineMetrics.zoomY + TimelineMetrics.zoomH / 2)),
        ]
        for aux in scene.orderedVisibleAuxTracks {
            guard let rowY = scene.auxRowY(for: aux) else { continue }
            let cy = CGFloat(rowY + TimelineMetrics.auxH / 2)
            switch aux {
            case .tilt: rows.append(("cube", "3D 倾斜", scene.tilts.count, cy))
            case .mask: rows.append(("eye.slash", "打码", scene.masks.count, cy))
            case .camera: rows.append(("video", "摄像头", scene.cameras.count, cy))
            }
        }
        for row in rows {
            drawIcon(row.icon, centerY: row.y, centerX: 26, size: 12, color: Self.muted)
            let size = drawText(row.name, .header, Self.ink, at: CGPoint(x: 40, y: row.y - textSize(row.name, .header, Self.ink).height / 2))
            if let n = row.count, n > 0 {
                let label = "\(n)"
                drawText(label, .header, Self.muted.withAlphaComponent(0.8),
                         at: CGPoint(x: 40 + size.width + 5, y: row.y - textSize(label, .header, Self.muted).height / 2))
            }
        }
    }

    private func drawRuler(_ ctx: CGContext, _ v: TimelineViewport) {
        guard v.duration > 0 else { return }
        let steps: [Double] = [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800]
        let step = steps.first { $0 * v.pps >= 76 } ?? 3600
        let first = (v.time(forX: TimelineMetrics.gutter) / step).rounded(.down) * step
        let color = Self.muted.withAlphaComponent(0.8)
        var t = max(0, first)
        while v.x(t) < bounds.width {
            if t <= v.duration + 1e-6 {
                let x = CGFloat(v.x(t))
                let m = Int(t) / 60, s = t - Double(m * 60)
                let text = step < 1 ? String(format: "%d:%04.1f", m, s) : String(format: "%d:%02d", m, Int(s.rounded()))
                drawText(text, .ruler, color, at: CGPoint(x: max(x - 12, CGFloat(TimelineMetrics.gutter)), y: CGFloat(TimelineMetrics.rulerY) + 6))
            }
            t += step
        }
    }

    private func roundedPath(_ r: CGRect, radius: CGFloat? = nil) -> CGPath {
        CGPath(roundedRect: r, cornerWidth: min(radius ?? r.height / 2, r.width / 2), cornerHeight: min(radius ?? r.height / 2, r.height / 2), transform: nil)
    }

    private func drawClips(_ ctx: CGContext, _ v: TimelineViewport) {
        let y = CGFloat(TimelineMetrics.clipY), h = CGFloat(TimelineMetrics.clipH), filmH = CGFloat(TimelineMetrics.filmH)
        for c in scene.clips {
            let x0 = CGFloat(v.x(c.start)) + 1, x1 = CGFloat(v.x(c.end)) - 1
            guard x1 > x0, x1 > 0, x0 < bounds.width else { continue }
            let rect = CGRect(x: x0, y: y, width: x1 - x0, height: h)
            let path = roundedPath(rect, radius: 10)
            ctx.saveGState()
            // The clip body; its bottom is the wave strip.
            ctx.addPath(path); ctx.clip()
            ctx.setFillColor(Self.clipFill.cgColor)
            ctx.fill(rect)
            let filmRect = CGRect(x: rect.minX, y: y, width: rect.width, height: filmH)
            if let film = filmstrip, let aspect = video?.aspect, aspect > 0 {
                ctx.setFillColor(Self.ink.withAlphaComponent(0.08).cgColor)
                ctx.fill(filmRect)
                let tiles = TimelineScene.filmTiles(clip: c, viewport: v, tileWidth: Double(filmH) * aspect,
                                                    visibleX: Double(TimelineMetrics.gutter - 4)...Double(bounds.width))
                film.request(tiles.map(\.sourceMillis))
                for tile in tiles {
                    guard let img = film.image(for: tile.sourceMillis) else { continue }
                    drawFlipped(img, in: CGRect(x: CGFloat(tile.x0), y: y, width: filmH * CGFloat(aspect), height: filmH), ctx: ctx)
                }
                if c.isSpedUp {
                    // A faster clip reads as washed out and striped, with its speed on a small label.
                    ctx.setFillColor(NSColor.white.withAlphaComponent(0.55).cgColor)
                    ctx.fill(rect)
                    ctx.setStrokeColor(Self.ink.withAlphaComponent(0.08).cgColor)
                    ctx.setLineWidth(2)
                    var sx = rect.minX - h
                    while sx < rect.maxX + h {
                        ctx.move(to: CGPoint(x: sx, y: rect.maxY)); ctx.addLine(to: CGPoint(x: sx + h, y: rect.minY))
                        sx += 10
                    }
                    ctx.strokePath()
                }
            } else if c.isSpedUp {
                ctx.setFillColor(Self.ink.withAlphaComponent(0.03).cgColor)
                ctx.fill(rect)
                ctx.setStrokeColor(Self.ink.withAlphaComponent(0.07).cgColor)
                ctx.setLineWidth(2)
                var sx = rect.minX - h
                while sx < rect.maxX + h {
                    ctx.move(to: CGPoint(x: sx, y: rect.maxY)); ctx.addLine(to: CGPoint(x: sx + h, y: rect.minY))
                    sx += 10
                }
                ctx.strokePath()
            } else {
                ctx.setFillColor(Self.ink.withAlphaComponent(0.06).cgColor)
                ctx.fill(filmRect)
            }
            ctx.restoreGState()
            ctx.addPath(path)
            let selected = selection.clipId == c.id
            ctx.setStrokeColor((selected ? Self.accent : Self.ink.withAlphaComponent(0.06)).cgColor)
            ctx.setLineWidth(selected ? 2 : 1)
            ctx.strokePath()
            let resizing: Bool
            if case .clipResize(let activeId, _, _) = mode { resizing = activeId == c.id } else { resizing = false }
            if selected || hoverClipId == c.id || resizing {
                drawClipHandles(ctx, rect)
            }
            if c.isSpedUp, let pill = TimelineScene.badgeRect(x0: Double(x0), x1: Double(x1), width: TimelineScene.speedBadgeWidth) {
                let label = c.speed == c.speed.rounded() ? "\(Int(c.speed))×" : String(format: "%.1f×", c.speed)
                drawBadge(label, symbol: nil, in: pill, hot: hoverBadge == .speedBadge(c.id), ctx: ctx)
            }
        }
        // Subtle source badge for replaced screen intervals.
        for badge in scene.screenOverrides {
            for piece in badge.pieces {
                let x0 = CGFloat(v.x(piece.lowerBound)) + 1, x1 = CGFloat(v.x(piece.upperBound)) - 1
                guard x1 > x0 + 6, x1 > 0, x0 < bounds.width else { continue }
                let strip = CGRect(x: x0, y: y + 2, width: x1 - x0, height: 15)
                ctx.saveGState()
                ctx.addPath(roundedPath(strip, radius: 4))
                ctx.setFillColor(Self.accent.withAlphaComponent(0.78).cgColor)
                ctx.fillPath()
                if strip.width > 36 {
                    let fitTag = badge.fit == .speed ? "变速" : (badge.fit == .trim ? "裁切" : "定格")
                    let text = "\(badge.label) · \(fitTag)"
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: NSFont.systemFont(ofSize: 9.5, weight: .semibold),
                        .foregroundColor: NSColor.white,
                    ]
                    let clipped = strip.insetBy(dx: 5, dy: 0)
                    ctx.clip(to: clipped)
                    (text as NSString).draw(in: CGRect(x: clipped.minX, y: clipped.minY + 1, width: clipped.width, height: clipped.height), withAttributes: attrs)
                }
                ctx.restoreGState()
            }
        }
        // A cut leaves a small notch between the clips on either side of it.
        for t in scene.cuts {
            let x = CGFloat(v.x(t))
            ctx.setFillColor(Self.ink.withAlphaComponent(0.25).cgColor)
            ctx.fillEllipse(in: CGRect(x: x - 2, y: y + h + 4, width: 4, height: 4))
        }
    }

    /// Idle stretches: the frames dim, a hairline marks the stretch, and a badge offers to speed it up.
    private func drawIdle(_ ctx: CGContext, _ v: TimelineViewport) {
        let y = CGFloat(TimelineMetrics.clipY), h = CGFloat(TimelineMetrics.clipH)
        for (i, item) in scene.idle.enumerated() {
            let x0 = CGFloat(v.x(item.start)), x1 = CGFloat(v.x(item.end))
            guard x1 > x0 + 1, x1 > 0, x0 < bounds.width else { continue }
            let rect = CGRect(x: x0, y: y, width: x1 - x0, height: h)
            ctx.saveGState()
            ctx.addPath(roundedPath(CGRect(x: x0, y: y, width: x1 - x0, height: h), radius: 4))
            ctx.clip()
            ctx.setFillColor(NSColor.white.withAlphaComponent(0.5).cgColor)
            ctx.fill(rect)
            ctx.restoreGState()
            ctx.setFillColor(Self.ink.withAlphaComponent(0.35).cgColor)
            ctx.fill(CGRect(x: x0, y: y + h + 2, width: x1 - x0, height: 1.5))
            if let badge = TimelineScene.badgeRect(x0: Double(x0), x1: Double(x1), width: TimelineScene.idleBadgeWidth) {
                drawBadge(String(format: "%.1fs", item.end - item.start), symbol: "forward.fill", in: badge,
                          hot: hoverBadge == .idleBadge(i), ctx: ctx)
            }
        }
    }

    /// A small white label on the clip row; `hot` (hovered) turns it into the accent, inviting the click.
    private func drawBadge(_ text: String, symbol: String?, in r: CGRect, hot: Bool, ctx: CGContext) {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 2, color: NSColor.black.withAlphaComponent(0.15).cgColor)
        ctx.addPath(roundedPath(r, radius: 5))
        ctx.setFillColor((hot ? Self.accent : NSColor.white.withAlphaComponent(0.95)).cgColor)
        ctx.fillPath()
        ctx.restoreGState()
        let fg: NSColor = hot ? .white : Self.ink
        let size = textSize(text, .badge, fg)
        let iconW: CGFloat = symbol == nil ? 0 : 13
        let x = r.midX - (size.width + iconW) / 2
        if let symbol { drawIcon(symbol, centerY: r.midY, centerX: x + 5, size: 8, color: fg) }
        drawText(text, .badge, fg, at: CGPoint(x: x + iconW, y: r.midY - size.height / 2))
    }

    /// Draws an image the right way up in this flipped view.
    private func drawFlipped(_ img: CGImage, in r: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: 0, y: r.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .medium
        ctx.draw(img, in: CGRect(x: r.minX, y: 0, width: r.width, height: r.height))
        ctx.restoreGState()
    }

    /// The zoom, tilt (and camera) lanes as faint tracks, so an empty lane still reads as a place to draw on.
    private func drawLanes(_ ctx: CGContext, _ v: TimelineViewport) {
        guard v.duration > 0 else { return }
        let x0 = CGFloat(v.x(0)), x1 = CGFloat(v.x(v.duration))
        var lanes = [(TimelineMetrics.zoomY, TimelineMetrics.zoomH)]
        for aux in scene.orderedVisibleAuxTracks {
            if let rowY = scene.auxRowY(for: aux) {
                lanes.append((rowY, scene.auxHeight(for: aux)))
            }
        }
        ctx.setFillColor(Self.lane.cgColor)
        for (y, h) in lanes {
            ctx.addPath(roundedPath(CGRect(x: x0, y: CGFloat(y), width: x1 - x0, height: CGFloat(h)), radius: CGFloat(h) / 2))
            ctx.fillPath()
        }
    }

    /// Grab marks at a segment's ends (white on the selected one, accent while hovered).
    private func drawGrips(_ ctx: CGContext, _ rect: CGRect, start: Bool, end: Bool, color: NSColor) {
        guard rect.width >= 24 else { return }
        ctx.setFillColor(color.cgColor)
        var marks: [CGFloat] = []
        if start { marks.append(rect.minX + 4) }
        if end { marks.append(rect.maxX - 6) }
        for hx in marks {
            ctx.addPath(roundedPath(CGRect(x: hx, y: rect.midY - 5, width: 2, height: 10)))
            ctx.fillPath()
        }
    }

    private func drawClipHandles(_ ctx: CGContext, _ rect: CGRect) {
        guard rect.width >= 18 else { return }
        for x in [rect.minX + 4, rect.maxX - 9] {
            let pill = CGRect(x: x, y: rect.midY - 10, width: 5, height: 20)
            ctx.setFillColor(Self.accent.cgColor)
            ctx.addPath(roundedPath(pill, radius: 2.5))
            ctx.fillPath()
            ctx.setFillColor(NSColor.white.withAlphaComponent(0.85).cgColor)
            ctx.fill(CGRect(x: x + 2, y: pill.minY + 5, width: 1, height: 10))
        }
    }

    private func drawZooms(_ ctx: CGContext, _ v: TimelineViewport) {
        let y = CGFloat(TimelineMetrics.zoomY), h = CGFloat(TimelineMetrics.zoomH)
        for z in scene.zooms {
            let selected = z.id == selectedZoomId
            let hovered = !selected && z.id == hoverSegment
            for piece in z.pieces {
                let x0 = CGFloat(v.x(piece.lowerBound)), x1 = CGFloat(v.x(piece.upperBound))
                guard x1 > x0, x1 > 0, x0 < bounds.width else { continue }
                let rect = CGRect(x: x0, y: y, width: max(x1 - x0, 6), height: h)
                let path = roundedPath(rect)
                ctx.addPath(path)
                ctx.setFillColor((selected ? Self.zoom : Self.zoom.withAlphaComponent(hovered ? 0.24 : 0.16)).cgColor)
                ctx.fillPath()
                if !selected, z.origin == .auto {
                    ctx.addPath(path)
                    ctx.setStrokeColor(Self.zoom.withAlphaComponent(0.45).cgColor)
                    ctx.setLineWidth(1)
                    if z.origin == .auto { ctx.setLineDash(phase: 0, lengths: [4, 3]) }
                    ctx.strokePath()
                    ctx.setLineDash(phase: 0, lengths: [])
                }
                let fg: NSColor = selected ? .white : Self.zoomInk
                if rect.width >= 30 { drawIcon("plus.magnifyingglass", centerY: rect.midY, centerX: rect.minX + 16, size: 12, color: fg) }
                if rect.width >= 68 {
                    let label = String(format: "%.1f×", z.scale)
                    let size = textSize(label, .mono, fg)
                    drawText(label, .mono, fg, at: CGPoint(x: rect.minX + 28, y: rect.midY - size.height / 2))
                    if z.origin == .auto, rect.width >= 112 {
                        drawText("自动", .small, fg.withAlphaComponent(0.65), at: CGPoint(x: rect.minX + 34 + size.width, y: rect.midY - size.height / 2))
                    }
                }
                if selected || hovered {
                    drawGrips(ctx, rect, start: piece == z.pieces.first, end: piece == z.pieces.last,
                              color: selected ? NSColor.white.withAlphaComponent(0.85) : Self.zoomInk.withAlphaComponent(0.6))
                }
            }
        }
    }

    private func drawTilts(_ ctx: CGContext, _ v: TimelineViewport) {
        guard let rowY = scene.auxRowY(for: .tilt) else { return }
        let y = CGFloat(rowY), h = CGFloat(TimelineMetrics.auxH)
        for t in scene.tilts {
            let selected = t.id == selectedTiltId
            let hovered = !selected && t.id == hoverSegment
            for piece in t.pieces {
                let x0 = CGFloat(v.x(piece.lowerBound)), x1 = CGFloat(v.x(piece.upperBound))
                guard x1 > x0, x1 > 0, x0 < bounds.width else { continue }
                let rect = CGRect(x: x0, y: y, width: max(x1 - x0, 6), height: h)
                let path = roundedPath(rect)
                ctx.addPath(path)
                ctx.setFillColor((selected ? Self.tilt : Self.tilt.withAlphaComponent(hovered ? 0.24 : 0.14)).cgColor)
                ctx.fillPath()
                if !selected {
                    ctx.addPath(path)
                    ctx.setStrokeColor(Self.tilt.withAlphaComponent(hovered ? 0.45 : 0.28).cgColor)
                    ctx.setLineWidth(1)
                    ctx.strokePath()
                }
                let fg: NSColor = selected ? .white : Self.tiltInk
                if rect.width >= 28 { drawIcon("cube", centerY: rect.midY, centerX: rect.minX + 14, size: 11, color: fg) }
                if rect.width >= 68 {
                    let label = abs(t.scale - 1.0) >= 0.02
                        ? String(format: "%.0f° · %.1f×", max(abs(t.rotateX), abs(t.rotateY)), t.scale)
                        : String(format: "%.0f°/%.0f°", t.rotateX, t.rotateY)
                    let size = textSize(label, .mono, fg)
                    drawText(label, .mono, fg, at: CGPoint(x: rect.minX + 27, y: rect.midY - size.height / 2))
                }
                if selected || hovered {
                    drawGrips(ctx, rect, start: piece == t.pieces.first, end: piece == t.pieces.last,
                              color: selected ? NSColor.white.withAlphaComponent(0.85) : Self.tiltInk.withAlphaComponent(0.6))
                }
            }
        }
    }

    private func drawMasks(_ ctx: CGContext, _ v: TimelineViewport) {
        guard let rowY = scene.auxRowY(for: .mask) else { return }
        for m in scene.masks {
            let selected = m.id == selectedMaskId
            let hovered = !selected && m.id == hoverSegment
            let y = CGFloat(rowY + Double(m.row) * TimelineMetrics.auxRowExtra)
            let h = CGFloat(TimelineMetrics.auxH)
            for piece in m.pieces {
                let x0 = CGFloat(v.x(piece.lowerBound)), x1 = CGFloat(v.x(piece.upperBound))
                guard x1 > x0, x1 > 0, x0 < bounds.width else { continue }
                let rect = CGRect(x: x0, y: y, width: max(x1 - x0, 6), height: h)
                let path = roundedPath(rect, radius: h / 2)
                ctx.addPath(path)
                ctx.setFillColor((selected ? Self.mask : Self.mask.withAlphaComponent(hovered ? 0.26 : 0.16)).cgColor)
                ctx.fillPath()
                if !selected {
                    ctx.addPath(path)
                    ctx.setStrokeColor(Self.mask.withAlphaComponent(hovered ? 0.55 : 0.34).cgColor)
                    ctx.setLineWidth(1)
                    ctx.strokePath()
                    ctx.setLineDash(phase: 0, lengths: [])
                }
                let fg: NSColor = selected ? .white : Self.maskInk
                if h >= 18, rect.width >= 28 {
                    drawIcon(m.style == .mosaic ? "squareshape.split.2x2" : "aqi.medium", centerY: rect.midY, centerX: rect.minX + 14, size: 10.5, color: fg)
                }
                if h >= 18, rect.width >= 66 {
                    let label = m.style == .mosaic ? "马赛克" : "模糊"
                    let size = textSize(label, .label, fg)
                    drawText(label, .label, fg, at: CGPoint(x: rect.minX + 27, y: rect.midY - size.height / 2))
                }
                if (selected || hovered), h >= 14 {
                    drawGrips(ctx, rect, start: piece == m.pieces.first, end: piece == m.pieces.last,
                              color: selected ? NSColor.white.withAlphaComponent(0.85) : Self.maskInk.withAlphaComponent(0.6))
                }
            }
        }
    }

    /// The camera lane: neutral segments (the accent is for the selected one), a dashed outline for hidden.
    private func drawCameras(_ ctx: CGContext, _ v: TimelineViewport) {
        guard let rowY = scene.auxRowY(for: .camera) else { return }
        let y = CGFloat(rowY), h = CGFloat(TimelineMetrics.auxH)
        for c in scene.cameras {
            let selected = c.id == selectedCameraId
            let hovered = !selected && c.id == hoverSegment
            for piece in c.pieces {
                let x0 = CGFloat(v.x(piece.lowerBound)), x1 = CGFloat(v.x(piece.upperBound))
                guard x1 > x0, x1 > 0, x0 < bounds.width else { continue }
                let rect = CGRect(x: x0, y: y, width: max(x1 - x0, 6), height: h)
                let path = roundedPath(rect)
                ctx.addPath(path)
                ctx.setFillColor((selected ? Self.accent : Self.ink.withAlphaComponent((c.mode == .full ? 0.1 : 0.04) + (hovered ? 0.05 : 0))).cgColor)
                ctx.fillPath()
                if !selected {
                    ctx.addPath(path)
                    ctx.setStrokeColor(Self.ink.withAlphaComponent(0.28).cgColor)
                    ctx.setLineWidth(1)
                    if c.mode == .hidden { ctx.setLineDash(phase: 0, lengths: [4, 3]) }
                    ctx.strokePath()
                    ctx.setLineDash(phase: 0, lengths: [])
                }
                let fg: NSColor = selected ? .white : Self.ink.withAlphaComponent(0.75)
                if rect.width >= 28 { drawIcon(c.mode == .full ? "video" : "video.slash", centerY: rect.midY, centerX: rect.minX + 14, size: 11, color: fg) }
                if rect.width >= 70 {
                    let label = c.mode == .full ? "全屏" : "隐藏"
                    let size = textSize(label, .label, fg)
                    drawText(label, .label, fg, at: CGPoint(x: rect.minX + 27, y: rect.midY - size.height / 2))
                }
                if selected || hovered {
                    // Grab marks only on the segment's real ends, not at every cut or speed change inside it.
                    drawGrips(ctx, rect, start: piece == c.pieces.first, end: piece == c.pieces.last,
                              color: selected ? NSColor.white.withAlphaComponent(0.85) : Self.ink.withAlphaComponent(0.45))
                }
            }
        }
    }

    /// A segment being drawn by a drag: a tinted body with its length, the start dot where the press was.
    private func drawDraft(_ ctx: CGContext, _ v: TimelineViewport, _ g: ClosedRange<Double>, y: Double, h: Double, color: NSColor = accent) {
        let x0 = CGFloat(v.x(g.lowerBound)), x1 = CGFloat(v.x(g.upperBound))
        let rect = CGRect(x: x0, y: CGFloat(y), width: max(x1 - x0, 6), height: CGFloat(h))
        let path = roundedPath(rect)
        ctx.addPath(path)
        ctx.setFillColor(color.withAlphaComponent(0.16).cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(color.withAlphaComponent(0.75).cgColor)
        ctx.setLineWidth(1)
        ctx.strokePath()
        if rect.width >= 44 {
            let label = String(format: "%.1fs", g.upperBound - g.lowerBound)
            let size = textSize(label, .mono, color)
            drawText(label, .mono, color, at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
        }
    }

    /// The hover dot: where a press would start a new segment. Bigger while pressed.
    private func drawDot(_ ctx: CGContext, x: CGFloat, centerY: CGFloat, pressed: Bool, color: NSColor = accent) {
        let r: CGFloat = pressed ? 5 : 4
        ctx.setFillColor(color.withAlphaComponent(0.16).cgColor)
        ctx.fillEllipse(in: CGRect(x: x - r - 4, y: centerY - r - 4, width: 2 * r + 8, height: 2 * r + 8))
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: CGRect(x: x - r, y: centerY - r, width: 2 * r, height: 2 * r))
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillEllipse(in: CGRect(x: x - 1.5, y: centerY - 1.5, width: 3, height: 3))
    }

    private func drawGhosts(_ ctx: CGContext, _ v: TimelineViewport) {
        if let g = ghostCamera, let rowY = scene.auxRowY(for: .camera) { drawDraft(ctx, v, g, y: rowY, h: TimelineMetrics.auxH) }
        if let g = ghostMask, let rowY = scene.auxRowY(for: .mask) { drawDraft(ctx, v, g, y: rowY, h: TimelineMetrics.auxH, color: Self.mask) }
        if let g = ghostTilt, let rowY = scene.auxRowY(for: .tilt) { drawDraft(ctx, v, g, y: rowY, h: TimelineMetrics.auxH, color: Self.tilt) }
        if let g = ghostZoom { drawDraft(ctx, v, g, y: TimelineMetrics.zoomY, h: TimelineMetrics.zoomH) }
        if ghostZoom == nil, ghostTilt == nil, ghostMask == nil, ghostCamera == nil, let d = hoverDot {
            let cy: Double
            let color: NSColor
            var pressed = false
            switch d.lane {
            case .zoom:
                cy = TimelineMetrics.zoomY + TimelineMetrics.zoomH / 2
                color = Self.accent
                if case .pendingCreate = mode { pressed = true }
            case .tilt:
                guard let rowY = scene.auxRowY(for: .tilt) else { return }
                cy = rowY + TimelineMetrics.auxH / 2
                color = Self.tilt
                if case .pendingTiltCreate = mode { pressed = true }
            case .mask:
                guard let rowY = scene.auxRowY(for: .mask) else { return }
                cy = rowY + TimelineMetrics.auxH / 2
                color = Self.mask
                if case .pendingMaskCreate = mode { pressed = true }
            case .camera:
                guard let rowY = scene.auxRowY(for: .camera) else { return }
                cy = rowY + TimelineMetrics.auxH / 2
                color = Self.accent
                if case .pendingCameraCreate = mode { pressed = true }
            }
            drawDot(ctx, x: CGFloat(v.x(d.time)), centerY: CGFloat(cy), pressed: pressed, color: color)
        }
    }

    private func drawMarkers(_ ctx: CGContext, _ v: TimelineViewport) {
        // Recorded clicks and keys sit right under the video they happened in.
        let cy = CGFloat(TimelineMetrics.clipY + TimelineMetrics.clipH + 4)
        var lastX = -100.0
        ctx.setFillColor(Self.ink.withAlphaComponent(0.4).cgColor)
        for t in scene.clicks {
            let x = v.x(t)
            guard x >= 0, x <= bounds.width, x - lastX >= 3 else { continue }
            lastX = x
            ctx.fillEllipse(in: CGRect(x: x - 2, y: cy - 2, width: 4, height: 4))
        }
        lastX = -100
        ctx.setFillColor(Self.ink.withAlphaComponent(0.22).cgColor)
        for t in scene.keys {
            let x = v.x(t)
            guard x >= 0, x <= bounds.width, x - lastX >= 3 else { continue }
            lastX = x
            ctx.addPath(roundedPath(CGRect(x: x - 1.5, y: cy - 1.5, width: 3, height: 3), radius: 0.8))
            ctx.fillPath()
        }
    }

    private func drawWaveform(_ ctx: CGContext, _ v: TimelineViewport, color: NSColor) {
        let sources = [hasMic ? micPeaks : nil, hasSystem ? systemPeaks : nil].compactMap { $0 }
        guard hasMic || hasSystem else { return }
        let strip = TimelineScene.waveRect
        let centerY = strip.y + strip.h / 2
        ctx.setFillColor(color.cgColor)
        let barW: CGFloat = 2, pitch: CGFloat = 3
        for c in scene.clips {
            let x0 = max(CGFloat(v.x(c.start)) + 2, CGFloat(TimelineMetrics.gutter)), x1 = min(CGFloat(v.x(c.end)) - 2, bounds.width)
            guard x1 > x0 else { continue }
            var x = x0
            while x < x1 {
                let tA = v.time(forX: Double(x)), tB = v.time(forX: Double(x + pitch))
                let sA = c.sourceStart + (tA - c.start) * c.speed, sB = c.sourceStart + (tB - c.start) * c.speed
                var amp: Float = 0
                if c.speed <= PreviewAudio.maxStretchSpeed + 1e-9 {
                    for peaks in sources { amp = max(amp, peaks.peak(from: sA, to: sB)) }
                }
                let hgt = sources.isEmpty ? 2 : max(2, CGFloat(pow(Double(amp), 0.6)) * CGFloat(2 * TimelineMetrics.waveHalf))
                ctx.addPath(roundedPath(CGRect(x: x, y: CGFloat(centerY) - hgt / 2, width: barW, height: hgt), radius: 1.5))
                ctx.fillPath()
                x += pitch
            }
        }
    }

    // MARK: Mouse

    private func timeAt(_ p: CGPoint) -> Double { min(max(viewport.time(forX: Double(p.x)), 0), scene.duration) }

    /// Snapping is on by default; holding Command while dragging turns it off.
    private var snapping: Bool { !(NSApp.currentEvent?.modifierFlags.contains(.command) ?? false) }

    /// `t` snapped to the targets (playhead, edges, keyframes); records the guide line to draw.
    private func snapped(_ t: Double, zoom: String? = nil, camera: String? = nil, tilt: String? = nil, mask: String? = nil) -> Double {
        guard snapping else { snapGuide = nil; return t }
        let targets = scene.snapTargets(playhead: playhead, excludingZoom: zoom, excludingCamera: camera, excludingTilt: tilt, excludingMask: mask)
        let r = TimelineScene.snap(t, to: targets, viewport: viewport)
        snapGuide = r.guide
        return r.time
    }

    private func snappedMove(start: Double, length: Double, zoom: String? = nil, tilt: String? = nil, mask: String? = nil, camera: String? = nil) -> Double {
        guard snapping else { snapGuide = nil; return start }
        let targets = scene.snapTargets(playhead: playhead, excludingZoom: zoom, excludingCamera: camera, excludingTilt: tilt, excludingMask: mask)
        let r = TimelineScene.snapMove(start: start, length: length, to: targets, viewport: viewport)
        snapGuide = r.guide
        return r.start
    }

    private func clearHover() {
        hoverDot = nil
        hoverSegment = nil
        hoverBadge = nil
        hoverClipId = nil
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let hit = scene.duration > 0 && p.y >= 34 ? scene.hit(at: p, viewport: viewport) : .empty
        switch hit {
        case .zoomEdge, .tiltEdge, .maskEdge, .cameraEdge, .clipEdge: NSCursor.resizeLeftRight.set()
        case .zoomBody, .tiltBody, .maskBody, .cameraBody: NSCursor.openHand.set()
        case .speedBadge: NSCursor.pointingHand.set()
        default: NSCursor.arrow.set()
        }
        switch hit { case .speedBadge: hoverBadge = hit; default: hoverBadge = nil }
        switch hit {
        case .zoomBody(let id), .zoomEdge(let id, _),
             .tiltBody(let id), .tiltEdge(let id, _),
             .maskBody(let id), .maskEdge(let id, _),
             .cameraBody(let id), .cameraEdge(let id, _):
            hoverSegment = id
        default: hoverSegment = nil
        }
        if case .clipEdge(let id, _) = hit { hoverClipId = id } else { hoverClipId = nil }
        // Skimming: while paused the stage follows the pointer, so the timeline is a scrubbable contact sheet.
        skimTime = mode == .idle && !isPlaying && scene.duration > 0 && p.x >= CGFloat(TimelineMetrics.gutter) ? timeAt(p) : nil
        // Free lane space shows a dot (snapped, like the drag that would start there), not a segment to click.
        switch hit {
        case .zoomLane:
            hoverDot = scene.zoomAnchor(at: snapped(timeAt(p))).map { (.zoom, $0) }
        case .tiltLane:
            hoverDot = scene.tiltAnchor(at: snapped(timeAt(p))).map { (.tilt, $0) }
        case .maskLane:
            hoverDot = scene.maskAnchor(at: snapped(timeAt(p))).map { (.mask, $0) }
        case .cameraLane:
            hoverDot = scene.cameraAnchor(at: snapped(timeAt(p))).map { (.camera, $0) }
        default:
            hoverDot = nil
        }
        snapGuide = nil
    }

    override func mouseExited(with event: NSEvent) {
        guard mode == .idle else { return }
        clearHover()
        skimTime = nil
        NSCursor.arrow.set()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        let menu = NSMenu()
        menu.autoenablesItems = false
        let hit = scene.hit(at: p, viewport: viewport)
        // Selection can normally move the playhead; keep it fixed for a context action.
        let savedTime = playhead
        switch hit {
        case .zoomBody(let id), .zoomEdge(let id, _): actions.selectZoom(id)
        case .tiltBody(let id), .tiltEdge(let id, _): actions.selectTilt(id)
        case .maskBody(let id), .maskEdge(let id, _): actions.selectMask(id)
        case .cameraBody(let id), .cameraEdge(let id, _): actions.selectCamera(id)
        default: break
        }
        switch hit {
        case .zoomBody, .zoomEdge, .tiltBody, .tiltEdge, .maskBody, .maskEdge, .cameraBody, .cameraEdge:
            actions.seek(savedTime)
            func add(_ title: String, enabled: Bool = true, _ handler: @escaping () -> Void) {
                let item = ClosureMenuItem(title: title, handler: handler)
                item.isEnabled = enabled
                menu.addItem(item)
            }
            let canCut = actions.canCutEffect()
            add("在播放头处切割", enabled: canCut) { [weak self] in self?.actions.split() }
            add("左切到播放头", enabled: canCut) { [weak self] in self?.actions.trimLeft() }
            add("右切到播放头", enabled: canCut) { [weak self] in self?.actions.trimRight() }
            menu.addItem(.separator())
            add("复制") { [weak self] in self?.actions.copyEffect() }
            add("粘贴到播放头", enabled: actions.canPasteEffect()) { [weak self] in self?.actions.pasteEffect() }
            add("创建副本", enabled: actions.canDuplicateEffect()) { [weak self] in self?.actions.duplicateEffect() }
            menu.addItem(.separator())
            add("删除") { [weak self] in self?.actions.deleteSelection() }
        case .clip(let clipId):
            if let clip = scene.clips.first(where: { $0.id == clipId }) {
                menu.addItem(ClosureMenuItem(title: "替换整轨画面…") { [weak self] in
                    self?.actions.replaceTrack(.screen, nil, nil, false)
                })
                menu.addItem(ClosureMenuItem(title: "替换此片段画面…") { [weak self] in
                    self?.actions.replaceTrack(.screen, clip.sourceStart, clip.sourceEnd, true)
                })
                let overlapping = scene.screenOverrides.filter { $0.start < clip.end - 1e-6 && $0.end > clip.start + 1e-6 }
                if !overlapping.isEmpty {
                    menu.addItem(.separator())
                    for badge in overlapping {
                        menu.addItem(ClosureMenuItem(title: "恢复原画面 (\(badge.label))") { [weak self] in
                            self?.actions.revertTrackOverride(badge.id)
                        })
                    }
                }
            } else {
                return nil
            }
        default:
            return nil
        }
        return menu
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        skimTime = nil
        guard scene.duration > 0 else { return }
        let nearPlayhead = abs(Double(p.x) - viewport.x(playhead)) <= 12 && p.y < 34
        if p.y < 34 || nearPlayhead {
            mode = .scrub
            actions.seek(timeAt(p))
            return
        }
        switch scene.hit(at: p, viewport: viewport) {
        case .zoomEdge(let id, let edge):
            actions.selectZoom(id)
            mode = .resize(id, edge)
            lastResizeTime = timeAt(p)
        case .zoomBody(let id):
            actions.selectZoom(id)
            let start = scene.zooms.first { $0.id == id }?.start ?? timeAt(p)
            mode = .pendingMove(id, grab: timeAt(p) - start, startX: Double(p.x))
        case .zoomLane:
            // The press anchors the new zoom at the dot; the drag sets its other end.
            let t = hoverDot?.lane == .zoom ? hoverDot!.time : timeAt(p)
            guard let a = scene.zoomAnchor(at: t) else { mode = .idle; return }
            hoverDot = (.zoom, a)
            mode = .pendingCreate(startTime: a, startX: Double(p.x))
            needsDisplay = true
        case .tiltEdge(let id, let edge):
            actions.selectTilt(id)
            mode = .tiltResize(id, edge)
            lastResizeTime = timeAt(p)
            tiltDragged = false
        case .tiltBody(let id):
            actions.selectTilt(id)
            let start = scene.tilts.first { $0.id == id }?.start ?? timeAt(p)
            mode = .pendingTiltMove(id, grab: timeAt(p) - start, startX: Double(p.x))
        case .tiltLane:
            let t = hoverDot?.lane == .tilt ? hoverDot!.time : timeAt(p)
            guard let a = scene.tiltAnchor(at: t) else { mode = .idle; return }
            hoverDot = (.tilt, a)
            mode = .pendingTiltCreate(startTime: a, startX: Double(p.x))
            needsDisplay = true
        case .maskEdge(let id, let edge):
            actions.selectMask(id)
            mode = .maskResize(id, edge)
            lastResizeTime = timeAt(p)
            maskDragged = false
        case .maskBody(let id):
            actions.selectMask(id)
            let start = scene.masks.first { $0.id == id }?.start ?? timeAt(p)
            mode = .pendingMaskMove(id, grab: timeAt(p) - start, startX: Double(p.x))
        case .maskLane:
            let t = hoverDot?.lane == .mask ? hoverDot!.time : timeAt(p)
            guard let a = scene.maskAnchor(at: t) else { mode = .idle; return }
            hoverDot = (.mask, a)
            mode = .pendingMaskCreate(startTime: a, startX: Double(p.x))
            needsDisplay = true
        case .cameraEdge(let id, let edge):
            actions.selectCamera(id)
            mode = .cameraResize(id, edge)
            lastResizeTime = timeAt(p)
            cameraDragged = false
        case .cameraBody(let id):
            actions.selectCamera(id)
            let start = scene.cameras.first { $0.id == id }?.start ?? timeAt(p)
            mode = .pendingCameraMove(id, grab: timeAt(p) - start, startX: Double(p.x))
        case .cameraLane:
            let t = hoverDot?.lane == .camera ? hoverDot!.time : timeAt(p)
            guard let a = scene.cameraAnchor(at: t) else { mode = .idle; return }
            hoverDot = (.camera, a)
            mode = .pendingCameraCreate(startTime: a, startX: Double(p.x))
            needsDisplay = true
        case .speedBadge(let id):
            hoverBadge = nil
            actions.normalSpeed(id)
            mode = .idle
        case .clipEdge(let id, let edge):
            actions.selectClip(id)
            let t = timeAt(p)
            mode = .clipResize(id, edge, t)
            lastClipResizeTime = t
            clipResizeMoved = false
        case .clip, .empty, .idleBadge:
            mode = .pendingScrub(startTime: timeAt(p), startX: Double(p.x))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        switch mode {
        case .scrub:
            actions.seek(timeAt(p))
        case .resize(let id, let edge):
            lastResizeTime = snapped(timeAt(p), zoom: id)
            actions.resizeChanged(id, edge, lastResizeTime)
        case .clipResize(let id, let edge, let startTime):
            clipResizeMoved = true
            lastClipResizeTime = timeAt(p)
            NSCursor.resizeLeftRight.set()
            actions.clipResizeChanged(id, edge, lastClipResizeTime - startTime)
        case .pendingScrub(_, let startX):
            if abs(Double(p.x) - startX) > TimelineMetrics.dragSlop {
                mode = .scrub
                actions.selectClip(nil)
                actions.selectRange(nil)
                actions.seek(timeAt(p))
            }
        case .pendingMove(let id, let grab, let startX):
            if abs(Double(p.x) - startX) > TimelineMetrics.dragSlop {
                mode = .move(id, grab: grab)
                NSCursor.closedHand.set()
                lastMoveStart = snappedMove(start: timeAt(p) - grab, length: zoomLength(id), zoom: id)
                actions.moveChanged(id, lastMoveStart)
            }
        case .move(let id, let grab):
            lastMoveStart = snappedMove(start: timeAt(p) - grab, length: zoomLength(id), zoom: id)
            actions.moveChanged(id, lastMoveStart)
        case .pendingCreate(let start, let startX):
            if abs(Double(p.x) - startX) > TimelineMetrics.dragSlop {
                mode = .create(startTime: start)
                ghostZoom = scene.newZoomSlot(from: start, to: snapped(timeAt(p)))
            }
        case .create(let start):
            ghostZoom = scene.newZoomSlot(from: start, to: snapped(timeAt(p)))
        case .tiltResize(let id, let edge):
            lastResizeTime = snapped(timeAt(p), tilt: id)
            tiltDragged = true
            actions.tiltResizeChanged(id, edge, lastResizeTime)
        case .pendingTiltMove(let id, let grab, let startX):
            if abs(Double(p.x) - startX) > TimelineMetrics.dragSlop {
                mode = .tiltMove(id, grab: grab)
                NSCursor.closedHand.set()
                lastMoveStart = snappedMove(start: timeAt(p) - grab, length: tiltLength(id), tilt: id)
                actions.tiltMoveChanged(id, lastMoveStart)
            }
        case .tiltMove(let id, let grab):
            lastMoveStart = snappedMove(start: timeAt(p) - grab, length: tiltLength(id), tilt: id)
            actions.tiltMoveChanged(id, lastMoveStart)
        case .pendingTiltCreate(let start, let startX):
            if abs(Double(p.x) - startX) > TimelineMetrics.dragSlop {
                mode = .tiltCreate(startTime: start)
                ghostTilt = scene.newTiltSlot(from: start, to: snapped(timeAt(p)))
            }
        case .tiltCreate(let start):
            ghostTilt = scene.newTiltSlot(from: start, to: snapped(timeAt(p)))
        case .maskResize(let id, let edge):
            lastResizeTime = snapped(timeAt(p), mask: id)
            maskDragged = true
            actions.maskResizeChanged(id, edge, lastResizeTime)
        case .pendingMaskMove(let id, let grab, let startX):
            if abs(Double(p.x) - startX) > TimelineMetrics.dragSlop {
                mode = .maskMove(id, grab: grab)
                NSCursor.closedHand.set()
                lastMoveStart = snappedMove(start: timeAt(p) - grab, length: maskLength(id), mask: id)
                actions.maskMoveChanged(id, lastMoveStart)
            }
        case .maskMove(let id, let grab):
            lastMoveStart = snappedMove(start: timeAt(p) - grab, length: maskLength(id), mask: id)
            actions.maskMoveChanged(id, lastMoveStart)
        case .pendingMaskCreate(let start, let startX):
            if abs(Double(p.x) - startX) > TimelineMetrics.dragSlop {
                mode = .maskCreate(startTime: start)
                ghostMask = scene.newMaskSlot(from: start, to: snapped(timeAt(p)))
            }
        case .maskCreate(let start):
            ghostMask = scene.newMaskSlot(from: start, to: snapped(timeAt(p)))
        case .cameraResize(let id, let edge):
            lastResizeTime = snapped(timeAt(p), camera: id)
            cameraDragged = true
            actions.cameraResizeChanged(id, edge, lastResizeTime)
        case .pendingCameraMove(let id, let grab, let startX):
            if abs(Double(p.x) - startX) > TimelineMetrics.dragSlop {
                mode = .cameraMove(id, grab: grab)
                NSCursor.closedHand.set()
                lastMoveStart = snappedMove(start: timeAt(p) - grab, length: cameraLength(id), camera: id)
                actions.cameraMoveChanged(id, lastMoveStart)
            }
        case .cameraMove(let id, let grab):
            lastMoveStart = snappedMove(start: timeAt(p) - grab, length: cameraLength(id), camera: id)
            actions.cameraMoveChanged(id, lastMoveStart)
        case .pendingCameraCreate(let start, let startX):
            if abs(Double(p.x) - startX) > TimelineMetrics.dragSlop {
                mode = .cameraCreate(startTime: start)
                ghostCamera = scene.newCameraSlot(from: start, to: snapped(timeAt(p)))
            }
        case .cameraCreate(let start):
            ghostCamera = scene.newCameraSlot(from: start, to: snapped(timeAt(p)))
        case .idle: break
        }
    }

    private func zoomLength(_ id: String) -> Double { scene.zooms.first { $0.id == id }.map { $0.end - $0.start } ?? 0 }
    private func tiltLength(_ id: String) -> Double { scene.tilts.first { $0.id == id }.map { $0.end - $0.start } ?? 0 }
    private func maskLength(_ id: String) -> Double { scene.masks.first { $0.id == id }.map { $0.end - $0.start } ?? 0 }
    private func cameraLength(_ id: String) -> Double { scene.cameras.first { $0.id == id }.map { $0.end - $0.start } ?? 0 }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        switch mode {
        case .resize(let id, let edge):
            actions.resizeEnded(id, edge, lastResizeTime)
        case .move(let id, _):
            actions.moveEnded(id, lastMoveStart)
            NSCursor.openHand.set()
        case .tiltResize(let id, let edge):
            if tiltDragged { actions.tiltResizeEnded(id, edge, lastResizeTime) }
            tiltDragged = false
        case .tiltMove(let id, _):
            actions.tiltMoveEnded(id, lastMoveStart)
            NSCursor.openHand.set()
        case .pendingCreate, .pendingCameraCreate, .pendingTiltCreate, .pendingMaskCreate:
            // A plain click on free lane space adds nothing: it only drops the selection.
            actions.selectZoom(nil)
            actions.selectTilt(nil)
            actions.selectMask(nil)
            actions.selectCamera(nil)
            needsDisplay = true
        case .create(let start):
            let slot = scene.newZoomSlot(from: start, to: snapped(timeAt(p)))
            ghostZoom = nil
            hoverDot = nil
            if let slot { actions.addZoom(slot) }
        case .tiltCreate(let start):
            let slot = scene.newTiltSlot(from: start, to: snapped(timeAt(p)))
            ghostTilt = nil
            hoverDot = nil
            if let slot { actions.addTilt(slot) }
        case .maskResize(let id, let edge):
            if maskDragged { actions.maskResizeEnded(id, edge, lastResizeTime) }
            maskDragged = false
        case .maskMove(let id, _):
            actions.maskMoveEnded(id, lastMoveStart)
            NSCursor.openHand.set()
        case .maskCreate(let start):
            let slot = scene.newMaskSlot(from: start, to: snapped(timeAt(p)))
            ghostMask = nil
            hoverDot = nil
            if let slot { actions.addMask(slot) }
        case .cameraResize(let id, let edge):
            if cameraDragged { actions.cameraResizeEnded(id, edge, lastResizeTime) }
            cameraDragged = false
        case .cameraMove(let id, _):
            actions.cameraMoveEnded(id, lastMoveStart)
            NSCursor.openHand.set()
        case .cameraCreate(let start):
            let slot = scene.newCameraSlot(from: start, to: snapped(timeAt(p)))
            ghostCamera = nil
            hoverDot = nil
            if let slot { actions.addCamera(slot) }
        case .clipResize(let id, let edge, let startTime):
            if clipResizeMoved { actions.clipResizeEnded(id, edge, lastClipResizeTime - startTime) }
            clipResizeMoved = false
            needsDisplay = true
        case .pendingScrub(let t, _):
            // A plain click: seek there and select the clip under it.
            actions.seek(t)
            actions.selectRange(nil)
            if case .clip(let id) = scene.hit(at: p, viewport: viewport) { actions.selectClip(id) } else { actions.selectClip(nil) }
        default: break
        }
        mode = .idle
        snapGuide = nil
    }

    /// Esc while drawing a new segment drops it.
    private func cancelDraft() -> Bool {
        switch mode {
        case .pendingCreate, .create, .pendingTiltCreate, .tiltCreate, .pendingMaskCreate, .maskCreate, .pendingCameraCreate, .cameraCreate:
            ghostZoom = nil
            ghostTilt = nil
            ghostMask = nil
            ghostCamera = nil
            hoverDot = nil
            snapGuide = nil
            mode = .idle
            needsDisplay = true
            return true
        default:
            return false
        }
    }

    // MARK: Scroll, zoom, keys

    override func scrollWheel(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
            let factor = exp(Double(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 0.01 : 0.05))
            viewport.zoom(by: factor, anchorX: Double(p.x))
            actions.zoomChanged(viewport.zoom)
        } else {
            let dx = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : (event.modifierFlags.contains(.shift) ? event.scrollingDeltaY : 0)
            viewport.scrollX -= Double(dx)
            viewport.clamp()
        }
        needsDisplay = true
        positionPlayhead()
        positionSkim()
        positionGuide()
    }

    override func magnify(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        viewport.zoom(by: 1 + Double(event.magnification), anchorX: Double(p.x))
        actions.zoomChanged(viewport.zoom)
        needsDisplay = true
        positionPlayhead()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, cancelDraft() { return }
        let noMods = event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        switch event.keyCode {
        case 51, 117: actions.deleteSelection()
        case 49: actions.togglePlay()
        case 1 where noMods: actions.split()
        case 12 where noMods: actions.trimLeft()
        case 13 where noMods: actions.trimRight()
        case 123: actions.seek(max(0, playhead - (event.modifierFlags.contains(.shift) ? 1 : 1.0 / 30)))
        case 124: actions.seek(min(scene.duration, playhead + (event.modifierFlags.contains(.shift) ? 1 : 1.0 / 30)))
        default: super.keyDown(with: event)
        }
    }
}

struct TimelineRepresentable: NSViewRepresentable {
    var model: EditorModel

    func makeNSView(context: Context) -> TimelineCanvasView {
        let v = TimelineCanvasView(frame: .zero)
        configure(v)
        return v
    }

    func updateNSView(_ v: TimelineCanvasView, context: Context) {
        var updatedScene = model.scene
        updatedScene.visibleAuxTracks = model.visibleAuxTracks
        v.scene = updatedScene
        v.selection = model.selection
        v.selectedZoomId = model.selectedZoomId
        v.selectedTiltId = model.selectedTiltId
        v.selectedMaskId = model.selectedMaskId
        v.selectedCameraId = model.selectedCameraId
        v.micPeaks = model.micPeaks
        v.systemPeaks = model.systemPeaks
        v.hasMic = model.committedProject.sources.mic != nil
        v.hasSystem = model.committedProject.sources.system != nil
        let screen = model.committedProject.sources.screen
        if let size = screen.size, size.count == 2, size[1] > 0 {
            v.video = (model.session.package.url.appendingPathComponent(screen.file), Double(size[0]) / Double(size[1]))
        }
        v.syncClock()
        v.setZoom(model.timelineZoom)
    }

    private func configure(_ v: TimelineCanvasView) {
        let m = model
        let playback = model.playback
        v.clock = { [weak playback] in (playback?.untrackedTime ?? 0, playback?.untrackedIsPlaying ?? false) }
        v.actions = TimelineActions(
            seek: { m.seek(to: $0) },
            selectZoom: { m.selectZoom($0) },
            resizeChanged: { m.timelineResizeChanged(id: $0, edge: $1, to: $2) },
            resizeEnded: { m.timelineResizeEnded(id: $0, edge: $1, to: $2) },
            selectClip: { id in if id == nil { m.clearSelection() } else { m.selectClip(id) } },
            clipResizeChanged: { m.clipResizeChanged(id: $0, edge: $1, deltaTimeline: $2) },
            clipResizeEnded: { m.clipResizeEnded(id: $0, edge: $1, deltaTimeline: $2) },
            selectRange: { m.selectRange($0) },
            selectTilt: { m.selectTilt($0) },
            tiltResizeChanged: { m.tiltResizeChanged(id: $0, edge: $1, to: $2) },
            tiltResizeEnded: { m.tiltResizeEnded(id: $0, edge: $1, to: $2) },
            addZoom: { m.addZoom(over: $0) },
            moveChanged: { m.timelineMoveChanged(id: $0, to: $1) },
            moveEnded: { m.timelineMoveEnded(id: $0, to: $1) },
            addTilt: { m.addTilt(over: $0) },
            speedUpIdle: { i in if i < m.scene.idle.count { m.commit("加速静止片段", TimelineScene.speedUpOps(m.scene.idle[i])) } },
            normalSpeed: { id in if let c = m.scene.clips.first(where: { $0.id == id }) { m.commit("恢复原速", TimelineScene.normalSpeedOps(c)) } },
            skim: { m.skimTime = m.isFraming ? nil : $0 },
            removeZoom: { m.removeZoom($0) },
            removeTilt: { m.removeTilt($0) },
            deleteSelection: { m.deleteSelection() },
            split: { m.split() },
            trimLeft: { m.trimLeft() },
            trimRight: { m.trimRight() },
            copyEffect: { m.copyEffect() },
            pasteEffect: { m.pasteEffect() },
            duplicateEffect: { m.duplicateEffect() },
            canCutEffect: { m.canCutEffect },
            canPasteEffect: { m.canPasteEffect },
            canDuplicateEffect: { m.canDuplicateEffect },
            togglePlay: { m.playback.togglePlay() },
            tiltMoveChanged: { m.tiltMoveChanged(id: $0, to: $1) },
            tiltMoveEnded: { m.tiltMoveEnded(id: $0, to: $1) },
            selectMask: { m.selectMask($0) },
            maskResizeChanged: { m.maskResizeChanged(id: $0, edge: $1, to: $2) },
            maskResizeEnded: { m.maskResizeEnded(id: $0, edge: $1, to: $2) },
            maskMoveChanged: { m.maskMoveChanged(id: $0, to: $1) },
            maskMoveEnded: { m.maskMoveEnded(id: $0, to: $1) },
            addMask: { m.addMask(over: $0) },
            setMaskStyle: { m.setMaskStyle($0, $1) },
            removeMask: { m.removeMask($0) },
            selectCamera: { m.selectCamera($0) },
            cameraResizeChanged: { m.cameraResizeChanged(id: $0, edge: $1, to: $2) },
            cameraResizeEnded: { m.cameraResizeEnded(id: $0, edge: $1, to: $2) },
            cameraMoveChanged: { m.cameraMoveChanged(id: $0, to: $1) },
            cameraMoveEnded: { m.cameraMoveEnded(id: $0, to: $1) },
            addCamera: { m.addCamera(over: $0) },
            setCameraMode: { m.setCameraMode($0, $1) },
            removeCamera: { m.removeCamera($0) },
            replaceTrack: { track, s, e, isSource in m.replaceTrackFromPanel(track: track, start: s, end: e, source: isSource) },
            revertTrackOverride: { m.revertTrackOverride(id: $0) },
            zoomChanged: { z in if abs(m.timelineZoom - z) > 1e-6 { m.timelineZoom = z } })
    }
}

/// A menu item that runs a closure (for the timeline's context menu).
private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("not used") }
    @objc private func run() { handler() }
}
