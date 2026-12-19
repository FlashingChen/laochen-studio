import CoreVideo
import Foundation
import LaochenCore
@testable import LaochenRender
import Metal
import XCTest

/// Timing probe for the preview's per-frame work on a real package. Skipped unless `LAOCHEN_PERF_PKG` names a
/// `.laochen` package. Prints milliseconds; asserts nothing.
final class PerfProbeTests: XCTestCase {
    private func ms(_ n: Int = 1, _ body: () throws -> Void) rethrows -> Double {
        let t0 = CFAbsoluteTimeGetCurrent()
        for _ in 0..<n { try body() }
        return (CFAbsoluteTimeGetCurrent() - t0) * 1000 / Double(n)
    }

    func testProbe() async throws {
        guard let path = ProcessInfo.processInfo.environment["LAOCHEN_PERF_PKG"] else { throw XCTSkip("LAOCHEN_PERF_PKG not set") }
        let url = URL(fileURLWithPath: path)
        let (pkg, project) = try ProjectPackage.open(at: url)
        let track = try? pkg.loadCursorTrack(for: project)
        let r = try await ProjectRenderer.open(project: project, packageURL: url, cursorTrack: track)
        let canvas = CanvasSize(width: 2400, height: 1350)
        let d = project.timelineDuration
        print("PERF duration \(d)s, source \(r.video.naturalSize), events \(track?.events.count ?? 0)")

        print("PERF composer.init \(String(format: "%.2f", ms(5) { r.update(project: project, cursorTrack: track) })) ms")
        print("PERF compose \(String(format: "%.3f", try ms(200) { _ = try r.compose(timelineTime: d * 0.4, canvas: canvas) })) ms")

        // Sequential playback frames at 60 fps.
        var t = 0.0
        _ = try r.video.frame(at: 0)
        let seq = try ms(120) { t += 1.0 / 60; _ = try r.video.frame(at: min(t, d - 0.05)) }
        print("PERF decode sequential \(String(format: "%.2f", seq)) ms/frame")

        // Skimming: jumps to scattered times.
        var k = 0
        let times = (0..<20).map { Double(($0 * 7919) % 97) / 97 * d }
        let skim = try ms(20) { _ = try r.video.frame(at: times[k]); k += 1 }
        print("PERF decode random seek \(String(format: "%.1f", skim)) ms/frame")

        // Small steps forward and back (dragging the playhead slowly).
        var s = d * 0.5
        var dir = 1.0
        let scrub = try ms(40) { s += dir * 0.03; if Int(s * 100) % 3 == 0 { dir = -dir }; _ = try r.video.frame(at: s) }
        print("PERF decode scrub back/forth \(String(format: "%.1f", scrub)) ms/frame")

        // A whole frame on the GPU (compose + decode + encode + wait).
        guard let ctx = MetalContext.shared else { return }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: MetalContext.outputFormat, width: canvas.width, height: canvas.height, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        let target = try XCTUnwrap(ctx.device.makeTexture(descriptor: desc))
        var pt = d * 0.2
        let full = try ms(60) { pt += 1.0 / 60; try r.render(timelineTime: min(pt, d - 0.05), canvas: canvas, into: target) }
        print("PERF render full frame \(String(format: "%.2f", full)) ms")
        let gpuOnly = try ms(60) { try r.render(timelineTime: min(pt, d - 0.05), canvas: canvas, into: target) }
        print("PERF render same frame (no decode) \(String(format: "%.2f", gpuOnly)) ms")
    }
}

