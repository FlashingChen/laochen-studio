import ArgumentParser
import Darwin
import Foundation
import LaochenIPC

// MARK: - Errors and global options

/// A failure detected by the CLI itself, reported in the same shape as host errors.
struct CLIFailure: Error {
    var code: String
    var message: String
    var hint: String?
}

struct GlobalOptions: ParsableArguments {
    @Flag(name: .long, help: "Print machine-readable JSON: {\"ok\": true, \"result\": ...} or {\"ok\": false, \"error\": {code, message, hint}}.")
    var json = false

    @Option(name: .long, help: "Project package to act on (Name.laochen). Default: the project currently open in the app.")
    var project: String?

    /// `--project`, else `LAOCHEN_PROJECT` (the in-app assistant sets it so its agent edits the right package).
    var projectPath: String? {
        if let project { return absolutePath(project) }
        if let env = ProcessInfo.processInfo.environment["LAOCHEN_PROJECT"], !env.isEmpty { return absolutePath(env) }
        return nil
    }
}

func absolutePath(_ path: String) -> String {
    let expanded = (path as NSString).expandingTildeInPath
    let url = expanded.hasPrefix("/")
        ? URL(fileURLWithPath: expanded)
        : URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(expanded)
    return url.standardizedFileURL.path
}

// MARK: - Argument parsing helpers

/// Accepts seconds (`12.5`) or `mm:ss.ms` / `h:mm:ss.ms`.
func parseTime(_ text: String, name: String = "time") throws -> Double {
    let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
    guard (1...3).contains(parts.count) else { throw invalidTime(text, name) }
    var total = 0.0
    for (index, part) in parts.enumerated() {
        guard let v = Double(part), v.isFinite, v >= 0, !part.hasPrefix("+") else { throw invalidTime(text, name) }
        let isLast = index == parts.count - 1
        if !isLast && part.contains(".") { throw invalidTime(text, name) }
        total = total * 60 + v
    }
    return total
}

private func invalidTime(_ text: String, _ name: String) -> CLIFailure {
    CLIFailure(code: "invalid_time", message: "Cannot read \(name) \"\(text)\" as a time.",
               hint: "Use seconds such as 12.5, or mm:ss.ms such as 1:02.5.")
}

func parsePoint(_ text: String) throws -> [JSONValue] {
    let parts = text.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
    guard parts.count == 2, let x = parts[0], let y = parts[1] else {
        throw CLIFailure(code: "invalid_value", message: "Cannot read \"\(text)\" as x,y.",
                         hint: "Use normalized coordinates between 0 and 1, for example --at 0.5,0.3.")
    }
    return [.number(x), .number(y)]
}

/// Builds an op object, dropping nil fields.
func op(_ name: String, _ fields: [String: JSONValue?]) -> JSONValue {
    var object: [String: JSONValue] = ["op": .string(name)]
    for (k, v) in fields { if let v { object[k] = v } }
    return .object(object)
}

private func readJSONValue(from file: String) throws -> (JSONValue, String) {
    let data: Data
    let sourceLabel: String
    if file == "-" {
        do { data = (try FileHandle.standardInput.readToEnd()) ?? Data() }
        catch { throw CLIFailure(code: "invalid_file", message: "Cannot read stdin: \(error.localizedDescription)") }
        sourceLabel = "stdin"
    } else {
        let path = absolutePath(file)
        guard let fileData = FileManager.default.contents(atPath: path) else {
            throw CLIFailure(code: "invalid_file", message: "Cannot read \(path).")
        }
        data = fileData
        sourceLabel = file
    }
    let value: JSONValue
    do { value = try JSONDecoder().decode(JSONValue.self, from: data) }
    catch { throw CLIFailure(code: "invalid_file", message: "\(sourceLabel) is not valid JSON: \(error.localizedDescription)") }
    return (value, sourceLabel)
}

/// Reads a JSON batch object (`{"ops": [...]}`) or bare ops array (`[...]`) from a file path or `-` (stdin).
func readBatchJSON(from file: String) throws -> [String: JSONValue] {
    let (value, sourceLabel) = try readJSONValue(from: file)
    switch value {
    case .array: return ["ops": value]
    case .object(let o): return o
    default: throw CLIFailure(code: "invalid_file", message: "\(sourceLabel) must contain an object with \"ops\" or an array of ops.")
    }
}

/// Reads an `act run` script (`{"steps": [...]}` or bare `[...]`) from a file path or `-` (stdin).
func readActionScriptJSON(from file: String) throws -> [String: JSONValue] {
    let (value, sourceLabel) = try readJSONValue(from: file)
    switch value {
    case .array: return ["steps": value]
    case .object(let o): return o
    default: throw CLIFailure(code: "invalid_file", message: "\(sourceLabel) must contain an object with \"steps\" or an array of steps.")
    }
}

extension Optional where Wrapped == Double {
    var json: JSONValue? { map(JSONValue.number) }
}

extension Optional where Wrapped == String {
    var json: JSONValue? { map(JSONValue.string) }
}

extension Optional where Wrapped == Bool {
    var json: JSONValue? { map(JSONValue.bool) }
}

// MARK: - Running a command against the host

protocol HostCommand: ParsableCommand {
    var global: GlobalOptions { get }
    /// Socket timeout in seconds for this command. Defaults to 120s.
    var timeout: TimeInterval { get }
    /// The IPC method and params this command sends.
    func request() throws -> (method: String, params: JSONValue)
}

extension HostCommand {
    var timeout: TimeInterval { 120 }
    func run() throws {
        try execute(global, timeout: timeout) { try request() }
    }
}

/// Sends one command and prints the outcome. Throws `ExitCode.failure` after printing an error.
func execute(_ global: GlobalOptions, timeout: TimeInterval = 120, build: () throws -> (method: String, params: JSONValue)) throws {
    do {
        let (method, params) = try build()
        try HostLauncher.ensureRunning()
        let response = try IPCClient.send(IPCRequest(method: method, project: global.projectPath, params: params,
                                                          author: ProcessInfo.processInfo.environment["LAOCHEN_AUTHOR"]),
                                          timeout: timeout)
        if let result = response.result, response.ok {
            Output.success(result, json: global.json)
        } else {
            throw CLIFailure(code: response.error?.code ?? "internal_error",
                             message: response.error?.message ?? "The host returned no result.", hint: response.error?.hint)
        }
    } catch let e as CLIFailure {
        Output.failure(e, json: global.json)
        throw ExitCode.failure
    } catch let e as IPCTransportError {
        Output.failure(CLIFailure(code: "host_unavailable", message: e.description,
                                  hint: "Run `laochen app start`, or check ~/Library/Application Support/LaochenStudio/host.log."),
                       json: global.json)
        throw ExitCode.failure
    }
}

func notImplemented(_ global: GlobalOptions, _ feature: String, milestone: String) throws {
    Output.failure(CLIFailure(code: "not_implemented", message: "\(feature) is not implemented yet.",
                              hint: "It arrives in \(milestone)."), json: global.json)
    throw ExitCode.failure
}

// MARK: - Output

enum Output {
    static func success(_ result: JSONValue, json: Bool) {
        if json {
            print(JSONValue.object(["ok": true, "result": result]).jsonString(pretty: true))
        } else {
            print(Human.render(result))
        }
    }

    static func failure(_ e: CLIFailure, json: Bool) {
        if json {
            var err: [String: JSONValue] = ["code": .string(e.code), "message": .string(e.message)]
            err["hint"] = e.hint.map(JSONValue.string) ?? .null
            print(JSONValue.object(["ok": false, "error": .object(err)]).jsonString(pretty: true))
        } else {
            var text = "error [\(e.code)]: \(e.message)"
            if let hint = e.hint { text += "\nhint: \(hint)" }
            FileHandle.standardError.write(Data((text + "\n").utf8))
        }
    }
}

/// Plain-text rendering of any result.
enum Human {
    static func render(_ value: JSONValue, indent: Int = 0) -> String {
        guard case .object(let object) = value else { return scalar(value) }
        let pad = String(repeating: " ", count: indent)
        return ordered(object.keys).map { key -> String in
            let v = object[key]!
            switch v {
            case .object(let inner) where !inner.isEmpty:
                return "\(pad)\(key):\n" + render(v, indent: indent + 2)
            case .array(let items) where items.contains(where: { $0.objectValue != nil }):
                let lines = items.map { item -> String in
                    guard case .object(let o) = item else { return "\(pad)  - \(scalar(item))" }
                    return "\(pad)  - " + ordered(o.keys).map { "\($0)=\(scalar(o[$0]!))" }.joined(separator: " ")
                }
                return "\(pad)\(key):\n" + lines.joined(separator: "\n")
            case .array(let items) where items.isEmpty:
                return "\(pad)\(key): (none)"
            default:
                return "\(pad)\(key): \(scalar(v))"
            }
        }.joined(separator: "\n")
    }

    private static let leading = ["id", "name", "label", "clipId", "op"]

    private static func ordered(_ keys: Dictionary<String, JSONValue>.Keys) -> [String] {
        keys.sorted { a, b in
            let ia = leading.firstIndex(of: a) ?? leading.count, ib = leading.firstIndex(of: b) ?? leading.count
            return ia != ib ? ia < ib : a < b
        }
    }

    static func scalar(_ v: JSONValue) -> String {
        switch v {
        case .null: return "-"
        case .bool(let b): return b ? "true" : "false"
        case .string(let s): return s
        case .number(let n):
            if n == n.rounded(), abs(n) < 1e12 { return String(Int64(n)) }
            var s = String(format: "%.4f", n)
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
            return s
        case .array(let items): return items.map(scalar).joined(separator: ", ")
        case .object: return v.jsonString()
        }
    }
}

// MARK: - Finding and starting the host

enum HostLauncher {
    static let readyTimeout: TimeInterval = 20

    private static var cliDirectory: URL? {
        Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
    }

    /// Where the host lives: `LAOCHEN_HOST`, else next to this executable (app bundle, then plain build product).
    private static func locate() -> URL? {
        let fm = FileManager.default
        if let env = ProcessInfo.processInfo.environment["LAOCHEN_HOST"], fm.fileExists(atPath: env) {
            return URL(fileURLWithPath: env)
        }
        guard let dir = cliDirectory else { return nil }
        for name in ["LaochenStudio.app", "LaochenStudio"] {
            let candidate = dir.appendingPathComponent(name)
            if fm.fileExists(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    static func ensureRunning() throws {
        if IPCClient.isServing() { return }
        try start()
    }

    static func start() throws {
        guard let host = locate() else {
            throw CLIFailure(code: "host_not_found", message: "Could not find LaochenStudio next to the laochen executable.",
                             hint: "Run scripts/build-app.sh, or set LAOCHEN_HOST to the app or executable path.")
        }
        try FileManager.default.createDirectory(at: IPCPaths.supportDirectory, withIntermediateDirectories: true)
        let customSupport = ProcessInfo.processInfo.environment["LAOCHEN_SUPPORT_DIR"] != nil
        if host.pathExtension == "app" && !customSupport {
            // --background keeps the app windowless (accessory) until a person opens it.
            try run("/usr/bin/open", ["-g", "-a", host.path, "--args", "--background"])
        } else {
            let executable = host.pathExtension == "app"
                ? host.appendingPathComponent("Contents/MacOS/LaochenStudio") : host
            try spawnDetached(executable.path)
        }
        let deadline = Date().addingTimeInterval(readyTimeout)
        while Date() < deadline {
            if IPCClient.isServing() { return }
            usleep(100_000)
        }
        throw CLIFailure(code: "host_start_timeout", message: "The host did not become ready within \(Int(readyTimeout)) seconds.",
                         hint: "See \(IPCPaths.hostLogURL.path).")
    }

    private static func run(_ path: String, _ arguments: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        do { try p.run() } catch {
            throw CLIFailure(code: "host_start_failed", message: "Could not run \(path): \(error.localizedDescription)")
        }
        p.waitUntilExit()
    }

    /// Starts the host in its own session so it outlives this process and its terminal.
    private static func spawnDetached(_ path: String) throws {
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(0x0400)) // POSIX_SPAWN_SETSID
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, IPCPaths.hostLogURL.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)
        var pid: pid_t = 0
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup(path), strdup("--background"), nil]
        let envp: [UnsafeMutablePointer<CChar>?] = ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        let rc = posix_spawn(&pid, path, &actions, &attr, argv, envp)
        guard rc == 0 else {
            throw CLIFailure(code: "host_start_failed", message: "Could not start \(path): \(String(cString: strerror(rc)))")
        }
    }
}

extension Double {
    var json: JSONValue { .number(self) }
}
