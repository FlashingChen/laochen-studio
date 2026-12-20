import CoreGraphics
import CoreText
import Foundation
import ImageIO
import LaochenCore
import UniformTypeIdentifiers

public enum RenderLayer: String, Codable, Sendable, CaseIterable {
    case composed, cursor, clean

    public static func parse(_ text: String) throws -> RenderLayer {
        guard let layer = RenderLayer(rawValue: text.lowercased().trimmingCharacters(in: .whitespaces)) else {
            throw LaochenError(.invalidValue, "Unknown layer \"\(text)\".", hint: "Use composed, cursor, or clean.")
        }
        return layer
    }
}

/// What `render --frame` reports.
public struct RenderFrameResult: Codable, Equatable, Sendable {
    public var path: String
    public var width: Int
    public var height: Int
    public var timelineTime: Double
    public var sourceTime: Double
    public var speed: Double
    /// Zoom state at that moment: 0 = none, 1 = fully zoomed.
    public var zoomAmount: Double
    public var zoomScale: Double
    public var tilt: [String: Double]
    public var cursorVisible: Bool
    public var clickEffects: Int
    public var layer: String
    public var bytes: Int
}

/// Per-frame metadata reported by `render --frames` / `render.grid`.
public struct RenderGridFrame: Codable, Equatable, Sendable {
    public var timelineTime: Double
    public var sourceTime: Double
    public var zoom: Double
    public var tilt: [String: Double]
}

/// What `render --frames` / `render.grid` reports.
public struct RenderGridResult: Codable, Equatable, Sendable {
    public var out: String
    public var width: Int
    public var height: Int
    public var columns: Int
    public var rows: Int
    public var layer: String
    public var frames: [RenderGridFrame]
}

public enum RenderService {
    public static let maxGridFrames = 25
    private static let gridGutter = 8

    public static func applyLayer(_ layer: RenderLayer, to project: Project) -> Project {
        switch layer {
        case .composed:
            return project
        case .clean, .cursor:
            var copy = project
            copy.style.padding = 0
            copy.style.paddings = [:]
            copy.style.cornerRadius = 0
            copy.style.shadow = Shadow(radius: 0, opacity: 0, offsetY: 0)
            copy.sources.camera = nil
            copy.tiltSegments = []
            copy.zoomSegments = []
            copy.cursor.visible = (layer == .cursor)
            return copy
        }
    }

    public static func effectiveAspect(_ aspect: String?, layer: RenderLayer) -> String? {
        if let aspect { return aspect }
        return layer == .composed ? nil : "source"
    }

    public static func rangeTimes(from: Double, to: Double, every: Double, maxFrames: Int = maxGridFrames) throws -> [Double] {
        guard from.isFinite, to.isFinite, from >= 0 else {
            throw LaochenError(.invalidTime, "Range start and end must be finite and non-negative.")
        }
        guard to >= from else {
            throw LaochenError(.invalidRange, "Range end (\(to)) must be >= start (\(from)).")
        }
        guard every.isFinite, every > 0 else {
            throw LaochenError(.invalidValue, "Step (--every) must be positive.")
        }
        guard maxFrames >= 1 else {
            throw LaochenError(.invalidValue, "maxFrames must be at least 1.")
        }
        if to - from <= 1e-9 {
            return [from]
        }
        let estimatedCount = floor((to - from + 1e-9) / every) + 1
        if estimatedCount > Double(maxFrames) {
            if maxFrames == 1 { return [from] }
            return (0..<maxFrames).map { i in from + (to - from) * Double(i) / Double(maxFrames - 1) }
        }
        let count = Int(estimatedCount)
        return (0..<count).map { i in min(from + Double(i) * every, to) }
    }

    /// Renders one timeline moment of a project snapshot to a PNG or JPEG (by extension).
    public static func renderFrame(project: Project, packageURL: URL, time: Double, canvas: CanvasSize,
                                   output: URL, layer: RenderLayer = .composed) async throws -> RenderFrameResult {
        let effectiveProject = applyLayer(layer, to: project)
        let cursorTrack = layer == .clean ? nil : Exporter.loadCursor(project: effectiveProject, packageURL: packageURL)
        let renderer = try await ProjectRenderer.open(project: effectiveProject, packageURL: packageURL, cursorTrack: cursorTrack)
        let box = Box(renderer)
        let (bytes, d): ([UInt8], FrameDescription) = try await Task.detached {
            try box.value.renderBGRA(timelineTime: time, canvas: canvas)
        }.value
        let image = try makeCGImage(bgra: bytes, width: canvas.width, height: canvas.height)
        try writeEncodedImage(image, to: output, quality: 0.90)
        let fileBytes = (try? FileManager.default.attributesOfItem(atPath: output.path)[.size] as? Int) ?? 0
        return RenderFrameResult(
            path: output.path, width: canvas.width, height: canvas.height, timelineTime: d.timelineTime, sourceTime: d.sourceTime,
            speed: d.speed, zoomAmount: d.zoom.amount, zoomScale: d.zoom.effectiveScale,
            tilt: tiltDictionary(d.tilt),
            cursorVisible: d.cursor != nil, clickEffects: d.clicks.count,
            layer: layer.rawValue, bytes: fileBytes)
    }

    /// Renders multiple timeline moments using one `ProjectRenderer` and composites a timestamped contact sheet.
    public static func renderGrid(project: Project, packageURL: URL, times: [Double], tileWidth: Int = 640,
                                  columns: Int? = nil, aspect: String? = nil, layer: RenderLayer = .composed,
                                  out: URL) async throws -> RenderGridResult {
        guard !times.isEmpty else {
            throw LaochenError(.invalidValue, "At least one frame time is required.")
        }
        guard times.count <= maxGridFrames else {
            throw LaochenError(.invalidValue, "Too many frames (\(times.count)); maximum is \(maxGridFrames).")
        }
        for t in times {
            guard t.isFinite, t >= 0 else {
                throw LaochenError(.invalidTime, "Frame times must be finite and non-negative.")
            }
        }
        if let columns {
            guard columns >= 1 else {
                throw LaochenError(.invalidValue, "Columns must be at least 1.")
            }
        }
        let effectiveProject = applyLayer(layer, to: project)
        let resolvedAspect = effectiveAspect(aspect, layer: layer)
        let tileCanvas = try OutputSizing.resolve(aspect: resolvedAspect, resolution: nil, width: tileWidth,
                                                  defaults: effectiveProject.export, sourceSize: effectiveProject.sources.screen.size)
        let cols = columns.map { min($0, times.count) } ?? (times.count <= 2 ? times.count : (times.count <= 4 ? 2 : 3))
        let rows = (times.count + cols - 1) / cols

        let cursorTrack = layer == .clean ? nil : Exporter.loadCursor(project: effectiveProject, packageURL: packageURL)
        let renderer = try await ProjectRenderer.open(
            project: effectiveProject, packageURL: packageURL, cursorTrack: cursorTrack
        )
        let box = Box(renderer)
        let rendered: [(bytes: [UInt8], description: FrameDescription)] = try await Task.detached {
            try times.map { t in
                try box.value.renderBGRA(timelineTime: t, canvas: tileCanvas)
            }
        }.value

        let totalWidth = cols * tileCanvas.width + (cols + 1) * gridGutter
        let totalHeight = rows * tileCanvas.height + (rows + 1) * gridGutter
        try writeContactSheet(tiles: rendered, tileCanvas: tileCanvas, cols: cols, rows: rows,
                              totalWidth: totalWidth, totalHeight: totalHeight, to: out)

        let frames = rendered.map { _, d in
            RenderGridFrame(timelineTime: d.timelineTime, sourceTime: d.sourceTime,
                            zoom: d.zoom.effectiveScale, tilt: tiltDictionary(d.tilt))
        }
        return RenderGridResult(out: out.path, width: totalWidth, height: totalHeight,
                                columns: cols, rows: rows, layer: layer.rawValue, frames: frames)
    }

    static func makeCGImage(bgra: [UInt8], width: Int, height: Int,
                            colorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!) throws -> CGImage {
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let provider = CGDataProvider(data: Data(bgra) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: colorSpace,
                                  bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw LaochenError(.renderFailed, "Cannot build CGImage from rendered buffer.")
        }
        return image
    }

    static func writeEncodedImage(_ image: CGImage, to url: URL, quality: Double = 0.88) throws {
        let ext = url.pathExtension.lowercased()
        let isJPEG = ext == "jpg" || ext == "jpeg"
        let uti = (isJPEG ? UTType.jpeg : UTType.png).identifier as CFString
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, uti, 1, nil) else {
            throw LaochenError(.ioError, "Cannot encode image for \(url.path).")
        }
        let props: CFDictionary? = isJPEG ? [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary : nil
        CGImageDestinationAddImage(dest, image, props)
        guard CGImageDestinationFinalize(dest) else {
            throw LaochenError(.ioError, "Cannot finalize image for \(url.path).")
        }
        do {
            try (data as Data).write(to: url, options: .atomic)
        } catch {
            throw LaochenError(.ioError, "Cannot write image to \(url.path): \(error.localizedDescription)")
        }
    }

    static func formatTimestamp(_ seconds: Double) -> String {
        let totalCentis = max(0, Int((seconds * 100).rounded()))
        let mins = totalCentis / 6000
        let secs = (totalCentis % 6000) / 100
        let centis = totalCentis % 100
        return String(format: "%02d:%02d.%02d", mins, secs, centis)
    }

    private static func tiltDictionary(_ t: TiltState) -> [String: Double] {
        [
            "rotateX": t.rotateX,
            "rotateY": t.rotateY,
            "rotateZ": t.rotateZ,
            "perspective": t.perspective,
            "scale": t.scale,
            "offsetX": t.offsetX,
            "offsetY": t.offsetY,
        ]
    }

    private static func writeContactSheet(tiles: [(bytes: [UInt8], description: FrameDescription)],
                                          tileCanvas: CanvasSize, cols: Int, rows: Int,
                                          totalWidth: Int, totalHeight: Int, to url: URL) throws {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let bitmapInfo = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(data: nil, width: totalWidth, height: totalHeight, bitsPerComponent: 8,
                                  bytesPerRow: totalWidth * 4, space: colorSpace, bitmapInfo: bitmapInfo) else {
            throw LaochenError(.renderFailed, "Cannot allocate contact sheet context.")
        }
        // Dark gutter #141418
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0x14 / 255.0, 0x14 / 255.0, 0x18 / 255.0, 1.0])!)
        ctx.fill(CGRect(x: 0, y: 0, width: totalWidth, height: totalHeight))

        for (index, item) in tiles.enumerated() {
            let col = index % cols
            let row = index / cols
            let x = gridGutter + col * (tileCanvas.width + gridGutter)
            let y = totalHeight - gridGutter - (row + 1) * tileCanvas.height - row * gridGutter
            let rect = CGRect(x: x, y: y, width: tileCanvas.width, height: tileCanvas.height)
            let tileImage = try makeCGImage(bgra: item.bytes, width: tileCanvas.width, height: tileCanvas.height, colorSpace: colorSpace)
            ctx.draw(tileImage, in: rect)
            drawTimestampPill(in: ctx, tileRect: rect, seconds: item.description.timelineTime, colorSpace: colorSpace)
        }

        guard let sheet = ctx.makeImage() else {
            throw LaochenError(.renderFailed, "Cannot finalize contact sheet image.")
        }
        try writeEncodedImage(sheet, to: url, quality: 0.88)
    }

    private static func drawTimestampPill(in ctx: CGContext, tileRect: CGRect, seconds: Double, colorSpace: CGColorSpace) {
        let label = formatTimestamp(seconds)
        let fontSize = CGFloat(max(11.0, min(18.0, Double(tileRect.width) * 0.024)))
        let font = CTFontCreateWithName("Menlo-Bold" as CFString, fontSize, nil)
        let white = CGColor(colorSpace: colorSpace, components: [1, 1, 1, 1])!
        let attrs = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: white] as CFDictionary
        guard let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, label as CFString, attrs) else { return }
        let line = CTLineCreateWithAttributedString(attrStr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let textWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))

        let padX = max(6, fontSize * 0.5)
        let padY = max(3, fontSize * 0.28)
        let pillW = ceil(textWidth + padX * 2)
        let pillH = ceil(ascent + descent + padY * 2)
        let inset = max(6, tileRect.width * 0.015)
        let pillX = tileRect.minX + inset
        let pillY = tileRect.maxY - inset - pillH
        let pillRect = CGRect(x: pillX, y: pillY, width: pillW, height: pillH)
        let radius = pillH * 0.35
        let path = CGPath(roundedRect: pillRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.04, 0.04, 0.06, 0.82])!)
        ctx.fillPath()

        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1, 1, 1, 0.25])!)
        ctx.setLineWidth(1)
        ctx.strokePath()

        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: pillX + (pillW - textWidth) / 2, y: pillY + padY + descent)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private final class Box: @unchecked Sendable {
        let value: ProjectRenderer
        init(_ v: ProjectRenderer) { value = v }
    }
}
