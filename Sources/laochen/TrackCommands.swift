import ArgumentParser
import Foundation
import LaochenIPC

struct TrackCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "track",
        abstract: "Replace or revert the fixed core media tracks (screen, camera, mic, system).",
        discussion: """
            Laochen Studio keeps a fixed three-track model (Screen, Camera, Audio: mic/system). \
            Each track supports whole-track (--all) or time-range (--start/--end) replacement from \
            another .laochen package or a standalone media file (.mov/.mp4/.wav/.m4a/.mp3). \
            Imported files are cloned into the package's media/ pool so edits never depend on external paths.
            """,
        subcommands: [List.self, Replace.self, Revert.self, Clear.self]
    )

    struct List: HostCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "List core tracks, imported media assets, and active overrides.")
        @OptionGroup var global: GlobalOptions
        @Option(name: .long, help: "Filter to one track: screen, camera, mic, or system.") var track: String?
        func request() throws -> (method: String, params: JSONValue) {
            ("track.list", track.map { ["track": .string($0)] } ?? [:])
        }
    }

    struct Replace: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "replace",
            abstract: "Replace a core track (whole track or time range) from a media file or .laochen package."
        )
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Track to replace: screen, camera, mic, or system.") var track: String
        @Option(name: .long, help: "Source media file (.mov/.mp4/.wav/.m4a/.mp3) or .laochen package path.") var from: String
        @Option(name: .long, help: "Slot start time (seconds or mm:ss.ms). Omit with --end for whole track.") var start: String?
        @Option(name: .long, help: "Slot end time (seconds or mm:ss.ms).") var end: String?
        @Flag(name: .long, help: "Replace the entire track (0...sourceDuration).") var all = false
        @Flag(name: .long, help: "Interpret --start/--end as source times instead of timeline times.") var source = false
        @Option(name: .long, help: "Subrange start inside the imported source (seconds).") var fromStart: String?
        @Option(name: .long, help: "Subrange end inside the imported source (seconds).") var fromEnd: String?
        @Option(name: .long, help: "Fit mode: speed (default), trim, or hold.") var fit: String?
        @Flag(name: .long, help: "Regenerate auto-zooms in the replaced screen range using the new cursor track.") var regenerateZoom = false

        func request() throws -> (method: String, params: JSONValue) {
            if all && (start != nil || end != nil) {
                throw CLIFailure(code: "invalid_value", message: "Use either --all or --start/--end, not both.")
            }
            let s = try start.map { try parseTime($0, name: "start") }
            let e = try end.map { try parseTime($0, name: "end") }
            let fs = try fromStart.map { try parseTime($0, name: "from-start") }
            let fe = try fromEnd.map { try parseTime($0, name: "from-end") }
            let absFrom = URL(fileURLWithPath: from).standardizedFileURL.path
            var params: [String: JSONValue] = [
                "track": .string(track),
                "from": .string(absFrom),
            ]
            if let s { params["start"] = .number(s) }
            if let e { params["end"] = .number(e) }
            if all { params["all"] = .bool(true) }
            if source { params["source"] = .bool(true) }
            if let fs { params["fromStart"] = .number(fs) }
            if let fe { params["fromEnd"] = .number(fe) }
            if let fit { params["fit"] = .string(fit) }
            if regenerateZoom { params["regenerateZoom"] = .bool(true) }
            return ("track.replace", .object(params))
        }
    }

    struct Revert: HostCommand {
        static let configuration = CommandConfiguration(commandName: "revert", abstract: "Revert a single track override by id.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Override id (e.g. ov1), see `laochen track list`.") var id: String
        func request() throws -> (method: String, params: JSONValue) {
            ("track.revert", ["id": .string(id)])
        }
    }

    struct Clear: HostCommand {
        static let configuration = CommandConfiguration(commandName: "clear", abstract: "Clear all replacement overrides on a track.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Track to clear: screen, camera, mic, or system.") var track: String
        func request() throws -> (method: String, params: JSONValue) {
            ("track.clear", ["track": .string(track)])
        }
    }
}
