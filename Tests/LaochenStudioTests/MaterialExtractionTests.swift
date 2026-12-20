import AVFoundation
import CoreVideo
import ImageIO
import XCTest
import LaochenCore
import LaochenIPC
import LaochenRender
@testable import LaochenStudioKit

@MainActor
final class MaterialExtractionTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("laochen-material-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makePackage(
        _ name: String,
        duration: Double = 4,
        withVideo: Bool = false,
        cursor: CursorTrack? = nil
    ) throws -> URL {
        var project = Project.make(name: name, size: [640, 360], fps: 30, duration: duration)
        let pkgURL = dir.appendingPathComponent(name + ".laochen", isDirectory: true)
        try FileManager.default.createDirectory(at: pkgURL, withIntermediateDirectories: true)
        if withVideo {
            try writeTestVideo(to: pkgURL.appendingPathComponent("screen.mov"), size: CGSize(width: 640, height: 360), seconds: duration)
        }
        if let cursor {
            try cursor.jsonlData().write(to: pkgURL.appendingPathComponent("cursor.jsonl"))
            project.sources.cursor = FileSource(file: "cursor.jsonl")
        }
        try ProjectPackage(url: pkgURL).save(project)
        return pkgURL
    }

    private func writeTestVideo(to url: URL, size: CGSize, seconds: Double, fps: Int = 30) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height),
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        let frames = max(1, Int(seconds * Double(fps)))
        for i in 0..<frames {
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
                    base[o] = 180; base[o + 1] = 60; base[o + 2] = 40; base[o + 3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(i), timescale: Int32(fps)))
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw XCTSkip("could not write test video: \(String(describing: writer.error))") }
    }

    func testProjectMomentsIPCRoute() async throws {
        let host = AppModel()
        let router = Router(model: host, quit: {})
        let cursor = CursorTrack(events: [
            .click(t: 0.5, nx: 0.25, ny: 0.35, down: true),
            .click(t: 0.7, nx: 0.25, ny: 0.35, down: true),
            .click(t: 2.5, nx: 0.75, ny: 0.65, button: "right", down: true),
        ])
        let pkg = try makePackage("MomentsDemo", duration: 6, cursor: cursor)
        let session = try host.open(path: pkg.path)
        let ops = try EditOp.decodeList(from: Data(#"""
            {"ops":[
                {"op":"edit.delete-range","start":1.0,"end":2.0,"source":true},
                {"op":"zoom.add","start":2.2,"end":4.0,"at":[0.7,0.6],"scale":2.0,"source":true},
                {"op":"tilt.add","start":4.2,"end":5.5,"rotateY":12,"source":true}
            ]}
            """#.utf8))
        _ = try session.apply(label: "setup", ops: ops, dryRun: false, author: .agent)

        let res = await router.handle(IPCRequest(method: "project.moments", project: pkg.path, params: [
            "kind": "all",
            "dedupe": 0.6,
        ]))
        XCTAssertTrue(res.ok, "error: \(String(describing: res.error))")
        let result = try XCTUnwrap(res.result)
        XCTAssertEqual(result["project"]?.stringValue, "MomentsDemo")
        XCTAssertEqual(result["count"]?.doubleValue, 4)
        let moments = try XCTUnwrap(result["moments"]?.arrayValue)
        XCTAssertEqual(moments[0]["kind"]?.stringValue, "click")
        XCTAssertEqual(moments[0]["clickCount"]?.doubleValue, 2)
        // Second click at source 2.5 -> timeline 1.5 after 1..2 cut
        XCTAssertEqual(moments[2]["sourceTime"]?.doubleValue ?? -1, 2.5, accuracy: 1e-6)
        XCTAssertEqual(moments[2]["timelineTime"]?.doubleValue ?? -1, 1.5, accuracy: 1e-6)
        XCTAssertEqual(moments[2]["button"]?.stringValue, "right")

        let clickOnly = await router.handle(IPCRequest(method: "project.moments", project: pkg.path, params: [
            "kind": "click",
        ]))
        XCTAssertTrue(clickOnly.ok)
        XCTAssertEqual(clickOnly.result?["count"]?.doubleValue, 2)
    }

    func testRenderFrameCleanAndSourceMappingIPCRoute() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        let host = AppModel()
        let router = Router(model: host, quit: {})
        let cursor = CursorTrack(events: [
            .move(t: 0, nx: 0.5, ny: 0.5),
            .move(t: 4, nx: 0.5, ny: 0.5),
        ])
        let pkg = try makePackage("RenderCleanDemo", duration: 4, withVideo: true, cursor: cursor)
        let session = try host.open(path: pkg.path)
        let ops = try EditOp.decodeList(from: Data(#"""
            {"ops":[{"op":"edit.delete-range","start":0.5,"end":1.5,"source":true}]}
            """#.utf8))
        _ = try session.apply(label: "cut", ops: ops, dryRun: false, author: .agent)

        // Source 2.5 -> timeline 1.5 after deleting 0.5...1.5.
        let cleanOut = dir.appendingPathComponent("clean.png")
        let res = await router.handle(IPCRequest(method: "render.frame", project: pkg.path, params: [
            "time": 2.5,
            "source": true,
            "layer": "clean",
            "out": .string(cleanOut.path),
        ]))
        XCTAssertTrue(res.ok, "error: \(String(describing: res.error))")
        let result = try XCTUnwrap(res.result)
        XCTAssertEqual(result["layer"]?.stringValue, "clean")
        XCTAssertEqual(result["sourceTime"]?.doubleValue ?? -1, 2.5, accuracy: 1e-6)
        XCTAssertEqual(result["timelineTime"]?.doubleValue ?? -1, 1.5, accuracy: 1e-6)
        XCTAssertEqual(result["cursorVisible"]?.boolValue, false)
        XCTAssertGreaterThan(result["bytes"]?.doubleValue ?? 0, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cleanOut.path))

        // Source 1.0 was cut -> clear outOfRange error.
        let cutRes = await router.handle(IPCRequest(method: "render.frame", project: pkg.path, params: [
            "time": 1.0,
            "source": true,
            "layer": "clean",
            "out": .string(cleanOut.path),
        ]))
        XCTAssertFalse(cutRes.ok)
        XCTAssertEqual(cutRes.error?.code, ErrorCode.outOfRange.rawValue)
    }

    func testRenderGridRangeAndExportGifIPCRoutes() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        let host = AppModel()
        let router = Router(model: host, quit: {})
        let cursor = CursorTrack(events: [
            .move(t: 0, nx: 0.3, ny: 0.3),
            .click(t: 1.0, nx: 0.5, ny: 0.5, down: true),
            .move(t: 3.0, nx: 0.7, ny: 0.7),
        ])
        let pkg = try makePackage("GifDemo", duration: 3, withVideo: true, cursor: cursor)
        let session = try host.open(path: pkg.path)
        let ops = try EditOp.decodeList(from: Data(#"""
            {"ops":[{"op":"zoom.add","start":0.5,"end":2.0,"at":[0.5,0.5],"scale":2.0,"source":true}]}
            """#.utf8))
        _ = try session.apply(label: "zoom", ops: ops, dryRun: false, author: .agent)

        // render.grid with from/to/every
        let gridOut = dir.appendingPathComponent("range.jpg")
        let gridRes = await router.handle(IPCRequest(method: "render.grid", project: pkg.path, params: [
            "from": 0.2,
            "to": 2.2,
            "every": 0.5,
            "source": true,
            "layer": "clean",
            "tileWidth": 320,
            "out": .string(gridOut.path),
        ]))
        XCTAssertTrue(gridRes.ok, "error: \(String(describing: gridRes.error))")
        XCTAssertEqual(gridRes.result?["layer"]?.stringValue, "clean")
        XCTAssertEqual(gridRes.result?["frames"]?.arrayValue?.count, 5)
        XCTAssertTrue(FileManager.default.fileExists(atPath: gridOut.path))

        // export.gif
        let gifOut = dir.appendingPathComponent("clip.gif")
        let gifRes = await router.handle(IPCRequest(method: "export.gif", project: pkg.path, params: [
            "out": .string(gifOut.path),
            "start": 0.2,
            "end": 1.4,
            "fps": 10,
            "width": 320,
            "layer": "composed",
        ]))
        XCTAssertTrue(gifRes.ok, "error: \(String(describing: gifRes.error))")
        let gifResult = try XCTUnwrap(gifRes.result)
        XCTAssertEqual(gifResult["format"]?.stringValue, "gif")
        XCTAssertEqual(gifResult["width"]?.doubleValue, 320)
        XCTAssertEqual(gifResult["height"]?.doubleValue, 180)
        XCTAssertEqual(gifResult["fps"]?.doubleValue, 10)
        XCTAssertEqual(gifResult["frames"]?.doubleValue, 12)
        XCTAssertEqual(gifResult["layer"]?.stringValue, "composed")
        XCTAssertGreaterThan(gifResult["bytes"]?.doubleValue ?? 0, 0)

        let src = try XCTUnwrap(CGImageSourceCreateWithURL(gifOut as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(src) as String?, "com.compuserve.gif")
        XCTAssertEqual(CGImageSourceGetCount(src), 12)
    }
}
