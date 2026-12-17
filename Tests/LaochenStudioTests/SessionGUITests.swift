import XCTest
import LaochenCore
@testable import LaochenStudioKit

@MainActor
final class SessionGUITests: XCTestCase {
    private func makeSession(duration: Double = 100) throws -> ProjectSession {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("laochen-gui-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let project = Project.make(name: "T", size: [1920, 1080], fps: 60, duration: duration)
        let pkg = try ProjectPackage.create(at: dir.appendingPathComponent("T.laochen"), project: project)
        let (p, loaded) = try ProjectPackage.open(at: pkg.url)
        return ProjectSession(package: p, project: loaded)
    }

    private func ops(_ json: String) throws -> [EditOp] { try EditOp.decodeList(from: Data("{\"ops\": \(json)}".utf8)) }

    func testSliderDragIsOneUndoStep() throws {
        let s = try makeSession()
        for v in stride(from: 1.0, through: 2.0, by: 0.1) {
            try s.previewDraft(ops: EditorOps.cursor(size: v))
        }
        XCTAssertEqual(s.displayProject.cursor.size, 2.0, accuracy: 1e-9)
        XCTAssertEqual(s.project.cursor.size, 1.2, "the committed project does not move during a drag")
        XCTAssertFalse(s.edit.canUndo)
        let onDisk = try ProjectPackage.open(at: s.package.url).project
        XCTAssertEqual(onDisk.cursor.size, 1.2, "nothing is written during a drag")

        _ = try s.commitDraft(label: "Cursor", ops: EditorOps.cursor(size: 2.0))
        XCTAssertNil(s.draft)
        XCTAssertEqual(s.edit.history.undo.count, 1)
        XCTAssertEqual(s.edit.history.undo.first?.author, .user)
        XCTAssertEqual(try ProjectPackage.open(at: s.package.url).project.cursor.size, 2.0)
        _ = try s.undo(steps: 1)
        XCTAssertEqual(s.project.cursor.size, 1.2)
        XCTAssertFalse(s.edit.canUndo)
    }

    func testCancelDraftLeavesNothing() throws {
        let s = try makeSession()
        try s.previewDraft(ops: EditorOps.cursor(size: 3))
        s.cancelDraft()
        XCTAssertEqual(s.displayProject.cursor.size, 1.2)
        XCTAssertFalse(s.edit.canUndo)
    }

    func testAuthorsFlowIntoHistory() throws {
        let s = try makeSession()
        _ = try s.apply(label: nil, ops: try ops(#"[{"op":"edit.split","time":10}]"#), dryRun: false)
        _ = try s.apply(label: nil, ops: try ops(#"[{"op":"edit.split","time":20}]"#), dryRun: false, author: .agent)
        _ = try s.commitDraft(label: "Cursor", ops: EditorOps.cursor(size: 2))
        XCTAssertEqual(s.edit.history.undo.map(\.author), [.user, .agent, .cli])
        _ = try s.createCheckpoint(name: "x", note: nil)
        _ = try s.apply(label: nil, ops: try ops(#"[{"op":"edit.split","time":30}]"#), dryRun: false)
        XCTAssertTrue(try s.restoreCheckpoint(name: "x", author: .user))
        XCTAssertEqual(s.edit.history.undo.first?.author, .user)
    }

    func testExternalChangeDecision() throws {
        let p = Project.make(name: "T", duration: 10)
        var other = p
        other.cursor.size = 2
        let enc = ProjectCoding.encoder()
        let mine = try enc.encode(p), theirs = try enc.encode(other)
        XCTAssertEqual(ExternalChange.decide(lastWritten: mine, current: mine, hostProject: p), .ignore)
        // Same content, different bytes (formatting): still nothing to do.
        let compact = try JSONEncoder().encode(p)
        XCTAssertEqual(ExternalChange.decide(lastWritten: mine, current: compact, hostProject: p), .ignore)
        XCTAssertEqual(ExternalChange.decide(lastWritten: mine, current: theirs, hostProject: p), .offerReload(other))
        XCTAssertEqual(ExternalChange.decide(lastWritten: mine, current: Data("nope".utf8), hostProject: p), .unreadable("project.json on disk is not valid"))
        XCTAssertEqual(ExternalChange.decide(lastWritten: mine, current: nil, hostProject: p), .unreadable("project.json is missing"))
        var invalid = other
        invalid.cursor.smoothing = 5
        if case .unreadable = ExternalChange.decide(lastWritten: mine, current: try enc.encode(invalid), hostProject: p) {} else { XCTFail("invalid project must not be offered") }
    }

    func testReloadAndKeepFlow() throws {
        let s = try makeSession()
        var external = s.project
        external.cursor.size = 3
        try ProjectCoding.encoder().encode(external).write(to: s.package.projectFileURL, options: .atomic)
        s.checkExternalChange()
        XCTAssertEqual(s.pendingReload, external)
        XCTAssertEqual(s.project.cursor.size, 1.2, "never replaced silently")

        try s.reloadFromDisk()
        XCTAssertEqual(s.project.cursor.size, 3)
        XCTAssertNil(s.pendingReload)
        XCTAssertEqual(s.edit.history.undo.first?.label, "reload from disk")
        _ = try s.undo(steps: 1)
        XCTAssertEqual(s.project.cursor.size, 1.2)

        // Keep mine: disk goes back to the host version.
        try ProjectCoding.encoder().encode(external).write(to: s.package.projectFileURL, options: .atomic)
        s.checkExternalChange()
        XCTAssertNotNil(s.pendingReload)
        try s.keepHostVersion()
        XCTAssertNil(s.pendingReload)
        XCTAssertEqual(try ProjectPackage.open(at: s.package.url).project.cursor.size, 1.2)
        s.checkExternalChange()
        XCTAssertNil(s.pendingReload, "the host's own write is not an external change")
    }

    func testAudioOpThroughSession() throws {
        let s = try makeSession()
        XCTAssertThrowsError(try s.apply(label: nil, ops: [.audioSet(AudioSetOp(mic: AudioPatch(gain: -3)))], dryRun: false)) { e in
            XCTAssertEqual((e as? LaochenError)?.code, .notSupported)
        }
    }

    // MARK: Selection rules

    func testOneSelectionAtATimeAndEscape() throws {
        let s = try makeSession(duration: 20)
        _ = try s.apply(label: "t", ops: try ops(#"[{"op":"zoom.add","start":2,"end":4,"at":[0.5,0.5],"scale":2},{"op":"tilt.add","time":8,"rotateX":5,"rotateY":0}]"#),
                        dryRun: false, author: .user)
        let m = EditorModel(session: s, host: AppModel())
        let zid = s.project.zoomSegments[0].id, tid = s.project.tiltKeyframes[0].id
        m.selectZoom(zid)
        XCTAssertEqual(m.selectedZoomId, zid)
        m.selectTilt(tid)
        XCTAssertNil(m.selectedZoomId, "selecting a keyframe drops the zoom selection")
        XCTAssertEqual(m.tab, .tilt)
        XCTAssertEqual(m.playback.time, 8, accuracy: 1e-6, "the playhead goes to the keyframe")
        m.selectClip(m.scene.clips[0].id)
        XCTAssertNil(m.selectedTiltId)
        XCTAssertTrue(m.escape())
        XCTAssertTrue(m.selection.isEmpty)
        XCTAssertFalse(m.escape(), "nothing left to drop")
        m.shutdown()
    }

    func testDeleteRemovesSelectedKeyframeAndDragMovesIt() throws {
        let s = try makeSession(duration: 20)
        _ = try s.apply(label: "t", ops: try ops(#"[{"op":"tilt.add","time":8,"rotateX":5,"rotateY":0}]"#), dryRun: false, author: .user)
        let m = EditorModel(session: s, host: AppModel())
        let tid = s.project.tiltKeyframes[0].id
        m.selectTilt(tid)
        m.tiltMoveChanged(id: tid, to: 11)
        XCTAssertEqual(s.project.tiltKeyframes[0].time, 8, "a drag is a draft")
        m.tiltMoveEnded(id: tid, to: 11)
        XCTAssertEqual(s.project.tiltKeyframes[0].time, 11, accuracy: 1e-6)
        XCTAssertEqual(s.edit.history.undo.count, 2, "the move is one undo step")
        m.deleteSelection()
        XCTAssertTrue(s.project.tiltKeyframes.isEmpty)
        m.shutdown()
    }

    func testAgentButtonReturnsToPreviousTab() throws {
        let m = EditorModel(session: try makeSession(), host: AppModel())
        m.tab = .style
        m.tab = .agent
        XCTAssertEqual(m.tabBeforeAgent, .style)
        m.shutdown()
    }
}
