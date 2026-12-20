import AppKit
import LaochenCapture
import LaochenCore
import LaochenRender
import SwiftUI

/// `LaochenStudio --snapshot <view> --project <path> --out x.png`: renders the app's views offscreen so the
/// design can be checked without opening a window or capturing the screen. It works on a COPY of the project.
///
/// Camera: `--select camera-window|camera|<segment id>` selects the small window or a camera segment, `--tab camera`
/// opens its tab, `--time` puts the playhead (and the stage) at a moment, `--stage-aspect 3:4` the stage aspect.
/// Views: library (`--folder <dir>`, optional `--select <name>`, `--query`), editor, agent, history, export, record-idle, record-countdown, record-recording, record-camera (HUD with the camera
/// toggle on and a stand-in picture), camera-preview (the floating preview alone).
/// The live Metal preview does not render offscreen, so the stage shows a still from the same renderer
/// (`ProjectRenderer.renderBGRA`) instead.
public enum StudioEntry {
    @MainActor
    public static func run() {
        let args = Array(CommandLine.arguments.dropFirst())
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            SnapshotTool.run(args: args)
        } else {
            LaochenStudioApp.main()
        }
    }
}

@MainActor
enum SnapshotTool {
    static func option(_ name: String, _ args: [String]) -> String? {
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static func run(args: [String]) {
        Motion.snapshotMode = true
        RecordingDefaults.remembering = false
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let view = option("--snapshot", args) ?? "editor"
        let out = option("--out", args) ?? "snapshot.png"
        Task { @MainActor in
            do {
                try await render(view: view, args: args, out: URL(fileURLWithPath: out))
                print("wrote \(out)")
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("snapshot failed: \(error)\n".utf8))
                exit(1)
            }
        }
        app.run()
    }

    private static func copyProject(_ path: String) throws -> String {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("laochen-snap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let dest = tmp.appendingPathComponent((path as NSString).lastPathComponent)
        try FileManager.default.copyItem(atPath: path, toPath: dest.path)
        return dest.path
    }

    static func render(view: String, args: [String], out: URL) async throws {
        let size = (option("--size", args) ?? "1440x900").split(separator: "x").compactMap { Double($0) }
        let w = size.count == 2 ? size[0] : 1440, h = size.count == 2 ? size[1] : 900
        let host = AppModel()
        var root: AnyView

        if view == "library" {
            // `--folder <dir>`: the library of that folder (the person's own projects folder is never read).
            guard let folder = option("--folder", args) else { throw LaochenError(.missingArgument, "--folder is required.") }
            let lib = LibraryModel(host: host, folder: URL(fileURLWithPath: folder, isDirectory: true))
            await lib.loadNow()
            if let sel = option("--select", args) { lib.selection = lib.entries.first { $0.name == sel }?.path }
            if let q = option("--query", args) { lib.query = q }
            root = AnyView(LibraryView(model: lib, onRecord: {}, onOpenPanel: {}))
        } else if view == "camera-preview" {
            root = AnyView(ZStack { Wallpaper(); CameraPreviewBubble(content: .placeholder) })
        } else if view.hasPrefix("record") {
            let rm = RecordModel(host: host)
            switch view {
            case "record-countdown": rm.setSnapshotPhase(.countdown(2))
            case "record-recording": rm.setSnapshotPhase(.recording, elapsed: 83)
            case "record-window": rm.source = .window
            case "record-problem": rm.setSnapshotProblem(.init(kind: .screen, message: "未授予屏幕录制权限。"))
            case "record-camera", "record-camera-off": break
            default: break
            }
            if view == "record-camera" {
                // No camera runs in a snapshot: show the toggle on, with two demo cameras.
                rm.setSnapshotCamera(true, cameras: [
                    CameraTarget(id: "a", name: "FaceTime HD Camera", isDefault: true, format: "1760x1328 @ 30"),
                    CameraTarget(id: "b", name: "Logitech BRIO", isDefault: false, format: "1920x1080 @ 30"),
                ])
            }
            if view == "record-idle" || view == "record-camera" || view == "record-camera-off" {
                // Two demo displays: the snapshot tool runs outside the app bundle, without the capture grant.
                rm.displays = try JSONDecoder().decode([DisplayTarget].self, from: Data(#"""
                [{"id":1,"name":"Built-in Retina Display","frame":[0,0,1512,982],"pixelSize":[3024,1964],"scale":2,"isMain":true},
                 {"id":5,"name":"External Display","frame":[-273,-1080,1920,1080],"pixelSize":[3840,2160],"scale":2,"isMain":false}]
                """#.utf8))
                rm.selectedDisplay = 5
            }
            root = AnyView(ZStack { Wallpaper(); RecordHUD(model: rm).padding(.bottom, 40) })
        } else {
            guard let path = option("--project", args) else { throw LaochenError(.missingArgument, "--project is required.") }
            let session = try host.open(path: try copyProject(path))
            let editor = EditorModel(session: session, host: host)
            let time = Double(option("--time", args) ?? "") ?? min(5.2, session.project.timelineDuration / 2)
            editor.playback.seek(to: time)
            if let tab = option("--tab", args)?.lowercased(),
               let t = SidebarTab.allCases.first(where: { String(describing: $0).lowercased() == tab || $0.title.lowercased() == tab }) {
                editor.tab = t
            }
            if view == "agent" { editor.tab = .agent; editor.agent.loadDemo() }
            if view == "history" || view == "export" { try seedHistory(session) }
            if let a = option("--stage-aspect", args) {
                _ = try session.apply(label: "Aspect", ops: [.outputSet(OutputSetOp(aspect: a))], dryRun: false, author: .user)
            }
            let tab = option("--tab", args) ?? "zoom"
            if (view == "editor" && tab == "zoom") || view == "agent" || view == "history" {
                let map = session.project.timeMap
                let here = session.project.zoomSegments.first { z in
                    map.spans(forSource: z.start, z.end).contains { time >= $0.timelineStart && time <= $0.timelineEnd }
                }
                editor.selectedZoomId = (here ?? session.project.zoomSegments.first)?.id
            }
            if view == "editor" && tab == "tilt" {
                let map = session.project.timeMap
                let here = session.project.tiltSegments.first { s in
                    map.spans(forSource: s.start, s.end).contains { time >= $0.timelineStart && time <= $0.timelineEnd }
                }
                if let seg = here ?? session.project.tiltSegments.first {
                    editor.selectTilt(seg.id)
                }
            }
            if let sel = option("--select", args) {
                // `camera-window`, `camera` (the first segment) or a camera segment id such as `cam2`.
                if sel == "camera-window" { editor.selectCameraWindow() }
                else if sel == "camera" { editor.selectCamera(session.project.camera.segments.first?.id) }
                else { editor.selectCamera(sel) }
            }
            let stillTime = editor.playback.time   // selecting a camera segment may move the playhead into it
            // The stage: a still from the one renderer.
            let aspect = (try? AspectRatio.parse(session.project.export.aspect).ratio(sourceSize: session.project.sources.screen.size)) ?? 16.0 / 9.0
            let still = StillRenderer()
            editor.stillImage = try await still.image(project: editor.stageProject, packageURL: session.package.url, cursorTrack: editor.cursorTrack,
                                                      time: stillTime, canvas: CanvasSize(width: 1280, height: Int((1280 / aspect).rounded() / 2) * 2))
            if view == "history" {
                editor.refreshCheckpoints()
                editor.overlay = .history
            }
            if view == "export" {
                editor.openExport()
                if let ex = editor.exportModel {
                    let phase = option("--phase", args) ?? "idle"
                    if let list = option("--aspects", args) ?? option("--aspect", args) {
                        ex.select(list.split(separator: ",").compactMap { AspectRatio(rawValue: String($0)) })
                    }
                    try await Task.sleep(for: .seconds(1.2))
                    if phase == "busy" { ex.setSnapshotPhase(.running, progress: 0.62) }
                    if phase == "done" { ex.setSnapshotPhase(.done, progress: 1) }
                }
            }
            // `--timeline-dot 7`, `--timeline-draft 6,8.5`, `--timeline-guide 8.5`, `--timeline-hover z2`.
            let dot = option("--timeline-dot", args).flatMap(Double.init)
            let draft = option("--timeline-draft", args).map { $0.split(separator: ",").compactMap { Double($0) } }
            let guide = option("--timeline-guide", args).flatMap(Double.init)
            let hover = option("--timeline-hover", args)
            if dot != nil || draft != nil || guide != nil || hover != nil {
                TimelineCanvasView.snapshotPose = .init(dot: dot, draft: draft.flatMap { $0.count == 2 ? $0[0]...$0[1] : nil },
                                                        guide: guide, hover: hover)
            }
            root = AnyView(EditorView(model: editor))
        }

        let hosting = NSHostingView(rootView: root.frame(width: w, height: h).preferredColorScheme(.light))
        hosting.frame = NSRect(x: 0, y: 0, width: w, height: h)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = hosting
        window.isReleasedWhenClosed = false
        hosting.layoutSubtreeIfNeeded()
        // Let SwiftUI settle: springs, onAppear animations, the waveform and checkpoint loads.
        try await Task.sleep(for: .seconds(1.8))
        hosting.layoutSubtreeIfNeeded()
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            throw LaochenError(.renderFailed, "Cannot allocate the snapshot bitmap.")
        }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw LaochenError(.renderFailed, "Cannot encode the PNG.") }
        try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: out)
    }

    /// A believable history: edits by a person, an agent and the CLI, plus two checkpoints.
    private static func seedHistory(_ session: ProjectSession) throws {
        func ops(_ json: String) throws -> [EditOp] { try EditOp.decodeList(from: Data("{\"ops\": \(json)}".utf8)) }
        _ = try session.createCheckpoint(name: "before rough cut", note: nil)
        _ = try session.apply(label: "edit.delete-range", ops: ops(#"[{"op":"edit.delete-range","start":8.4,"end":9.0,"source":true}]"#), dryRun: false, author: .agent)
        _ = try session.apply(label: "tilt.add", ops: ops(#"[{"op":"tilt.add","start":2.0,"end":4.0,"rotateX":6,"rotateY":-8,"scale":0.92,"source":true}]"#), dryRun: false, author: .user)
        _ = try session.createCheckpoint(name: "after zoom pass", note: nil)
        _ = try session.apply(label: "zoom.update", ops: ops(#"[{"op":"zoom.update","id":"z1","scale":2.4}]"#), dryRun: false, author: .agent)
        _ = try session.apply(label: "cursor.set", ops: ops(#"[{"op":"cursor.set","size":1.5}]"#), dryRun: false, author: .cli)
        _ = try session.apply(label: "style.set", ops: ops(#"[{"op":"style.set","padding":0.1}]"#), dryRun: false, author: .user)
    }
}
