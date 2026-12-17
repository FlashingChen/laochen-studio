import XCTest
@testable import LaochenCore

final class AuthorAudioTests: XCTestCase {
    func testHistoryRecordsAuthorPerStep() throws {
        var s = EditSession(project: makeProject())
        try s.apply(label: "a", ops: ops(#"[{"op":"edit.split","time":10}]"#), author: .user)
        try s.apply(label: "b", ops: ops(#"[{"op":"edit.split","time":20}]"#), author: .agent)
        try s.apply(label: "c", ops: ops(#"[{"op":"edit.split","time":30}]"#))
        XCTAssertEqual(s.history.undo.map(\.author), [.cli, .agent, .user])
        try s.undo()
        // An undone step keeps its author in the redo list.
        XCTAssertEqual(s.history.redo.map(\.author), [.cli])
        try s.redo()
        XCTAssertEqual(s.history.undo.first?.author, .cli)
    }

    func testReplaceTakesAuthorAndParseIsLenient() throws {
        var s = EditSession(project: makeProject())
        var p = s.project
        p.cursor.size = 2
        try s.replace(with: p, label: "restore", author: .user)
        XCTAssertEqual(s.history.undo.first?.author, .user)
        XCTAssertEqual(EditAuthor.parse("agent"), .agent)
        XCTAssertEqual(EditAuthor.parse("AGENT"), .agent)
        XCTAssertEqual(EditAuthor.parse("nonsense"), .cli)
        XCTAssertEqual(EditAuthor.parse(nil), .cli)
    }

    func testPreviewDoesNotTouchHistory() throws {
        let s = EditSession(project: makeProject())
        let next = try s.preview(ops: ops(#"[{"op":"cursor.set","size":2}]"#))
        XCTAssertEqual(next.cursor.size, 2)
        XCTAssertEqual(s.project.cursor.size, 1.2)
        XCTAssertFalse(s.canUndo)
    }

    private func withTracks() -> Project {
        var p = makeProject()
        p.sources.mic = FileSource(file: "mic.wav")
        p.sources.system = FileSource(file: "system.wav")
        return p
    }

    func testAudioSet() throws {
        var p = withTracks()
        try p.run(#"[{"op":"audio.set","mic":{"gain":-6,"muted":true},"system":{"gain":3}}]"#)
        XCTAssertEqual(p.audio.mic, AudioTrackSettings(gain: -6, muted: true))
        XCTAssertEqual(p.audio.system, AudioTrackSettings(gain: 3, muted: false))
        try p.run(#"[{"op":"audio.set","mic":{"muted":false}}]"#)
        XCTAssertEqual(p.audio.mic, AudioTrackSettings(gain: -6, muted: false))
    }

    func testAudioSetErrors() throws {
        var p = withTracks()
        XCTAssertThrowsCode(try p.run(#"[{"op":"audio.set"}]"#), .missingArgument)
        XCTAssertThrowsCode(try p.run(#"[{"op":"audio.set","mic":{}}]"#), .missingArgument)
        XCTAssertThrowsCode(try p.run(#"[{"op":"audio.set","mic":{"gain":40}}]"#), .invalidValue)
        var none = makeProject()
        XCTAssertThrowsCode(try none.run(#"[{"op":"audio.set","mic":{"gain":1}}]"#), .notSupported)
    }
}
