import AppKit
import LaochenCore
import SwiftUI

struct TimelineActions {
    var seek: (Double) -> Void = { _ in }
    var selectZoom: (String?) -> Void = { _ in }
    var resizeChanged: (String, ZoomEdge, Double) -> Void = { _, _, _ in }
    var resizeEnded: (String, ZoomEdge, Double) -> Void = { _, _, _ in }
    var selectClip: (String?) -> Void = { _ in }
    var selectRange: (ClosedRange<Double>?) -> Void = { _ in }
    var tiltTapped: (String, Double) -> Void = { _, _ in }
    /// A click or drag on the empty zoom lane: add a zoom over this timeline range.
    var addZoom: (ClosedRange<Double>) -> Void = { _ in }
    /// Dragging a segment's body: it should start at this timeline time.
    var moveChanged: (String, Double) -> Void = { _, _ in }
    var moveEnded: (String, Double) -> Void = { _, _ in }
    /// A click on the empty keyframe row: add a tilt keyframe at this timeline time.
    var addTilt: (Double) -> Void = { _ in }
    var speedUpIdle: (Int) -> Void = { _ in }
    var normalSpeed: (String) -> Void = { _ in }
    /// The pointer hovers the timeline while paused: preview this time on the stage (nil: back to the playhead).
    var skim: (Double?) -> Void = { _ in }
    var removeZoom: (String) -> Void = { _ in }
    var removeTilt: (String) -> Void = { _ in }
    var deleteSelection: () -> Void = {}
    var split: () -> Void = {}
    var togglePlay: () -> Void = {}
    /// Dragging a keyframe diamond along its row: it should sit at this timeline time.
    var tiltMoveChanged: (String, Double) -> Void = { _, _ in }
    var tiltMoveEnded: (String, Double) -> Void = { _, _ in }
    // The camera lane behaves like the zoom lane.
    var selectCamera: (String?) -> Void = { _ in }
    var cameraResizeChanged: (String, ZoomEdge, Double) -> Void = { _, _, _ in }
    var cameraResizeEnded: (String, ZoomEdge, Double) -> Void = { _, _, _ in }
    var cameraMoveChanged: (String, Double) -> Void = { _, _ in }
    var cameraMoveEnded: (String, Double) -> Void = { _, _ in }
    var addCamera: (ClosedRange<Double>) -> Void = { _ in }
    var setCameraMode: (String, CameraMode) -> Void = { _, _ in }
    var removeCamera: (String) -> Void = { _ in }
}

/// The timeline, drawn with Core Graphics. One view: rows of clips, zoom segments, tilt keyframes and click
/// markers, two waveforms, and a playhead pill on its own layer. Layout and hit-testing live in `TimelineMath`.
final class TimelineCanvasView: NSView {
    var scene = TimelineScene(duration: 0, clips: [], cuts: [], zooms: [], tilts: [], clicks: [], keys: []) {
        didSet { if scene != oldValue { viewport.duration = scene.duration; viewport.clamp(); needsDisplay = true } }
    }
    var selection = TimelineSelection() { didSet { if selection != oldValue { needsDisplay = true } } }
    var selectedZoomId: String? { didSet { if selectedZoomId != oldValue { needsDisplay = true } } }
    var selectedTiltId: String? { didSet { if selectedTiltId != oldValue { needsDisplay = true } } }
    var selectedCameraId: String? { didSet { if selectedCameraId != oldValue { needsDisplay = true } } }
    var micPeaks: WaveformPeaks? { didSet { needsDisplay = true } }
    var systemPeaks: WaveformPeaks? { didSet { needsDisplay = true } }
    var hasMic = false { didSet { needsDisplay = true } }
    var hasSystem = false { didSet { needsDisplay = true } }
    /// `screen.mov` and its width / height, for the filmstrip on the video track.
    var video: (url: URL, aspect: Double)? {
        didSet {
            guard video?.url != oldValue?.url || video?.aspect != oldValue?.aspect else { return }
            filmstrip = video.map { Filmstrip(url: $0.url, thumbnailHeight: CGFloat(TimelineMetrics.clipH) * 2) }
            filmstrip?.onUpdate = { [weak self] in self?.setNeedsDisplay(self?.clipRowRect ?? .zero) }
            needsDisplay = true
        }
    }
    private var filmstrip: Filmstrip?
    private var clipRowRect: CGRect { CGRect(x: 0, y: TimelineMetrics.clipY - 2, width: bounds.width, height: TimelineMetrics.clipH + 4) }
    var isPlaying = false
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
            if abs(viewport.x(playhead) - viewport.x(oldValue)) >= 1 { setNeedsDisplay(waveformRect) }
        }
    }

    private enum Mode: Equatable {
        case idle
        case scrub
        case resize(String, ZoomEdge)
        case pendingRange(startTime: Double, startX: Double)
        case range(startTime: Double)
        /// Pressed on a zoom body; becomes `move` past the drag slop, else it was a click (select).
        case pendingMove(String, grab: Double, startX: Double)
        case move(String, grab: Double)
        /// Pressed on the empty zoom lane; a click adds a default zoom, a drag draws one.
        case pendingCreate(startTime: Double, startX: Double)
        case create(startTime: Double)
        /// Pressed on the empty keyframe row; a click adds a keyframe, a drag selects a range.
        case pendingTilt(startTime: Double, startX: Double)
        /// Pressed on a keyframe; becomes `tiltMove` past the drag slop.
        case pendingTiltMove(String, startX: Double)
        case tiltMove(String)
        case cameraResize(String, ZoomEdge)
        case pendingCameraMove(String, grab: Double, startX: Double)
        case cameraMove(String, grab: Double)
        case pendingCameraCreate(startTime: Double, startX: Double)
        case cameraCreate(startTime: Double)
    }
    private var mode = Mode.idle
    /// The zoom a click (hover) or drag (create) would add, drawn as a ghost on the lane.
    private var ghostZoom: ClosedRange<Double>? { didSet { if ghostZoom != oldValue { needsDisplay = true } } }
    private var ghostIsDrawing = false
    /// The camera segment a click (hover) or drag (create) would add.
    private var ghostCamera: ClosedRange<Double>? { didSet { if ghostCamera != oldValue { needsDisplay = true } } }
    /// A camera edge was pressed and then dragged (a plain press must not commit anything).
    private var cameraDragged = false
    /// Where a click on the keyframe row would add a tilt keyframe.
    private var ghostTilt: Double? { didSet { if ghostTilt != oldValue { needsDisplay = true } } }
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
            skimLayer.isHidden = false
            skimLayer.frame = CGRect(x: viewport.x(t) - 0.5, y: 30, width: 1, height: bounds.height - 34)
        } else {
            skimLayer.isHidden = true
        }
        CATransaction.commit()
    }
    private var lastResizeTime = 0.0
    private let playheadLayer = CALayer()
    private let lineLayer = CALayer()
    private let pillLayer = CALayer()
    private let skimLayer = CALayer()
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        buildPlayhead()
        setAccessibilityRole(.group)
        setAccessibilityLabel("Timeline")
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
        layer?.addSublayer(skimLayer)
        layer?.addSublayer(playheadLayer)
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
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        viewport.width = bounds.width
        viewport.clamp()
        positionPlayhead()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    // MARK: Colors

    private static let ink = NSColor(srgbRed: 0x1C / 255, green: 0x1C / 255, blue: 0x1E / 255, alpha: 1)
    private static let accent = NSColor(srgbRed: 0x4F / 255, green: 0x46 / 255, blue: 0xE5 / 255, alpha: 1)
    private static let muted = NSColor(srgbRed: 0x6E / 255, green: 0x6E / 255, blue: 0x73 / 255, alpha: 1)

    private var waveformRect: CGRect {
        CGRect(x: TimelineMetrics.gutter, y: scene.micCenterY - TimelineMetrics.waveHalf - 2,
               width: bounds.width, height: 2 * (scene.systemCenterY - scene.micCenterY) + 6)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let v = viewport
        drawGutter()
        ctx.saveGState()
        ctx.clip(to: CGRect(x: TimelineMetrics.gutter - 4, y: 0, width: bounds.width - TimelineMetrics.gutter + 4 - 8, height: bounds.height))
        drawRuler(ctx, v)
        drawClips(ctx, v)
        drawIdle(ctx, v)
        drawRangeSelection(ctx, v)
        drawZooms(ctx, v)
        drawCameras(ctx, v)
        drawGhosts(ctx, v)
        drawMarkers(ctx, v)
        drawWaveform(ctx, v, peaks: micPeaks, present: hasMic, centerY: scene.micCenterY,
                     base: Self.ink.withAlphaComponent(0.16), played: Self.ink.withAlphaComponent(0.5))
        drawWaveform(ctx, v, peaks: systemPeaks, present: hasSystem, centerY: scene.systemCenterY,
                     base: Self.ink.withAlphaComponent(0.12), played: Self.ink.withAlphaComponent(0.36))
        ctx.restoreGState()
    }

    private func symbol(_ name: String, size: CGFloat, color: NSColor) -> NSImage? {
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .medium)) else { return nil }
        let out = NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            color.set()
            rect.fill(using: .sourceIn)
            return true
        }
        return out
    }

    private func drawIcon(_ name: String, centerY: CGFloat, centerX: CGFloat, size: CGFloat, color: NSColor) {
        guard let img = symbol(name, size: size, color: color) else { return }
        let r = CGRect(x: centerX - img.size.width / 2, y: centerY - img.size.height / 2, width: img.size.width, height: img.size.height)
        img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func drawGutter() {
        var rows: [(String, CGFloat, Bool)] = [
            ("film", CGFloat(TimelineMetrics.clipY + TimelineMetrics.clipH / 2), true),
            ("plus.magnifyingglass", CGFloat(TimelineMetrics.zoomY + TimelineMetrics.zoomH / 2), true),
            ("cube", CGFloat(TimelineMetrics.markerCenterY), true),
        ]
        if scene.hasCamera { rows.append(("video", CGFloat(TimelineMetrics.cameraY + TimelineMetrics.cameraH / 2), true)) }
        rows += [("mic", CGFloat(scene.micCenterY), hasMic), ("speaker.wave.2", CGFloat(scene.systemCenterY), hasSystem)]
        for (name, y, present) in rows {
            drawIcon(name, centerY: y, centerX: 28, size: 12, color: Self.muted.withAlphaComponent(present ? 0.9 : 0.3))
        }
    }

    private func drawRuler(_ ctx: CGContext, _ v: TimelineViewport) {
        guard v.duration > 0 else { return }
        let steps: [Double] = [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800]
        let step = steps.first { $0 * v.pps >= 76 } ?? 3600
        let first = (v.time(forX: TimelineMetrics.gutter) / step).rounded(.down) * step
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: Self.muted.withAlphaComponent(0.8),
        ]
        var t = max(0, first)
        while v.x(t) < bounds.width {
            if t <= v.duration + 1e-6 {
                let x = CGFloat(v.x(t))
                let m = Int(t) / 60, s = t - Double(m * 60)
                let text = step < 1 ? String(format: "%d:%04.1f", m, s) : String(format: "%d:%02d", m, Int(s.rounded()))
                (text as NSString).draw(at: CGPoint(x: max(x - 12, CGFloat(TimelineMetrics.gutter)), y: CGFloat(TimelineMetrics.rulerY) + 6), withAttributes: attrs)
            }
            t += step
        }
    }

    private func roundedPath(_ r: CGRect, radius: CGFloat? = nil) -> CGPath {
        CGPath(roundedRect: r, cornerWidth: min(radius ?? r.height / 2, r.width / 2), cornerHeight: min(radius ?? r.height / 2, r.height / 2), transform: nil)
    }

    private func drawClips(_ ctx: CGContext, _ v: TimelineViewport) {
        let y = CGFloat(TimelineMetrics.clipY), h = CGFloat(TimelineMetrics.clipH)
        for c in scene.clips {
            let x0 = CGFloat(v.x(c.start)) + 1, x1 = CGFloat(v.x(c.end)) - 1
            guard x1 > x0, x1 > 0, x0 < bounds.width else { continue }
            let rect = CGRect(x: x0, y: y, width: x1 - x0, height: h)
            let path = roundedPath(rect, radius: 5)
            ctx.saveGState()
            if let film = filmstrip, let aspect = video?.aspect, aspect > 0 {
                ctx.addPath(path); ctx.clip()
                ctx.setFillColor(Self.ink.withAlphaComponent(0.08).cgColor)
                ctx.fill(rect)
                let tiles = TimelineScene.filmTiles(clip: c, viewport: v, tileWidth: Double(h) * aspect,
                                                    visibleX: Double(TimelineMetrics.gutter - 4)...Double(bounds.width))
                film.request(tiles.map(\.sourceMillis))
                for tile in tiles {
                    guard let img = film.image(for: tile.sourceMillis) else { continue }
                    drawFlipped(img, in: CGRect(x: CGFloat(tile.x0), y: y, width: h * CGFloat(aspect), height: h), ctx: ctx)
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
                ctx.addPath(path); ctx.clip()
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
                ctx.addPath(path); ctx.clip()
                let colors = [NSColor(srgbRed: 0xE9 / 255, green: 0xE9 / 255, blue: 0xEC / 255, alpha: 1).cgColor,
                              NSColor(srgbRed: 0xE0 / 255, green: 0xE0 / 255, blue: 0xE4 / 255, alpha: 1).cgColor] as CFArray
                if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: rect.minY), end: CGPoint(x: 0, y: rect.maxY), options: [])
                }
            }
            ctx.restoreGState()
            ctx.addPath(path)
            let selected = selection.clipId == c.id
            ctx.setStrokeColor((selected ? Self.accent : Self.ink.withAlphaComponent(0.1)).cgColor)
            ctx.setLineWidth(selected ? 1.5 : 1)
            ctx.strokePath()
            if c.isSpedUp, let pill = TimelineScene.badgeRect(x0: Double(x0), x1: Double(x1), width: TimelineScene.speedBadgeWidth) {
                let label = c.speed == c.speed.rounded() ? "\(Int(c.speed))×" : String(format: "%.1f×", c.speed)
                drawBadge(label, symbol: nil, in: pill, hot: hoverBadge == .speedBadge(c.id), ctx: ctx)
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
            ctx.addPath(roundedPath(CGRect(x: x0, y: y, width: x1 - x0, height: h), radius: 3))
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
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold), .foregroundColor: fg]
        let size = (text as NSString).size(withAttributes: attrs)
        let iconW: CGFloat = symbol == nil ? 0 : 13
        let x = r.midX - (size.width + iconW) / 2
        if let symbol { drawIcon(symbol, centerY: r.midY, centerX: x + 5, size: 8, color: fg) }
        (text as NSString).draw(at: CGPoint(x: x + iconW, y: r.midY - size.height / 2), withAttributes: attrs)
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

    private func drawRangeSelection(_ ctx: CGContext, _ v: TimelineViewport) {
        guard let r = selection.range else { return }
        let x0 = CGFloat(v.x(r.lowerBound)), x1 = CGFloat(v.x(r.upperBound))
        let rect = CGRect(x: x0, y: CGFloat(TimelineMetrics.clipY) - 6, width: max(x1 - x0, 2), height: CGFloat(TimelineMetrics.systemCenterY - TimelineMetrics.clipY) + 30)
        let path = roundedPath(rect, radius: 6)
        ctx.addPath(path)
        ctx.setFillColor(Self.accent.withAlphaComponent(0.07).cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(Self.accent.withAlphaComponent(0.45).cgColor)
        ctx.setLineWidth(1)
        ctx.strokePath()
    }

    private func drawZooms(_ ctx: CGContext, _ v: TimelineViewport) {
        let y = CGFloat(TimelineMetrics.zoomY), h = CGFloat(TimelineMetrics.zoomH)
        for z in scene.zooms {
            let selected = z.id == selectedZoomId
            for piece in z.pieces {
                let x0 = CGFloat(v.x(piece.lowerBound)), x1 = CGFloat(v.x(piece.upperBound))
                guard x1 > x0, x1 > 0, x0 < bounds.width else { continue }
                let rect = CGRect(x: x0, y: y, width: max(x1 - x0, 6), height: h)
                let path = roundedPath(rect, radius: 5)
                ctx.addPath(path)
                ctx.setFillColor((selected ? Self.accent : Self.accent.withAlphaComponent(0.09)).cgColor)
                ctx.fillPath()
                if !selected {
                    ctx.addPath(path)
                    ctx.setStrokeColor(Self.accent.withAlphaComponent(z.origin == .auto ? 0.4 : 0.3).cgColor)
                    ctx.setLineWidth(1)
                    if z.origin == .auto { ctx.setLineDash(phase: 0, lengths: [4, 3]) }
                    ctx.strokePath()
                    ctx.setLineDash(phase: 0, lengths: [])
                }
                let fg: NSColor = selected ? .white : Self.accent
                if rect.width >= 30 { drawIcon("plus.magnifyingglass", centerY: rect.midY, centerX: rect.minX + 15, size: 12, color: fg) }
                if rect.width >= 68 {
                    let label = String(format: "%.1f×", z.scale)
                    let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium), .foregroundColor: fg]
                    let size = (label as NSString).size(withAttributes: attrs)
                    (label as NSString).draw(at: CGPoint(x: rect.minX + 28, y: rect.midY - size.height / 2), withAttributes: attrs)
                }
                if selected, rect.width >= 24 {
                    ctx.setFillColor(NSColor.white.withAlphaComponent(0.85).cgColor)
                    for hx in [rect.minX + 4, rect.maxX - 6] {
                        ctx.addPath(roundedPath(CGRect(x: hx, y: rect.midY - 5, width: 2, height: 10)))
                        ctx.fillPath()
                    }
                }
            }
        }
    }

    /// The camera lane: neutral segments (the accent is for the selected one), a dashed outline for hidden.
    private func drawCameras(_ ctx: CGContext, _ v: TimelineViewport) {
        let y = CGFloat(TimelineMetrics.cameraY), h = CGFloat(TimelineMetrics.cameraH)
        for c in scene.cameras {
            let selected = c.id == selectedCameraId
            for piece in c.pieces {
                let x0 = CGFloat(v.x(piece.lowerBound)), x1 = CGFloat(v.x(piece.upperBound))
                guard x1 > x0, x1 > 0, x0 < bounds.width else { continue }
                let rect = CGRect(x: x0, y: y, width: max(x1 - x0, 6), height: h)
                let path = roundedPath(rect, radius: 5)
                ctx.addPath(path)
                ctx.setFillColor((selected ? Self.accent : Self.ink.withAlphaComponent(c.mode == .full ? 0.1 : 0.04)).cgColor)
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
                    let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5, weight: .medium), .foregroundColor: fg]
                    let label = c.mode == .full ? "Full" : "Hidden"
                    let size = (label as NSString).size(withAttributes: attrs)
                    (label as NSString).draw(at: CGPoint(x: rect.minX + 27, y: rect.midY - size.height / 2), withAttributes: attrs)
                }
                if selected, rect.width >= 24 {
                    // Grab marks only on the segment's real ends, not at every cut or speed change inside it.
                    ctx.setFillColor(NSColor.white.withAlphaComponent(0.85).cgColor)
                    var marks: [CGFloat] = []
                    if piece == c.pieces.first { marks.append(rect.minX + 4) }
                    if piece == c.pieces.last { marks.append(rect.maxX - 6) }
                    for hx in marks {
                        ctx.addPath(roundedPath(CGRect(x: hx, y: rect.midY - 5, width: 2, height: 10)))
                        ctx.fillPath()
                    }
                }
            }
        }
    }

    /// The segment a click would add on the camera lane: a dashed outline with a plus.
    private func drawGhostSlot(_ ctx: CGContext, _ v: TimelineViewport, _ g: ClosedRange<Double>, y: Double, h: Double) {
        let x0 = CGFloat(v.x(g.lowerBound)), x1 = CGFloat(v.x(g.upperBound))
        let rect = CGRect(x: x0, y: CGFloat(y), width: max(x1 - x0, 6), height: CGFloat(h))
        let path = roundedPath(rect, radius: 5)
        ctx.addPath(path)
        ctx.setFillColor(Self.accent.withAlphaComponent(ghostIsDrawing ? 0.14 : 0.05).cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(Self.accent.withAlphaComponent(ghostIsDrawing ? 0.8 : 0.45).cgColor)
        ctx.setLineWidth(1)
        ctx.setLineDash(phase: 0, lengths: [3, 3])
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        if rect.width >= 24 {
            drawIcon("plus", centerY: rect.midY, centerX: rect.minX + 13, size: 10, color: Self.accent.withAlphaComponent(0.8))
        }
        if ghostIsDrawing, rect.width >= 64 {
            let label = String(format: "%.1fs", g.upperBound - g.lowerBound)
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium),
                                                        .foregroundColor: Self.accent]
            let size = (label as NSString).size(withAttributes: attrs)
            (label as NSString).draw(at: CGPoint(x: rect.minX + 26, y: rect.midY - size.height / 2), withAttributes: attrs)
        }
    }

    /// The zoom or keyframe a click would add: a dashed outline with a plus, so the lane explains itself.
    private func drawGhosts(_ ctx: CGContext, _ v: TimelineViewport) {
        if let g = ghostCamera { drawGhostSlot(ctx, v, g, y: TimelineMetrics.cameraY, h: TimelineMetrics.cameraH) }
        if let g = ghostZoom {
            let x0 = CGFloat(v.x(g.lowerBound)), x1 = CGFloat(v.x(g.upperBound))
            let rect = CGRect(x: x0, y: CGFloat(TimelineMetrics.zoomY), width: max(x1 - x0, 6), height: CGFloat(TimelineMetrics.zoomH))
            let path = roundedPath(rect, radius: 5)
            ctx.addPath(path)
            ctx.setFillColor(Self.accent.withAlphaComponent(ghostIsDrawing ? 0.14 : 0.05).cgColor)
            ctx.fillPath()
            ctx.addPath(path)
            ctx.setStrokeColor(Self.accent.withAlphaComponent(ghostIsDrawing ? 0.8 : 0.45).cgColor)
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [3, 3])
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            if rect.width >= 24 {
                drawIcon("plus", centerY: rect.midY, centerX: rect.minX + 13, size: 10, color: Self.accent.withAlphaComponent(0.8))
            }
            if ghostIsDrawing, rect.width >= 64 {
                let label = String(format: "%.1fs", g.upperBound - g.lowerBound)
                let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium),
                                                            .foregroundColor: Self.accent]
                let size = (label as NSString).size(withAttributes: attrs)
                (label as NSString).draw(at: CGPoint(x: rect.minX + 26, y: rect.midY - size.height / 2), withAttributes: attrs)
            }
        }
        if let t = ghostTilt {
            let x = CGFloat(v.x(t)), cy = CGFloat(TimelineMetrics.markerCenterY), d: CGFloat = 5
            ctx.move(to: CGPoint(x: x, y: cy - d)); ctx.addLine(to: CGPoint(x: x + d, y: cy))
            ctx.addLine(to: CGPoint(x: x, y: cy + d)); ctx.addLine(to: CGPoint(x: x - d, y: cy)); ctx.closePath()
            ctx.setStrokeColor(Self.accent.withAlphaComponent(0.7).cgColor)
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [2, 2])
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
        }
    }

    private func drawMarkers(_ ctx: CGContext, _ v: TimelineViewport) {
        // Recorded clicks and keys sit right under the video they happened in, not on the keyframe row (where
        // they read as tilt marks); diamonds below are the only things on that row.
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
        let ky = CGFloat(TimelineMetrics.markerCenterY)
        for k in scene.tilts {
            let x = CGFloat(v.x(k.time))
            guard x >= 0, x <= bounds.width else { continue }
            // A diamond, the usual keyframe mark.
            let d: CGFloat = 5
            ctx.move(to: CGPoint(x: x, y: ky - d)); ctx.addLine(to: CGPoint(x: x + d, y: ky))
            ctx.addLine(to: CGPoint(x: x, y: ky + d)); ctx.addLine(to: CGPoint(x: x - d, y: ky)); ctx.closePath()
            ctx.setFillColor(k.id == selectedTiltId ? Self.accent.cgColor : Self.ink.withAlphaComponent(0.7).cgColor)
            ctx.fillPath()
            if k.id == selectedTiltId {
                let r: CGFloat = 8
                ctx.move(to: CGPoint(x: x, y: ky - r)); ctx.addLine(to: CGPoint(x: x + r, y: ky))
                ctx.addLine(to: CGPoint(x: x, y: ky + r)); ctx.addLine(to: CGPoint(x: x - r, y: ky)); ctx.closePath()
                ctx.setStrokeColor(Self.accent.withAlphaComponent(0.35).cgColor)
                ctx.setLineWidth(1.5)
                ctx.strokePath()
            }
        }
    }

    private func drawWaveform(_ ctx: CGContext, _ v: TimelineViewport, peaks: WaveformPeaks?, present: Bool,
                              centerY: Double, base: NSColor, played: NSColor) {
        guard present else { return }
        let px = CGFloat(v.x(playhead))
        let barW: CGFloat = 2, pitch: CGFloat = 3
        for c in scene.clips {
            let x0 = max(CGFloat(v.x(c.start)) + 2, CGFloat(TimelineMetrics.gutter)), x1 = min(CGFloat(v.x(c.end)) - 2, bounds.width)
            guard x1 > x0 else { continue }
            var x = x0
            while x < x1 {
                let tA = v.time(forX: Double(x)), tB = v.time(forX: Double(x + pitch))
                let sA = c.sourceStart + (tA - c.start) * c.speed, sB = c.sourceStart + (tB - c.start) * c.speed
                var amp: Float = 0
                if let peaks, c.speed <= PreviewAudio.maxStretchSpeed + 1e-9 { amp = peaks.peak(from: sA, to: sB) }
                let hgt = peaks == nil ? 3 : max(3, CGFloat(pow(Double(amp), 0.6)) * CGFloat(2 * TimelineMetrics.waveHalf))
                ctx.setFillColor((x < px ? played : base).cgColor)
                ctx.addPath(roundedPath(CGRect(x: x, y: CGFloat(centerY) - hgt / 2, width: barW, height: hgt), radius: 1.5))
                ctx.fillPath()
                x += pitch
            }
        }
    }

    // MARK: Mouse

    private func timeAt(_ p: CGPoint) -> Double { min(max(viewport.time(forX: Double(p.x)), 0), scene.duration) }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let hit = scene.duration > 0 && p.y >= 34 ? scene.hit(at: p, viewport: viewport) : .empty
        switch hit {
        case .zoomEdge, .cameraEdge: NSCursor.resizeLeftRight.set()
        case .zoomBody, .tilt, .cameraBody: NSCursor.openHand.set()
        case .idleBadge, .speedBadge: NSCursor.pointingHand.set()
        default: NSCursor.arrow.set()
        }
        switch hit { case .idleBadge, .speedBadge: hoverBadge = hit; default: hoverBadge = nil }
        // Skimming: while paused the stage follows the pointer, so the timeline is a scrubbable contact sheet.
        skimTime = !isPlaying && scene.duration > 0 && p.x >= CGFloat(TimelineMetrics.gutter) ? timeAt(p) : nil
        ghostIsDrawing = false
        ghostZoom = hit == .zoomLane ? scene.newZoomSlot(at: timeAt(p)) : nil
        ghostTilt = hit == .tiltLane ? timeAt(p) : nil
        ghostCamera = hit == .cameraLane ? scene.newCameraSlot(at: timeAt(p)) : nil
    }

    override func mouseExited(with event: NSEvent) {
        guard mode == .idle else { return }
        ghostZoom = nil
        ghostTilt = nil
        ghostCamera = nil
        hoverBadge = nil
        skimTime = nil
        NSCursor.arrow.set()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        let menu = NSMenu()
        switch scene.hit(at: p, viewport: viewport) {
        case .zoomBody(let id), .zoomEdge(let id, _):
            menu.addItem(ClosureMenuItem(title: "Delete Zoom") { [weak self] in self?.actions.removeZoom(id) })
        case .tilt(let id):
            menu.addItem(ClosureMenuItem(title: "Delete Keyframe") { [weak self] in self?.actions.removeTilt(id) })
        case .cameraBody(let id), .cameraEdge(let id, _):
            let mode = scene.cameras.first { $0.id == id }?.mode
            for (title, m) in [("Full", CameraMode.full), ("Hidden", CameraMode.hidden)] {
                let item = ClosureMenuItem(title: title) { [weak self] in self?.actions.setCameraMode(id, m) }
                item.state = mode == m ? .on : .off
                menu.addItem(item)
            }
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(title: "Delete Segment") { [weak self] in self?.actions.removeCamera(id) })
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
            mode = .pendingCreate(startTime: timeAt(p), startX: Double(p.x))
        case .tilt(let id):
            let t = scene.tilts.first { $0.id == id }?.time ?? timeAt(p)
            actions.tiltTapped(id, t)
            mode = .pendingTiltMove(id, startX: Double(p.x))
        case .tiltLane:
            mode = .pendingTilt(startTime: timeAt(p), startX: Double(p.x))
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
            mode = .pendingCameraCreate(startTime: timeAt(p), startX: Double(p.x))
        case .idleBadge(let i):
            hoverBadge = nil
            actions.speedUpIdle(i)
            mode = .idle
        case .speedBadge(let id):
            hoverBadge = nil
            actions.normalSpeed(id)
            mode = .idle
        case .clip, .empty:
            mode = .pendingRange(startTime: timeAt(p), startX: Double(p.x))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        switch mode {
        case .scrub:
            actions.seek(timeAt(p))
        case .resize(let id, let edge):
            lastResizeTime = timeAt(p)
            actions.resizeChanged(id, edge, lastResizeTime)
        case .pendingRange(let start, let startX), .pendingTilt(let start, let startX):
            if abs(Double(p.x) - startX) > TimelineMetrics.dragSlop {
                ghostTilt = nil
                mode = .range(startTime: start)
                actions.selectClip(nil)
                actions.selectRange(rangeBetween(start, timeAt(p)))
            }
        case .pendingMove(let id, let grab, let startX):
            if abs(Double(p.x) - startX) > TimelineMetrics.dragSlop {
                mode = .move(id, grab: grab)
                NSCursor.closedHand.set()
                lastMoveStart = timeAt(p) - grab
                actions.moveChanged(id, lastMoveStart)
            }
        case .move(let id, let grab):
            lastMoveStart = timeAt(p) - grab
            actions.moveChanged(id, lastMoveStart)
        case .pendingCreate(let start, let startX):
            if abs(Double(p.x) - startX) > TimelineMetrics.dragSlop {
                mode = .create(startTime: start)
                ghostIsDrawing = true
                ghostZoom = scene.newZoomSlot(from: start, to: timeAt(p))
            }
        case .create(let start):
            ghostIsDrawing = true
            ghostZoom = scene.newZoomSlot(from: start, to: timeAt(p))
        case .range(let start):
            actions.selectRange(rangeBetween(start, timeAt(p)))
        case .pendingTiltMove(let id, let startX):
            if abs(Double(p.x) - startX) > TimelineMetrics.dragSlop {
                mode = .tiltMove(id)
                NSCursor.closedHand.set()
                actions.tiltMoveChanged(id, timeAt(p))
            }
        case .tiltMove(let id):
            actions.tiltMoveChanged(id, timeAt(p))
        case .cameraResize(let id, let edge):
            lastResizeTime = timeAt(p)
            cameraDragged = true
            actions.cameraResizeChanged(id, edge, lastResizeTime)
        case .pendingCameraMove(let id, let grab, let startX):
            if abs(Double(p.x) - startX) > TimelineMetrics.dragSlop {
                mode = .cameraMove(id, grab: grab)
                NSCursor.closedHand.set()
                lastMoveStart = timeAt(p) - grab
                actions.cameraMoveChanged(id, lastMoveStart)
            }
        case .cameraMove(let id, let grab):
            lastMoveStart = timeAt(p) - grab
            actions.cameraMoveChanged(id, lastMoveStart)
        case .pendingCameraCreate(let start, let startX):
            if abs(Double(p.x) - startX) > TimelineMetrics.dragSlop {
                mode = .cameraCreate(startTime: start)
                ghostIsDrawing = true
                ghostCamera = scene.newCameraSlot(from: start, to: timeAt(p))
            }
        case .cameraCreate(let start):
            ghostIsDrawing = true
            ghostCamera = scene.newCameraSlot(from: start, to: timeAt(p))
        case .idle: break
        }
    }

    private func rangeBetween(_ a: Double, _ b: Double) -> ClosedRange<Double> { min(a, b)...max(a, b) }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        switch mode {
        case .resize(let id, let edge):
            actions.resizeEnded(id, edge, lastResizeTime)
        case .move(let id, _):
            actions.moveEnded(id, lastMoveStart)
            NSCursor.openHand.set()
        case .tiltMove(let id):
            actions.tiltMoveEnded(id, timeAt(p))
            NSCursor.openHand.set()
        case .pendingCreate(let t, _):
            ghostZoom = nil
            if let slot = scene.newZoomSlot(at: t) { actions.addZoom(slot) }
        case .create(let start):
            ghostZoom = nil
            ghostIsDrawing = false
            if let slot = scene.newZoomSlot(from: start, to: timeAt(p)) { actions.addZoom(slot) }
        case .cameraResize(let id, let edge):
            if cameraDragged { actions.cameraResizeEnded(id, edge, lastResizeTime) }
            cameraDragged = false
        case .cameraMove(let id, _):
            actions.cameraMoveEnded(id, lastMoveStart)
            NSCursor.openHand.set()
        case .pendingCameraCreate(let t, _):
            ghostCamera = nil
            if let slot = scene.newCameraSlot(at: t) { actions.addCamera(slot) }
        case .cameraCreate(let start):
            ghostCamera = nil
            ghostIsDrawing = false
            if let slot = scene.newCameraSlot(from: start, to: timeAt(p)) { actions.addCamera(slot) }
        case .pendingTilt(let t, _):
            ghostTilt = nil
            actions.addTilt(t)
        case .pendingRange(let t, _):
            // A plain click: seek there and select the clip under it.
            actions.seek(t)
            actions.selectRange(nil)
            if case .clip(let id) = scene.hit(at: p, viewport: viewport) { actions.selectClip(id) } else { actions.selectClip(nil) }
        default: break
        }
        mode = .idle
    }

    // MARK: Scroll, zoom, keys

    override func scrollWheel(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
            let factor = exp(Double(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 0.01 : 0.05))
            viewport.zoom(by: factor, anchorX: Double(p.x))
        } else {
            let dx = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : (event.modifierFlags.contains(.shift) ? event.scrollingDeltaY : 0)
            viewport.scrollX -= Double(dx)
            viewport.clamp()
        }
        needsDisplay = true
        positionPlayhead()
        positionSkim()
    }

    override func magnify(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        viewport.zoom(by: 1 + Double(event.magnification), anchorX: Double(p.x))
        needsDisplay = true
        positionPlayhead()
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 51, 117: actions.deleteSelection()
        case 49: actions.togglePlay()
        case 1 where event.modifierFlags.intersection([.command, .control, .option]).isEmpty: actions.split()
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
        v.isPlaying = model.playback.isPlaying
        v.scene = model.scene
        v.selection = model.selection
        v.selectedZoomId = model.selectedZoomId
        v.selectedTiltId = model.selectedTiltId
        v.selectedCameraId = model.selectedCameraId
        v.micPeaks = model.micPeaks
        v.systemPeaks = model.systemPeaks
        v.hasMic = model.committedProject.sources.mic != nil
        v.hasSystem = model.committedProject.sources.system != nil
        let screen = model.committedProject.sources.screen
        if let size = screen.size, size.count == 2, size[1] > 0 {
            v.video = (model.session.package.url.appendingPathComponent(screen.file), Double(size[0]) / Double(size[1]))
        }
        v.playhead = model.playback.time
    }

    private func configure(_ v: TimelineCanvasView) {
        let m = model
        v.actions = TimelineActions(
            seek: { m.seek(to: $0) },
            selectZoom: { m.selectZoom($0) },
            resizeChanged: { m.timelineResizeChanged(id: $0, edge: $1, to: $2) },
            resizeEnded: { m.timelineResizeEnded(id: $0, edge: $1, to: $2) },
            selectClip: { id in if id == nil { m.clearSelection() } else { m.selectClip(id) } },
            selectRange: { m.selectRange($0) },
            tiltTapped: { id, _ in m.selectTilt(id) },
            addZoom: { m.addZoom(over: $0) },
            moveChanged: { m.timelineMoveChanged(id: $0, to: $1) },
            moveEnded: { m.timelineMoveEnded(id: $0, to: $1) },
            addTilt: { m.addTilt(atTimeline: $0) },
            speedUpIdle: { i in if i < m.scene.idle.count { m.commit("Speed up idle", TimelineScene.speedUpOps(m.scene.idle[i])) } },
            normalSpeed: { id in if let c = m.scene.clips.first(where: { $0.id == id }) { m.commit("Normal speed", TimelineScene.normalSpeedOps(c)) } },
            skim: { m.skimTime = m.isFraming ? nil : $0 },
            removeZoom: { m.removeZoom($0) },
            removeTilt: { m.removeTilt($0) },
            deleteSelection: { m.deleteSelection() },
            split: { m.split() },
            togglePlay: { m.playback.togglePlay() },
            tiltMoveChanged: { m.tiltMoveChanged(id: $0, to: $1) },
            tiltMoveEnded: { m.tiltMoveEnded(id: $0, to: $1) },
            selectCamera: { m.selectCamera($0) },
            cameraResizeChanged: { m.cameraResizeChanged(id: $0, edge: $1, to: $2) },
            cameraResizeEnded: { m.cameraResizeEnded(id: $0, edge: $1, to: $2) },
            cameraMoveChanged: { m.cameraMoveChanged(id: $0, to: $1) },
            cameraMoveEnded: { m.cameraMoveEnded(id: $0, to: $1) },
            addCamera: { m.addCamera(over: $0) },
            setCameraMode: { m.setCameraMode($0, $1) },
            removeCamera: { m.removeCamera($0) })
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
