import Foundation
import LaochenCore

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

public enum RenderService {
    /// Renders one timeline moment of a project snapshot to a PNG.
    public static func renderFrame(project: Project, packageURL: URL, time: Double, canvas: CanvasSize, output: URL) async throws -> RenderFrameResult {
        let renderer = try await ProjectRenderer.open(project: project, packageURL: packageURL,
                                                      cursorTrack: Exporter.loadCursor(project: project, packageURL: packageURL))
        let box = Box(renderer)
        let d: FrameDescription = try await Task.detached { try box.value.renderPNG(timelineTime: time, canvas: canvas, to: output) }.value
        return RenderFrameResult(
            path: output.path, width: canvas.width, height: canvas.height, timelineTime: d.timelineTime, sourceTime: d.sourceTime,
            speed: d.speed, zoomAmount: d.zoom.amount, zoomScale: d.zoom.effectiveScale,
            tilt: [
                "rotateX": d.tilt.rotateX,
                "rotateY": d.tilt.rotateY,
                "rotateZ": d.tilt.rotateZ,
                "perspective": d.tilt.perspective,
                "scale": d.tilt.scale,
                "offsetX": d.tilt.offsetX,
                "offsetY": d.tilt.offsetY,
            ],
            cursorVisible: d.cursor != nil, clickEffects: d.clicks.count)
    }

    private final class Box: @unchecked Sendable {
        let value: ProjectRenderer
        init(_ v: ProjectRenderer) { value = v }
    }
}
