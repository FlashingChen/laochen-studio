import XCTest
@testable import LaochenCore

final class CursorTrackTests: XCTestCase {
    private let sample = """
        {"type":"meta","version":1,"captureSize":[2000,1000],"area":[0,0,1000,500],"scale":2,"source":"eventTap","keyEventsCaptured":true,"cursorShapesCaptured":true}
        {"t":0.5,"type":"move","x":1000,"y":250,"nx":0.5,"ny":0.25}
        {"t":1.0,"type":"click","button":"left","state":"down","x":500,"y":500,"nx":0.25,"ny":0.5}
        {"t":1.1,"type":"click","button":"left","state":"up","x":500,"y":500,"nx":0.25,"ny":0.5}
        {"t":1.5,"type":"scroll","dx":0,"dy":-12,"x":500,"y":500,"nx":0.25,"ny":0.5}
        {"t":2.0,"type":"key","special":"return","mods":["cmd"]}
        {"t":2.5,"type":"cursor","shape":"ibeam"}
        """

    func testParsesAllEventTypesAndMeta() {
        let track = CursorTrack.parse(Data(sample.utf8))
        XCTAssertEqual(track.meta?.captureSize, [2000, 1000])
        XCTAssertEqual(track.meta?.keyEventsCaptured, true)
        XCTAssertEqual(track.events.map(\.type), [.move, .click, .click, .scroll, .key, .cursor])
        XCTAssertEqual(track.skippedLines, 0)
        XCTAssertEqual(track.clickCount, 1, "only button-down counts as a click")
        XCTAssertEqual(track.keyEventCount, 1)
        XCTAssertEqual(track.events[3].dy, -12)
        XCTAssertEqual(track.events[4].special, "return")
        XCTAssertEqual(track.events[4].mods, ["cmd"])
        XCTAssertEqual(track.events[5].shape, "ibeam")
    }

    func testSkipsBadLinesAndUnknownTypes() {
        let text = """
            {"t":1.0,"type":"move","nx":0.1,"ny":0.2}
            this is not json
            {"t":2.0,"type":"hologram","nx":0.1}
            {"type":"move"}
            {"t":3.0,"type":"move","nx":0.3,"ny":0.4}

            """
        let track = CursorTrack.parse(Data(text.utf8))
        XCTAssertEqual(track.events.count, 2)
        // "not json" and the move without t are unreadable; the unknown type is silently ignored.
        XCTAssertEqual(track.skippedLines, 2)
    }

    func testDerivesNormalizedFromPixels() {
        let text = """
            {"type":"meta","version":1,"captureSize":[2000,1000],"area":[0,0,1000,500],"scale":2,"source":"nsevent","keyEventsCaptured":false,"cursorShapesCaptured":false}
            {"t":1.0,"type":"click","button":"left","state":"down","x":500,"y":250}
            """
        let e = CursorTrack.parse(Data(text.utf8)).events[0]
        XCTAssertEqual(e.nx ?? -1, 0.25, accuracy: 1e-9)
        XCTAssertEqual(e.ny ?? -1, 0.25, accuracy: 1e-9)
    }

    func testSortsOutOfOrderEvents() {
        let text = """
            {"t":2.0,"type":"move","nx":0.2,"ny":0.2}
            {"t":1.0,"type":"move","nx":0.1,"ny":0.1}
            """
        XCTAssertEqual(CursorTrack.parse(Data(text.utf8)).events.map(\.t), [1.0, 2.0])
    }

    func testRoundTrip() throws {
        let original = CursorTrack.parse(Data(sample.utf8))
        let data = try original.jsonlData()
        let again = CursorTrack.parse(data)
        XCTAssertEqual(again.meta, original.meta)
        XCTAssertEqual(again.events, original.events)
        XCTAssertEqual(data.split(separator: 0x0A).count, 7, "meta line plus six events, one per line")
    }

    func testKeyEventsNeverCarryCharacters() throws {
        let track = CursorTrack(events: [.key(t: 1, special: nil, mods: ["shift"]), .key(t: 2, special: "tab")])
        let text = String(decoding: try track.jsonlData(), as: UTF8.self)
        XCTAssertFalse(text.contains("\"key\":\""), "no key/character field")
        XCTAssertFalse(text.contains("\"char"))
        let keys = Set(Mirror(reflecting: CursorEvent.key(t: 0)).children.compactMap(\.label))
        XCTAssertFalse(keys.contains("key") || keys.contains("character") || keys.contains("characters"))
    }

    func testRoundsForCompactOutput() throws {
        let e = CursorEvent(t: 1.23456789, type: .move, x: 100.123456, y: 5.55, nx: 0.123456789, ny: 0.5)
        let text = String(decoding: try CursorTrack(events: [e]).jsonlData(), as: UTF8.self)
        XCTAssertTrue(text.contains("\"t\":1.235"), text)
        XCTAssertTrue(text.contains("\"nx\":0.12346"), text)
        XCTAssertTrue(text.contains("\"x\":100.1"), text)
    }

    func testLoadFromPackage() throws {
        let dir = try makeTempDirectory().appendingPathComponent("P.laochen")
        var project = makeProject(duration: 10)
        let pkg = try ProjectPackage.create(at: dir, project: project)
        XCTAssertThrowsCode(try pkg.loadCursorTrack(for: project), .noCursorData)

        project.sources.cursor = FileSource(file: "cursor.jsonl")
        try Data(sample.utf8).write(to: dir.appendingPathComponent("cursor.jsonl"))
        XCTAssertEqual(try pkg.loadCursorTrack(for: project).events.count, 6)
    }

    func testCreateEmptyPackage() throws {
        let dir = try makeTempDirectory().appendingPathComponent("E.laochen")
        let pkg = try ProjectPackage.createEmpty(at: dir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pkg.checkpointsURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: pkg.projectFileURL.path))
        XCTAssertThrowsCode(try ProjectPackage.createEmpty(at: dir), .projectExists)
    }
}

// MARK: - Audio placement

final class AudioGapPlannerTests: XCTestCase {
    func testContiguousBuffersNeedNothing() {
        var p = AudioGapPlanner(sampleRate: 48_000)
        XCTAssertEqual(p.plan(start: 0, frames: 480), .init(silenceFrames: 0, skipFrames: 0))
        p.didWrite(480)
        XCTAssertEqual(p.plan(start: 0.01, frames: 480), .init(silenceFrames: 0, skipFrames: 0))
    }

    func testLateStartGetsLeadingSilence() {
        let p = AudioGapPlanner(sampleRate: 48_000)
        XCTAssertEqual(p.plan(start: 0.5, frames: 480), .init(silenceFrames: 24_000, skipFrames: 0))
    }

    func testGapInTheMiddleIsFilled() {
        var p = AudioGapPlanner(sampleRate: 48_000)
        p.didWrite(48_000)
        XCTAssertEqual(p.plan(start: 2.0, frames: 480), .init(silenceFrames: 48_000, skipFrames: 0))
    }

    func testSamplesBeforeTimeZeroAreDropped() {
        let p = AudioGapPlanner(sampleRate: 48_000)
        XCTAssertEqual(p.plan(start: -0.1, frames: 9_600), .init(silenceFrames: 0, skipFrames: 4_800))
        XCTAssertEqual(p.plan(start: -1, frames: 480), .init(silenceFrames: 0, skipFrames: 480))
    }

    func testOverlapIsTrimmed() {
        var p = AudioGapPlanner(sampleRate: 48_000)
        p.didWrite(48_000)
        XCTAssertEqual(p.plan(start: 0.9, frames: 9_600), .init(silenceFrames: 0, skipFrames: 4_800))
    }

    func testTailPadsToDuration() {
        var p = AudioGapPlanner(sampleRate: 48_000)
        p.didWrite(96_000)
        XCTAssertEqual(p.tailFrames(duration: 3.0), 48_000)
        XCTAssertEqual(p.tailFrames(duration: 1.0), 0)
    }
}
