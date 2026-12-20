import ArgumentParser
import Foundation
import LaochenIPC

struct ProjectCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "project",
        abstract: "Create, open and inspect projects (Name.laochen packages).",
        subcommands: [New.self, Open.self, Info.self, Tracks.self, Dump.self, Moments.self, Close.self, List.self, Group.self, Rename.self, Duplicate.self, Trash.self, Batch.self]
    )

    struct New: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "new",
            abstract: "Create a project from an existing video file (to record a new one, use `laochen record start`).",
            discussion: "Copies the video into the package as screen.mov, reads its duration with AVFoundation and opens the project. To record into a new project use `laochen record start`."
        )
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Project name. The package is <dir>/<name>.laochen.") var name: String
        @Option(name: .long, help: "Source video to import (required for now).") var fromVideo: String?
        @Option(name: .long, help: "Folder to create the package in. Default: the current directory.") var dir: String?

        func request() throws -> (method: String, params: JSONValue) {
            ("project.new", .object([
                "name": .string(name),
                "directory": .string(absolutePath(dir ?? FileManager.default.currentDirectoryPath)),
                "fromVideo": fromVideo.map { .string(absolutePath($0)) } ?? .null,
            ]))
        }
    }

    struct Open: HostCommand {
        static let configuration = CommandConfiguration(commandName: "open", abstract: "Open a project and make it the current one.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Path to Name.laochen.") var path: String
        func request() throws -> (method: String, params: JSONValue) { ("project.open", ["path": .string(absolutePath(path))]) }
    }

    struct Info: HostCommand {
        static let configuration = CommandConfiguration(commandName: "info", abstract: "Name, durations, tracks and a settings summary.")
        @OptionGroup var global: GlobalOptions
        func request() throws -> (method: String, params: JSONValue) { ("project.info", [:]) }
    }

    struct Tracks: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "tracks",
            abstract: "Absolute paths of the source tracks (screen, mic, system, cursor), null if absent.",
            discussion: "Source files are never modified. Read them directly, for example to transcribe mic.wav; write only through laochen."
        )
        @OptionGroup var global: GlobalOptions
        func request() throws -> (method: String, params: JSONValue) { ("project.tracks", [:]) }
    }

    struct Dump: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "dump",
            abstract: "Full project snapshot in one JSON call (info, tracks, clips, zooms, tilts, camera, style, cursor, audio, output, checkpoints)."
        )
        @OptionGroup var global: GlobalOptions
        func request() throws -> (method: String, params: JSONValue) { ("project.dump", [:]) }
    }

    struct Moments: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "moments",
            abstract: "Extract interactive moments (clicks, zooms, tilts) with source and timeline timestamps.",
            discussion: "Reads cursor.jsonl click events (deduplicated within --dedupe seconds, default 0.6) plus zoom and tilt segments."
        )
        @OptionGroup var global: GlobalOptions
        @Option(name: .long, help: "Moment kind: click, zoom, tilt, or all (default).") var kind: String?
        @Option(name: .long, help: "Range start time.") var from: String?
        @Option(name: .long, help: "Range end time.") var to: String?
        @Flag(name: .long, help: "Filter --from/--to in source time instead of timeline time.") var source = false
        @Option(name: .long, help: "Deduplicate consecutive clicks within this many seconds (default 0.6).") var dedupe: Double?

        func request() throws -> (method: String, params: JSONValue) {
            var params: [String: JSONValue] = [:]
            if let kind { params["kind"] = .string(kind) }
            if let from { params["from"] = .number(try parseTime(from, name: "from")) }
            if let to { params["to"] = .number(try parseTime(to, name: "to")) }
            if source { params["source"] = true }
            if let dedupe { params["dedupe"] = .number(dedupe) }
            return ("project.moments", .object(params))
        }
    }

    struct List: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "list",
            abstract: "The project library: every package in the projects folder plus recently opened ones, newest first.",
            discussion: "Each entry has path, name, group, state (ready, recording, incomplete, unreadable), modifiedAt, duration and a few counts, plus a groups summary. Packages are read, not opened."
        )
        @OptionGroup var global: GlobalOptions
        @Option(name: .long, help: "List this folder instead of the app's projects folder.") var folder: String?
        @Option(name: .long, help: "Filter by project group (use \"\" or __ungrouped__ for uncategorized).") var group: String?
        func request() throws -> (method: String, params: JSONValue) {
            ("project.list", [
                "folder": folder.map { .string(absolutePath($0)) } ?? .null,
                "group": group.map(JSONValue.string) ?? .null,
            ])
        }
    }

    struct Group: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "group",
            abstract: "Organize projects into logical groups without moving files on disk.",
            subcommands: [List.self, Set.self, Clear.self, Rename.self]
        )

        struct List: HostCommand {
            static let configuration = CommandConfiguration(
                commandName: "list",
                abstract: "List project groups in the library with counts and latest modification time."
            )
            @OptionGroup var global: GlobalOptions
            @Option(name: .long, help: "Inspect this folder instead of the app's projects folder.") var folder: String?
            func request() throws -> (method: String, params: JSONValue) {
                ("project.group.list", ["folder": folder.map { .string(absolutePath($0)) } ?? .null])
            }
        }

        struct Set: HostCommand {
            static let configuration = CommandConfiguration(
                commandName: "set",
                abstract: "Assign a project to a logical group (stored in project.json; files on disk never move)."
            )
            @OptionGroup var global: GlobalOptions
            @Argument(help: "Group name.") var group: String
            func request() throws -> (method: String, params: JSONValue) {
                ("project.group.set", ["group": .string(group)])
            }
        }

        struct Clear: HostCommand {
            static let configuration = CommandConfiguration(
                commandName: "clear",
                abstract: "Remove a project from its group (returns it to uncategorized)."
            )
            @OptionGroup var global: GlobalOptions
            func request() throws -> (method: String, params: JSONValue) {
                ("project.group.set", ["group": .null])
            }
        }

        struct Rename: HostCommand {
            static let configuration = CommandConfiguration(
                commandName: "rename",
                abstract: "Rename a group across all projects in the library (pass \"\" to dissolve into uncategorized)."
            )
            @OptionGroup var global: GlobalOptions
            @Argument(help: "Existing group name.") var from: String
            @Argument(help: "New group name (or \"\" to dissolve the group).") var to: String
            @Option(name: .long, help: "Operate on this folder instead of the app's projects folder.") var folder: String?
            func request() throws -> (method: String, params: JSONValue) {
                ("project.group.rename", [
                    "from": .string(from),
                    "to": to.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .null : .string(to),
                    "folder": folder.map { .string(absolutePath($0)) } ?? .null,
                ])
            }
        }
    }

    struct Rename: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "rename",
            abstract: "Rename a project: its name and its package folder (<name>.laochen).",
            discussion: "Works on the current project or --project. An open project stays open with its undo history; renaming is not itself an undo step."
        )
        @OptionGroup var global: GlobalOptions
        @Argument(help: "New name.") var name: String
        func request() throws -> (method: String, params: JSONValue) { ("project.rename", ["name": .string(name)]) }
    }

    struct Duplicate: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "duplicate",
            abstract: "Copy a project next to itself as \"<name> copy\" (the copy is not opened).",
            discussion: "Useful before trying a different edit. On APFS the source files are cloned, so the copy takes almost no space."
        )
        @OptionGroup var global: GlobalOptions
        @Option(name: .long, help: "Name of the copy.") var name: String?
        func request() throws -> (method: String, params: JSONValue) { ("project.duplicate", ["name": name.json ?? .null]) }
    }

    struct Trash: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "trash",
            abstract: "Move a project package to the Trash (it can be put back from Finder).",
            discussion: "The path is required; it is never the current project by default. An open project is closed first."
        )
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Path to Name.laochen.") var path: String
        func request() throws -> (method: String, params: JSONValue) { ("project.trash", ["path": .string(absolutePath(path))]) }
    }

    struct Close: HostCommand {
        static let configuration = CommandConfiguration(commandName: "close", abstract: "Close the project in the app. Undo history is dropped.")
        @OptionGroup var global: GlobalOptions
        func request() throws -> (method: String, params: JSONValue) { ("project.close", [:]) }
    }

    struct Batch: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "batch",
            abstract: "Run a batch of library organization ops (rename, group.set, group.clear, group.rename, trash) from a JSON file or stdin (\"-\").",
            discussion: """
                Input is {"ops": [...], "stopOnError": false} or a bare ops array. \
                Supported ops: rename (project, name), group.set (project, group), group.clear (project), \
                group.rename (from, to, optional folder), trash (project).
                """
        )
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Path to the JSON batch file, or \"-\" to read from stdin.") var file: String
        @Flag(name: .long, help: "Stop on the first error instead of continuing.") var stopOnError = false

        func request() throws -> (method: String, params: JSONValue) {
            var params = try readBatchJSON(from: file)
            if stopOnError { params["stopOnError"] = .bool(true) }
            return ("project.batch", .object(params))
        }
    }
}

struct TimemapCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "timemap",
        abstract: "Convert between source time (the recording) and timeline time (the edit).",
        discussion: "Use this to turn findings made on the source files (for example a transcript of mic.wav) into timeline edits.",
        subcommands: [Segments.self, ToTimeline.self, ToSource.self]
    )

    struct Segments: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "segments",
            abstract: "The full map: source range, timeline range and speed per clip, plus the cut source ranges."
        )
        @OptionGroup var global: GlobalOptions
        func request() throws -> (method: String, params: JSONValue) { ("timemap.segments", [:]) }
    }

    struct ToTimeline: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "to-timeline",
            abstract: "Source time(s) to timeline time(s). Cut moments report cut=true and no timeline time."
        )
        @OptionGroup var global: GlobalOptions
        @Argument(help: "One or more source times.") var times: [String]
        func request() throws -> (method: String, params: JSONValue) {
            ("timemap.to-timeline", ["times": .array(try times.map { .number(try parseTime($0, name: "source time")) })])
        }
    }

    struct ToSource: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "to-source",
            abstract: "Timeline time(s) to source time(s) and the playback speed at that point."
        )
        @OptionGroup var global: GlobalOptions
        @Argument(help: "One or more timeline times.") var times: [String]
        func request() throws -> (method: String, params: JSONValue) {
            ("timemap.to-source", ["times": .array(try times.map { .number(try parseTime($0, name: "timeline time")) })])
        }
    }
}

struct EditCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "edit",
        abstract: "Cut, split, trim and re-time the clips on the timeline.",
        discussion: "Times are timeline times unless --source is given. Deleting always closes the gap (ripple). Audio follows the picture.",
        subcommands: [Split.self, DeleteRange.self, Trim.self, Speed.self, List.self, Idle.self]
    )

    struct Split: HostCommand {
        static let configuration = CommandConfiguration(commandName: "split", abstract: "Split the clip at a time.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Time to split at.") var time: String
        @Flag(name: .long, help: "The time is a source time.") var source = false
        func request() throws -> (method: String, params: JSONValue) {
            let t = try parseTime(time)
            return ("apply", ["label": .string("edit split \(time)"),
                              "ops": [op("edit.split", ["time": t.json, "source": source ? true : nil])]])
        }
    }

    struct DeleteRange: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "delete-range",
            abstract: "Delete a time range and close the gap.",
            discussion: "With --source the range is in the original recording, so it removes that footage wherever it now sits."
        )
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Range start.") var start: String
        @Argument(help: "Range end.") var end: String
        @Flag(name: .long, help: "The times are source times.") var source = false
        @Flag(name: .long, inversion: .prefixedNo, help: "Close the gap after deleting (the only supported mode).") var ripple = true
        func request() throws -> (method: String, params: JSONValue) {
            let s = try parseTime(start, name: "start"), e = try parseTime(end, name: "end")
            return ("apply", ["label": .string("edit delete-range \(start) \(end)"),
                              "ops": [op("edit.delete-range", ["start": s.json, "end": e.json,
                                                               "source": source ? true : nil, "ripple": ripple ? nil : false])]])
        }
    }

    struct Trim: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "trim",
            abstract: "Move a clip's source edges. --start and --end are SOURCE times.",
            discussion: "Non-destructive: you can extend a clip back out as long as the source has footage there."
        )
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Clip id, see `laochen edit list`.") var clip: String
        @Option(name: .long, help: "New source start.") var start: String?
        @Option(name: .long, help: "New source end.") var end: String?
        func request() throws -> (method: String, params: JSONValue) {
            ("apply", ["label": .string("edit trim \(clip)"),
                       "ops": [op("edit.trim", ["clip": .string(clip),
                                                "start": try start.map { try parseTime($0, name: "start") }.json,
                                                "end": try end.map { try parseTime($0, name: "end") }.json])]])
        }
    }

    struct Speed: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "speed",
            abstract: "Set the playback speed of a range (1 = normal, 2 = double, 0.5 = half)."
        )
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Range start.") var start: String
        @Argument(help: "Range end.") var end: String
        @Argument(help: "Speed factor, 0.05 to 100.") var factor: Double
        @Flag(name: .long, help: "The times are source times.") var source = false
        func request() throws -> (method: String, params: JSONValue) {
            let s = try parseTime(start, name: "start"), e = try parseTime(end, name: "end")
            return ("apply", ["label": .string("edit speed \(start) \(end) x\(factor)"),
                              "ops": [op("edit.speed", ["start": s.json, "end": e.json, "factor": factor.json,
                                                        "source": source ? true : nil])]])
        }
    }

    struct List: HostCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "Clips with ids and ranges in both time bases.")
        @OptionGroup var global: GlobalOptions
        func request() throws -> (method: String, params: JSONValue) { ("edit.list", [:]) }
    }

    struct Idle: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "idle",
            abstract: "Speed up or cut stretches with no recorded mouse, click, scroll or key activity.",
            discussion: """
                Works from the recorded cursor.jsonl only (no audio or picture analysis), so it needs a project made \
                with `laochen record start`. A stretch is idle when there is no input for longer than --min-duration \
                (default 2 s); the 0.25 s next to real input stays at normal speed. Speed-up (default, 8x) keeps the \
                footage; cut removes it and closes the gap. The whole run is ONE undo step. \
                Use --list to see what would change without changing anything. \
                With <start> <end> only that range is looked at (timeline time, or source time with --source).
                """
        )
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Optional range: <start> <end>.") var range: [String] = []
        @Option(name: .long, help: "speed-up (default) or cut.") var mode: String?
        @Option(name: .long, help: "Shortest input-free stretch that counts as idle, in seconds (default 2).") var minDuration: Double?
        @Option(name: .long, help: "Speed for speed-up mode (default 8).") var factor: Double?
        @Option(name: .long, help: "Seconds kept at normal speed next to input (default 0.25).") var padding: Double?
        @Flag(name: .long, help: "List the idle stretches and what they would save; change nothing.") var list = false
        @Flag(name: .long, help: "The range times are source times.") var source = false

        func request() throws -> (method: String, params: JSONValue) {
            guard range.isEmpty || range.count == 2 else {
                throw CLIFailure(code: "missing_argument", message: "Give both <start> and <end>, or neither.")
            }
            var params: [String: JSONValue] = ["list": .bool(list)]
            if range.count == 2 {
                params["start"] = .number(try parseTime(range[0], name: "start"))
                params["end"] = .number(try parseTime(range[1], name: "end"))
                if source { params["source"] = true }
            }
            if let mode { params["mode"] = .string(mode) }
            if let minDuration { params["minDuration"] = .number(minDuration) }
            if let factor { params["factor"] = .number(factor) }
            if let padding { params["padding"] = .number(padding) }
            return ("edit.idle", .object(params))
        }
    }
}

struct ZoomCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "zoom",
        abstract: "Zoom segments. They are anchored to source time, so cuts and speed changes do not move them.",
        discussion: "Centers are normalized: 0,0 is the top-left of the screen and 1,1 the bottom-right. Segments may not overlap.",
        subcommands: [List.self, Add.self, Update.self, Remove.self, Regenerate.self]
    )

    struct List: HostCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "List zoom segments with source and timeline times.")
        @OptionGroup var global: GlobalOptions
        func request() throws -> (method: String, params: JSONValue) { ("zoom.list", [:]) }
    }

    struct Add: HostCommand {
        static let configuration = CommandConfiguration(commandName: "add", abstract: "Add a zoom segment.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Segment start.") var start: String
        @Argument(help: "Segment end.") var end: String
        @Option(name: .long, help: "Zoom center as x,y between 0 and 1.") var at: String
        @Option(name: .long, help: "Zoom scale, 1 to 8.") var scale: Double
        @Option(name: .long, help: "Easing: linear, in, out, inOut (default).") var ease: String?
        @Flag(name: .long, help: "The times are source times.") var source = false
        func request() throws -> (method: String, params: JSONValue) {
            let s = try parseTime(start, name: "start"), e = try parseTime(end, name: "end")
            return ("apply", ["label": .string("zoom add \(start) \(end)"),
                              "ops": [op("zoom.add", ["start": s.json, "end": e.json, "at": .array(try parsePoint(at)),
                                                      "scale": scale.json, "ease": ease.json, "source": source ? true : nil])]])
        }
    }

    struct Update: HostCommand {
        static let configuration = CommandConfiguration(commandName: "update", abstract: "Change fields of a zoom segment.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Zoom id, see `laochen zoom list`.") var id: String
        @Option(name: .long, help: "New start.") var start: String?
        @Option(name: .long, help: "New end.") var end: String?
        @Option(name: .long, help: "New center x,y.") var at: String?
        @Option(name: .long, help: "New scale.") var scale: Double?
        @Option(name: .long, help: "New easing.") var ease: String?
        @Option(name: .long, help: "Tracking mode: auto or manual.") var origin: String?
        @Flag(name: .long, help: "The times are source times.") var source = false
        func request() throws -> (method: String, params: JSONValue) {
            ("apply", ["label": .string("zoom update \(id)"),
                       "ops": [op("zoom.update", [
                           "id": .string(id),
                           "start": try start.map { try parseTime($0, name: "start") }.json,
                           "end": try end.map { try parseTime($0, name: "end") }.json,
                           "at": try at.map { JSONValue.array(try parsePoint($0)) },
                           "scale": scale.json, "ease": ease.json, "origin": origin.json, "source": source ? true : nil])]])
        }
    }

    struct Remove: HostCommand {
        static let configuration = CommandConfiguration(commandName: "remove", abstract: "Remove a zoom segment.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Zoom id.") var id: String
        func request() throws -> (method: String, params: JSONValue) {
            ("apply", ["label": .string("zoom remove \(id)"), "ops": [op("zoom.remove", ["id": .string(id)])]])
        }
    }

    struct Regenerate: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "regenerate",
            abstract: "Regenerate the automatic zooms from clicks and typing.",
            discussion: """
                Replaces only zooms with origin "auto"; manual zooms are never changed and never overlapped. \
                Clicks and typing bursts that are close in time (1.5 s) and space are merged into one zoom: it starts \
                0.4 s before the first action, lasts at least 1.2 s, is centered on the activity and scales to about 2x. \
                With <start> <end> only auto zooms in that range are replaced (timeline time, or source time with --source). \
                One undo step. Needs cursor data from `laochen record start`.
                """
        )
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Optional range: <start> <end>.") var range: [String] = []
        @Option(name: .long, help: "Preferred zoom scale (default 2).") var scale: Double?
        @Option(name: .long, help: "Seconds before the first action (default 0.4).") var preRoll: Double?
        @Option(name: .long, help: "Seconds after the last action (default 0.8).") var postRoll: Double?
        @Option(name: .long, help: "Shortest zoom in seconds (default 1.2).") var minDuration: Double?
        @Option(name: .long, help: "Merge actions closer than this many seconds (default 1.5).") var mergeGap: Double?
        @Flag(name: .long, help: "The range times are source times.") var source = false

        func request() throws -> (method: String, params: JSONValue) {
            guard range.isEmpty || range.count == 2 else {
                throw CLIFailure(code: "missing_argument", message: "Give both <start> and <end>, or neither.")
            }
            var params: [String: JSONValue] = [:]
            if range.count == 2 {
                params["start"] = .number(try parseTime(range[0], name: "start"))
                params["end"] = .number(try parseTime(range[1], name: "end"))
                if source { params["source"] = true }
            }
            var tuning: [String: JSONValue] = [:]
            if let scale { tuning["scale"] = .number(scale) }
            if let preRoll { tuning["preRoll"] = .number(preRoll) }
            if let postRoll { tuning["postRoll"] = .number(postRoll) }
            if let minDuration { tuning["minDuration"] = .number(minDuration) }
            if let mergeGap { tuning["mergeGap"] = .number(mergeGap) }
            if !tuning.isEmpty { params["params"] = .object(tuning) }
            return ("zoom.regenerate", .object(params))
        }
    }
}

struct TiltCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "tilt",
        abstract: "3D motion (tilt) segments of the screen card, anchored to source time.",
        discussion: "Rotations are degrees (within +/-60). Perspective is 0 to 1, scale is 0.4 to 4.0, offsetX/offsetY are -1 to 1. Segments may not overlap.",
        subcommands: [List.self, Add.self, Update.self, Remove.self]
    )

    struct List: HostCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "List 3D tilt segments.")
        @OptionGroup var global: GlobalOptions
        func request() throws -> (method: String, params: JSONValue) { ("tilt.list", [:]) }
    }

    struct Add: HostCommand {
        static let configuration = CommandConfiguration(commandName: "add", abstract: "Add a 3D tilt segment.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Segment start.") var start: String
        @Argument(help: "Segment end.") var end: String
        @Option(name: .long, help: "Rotation around X in degrees (default 0).") var rotateX: Double?
        @Option(name: .long, help: "Rotation around Y in degrees (default 0).") var rotateY: Double?
        @Option(name: .long, help: "Rotation around Z in degrees (default 0).") var rotateZ: Double?
        @Option(name: .long, help: "Perspective 0 to 1 (default 0.5).") var perspective: Double?
        @Option(name: .long, help: "Scale 0.4 to 4.0 (default 1.0).") var scale: Double?
        @Option(name: .long, help: "Horizontal plane offset -1 to 1 (default 0).") var offsetX: Double?
        @Option(name: .long, help: "Vertical plane offset -1 to 1 (default 0).") var offsetY: Double?
        @Option(name: .long, help: "Easing: linear, in, out, inOut (default).") var ease: String?
        @Flag(name: .long, help: "The times are source times.") var source = false
        func request() throws -> (method: String, params: JSONValue) {
            let s = try parseTime(start, name: "start"), e = try parseTime(end, name: "end")
            return ("apply", ["label": .string("tilt add \(start) \(end)"),
                              "ops": [op("tilt.add", ["start": s.json, "end": e.json,
                                                      "rotateX": rotateX.json, "rotateY": rotateY.json, "rotateZ": rotateZ.json,
                                                      "perspective": perspective.json, "scale": scale.json,
                                                      "offsetX": offsetX.json, "offsetY": offsetY.json,
                                                      "ease": ease.json, "source": source ? true : nil])]])
        }
    }

    struct Update: HostCommand {
        static let configuration = CommandConfiguration(commandName: "update", abstract: "Change fields of a 3D tilt segment.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Tilt id.") var id: String
        @Option(name: .long, help: "New start.") var start: String?
        @Option(name: .long, help: "New end.") var end: String?
        @Option(name: .long, help: "Rotation around X.") var rotateX: Double?
        @Option(name: .long, help: "Rotation around Y.") var rotateY: Double?
        @Option(name: .long, help: "Rotation around Z.") var rotateZ: Double?
        @Option(name: .long, help: "Perspective 0 to 1.") var perspective: Double?
        @Option(name: .long, help: "Scale 0.4 to 4.0.") var scale: Double?
        @Option(name: .long, help: "Horizontal plane offset -1 to 1.") var offsetX: Double?
        @Option(name: .long, help: "Vertical plane offset -1 to 1.") var offsetY: Double?
        @Option(name: .long, help: "Easing.") var ease: String?
        @Flag(name: .long, help: "The times are source times.") var source = false
        func request() throws -> (method: String, params: JSONValue) {
            ("apply", ["label": .string("tilt update \(id)"),
                       "ops": [op("tilt.update", ["id": .string(id),
                                                  "start": try start.map { try parseTime($0, name: "start") }.json,
                                                  "end": try end.map { try parseTime($0, name: "end") }.json,
                                                  "rotateX": rotateX.json, "rotateY": rotateY.json, "rotateZ": rotateZ.json,
                                                  "perspective": perspective.json, "scale": scale.json,
                                                  "offsetX": offsetX.json, "offsetY": offsetY.json,
                                                  "ease": ease.json, "source": source ? true : nil])]])
        }
    }

    struct Remove: HostCommand {
        static let configuration = CommandConfiguration(commandName: "remove", abstract: "Remove a 3D tilt segment.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Tilt id.") var id: String
        func request() throws -> (method: String, params: JSONValue) {
            ("apply", ["label": .string("tilt remove \(id)"), "ops": [op("tilt.remove", ["id": .string(id)])]])
        }
    }
}
