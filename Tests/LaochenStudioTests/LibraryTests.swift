import XCTest
import LaochenCore
import LaochenIPC
@testable import LaochenStudioKit

@MainActor
final class LibraryHostTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("laochen-lib-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    private func makePackage(_ name: String) throws -> URL {
        let project = Project.make(name: name, size: [1920, 1080], fps: 60, duration: 40)
        return try ProjectPackage.create(at: dir.appendingPathComponent(name + ".laochen"), project: project).url
    }

    private func ops(_ json: String) throws -> [EditOp] { try EditOp.decodeList(from: Data("{\"ops\": \(json)}".utf8)) }

    func testRenamingAnOpenProjectKeepsSessionAndHistory() throws {
        let host = AppModel(recentsURL: dir.appendingPathComponent("recents.json"))
        var closed: [String] = [], opened: [String] = []
        host.onClose = { closed.append($0) }
        host.onOpen = { key, _ in opened.append(key) }
        let url = try makePackage("Draft")
        let session = try host.open(path: url.path)
        _ = try session.apply(label: "split", ops: ops(#"[{"op":"edit.split","time":10}]"#), dryRun: false, author: .user)

        let entry = try host.rename(path: nil, to: "Final cut")
        let newKey = AppModel.key(dir.appendingPathComponent("Final cut.laochen"))
        XCTAssertEqual(entry.path, newKey)
        XCTAssertEqual(entry.name, "Final cut")
        XCTAssertEqual(host.currentPath, newKey)
        XCTAssertTrue(host.sessions[newKey] === session, "the same session moves with the folder")
        XCTAssertEqual(closed, [AppModel.key(url)], "the editor lets go of the old files")
        XCTAssertEqual(opened.last, newKey)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try ProjectPackage.open(at: URL(fileURLWithPath: newKey)).project.name, "Final cut")
        XCTAssertTrue(session.edit.canUndo, "undo history survives the rename")
        _ = try session.undo(steps: 1)
        XCTAssertEqual(session.project.name, "Final cut")
        XCTAssertEqual(session.project.timeline.clips.count, 1)
        XCTAssertEqual(host.recents.paths.first, newKey)
        XCTAssertFalse(host.recents.paths.contains(AppModel.key(url)))
        // The recents file follows.
        XCTAssertEqual(RecentProjects.load(from: dir.appendingPathComponent("recents.json")).paths.first, newKey)
    }

    func testRenamingAClosedProjectAndConflicts() throws {
        let host = AppModel()
        let a = try makePackage("A")
        _ = try makePackage("B")
        XCTAssertThrowsError(try host.rename(path: a.path, to: "B")) { e in
            XCTAssertEqual((e as? LaochenError)?.code, .projectExists)
        }
        XCTAssertThrowsError(try host.rename(path: a.path, to: "x/y")) { e in
            XCTAssertEqual((e as? LaochenError)?.code, .invalidValue)
        }
        let e = try host.rename(path: a.path, to: "C")
        XCTAssertEqual(e.name, "C")
        XCTAssertEqual(try ProjectPackage.open(at: URL(fileURLWithPath: e.path)).project.name, "C")
        XCTAssertTrue(host.sessions.isEmpty, "renaming a closed project does not open it")
    }

    func testRenameRefusedWhileBlocked() throws {
        let host = AppModel()
        let a = try makePackage("A")
        _ = try host.open(path: a.path)
        host.relocationBlocker = { _ in "An agent is editing this project." }
        XCTAssertThrowsError(try host.rename(path: nil, to: "B"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: a.path))
    }

    func testDuplicateAndTrash() throws {
        let host = AppModel()
        host.trasher = { url in try FileManager.default.removeItem(at: url); return url }
        let a = try makePackage("Demo")
        _ = try host.open(path: a.path)
        let copy = try host.duplicate(path: a.path)
        XCTAssertEqual(copy.name, "Demo copy")
        XCTAssertEqual(host.sessions.count, 1, "the copy is not opened")
        let before = host.libraryRevision
        _ = try host.trash(path: a.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: a.path))
        XCTAssertTrue(host.sessions.isEmpty, "an open project is closed before it is trashed")
        XCTAssertNil(host.currentPath)
        XCTAssertGreaterThan(host.libraryRevision, before)
        XCTAssertEqual(host.library(folder: dir).projects.map(\.name), ["Demo copy"])
    }

    func testSectionsAndLabels() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = ISO8601DateFormatter().date(from: "2026-12-19T15:00:00Z")!
        func entry(_ iso: String) -> LibraryEntry {
            LibraryEntry(path: "/\(iso)", name: iso, state: .ready, createdAt: nil, modifiedAt: ISO8601DateFormatter().date(from: iso)!)
        }
        let list = ["2026-12-19T09:00:00Z", "2026-12-18T22:00:00Z", "2026-12-15T10:00:00Z", "2026-12-02T10:00:00Z",
                    "2026-11-20T10:00:00Z", "2025-03-01T10:00:00Z"].map(entry)
        XCTAssertEqual(LibraryLogic.sections(list, now: now, calendar: cal).map(\.title),
                       ["Today", "Yesterday", "This Week", "This Month", "November 2026", "March 2025"])
        XCTAssertEqual(LibraryLogic.dateLabel(list[0].modifiedAt, now: now, calendar: cal), "09:00")
        XCTAssertEqual(LibraryLogic.dateLabel(list[1].modifiedAt, now: now, calendar: cal), "Yesterday 22:00")
        XCTAssertEqual(LibraryLogic.dateLabel(list[4].modifiedAt, now: now, calendar: cal), "Nov 20")
        XCTAssertEqual(LibraryLogic.dateLabel(list[5].modifiedAt, now: now, calendar: cal), "Mar 1, 2025")
        XCTAssertEqual(LibraryLogic.columns(width: 1384, minimum: 240, spacing: 18), 5)
        XCTAssertEqual(LibraryLogic.columns(width: 100, minimum: 240, spacing: 18), 1)
        XCTAssertEqual(LibraryLogic.duration(42.4), "0:42")
        XCTAssertEqual(LibraryLogic.duration(3723), "1:02:03")
        XCTAssertEqual(LibraryLogic.neighbour(of: "/b", in: ["/a", "/b", "/c"].map { LibraryEntry(path: $0, name: $0, state: .ready, createdAt: nil, modifiedAt: now) }), "/c")
        XCTAssertEqual(LibraryLogic.neighbour(of: "/c", in: ["/a", "/c"].map { LibraryEntry(path: $0, name: $0, state: .ready, createdAt: nil, modifiedAt: now) }), "/a")
        XCTAssertEqual(LibraryLogic.dropAction(URL(fileURLWithPath: "/x/A.laochen")), .open(URL(fileURLWithPath: "/x/A.laochen")))
        XCTAssertEqual(LibraryLogic.dropAction(URL(fileURLWithPath: "/x/clip.MOV")), .importVideo(URL(fileURLWithPath: "/x/clip.MOV")))
        XCTAssertEqual(LibraryLogic.dropAction(URL(fileURLWithPath: "/x/a.txt")), .ignore)
    }

    func testProjectSectionsOrderAndUngroupedLast() {
        let t1 = Date(timeIntervalSince1970: 1000)
        let t2 = Date(timeIntervalSince1970: 2000)
        let t3 = Date(timeIntervalSince1970: 3000)
        let entries = [
            LibraryEntry(path: "/a", name: "A", group: "OldGroup", state: .ready, createdAt: nil, modifiedAt: t1),
            LibraryEntry(path: "/b", name: "B", group: nil, state: .ready, createdAt: nil, modifiedAt: t3),
            LibraryEntry(path: "/c", name: "C", group: "NewGroup", state: .ready, createdAt: nil, modifiedAt: t2),
            LibraryEntry(path: "/d", name: "D", group: "OldGroup", state: .ready, createdAt: nil, modifiedAt: t3),
        ]
        let sections = LibraryLogic.projectSections(entries)
        XCTAssertEqual(sections.map(\.title), ["OldGroup", "NewGroup", "未归类"])
        XCTAssertEqual(sections.map(\.groupName), ["OldGroup", "NewGroup", nil])
        XCTAssertEqual(sections[0].entries.map(\.name), ["D", "A"])
        XCTAssertEqual(sections[2].entries.map(\.name), ["B"])
    }

    func testSetGroupAndRenameGroupSyncOpenAndClosedProjects() throws {
        let host = AppModel()
        let openPkg = try makePackage("OpenDemo")
        let closedPkg = try makePackage("ClosedDemo")
        let otherPkg = try makePackage("Other")

        let session = try host.open(path: openPkg.path)
        _ = try session.apply(label: "split", ops: ops(#"[{"op":"edit.split","time":10}]"#), dryRun: false, author: .user)

        let beforeRev = host.libraryRevision
        let e1 = try host.setGroup(path: nil, to: "  教程系列  ")
        XCTAssertEqual(e1.group, "教程系列")
        XCTAssertEqual(session.project.group, "教程系列")
        XCTAssertEqual(try ProjectPackage.open(at: openPkg).project.group, "教程系列")
        XCTAssertGreaterThan(host.libraryRevision, beforeRev)

        // Undo keeps the group metadata.
        _ = try session.undo(steps: 1)
        XCTAssertEqual(session.project.group, "教程系列")

        // Closed project is updated directly on disk without opening a session.
        let e2 = try host.setGroup(path: closedPkg.path, to: "教程系列")
        XCTAssertEqual(e2.group, "教程系列")
        XCTAssertEqual(host.sessions.count, 1)
        XCTAssertEqual(try ProjectPackage.open(at: closedPkg).project.group, "教程系列")

        _ = try host.setGroup(path: otherPkg.path, to: "产品发布")

        // Filter by group and ungrouped.
        let tutorialListing = host.library(folder: dir, group: "教程系列")
        XCTAssertEqual(Set(tutorialListing.projects.map(\.name)), ["OpenDemo", "ClosedDemo"])
        XCTAssertEqual(tutorialListing.groups.map(\.name), ["产品发布", "教程系列"])

        // Rename group across both open and closed projects.
        let report = try host.renameGroup(from: "教程系列", to: "进阶教程", folder: dir)
        XCTAssertEqual(report, GroupRenameReport(from: "教程系列", to: "进阶教程", updated: 2))
        XCTAssertEqual(session.project.group, "进阶教程")
        XCTAssertEqual(try ProjectPackage.open(at: closedPkg).project.group, "进阶教程")

        // Dissolve group (to: nil) moves them back to ungrouped.
        let dissolved = try host.renameGroup(from: "进阶教程", to: nil, folder: dir)
        XCTAssertEqual(dissolved, GroupRenameReport(from: "进阶教程", to: nil, updated: 2))
        XCTAssertNil(session.project.group)
        XCTAssertNil(try ProjectPackage.open(at: closedPkg).project.group)
        let ungrouped = host.library(folder: dir, group: "__ungrouped__")
        XCTAssertEqual(Set(ungrouped.projects.map(\.name)), ["OpenDemo", "ClosedDemo"])

        // Clearing via empty string also clears group.
        _ = try host.setGroup(path: otherPkg.path, to: "   ")
        XCTAssertNil(try ProjectPackage.open(at: otherPkg).project.group)
    }

    func testRouterProjectGroupEndpointsAndLibraryModel() async throws {
        let host = AppModel()
        let router = Router(model: host, quit: {})
        let p1 = try makePackage("One")
        let p2 = try makePackage("Two")

        let setRes = await router.handle(IPCRequest(method: "project.group.set", project: p1.path, params: .object(["group": .string("Series A")])))
        XCTAssertTrue(setRes.ok)
        XCTAssertEqual(setRes.result?["group"]?.stringValue, "Series A")

        let listRes = await router.handle(IPCRequest(method: "project.list", params: .object(["folder": .string(dir.path), "group": .string("series a")])))
        XCTAssertTrue(listRes.ok)
        XCTAssertEqual(listRes.result?["projects"]?.arrayValue?.count, 1)
        XCTAssertEqual(listRes.result?["groups"]?.arrayValue?.count, 1)

        let groupListRes = await router.handle(IPCRequest(method: "project.group.list", params: .object(["folder": .string(dir.path)])))
        XCTAssertTrue(groupListRes.ok)
        XCTAssertEqual(groupListRes.result?["groups"]?.arrayValue?.first?["name"]?.stringValue, "Series A")

        let renameRes = await router.handle(IPCRequest(method: "project.group.rename", params: .object([
            "from": .string("Series A"),
            "to": .string("Series B"),
            "folder": .string(dir.path),
        ])))
        XCTAssertTrue(renameRes.ok)
        XCTAssertEqual(renameRes.result?["updated"]?.doubleValue, 1)

        let clearRes = await router.handle(IPCRequest(method: "project.group.set", project: p1.path, params: .object(["group": .null])))
        XCTAssertTrue(clearRes.ok)
        XCTAssertNil(try ProjectPackage.open(at: p1).project.group)

        // LibraryModel filtering and prompt handoff.
        _ = try host.setGroup(path: p1.path, to: "教程")
        let lib = LibraryModel(host: host, folder: dir)
        await lib.loadNow()
        XCTAssertEqual(lib.groupMode, .project)
        XCTAssertEqual(lib.groups.map(\.name), ["教程"])
        XCTAssertEqual(lib.ungroupedCount, 1)
        lib.selectedGroupFilter = ""
        XCTAssertEqual(lib.visible.map(\.name), ["Two"])
        lib.selectedGroupFilter = "教程"
        XCTAssertEqual(lib.visible.map(\.name), ["One"])
        lib.selectedGroupFilter = nil
        XCTAssertEqual(lib.sections().map(\.title), ["教程", "未归类"])

        let prompt = lib.libraryOrganizePrompt(request: "把未归类的按主题归类")
        XCTAssertTrue(prompt.contains(dir.path))
        XCTAssertTrue(prompt.contains("教程"))
        XCTAssertTrue(prompt.contains("project group set"))
        XCTAssertTrue(prompt.contains("把未归类的按主题归类"))
        _ = p2
    }

    func testRecordingControllerGroupValidationAndApply() async throws {
        XCTAssertNil(try RecordingController.validatedGroup(nil))
        XCTAssertNil(try RecordingController.validatedGroup(""))
        XCTAssertNil(try RecordingController.validatedGroup("   \n  "))
        XCTAssertEqual(try RecordingController.validatedGroup("  Demo Group  "), "Demo Group")

        for bad in ["Demo\u{0001}", String(repeating: "a", count: ProjectGroupNaming.maxLength + 1)] {
            XCTAssertThrowsError(try RecordingController.validatedGroup(bad)) { err in
                XCTAssertEqual((err as? LaochenError)?.code, .invalidValue)
            }
        }

        let host = AppModel()
        let router = Router(model: host, quit: {})

        // Invalid --group on record.start fails fast before starting capture or probing TCC.
        let invalidRes = await router.handle(IPCRequest(
            method: "record.start",
            params: .object(["group": .string("bad\u{0007}group")])
        ))
        XCTAssertFalse(invalidRes.ok)
        XCTAssertEqual(invalidRes.error?.code, ErrorCode.invalidValue.rawValue)
        XCTAssertNil(host.recording.pendingGroup)

        // Applying a pending group updates the opened session, disk project.json, and bumps libraryRevision.
        let pkg = try makePackage("RecordedDemo")
        let session = try host.open(path: pkg.path)
        let beforeRev = host.libraryRevision
        XCTAssertFalse(try host.recording.applyGroup("   ", to: session))
        XCTAssertEqual(host.libraryRevision, beforeRev)

        XCTAssertTrue(try host.recording.applyGroup("  Demo  ", to: session))
        XCTAssertEqual(session.project.group, "Demo")
        XCTAssertEqual(try ProjectPackage.open(at: pkg).project.group, "Demo")
        XCTAssertGreaterThan(host.libraryRevision, beforeRev)
    }
}
