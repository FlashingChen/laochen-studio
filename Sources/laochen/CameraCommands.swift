import ArgumentParser
import Foundation
import LaochenIPC

struct CameraCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "camera",
        abstract: "The webcam track: when it is full, when it is hidden, and where the small window sits.",
        discussion: """
            Outside every segment the camera is a small rounded window; in 3:4 it sits above the screen card by default. \
            A "full" segment grows the window into the whole picture while the screen card fades out (a smooth move of \
            about 0.6 s at each end); "hidden" fades the window out and keeps the card. Segments are anchored to source \
            time like zooms, may not overlap and are at least 0.2 s long. Window position and size are stored per \
            aspect (--aspect). Only projects recorded with a camera have this track.
            """,
        subcommands: [List.self, Add.self, Update.self, Remove.self, Setter.self]
    )

    struct List: HostCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "List camera segments (source and timeline times), layouts and look.")
        @OptionGroup var global: GlobalOptions
        func request() throws -> (method: String, params: JSONValue) { ("camera.list", [:]) }
    }

    struct Add: HostCommand {
        static let configuration = CommandConfiguration(commandName: "add", abstract: "Add a camera segment (full by default).")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Segment start.") var start: String
        @Argument(help: "Segment end.") var end: String
        @Option(name: .long, help: "full (default) or hidden.") var mode: String?
        @Flag(name: .long, help: "The times are source times.") var source = false
        func request() throws -> (method: String, params: JSONValue) {
            let s = try parseTime(start, name: "start"), e = try parseTime(end, name: "end")
            return ("apply", ["label": .string("camera add \(start) \(end)"),
                              "ops": [op("camera.add", ["start": s.json, "end": e.json, "mode": mode.json, "source": source ? true : nil])]])
        }
    }

    struct Update: HostCommand {
        static let configuration = CommandConfiguration(commandName: "update", abstract: "Change a camera segment.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Segment id, see `laochen camera list`.") var id: String
        @Option(name: .long, help: "New start.") var start: String?
        @Option(name: .long, help: "New end.") var end: String?
        @Option(name: .long, help: "full or hidden.") var mode: String?
        @Flag(name: .long, help: "The times are source times.") var source = false
        func request() throws -> (method: String, params: JSONValue) {
            ("apply", ["label": .string("camera update \(id)"),
                       "ops": [op("camera.update", [
                           "id": .string(id),
                           "start": try start.map { try parseTime($0, name: "start") }.json,
                           "end": try end.map { try parseTime($0, name: "end") }.json,
                           "mode": mode.json, "source": source ? true : nil])]])
        }
    }

    struct Remove: HostCommand {
        static let configuration = CommandConfiguration(commandName: "remove", abstract: "Remove a camera segment.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Segment id.") var id: String
        func request() throws -> (method: String, params: JSONValue) {
            ("apply", ["label": .string("camera remove \(id)"), "ops": [op("camera.remove", ["id": .string(id)])]])
        }
    }

    struct Setter: HostCommand {
        static let configuration = CommandConfiguration(
            commandName: "set",
            abstract: "Place the small window (per aspect) and set how the camera looks.",
            discussion: "--at, --size and --focus are stored for --aspect (default: the project's current aspect); --mirror, --roundness, --border and --shrink-on-zoom apply to every aspect. One undo step."
        )
        @OptionGroup var global: GlobalOptions
        @Option(name: .long, help: "Window center as x,y between 0 and 1 of the canvas.") var at: String?
        @Option(name: .long, help: "Window side as a fraction of the canvas short side, 0.1 to 0.6 (default 0.27).") var size: Double?
        @Option(name: .long, help: "The point x,y of the camera picture kept in the middle when it is cropped (default 0.5,0.5).") var focus: String?
        @Option(name: .long, help: "The aspect these belong to: 16:9, 4:3, 1:1, 3:4 or 9:16. Default: the project's current aspect.") var aspect: String?
        @Flag(name: .long, inversion: .prefixedNo, help: "Mirror the picture, like a mirror.") var mirror: Bool?
        @Option(name: .long, help: "Window corner radius divided by its side, 0 to 0.5 (0.5 is a circle; default 0.34).") var roundness: Double?
        @Flag(name: .long, inversion: .prefixedNo, help: "Draw a subtle glass border around the small webcam window.") var border: Bool?
        @Flag(name: .long, inversion: .prefixedNo, help: "Shrink the small webcam window automatically while zoomed in.") var shrinkOnZoom: Bool?
        @Flag(name: .long, help: "Forget the aspect's window position, size and focus (back to the default place).") var reset = false

        func request() throws -> (method: String, params: JSONValue) {
            ("apply", ["label": "camera set",
                       "ops": [op("camera.set", [
                           "aspect": aspect.json,
                           "center": try at.map { JSONValue.array(try parsePoint($0)) },
                           "size": size.json,
                           "focus": try focus.map { JSONValue.array(try parsePoint($0)) },
                           "reset": reset ? true : nil,
                           "mirror": mirror.json, "roundness": roundness.json,
                           "border": border.json, "shrinkOnZoom": shrinkOnZoom.json])]])
        }
    }
}
