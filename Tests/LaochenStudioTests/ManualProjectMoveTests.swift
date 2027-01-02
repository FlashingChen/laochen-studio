import Foundation
import XCTest
import LaochenCore
@testable import LaochenStudioKit

@MainActor
final class ManualProjectMoveTests: XCTestCase {
    private var base: URL!
    private var dir: URL!
    private var indexURL: URL!

    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("laochen-manual-move-\(UUID().uuidString)", isDirectory: true)
        dir = base.appendingPathComponent("Projects", isDirectory: true)
        indexURL = base.appendingPathComponent("Support/library-folders.json")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: indexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: base)
    }

    private func makePackage(_ name: String, group: String? = nil) throws -> URL {
        var project = Project.make(name: name, size: [1920, 1080], fps: 60, duration: 8)
        project.group = group
        let pkg = try ProjectPackage.create(at: dir.appendingPathComponent("\(name).laochen"), project: project)
        if let group { try ProjectFiles.writeGroup(group, package: pkg.url) }
        return pkg.url
    }

    private func makeLibrary(host: AppModel) -> LibraryModel {
        LibraryModel(host: host, folder: dir, folderIndexURL: indexURL)
    }

    private func diskGroup(_ url: URL) throws -> String? {
        try ProjectPackage.open(at: url).1.group
    }

    private func assertFlatOnDisk() throws {
        let packages = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == ProjectPackage.packageExtension }
        for pkg in packages {
            XCTAssertEqual(pkg.deletingLastPathComponent().standardizedFileURL.path, dir.standardizedFileURL.path)
        }
        let nonPackages = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension != ProjectPackage.packageExtension }
        XCTAssertTrue(nonPackages.isEmpty, "Grouping must never create folders or move packages on disk")
    }

    func testEditorMoveOpenProjectToExistingFolderAndOutAgain() async throws {
        let url = try makePackage("正在剪辑")
        let host = AppModel()
        let session = try host.open(path: url.path)
        let lib = makeLibrary(host: host)
        try await lib.loadNow()
        _ = try lib.createFolder(named: "成片系列")

        XCTAssertTrue(lib.moveProject(path: url.path, toFolder: "成片系列"))
        XCTAssertEqual(session.project.group, "成片系列")
        XCTAssertEqual(try diskGroup(url), "成片系列")
        XCTAssertEqual(lib.entries.first { $0.path == url.path }?.group, "成片系列")
        try assertFlatOnDisk()

        XCTAssertTrue(lib.moveProject(path: url.path, toFolder: nil))
        XCTAssertNil(session.project.group)
        XCTAssertNil(try diskGroup(url))
        XCTAssertNil(lib.entries.first { $0.path == url.path }?.group)
    }

    func testEditorCreateFolderAndMovePersistsFolderAndReusesExistingCaseInsensitively() async throws {
        let first = try makePackage("第一条")
        let second = try makePackage("第二条", group: "旧组")
        let host = AppModel()
        let session = try host.open(path: first.path)
        let lib = makeLibrary(host: host)
        try await lib.loadNow()

        let created = try lib.createFolderAndMove(path: first.path, named: "  灵感合集  ")
        XCTAssertEqual(created, "灵感合集")
        XCTAssertTrue(lib.customFolders.contains("灵感合集"))
        XCTAssertEqual(session.project.group, "灵感合集")
        XCTAssertEqual(try diskGroup(first), "灵感合集")

        let reused = try lib.createFolderAndMove(path: second.path, named: "灵感合集 ")
        XCTAssertEqual(reused, "灵感合集")
        _ = try lib.createFolderAndMove(path: second.path, named: "Tutorials")
        let ascii = try lib.createFolderAndMove(path: first.path, named: "tUtOrIaLs")
        XCTAssertEqual(ascii, "Tutorials")
        XCTAssertEqual(lib.customFolders.filter { $0.caseInsensitiveCompare("Tutorials") == .orderedSame }.count, 1)
        XCTAssertEqual(try diskGroup(first), "Tutorials")

        // Persisted empty/occupied custom folder index survives a fresh LibraryModel.
        let reloaded = makeLibrary(host: host)
        XCTAssertTrue(reloaded.customFolders.contains("灵感合集"))
        XCTAssertTrue(reloaded.customFolders.contains("Tutorials"))
    }

    func testProjectDragPayloadRoundTripsAndIgnoresForeignText() throws {
        let tricky = "/Users/test/我的 录像/含\n换行 & 符号.laochen"
        let encoded = ProjectDragPayload.encode(path: tricky)
        XCTAssertNotEqual(encoded, tricky)
        XCTAssertEqual(ProjectDragPayload.parse(encoded), tricky)
        XCTAssertNil(ProjectDragPayload.parse(tricky))
        XCTAssertNil(ProjectDragPayload.parse("https://example.com"))
        XCTAssertNil(ProjectDragPayload.parse(ProjectDragPayload.prefix))
        XCTAssertNil(ProjectDragPayload.parse(ProjectDragPayload.prefix + "not-base64***"))

        let url = try makePackage("文本保护")
        let lib = makeLibrary(host: AppModel())
        XCTAssertFalse(lib.handleProjectDrop(["/Users/someone/dragged-text"], toFolder: "任意文件夹"))
        XCTAssertNil(try diskGroup(url))
    }

    func testLibraryDragDropMovesSwitchesAndReturnsToRoot() async throws {
        let url = try makePackage("可拖拽项目")
        let lib = makeLibrary(host: AppModel())
        try await lib.loadNow()
        _ = try lib.createFolder(named: "甲文件夹")
        _ = try lib.createFolder(named: "乙文件夹")
        let payload = ProjectDragPayload.encode(path: url.path)

        XCTAssertTrue(lib.handleProjectDrop(["foreign text", payload], toFolder: "甲文件夹"))
        XCTAssertEqual(try diskGroup(url), "甲文件夹")
        try assertFlatOnDisk()

        XCTAssertTrue(lib.handleProjectDrop([payload], toFolder: "乙文件夹"))
        XCTAssertEqual(try diskGroup(url), "乙文件夹")
        XCTAssertEqual(lib.entries.first { $0.path == url.path }?.group, "乙文件夹")
        try assertFlatOnDisk()

        // Dropping on the "< 全部项目" back button uses targetFolder = nil.
        XCTAssertTrue(lib.handleProjectDrop([payload], toFolder: nil))
        XCTAssertNil(try diskGroup(url))
        XCTAssertNil(lib.entries.first { $0.path == url.path }?.group)
        try assertFlatOnDisk()
    }
}
