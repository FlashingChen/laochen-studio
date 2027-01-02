import Foundation
import XCTest
import LaochenCore
@testable import LaochenStudioKit

@MainActor
final class FolderAndEditorDeleteTests: XCTestCase {
    private var dir: URL!
    private var supportDir: URL!
    private var indexURL: URL!

    override func setUp() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("laochen-folders-\(UUID().uuidString)", isDirectory: true)
        dir = base.appendingPathComponent("Projects", isDirectory: true)
        supportDir = base.appendingPathComponent("Support", isDirectory: true)
        indexURL = supportDir.appendingPathComponent("library-folders.json")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir.deletingLastPathComponent())
    }

    private func makePackage(_ name: String, group: String? = nil) throws -> URL {
        var project = Project.make(name: name, size: [1920, 1080], fps: 60, duration: 12)
        project.group = group
        let pkg = try ProjectPackage.create(at: dir.appendingPathComponent(name + ".laochen"), project: project)
        if let group { try ProjectFiles.writeGroup(group, package: pkg.url) }
        return pkg.url
    }

    private func canon(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }
    private func canon(_ entry: LibraryEntry) -> String { canon(URL(fileURLWithPath: entry.path)) }

    private func makeModel(host: AppModel? = nil) -> LibraryModel {
        LibraryModel(host: host ?? AppModel(), folder: dir, folderIndexURL: indexURL)
    }

    /// Every package stays directly inside the root directory, and no subfolder directories are ever created.
    private func assertFlatPackages(_ expectedURLs: [URL], file: StaticString = #filePath, line: UInt = #line) throws {
        let contents = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        let packages = contents.filter { $0.pathExtension == ProjectPackage.packageExtension }
        XCTAssertEqual(Set(packages.map(canon)), Set(expectedURLs.map(canon)), "package set changed", file: file, line: line)
        for p in packages {
            XCTAssertEqual(p.deletingLastPathComponent().standardizedFileURL.path, dir.standardizedFileURL.path,
                           "package must stay at the root", file: file, line: line)
        }
        for item in contents where item.pathExtension != ProjectPackage.packageExtension {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: item.path, isDirectory: &isDir)
            XCTAssertFalse(isDir.boolValue, "unexpected subfolder on disk: \(item.lastPathComponent)", file: file, line: line)
        }
    }

    // MARK: 编辑器内一键删除

    func testEditorDeleteTrashesPackageClosesSessionAndReturnsToLibraryState() async throws {
        let url = try makePackage("NG 录制")
        let keep = try makePackage("保留录制")
        let host = AppModel(recentsURL: supportDir.appendingPathComponent("recents.json"))
        let fakeTrash = supportDir.appendingPathComponent("Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeTrash, withIntermediateDirectories: true)
        host.trasher = { u in
            let dest = fakeTrash.appendingPathComponent(u.lastPathComponent)
            try FileManager.default.moveItem(at: u, to: dest)
            return dest
        }

        var editor: EditorModel?
        var didCloseEditor = false
        host.onOpen = { _, session in editor = EditorModel(session: session, host: host) }
        host.onClose = { _ in
            editor?.shutdown()
            editor = nil
            didCloseEditor = true
        }
        _ = try host.open(path: url.path)
        XCTAssertNotNil(editor)
        XCTAssertTrue(host.recents.paths.contains(url.path))
        let revBefore = host.libraryRevision

        let lib = makeModel(host: host)
        await lib.loadNow()
        XCTAssertEqual(Set(lib.entries.map(canon)), Set([canon(url), canon(keep)]))

        var pausedPlayback = false
        try EditorDeleteFlow.perform(host: host, path: url.path, pausePlayback: { pausedPlayback = true })

        XCTAssertTrue(pausedPlayback, "playback must be paused before trashing")
        XCTAssertTrue(didCloseEditor, "onClose must shut down and release the editor model")
        XCTAssertNil(editor, "no zombie editor model left behind")
        XCTAssertTrue(host.sessions.isEmpty)
        XCTAssertNil(host.currentPath)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "original package moved out of root")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fakeTrash.appendingPathComponent("NG 录制.laochen").path),
                      "package landed in Trash via host trasher")
        XCTAssertFalse(host.recents.paths.contains(url.path), "recent entry removed")
        XCTAssertGreaterThan(host.libraryRevision, revBefore)

        // Library rescan shows only the surviving project, with clean root navigation.
        await lib.loadNow()
        XCTAssertEqual(lib.entries.map(\.name), ["保留录制"])
        XCTAssertNil(lib.activeFolder)
        XCTAssertNil(lib.selection)

        try EditorDeleteFlow.perform(host: host, path: keep.path, pausePlayback: {})
        await lib.loadNow()
        XCTAssertTrue(lib.entries.isEmpty)
        XCTAssertTrue(host.sessions.isEmpty)
        try assertFlatPackages([])
    }

    func testEditorDeleteFailureKeepsProjectAndSessionIntact() throws {
        let url = try makePackage("锁定录制")
        let host = AppModel()
        _ = try host.open(path: url.path)
        struct DummyError: Error {}
        host.trasher = { _ in throw DummyError() }
        XCTAssertThrowsError(try EditorDeleteFlow.perform(host: host, path: url.path, pausePlayback: {}))
        XCTAssertNotNil(host.sessions[AppModel.key(url)], "failed trash must not drop the open session")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    // MARK: 单层文件夹聚合与磁盘平铺

    func testSingleLayerFolderAggregationAndRootOnlyShowsUngrouped() async throws {
        let a1 = try makePackage("A1", group: "教程")
        let a2 = try makePackage("A2", group: "教程")
        let b1 = try makePackage("B1", group: "灵感")
        let u1 = try makePackage("U1")
        let u2 = try makePackage("U2", group: "   ")

        let lib = makeModel()
        try lib.createFolder(named: "空文件夹")
        await lib.loadNow()

        XCTAssertEqual(lib.folderSummaries.map(\.name), ["教程", "空文件夹", "灵感"].sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        let byName = Dictionary(uniqueKeysWithValues: lib.folderSummaries.map { ($0.name, $0.count) })
        XCTAssertEqual(byName["教程"], 2)
        XCTAssertEqual(byName["灵感"], 1)
        XCTAssertEqual(byName["空文件夹"], 0)

        XCTAssertEqual(Set(lib.rootProjects.map(canon)), Set([canon(u1), canon(u2)]),
                       "root shows ungrouped items only, never items already inside folders")
        XCTAssertTrue(lib.activeFolderEntries.isEmpty)
        lib.activeFolder = "教程"
        XCTAssertEqual(Set(lib.activeFolderEntries.map(canon)), Set([canon(a1), canon(a2)]))

        // Global search finds items inside folders even from root view, then returns cleanly.
        lib.activeFolder = nil
        lib.query = "A1"
        XCTAssertTrue(lib.isSearching)
        XCTAssertEqual(lib.rootProjects.map(canon), [canon(a1)])
        lib.query = "   "
        XCTAssertFalse(lib.isSearching)
        XCTAssertEqual(Set(lib.rootProjects.map(canon)), Set([canon(u1), canon(u2)]))
        _ = b1
        try assertFlatPackages([a1, a2, b1, u1, u2])
    }

    // MARK: 空文件夹持久化与校验

    func testEmptyFolderPersistenceValidationAndNoDiskFolder() async throws {
        _ = try makePackage("甲")
        let host = AppModel()
        let lib1 = makeModel(host: host)
        let created = try lib1.createFolder(named: "  下期选题  ")
        XCTAssertEqual(created, "下期选题")
        XCTAssertTrue(lib1.customFolders.contains("下期选题"))

        XCTAssertThrowsError(try lib1.createFolder(named: "   ")) { e in
            XCTAssertEqual((e as? LaochenError)?.code, .invalidValue)
        }
        XCTAssertThrowsError(try lib1.createFolder(named: "下期选题")) { e in
            XCTAssertEqual((e as? LaochenError)?.code, .invalidValue)
        }
        XCTAssertThrowsError(try lib1.createFolder(named: "  下期选题  "))

        // A brand-new model instance over the same index restores the empty folder without touching disk folders.
        let lib2 = makeModel(host: AppModel())
        await lib2.loadNow()
        XCTAssertEqual(lib2.customFolders, ["下期选题"])
        XCTAssertEqual(lib2.folderSummaries.first { $0.name == "下期选题" }?.count, 0)
        lib2.activeFolder = "下期选题"
        lib2.refresh()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(lib2.activeFolder, "下期选题", "an empty folder must stay open after refresh")
        XCTAssertTrue(lib2.activeFolderEntries.isEmpty)

        let rootItems = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(rootItems, ["甲.laochen"], "no folder directories created on disk")
        try assertFlatPackages([dir.appendingPathComponent("甲.laochen")])
    }

    // MARK: 重命名文件夹迁移 group

    func testRenameFolderMigratesGroupForOpenAndClosedProjectsKeepingPaths() async throws {
        let p1 = try makePackage("第一集", group: "旧系列")
        let p2 = try makePackage("第二集", group: "旧系列")
        let other = try makePackage("别的", group: "另一个")
        let ungrouped = try makePackage("散件")

        let host = AppModel()
        let openSession = try host.open(path: p1.path)
        let lib = makeModel(host: host)
        await lib.loadNow()
        lib.activeFolder = "旧系列"

        try lib.renameFolder(from: "旧系列", to: "新系列")

        XCTAssertEqual(try ProjectPackage.open(at: p1).project.group, "新系列")
        XCTAssertEqual(try ProjectPackage.open(at: p2).project.group, "新系列")
        XCTAssertEqual(openSession.project.group, "新系列", "open session stays in sync")
        XCTAssertEqual(try ProjectPackage.open(at: other).project.group, "另一个")
        XCTAssertNil(try ProjectPackage.open(at: ungrouped).project.group)
        XCTAssertEqual(lib.activeFolder, "新系列")
        XCTAssertFalse(lib.allFolderNames.contains("旧系列"))
        XCTAssertEqual(lib.activeFolderEntries.count, 2)

        // Duplicate target name is rejected without merging folders.
        XCTAssertThrowsError(try lib.renameFolder(from: "新系列", to: "另一个"))
        XCTAssertEqual(try ProjectPackage.open(at: p1).project.group, "新系列")

        try assertFlatPackages([p1, p2, other, ungrouped])
    }

    // MARK: 删除文件夹保留项目

    func testDeleteFolderKeepsProjectsMovesThemToRootAndNeverTrashes() async throws {
        let p1 = try makePackage("课程 1", group: "课程")
        let p2 = try makePackage("课程 2", group: "课程")
        let outside = try makePackage("外部")

        let host = AppModel()
        var trashCalls = 0
        host.trasher = { _ in trashCalls += 1; return URL(fileURLWithPath: "/dev/null") }
        let lib = makeModel(host: host)
        try lib.createFolder(named: "空分类")
        await lib.loadNow()

        lib.activeFolder = "课程"
        try lib.deleteFolder("课程")

        XCTAssertNil(lib.activeFolder, "deleting the open folder exits cleanly to root")
        XCTAssertEqual(trashCalls, 0, "deleting a folder must never trash video files")
        XCTAssertNil(try ProjectPackage.open(at: p1).project.group)
        XCTAssertNil(try ProjectPackage.open(at: p2).project.group)
        XCTAssertTrue(lib.folderSummaries.allSatisfy { $0.name != "课程" })
        XCTAssertEqual(Set(lib.rootProjects.map(canon)), Set([canon(p1), canon(p2), canon(outside)]))

        // Empty custom folder deletion persists too.
        try lib.deleteFolder("空分类")
        let reloaded = makeModel(host: AppModel())
        await reloaded.loadNow()
        XCTAssertFalse(reloaded.customFolders.contains("空分类"))
        XCTAssertFalse(reloaded.allFolderNames.contains("空分类"))

        try assertFlatPackages([p1, p2, outside])
    }

    // MARK: 移动项目进出文件夹

    func testMoveProjectIntoAcrossAndOutOfFoldersAndGlobalSearch() async throws {
        let a = try makePackage("作品 A")
        let b = try makePackage("作品 B", group: "默认")
        let lib = makeModel()
        try lib.createFolder(named: "精选")
        await lib.loadNow()

        lib.moveProject(path: a.path, toFolder: "精选")
        XCTAssertEqual(lib.entry(a.path)?.group, "精选")
        XCTAssertEqual(try ProjectPackage.open(at: a).project.group, "精选")
        XCTAssertTrue(lib.rootProjects.isEmpty, "grouped project no longer clutters the root")
        XCTAssertEqual(lib.activeFolderEntries.count, 0)
        lib.activeFolder = "精选"
        XCTAssertEqual(lib.activeFolderEntries.map(canon), [canon(a)])

        // Move from one folder to another, then out back to root.
        lib.moveProject(path: a.path, toFolder: "默认")
        XCTAssertEqual(lib.activeFolderEntries.count, 0, "moved out of 精选")
        lib.activeFolder = "默认"
        XCTAssertEqual(Set(lib.activeFolderEntries.map(canon)), Set([canon(a), canon(b)]))
        lib.moveProject(path: a.path, toFolder: nil)
        XCTAssertNil(try ProjectPackage.open(at: a).project.group)
        XCTAssertEqual(lib.rootProjects.map(canon), [canon(a)])

        // Moving to a brand-new folder name creates the logical group naturally.
        lib.moveProject(path: b.path, toFolder: "临时合集")
        XCTAssertEqual(lib.entry(b.path)?.group, "临时合集")
        XCTAssertTrue(lib.allFolderNames.contains("临时合集"))
        lib.moveProject(path: a.path, toFolder: "临时合集")

        // Search inside folder view still searches globally, then returns to current folder level.
        lib.activeFolder = "临时合集"
        lib.query = "作品 B"
        XCTAssertEqual(lib.rootProjects.map(canon), [canon(b)])
        lib.query = ""
        XCTAssertEqual(lib.activeFolder, "临时合集")
        XCTAssertEqual(Set(lib.activeFolderEntries.map(canon)), Set([canon(a), canon(b)]))

        try assertFlatPackages([a, b])
    }

    func testRecordInsideFolderAssignsDefaultGUIGroup() throws {
        let host = AppModel()
        host.recording.defaultGUIGroup = "当前文件夹"
        XCTAssertEqual(host.recording.defaultGUIGroup, "当前文件夹")
        // RecordModel.startParams reads this default into StartParams.group.
        let rm = RecordModel(host: host)
        XCTAssertEqual(rm.startParams().group, "当前文件夹")
        host.recording.defaultGUIGroup = nil
        XCTAssertNil(rm.startParams().group)
    }
}
