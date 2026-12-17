import Foundation
import XCTest
@testable import LaochenCore

func makeProject(duration: Double = 100) -> Project {
    Project.make(name: "Test", size: [2560, 1440], fps: 60, duration: duration)
}

extension XCTestCase {
    func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("laochen-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}

/// Decodes ops from the same JSON shape `laochen apply` files use.
func ops(_ json: String) throws -> [EditOp] {
    try EditOp.decodeList(from: Data("{\"ops\": \(json)}".utf8))
}

func XCTAssertThrowsCode<T>(_ expression: @autoclosure () throws -> T, _ code: ErrorCode,
                            file: StaticString = #filePath, line: UInt = #line) {
    do {
        _ = try expression()
        XCTFail("Expected error \(code.rawValue), but nothing was thrown", file: file, line: line)
    } catch let e as LaochenError {
        XCTAssertEqual(e.code, code, "message: \(e.message)", file: file, line: line)
    } catch {
        XCTFail("Unexpected error \(error)", file: file, line: line)
    }
}

extension Project {
    @discardableResult
    mutating func run(_ json: String) throws -> [OpResult] {
        try ops(json).map { try apply($0) }
    }
}
