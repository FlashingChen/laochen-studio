import XCTest
@testable import LaochenIPC

final class IPCTests: XCTestCase {
    func testJSONValueRoundTrip() throws {
        let v: JSONValue = ["a": 1, "b": [true, nil, "x"], "c": ["d": 2.5]]
        let data = try JSONEncoder().encode(v)
        XCTAssertEqual(try JSONDecoder().decode(JSONValue.self, from: data), v)
        XCTAssertEqual(v["c"]?["d"]?.doubleValue, 2.5)
    }

    func testRequestAuthorIsOptionalOnTheWire() throws {
        let old = try JSONDecoder().decode(IPCRequest.self, from: Data(#"{"id":"1","method":"ping"}"#.utf8))
        XCTAssertNil(old.author)
        let r = IPCRequest(method: "apply", author: "agent")
        XCTAssertEqual(try JSONDecoder().decode(IPCRequest.self, from: JSONEncoder().encode(r)).author, "agent")
    }

    func testServerAndClientRoundTrip() throws {
        let dir = URL(fileURLWithPath: "/tmp/lcn-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let socket = dir.appendingPathComponent("t.sock")

        XCTAssertThrowsError(try IPCClient.send(IPCRequest(method: "ping"), socketURL: socket, timeout: 1)) {
            XCTAssertEqual($0 as? IPCTransportError, .notRunning)
        }

        let server = IPCServer(socketURL: socket) { request in
            if request.method == "fail" {
                return IPCResponse(id: request.id, error: IPCError(code: "boom", message: "failed", hint: "try again"))
            }
            return IPCResponse(id: request.id, result: ["echo": request.params ?? .null, "project": request.project.map(JSONValue.string) ?? .null])
        }
        try server.start()
        defer { server.stop() }

        let ok = try IPCClient.send(IPCRequest(method: "echo", project: "/p", params: ["n": 3]), socketURL: socket, timeout: 5)
        XCTAssertTrue(ok.ok)
        XCTAssertEqual(ok.result?["echo"]?["n"]?.doubleValue, 3)
        XCTAssertEqual(ok.result?["project"]?.stringValue, "/p")

        let bad = try IPCClient.send(IPCRequest(method: "fail"), socketURL: socket, timeout: 5)
        XCTAssertFalse(bad.ok)
        XCTAssertEqual(bad.error, IPCError(code: "boom", message: "failed", hint: "try again"))
        XCTAssertTrue(IPCClient.isServing(socketURL: socket))

        let attrs = try FileManager.default.attributesOfItem(atPath: socket.path)
        XCTAssertEqual((attrs[.posixPermissions] as? Int) ?? 0, 0o600)

        // A second server must not steal a live socket.
        let second = IPCServer(socketURL: socket) { IPCResponse(id: $0.id, result: .null) }
        XCTAssertThrowsError(try second.start())
    }
}
