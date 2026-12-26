import XCTest
import LaochenCore
@testable import LaochenRender

/// Renders with a synthetic 1760x1328 camera clip (solid green) over a solid red screen on a #204080 background.
final class CameraRenderTests: XCTestCase {
    private let canvas = CanvasSize(width: 360, height: 480)   // 3:4

    private func makePackage(segments: [CameraSegment], writeCamera: Bool = true) throws -> (URL, Project) {
        var (pkg, project) = try Fixture.makePackage(in: try makeTempDirectory(), seconds: 2)
        project.cursor.visible = false
        if writeCamera {
            try Fixture.writeVideo(to: pkg.appendingPathComponent("camera.mov"), size: CGSize(width: 1760, height: 1328), seconds: 2, fps: 5,
                                   color: (b: 0, g: 255, r: 0))
        }
        project.sources.camera = CameraSource(file: "camera.mov", size: [1760, 1328], fps: 30)
        project.camera.segments = segments
        try project.validate()
        return (pkg, project)
    }

    private func pixel(_ bytes: [UInt8], _ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
        let o = (y * canvas.width + x) * 4
        return (Int(bytes[o + 2]), Int(bytes[o + 1]), Int(bytes[o]))
    }

    private func renderer(_ project: Project, _ pkg: URL) async throws -> ProjectRenderer {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        return try await ProjectRenderer.open(project: project, packageURL: pkg, cursorTrack: nil)
    }

    func testCameraOnlyRendersPrimaryCameraAtLandscapeAndPortraitAspects() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        let pkg = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: pkg) }
        try Fixture.writeVideo(to: pkg.appendingPathComponent("camera.mov"), size: CGSize(width: 1280, height: 720), seconds: 2, fps: 5,
                               color: (b: 0, g: 255, r: 0))
        let project = Project.makeCameraOnly(name: "Camera only", size: [1280, 720], fps: 5, duration: 2)
        let r = try await ProjectRenderer.open(project: project, packageURL: pkg, cursorTrack: nil)
        for canvas in [CanvasSize(width: 320, height: 180), CanvasSize(width: 180, height: 320)] {
            let (bytes, description) = try r.renderBGRA(timelineTime: 0.5, canvas: canvas)
            XCTAssertNil(description.webcam, "The main camera must not be rendered as a corner overlay.")
            XCTAssertEqual(description.cardOpacity, 1, accuracy: 1e-9)
            let center = ((canvas.height / 2) * canvas.width + canvas.width / 2) * 4
            XCTAssertGreaterThan(Int(bytes[center + 1]), 180)
        }
    }

    func testWindowPixelsAreTheCameraAndTheCardIsStillThere() async throws {
        let (pkg, project) = try makePackage(segments: [CameraSegment(id: "cam1", start: 1, end: 2)])
        let r = try await renderer(project, pkg)
        let (bytes, d) = try r.renderBGRA(timelineTime: 0.3, canvas: canvas)
        let sprite = try XCTUnwrap(d.webcam)
        XCTAssertEqual(d.cardOpacity, 1)
        let c = sprite.pose.rect.center
        let inWindow = pixel(bytes, Int(c.x), Int(c.y))
        XCTAssertGreaterThan(inWindow.g, 200); XCTAssertLessThan(inWindow.r, 60); XCTAssertLessThan(inWindow.b, 60)
        let card = pixel(bytes, canvas.width / 2 - 40, Int(0.453 * Double(canvas.height)) + 30)
        XCTAssertGreaterThan(card.r, 200, "the red screen card")
        XCTAssertLessThan(card.g, 60)
        // Above the window is the wallpaper.
        let above = pixel(bytes, Int(c.x), max(Int(sprite.pose.rect.y) - 6, 1))
        XCTAssertEqual(above.b, 0x80, accuracy: 12)
    }

    func testFullPixelsAndBackgroundAboveAndBelow() async throws {
        let (pkg, project) = try makePackage(segments: [CameraSegment(id: "cam1", start: 0.5, end: 2)])
        let r = try await renderer(project, pkg)
        let (bytes, d) = try r.renderBGRA(timelineTime: 1.5, canvas: canvas)   // the segment reaches the end: full
        let sprite = try XCTUnwrap(d.webcam)
        XCTAssertEqual(d.cardOpacity, 0, accuracy: 1e-9)
        let rect = sprite.pose.rect
        XCTAssertEqual(rect.width, 360, accuracy: 1e-9)
        XCTAssertEqual(rect.height, 360 / (1760.0 / 1328.0), accuracy: 1e-6)
        let middle = pixel(bytes, 180, Int(0.453 * 480))
        XCTAssertGreaterThan(middle.g, 200); XCTAssertLessThan(middle.r, 60)
        let leftEdge = pixel(bytes, 4, Int(0.453 * 480))
        XCTAssertGreaterThan(leftEdge.g, 180, "edge to edge")
        for y in [10, Int(rect.y) - 8, Int(rect.maxY) + 8, canvas.height - 10] {
            let p = pixel(bytes, 180, y)
            XCTAssertEqual(p.r, 0x20, accuracy: 14, "background above/below at y=\(y)")
            XCTAssertEqual(p.b, 0x80, accuracy: 14, "background above/below at y=\(y)")
        }
        // The red card is gone.
        XCTAssertLessThan(pixel(bytes, 180, Int(0.453 * 480)).r, 60)
    }

    func testMidTransitionFramesAreFiniteAndTheBackgroundDoesNotMove() async throws {
        let (pkg, project) = try makePackage(segments: [CameraSegment(id: "cam1", start: 0.5, end: 2)])
        let r = try await renderer(project, pkg)
        let (a, _) = try r.renderBGRA(timelineTime: 0.2, canvas: canvas)
        let (b, d) = try r.renderBGRA(timelineTime: 0.8, canvas: canvas)
        XCTAssertGreaterThan(d.cardOpacity, 0); XCTAssertLessThan(d.cardOpacity, 1)
        // Corner pixels (solid background, far from every shadow) are identical.
        for (x, y) in [(2, 2), (357, 2), (2, 477), (357, 477)] { XCTAssertEqual(pixel(a, x, y).b, pixel(b, x, y).b, accuracy: 2) }
    }

    func testMissingCameraFileDrawsNoWebcamAndKeepsTheCard() async throws {
        let (pkg, project) = try makePackage(segments: [CameraSegment(id: "cam1", start: 0, end: 2)], writeCamera: false)
        let r = try await renderer(project, pkg)
        let (bytes, d) = try r.renderBGRA(timelineTime: 1, canvas: canvas)
        XCTAssertNil(d.webcam)
        XCTAssertEqual(d.cardOpacity, 1)
        XCTAssertGreaterThan(pixel(bytes, 180, Int(0.453 * 480)).r, 200, "the card is drawn")
    }

    func testProjectWithoutCameraHasNoWebcam() async throws {
        let (pkg, project) = try Fixture.makePackage(in: try makeTempDirectory(), seconds: 1)
        let r = try await renderer(project, pkg)
        let d = try r.compose(timelineTime: 0.5, canvas: canvas)
        XCTAssertNil(d.webcam)
        XCTAssertEqual(d.cardOpacity, 1)
    }

    func testBorderRendersLuminousEdgeAndTurnsOffCleanly() async throws {
        let (pkg, base) = try makePackage(segments: [])
        var withBorder = base; withBorder.camera.border = true; withBorder.camera.roundness = 0
        var noBorder = base; noBorder.camera.border = false; noBorder.camera.roundness = 0

        let rOn = try await renderer(withBorder, pkg)
        let (bytesOn, dOn) = try rOn.renderBGRA(timelineTime: 0.3, canvas: CanvasSize(width: 1080, height: 1440))
        let rOff = try await renderer(noBorder, pkg)
        let (bytesOff, dOff) = try rOff.renderBGRA(timelineTime: 0.3, canvas: CanvasSize(width: 1080, height: 1440))

        let rect = try XCTUnwrap(dOn.webcam).pose.rect
        XCTAssertTrue(try XCTUnwrap(dOn.webcam).border)
        XCTAssertFalse(try XCTUnwrap(dOff.webcam).border)

        let edgeX = Int(rect.x) + 1
        let edgeY = Int(rect.center.y)
        let w = 1080
        let offOn = (edgeY * w + edgeX) * 4
        let onR = Int(bytesOn[offOn + 2]), onG = Int(bytesOn[offOn + 1]), onB = Int(bytesOn[offOn])
        let offR = Int(bytesOff[offOn + 2]), offG = Int(bytesOff[offOn + 1]), offB = Int(bytesOff[offOn])
        // The solid green camera picture should be visibly brightened along the edge when border is enabled.
        XCTAssertGreaterThan(onR, offR + 60, "border should add luminous white edge")
        XCTAssertGreaterThan(onB, offB + 60, "border should add luminous white edge")
        XCTAssertGreaterThan(onG, 180)
        // Without border, the edge stays pure green camera footage.
        XCTAssertLessThan(offR, 40)
        XCTAssertLessThan(offB, 40)
    }

    func testMotionBlurExposuresAppearWhileTheWindowGrows() async throws {
        let (pkg, project) = try makePackage(segments: [CameraSegment(id: "cam1", start: 0.5, end: 2)])
        let r = try await renderer(project, pkg)
        let moving = try XCTUnwrap(try r.compose(timelineTime: 0.8, canvas: CanvasSize(width: 1080, height: 1440)).webcam)
        XCTAssertGreaterThan(moving.samples.count, 1)
        let still = try XCTUnwrap(try r.compose(timelineTime: 0.3, canvas: canvas).webcam)
        XCTAssertEqual(still.samples.count, 1)
    }
}
