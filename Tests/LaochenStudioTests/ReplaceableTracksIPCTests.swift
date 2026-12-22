import AVFoundation
import Foundation
import LaochenCore
import LaochenIPC
@testable import LaochenStudioKit
import XCTest

@MainActor
final class ReplaceableTracksIPCTests: XCTestCase {
    private func writeSyntheticVideo(to url: URL, seconds: Double, color: (b: UInt8, g: UInt8, r: UInt8)) throws {
        let size = CGSize(width: 320, height: 180)
        let fps = 30
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for i in 0..<Int(seconds * Double(fps)) {
            while !input.isReadyForMoreMediaData { usleep(1000) }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
            let buffer = try XCTUnwrap(pb)
            CVPixelBufferLockBaseAddress(buffer, [])
            let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<Int(size.height) {
                for x in 0..<Int(size.width) {
                    let o = y * stride + x * 4
                    base[o] = color.b; base[o + 1] = color.g; base[o + 2] = color.r; base[o + 3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(i), timescale: Int32(fps)))
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        XCTAssertEqual(writer.status, .completed)
    }

    func testTrackReplaceFromPackageWithCursorUndoRedoAndCheckpoint() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("laochen-track-ipc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Main project (10s)
        let mainURL = dir.appendingPathComponent("Main.laochen")
        var mainProj = Project.make(name: "Main", size: [320, 180], fps: 30, duration: 10)
        mainProj.sources.cursor = FileSource(file: "cursor.jsonl")
        let mainPkg = try ProjectPackage.create(at: mainURL, project: mainProj)
        try writeSyntheticVideo(to: mainURL.appendingPathComponent("screen.mov"), seconds: 10, color: (0, 0, 255))
        try CursorTrack(events: [.click(t: 5.0, nx: 0.9, ny: 0.9)]).jsonlData().write(to: mainURL.appendingPathComponent("cursor.jsonl"))

        // Secondary `laochen act` take package (3s with click at t=1.5s, normalized 0.25, 0.35)
        let takeURL = dir.appendingPathComponent("ActTake.laochen")
        var takeProj = Project.make(name: "ActTake", size: [320, 180], fps: 30, duration: 3)
        takeProj.sources.cursor = FileSource(file: "cursor.jsonl")
        _ = try ProjectPackage.create(at: takeURL, project: takeProj)
        try writeSyntheticVideo(to: takeURL.appendingPathComponent("screen.mov"), seconds: 3, color: (0, 220, 0))
        try CursorTrack(events: [.click(t: 1.5, nx: 0.25, ny: 0.35)]).jsonlData().write(to: takeURL.appendingPathComponent("cursor.jsonl"))

        let host = AppModel()
        _ = try host.open(path: mainURL.path)
        let router = Router(model: host, quit: {})

        // Create checkpoint before replacement
        let cp = await router.handle(IPCRequest(id: "cp", method: "checkpoint.create", params: ["name": "before"]))
        XCTAssertNil(cp.error)

        // Replace [2, 8] with ActTake + regenerateZoom
        let rep = await router.handle(IPCRequest(id: "rep", method: "track.replace", params: [
            "track": "screen",
            "from": .string(takeURL.path),
            "start": 2,
            "end": 8,
            "source": true,
            "fit": "speed",
            "regenerateZoom": true,
        ]))
        XCTAssertNil(rep.error, "\(String(describing: rep.error))")
        XCTAssertEqual(rep.result?["hasCursor"]?.boolValue, true)

        // Verify cloned asset + cursor exist inside Main.laochen/media/
        let session = try host.session(for: nil)
        XCTAssertEqual(session.project.mediaAssets.count, 1)
        let asset = session.project.mediaAssets[0]
        XCTAssertTrue(FileManager.default.fileExists(atPath: mainPkg.url.appendingPathComponent(asset.file).path))
        let cursorFile = try XCTUnwrap(asset.cursorFile)
        XCTAssertTrue(FileManager.default.fileExists(atPath: mainPkg.url.appendingPathComponent(cursorFile).path))

        // Verify zoom was generated for the NEW click (0.25, 0.35), NOT the old click (0.9, 0.9)
        XCTAssertEqual(session.project.zoomSegments.count, 1)
        XCTAssertEqual(session.project.zoomSegments[0].center[0], 0.25, accuracy: 0.05)
        XCTAssertEqual(session.project.zoomSegments[0].center[1], 0.35, accuracy: 0.05)

        // Free motion orchestration on top of the replaced footage: tilt + mask
        let applyMotion = await router.handle(IPCRequest(id: "motion", method: "apply", params: [
            "label": "motion",
            "ops": [
                ["op": "tilt.add", "start": 3, "end": 6, "rotateY": 8, "source": true],
                ["op": "mask.add", "start": 3, "end": 6, "rect": [0.1, 0.1, 0.2, 0.1], "source": true],
            ],
        ]))
        XCTAssertNil(applyMotion.error, "\(String(describing: applyMotion.error))")

        // project.dump includes mediaAssets and trackOverrides
        let dump = await router.handle(IPCRequest(id: "dump", method: "project.dump"))
        XCTAssertNil(dump.error)
        XCTAssertEqual(dump.result?["mediaAssets"]?.arrayValue?.count, 1)
        XCTAssertEqual(dump.result?["trackOverrides"]?["screen"]?.arrayValue?.count, 1)

        // Undo motion & undo track replace -> media/ file MUST still exist for redo!
        _ = await router.handle(IPCRequest(id: "u1", method: "undo"))
        _ = await router.handle(IPCRequest(id: "u2", method: "undo"))
        XCTAssertTrue(try host.session(for: nil).project.trackOverrides.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: mainPkg.url.appendingPathComponent(asset.file).path))

        // Redo restores override cleanly
        _ = await router.handle(IPCRequest(id: "r1", method: "redo"))
        XCTAssertEqual(try host.session(for: nil).project.trackOverrides.screen.count, 1)

        // Restore checkpoint -> media/ still intact
        let restore = await router.handle(IPCRequest(id: "rst", method: "checkpoint.restore", params: ["name": "before"]))
        XCTAssertNil(restore.error)
        XCTAssertTrue(try host.session(for: nil).project.trackOverrides.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: mainPkg.url.appendingPathComponent(asset.file).path))
    }
}
