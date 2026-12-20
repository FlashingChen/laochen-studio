import AVFoundation
import CoreVideo
import ImageIO
import XCTest
import LaochenCore
import LaochenIPC
import LaochenRender
@testable import LaochenStudioKit

@MainActor
final class BatchAndGridTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("laochen-batch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makePackage(_ name: String, duration: Double = 10, withVideo: Bool = false) throws -> URL {
        let project = Project.make(name: name, size: [640, 360], fps: 30, duration: duration)
        let pkgURL = dir.appendingPathComponent(name + ".laochen", isDirectory: true)
        if withVideo {
            try FileManager.default.createDirectory(at: pkgURL, withIntermediateDirectories: true)
            try writeTestVideo(to: pkgURL.appendingPathComponent("screen.mov"), size: CGSize(width: 640, height: 360), seconds: duration)
            try ProjectPackage(url: pkgURL).save(project)
            return pkgURL
        }
        return try ProjectPackage.create(at: pkgURL, project: project).url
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
                    base[o] = 200; base[o + 1] = 80; base[o + 2] = 40; base[o + 3] = 255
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

    func testProjectDumpReturnsFullStructuredSnapshot() async throws {
        let host = AppModel()
        let router = Router(model: host, quit: {})
        let pkg = try makePackage("DumpDemo", duration: 20)
        let session = try host.open(path: pkg.path)
        let ops = try EditOp.decodeList(from: Data(#"{"ops":[{"op":"zoom.add","start":2,"end":5,"at":[0.4,0.4],"scale":2,"source":true},{"op":"tilt.add","start":6,"end":9,"rotateY":15,"source":true}]}"#.utf8))
        _ = try session.apply(label: "add fx", ops: ops, dryRun: false, author: .agent)
        _ = try session.createCheckpoint(name: "snap1", note: "baseline")

        let res = await router.handle(IPCRequest(method: "project.dump", project: pkg.path))
        XCTAssertTrue(res.ok)
        let result = try XCTUnwrap(res.result)
        XCTAssertEqual(result["info"]?["name"]?.stringValue, "DumpDemo")
        XCTAssertNotNil(result["tracks"])
        XCTAssertEqual(result["clips"]?.arrayValue?.count, 1)
        XCTAssertEqual(result["zooms"]?.arrayValue?.count, 1)
        XCTAssertEqual(result["tilts"]?.arrayValue?.count, 1)
        XCTAssertNotNil(result["camera"]?["settings"])
        XCTAssertEqual(result["camera"]?["segments"]?.arrayValue?.count, 0)
        XCTAssertNotNil(result["style"])
        XCTAssertNotNil(result["cursor"])
        XCTAssertNotNil(result["audio"])
        XCTAssertNotNil(result["output"])
        XCTAssertEqual(result["checkpoints"]?.arrayValue?.count, 1)
        XCTAssertEqual(result["checkpoints"]?.arrayValue?.first?["name"]?.stringValue, "snap1")
    }

    func testProjectBatchExecutesMixedOpsAndHandlesErrors() async throws {
        let host = AppModel()
        var trashed: [URL] = []
        host.trasher = { url in
            trashed.append(url)
            try FileManager.default.removeItem(at: url)
            return url
        }
        let router = Router(model: host, quit: {})

        let p1 = try makePackage("Alpha")
        let p2 = try makePackage("Beta")
        let p3 = try makePackage("Gamma")
        _ = try host.setGroup(path: p2.path, to: "OldGroup")

        let batchParams: JSONValue = [
            "ops": [
                ["op": "group.set", "project": .string(p1.path), "group": "Series"],
                ["op": "rename", "project": .string(p1.path), "name": "Alpha Renamed"],
                ["op": "group.clear", "project": .string(p2.path)],
                ["op": "trash", "project": .string(p3.path)],
                ["op": "rename", "project": .string(dir.appendingPathComponent("Missing.laochen").path), "name": "Nope"],
            ],
            "stopOnError": false,
        ]

        let res = await router.handle(IPCRequest(method: "project.batch", params: batchParams))
        XCTAssertTrue(res.ok)
        let result = try XCTUnwrap(res.result)
        XCTAssertEqual(result["applied"]?.doubleValue, 4)
        XCTAssertEqual(result["failed"]?.doubleValue, 1)

        let renamedURL = dir.appendingPathComponent("Alpha Renamed.laochen")
        XCTAssertTrue(FileManager.default.fileExists(atPath: renamedURL.path))
        XCTAssertEqual(try ProjectPackage.open(at: renamedURL).project.group, "Series")
        XCTAssertNil(try ProjectPackage.open(at: p2).project.group)
        XCTAssertFalse(FileManager.default.fileExists(atPath: p3.path))
        XCTAssertEqual(trashed.map(\.lastPathComponent), ["Gamma.laochen"])

        // group.rename across folder
        let groupRenameRes = await router.handle(IPCRequest(method: "project.batch", params: [
            "ops": [
                ["op": "group.rename", "from": "Series", "to": "Published", "folder": .string(dir.path)],
            ],
        ]))
        XCTAssertTrue(groupRenameRes.ok)
        XCTAssertEqual(groupRenameRes.result?["applied"]?.doubleValue, 1)
        XCTAssertEqual(try ProjectPackage.open(at: renamedURL).project.group, "Published")

        // stopOnError: true fails on first error
        let stopRes = await router.handle(IPCRequest(method: "project.batch", params: [
            "ops": [
                ["op": "rename", "project": .string(dir.appendingPathComponent("Missing.laochen").path), "name": "X"],
            ],
            "stopOnError": true,
        ]))
        XCTAssertFalse(stopRes.ok)
        XCTAssertEqual(stopRes.error?.code, ErrorCode.projectNotFound.rawValue)
    }

    func testRenderGridIPCRouteWithAutoAndExplicitTimes() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        let host = AppModel()
        let router = Router(model: host, quit: {})
        let pkg = try makePackage("GridDemo", duration: 2, withVideo: true)

        let outAuto = dir.appendingPathComponent("auto.jpg")
        let autoRes = await router.handle(IPCRequest(method: "render.grid", project: pkg.path, params: [
            "autoCount": 4,
            "tileWidth": 320,
            "out": .string(outAuto.path),
        ]))
        XCTAssertTrue(autoRes.ok, "error: \(String(describing: autoRes.error))")
        let result = try XCTUnwrap(autoRes.result)
        XCTAssertEqual(result["columns"]?.doubleValue, 2)
        XCTAssertEqual(result["rows"]?.doubleValue, 2)
        XCTAssertEqual(result["frames"]?.arrayValue?.count, 4)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outAuto.path))

        let outExplicit = dir.appendingPathComponent("explicit.png")
        let explicitRes = await router.handle(IPCRequest(method: "render.grid", project: pkg.path, params: [
            "times": [0.2, 0.8, 1.4],
            "columns": 3,
            "tileWidth": 320,
            "out": .string(outExplicit.path),
        ]))
        XCTAssertTrue(explicitRes.ok, "error: \(String(describing: explicitRes.error))")
        XCTAssertEqual(explicitRes.result?["columns"]?.doubleValue, 3)
        XCTAssertEqual(explicitRes.result?["rows"]?.doubleValue, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outExplicit.path))
    }
}
