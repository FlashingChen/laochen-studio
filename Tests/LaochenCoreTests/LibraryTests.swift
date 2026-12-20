import Foundation
import XCTest
@testable import LaochenCore

final class LibraryTests: XCTestCase {
    private func makePackage(_ dir: URL, _ name: String, duration: Double = 30) throws -> URL {
        let project = Project.make(name: name, size: [1920, 1080], fps: 60, duration: duration)
        return try ProjectPackage.create(at: dir.appendingPathComponent(name + ".laochen"), project: project).url
    }

    func testScanReadsStatesAndSortsNewestFirst() throws {
        let dir = try makeTempDirectory()
        let old = try makePackage(dir, "Old")
        let new = try makePackage(dir, "New", duration: 12)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86400)],
                                              ofItemAtPath: old.appendingPathComponent("project.json").path)
        // A crashed recording: marker, no project.json.
        let crashed = dir.appendingPathComponent("Crashed.laochen")
        try FileManager.default.createDirectory(at: crashed, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: crashed.appendingPathComponent("recording.json"))
        // Broken project.json.
        let broken = dir.appendingPathComponent("Broken.laochen")
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("nope".utf8).write(to: broken.appendingPathComponent("project.json"))
        // Not packages.
        try Data().write(to: dir.appendingPathComponent("notes.txt"))
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Folder"), withIntermediateDirectories: true)

        let entries = ProjectLibrary.scan(folder: dir)
        XCTAssertEqual(Set(entries.map(\.name)), ["Old", "New", "Crashed", "Broken"])
        let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })
        XCTAssertEqual(byName["New"]?.state, .ready)
        XCTAssertEqual(byName["New"]?.duration ?? 0, 12, accuracy: 1e-9)
        XCTAssertEqual(byName["New"]?.screenSize, [1920, 1080])
        XCTAssertEqual(byName["Crashed"]?.state, .incomplete)
        XCTAssertNotNil(byName["Crashed"]?.problem)
        XCTAssertEqual(byName["Broken"]?.state, .unreadable)
        XCTAssertLessThan(entries.firstIndex { $0.name == "New" }!, entries.firstIndex { $0.name == "Old" }!)

        let recording = ProjectLibrary.scan(folder: dir, recordingPath: crashed.path).first { $0.name == "Crashed" }
        XCTAssertEqual(recording?.state, .recording)
        _ = new
    }

    func testScanAddsExtrasOnceAndSkipsMissing() throws {
        let dir = try makeTempDirectory(), other = try makeTempDirectory()
        let a = try makePackage(dir, "A")
        let b = try makePackage(other, "B")
        let entries = ProjectLibrary.scan(folder: dir, extra: [a, b, other.appendingPathComponent("Gone.laochen")])
        XCTAssertEqual(entries.map(\.name).sorted(), ["A", "B"])
    }

    func testFilterMatchesEveryWordIgnoringCase() {
        let e = ["Onboarding Demo", "Settings démo", "Release notes"].map {
            LibraryEntry(path: "/x/\($0).laochen", name: $0, state: .ready, createdAt: nil, modifiedAt: Date())
        }
        XCTAssertEqual(ProjectLibrary.filter(e, query: "demo").map(\.name), ["Onboarding Demo", "Settings démo"])
        XCTAssertEqual(ProjectLibrary.filter(e, query: "on demo").map(\.name), ["Onboarding Demo"])
        XCTAssertEqual(ProjectLibrary.filter(e, query: "  ").count, 3)
    }

    func testNaming() throws {
        XCTAssertEqual(try ProjectNaming.validate("  Demo  "), "Demo")
        for bad in ["", "  ", ".hidden", "a/b", "a:b", "a\\b", String(repeating: "x", count: 121)] {
            XCTAssertThrowsCode(try ProjectNaming.validate(bad), .invalidValue)
        }
        let dir = URL(fileURLWithPath: "/tmp/lib")
        let taken: Set<String> = ["/tmp/lib/Demo.laochen", "/tmp/lib/Demo 2.laochen"]
        XCTAssertEqual(ProjectNaming.availableURL(in: dir, name: "Demo", exists: { taken.contains($0.path) }).lastPathComponent, "Demo 3.laochen")
        XCTAssertEqual(ProjectNaming.availableURL(in: dir, name: "Fresh", exists: { taken.contains($0.path) }).lastPathComponent, "Fresh.laochen")
        XCTAssertEqual(ProjectNaming.copyName("Demo"), "Demo copy")
        XCTAssertEqual(ProjectNaming.copyName("Demo copy"), "Demo copy")
    }

    func testMoveRenameAndDuplicate() throws {
        let dir = try makeTempDirectory()
        let a = try makePackage(dir, "A")
        _ = try makePackage(dir, "Taken")
        XCTAssertThrowsCode(try ProjectFiles.movePackage(a, toName: "Taken"), .projectExists)
        let moved = try ProjectFiles.movePackage(a, toName: "Better")
        try ProjectFiles.writeName("Better", package: moved)
        XCTAssertEqual(try ProjectPackage.open(at: moved).project.name, "Better")
        XCTAssertFalse(FileManager.default.fileExists(atPath: a.path))
        // Case-only change.
        let cased = try ProjectFiles.movePackage(moved, toName: "BETTER")
        XCTAssertEqual(cased.lastPathComponent, "BETTER.laochen")
        XCTAssertTrue(FileManager.default.fileExists(atPath: cased.appendingPathComponent("project.json").path))

        let copy = try ProjectFiles.duplicate(cased)
        XCTAssertEqual(copy.lastPathComponent, "Better copy.laochen")
        XCTAssertEqual(try ProjectPackage.open(at: copy).project.name, "Better copy")
        let copy2 = try ProjectFiles.duplicate(cased)
        XCTAssertEqual(copy2.lastPathComponent, "Better copy 2.laochen")
        XCTAssertEqual(try ProjectPackage.open(at: copy2).project.name, "Better copy 2")
    }

    func testRecents() throws {
        var r = RecentProjects()
        for i in 0..<25 { r.touch("/p/\(i).laochen", at: Date(timeIntervalSince1970: Double(i))) }
        XCTAssertEqual(r.items.count, RecentProjects.limit)
        XCTAssertEqual(r.paths.first, "/p/24.laochen")
        r.touch("/p/10.laochen")
        XCTAssertEqual(r.paths.first, "/p/10.laochen")
        XCTAssertEqual(r.paths.filter { $0 == "/p/10.laochen" }.count, 1)
        r.move("/p/10.laochen", to: "/p/ten.laochen")
        XCTAssertEqual(r.paths.first, "/p/ten.laochen")
        r.remove("/p/ten.laochen")
        XCTAssertFalse(r.paths.contains("/p/ten.laochen"))
        r.prune { $0 != "/p/24.laochen" }
        XCTAssertFalse(r.paths.contains("/p/24.laochen"))

        let file = try makeTempDirectory().appendingPathComponent("recents.json")
        r.save(to: file)
        XCTAssertEqual(RecentProjects.load(from: file), r)
        XCTAssertEqual(RecentProjects.load(from: file.appendingPathExtension("missing")), RecentProjects())
    }

    func testSetNameRewritesHistory() throws {
        var s = EditSession(project: makeProject())
        try s.apply(ops: ops(#"[{"op":"edit.split","time":10}]"#))
        s.setName("Renamed")
        XCTAssertEqual(s.project.name, "Renamed")
        try s.undo()
        XCTAssertEqual(s.project.name, "Renamed", "undo never brings the old name back")
        try s.redo()
        XCTAssertEqual(s.project.name, "Renamed")
        XCTAssertEqual(s.project.timeline.clips.count, 2)
    }

    func testProjectGroupBackwardCompatibilityAndValidation() throws {
        // Decoding a project without a `group` key succeeds with `group == nil`.
        let p = Project.make(name: "Legacy", duration: 10)
        var rawObj = try JSONSerialization.jsonObject(with: ProjectCoding.encoder().encode(p)) as! [String: Any]
        rawObj.removeValue(forKey: "group")
        let legacyData = try JSONSerialization.data(withJSONObject: rawObj)
        let decoded = try ProjectCoding.decoder().decode(Project.self, from: legacyData)
        XCTAssertNil(decoded.group)

        // Encoding with a group round-trips cleanly.
        var grouped = p
        grouped.group = "教程系列"
        let roundTripped = try ProjectCoding.decoder().decode(Project.self, from: ProjectCoding.encoder().encode(grouped))
        XCTAssertEqual(roundTripped.group, "教程系列")

        // Validation rules.
        XCTAssertEqual(try ProjectGroupNaming.validate("  教程系列  "), "教程系列")
        XCTAssertNil(ProjectGroupNaming.normalize("   \n  "))
        XCTAssertEqual(ProjectGroupNaming.normalize("  Demo  "), "Demo")
        for bad in ["", "   ", "\n", "a\nb", String(repeating: "x", count: 81)] {
            XCTAssertThrowsCode(try ProjectGroupNaming.validate(bad), .invalidValue)
        }
    }

    func testLibraryReadsFilterAndSummarizesGroups() throws {
        let dir = try makeTempDirectory()
        var p1 = Project.make(name: "Ep 1", size: [1920, 1080], fps: 60, duration: 10)
        p1.group = "  教程系列  "
        let u1 = try ProjectPackage.create(at: dir.appendingPathComponent("Ep 1.laochen"), project: p1).url

        var p2 = Project.make(name: "Ep 2", size: [1920, 1080], fps: 60, duration: 15)
        p2.group = "教程系列"
        let u2 = try ProjectPackage.create(at: dir.appendingPathComponent("Ep 2.laochen"), project: p2).url

        var p3 = Project.make(name: "Release Demo", size: [1920, 1080], fps: 60, duration: 20)
        p3.group = "Product Launch"
        let u3 = try ProjectPackage.create(at: dir.appendingPathComponent("Release Demo.laochen"), project: p3).url

        _ = try makePackage(dir, "Scratch")

        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)],
                                              ofItemAtPath: u1.appendingPathComponent("project.json").path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)],
                                              ofItemAtPath: u2.appendingPathComponent("project.json").path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -1800)],
                                              ofItemAtPath: u3.appendingPathComponent("project.json").path)

        let entries = ProjectLibrary.scan(folder: dir)
        XCTAssertEqual(entries.first { $0.name == "Ep 1" }?.group, "教程系列")
        XCTAssertNil(entries.first { $0.name == "Scratch" }?.group)

        // Filter matches both name and group.
        XCTAssertEqual(Set(ProjectLibrary.filter(entries, query: "教程").map(\.name)), ["Ep 1", "Ep 2"])
        XCTAssertEqual(ProjectLibrary.filter(entries, query: "launch release").map(\.name), ["Release Demo"])

        // Group summaries are sorted by latestModifiedAt desc.
        let summaries = ProjectLibrary.groups(in: entries)
        XCTAssertEqual(summaries.map(\.name), ["教程系列", "Product Launch"])
        XCTAssertEqual(summaries.map(\.count), [2, 1])

        // EditSession.setGroup updates group everywhere in undo/redo history without creating an undo step.
        var s = EditSession(project: makeProject())
        try s.apply(ops: ops(#"[{"op":"edit.split","time":10}]"#))
        s.setGroup("教程系列")
        XCTAssertEqual(s.project.group, "教程系列")
        try s.undo()
        XCTAssertEqual(s.project.group, "教程系列")
        try s.redo()
        XCTAssertEqual(s.project.group, "教程系列")
    }
}
