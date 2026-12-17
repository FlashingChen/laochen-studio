import XCTest
import LaochenCore
import LaochenRender
@testable import LaochenStudioKit

final class AgentTests: XCTestCase {
    func testDetectionSearchesPathAndInstallLocations() {
        let present: Set<String> = ["/opt/homebrew/bin/claude", "/home/u/.local/bin/agy", "/home/u/.nvm/versions/node/v22/bin/codex"]
        let d = AgentDetector(path: "/usr/bin:/bin", home: "/home/u", isExecutable: { present.contains($0) },
                              listDirectory: { $0 == "/home/u/.nvm/versions/node" ? ["v20", "v22"] : [] })
        XCTAssertEqual(d.find(.claude), "/opt/homebrew/bin/claude")
        XCTAssertEqual(d.find(.antigravity), "/home/u/.local/bin/agy")
        XCTAssertEqual(d.find(.codex), "/home/u/.nvm/versions/node/v22/bin/codex")
        XCTAssertEqual(d.detectAll().count, 3)
    }

    func testMissingAgentsAreNotFound() {
        let d = AgentDetector(path: "/usr/bin", home: "/h", isExecutable: { _ in false }, listDirectory: { _ in [] })
        XCTAssertTrue(d.detectAll().isEmpty)
        // PATH is searched before the fixed locations.
        let both = AgentDetector(path: "/custom/bin", home: "/h", isExecutable: { $0 == "/custom/bin/claude" || $0 == "/opt/homebrew/bin/claude" }, listDirectory: { _ in [] })
        XCTAssertEqual(both.find(.claude), "/custom/bin/claude")
    }

    func testChipLabels() {
        XCTAssertEqual(AgentOutput.chipLabels(forShell: "/b/laochen zoom add --start 3 --end 5 --json"), ["zoom add"])
        XCTAssertEqual(AgentOutput.chipLabels(forShell: #"cd /x && "/b/laochen" checkpoint create "before cut" && laochen undo"#), ["checkpoint create", "undo"])
        XCTAssertEqual(AgentOutput.chipLabels(forShell: "laochen --help"), ["help"])
        XCTAssertEqual(AgentOutput.chipLabels(forShell: "laochen render --frame 4 --out /tmp/a.png"), ["render"])
        XCTAssertTrue(AgentOutput.chipLabels(forShell: "ls -la /tmp").isEmpty)
    }

    func testParseClaudeStream() {
        let use = #"{"type":"assistant","message":{"content":[{"type":"text","text":"Cutting."},{"type":"tool_use","id":"tu1","name":"Bash","input":{"command":"laochen edit idle --mode cut"}}]}}"#
        XCTAssertEqual(AgentOutput.parse(line: use), [.message("Cutting."), .commandStarted(id: "tu1", text: "laochen edit idle --mode cut")])
        let res = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tu1","content":"ok","is_error":false}]}}"#
        XCTAssertEqual(AgentOutput.parse(line: res), [.commandFinished(id: "tu1", ok: true)])
        let bad = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tu2","is_error":true}]}}"#
        XCTAssertEqual(AgentOutput.parse(line: bad), [.commandFinished(id: "tu2", ok: false)])
        XCTAssertEqual(AgentOutput.parse(line: #"{"type":"result","subtype":"success","is_error":false,"result":"Done."}"#), [.result("Done.", isError: false)])
        XCTAssertEqual(AgentOutput.parse(line: #"{"type":"result","subtype":"error_max_turns","result":""}"#), [.result("", isError: true)])
        XCTAssertTrue(AgentOutput.parse(line: #"{"type":"system","subtype":"init"}"#).isEmpty)
        XCTAssertTrue(AgentOutput.parse(line: "not json").isEmpty)
    }

    func testParseCodexStream() {
        let done = #"{"type":"item.completed","item":{"id":"item_1","type":"command_execution","command":"laochen zoom regenerate","exit_code":1,"status":"failed"}}"#
        XCTAssertEqual(AgentOutput.parse(line: done), [.commandStarted(id: "item_1", text: "laochen zoom regenerate"), .commandFinished(id: "item_1", ok: false)])
        XCTAssertEqual(AgentOutput.parse(line: #"{"type":"item.completed","item":{"type":"agent_message","text":"All set."}}"#), [.message("All set.")])
        XCTAssertEqual(AgentOutput.parse(line: #"{"type":"item.started","item":{"id":"i2","type":"command_execution","command":"laochen undo"}}"#), [.commandStarted(id: "i2", text: "laochen undo")])
        if case .result(_, let err)? = AgentOutput.parse(line: #"{"type":"turn.failed","error":{"message":"boom"}}"#).first { XCTAssertTrue(err) } else { XCTFail() }
    }

    func testTranscriptBuildsChipsAndFinishes() {
        var t = AgentTranscript()
        t.apply(.commandStarted(id: "a", text: "laochen checkpoint create x && laochen zoom list"))
        t.apply(.commandStarted(id: "b", text: "ls"))
        XCTAssertEqual(t.chips.map(\.label), ["checkpoint create", "zoom list"])
        t.apply(.commandFinished(id: "a", ok: true))
        XCTAssertEqual(t.chips.map(\.state), [.done, .done])
        t.apply(.commandStarted(id: "c", text: "laochen apply f.json"))
        t.finishRunning(ok: false)
        XCTAssertEqual(t.chips.last?.state, .failed)
        t.apply(.message("thinking"))
        XCTAssertEqual(t.answer, "thinking")
        t.apply(.result("Final", isError: false))
        XCTAssertEqual(t.answer, "Final")
    }

    func testLineSplitterHandlesChunkBoundaries() {
        var s = LineSplitter()
        XCTAssertEqual(s.push(Data("{\"a\":1}\n{\"b\"".utf8)), ["{\"a\":1}"])
        XCTAssertEqual(s.push(Data(":2}\n\n".utf8)), ["{\"b\":2}"])
        XCTAssertEqual(s.push(Data("tail".utf8)), [])
        XCTAssertEqual(s.finish(), ["tail"])
    }

    func testLauncherSetsAuthorProjectAndPath() {
        let c = AgentLauncher.command(kind: .claude, executable: "/bin/claude", userText: "Cut silences", cliPath: "/b/laochen",
                                      projectPath: "/p/Demo.laochen", shellPath: "/usr/bin:/bin")
        XCTAssertEqual(c.environment["LAOCHEN_AUTHOR"], "agent")
        XCTAssertEqual(c.environment["LAOCHEN_PROJECT"], "/p/Demo.laochen")
        XCTAssertTrue(c.environment["PATH"]!.hasPrefix("/b:"))
        XCTAssertTrue(c.arguments.contains("stream-json"))
        XCTAssertTrue(c.arguments.last!.contains("/b/laochen"))
        XCTAssertTrue(c.arguments.last!.contains("Cut silences"))
        XCTAssertTrue(c.arguments.last!.contains("checkpoint"))
        XCTAssertTrue(c.arguments.last!.contains("render --frame"))
        let x = AgentLauncher.command(kind: .codex, executable: "/bin/codex", userText: "hi", cliPath: "/b/laochen", projectPath: "/p/Demo.laochen", shellPath: "")
        XCTAssertEqual(Array(x.arguments.prefix(2)), ["exec", "--json"])
        XCTAssertEqual(x.workingDirectory, "/p")
    }

    func testProcessExitCodesAndCancellation() throws {
        let ok = expectation(description: "ok"), fail = expectation(description: "fail"), cancelled = expectation(description: "cancelled")
        let lines = LockedBox<[String]>([]), errs = LockedBox<[String]>([])
        func command(_ script: String) -> AgentCommand {
            AgentCommand(executable: "/bin/sh", arguments: ["-c", script], environment: ProcessInfo.processInfo.environment, workingDirectory: "/tmp")
        }
        AgentProcess(command: command("echo one; echo two")).start(onStdout: { l in lines.mutate { $0.append(l) } }, onStderr: { _ in },
                                                                  onExit: { e in XCTAssertEqual(e.status, 0); ok.fulfill() })
        AgentProcess(command: command("echo bad >&2; exit 3")).start(onStdout: { _ in }, onStderr: { l in errs.mutate { $0.append(l) } },
                                                                    onExit: { e in XCTAssertEqual(e.status, 3); XCTAssertFalse(e.wasCancelled); fail.fulfill() })
        let p = AgentProcess(command: command("sleep 30"))
        p.start(onStdout: { _ in }, onStderr: { _ in }, onExit: { e in XCTAssertTrue(e.wasCancelled); cancelled.fulfill() })
        Thread.sleep(forTimeInterval: 0.3)
        p.cancel()
        wait(for: [ok, fail, cancelled], timeout: 10)
        XCTAssertEqual(lines.value, ["one", "two"])
        XCTAssertEqual(errs.value, ["bad"])
        let missing = expectation(description: "missing")
        AgentProcess(command: AgentCommand(executable: "/nonexistent/agent", arguments: [], environment: [:], workingDirectory: "/tmp"))
            .start(onStdout: { _ in }, onStderr: { _ in }, onExit: { e in XCTAssertNotNil(e.launchFailure); missing.fulfill() })
        wait(for: [missing], timeout: 5)
    }
}

final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    func mutate(_ f: (inout T) -> Void) { lock.lock(); f(&v); lock.unlock() }
    var value: T { lock.lock(); defer { lock.unlock() }; return v }
}

@MainActor
final class PanelLogicTests: XCTestCase {
    func testHistoryMergeOrdersByTimeAndMarksRedo() {
        let t = { (s: Double) in Date(timeIntervalSince1970: s) }
        let undo = [HistoryEntry(label: "zoom.update", date: t(30), author: .agent), HistoryEntry(label: "edit.delete-range", date: t(10), author: .user)]
        let redo = [HistoryEntry(label: "style.set", date: t(40), author: .cli)]
        let json = #"{"name":"mid","createdAt":"1970-01-01T00:00:20Z","timelineDuration":5,"clips":1,"zoomSegments":0}"#
        let cps = [try! ProjectCoding.decoder().decode(CheckpointInfo.self, from: Data(json.utf8))]
        let items = HistoryItems.merge(undo: undo, redo: redo, checkpoints: cps)
        XCTAssertEqual(items.map(\.title), ["Style", "Zoom", "mid", "Cut"])
        XCTAssertEqual(items.map(\.isRedo), [true, false, false, false])
        XCTAssertEqual(items[1].kind, .edit(.agent))
        XCTAssertEqual(items[2].kind, .checkpoint(name: "mid"))
    }

    func testDisplayTitles() {
        XCTAssertEqual(HistoryItems.displayTitle("batch of 3 ops"), "Batch")
        XCTAssertEqual(HistoryItems.displayTitle("tilt.add"), "Tilt")
        XCTAssertEqual(HistoryItems.displayTitle("restore checkpoint \"x\""), "Restore")
        XCTAssertEqual(HistoryItems.displayTitle("rough cut"), "Rough cut")
    }

    func testExportEstimateAndNaming() {
        let hd = CanvasSize(width: 1920, height: 1080)
        let a = ExportModel.estimateBytes(canvas: hd, fps: 60, codec: .h264, duration: 10)
        let b = ExportModel.estimateBytes(canvas: hd, fps: 60, codec: .hevc, duration: 10)
        XCTAssertGreaterThan(a, b)
        XCTAssertEqual(ExportModel.estimateBytes(canvas: hd, fps: 30, codec: .h264, duration: 10) * 2, a, accuracy: 1)
        XCTAssertEqual(ExportModel.sizeText(bytes: 174_000_000).unit, "MB")
        XCTAssertEqual(ExportModel.sizeText(bytes: 1_500_000_000).number, "1.50")
        let dir = URL(fileURLWithPath: "/x")
        let taken: Set<String> = []
        let taken2: Set<String> = ["/x/Demo 4x3.mp4"]
        XCTAssertEqual(ExportModel.uniqueURLs(directory: dir, name: "Demo", aspects: [.standard]) { taken.contains($0.path) }.map(\.lastPathComponent),
                       ["Demo 4x3.mp4"])
        // One taken name moves the whole pair, so the files keep the same number.
        XCTAssertEqual(ExportModel.uniqueURLs(directory: dir, name: "Demo", aspects: [.standard, .portrait]) { taken2.contains($0.path) }.map(\.lastPathComponent),
                       ["Demo 4x3 2.mp4", "Demo 3x4 2.mp4"])
        XCTAssertEqual(ExportModel.uniqueURLs(directory: dir, name: "Demo", aspects: [.standard, .portrait]) { _ in false }.map(\.lastPathComponent),
                       ["Demo 4x3.mp4", "Demo 3x4.mp4"])
    }

    func testAreaGeometry() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let r = AreaGeometry.rect(from: CGPoint(x: 300, y: 200), to: CGPoint(x: 100, y: 50))
        XCTAssertEqual(r, CGRect(x: 100, y: 50, width: 200, height: 150))
        XCTAssertEqual(AreaGeometry.clamp(CGRect(x: 950, y: 590, width: 200, height: 100), in: bounds), CGRect(x: 800, y: 500, width: 200, height: 100))
        let resized = AreaGeometry.resize(r, handle: .bottomRight, to: CGPoint(x: 2000, y: 2000), in: bounds)
        XCTAssertEqual(resized.maxX, 1000); XCTAssertEqual(resized.minX, 100)
        let tiny = AreaGeometry.resize(r, handle: .topLeft, to: CGPoint(x: 299, y: 199), in: bounds)
        XCTAssertGreaterThanOrEqual(tiny.width, AreaGeometry.minSize)
        XCTAssertEqual(AreaGeometry.handle(at: CGPoint(x: 101, y: 52), in: r), .topLeft)
        XCTAssertNil(AreaGeometry.handle(at: CGPoint(x: 200, y: 100), in: r))
        XCTAssertEqual(AreaGeometry.captureArea(CGRect(x: 10.4, y: 20.6, width: 300.2, height: 200.7)), [10, 21, 300, 201])
    }

    func testRecordProblemMapsToSettingsPane() {
        let screen = RecordModel.problem(from: LaochenError(.permissionDenied, "Screen recording permission is not granted."))
        XCTAssertEqual(screen.kind, .screen)
        XCTAssertTrue(screen.settingsURL!.absoluteString.contains("Privacy_ScreenCapture"))
        let mic = RecordModel.problem(from: LaochenError(.permissionDenied, "Microphone permission is not granted to Laochen Studio."))
        XCTAssertTrue(mic.settingsURL!.absoluteString.contains("Privacy_Microphone"))
        XCTAssertNil(RecordModel.problem(from: LaochenError(.captureFailed, "x")).settingsURL)
    }
}
