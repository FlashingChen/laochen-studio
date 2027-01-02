import AVFoundation
import CoreGraphics
import ImageIO
import XCTest
import LaochenCore
@testable import LaochenRender

final class CameraOnlyCropTests: XCTestCase {
    private struct BGRAImage {
        var pixels: [UInt8]
        var width: Int
        var height: Int

        func pixel(_ x: Int, _ y: Int) -> (b: Int, g: Int, r: Int) {
            let i = (min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)) * 4
            return (Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2]))
        }
    }

    private let cases: [(aspect: String, canvas: CanvasSize)] = [
        ("4:3", CanvasSize(width: 320, height: 240)),
        ("9:16", CanvasSize(width: 180, height: 320)),
        ("1:1", CanvasSize(width: 240, height: 240)),
        ("16:9", CanvasSize(width: 320, height: 180)),
        ("3:4", CanvasSize(width: 240, height: 320)),
    ]

    private func makeCameraOnlyPackage(in dir: URL) throws -> (URL, Project) {
        let pkg = dir.appendingPathComponent("CameraOnly.laochen", isDirectory: true)
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        try Fixture.writeVideo(to: pkg.appendingPathComponent("camera.mov"),
                               size: CGSize(width: 640, height: 360), seconds: 0.5,
                               color: (b: 0, g: 0, r: 255))
        var project = Project.makeCameraOnly(name: "CameraOnly", size: [640, 360], fps: 30, duration: 0.5)
        // Deliberately non-zero padding, corner radius and shadow: Camera Only must override all of them.
        project.style.background = .solid("#00FF00")
        project.style.padding = 0.12
        project.style.paddings = ["9:16": 0.2]
        project.style.cornerRadius = 48
        project.style.shadow = Shadow(radius: 50, opacity: 0.9, offsetY: 20)
        return (pkg, project)
    }

    private func image(from pixels: [UInt8], canvas: CanvasSize) -> CGImage? {
        pixels.withUnsafeBytes { raw -> CGImage? in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(data: UnsafeMutableRawPointer(mutating: base), width: canvas.width, height: canvas.height,
                                      bitsPerComponent: 8, bytesPerRow: canvas.width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return nil }
            return ctx.makeImage()
        }
    }

    private func bgra(_ cg: CGImage) throws -> BGRAImage {
        var pixels = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        try pixels.withUnsafeMutableBytes { raw in
            let ctx = try XCTUnwrap(CGContext(data: raw.baseAddress, width: cg.width, height: cg.height,
                                              bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        }
        return BGRAImage(pixels: pixels, width: cg.width, height: cg.height)
    }

    /// Checks every border strip and corner: all pixels come from the red camera frame, never the green wallpaper.
    private func assertCameraOnlyEdges(_ px: BGRAImage, context: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(px.width % 2, 0, context, file: file, line: line)
        let points = [0, 1, 2, px.width / 4, px.width / 2, px.width - 3, px.width - 2, px.width - 1]
        let ys = [0, 1, 2, px.height / 4, px.height / 2, px.height - 3, px.height - 2, px.height - 1]
        for y in ys {
            for x in points {
                let c = px.pixel(x, y)
                XCTAssertGreaterThan(c.r, 170, "\(context) red camera expected at (\(x),\(y)), got \(c)", file: file, line: line)
                XCTAssertLessThan(c.g, 110, "\(context) wallpaper leaked at (\(x),\(y)): \(c)", file: file, line: line)
                XCTAssertLessThan(c.b, 110, "\(context) unexpected blue at (\(x),\(y)): \(c)", file: file, line: line)
                XCTAssertGreaterThan(c.r - c.g, 100, "\(context) expected dominant camera red, got \(c)", file: file, line: line)
            }
        }
        // Interior samples on the extreme edges as well (catches narrow letterbox bars between probe points).
        for x in stride(from: 0, to: px.width, by: 3) {
            for y in [0, px.height - 1] {
                let c = px.pixel(x, y)
                XCTAssertGreaterThan(c.r, 170, "top/bottom edge leaked in \(context)", file: file, line: line)
            }
        }
        for y in stride(from: 0, to: px.height, by: 3) {
            for x in [0, px.width - 1] {
                let c = px.pixel(x, y)
                XCTAssertGreaterThan(c.r, 170, "left/right edge leaked in \(context)", file: file, line: line)
            }
        }
    }

    func testCameraOnlyFrameCompositionCoversEveryAspectWithoutDistortionOrRoundedCorners() throws {
        var project = Project.makeCameraOnly(name: "CO", size: [640, 360], fps: 30, duration: 2)
        project.style.padding = 0.15
        project.style.cornerRadius = 40
        let composer = FrameComposer(project: project, cursor: nil)
        for item in cases {
            let f = try composer.compose(timelineTime: 0.2, canvas: item.canvas, sourceSize: CGSize(width: 640, height: 360), shutter: 0)
            XCTAssertGreaterThanOrEqual(f.cardSize.x, Double(item.canvas.width) - 1e-6, item.aspect)
            XCTAssertGreaterThanOrEqual(f.cardSize.y, Double(item.canvas.height) - 1e-6, item.aspect)
            XCTAssertEqual(f.cornerRadius, 0)
            XCTAssertEqual(f.shadowOpacity, 0)
            let center = try XCTUnwrap(f.localToCanvas.apply(.zero))
            XCTAssertEqual(center.x, Double(item.canvas.width) / 2, accuracy: 1e-6)
            XCTAssertEqual(center.y, Double(item.canvas.height) / 2, accuracy: 1e-6)
            // Canvas corners map inside the source texture's [0,1]^2 card coordinates, centered symmetrically.
            for (cx, cy, sx, sy) in [(0.0, 0.0, 0.0, 0.0), (Double(item.canvas.width), Double(item.canvas.height), 1.0, 1.0)] {
                let local = try XCTUnwrap(f.canvasToLocal.apply(Vec2(cx, cy)))
                let u = local.x / f.cardSize.x + 0.5
                let v = local.y / f.cardSize.y + 0.5
                XCTAssertGreaterThan(u, -1e-6); XCTAssertLessThan(u, 1 + 1e-6)
                XCTAssertGreaterThan(v, -1e-6); XCTAssertLessThan(v, 1 + 1e-6)
                if sx == 0 { XCTAssertLessThan(u, 0.5); XCTAssertLessThan(v, 0.5) }
                else { XCTAssertGreaterThan(u, 0.5); XCTAssertGreaterThan(v, 0.5) }
            }
        }
        // Explicit 16:9 and source aspect ratios also fill edge-to-edge.
        for canvas in [CanvasSize(width: 320, height: 180), CanvasSize(width: 640, height: 360)] {
            let f = try composer.compose(timelineTime: 0, canvas: canvas, sourceSize: CGSize(width: 640, height: 360), shutter: 0)
            XCTAssertEqual(f.cardSize.x, Double(canvas.width), accuracy: 1e-6)
            XCTAssertEqual(f.cardSize.y, Double(canvas.height), accuracy: 1e-6)
        }
    }

    func testMetalRenderAndPNGRenderNeverExposeWallpaperAtAnyAspect() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        let dir = try makeTempDirectory()
        let (pkg, project) = try makeCameraOnlyPackage(in: dir)
        let renderer = try await ProjectRenderer.open(project: project, packageURL: pkg, cursorTrack: nil)
        renderer.shutter = 0
        for item in cases {
            let (bytes, _) = try renderer.renderBGRA(timelineTime: 0.1, canvas: item.canvas)
            let cg = try XCTUnwrap(image(from: bytes, canvas: item.canvas))
            assertCameraOnlyEdges(try bgra(cg), context: "Metal \(item.aspect)")

            let png = dir.appendingPathComponent("co-\(item.aspect.replacingOccurrences(of: ":", with: "x")).png")
            _ = try await RenderService.renderFrame(project: project, packageURL: pkg, time: 0.1,
                                                    canvas: item.canvas, output: png)
            let decoded = try XCTUnwrap(CGImageSourceCreateWithURL(png as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
            assertCameraOnlyEdges(try bgra(decoded), context: "PNG \(item.aspect)")
        }
    }

    func testHEVCAndGIFExportCropCenterAndFillCanvas() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        let dir = try makeTempDirectory()
        let (pkg, project) = try makeCameraOnlyPackage(in: dir)
        for item in cases where ["4:3", "9:16", "1:1", "16:9"].contains(item.aspect) {
            let out = dir.appendingPathComponent("co-\(item.canvas.width)x\(item.canvas.height).mp4")
            _ = try await Exporter.export(project: project, packageURL: pkg,
                                          options: ExportOptions(output: out, codec: .hevc, canvas: item.canvas, fps: 10, range: 0...0.2)) { _ in }
            let asset = AVURLAsset(url: out)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.requestedTimeToleranceBefore = .zero
            gen.requestedTimeToleranceAfter = .zero
            let cg = try gen.copyCGImage(at: CMTime(seconds: 0.05, preferredTimescale: 600), actualTime: nil)
            assertCameraOnlyEdges(try bgra(cg), context: "HEVC \(item.aspect)")
        }
        let gif = dir.appendingPathComponent("co.gif")
        _ = try await GifExporter.export(project: project, packageURL: pkg, out: gif, range: 0...0.2, aspect: "9:16", width: 180, fps: 10)
        let first = try XCTUnwrap(CGImageSourceCreateWithURL(gif as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        assertCameraOnlyEdges(try bgra(first), context: "GIF 9:16")
    }

    func testNormalScreenRecordingStillFitsCardAndShowsWallpaper() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        let dir = try makeTempDirectory()
        let (pkg, project) = try Fixture.makePackage(in: dir) // 640x360 red screen, blue #204080 wallpaper, padding 0.1
        let renderer = try await ProjectRenderer.open(project: project, packageURL: pkg, cursorTrack: nil)
        let canvas = CanvasSize(width: 320, height: 240) // 4:3 canvas: 16:9 card is letterboxed inside it
        renderer.shutter = 0
        let (bytes, f) = try renderer.renderBGRA(timelineTime: 0.2, canvas: canvas)
        let px = try bgra(try XCTUnwrap(image(from: bytes, canvas: canvas)))
        let corner = px.pixel(2, 2)
        XCTAssertEqual(corner.r, 0x20, accuracy: 5)
        XCTAssertEqual(corner.g, 0x40, accuracy: 5)
        XCTAssertEqual(corner.b, 0x80, accuracy: 5)
        XCTAssertLessThan(f.cardSize.x, Double(canvas.width))
        XCTAssertLessThan(f.cardSize.y, Double(canvas.height))
    }
}
