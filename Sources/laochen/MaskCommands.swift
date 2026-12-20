import ArgumentParser
import Foundation
import LaochenIPC

struct MaskCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mask",
        abstract: "Privacy masks (mosaic or blur) anchored to screen content and source time.",
        discussion: """
            Rectangles are normalized: x,y,w,h in 0...1 (origin top-left of the screen). \
            Masks are applied BEFORE zoom and 3D tilt, so they stay locked onto the UI element they hide. \
            Multiple masks may overlap in time.
            """,
        subcommands: [List.self, Add.self, Update.self, Remove.self]
    )

    struct List: HostCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "List privacy masks with source and timeline times.")
        @OptionGroup var global: GlobalOptions
        func request() throws -> (method: String, params: JSONValue) { ("mask.list", [:]) }
    }

    struct Add: HostCommand {
        static let configuration = CommandConfiguration(commandName: "add", abstract: "Add a privacy mask.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Mask start.") var start: String
        @Argument(help: "Mask end.") var end: String
        @Option(name: .long, help: "Normalized screen rectangle as x,y,w,h (0...1).") var rect: String
        @Option(name: .long, help: "End rectangle as x,y,w,h (0...1) for smooth start-to-end tracking.") var endRect: String?
        @Option(name: .long, help: "JSON array of keyframes: [{\"time\":1.0,\"rect\":[x,y,w,h]},...].") var keyframes: String?
        @Option(name: .long, help: "Style: blur (default) or mosaic.") var style: String?
        @Option(name: .long, help: "Strength from 0.05 to 1.0 (default 0.5).") var intensity: Double?
        @Flag(name: .long, help: "The times are source times.") var source = false
        func request() throws -> (method: String, params: JSONValue) {
            let s = try parseTime(start, name: "start"), e = try parseTime(end, name: "end")
            return ("apply", ["label": .string("mask add \(start) \(end)"),
                              "ops": [op("mask.add", [
                                  "start": s.json,
                                  "end": e.json,
                                  "rect": .array(try parseMaskRect(rect)),
                                  "endRect": try endRect.map { JSONValue.array(try parseMaskRect($0)) },
                                  "keyframes": try keyframes.map { try parseMaskKeyframes($0) },
                                  "style": style.json,
                                  "intensity": intensity.json,
                                  "source": source ? true : nil,
                              ])]])
        }
    }

    struct Update: HostCommand {
        static let configuration = CommandConfiguration(commandName: "update", abstract: "Change fields of a privacy mask.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Mask id, see `laochen mask list`.") var id: String
        @Option(name: .long, help: "New start.") var start: String?
        @Option(name: .long, help: "New end.") var end: String?
        @Option(name: .long, help: "New normalized rectangle as x,y,w,h (0...1).") var rect: String?
        @Option(name: .long, help: "End rectangle as x,y,w,h (0...1) for smooth start-to-end tracking.") var endRect: String?
        @Option(name: .long, help: "JSON array of keyframes: [{\"time\":1.0,\"rect\":[x,y,w,h]},...].") var keyframes: String?
        @Flag(name: .long, help: "Remove all keyframes and revert to static rect.") var clearKeyframes = false
        @Option(name: .long, help: "New style: mosaic or blur.") var style: String?
        @Option(name: .long, help: "New strength from 0.05 to 1.0.") var intensity: Double?
        @Flag(name: .long, help: "The times are source times.") var source = false
        func request() throws -> (method: String, params: JSONValue) {
            ("apply", ["label": .string("mask update \(id)"),
                       "ops": [op("mask.update", [
                           "id": .string(id),
                           "start": try start.map { try parseTime($0, name: "start") }.json,
                           "end": try end.map { try parseTime($0, name: "end") }.json,
                           "rect": try rect.map { JSONValue.array(try parseMaskRect($0)) },
                           "endRect": try endRect.map { JSONValue.array(try parseMaskRect($0)) },
                           "keyframes": try keyframes.map { try parseMaskKeyframes($0) },
                           "clearKeyframes": clearKeyframes ? true : nil,
                           "style": style.json,
                           "intensity": intensity.json,
                           "source": source ? true : nil,
                       ])]])
        }
    }

    struct Remove: HostCommand {
        static let configuration = CommandConfiguration(commandName: "remove", abstract: "Remove a privacy mask.")
        @OptionGroup var global: GlobalOptions
        @Argument(help: "Mask id.") var id: String
        func request() throws -> (method: String, params: JSONValue) {
            ("apply", ["label": .string("mask remove \(id)"), "ops": [op("mask.remove", ["id": .string(id)])]])
        }
    }
}

func parseMaskKeyframes(_ text: String) throws -> JSONValue {
    let data = Data(text.utf8)
    let value: JSONValue
    do {
        value = try JSONDecoder().decode(JSONValue.self, from: data)
    } catch {
        throw CLIFailure(code: "invalid_value", message: "Cannot parse --keyframes as JSON.",
                         hint: #"Example: --keyframes '[{"time":1.0,"rect":[0.1,0.1,0.2,0.1]},{"time":3.0,"rect":[0.5,0.4,0.2,0.1]}]'"#)
    }
    guard value.arrayValue != nil else {
        throw CLIFailure(code: "invalid_value", message: "--keyframes must be a JSON array.",
                         hint: #"Example: --keyframes '[{"time":1.0,"rect":[0.1,0.1,0.2,0.1]}]'"#)
    }
    return value
}

func parseMaskRect(_ text: String) throws -> [JSONValue] {
    let parts = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    guard parts.count == 4 else {
        throw CLIFailure(code: "invalid_value", message: "Cannot read \"\(text)\" as x,y,w,h.",
                         hint: "Example: --rect 0.1,0.2,0.3,0.1 (normalized 0...1).")
    }
    var values: [JSONValue] = []
    for p in parts {
        guard let v = Double(p), v.isFinite else {
            throw CLIFailure(code: "invalid_value", message: "Cannot read \"\(p)\" as a number in --rect \(text).",
                             hint: "Example: --rect 0.1,0.2,0.3,0.1 (normalized 0...1).")
        }
        values.append(.number(v))
    }
    return values
}
