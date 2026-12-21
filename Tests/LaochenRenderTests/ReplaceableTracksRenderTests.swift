import AVFoundation
import Foundation
import LaochenCore
@testable import LaochenRender
import XCTest

final class ReplaceableTracksRenderTests: XCTestCase {
    private func centerPixel(_ bgra: [UInt8], width: Int, height: Int) -> (b: UInt8, g: UInt8, r: UInt8) {
        let x = width / 2, y = height / 2
        let o = (y * width + x) * 4
        return (bgra[o], bgra[o + 1], bgra[o + 2])
    }

    func testScreenOverrideSwitchesRenderedPixelsAndExportsMP4AndGif() async throws {
        guard MetalContext.shared != nil else { throw XCTSkip("No Metal device") }
        let dir = try makeTempDirectory()
        let (pkgURL, baseProject) = try Fixture.makePackage(in: dir, seconds: 3.0, size: CGSize(width: 640, height: 360), audio: true)
        var project = baseProject
        project.style.padding = 0
        project.style.cornerRadius = 0
        project.style.shadow = Shadow(radius: 0, opacity: 0, offsetY: 0)

        // Replacement screen video: bright green (BGR 0, 220, 0), 2s duration fitted into [1.0, 2.0].
        let mediaDir = pkgURL.appendingPathComponent("media", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)
        try Fixture.writeVideo(to: mediaDir.appendingPathComponent("a1-green.mov"), size: CGSize(width: 480, height: 360),
                               seconds: 2.0, fps: 30, color: (b: 0, g: 220, r: 0))
        // Replacement mic WAV: 880 Hz tone.
        try Fixture.writeWav(to: mediaDir.appendingPathComponent("a2-voice.wav"), seconds: 3.0, frequency: 880)

        project.mediaAssets = [
            MediaAsset(id: "a1", file: "media/a1-green.mov", kind: .video, displayName: "Green", duration: 2.0, size: [480, 360], fps: 30),
            MediaAsset(id: "a2", file: "media/a2-voice.wav", kind: .audio, displayName: "Voice", duration: 3.0, hasAudio: true),
        ]
        _ = try project.apply(.trackReplace(TrackReplaceOp(track: .screen, assetId: "a1", start: 1.0, end: 2.0, source: true, fit: .speed)))
        _ = try project.apply(.trackReplace(TrackReplaceOp(track: .mic, assetId: "a2", fit: .speed)))
        try project.validate()

        let canvas = CanvasSize(width: 320, height: 180)
        let renderer = try await ProjectRenderer.open(project: project, packageURL: pkgURL, cursorTrack: nil)

        // Before override (t=0.5): original red video.
        let (bytesBefore, _) = try renderer.renderBGRA(timelineTime: 0.5, canvas: canvas)
        let pxBefore = centerPixel(bytesBefore, width: canvas.width, height: canvas.height)
        XCTAssertGreaterThan(Int(pxBefore.r), 180, "Expected red before override, got \(pxBefore)")
        XCTAssertLessThan(Int(pxBefore.g), 60, "Expected red before override, got \(pxBefore)")

        // Inside override (t=1.5): replacement green video (different aspect 4:3 inside 16:9 canvas, no crash!).
        let (bytesInside, _) = try renderer.renderBGRA(timelineTime: 1.5, canvas: canvas)
        let pxInside = centerPixel(bytesInside, width: canvas.width, height: canvas.height)
        XCTAssertGreaterThan(Int(pxInside.g), 170, "Expected green inside override, got \(pxInside)")
        XCTAssertLessThan(Int(pxInside.r), 60, "Expected green inside override, got \(pxInside)")

        // After override (t=2.5): back to original red video.
        let (bytesAfter, _) = try renderer.renderBGRA(timelineTime: 2.5, canvas: canvas)
        let pxAfter = centerPixel(bytesAfter, width: canvas.width, height: canvas.height)
        XCTAssertGreaterThan(Int(pxAfter.r), 180, "Expected red after override, got \(pxAfter)")

        // Export MP4 with replaced screen + replaced mic audio.
        let mp4URL = dir.appendingPathComponent("out.mp4")
        let mp4Result = try await Exporter.export(
            project: project,
            packageURL: pkgURL,
            options: ExportOptions(output: mp4URL, codec: .h264, canvas: canvas, fps: 15),
            progress: { _ in }
        )
        XCTAssertTrue(mp4Result.hasAudio)
        XCTAssertTrue(FileManager.default.fileExists(atPath: mp4URL.path))
        let outAsset = AVURLAsset(url: mp4URL)
        let audioTracks = try await outAsset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(audioTracks.count, 1)

        // Export GIF with replaced screen.
        let gifURL = dir.appendingPathComponent("out.gif")
        let gifResult = try await GifExporter.export(
            project: project,
            packageURL: pkgURL,
            out: gifURL,
            range: 0.5...2.0,
            width: 320,
            fps: 6
        )
        XCTAssertGreaterThan(gifResult.bytes, 100)
        XCTAssertTrue(FileManager.default.fileExists(atPath: gifURL.path))
    }

    func testCameraOverrideAddsWebcamToProjectWithoutOriginalCamera() async throws {
        guard MetalContext.shared != nil else { throw XCTSkip("No Metal device") }
        let dir = try makeTempDirectory()
        let (pkgURL, baseProject) = try Fixture.makePackage(in: dir, seconds: 2.0, size: CGSize(width: 640, height: 360), audio: false)
        var project = baseProject
        XCTAssertNil(project.sources.camera)

        let mediaDir = pkgURL.appendingPathComponent("media", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)
        try Fixture.writeVideo(to: mediaDir.appendingPathComponent("a1-cam.mov"), size: CGSize(width: 320, height: 240),
                               seconds: 2.0, fps: 30, color: (b: 255, g: 0, r: 0))
        project.mediaAssets = [
            MediaAsset(id: "a1", file: "media/a1-cam.mov", kind: .video, displayName: "Cam", duration: 2.0, size: [320, 240], fps: 30),
        ]
        _ = try project.apply(.trackReplace(TrackReplaceOp(track: .camera, assetId: "a1", fit: .speed)))
        // Put camera fullscreen across [0.5, 1.5]
        _ = try project.apply(.cameraAdd(CameraAddOp(start: 0.5, end: 1.5, mode: .full, source: true)))

        let canvas = CanvasSize(width: 320, height: 180)
        let renderer = try await ProjectRenderer.open(project: project, packageURL: pkgURL, cursorTrack: nil)
        let desc = try renderer.compose(timelineTime: 1.0, canvas: canvas)
        XCTAssertNotNil(desc.webcam)
        let (bytes, _) = try renderer.renderBGRA(timelineTime: 1.0, canvas: canvas)
        let px = centerPixel(bytes, width: canvas.width, height: canvas.height)
        XCTAssertGreaterThan(Int(px.b), 180, "Expected blue camera fullscreen frame, got \(px)")
    }
}
