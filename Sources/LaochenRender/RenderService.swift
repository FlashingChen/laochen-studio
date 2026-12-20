import CoreGraphics
import CoreText
import Foundation
import ImageIO
import LaochenCore
import UniformTypeIdentifiers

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
    public var frames: [RenderGridFrame]
}

public enum RenderService {
    public static let maxGridFrames = 25
    private static let gridGutter = 8

    /// Renders one timeline moment of a project snapshot to a PNG.
    public static func renderFrame(project: Project, packageURL: URL, time: Double, canvas: CanvasSize, output: URL) async throws -> RenderFrameResult {
        let renderer = try await ProjectRenderer.open(project: project, packageURL: packageURL,
                                                      cursorTrack: Exporter.loadCursor(project: project, packageURL: packageURL))
        let box = Box(renderer)
        let d: FrameDescription = try await Task.detached { try box.value.renderPNG(timelineTime: time, canvas: canvas, to: output) }.value
        return RenderFrameResult(
            path: output.path, width: canvas.width, height: canvas.height, timelineTime: d.timelineTime, sourceTime: d.sourceTime,
            speed: d.speed, zoomAmount: d.zoom.amount, zoomScale: d.zoom.effectiveScale,
            tilt: tiltDictionary(d.tilt),
            cursorVisible: d.cursor != nil, clickEffects: d.clicks.count)
    }

    /// Renders multiple timeline moments using one `ProjectRenderer` and composites a timestamped contact sheet.
    public static func renderGrid(project: Project, packageURL: URL, times: [Double], tileWidth: Int = 640,
                                  columns: Int? = nil, aspect: String? = nil, out: URL) async throws -> RenderGridResult {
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
        let tileCanvas = try OutputSizing.resolve(aspect: aspect, resolution: nil, width: tileWidth,
                                                  defaults: project.export, sourceSize: project.sources.screen.size)
        let cols = columns.map { min($0, times.count) } ?? (times.count <= 2 ? times.count : (times.count <= 4 ? 2 : 3))
        let rows = (times.count + cols - 1) / cols

        let renderer = try await ProjectRenderer.open(
            project: project, packageURL: packageURL,
            cursorTrack: Exporter.loadCursor(project: project, packageURL: packageURL)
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
                                columns: cols, rows: rows, frames: frames)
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

        let tileInfo = CGBitmapInfo(rawValue: bitmapInfo)
        for (index, item) in tiles.enumerated() {
            let col = index % cols
            let row = index / cols
            let x = gridGutter + col * (tileCanvas.width + gridGutter)
            let y = totalHeight - gridGutter - (row + 1) * tileCanvas.height - row * gridGutter
            let rect = CGRect(x: x, y: y, width: tileCanvas.width, height: tileCanvas.height)
            guard let provider = CGDataProvider(data: Data(item.bytes) as CFData),
                  let tileImage = CGImage(width: tileCanvas.width, height: tileCanvas.height, bitsPerComponent: 8,
                                          bitsPerPixel: 32, bytesPerRow: tileCanvas.width * 4, space: colorSpace,
                                          bitmapInfo: tileInfo, provider: provider, decode: nil,
                                          shouldInterpolate: false, intent: .defaultIntent) else {
                throw LaochenError(.renderFailed, "Cannot build tile image.")
            }
            ctx.draw(tileImage, in: rect)
            drawTimestampPill(in: ctx, tileRect: rect, seconds: item.description.timelineTime, colorSpace: colorSpace)
        }

        guard let sheet = ctx.makeImage() else {
            throw LaochenError(.renderFailed, "Cannot finalize contact sheet image.")
        }
        let ext = url.pathExtension.lowercased()
        let isJPEG = ext == "jpg" || ext == "jpeg"
        let uti = (isJPEG ? UTType.jpeg : UTType.png).identifier as CFString
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, uti, 1, nil) else {
            throw LaochenError(.ioError, "Cannot encode contact sheet for \(url.path).")
        }
        let props: CFDictionary? = isJPEG ? [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary : nil
        CGImageDestinationAddImage(dest, sheet, props)
        guard CGImageDestinationFinalize(dest) else {
            throw LaochenError(.ioError, "Cannot finalize contact sheet image for \(url.path).")
        }
        do {
            try (data as Data).write(to: url, options: .atomic)
        } catch {
            throw LaochenError(.ioError, "Cannot write contact sheet to \(url.path): \(error.localizedDescription)")
        }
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
