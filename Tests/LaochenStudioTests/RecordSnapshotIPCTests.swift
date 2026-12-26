import XCTest
import LaochenCapture
import LaochenCore
import LaochenIPC
@testable import LaochenStudioKit

@MainActor
final class RecordSnapshotIPCTests: XCTestCase {
    func testSnapshotIPCForwardsGridOptionsAndEncodesMetadata() async throws {
        var calls: [(String, Bool, Double, String)] = []
        let router = Router(model: AppModel(), quit: {}, snapshotProvider: { query, grid, step, output in
            calls.append((query, grid, step, output.path))
            return WindowSnapshot(frame: [120, 80, 800, 600], width: 800, height: 600,
                                  pixelWidth: 1600, pixelHeight: 1200, coordinateSpace: "window")
        })
        let request = IPCRequest(id: "snapshot-test", method: "record.snapshot", params: [
            "window": "4448", "grid": true, "gridStep": 50, "out": "/tmp/demo.png",
        ])
        let decodedRequest = try JSONDecoder().decode(IPCRequest.self, from: JSONEncoder().encode(request))
        let response = await router.handle(decodedRequest)
        let decoded = try JSONDecoder().decode(IPCResponse.self, from: JSONEncoder().encode(response))
        XCTAssertTrue(decoded.ok)
        XCTAssertEqual(decoded.id, request.id)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls[0].0, "4448")
        XCTAssertTrue(calls[0].1)
        XCTAssertEqual(calls[0].2, 50)
        XCTAssertEqual(calls[0].3, "/tmp/demo.png")
        let result = try XCTUnwrap(decoded.result)
        XCTAssertEqual(result["frame"]?.arrayValue, [.number(120), .number(80), .number(800), .number(600)])
        XCTAssertEqual(result["width"]?.doubleValue, 800)
        XCTAssertEqual(result["height"]?.doubleValue, 600)
        XCTAssertEqual(result["pixelWidth"]?.doubleValue, 1600)
        XCTAssertEqual(result["pixelHeight"]?.doubleValue, 1200)
        XCTAssertEqual(result["coordinateSpace"]?.stringValue, "window")
    }

    func testSnapshotDefaultsAndJPEG() async {
        var calls: [(Bool, Double, String)] = []
        let router = Router(model: AppModel(), quit: {}, snapshotProvider: { _, grid, step, output in
            calls.append((grid, step, output.path))
            return WindowSnapshot(frame: [0, 0, 100, 200], width: 100, height: 200,
                                  pixelWidth: 100, pixelHeight: 200, coordinateSpace: "window")
        })
        for path in ["/tmp/demo.jpg", "/tmp/demo.JPEG"] {
            let response = await router.handle(IPCRequest(method: "record.snapshot", params: ["window": "Editor", "out": .string(path)]))
            XCTAssertTrue(response.ok)
        }
        XCTAssertEqual(calls.count, 2)
        XCTAssertTrue(calls.allSatisfy { !$0.0 && $0.1 == 100 })
        XCTAssertEqual(calls.map(\.2), ["/tmp/demo.jpg", "/tmp/demo.JPEG"])
    }

    func testInvalidParametersFailBeforeCapture() async {
        var captures = 0
        let router = Router(model: AppModel(), quit: {}, snapshotProvider: { _, _, _, _ in
            captures += 1
            throw LaochenError(.captureFailed, "Unexpected capture")
        })
        let cases: [(JSONValue, ErrorCode)] = [
            (["out": "/tmp/a.png"], .invalidRequest),
            (["window": "editor"], .invalidRequest),
            (["window": "", "out": "/tmp/a.png"], .invalidValue),
            (["window": "  ", "out": "/tmp/a.png"], .invalidValue),
            (["window": "editor", "out": ""], .invalidValue),
            (["window": "editor", "out": "/tmp/a.gif"], .invalidValue),
            (["window": "editor", "out": "/tmp/a.png", "gridStep": 9], .invalidValue),
            (["window": "editor", "out": "/tmp/a.png", "gridStep": 2001], .invalidValue),
            (["window": "editor", "out": "/tmp/a.png", "gridStep": "100"], .invalidRequest),
            (["window": "editor", "out": "/tmp/a.png", "grid": "yes"], .invalidRequest),
        ]
        for (params, code) in cases {
            let response = await router.handle(IPCRequest(method: "record.snapshot", params: params))
            XCTAssertFalse(response.ok, "\(params)")
            XCTAssertEqual(response.error?.code, code.rawValue, "\(params)")
        }
        XCTAssertEqual(captures, 0)
    }

    func testCaptureErrorReturnsStableIPCError() async {
        let router = Router(model: AppModel(), quit: {}, snapshotProvider: { _, _, _, _ in
            throw LaochenError(.permissionDenied, "Screen recording permission required.", hint: "Grant permission.")
        })
        let result = await router.handle(IPCRequest(method: "record.snapshot", params: ["window": "Editor", "out": "/tmp/a.png"]))
        XCTAssertEqual(result.error?.code, ErrorCode.permissionDenied.rawValue)
        XCTAssertEqual(result.error?.hint, "Grant permission.")
    }
}
