import XCTest
import AppKit
import LaochenCapture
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

    func testPromptBuilderWithRequestAndEmptyRequest() {
        let project = "/Users/dev/Movies/Demo.laochen"
        let cli = "/Applications/LaochenStudio.app/Contents/MacOS/laochen"

        let withRequest = AgentPromptBuilder.buildPrompt(projectPath: project, cliPath: cli, request: "  剪掉多余静音  \n")
        XCTAssertTrue(withRequest.contains("laochen-studio"))
        XCTAssertTrue(withRequest.contains("- 项目路径：\(project)"))
        XCTAssertTrue(withRequest.contains("- CLI 路径：\(cli)"))
        XCTAssertTrue(withRequest.hasSuffix("我的需求：\n剪掉多余静音"))

        let empty = AgentPromptBuilder.buildPrompt(projectPath: project, cliPath: cli, request: "   \n  ")
        XCTAssertTrue(empty.contains("laochen-studio"))
        XCTAssertTrue(empty.contains(project))
        XCTAssertTrue(empty.contains(cli))
        XCTAssertTrue(empty.hasSuffix("我的需求：\n"))

        XCTAssertEqual(AgentPromptBuilder.Preset.all.count, 4)
        XCTAssertTrue(AgentPromptBuilder.Preset.all.allSatisfy { !$0.title.isEmpty && !$0.prompt.isEmpty })
    }

    func testSkillInstallerStatusInstallUpdateAndClaudeSymlink() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("laochen-skill-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }

        let homeNoClaude = tmp.appendingPathComponent("home-plain", isDirectory: true)
        let bundled = tmp.appendingPathComponent("bundled/SKILL.md")
        try fm.createDirectory(at: bundled.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("# laochen-studio v1\n".utf8).write(to: bundled)

        // Not installed yet.
        XCTAssertEqual(SkillInstaller.status(home: homeNoClaude.path, bundledURL: bundled), .notInstalled)

        // Install without ~/.claude.
        let installedPlain = try SkillInstaller.install(home: homeNoClaude.path, bundledURL: bundled)
        let destPlain = SkillInstaller.destinationURL(home: homeNoClaude.path)
        XCTAssertEqual(installedPlain, [destPlain])
        XCTAssertEqual(SkillInstaller.status(home: homeNoClaude.path, bundledURL: bundled), .installed)
        XCTAssertFalse(fm.fileExists(atPath: homeNoClaude.appendingPathComponent(".claude").path))

        // Outdated detection when bundled content changes.
        try Data("# laochen-studio v2\n".utf8).write(to: bundled)
        XCTAssertEqual(SkillInstaller.status(home: homeNoClaude.path, bundledURL: bundled), .outdated)

        // Re-install brings status back to installed.
        _ = try SkillInstaller.install(home: homeNoClaude.path, bundledURL: bundled)
        XCTAssertEqual(SkillInstaller.status(home: homeNoClaude.path, bundledURL: bundled), .installed)
        XCTAssertEqual(try String(contentsOf: destPlain, encoding: .utf8), "# laochen-studio v2\n")

        // Install with ~/.claude existing creates symlink ~/.claude/skills/laochen-studio -> ~/.agents/skills/laochen-studio.
        let homeWithClaude = tmp.appendingPathComponent("home-claude", isDirectory: true)
        try fm.createDirectory(at: homeWithClaude.appendingPathComponent(".claude", isDirectory: true), withIntermediateDirectories: true)
        let installedClaude = try SkillInstaller.install(home: homeWithClaude.path, bundledURL: bundled)
        let destClaude = SkillInstaller.destinationURL(home: homeWithClaude.path)
        let claudeLink = SkillInstaller.claudeSkillDirectoryURL(home: homeWithClaude.path)
        XCTAssertEqual(installedClaude, [destClaude, claudeLink])
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: claudeLink.path), destClaude.deletingLastPathComponent().path)
        XCTAssertEqual(try String(contentsOf: claudeLink.appendingPathComponent("SKILL.md"), encoding: .utf8), "# laochen-studio v2\n")

        // Missing bundled file surfaces a LaochenError(.ioError).
        XCTAssertThrowsError(try SkillInstaller.install(home: homeNoClaude.path, bundledURL: nil)) { error in
            XCTAssertEqual((error as? LaochenError)?.code, .ioError)
        }
    }

    func testSkillInstallerBundledURLResolution() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("laochen-skill-res-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }

        let bundleRes = tmp.appendingPathComponent("App.app/Contents/Resources", isDirectory: true)
        let fallbackRoot = tmp.appendingPathComponent("repo", isDirectory: true)
        let fallbackFile = fallbackRoot.appendingPathComponent("Resources/Skill/SKILL.md")
        try fm.createDirectory(at: fallbackFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fallback".utf8).write(to: fallbackFile)

        // Falls back to Resources/Skill/SKILL.md when bundle resource does not contain it.
        XCTAssertEqual(SkillInstaller.bundledSkillURL(bundleResourceURL: bundleRes, fallbackRoots: [fallbackRoot]), fallbackFile)

        // Prefers Skill/SKILL.md inside bundle resource URL.
        let bundleFile = bundleRes.appendingPathComponent("Skill/SKILL.md")
        try fm.createDirectory(at: bundleFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("bundle".utf8).write(to: bundleFile)
        XCTAssertEqual(SkillInstaller.bundledSkillURL(bundleResourceURL: bundleRes, fallbackRoots: [fallbackRoot]), bundleFile)

        // Returns nil when absent in both places.
        XCTAssertNil(SkillInstaller.bundledSkillURL(bundleResourceURL: tmp.appendingPathComponent("empty"), fallbackRoots: [tmp.appendingPathComponent("nope")]))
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
        XCTAssertEqual(AreaGeometry.point(of: .topRight, in: r), CGPoint(x: 300, y: 50))
        XCTAssertEqual(AreaGeometry.point(of: .bottomLeft, in: r), CGPoint(x: 100, y: 200))
        XCTAssertEqual(AreaGeometry.captureArea(CGRect(x: 10.4, y: 20.6, width: 300.2, height: 200.7)), [10, 21, 300, 201])

        // Size pill sits above when room exists, below near top edge, and stays clamped horizontally.
        let pill = CGSize(width: 90, height: 30)
        let above = AreaGeometry.sizePillFrame(for: CGRect(x: 200, y: 120, width: 200, height: 100), in: bounds, pillSize: pill)
        XCTAssertEqual(above.maxY, 110)
        XCTAssertEqual(above.midX, 300)
        let below = AreaGeometry.sizePillFrame(for: CGRect(x: 2, y: 10, width: 60, height: 80), in: bounds, pillSize: pill)
        XCTAssertEqual(below.minY, 100)
        XCTAssertEqual(below.minX, 8)
    }

    func testWindowPickerGeometryCoordinatesAndHitTest() {
        let mainHeight: CGFloat = 982
        let mainAppKit = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let mainCG = WindowPickerGeometry.cgFrame(for: mainAppKit, mainDisplayHeight: mainHeight)
        XCTAssertEqual(mainCG, CGRect(x: 0, y: 0, width: 1512, height: 982))

        // Secondary display stacked above main display.
        let topAppKit = CGRect(x: -273, y: 982, width: 1920, height: 1080)
        let topCG = WindowPickerGeometry.cgFrame(for: topAppKit, mainDisplayHeight: mainHeight)
        XCTAssertEqual(topCG, CGRect(x: -273, y: -1080, width: 1920, height: 1080))

        let mouseOnTop = WindowPickerGeometry.cgPoint(fromAppKit: CGPoint(x: 100, y: 1500), mainDisplayHeight: mainHeight)
        XCTAssertEqual(mouseOnTop, CGPoint(x: 100, y: -518))

        let winRect = CGRect(x: -200, y: -900, width: 800, height: 600)
        let local = WindowPickerGeometry.localRect(forGlobalCGRect: winRect, onScreenCGFrame: topCG)
        XCTAssertEqual(local, CGRect(x: 73, y: 180, width: 800, height: 600))
        let back = WindowPickerGeometry.globalCGPoint(fromLocalFlippedPoint: CGPoint(x: 73, y: 180), onScreenCGFrame: topCG)
        XCTAssertEqual(back, CGPoint(x: -200, y: -900))

        // Front-to-back hit testing: off-screen and zero-size skipped, frontmost overlapping window wins.
        let offscreen = WindowTarget(id: 1, title: "Hidden", app: "App", bundleId: nil, pid: nil,
                                     frame: [100, 100, 500, 500], onScreen: false, display: 1)
        let front = WindowTarget(id: 2, title: "Front", app: "Xcode", bundleId: nil, pid: nil,
                                 frame: [150, 150, 300, 300], onScreen: true, display: 1)
        let backWin = WindowTarget(id: 3, title: "Back", app: "Safari", bundleId: nil, pid: nil,
                                   frame: [100, 100, 600, 600], onScreen: true, display: 1)
        let zero = WindowTarget(id: 4, title: "Zero", app: "Bad", bundleId: nil, pid: nil,
                                frame: [0, 0, 0, 100], onScreen: true, display: 1)
        let ordered = [offscreen, zero, front, backWin]

        XCTAssertEqual(WindowPickerGeometry.hitTest(globalPoint: CGPoint(x: 200, y: 200), windows: ordered)?.id, 2)
        XCTAssertEqual(WindowPickerGeometry.hitTest(globalPoint: CGPoint(x: 120, y: 120), windows: ordered)?.id, 3)
        XCTAssertNil(WindowPickerGeometry.hitTest(globalPoint: CGPoint(x: 50, y: 50), windows: ordered))

        // Badge frame stays clamped inside bounds even for edge-clipped windows.
        let screenBounds = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let badge = WindowPickerGeometry.badgeFrame(in: CGRect(x: 0, y: 0, width: 80, height: 40),
                                                    bounds: screenBounds,
                                                    preferredSize: CGSize(width: 260, height: 78))
        XCTAssertEqual(badge.minX, 12)
        XCTAssertEqual(badge.minY, 12)
        XCTAssertEqual(badge.width, 260)
        XCTAssertEqual(badge.height, 78)
    }

    @MainActor
    func testWindowPickerRefreshAndSelectionKeepRecordingTargetInSync() {
        let host = AppModel(recentsURL: FileManager.default.temporaryDirectory.appendingPathComponent("recents-\(UUID().uuidString).json"))
        let suiteName = "window-picker-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let model = RecordModel(host: host, defaults: defaults)
        let a = WindowTarget(id: 1, title: "A", app: "A", frame: [0, 0, 500, 500], onScreen: true)
        let b = WindowTarget(id: 2, title: "B", app: "B", frame: [0, 0, 500, 500], onScreen: true)
        let c = WindowTarget(id: 3, title: "C", app: "C", frame: [0, 0, 500, 500], onScreen: true)
        model.source = .window
        model.updateWindows([a, b, c])
        XCTAssertEqual(model.selectedWindow, 1)
        XCTAssertEqual(WindowPickerGeometry.hitTest(globalPoint: CGPoint(x: 50, y: 50), windows: model.windows)?.id, 1)
        model.selectedWindow = 2
        model.updateWindows([b, a, c])
        XCTAssertEqual(WindowPickerGeometry.hitTest(globalPoint: CGPoint(x: 50, y: 50), windows: model.windows)?.id, 2)
        XCTAssertEqual(model.selectedWindow, 2)
        XCTAssertEqual(model.startParams().window, "2")
        model.updateWindows([a, c])
        XCTAssertEqual(model.selectedWindow, 2)
        XCTAssertFalse(model.canRecord)
        model.updateWindows([a, b, c])
        XCTAssertTrue(model.canRecord)
        XCTAssertEqual(model.startParams().window, "2")
        model.selectedWindow = 3
        XCTAssertEqual(model.startParams().window, "3")
        model.selectedWindow = 1
        XCTAssertEqual(model.startParams().window, "1")
    }

    @MainActor
    func testWindowPickerMouseEventsSwitchBetweenWindows() {
        let model = RecordModel(host: AppModel(recentsURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        let targets = (0..<3).map { index in
            WindowTarget(id: UInt32(index + 1), title: "\(index)", app: "Test",
                         frame: [Double(index * 100), 0, 100, 100], onScreen: true)
        }
        model.windows = targets
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 100), styleMask: .borderless, backing: .buffered, defer: false)
        let view = WindowPickerNSView(frame: window.contentLayoutRect, screenCGFrame: CGRect(x: 0, y: 0, width: 300, height: 100), model: model,
                                      onHover: { model.hoveredWindow = $0 }, onSelect: { model.selectedWindow = $0 }, onCancel: {})
        window.contentView = view
        for index in [0, 1, 2, 0] {
            let location = CGPoint(x: index * 100 + 50, y: 50)
            let move = NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
            let click = NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            view.mouseMoved(with: move)
            XCTAssertEqual(model.hoveredWindow, targets[index].id)
            view.mouseDown(with: click)
            XCTAssertEqual(model.selectedWindow, targets[index].id)
        }
    }

    @MainActor
    func testRecordModelFilteringPhaseCallbackAndPanelHeight() {
        let onTitled = WindowTarget(id: 1, title: "Doc", app: nil, bundleId: nil, pid: nil,
                                    frame: [0, 0, 400, 300], onScreen: true, display: 1)
        let onApp = WindowTarget(id: 2, title: "", app: "Finder", bundleId: nil, pid: nil,
                                 frame: [0, 0, 400, 300], onScreen: true, display: 1)
        let onEmpty = WindowTarget(id: 3, title: "", app: nil, bundleId: nil, pid: nil,
                                   frame: [0, 0, 400, 300], onScreen: true, display: 1)
        let offWithApp = WindowTarget(id: 4, title: "Bg", app: "Safari", bundleId: nil, pid: nil,
                                      frame: [0, 0, 400, 300], onScreen: false, display: 1)

        let filtered = RecordModel.filterOnScreenWindows([onTitled, onApp, onEmpty, offWithApp])
        XCTAssertEqual(filtered.map(\.id), [1, 2])

        let suiteName = "laochen-panel-\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        defer { suite.removePersistentDomain(forName: suiteName) }

        let host = AppModel(recentsURL: FileManager.default.temporaryDirectory.appendingPathComponent("recents-\(UUID().uuidString).json"))
        let rm = RecordModel(host: host, defaults: suite)
        var phases: [RecordModel.Phase] = []
        rm.onPhaseChanged = { phases.append($0) }

        let idleDisplayH = rm.hudPanelHeight()
        rm.source = .window
        let idleWindowH = rm.hudPanelHeight()
        XCTAssertGreaterThan(idleWindowH, idleDisplayH)

        rm.setSnapshotPhase(.countdown(3))
        let countdownH = rm.hudPanelHeight()
        XCTAssertLessThan(countdownH, idleWindowH)

        rm.setSnapshotPhase(.idle)
        XCTAssertEqual(phases, [.countdown(3), .idle])
    }

    func testRecordProblemMapsToSettingsPane() {
        let screen = RecordModel.problem(from: LaochenError(.permissionDenied, "Screen recording permission is not granted."))
        XCTAssertEqual(screen.kind, .screen)
        XCTAssertTrue(screen.settingsURL!.absoluteString.contains("Privacy_ScreenCapture"))
        XCTAssertTrue(screen.supportsAppDrop)
        let mic = RecordModel.problem(from: LaochenError(.permissionDenied, "Microphone permission is not granted to Laochen Studio."))
        XCTAssertTrue(mic.settingsURL!.absoluteString.contains("Privacy_Microphone"))
        XCTAssertFalse(mic.supportsAppDrop)
        XCTAssertNil(RecordModel.problem(from: LaochenError(.captureFailed, "x")).settingsURL)

        let input = RecordModel.Problem(kind: .input, message: "input")
        XCTAssertTrue(input.supportsAppDrop)
        let accessibility = RecordModel.problem(from: LaochenError(.permissionDenied, "Accessibility permission is required for `laochen act`."))
        XCTAssertEqual(accessibility.kind, .accessibility)
        XCTAssertTrue(accessibility.settingsURL!.absoluteString.contains("Privacy_Accessibility"))
        XCTAssertTrue(accessibility.supportsAppDrop)
        XCTAssertFalse(RecordModel.Problem(kind: .camera, message: "cam").supportsAppDrop)
        XCTAssertFalse(RecordModel.Problem(kind: .other, message: "err").supportsAppDrop)
    }

    func testRecordModelAppBundleURLAndProblemHUDHeight() {
        let appURL = URL(fileURLWithPath: "/Applications/LaochenStudio.app")
        XCTAssertEqual(RecordModel.appBundleURL(bundleURL: appURL), appURL)
        XCTAssertNil(RecordModel.appBundleURL(bundleURL: URL(fileURLWithPath: "/usr/local/bin/laochen")))
        XCTAssertNil(RecordModel.appBundleURL(bundleURL: URL(fileURLWithPath: "/tmp/BuildFolder")))

        let suiteName = "laochen-problem-height-\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        defer { suite.removePersistentDomain(forName: suiteName) }

        let host = AppModel(recentsURL: FileManager.default.temporaryDirectory.appendingPathComponent("recents-\(UUID().uuidString).json"))
        let rm = RecordModel(host: host, defaults: suite)
        let baseIdleH = rm.hudPanelHeight()

        rm.setSnapshotProblem(.init(kind: .microphone, message: "mic denied"))
        let micH = rm.hudPanelHeight()
        XCTAssertEqual(micH, baseIdleH + 50)

        rm.setSnapshotProblem(.init(kind: .screen, message: "screen denied"))
        let screenH = rm.hudPanelHeight()
        XCTAssertEqual(screenH, baseIdleH + 98)
        XCTAssertGreaterThan(screenH, micH)

        rm.setSnapshotProblem(.init(kind: .input, message: "input denied"))
        XCTAssertEqual(rm.hudPanelHeight(), screenH)

        rm.setSnapshotProblem(.init(kind: .accessibility, message: "accessibility denied"))
        XCTAssertEqual(rm.hudPanelHeight(), screenH)

        rm.dismissProblem()
        XCTAssertEqual(rm.hudPanelHeight(), baseIdleH)
    }

    func testLibraryOrganizePromptBuilder() {
        let prompt = AgentPromptBuilder.buildLibraryOrganizePrompt(
            folderPath: "/Users/dev/Movies/Laochen Studio",
            cliPath: "/usr/local/bin/laochen",
            existingGroups: ["教程", "发布"],
            totalProjects: 6,
            ungroupedCount: 4,
            request: "  清理 5 秒以内废片并归类  "
        )
        XCTAssertTrue(prompt.contains("laochen-studio"))
        XCTAssertTrue(prompt.contains("/Users/dev/Movies/Laochen Studio"))
        XCTAssertTrue(prompt.contains("/usr/local/bin/laochen"))
        XCTAssertTrue(prompt.contains("教程、发布"))
        XCTAssertTrue(prompt.contains("共 6 个项目，其中未归类 4 个"))
        XCTAssertTrue(prompt.contains("project group set"))
        XCTAssertTrue(prompt.contains("project group rename"))
        XCTAssertTrue(prompt.hasSuffix("我的整理需求：\n清理 5 秒以内废片并归类"))
    }
}
