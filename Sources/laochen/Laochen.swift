import ArgumentParser
import Foundation
import LaochenIPC

@main
struct Laochen: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "laochen",
        abstract: "Record and edit screen demos. Everything the app can do, you can do here.",
        discussion: """
            laochen is a thin client. Every command goes to the LaochenStudio host process over a local \
            Unix socket; if the host is not running it is started in the background. The host validates \
            and applies each change, saves project.json and records one shared undo history.

            Conventions:
              --json         every command prints {"ok": true, "result": ...} or
                             {"ok": false, "error": {"code", "message", "hint"}} and exits non-zero on error.
              --project P    act on the package P (Name.laochen) instead of the currently open project.
              times          seconds (12.5) or mm:ss.ms (1:02.5). Edit commands use TIMELINE time by default;
                             add --source for SOURCE time (the original recording).
              ids            clips (c1), zooms (z1), tilt segments (t1), masks (m1) and camera segments (cam1) have stable ids.
              writes         every write command is one undo step. `laochen apply` groups many into one.
              environment    LAOCHEN_PROJECT sets the default --project. LAOCHEN_AUTHOR (user, agent, cli) tags your
                             edits in the shared history; the app's assistant sets it to agent for the agents it runs.

            Typical agent flow:
              laochen project list --json                              # browse the library, groups and uncategorized projects
              laochen project group set "Tutorials" --project P --json # organize by logical group (clear / rename supported)
              laochen record start --display 1 --system-audio --json   # then record stop: project + auto-zoom
            laochen project new Demo --from-video clip.mov --json    # or import an existing video
              laochen checkpoint create "before rough cut" --json
              laochen project tracks --json            # read screen.mov, mic.wav, cursor.jsonl yourself
              laochen timemap to-timeline 12.0 19.5 --json
              laochen apply edits.json --dry-run --json
              laochen apply edits.json --json          # one atomic, undoable step
              laochen render --frame 12.5 --out /tmp/f.png --json     # look at the PNG to check the edit
              laochen export --out demo.mp4 --aspect 16:9 --json       # aspect: source, 16:9, 4:3, 1:1, 3:4 or 9:16; progress on stderr
              laochen export --out demo.mp4 --aspect 4:3,3:4           # demo-4x3.mp4 and demo-3x4.mp4, same length and audio
              laochen undo   |   laochen checkpoint restore "before rough cut"

            Batch file for `apply`: {"label": "rough cut", "ops": [ {"op": "edit.delete-range", \
            "start": 12.0, "end": 19.5, "source": true}, {"op": "edit.speed", "start": 40, "end": 50, \
            "factor": 2}, {"op": "zoom.remove", "id": "z3"} ]}. Op names: edit.split, edit.delete-range, \
            edit.trim, edit.speed, zoom.add, zoom.update, zoom.remove, tilt.add, tilt.update, tilt.remove, \
            mask.add, mask.update, mask.remove, \
            camera.add, camera.update, camera.remove, camera.set, cursor.set, style.set, audio.set, output.set, \
            track.replace, track.revert, track.clear. Field names match the command flags (camelCase: rotateX, clickEffect).
            zoom.add and zoom.update also take "origin": "auto" (replaceable by zoom regenerate) or "manual" (default).
            """,
        version: cliVersion,
        subcommands: [
            ProjectCommand.self, TimemapCommand.self, EditCommand.self, ZoomCommand.self, TiltCommand.self, MaskCommand.self,
            CameraCommand.self, TrackCommand.self, CursorCommand.self, StyleCommand.self, AudioCommand.self, OutputCommand.self, Undo.self, Redo.self, History.self,
            CheckpointCommand.self, Apply.self, RecordCommand.self, ActCommand.self, Render.self, Export.self, AppCommand.self,
        ]
    )

    private static let cliVersion: String = {
        if let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
            let trimmed = short.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        if let exeURL = Bundle.main.executableURL {
            let siblingInfo = exeURL.deletingLastPathComponent()
                .appendingPathComponent("LaochenStudio.app/Contents/Info.plist")
            if let dict = NSDictionary(contentsOf: siblingInfo) as? [String: Any],
               let short = dict["CFBundleShortVersionString"] as? String {
                let trimmed = short.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return "dev"
    }()

    /// `--mic` and `--camera` take an optional device id, which swift-argument-parser cannot express. A bare one
    /// (last, or followed by another option) becomes `--mic default` / `--camera default`.
    /// For `act` subcommands, negative numbers (e.g. `scroll -240` or multi-display `move -400 200`) are placed after `--`.
    static func main() {
        var args = Array(CommandLine.arguments.dropFirst())
        if args.contains("record"), args.contains("start") {
            var out: [String] = []
            for (i, a) in args.enumerated() {
                out.append(a)
                if a == "--mic" || a == "--camera" {
                    let next = i + 1 < args.count ? args[i + 1] : nil
                    if next == nil || next!.hasPrefix("-") { out.append("default") }
                }
            }
            args = out
        } else if !args.contains("--"), !args.contains("-h"), !args.contains("--help"),
                  let actIdx = args.firstIndex(of: "act"), actIdx + 1 < args.count {
            args = normalizeActNegativeArgs(args, actIndex: actIdx)
        }
        Self.main(args)
    }

    private static func normalizeActNegativeArgs(_ args: [String], actIndex: Int) -> [String] {
        let valueOptions: Set<String> = ["--project", "--duration", "--arc", "--dx", "--at", "--wpm", "--modifiers", "--window", "--coordinate-space"]
        let boolFlags: Set<String> = ["--json", "--right", "--double", "--version"]
        let head = Array(args[...(actIndex + 1)]) // up through "act" and its subcommand
        var options: [String] = []
        var positionals: [String] = []
        var i = actIndex + 2
        while i < args.count {
            let a = args[i]
            if boolFlags.contains(a) {
                options.append(a)
                i += 1
            } else if valueOptions.contains(a) {
                if i + 1 < args.count {
                    let val = args[i + 1]
                    if val.hasPrefix("-") && Double(val) != nil {
                        options.append("\(a)=\(val)")
                    } else {
                        options.append(a)
                        options.append(val)
                    }
                    i += 2
                } else {
                    options.append(a)
                    i += 1
                }
            } else if valueOptions.contains(where: { a.hasPrefix($0 + "=") }) {
                options.append(a)
                i += 1
            } else {
                positionals.append(a)
                i += 1
            }
        }
        let hasNegativePositional = positionals.contains { $0.hasPrefix("-") && Double($0) != nil }
        return hasNegativePositional ? (head + options + ["--"] + positionals) : (head + options + positionals)
    }
}
