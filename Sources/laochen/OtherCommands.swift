import ArgumentParser
import Foundation
import LaochenIPC

// MARK: - cursor and style

struct CursorCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "cursor",
        abstract: "How the recorded cursor is drawn. Recorded cursor data itself is never changed.",
        subcommands: [Get.self, Setter.self]
    )

    struct Get: HostCommand {
        static let configuration = CommandConfiguration(commandName: "get", abstract: "Show the cursor settings.")
        @OptionGroup var global: GlobalOptions
        func request() throws -> (method: String, params: JSONValue) { ("cursor.get", [:]) }
    }

    struct Setter: HostCommand {
        static let configuration = CommandConfiguration(commandName: "set", abstract: "Change cursor settings.")
        @OptionGroup var global: GlobalOptions
        @Option(name: .long, help: "Smoothing 0 to 1.") var smoothing: Double?
        @Option(name: .long, help: "Size scale, 0.25 to 4.") var size: Double?
        @Option(name: .long, help: "Click effect: none, ripple, pulse.") var clickEffect: String?
        @Flag(name: .long, help: "Hide the cursor.") var hide = false
        @Flag(name: .long, help: "Show the cursor.") var show = false
        @Option(name: .long, help: "Fade the cursor out after 2 s without pointer input (typing, reading): true or false.")
        var hideWhenIdle: Bool?

        func request() throws -> (method: String, params: JSONValue) {
            if hide && show {
                throw CLIFailure(code: "invalid_value", message: "Use either --hide or --show, not both.")
            }
            let visible: JSONValue? = hide ? false : (show ? true : nil)
            return ("apply", ["label": "cursor set",
                              "ops": [op("cursor.set", ["smoothing": smoothing.json, "size": size.json,
                                                        "clickEffect": clickEffect.json, "visible": visible,
                                                        "hideWhenIdle": hideWhenIdle.json])]])
        }
    }
}

struct OutputCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "output",
        abstract: "The project's output format: the aspect the stage shows and export uses, codec and fps.",
        subcommands: [Setter.self]
    )

    struct Setter: HostCommand {
        static let configuration = CommandConfiguration(commandName: "set", abstract: "Change the output format (one undo step).")
        @OptionGroup var global: GlobalOptions
        @Option(name: .long, help: "The aspect the stage shows: source, 16:9, 4:3, 1:1, 3:4 or 9:16.") var aspect: String?
        @Option(name: .long, help: "Aspects one export writes, comma separated: 4:3,3:4.") var exportAspects: String?
        @Option(name: .long, help: "Codec: hevc or h264.") var codec: String?
        @Option(name: .long, help: "Frames per second, 1 to 120.") var fps: Double?

        func request() throws -> (method: String, params: JSONValue) {
            let list: JSONValue? = exportAspects.map { text in
                .array(text.split(separator: ",").map { .string($0.trimmingCharacters(in: .whitespaces)) })
            }
            return ("apply", ["label": "output set",
                              "ops": [op("output.set", ["aspect": aspect.json, "exportAspects": list, "codec": codec.json, "fps": fps.json])]])
        }
    }
}

struct AudioCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "audio",
        abstract: "Gain and mute of the microphone and system audio tracks. Recorded audio files are never changed.",
        subcommands: [Setter.self]
    )

    struct Setter: HostCommand {
        static let configuration = CommandConfiguration(commandName: "set", abstract: "Change gain (dB, -60 to 12) and mute per track.")
        @OptionGroup var global: GlobalOptions
        @Option(name: .long, help: "Microphone gain in dB.") var micGain: Double?
        @Option(name: .long, help: "System audio gain in dB.") var systemGain: Double?
        @Flag(name: .long, help: "Mute the microphone.") var muteMic = false
        @Flag(name: .long, help: "Unmute the microphone.") var unmuteMic = false
        @Flag(name: .long, help: "Mute system audio.") var muteSystem = false
        @Flag(name: .long, help: "Unmute system audio.") var unmuteSystem = false

        func request() throws -> (method: String, params: JSONValue) {
            if (muteMic && unmuteMic) || (muteSystem && unmuteSystem) {
                throw CLIFailure(code: "invalid_value", message: "Use either mute or unmute for a track, not both.")
            }
            func patch(_ gain: Double?, _ mute: Bool, _ unmute: Bool) -> JSONValue? {
                var o: [String: JSONValue] = [:]
                if let gain { o["gain"] = .number(gain) }
                if mute { o["muted"] = true }
                if unmute { o["muted"] = false }
                return o.isEmpty ? nil : .object(o)
            }
            return ("apply", ["label": "audio set",
                              "ops": [op("audio.set", ["mic": patch(micGain, muteMic, unmuteMic),
                                                       "system": patch(systemGain, muteSystem, unmuteSystem)])]])
        }
    }
}

struct StyleCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "style",
        abstract: "Background, padding, corner radius and shadow of the screen card.",
        subcommands: [Get.self, Setter.self, WallpaperList.self, WallpaperSet.self]
    )

    struct WallpaperList: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "wallpapers", abstract: "List the Mac's wallpapers that can be used as the background (current desktop picture first).")
        @OptionGroup var global: GlobalOptions
        func request() throws -> (method: String, params: JSONValue) { ("style.wallpapers", [:]) }
    }

    struct WallpaperSet: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "wallpaper",
            abstract: "Use a Mac wallpaper (or any image) as the background.",
            discussion: """
                Takes a name from `laochen style wallpapers`, `current` for the desktop picture, or an image path. \
                A downscaled copy is stored in the project's backgrounds/ folder, so the project stays portable.
                """)
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Wallpaper name, current, or an image path.") var wallpaper: String
        func request() throws -> (method: String, params: JSONValue) {
            let value = wallpaper.contains("/") ? absolutePath(wallpaper) : wallpaper
            return ("style.wallpaper", ["wallpaper": .string(value)])
        }
    }

    struct Get: HostCommand {
        static let configuration = CommandConfiguration(commandName: "get", abstract: "Show the style settings.")
        @OptionGroup var global: GlobalOptions
        func request() throws -> (method: String, params: JSONValue) { ("style.get", [:]) }
    }

    struct Setter: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "set",
            abstract: "Change style settings.",
            discussion: """
                --background takes a solid color (#1f2937), a gradient of 2 or more colors (#1f2937,#4b5563) \
                or an image path (bg.jpg). Prefix with solid:, gradient: or image: to be explicit.
                --shadow takes radius[,opacity[,offsetY]] such as 40,0.4,20.
                """
        )
        @OptionGroup var global: GlobalOptions
        @Option(name: .long, help: "Color, gradient or image path.") var background: String?
        @Option(name: .long, help: "Wallpaper name or image path.") var wallpaper: String?
        @Option(name: .long, help: "Padding as a fraction of the frame, 0 to 0.4. Each aspect can have its own (3:4 defaults to 0.008): with --aspect it is stored for that aspect; without, for the stage aspect when that is 3:4 or already has one, else shared.") var padding: Double?
        @Option(name: .long, help: "The aspect --padding belongs to: source, 16:9, 4:3, 1:1, 3:4 or 9:16.") var aspect: String?
        @Option(name: .long, help: "Corner radius, 0 to 200.") var cornerRadius: Double?
        @Option(name: .long, help: "Shadow as radius[,opacity[,offsetY]].") var shadow: String?

        func request() throws -> (method: String, params: JSONValue) {
            ("apply", ["label": "style set",
                       "ops": [op("style.set", ["background": try background.map(parseBackground), "wallpaper": wallpaper.map { .string($0.contains("/") ? absolutePath($0) : $0) }, "padding": padding.json,
                                                "cornerRadius": cornerRadius.json, "shadow": try shadow.map(parseShadow),
                                                "aspect": aspect.json])]])
        }
    }
}

func parseBackground(_ text: String) throws -> JSONValue {
    func colors(_ s: String) -> [JSONValue] {
        s.split(separator: ",").map { .string($0.trimmingCharacters(in: .whitespaces)) }
    }
    if text.hasPrefix("image:") { return ["type": "image", "path": .string(absolutePath(String(text.dropFirst(6))))] }
    if text.hasPrefix("solid:") { return ["type": "solid", "colors": .array(colors(String(text.dropFirst(6))))] }
    if text.hasPrefix("gradient:") { return ["type": "gradient", "colors": .array(colors(String(text.dropFirst(9))))] }
    if text.hasPrefix("#") {
        let list = colors(text)
        return ["type": list.count == 1 ? "solid" : "gradient", "colors": .array(list)]
    }
    return ["type": "image", "path": .string(absolutePath(text))]
}

func parseShadow(_ text: String) throws -> JSONValue {
    let values = text.split(separator: ",", omittingEmptySubsequences: false).map { Double($0.trimmingCharacters(in: .whitespaces)) }
    guard (1...3).contains(values.count), values.allSatisfy({ $0 != nil }) else {
        throw CLIFailure(code: "invalid_value", message: "Cannot read \"\(text)\" as a shadow.", hint: "Use radius[,opacity[,offsetY]], for example 40,0.4,20.")
    }
    var out: [String: JSONValue] = ["radius": .number(values[0]!)]
    if values.count > 1 { out["opacity"] = .number(values[1]!) }
    if values.count > 2 { out["offsetY"] = .number(values[2]!) }
    return .object(out)
}

// MARK: - history, checkpoints, apply

struct Undo: HostCommand {
    static let configuration = CommandConfiguration(commandName: "undo", abstract: "Undo the last step of the shared history (GUI and CLI edits alike).")
    @OptionGroup var global: GlobalOptions
    @Option(name: .long, help: "Number of steps.") var steps: Int = 1
    func request() throws -> (method: String, params: JSONValue) { ("undo", ["steps": .number(Double(steps))]) }
}

struct Redo: HostCommand {
    static let configuration = CommandConfiguration(commandName: "redo", abstract: "Redo the last undone step.")
    @OptionGroup var global: GlobalOptions
    @Option(name: .long, help: "Number of steps.") var steps: Int = 1
    func request() throws -> (method: String, params: JSONValue) { ("redo", ["steps": .number(Double(steps))]) }
}

struct History: HostCommand {
    static let configuration = CommandConfiguration(commandName: "history", abstract: "List undo steps (most recent first) and redo steps.")
    @OptionGroup var global: GlobalOptions
    func request() throws -> (method: String, params: JSONValue) { ("history", [:]) }
}

struct CheckpointCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "checkpoint",
        abstract: "Named snapshots of the project state, stored in the package's checkpoints/ folder.",
        discussion: "Create one before every batch of changes. Restoring is itself an undoable step.",
        subcommands: [Create.self, List.self, Restore.self]
    )

    struct Create: HostCommand {
        static let configuration = CommandConfiguration(commandName: "create", abstract: "Save the current state under a name.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Checkpoint name, for example \"before rough cut\".") var name: String
        @Option(name: .long, help: "Optional note.") var note: String?
        func request() throws -> (method: String, params: JSONValue) {
            ("checkpoint.create", ["name": .string(name), "note": note.json ?? .null])
        }
    }

    struct List: HostCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "List checkpoints, oldest first.")
        @OptionGroup var global: GlobalOptions
        func request() throws -> (method: String, params: JSONValue) { ("checkpoint.list", [:]) }
    }

    struct Restore: HostCommand {
        static let configuration = CommandConfiguration(commandName: "restore", abstract: "Restore a checkpoint (one undoable step).")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Checkpoint name.") var name: String
        func request() throws -> (method: String, params: JSONValue) { ("checkpoint.restore", ["name": .string(name)]) }
    }
}

struct Apply: HostCommand {
    static let configuration = CommandConfiguration(
        commandName: "apply",
        abstract: "Run a batch of ops from a JSON file (or stdin with \"-\") as ONE atomic, undoable step.",
        discussion: """
            If any op fails, nothing is applied. With --dry-run the batch is validated and the effect \
            is reported, but the project is not changed. The file is {"label": "...", "ops": [...]} or \
            just the ops array. Pass "-" as the file to read JSON from stdin. Ops run in order, each \
            seeing the result of the previous ones, and timeline times in an op refer to the timeline \
            as it is at that point of the batch.
            """
    )
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Path to the JSON batch file, or \"-\" to read from stdin.") var file: String
    @Flag(name: .long, help: "Validate and report without applying.") var dryRun = false

    func request() throws -> (method: String, params: JSONValue) {
        var params = try readBatchJSON(from: file)
        params["dryRun"] = .bool(dryRun)
        return ("apply", .object(params))
    }
}

// MARK: - record

struct RecordCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "record",
            abstract: "Record a display, window, area or camera-only video into a new project.",
        discussion: """
                Recording runs inside LaochenStudio.app, which holds the macOS permissions. The first time, macOS asks \
            for Screen & System Audio Recording (and Microphone with --mic, Camera with --camera). After granting, run `laochen app quit` \
            once so the permission applies. Check with `laochen record permissions`.

                Camera-only mode writes camera.mov as the primary video and does not create screen.mov or cursor.jsonl. \
                It does not request Screen Recording permission. Without --camera-only, files include screen.mov and cursor.jsonl. \
                Files in the new Name.laochen package: screen.mov (HEVC or H.264, system cursor NOT drawn), mic.wav, \
            system.wav and camera.mov (each only when requested; all start at video time zero and have the video's length), \
            cursor.jsonl (mouse, clicks, scroll, key presses without typed characters, cursor shapes) and, after \
            `record stop`, project.json with one clip over the whole recording plus auto-generated zoom segments.

            Typical agent flow:
              laochen record list-targets --json
              laochen record start --display 1 --system-audio --json
              ...operate the Mac...
              laochen record stop --json     # returns the project, auto-zoom already applied
              laochen edit idle --list       # preview idle stretches, then run without --list to compress them
            """,
        subcommands: [Start.self, Stop.self, Status.self, Pause.self, Resume.self, ListTargets.self, Snapshot.self, Permissions.self]
    )

    struct Start: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "start",
            abstract: "Create a project package and start recording.",
            discussion: """
                Target: --display <id> (default: the display under the pointer), or --window <id|title>, or --area x,y,w,h \
                (points from the top-left of the display; add --display to pick which). Find ids with \
                `laochen record list-targets`. A window title may be part of the title or the app name; if it matches \
                several windows, pass the id.
                --mic records the default microphone, --mic <deviceID> a specific one (ids in list-targets). \
                --system-audio records what the Mac plays (this app's own audio is excluded).
                --camera records the webcam into camera.mov, never cropped or mirrored, on the same clock (default \
                device, or --camera <deviceID> from list-targets). The camera starts before the screen. macOS asks \
                for Camera permission once. Without --camera the camera is never touched.
                --camera-only records camera.mov as the main video without starting ScreenCaptureKit. It can be combined \
                with --camera <deviceID> and --mic [<deviceID>], and cannot be combined with --display, --window, or --area.
                --out is the package path; the default is <projects folder>/Recording <date>.laochen (the projects folder is ~/Movies/Laochen Studio unless changed in the app's library).
                --group assigns the finished recording to a project group upon stop.
                """
        )
        @OptionGroup var global: GlobalOptions
        @Option(name: .long, help: "Display id to record (default: the display under the pointer). With --area: the display the area is on.") var display: UInt32?
        @Option(name: .long, help: "Window id, or part of its title or app name.") var window: String?
        @Option(name: .long, help: "Area as x,y,w,h in points from the display's top-left corner.") var area: String?
        @Option(name: .long, help: "Record the microphone: omit the value for the default device, or pass a device id.") var mic: String?
        @Flag(name: .long, help: "Record system audio as a separate track.") var systemAudio = false
        @Option(name: .long, help: "Record the webcam into camera.mov: omit the value for the default camera, or pass a device id.") var camera: String?
        @Flag(name: .long, help: "Record only the webcam as the primary video; does not request screen-recording permission.") var cameraOnly = false
        @Option(name: .long, help: "Package path, Name.laochen.") var out: String?
        @Option(name: .long, help: "Assign the finished recording to a project group.") var group: String?
        @Option(name: .long, help: "Video codec: hevc (default) or h264.") var codec: String?
        @Option(name: .long, help: "Target frame rate (default 60).") var fps: Int?

        func request() throws -> (method: String, params: JSONValue) {
            if cameraOnly && (display != nil || window != nil || area != nil) {
                throw CLIFailure(code: "invalid_value", message: "--camera-only cannot be combined with --display, --window, or --area.")
            }
            if cameraOnly && systemAudio {
                throw CLIFailure(code: "invalid_value", message: "--system-audio cannot be combined with --camera-only.")
            }
            var params: [String: JSONValue] = ["mic": .bool(mic != nil), "systemAudio": .bool(systemAudio), "camera": .bool(camera != nil), "cameraOnly": .bool(cameraOnly)]
            if let display { params["display"] = .number(Double(display)) }
            if let window { params["window"] = .string(window) }
            if let area {
                let parts = area.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
                guard parts.count == 4, parts.allSatisfy({ $0 != nil }) else {
                    throw CLIFailure(code: "invalid_value", message: "Cannot read \"\(area)\" as x,y,w,h.",
                                     hint: "Example: --area 100,100,1280,720 (points from the display's top-left).")
                }
                params["area"] = .array(parts.map { .number($0!) })
            }
            if let mic, mic != "default" { params["micDevice"] = .string(mic) }
            if let camera, camera != "default" { params["cameraDevice"] = .string(camera) }
            if let out { params["out"] = .string(absolutePath(out)) }
            if let group { params["group"] = .string(group) }
            if let codec { params["codec"] = .string(codec) }
            if let fps { params["fps"] = .number(Double(fps)) }
            return ("record.start", .object(params))
        }
    }

    struct Stop: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "stop",
            abstract: "Stop recording, write project.json and generate auto-zoom.",
            discussion: "Returns the project info, the recording summary, warnings (for example key events not captured) and the auto-zoom result. The project becomes the current one."
        )
        @OptionGroup var global: GlobalOptions
        func request() throws -> (method: String, params: JSONValue) { ("record.stop", [:]) }
    }

    struct Status: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "status",
            abstract: "State (idle, recording, paused), elapsed time, path and warnings."
        )
        @OptionGroup var global: GlobalOptions
        func request() throws -> (method: String, params: JSONValue) { ("record.status", [:]) }
    }

    struct Pause: HostCommand {
        static let configuration = CommandConfiguration(commandName: "pause", abstract: "Pause recording. Paused time is left out of the recording.")
        @OptionGroup var global: GlobalOptions
        func request() throws -> (method: String, params: JSONValue) { ("record.pause", [:]) }
    }

    struct Resume: HostCommand {
        static let configuration = CommandConfiguration(commandName: "resume", abstract: "Resume a paused recording.")
        @OptionGroup var global: GlobalOptions
        func request() throws -> (method: String, params: JSONValue) { ("record.resume", [:]) }
    }

    struct Snapshot: HostCommand {
        static let configuration = CommandConfiguration(commandName: "snapshot", abstract: "Capture a window with optional point-coordinate grid.")
        @OptionGroup var global: GlobalOptions
        @Option(name: .long, help: "Window id or title.") var window: String
        @Flag(name: .long, help: "Draw a coordinate grid.") var grid = false
        @Option(name: .long, help: "Grid spacing in points.") var gridStep: Double = 100
        @Option(name: .long, help: "Output PNG or JPEG path.") var out: String
        func request() throws -> (method: String, params: JSONValue) {
            ("record.snapshot", ["window": .string(window), "grid": .bool(grid), "gridStep": .number(gridStep), "out": .string(absolutePath(out))])
        }
    }

    struct ListTargets: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "list-targets",
            abstract: "Displays, windows, microphones and cameras that can be recorded, with ids, titles, app names and frames.",
            discussion: "Needs screen recording permission. Frames are x,y,width,height in points; the origin is the top-left of the main display."
        )
        @OptionGroup var global: GlobalOptions
        func request() throws -> (method: String, params: JSONValue) { ("record.list-targets", [:]) }
    }

    struct Permissions: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "permissions",
            abstract: "Which permissions the app has (screen recording, microphone, camera, accessibility, input monitoring). Never prompts."
        )
        @OptionGroup var global: GlobalOptions
        func request() throws -> (method: String, params: JSONValue) { ("record.permissions", [:]) }
    }
}

struct Render: HostCommand {
    static let configuration = CommandConfiguration(
        commandName: "render",
        abstract: "Render one moment (--frame) or a contact sheet grid (--frames or --from/--to/--every).",
        discussion: """
            The same renderer as export. Use --frame to render one PNG/JPEG, --frames for specific/auto \
            times, or --from/--to/--every for a range contact sheet (capped at 25 frames). \
            Pass --layer clean for raw screen captures, --layer cursor for cursor without padding/zoom/tilt, \
            or --layer composed (default). Pass --source to interpret times as source recording times.
            Examples:
              laochen render --frame 12.5 --out /tmp/frame.png --width 1280
              laochen render --frame 42.5 --source --layer clean --width 1920 --out /tmp/clean.png
              laochen render --frames auto --out /tmp/grid.jpg
              laochen render --from 10 --to 60 --every 5 --layer clean --out /tmp/sheet.jpg
            """
    )
    @OptionGroup var global: GlobalOptions
    @Option(name: .long, help: "Single time: seconds (12.5) or mm:ss.ms.") var frame: String?
    @Option(name: .long, help: "Multiple times (e.g. 1.5,5,9.5) or \"auto\" / \"auto:N\" for a contact sheet.") var frames: String?
    @Option(name: .long, help: "Range contact sheet start time.") var from: String?
    @Option(name: .long, help: "Range contact sheet end time.") var to: String?
    @Option(name: .long, help: "Step in seconds for range contact sheet (requires --from and --to).") var every: Double?
    @Option(name: .long, help: "Render layer: composed (default), cursor, or clean.") var layer: String?
    @Flag(name: .long, help: "Interpret time(s) as source time instead of timeline time.") var source = false
    @Option(name: .long, help: "Grid columns when using --frames or --from/--to/--every.") var columns: Int?
    @Option(name: .long, help: "Output image path (PNG or JPEG by extension).") var out: String
    @Option(name: .long, help: "Output width in pixels (default 1280/720 for --frame; per-tile width default 640 for grids).") var width: Int?
    @Option(name: .long, help: "Aspect: source, 16:9, 4:3, 1:1, 3:4 or 9:16. Default: source for clean/cursor, else project setting.") var aspect: String?

    func request() throws -> (method: String, params: JSONValue) {
        let hasFrame = frame != nil
        let hasFrames = frames != nil
        let hasRange = from != nil || to != nil || every != nil
        let activeModes = [hasFrame, hasFrames, hasRange].filter { $0 }.count
        guard activeModes > 0 else {
            throw CLIFailure(code: "missing_argument", message: "Pass --frame <time>, --frames <times|auto[:N]>, or --from/--to/--every.")
        }
        guard activeModes == 1 else {
            throw CLIFailure(code: "invalid_value", message: "Use only one of --frame, --frames, or --from/--to/--every.")
        }

        if let frameText = frame {
            if columns != nil {
                throw CLIFailure(code: "invalid_value", message: "--columns only applies to contact sheets (--frames or --from/--to/--every).")
            }
            let time = try parseTime(frameText, name: "frame time")
            return ("render.frame", [
                "time": .number(time),
                "out": .string(absolutePath(out)),
                "width": width.map { .number(Double($0)) } ?? .null,
                "aspect": aspect.json ?? .null,
                "source": .bool(source),
                "layer": layer.json ?? .null,
            ])
        }

        var params: [String: JSONValue] = [
            "out": .string(absolutePath(out)),
            "tileWidth": width.map { .number(Double($0)) } ?? .null,
            "columns": columns.map { .number(Double($0)) } ?? .null,
            "aspect": aspect.json ?? .null,
            "source": .bool(source),
            "layer": layer.json ?? .null,
        ]

        if let framesText = frames {
            let trimmed = framesText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw CLIFailure(code: "invalid_value", message: "--frames cannot be empty.")
            }
            let lower = trimmed.lowercased()
            if lower == "auto" {
                params["autoCount"] = .number(6)
            } else if lower.hasPrefix("auto:") {
                let rawCount = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                guard let count = Int(rawCount), (1...25).contains(count) else {
                    throw CLIFailure(code: "invalid_value", message: "Invalid auto frame count \"\(rawCount)\".",
                                     hint: "Use auto or auto:N where N is between 1 and 25.")
                }
                params["autoCount"] = .number(Double(count))
            } else {
                let parts = trimmed.split(separator: ",", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                let times = try parts.map { try parseTime($0, name: "frame time") }
                params["times"] = .array(times.map(JSONValue.number))
            }
            return ("render.grid", .object(params))
        }

        guard let fromText = from, let toText = to, let every else {
            throw CLIFailure(code: "missing_argument", message: "Range contact sheet requires --from, --to, and --every together.")
        }
        params["from"] = .number(try parseTime(fromText, name: "from"))
        params["to"] = .number(try parseTime(toText, name: "to"))
        params["every"] = .number(every)
        return ("render.grid", .object(params))
    }
}

struct Export: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "export",
        abstract: "Export the timeline to an MP4 (H.264 or HEVC) or animated GIF with the same renderer as render and preview.",
        discussion: """
            Defaults come from the project's export settings. Progress goes to stderr (JSON lines with --json); the \
            final result goes to stdout. The host keeps serving other commands meanwhile. \
            Audio: mic and system audio mixed with the project's gain and mute, edits applied; clips faster than 2x are silent.
            Several aspects in one export: --aspect 4:3,3:4 (or repeat --aspect) writes demo-4x3.mp4 and demo-3x4.mp4 \
            with the same length and audio. --camera-out cam.mp4 adds the camera picture alone as one more file in the same job. Without --aspect the project's export aspects are used (`laochen output set --export-aspects`).
            Animated GIF export: pass `--format gif` with optional `--range <start> <end>`, `--fps` (default 12), `--width` (default 900), `--aspect`, and `--layer composed|cursor|clean`.
            Example: laochen export --out demo.mp4 --aspect 9:16 --resolution 1080p --fps 60
            """,
        subcommands: [Run.self, Status.self, Cancel.self],
        defaultSubcommand: Run.self
    )

    struct Run: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "run", abstract: "Export (the default).", shouldDisplay: false)
        @OptionGroup var global: GlobalOptions
        @Option(name: .long, help: "Output path to write (overwritten). With several MP4 aspects the aspect is added: demo-4x3.mp4.") var out: String
        @Option(name: .long, help: "Output format: mp4 (default) or gif.") var format: String = "mp4"
        @Option(name: .long, help: "h264 or hevc (mp4 only).") var codec: String?
        @Option(name: .long, help: "source, 16:9, 4:3, 1:1, 3:4 or 9:16; a comma list such as 4:3,3:4 (or repeat the option) exports each.") var aspect: [String] = []
        @Option(name: .long, help: "WxH (1920x1080) or 720p, 1080p, 1440p, 4k. Named sizes are the short side (mp4 only).") var resolution: String?
        @Option(name: .long, help: "Output width in pixels for GIF export (default 900).") var width: Int?
        @Option(name: .long, help: "Render layer for GIF export: composed (default), cursor, or clean.") var layer: String?
        @Option(name: .long, help: "Frames per second (30 or 60 for mp4; 1-30, default 12 for gif).") var fps: Double?
        @Option(name: .long, parsing: .upToNextOption, help: "Timeline range: --range <start> <end>.") var range: [String] = []
        @Option(name: .long, help: "Also write the whole camera picture (uncropped, not mirrored, no audio) to this MP4, with the same cuts, speed, range, fps and frame count.") var cameraOut: String?
        @Flag(name: .long, help: "Start the export and return; follow it with `laochen export status`.") var noWait = false

        func run() throws {
            do {
                let fmt = format.lowercased().trimmingCharacters(in: .whitespaces)
                guard fmt == "mp4" || fmt == "gif" else {
                    throw CLIFailure(code: "invalid_value", message: "Unknown format \"\(format)\".", hint: "Use mp4 or gif.")
                }
                let aspects = aspect.flatMap { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
                var params: [String: JSONValue] = ["out": .string(absolutePath(out))]
                if !range.isEmpty {
                    guard range.count == 2 else {
                        throw CLIFailure(code: "invalid_range", message: "--range needs two times: --range <start> <end>.")
                    }
                    params["start"] = .number(try parseTime(range[0], name: "range start"))
                    params["end"] = .number(try parseTime(range[1], name: "range end"))
                }

                if fmt == "gif" {
                    if aspects.count > 1 {
                        throw CLIFailure(code: "invalid_value", message: "GIF export supports a single --aspect.")
                    }
                    if codec != nil {
                        throw CLIFailure(code: "invalid_value", message: "--codec only applies to mp4 export.")
                    }
                    if cameraOut != nil {
                        throw CLIFailure(code: "invalid_value", message: "--camera-out only applies to mp4 export.")
                    }
                    if resolution != nil {
                        throw CLIFailure(code: "invalid_value", message: "Use --width instead of --resolution for GIF export.")
                    }
                    params["format"] = .string("gif")
                    if aspects.count == 1 { params["aspect"] = .string(aspects[0]) }
                    if let width { params["width"] = .number(Double(width)) }
                    if let fps { params["fps"] = .number(fps) }
                    if let layer { params["layer"] = .string(layer) }
                } else {
                    if width != nil || layer != nil {
                        throw CLIFailure(code: "invalid_value", message: "--width and --layer only apply to --format gif.")
                    }
                    if let codec { params["codec"] = .string(codec) }
                    if aspects.count == 1 { params["aspect"] = .string(aspects[0]) }
                    else if aspects.count > 1 { params["aspects"] = .array(aspects.map(JSONValue.string)) }
                    if let resolution { params["resolution"] = .string(resolution) }
                    if let fps { params["fps"] = .number(fps) }
                    if let cameraOut { params["cameraOut"] = .string(absolutePath(cameraOut)) }
                }
                try HostLauncher.ensureRunning()
                let started = try call("export.start", .object(params), timeout: 300)
                if noWait { Output.success(started, json: global.json); return }
                let job = started["job"]?.stringValue ?? ""
                var lastPrinted = -1
                while true {
                    let status = try call("export.status", ["job": .string(job)])
                    let state = status["state"]?.stringValue ?? "failed"
                    if state == "running" {
                        let percent = Int((status["fraction"]?.doubleValue ?? 0) * 100)
                        if percent != lastPrinted {
                            lastPrinted = percent
                            progressLine(status, percent: percent)
                        }
                        usleep(250_000)
                        continue
                    }
                    if !global.json && lastPrinted >= 0 { FileHandle.standardError.write(Data("\n".utf8)) }
                    if state == "finished", let result = status["result"] {
                        let items = status["items"]?.arrayValue ?? []
                        if items.count > 1 {
                            // Several files: JSON gets the whole status (with items), people get one line per file.
                            if global.json { Output.success(status, json: true) }
                            else { Output.success(["files": .array(items.map(Self.fileLine))], json: false) }
                        } else {
                            Output.success(result, json: global.json)
                        }
                        return
                    }
                    let e = status["error"]
                    throw CLIFailure(code: e?["code"]?.stringValue ?? "export_failed",
                                     message: e?["message"]?.stringValue ?? "The export failed.", hint: e?["hint"]?.stringValue)
                }
            } catch let e as CLIFailure {
                Output.failure(e, json: global.json)
                throw ExitCode.failure
            } catch let e as IPCTransportError {
                Output.failure(CLIFailure(code: "host_unavailable", message: e.description), json: global.json)
                throw ExitCode.failure
            }
        }

        private func call(_ method: String, _ params: JSONValue, timeout: TimeInterval = 300) throws -> JSONValue {
            let response = try IPCClient.send(IPCRequest(method: method, project: global.projectPath, params: params), timeout: timeout)
            if response.ok, let result = response.result { return result }
            throw CLIFailure(code: response.error?.code ?? "internal_error", message: response.error?.message ?? "The host returned no result.",
                             hint: response.error?.hint)
        }

        private func progressLine(_ status: JSONValue, percent: Int) {
            if global.json {
                var o: [String: JSONValue] = ["event": "progress", "percent": .number(Double(percent))]
                for k in ["framesDone", "totalFrames", "elapsed", "fraction", "output"] { if let v = status[k] { o[k] = v } }
                if let running = status["items"]?.arrayValue?.first(where: { $0["state"]?.stringValue == "running" }),
                   let a = running["aspect"] { o["aspect"] = a }
                FileHandle.standardError.write(Data((JSONValue.object(o).jsonString() + "\n").utf8))
            } else {
                var label = ""
                if let items = status["items"]?.arrayValue, items.count > 1,
                   let i = items.firstIndex(where: { $0["state"]?.stringValue == "running" }) {
                    label = " \(items[i]["aspect"]?.stringValue ?? "") (\(i + 1)/\(items.count))"
                }
                FileHandle.standardError.write(Data("\rexporting\(label) \(percent)%".utf8))
            }
        }

        private static func fileLine(_ item: JSONValue) -> JSONValue {
            var o: [String: JSONValue] = [:]
            if let a = item["aspect"] { o["aspect"] = a }
            if let r = item["result"] {
                for k in ["path", "width", "height", "frames", "duration", "bytes"] { if let v = r[k] { o[k] = v } }
            }
            return .object(o)
        }
    }

    struct Status: HostCommand {
        static let configuration = CommandConfiguration(commandName: "status", abstract: "Progress and result of an export (the latest one by default).")
        @OptionGroup var global: GlobalOptions
        @Option(name: .long, help: "Job id from `export --no-wait`, such as e1.") var job: String?
        func request() throws -> (method: String, params: JSONValue) { ("export.status", ["job": job.json ?? .null]) }
    }

    struct Cancel: HostCommand {
        static let configuration = CommandConfiguration(commandName: "cancel", abstract: "Cancel a running export and delete the partial file.")
        @OptionGroup var global: GlobalOptions
        @Option(name: .long, help: "Job id.") var job: String?
        func request() throws -> (method: String, params: JSONValue) { ("export.cancel", ["job": job.json ?? .null]) }
    }
}

// MARK: - app

struct AppCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "app",
        abstract: "Control the background host process.",
        discussion: "The host starts automatically when needed. It owns the open projects, so quitting it drops undo history.",
        subcommands: [Start.self, Quit.self, Status.self]
    )

    struct Start: HostCommand {
        static let configuration = CommandConfiguration(commandName: "start", abstract: "Start the host if it is not running.")
        @OptionGroup var global: GlobalOptions
        func request() throws -> (method: String, params: JSONValue) { ("app.status", [:]) }
    }

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "status", abstract: "Show whether the host is running.")
        @OptionGroup var global: GlobalOptions
        func run() throws {
            guard IPCClient.isServing() else {
                Output.success(["running": false, "socket": .string(IPCPaths.socketURL.path)], json: global.json)
                return
            }
            try execute(global) { ("app.status", [:]) }
        }
    }

    struct Quit: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "quit", abstract: "Ask the host to quit.")
        @OptionGroup var global: GlobalOptions
        func run() throws {
            guard IPCClient.isServing() else {
                Output.success(["running": false, "quit": false], json: global.json)
                return
            }
            try execute(global) { ("app.quit", [:]) }
            for _ in 0..<50 where IPCClient.isServing(timeout: 0.5) { usleep(100_000) }
        }
    }
}

// MARK: - act

struct ActCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "act",
        abstract: "Drive the Mac with smooth, human-like mouse movement, scrolling, typing and keys inside the host app.",
        discussion: """
            Runs inside LaochenStudio.app (requires Accessibility permission). Mouse trajectories follow Fitts-law \
            timing and curved Bézier arcs from the current pointer position, so CursorRecorder captures natural \
            motion for AutoZoom and click ripples.

            Pass a full JSON script to `laochen act run - --json` to execute an entire demo sequence with zero \
            LLM pauses between actions.
            """,
        subcommands: [Run.self, Move.self, Click.self, Drag.self, Scroll.self, TypeText.self, Key.self, Wait.self]
    )

    private static func actRequest(_ step: [String: JSONValue?]) -> (method: String, params: JSONValue) {
        var obj: [String: JSONValue] = [:]
        for (k, v) in step {
            if let v { obj[k] = v }
        }
        return ("act.run", ["steps": .array([.object(obj)])])
    }

    private static func parseScreenPoint(_ text: String) throws -> (Double, Double) {
        let parts = text.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2, let x = parts[0], let y = parts[1], x.isFinite, y.isFinite else {
            throw CLIFailure(
                code: "invalid_value",
                message: "Cannot read \"\(text)\" as x,y.",
                hint: "Use screen coordinates x,y in points, for example --at 640,400."
            )
        }
        return (x, y)
    }

    struct Run: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "run",
            abstract: "Execute a JSON action script from a file or stdin (\"-\").",
            discussion: "Accepts {\"steps\": [...]} or a bare array [...]. Pass --window and --coordinate-space window for normalized 0...1 window-relative coordinates with pre-run activation and drift protection."
        )
        @OptionGroup var global: GlobalOptions
        @Option(name: .long, help: "Target window id, title substring, or app name. Activates the window before running and aborts if it closes or drifts significantly during approval.") var window: String?
        @Option(name: .long, help: "Coordinate space: screen (default, global points) or window (normalized 0...1 relative to --window).") var coordinateSpace: String?
        @Argument(help: "Path to the JSON script file, or \"-\" for stdin.") var file: String
        var timeout: TimeInterval { 300 }

        func request() throws -> (method: String, params: JSONValue) {
            var params = try readActionScriptJSON(from: file)
            if let window {
                params["targetWindow"] = .string(window)
            }
            if let coordinateSpace {
                params["coordinateSpace"] = .string(coordinateSpace)
            }
            return ("act.run", .object(params))
        }
    }

    struct Move: HostCommand {
        static let configuration = CommandConfiguration(commandName: "move", abstract: "Smoothly move the cursor to x, y (screen points).")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Target X coordinate in screen points.") var x: Double
        @Argument(help: "Target Y coordinate in screen points.") var y: Double
        @Option(name: .long, help: "Movement duration in seconds (default: Fitts-law auto).") var duration: Double?
        @Option(name: .long, help: "Perpendicular Bézier curve factor (default 0.12).") var arc: Double?
        var timeout: TimeInterval { 180 }

        func request() throws -> (method: String, params: JSONValue) {
            actRequest(["action": .string("move"), "x": x.json, "y": y.json, "duration": duration.json, "arc": arc.json])
        }
    }

    struct Click: HostCommand {
        static let configuration = CommandConfiguration(commandName: "click", abstract: "Click at the current pointer or move smoothly to x, y first.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Optional target X coordinate in screen points.") var x: Double?
        @Argument(help: "Optional target Y coordinate in screen points.") var y: Double?
        @Flag(name: .long, help: "Right click.") var right = false
        @Flag(name: .long, help: "Double click.") var double = false
        @Option(name: .long, help: "Movement duration in seconds when coordinates are given.") var duration: Double?
        var timeout: TimeInterval { 180 }

        func request() throws -> (method: String, params: JSONValue) {
            if right && double {
                throw CLIFailure(code: "invalid_value", message: "Use either --right or --double, not both.")
            }
            if (x == nil) != (y == nil) {
                throw CLIFailure(code: "missing_argument", message: "Provide both x and y, or neither.")
            }
            let action = right ? "rightClick" : (double ? "doubleClick" : "click")
            return actRequest(["action": .string(action), "x": x.json, "y": y.json, "duration": duration.json])
        }
    }

    struct Drag: HostCommand {
        static let configuration = CommandConfiguration(commandName: "drag", abstract: "Smoothly drag from (fromX, fromY) to (toX, toY).")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Starting X coordinate in screen points.") var fromX: Double
        @Argument(help: "Starting Y coordinate in screen points.") var fromY: Double
        @Argument(help: "Destination X coordinate in screen points.") var toX: Double
        @Argument(help: "Destination Y coordinate in screen points.") var toY: Double
        @Option(name: .long, help: "Drag duration in seconds.") var duration: Double?
        var timeout: TimeInterval { 180 }

        func request() throws -> (method: String, params: JSONValue) {
            actRequest(["action": .string("drag"), "x": fromX.json, "y": fromY.json,
                        "toX": toX.json, "toY": toY.json, "duration": duration.json])
        }
    }

    struct Scroll: HostCommand {
        static let configuration = CommandConfiguration(commandName: "scroll", abstract: "Smoothly scroll by dy (and optional dx) pixels.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Vertical scroll delta in pixels/points (negative scrolls down).") var dy: Double
        @Option(name: .long, help: "Horizontal scroll delta in pixels/points.") var dx: Double?
        @Option(name: .long, help: "Move to screen coordinates x,y before scrolling.") var at: String?
        @Option(name: .long, help: "Scroll duration in seconds (default 0.45).") var duration: Double?
        var timeout: TimeInterval { 180 }

        func request() throws -> (method: String, params: JSONValue) {
            let point = try at.map(parseScreenPoint)
            return actRequest([
                "action": .string("scroll"),
                "x": point?.0.json,
                "y": point?.1.json,
                "dx": dx.json,
                "dy": dy.json,
                "duration": duration.json,
            ])
        }
    }

    struct TypeText: HostCommand {
        static let configuration = CommandConfiguration(commandName: "type", abstract: "Type text with natural human cadence.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Text to type.") var text: String
        @Option(name: .long, help: "Typing speed in words per minute (10-300, default 68).") var wpm: Double?
        var timeout: TimeInterval { 180 }

        func request() throws -> (method: String, params: JSONValue) {
            actRequest(["action": .string("type"), "text": .string(text), "wpm": wpm.json])
        }
    }

    struct Key: HostCommand {
        static let configuration = CommandConfiguration(commandName: "key", abstract: "Press a key with optional modifiers.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Key name (return, tab, escape, delete, space, up, down, left, right, or single letter/digit).") var key: String
        @Option(name: .long, help: "Comma-separated modifiers: cmd, shift, alt, ctrl.") var modifiers: String?
        var timeout: TimeInterval { 180 }

        func request() throws -> (method: String, params: JSONValue) {
            let mods: JSONValue? = modifiers.map { raw in
                .array(raw.split(separator: ",").map { .string($0.trimmingCharacters(in: .whitespaces)) }.filter { $0 != .string("") })
            }
            return actRequest(["action": .string("key"), "key": .string(key), "modifiers": mods])
        }
    }

    struct Wait: HostCommand {
        static let configuration = CommandConfiguration(commandName: "wait", abstract: "Pause for a number of seconds.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Duration in seconds (0-60).") var seconds: Double
        var timeout: TimeInterval { 180 }

        func request() throws -> (method: String, params: JSONValue) {
            actRequest(["action": .string("wait"), "seconds": seconds.json])
        }
    }
}
