import XCTest
@testable import LaochenCore

final class CameraOnlyProjectTests: XCTestCase {
    func testCameraOnlyPackagePersistsWithoutScreenOrCursorTracksAndMapsEdits() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("Talk.laochen", isDirectory: true)
        var project = Project.makeCameraOnly(name: "Talk", size: [1280, 720], fps: 30, duration: 12)
        XCTAssertTrue(project.cameraOnly)
        XCTAssertEqual(project.sources.screen.file, "camera.mov")
        XCTAssertNil(project.sources.cursor)
        let package = try ProjectPackage.create(at: url, project: project)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.appendingPathComponent("screen.mov").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.appendingPathComponent("cursor.jsonl").path))

        project.timeline.clips = [Clip(id: "c1", sourceStart: 0, sourceEnd: 4), Clip(id: "c2", sourceStart: 8, sourceEnd: 12)]
        try package.save(project)
        let reopened = try ProjectPackage.open(at: url)
        XCTAssertTrue(reopened.project.cameraOnly)
        XCTAssertEqual(reopened.project.timeMap.duration, 8, accuracy: 1e-9)
        XCTAssertEqual(reopened.project.timeMap.source(forTimeline: 5)?.source ?? -1, 9, accuracy: 1e-9)
        try reopened.package.save(reopened.project)
        XCTAssertTrue(try ProjectPackage.open(at: url).project.cameraOnly)
    }
}
