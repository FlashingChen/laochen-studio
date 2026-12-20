import CoreGraphics
import Foundation
import ImageIO
import LaochenCore
import UniformTypeIdentifiers

public struct GifExportResult: Codable, Equatable, Sendable {
    public var out: String
    public var format: String
    public var width: Int
    public var height: Int
    public var fps: Double
    public var frames: Int
    public var duration: Double
    public var bytes: Int
    public var layer: String
    public var timelineStart: Double
    public var timelineEnd: Double
}

public enum GifExporter {
    public static func export(
        project: Project,
        packageURL: URL,
        out: URL,
        range: ClosedRange<Double>? = nil,
        aspect: String? = nil,
        width: Int = 900,
        fps: Double = 12,
        layer: RenderLayer = .composed,
        cancel: CancellationFlag = CancellationFlag(),
        progress: (@Sendable (ExportProgress) -> Void)? = nil
    ) async throws -> GifExportResult {
        let started = Date()
        guard fps.isFinite, fps >= 1, fps <= 30 else {
            throw LaochenError(.invalidValue, "GIF fps must be between 1 and 30.", hint: "Use a rate like 10, 12, or 15.")
        }
        guard (160...1920).contains(width) else {
            throw LaochenError(.invalidValue, "GIF width must be between 160 and 1920 pixels.")
        }
        let timelineDuration = project.timelineDuration
        guard timelineDuration > 0 else {
            throw LaochenError(.emptyTimeline, "The timeline is empty.")
        }

        let start: Double
        let end: Double
        if let range {
            start = max(0, range.lowerBound)
            end = min(timelineDuration, range.upperBound)
            guard end > start + 1e-6 else {
                throw LaochenError(
                    .invalidRange,
                    "GIF range must have end > start within 0...\(String(format: "%.3f", timelineDuration))."
                )
            }
        } else {
            start = 0
            end = timelineDuration
        }
        let clipDuration = end - start
        let frameCount = max(1, Int((clipDuration * fps + 1e-6).rounded(.down)))

        let effectiveProject = RenderService.applyLayer(layer, to: project)
        let resolvedAspect = RenderService.effectiveAspect(aspect, layer: layer)
        let canvas = try OutputSizing.resolve(
            aspect: resolvedAspect,
            resolution: nil,
            width: width,
            defaults: effectiveProject.export,
            sourceSize: effectiveProject.sources.screen.size
        )

        let cursorTrack = layer == .clean ? nil : Exporter.loadCursor(project: effectiveProject, packageURL: packageURL)
        let renderer = try await ProjectRenderer.open(
            project: effectiveProject,
            packageURL: packageURL,
            cursorTrack: cursorTrack
        )
        renderer.shutter = FrameComposer.shutterFraction / fps

        let box = RendererBox(renderer)
        let tempURL = out.deletingLastPathComponent()
            .appendingPathComponent(".\(out.lastPathComponent).tmp-\(UUID().uuidString).gif")

        try await Task.detached(priority: .userInitiated) {
            defer { Exporter.removeTempArtifacts(for: tempURL) }
            try autoreleasepool {
                guard let dest = CGImageDestinationCreateWithURL(
                    tempURL as CFURL,
                    UTType.gif.identifier as CFString,
                    frameCount,
                    nil
                ) else {
                    throw LaochenError(.exportFailed, "Cannot create GIF destination at \(out.path).")
                }

                let fileProperties: CFDictionary = [
                    kCGImagePropertyGIFDictionary: [
                        kCGImagePropertyGIFLoopCount: 0
                    ]
                ] as CFDictionary
                CGImageDestinationSetProperties(dest, fileProperties)

                let delay = 1.0 / fps
                let frameProperties: CFDictionary = [
                    kCGImagePropertyGIFDictionary: [
                        kCGImagePropertyGIFDelayTime: delay,
                        kCGImagePropertyGIFUnclampedDelayTime: delay
                    ]
                ] as CFDictionary
                let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

                progress?(ExportProgress(framesDone: 0, totalFrames: frameCount, fraction: 0, elapsed: 0))

                for i in 0..<frameCount {
                    if cancel.isCancelled || Task.isCancelled {
                        throw LaochenError(.exportCancelled, "The export was cancelled.")
                    }
                    let t = min(end, start + Double(i) / fps)
                    let (bgra, _) = try box.value.renderBGRA(timelineTime: t, canvas: canvas)
                    if cancel.isCancelled || Task.isCancelled {
                        throw LaochenError(.exportCancelled, "The export was cancelled.")
                    }
                    let cgImage = try RenderService.makeCGImage(
                        bgra: bgra,
                        width: canvas.width,
                        height: canvas.height,
                        colorSpace: colorSpace
                    )
                    CGImageDestinationAddImage(dest, cgImage, frameProperties)
                    let done = i + 1
                    progress?(ExportProgress(
                        framesDone: done,
                        totalFrames: frameCount,
                        fraction: Double(done) / Double(frameCount),
                        elapsed: Date().timeIntervalSince(started)
                    ))
                }

                if cancel.isCancelled || Task.isCancelled {
                    throw LaochenError(.exportCancelled, "The export was cancelled.")
                }

                guard CGImageDestinationFinalize(dest) else {
                    throw LaochenError(.exportFailed, "Cannot finalize GIF at \(out.path).")
                }
            }

            try Exporter.replaceAtomically(at: out, with: tempURL)
        }.value

        let fileBytes = (try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? Int) ?? 0
        return GifExportResult(
            out: out.path,
            format: "gif",
            width: canvas.width,
            height: canvas.height,
            fps: fps,
            frames: frameCount,
            duration: clipDuration,
            bytes: fileBytes,
            layer: layer.rawValue,
            timelineStart: start,
            timelineEnd: end
        )
    }

    private final class RendererBox: @unchecked Sendable {
        let value: ProjectRenderer
        init(_ value: ProjectRenderer) { self.value = value }
    }
}
