import XCTest
@testable import LaochenCore

final class PackageTests: XCTestCase {
    // MARK: JSON round trip

    func testProjectJSONRoundTrip() throws {
        var p = makeProject(duration: 93.4)
        p.sources.mic = FileSource(file: "mic.wav")
        p.sources.cursor = FileSource(file: "cursor.jsonl")
        try p.run("""
        [{"op":"edit.delete-range","start":12,"end":19.5,"source":true},
         {"op":"edit.speed","start":40,"end":50,"factor":2,"source":true},
         {"op":"zoom.add","start":3.2,"end":6,"at":[0.42,0.31],"scale":2,"source":true},
         {"op":"tilt.add","start":4,"end":7,"rotateX":8,"rotateY":-12,"scale":0.9,"offsetX":0.1,"source":true},
         {"op":"style.set","background":{"type":"gradient","colors":["#1f2937","#4b5563"]}}]
        """)
        let data = try ProjectCoding.encoder().encode(p)
        let decoded = try ProjectCoding.decoder().decode(Project.self, from: data)
        XCTAssertEqual(decoded, p)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"schemaVersion\" : 1"))
        XCTAssertTrue(text.contains("\"zoomSegments\""))
        XCTAssertTrue(text.contains("\"sourceStart\""))
    }

    func testDecodesPRDSampleWithMissingOptionalSections() throws {
        let json = """
        {"schemaVersion":1,"name":"Feature demo",
         "sources":{"screen":{"file":"screen.mov","size":[2560,1440],"fps":60,"duration":93.4}},
         "timeline":{"clips":[{"id":"c1","sourceStart":0,"sourceEnd":12,"speed":1},
                              {"id":"c2","sourceStart":19.5,"sourceEnd":40,"speed":1},
                              {"id":"c3","sourceStart":40,"sourceEnd":50,"speed":2}]},
         "zoomSegments":[{"id":"z1","start":3.2,"end":6,"center":[0.42,0.31],"scale":2,"origin":"auto"}]}
        """
        let p = try ProjectCoding.decoder().decode(Project.self, from: Data(json.utf8))
        try p.validate()
        XCTAssertEqual(p.timelineDuration, 12 + 20.5 + 5, accuracy: 1e-9)
        XCTAssertEqual(p.zoomSegments[0].origin, .auto)
        XCTAssertEqual(p.cursor, CursorSettings())
    }

    func testValidationCatchesBadProjects() throws {
        var p = makeProject(duration: 10)
        p.timeline.clips[0].sourceEnd = 20
        XCTAssertThrowsCode(try p.validate(), .outOfRange)
        p = makeProject(duration: 10)
        p.timeline.clips.append(p.timeline.clips[0])
        XCTAssertThrowsCode(try p.validate(), .duplicateId)
        p = makeProject(duration: 10)
        p.schemaVersion = 99
        XCTAssertThrowsCode(try p.validate(), .unsupportedSchema)
        p = makeProject(duration: 10)
        p.timeline.clips[0].speed = 0
        XCTAssertThrowsCode(try p.validate(), .invalidValue)
    }

    // MARK: Package

    func testCreateOpenSave() throws {
        let dir = try makeTempDirectory()
        let url = dir.appendingPathComponent("Demo.laochen")
        let p = makeProject()
        let pkg = try ProjectPackage.create(at: url, project: p)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathComponent("project.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathComponent("checkpoints").path))
        XCTAssertThrowsCode(try ProjectPackage.create(at: url, project: p), .projectExists)

        var edited = p
        try edited.run(#"[{"op":"edit.split","time":10}]"#)
        try pkg.save(edited)
        let reopened = try ProjectPackage.open(at: url)
        XCTAssertEqual(reopened.project, edited)

        // No temp files are left behind by the atomic write.
        let names = try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
        XCTAssertEqual(names, ["checkpoints", "project.json"])
    }

    func testOpenErrors() throws {
        let dir = try makeTempDirectory()
        XCTAssertThrowsCode(try ProjectPackage.open(at: dir.appendingPathComponent("Nope.laochen")), .projectNotFound)
        let bad = dir.appendingPathComponent("Bad.laochen")
        try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: bad.appendingPathComponent("project.json"))
        XCTAssertThrowsCode(try ProjectPackage.open(at: bad), .invalidProject)
    }

    func testSaveRefusesInvalidProject() throws {
        let dir = try makeTempDirectory()
        let pkg = try ProjectPackage.create(at: dir.appendingPathComponent("A.laochen"), project: makeProject())
        var broken = makeProject()
        broken.timeline.clips = []
        XCTAssertThrowsCode(try pkg.save(broken), .emptyTimeline)
        XCTAssertEqual(try ProjectPackage.open(at: pkg.url).project, makeProject())
    }

    func testTracks() throws {
        let dir = try makeTempDirectory()
        var p = makeProject()
        p.sources.mic = FileSource(file: "mic.wav")
        let pkg = try ProjectPackage.create(at: dir.appendingPathComponent("T.laochen"), project: p)
        try Data().write(to: pkg.url.appendingPathComponent("screen.mov"))
        let tracks = pkg.tracks(for: p)
        XCTAssertEqual(tracks.screen, pkg.url.appendingPathComponent("screen.mov").path)
        XCTAssertNil(tracks.mic, "listed but missing on disk")
        XCTAssertNil(tracks.system)
        XCTAssertNil(tracks.cursor)
    }

    // MARK: Checkpoints

    func testCheckpointCreateListRestoreIsUndoable() throws {
        let dir = try makeTempDirectory()
        let p = makeProject()
        let pkg = try ProjectPackage.create(at: dir.appendingPathComponent("C.laochen"), project: p)
        var s = EditSession(project: p)

        try pkg.createCheckpoint(name: "before rough cut", note: "safe point", project: s.project,
                                 now: Date(timeIntervalSince1970: 100))
        try s.apply(ops: ops(#"[{"op":"edit.delete-range","start":10,"end":60},{"op":"zoom.add","start":1,"end":2,"at":[0.5,0.5],"scale":2}]"#))
        let edited = s.project
        try pkg.createCheckpoint(name: "after", note: nil, project: edited, now: Date(timeIntervalSince1970: 200))

        let list = try pkg.listCheckpoints()
        XCTAssertEqual(list.map(\.name), ["before rough cut", "after"])
        XCTAssertEqual(list[0].note, "safe point")
        XCTAssertEqual(list[0].timelineDuration, 100, accuracy: 1e-9)
        XCTAssertEqual(list[1].timelineDuration, 50, accuracy: 1e-9)

        // Restore, then undo the restore.
        try s.replace(with: try pkg.loadCheckpoint(name: "before rough cut"), label: "restore")
        XCTAssertEqual(s.project, p)
        try s.undo()
        XCTAssertEqual(s.project, edited)
        try s.redo()
        XCTAssertEqual(s.project, p)
    }

    func testCheckpointErrors() throws {
        let dir = try makeTempDirectory()
        let p = makeProject()
        let pkg = try ProjectPackage.create(at: dir.appendingPathComponent("E.laochen"), project: p)
        try pkg.createCheckpoint(name: "a", note: nil, project: p)
        XCTAssertThrowsCode(try pkg.createCheckpoint(name: "a", note: nil, project: p), .checkpointExists)
        XCTAssertThrowsCode(try pkg.loadCheckpoint(name: "missing"), .checkpointNotFound)
        for bad in ["", "  ", "../x", "a/b", ".hidden", "a:b"] {
            XCTAssertThrowsCode(try pkg.createCheckpoint(name: bad, note: nil, project: p), .invalidCheckpointName)
        }
        XCTAssertNoThrow(try pkg.createCheckpoint(name: "录制前 before", note: nil, project: p))
    }
}
