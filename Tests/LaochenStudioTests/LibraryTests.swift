import XCTest
import LaochenCore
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
}
