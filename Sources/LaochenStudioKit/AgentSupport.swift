import Foundation

// MARK: - Which agents exist

enum AgentKind: String, CaseIterable, Identifiable, Sendable {
    case claude, codex, antigravity

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        }
    }

    /// Executable names to look for, in order of preference.
    var executableNames: [String] {
        switch self {
        case .claude: ["claude"]
        case .codex: ["codex"]
        case .antigravity: ["agy", "antigravity"]
        }
    }
}

/// Finds agent CLIs on PATH and in the places installers put them. The file system is injected for tests.
struct AgentDetector {
    var path: String
    var home: String
    var isExecutable: (String) -> Bool
    var listDirectory: (String) -> [String]

    init(path: String = ProcessInfo.processInfo.environment["PATH"] ?? "",
         home: String = NSHomeDirectory(),
         isExecutable: @escaping (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
         listDirectory: @escaping (String) -> [String] = { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }) {
        self.path = path; self.home = home; self.isExecutable = isExecutable; self.listDirectory = listDirectory
    }

    /// PATH first, then the usual install locations. Later duplicates are dropped.
    var searchDirectories: [String] {
        var dirs = path.split(separator: ":").map(String.init)
        dirs += ["\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin",
                 "\(home)/.npm-global/bin", "\(home)/.npm/bin", "\(home)/.volta/bin", "\(home)/.bun/bin", "\(home)/.cargo/bin"]
        let nvm = "\(home)/.nvm/versions/node"
        dirs += listDirectory(nvm).sorted(by: >).map { "\(nvm)/\($0)/bin" }
        var seen = Set<String>()
        return dirs.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Full path of the agent's executable, or nil ("not found"). A dangling symlink does not count.
    func find(_ kind: AgentKind) -> String? {
        for dir in searchDirectories {
            for name in kind.executableNames {
                let candidate = "\(dir)/\(name)"
                if isExecutable(candidate) { return candidate }
            }
        }
        return nil
    }

    func detectAll() -> [AgentKind: String] {
        var out: [AgentKind: String] = [:]
        for k in AgentKind.allCases { if let p = find(k) { out[k] = p } }
        return out
    }
}

// MARK: - How to run them

struct AgentCommand: Equatable {
    var executable: String
    var arguments: [String]
    var environment: [String: String]
    var workingDirectory: String
}

enum AgentPrompt {
    /// What the agent is told before the user's request.
    static func preface(cliPath: String, projectPath: String) -> String {
        """
        You are editing a screen recording in Laochen Studio through its command line tool.
        - The CLI is at: \(cliPath)
        - The project is: \(projectPath) (the environment already points the CLI at it; pass --project to be explicit)
        - Run `\(cliPath) --help` and per-command help first to learn the commands. Use --json for machine-readable output.
        - Make every change through the CLI only. Never edit project.json or any file in the project package yourself.
        - Before a batch of edits create a checkpoint: `\(cliPath) checkpoint create "<short name>"`.
        - After editing, check your work with `\(cliPath) render --frame <time> --out /tmp/check.png` and look at the PNG.
        - Reply with one short sentence describing what you changed.

        Request:
        """
    }

    static func fullPrompt(userText: String, cliPath: String, projectPath: String) -> String {
        preface(cliPath: cliPath, projectPath: projectPath) + "\n" + userText
    }
}

enum AgentLauncher {
    /// Headless invocation per agent. `shellPath` is the login-shell PATH so node-based CLIs find node.
    static func command(kind: AgentKind, executable: String, userText: String, cliPath: String, projectPath: String,
                        shellPath: String) -> AgentCommand {
        let prompt = AgentPrompt.fullPrompt(userText: userText, cliPath: cliPath, projectPath: projectPath)
        let packageDir = (projectPath as NSString).deletingLastPathComponent
        let cliDir = (cliPath as NSString).deletingLastPathComponent
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = ([cliDir] + shellPath.split(separator: ":").map(String.init)).joined(separator: ":")
        env["LAOCHEN_AUTHOR"] = "agent"
        env["LAOCHEN_PROJECT"] = projectPath
        env["NO_COLOR"] = "1"
        env["TERM"] = "dumb"
        let args: [String]
        switch kind {
        case .claude:
            args = ["-p", "--output-format", "stream-json", "--verbose",
                    "--allowedTools", "Bash(\(cliPath):*),Bash(laochen:*),Read",
                    "--add-dir", projectPath, "--", prompt]
        case .codex:
            // The CLI talks to the app over a Unix socket, which the default sandbox blocks.
            args = ["exec", "--json", "--skip-git-repo-check", "-C", packageDir, "-s", "danger-full-access", prompt]
        case .antigravity:
            args = ["-p", prompt, "--output-format", "stream-json", "--mode", "auto", "--add-dir", projectPath]
        }
        return AgentCommand(executable: executable, arguments: args, environment: env, workingDirectory: packageDir)
    }
}

// MARK: - Reading their output

enum AgentEvent: Equatable {
    case commandStarted(id: String, text: String)
    case commandFinished(id: String, ok: Bool)
    /// Assistant text between tool calls.
    case message(String)
    /// The final answer.
    case result(String, isError: Bool)
}

/// Splits a byte stream into lines, whatever the chunk boundaries.
struct LineSplitter {
    private var buffer = Data()

    mutating func push(_ chunk: Data) -> [String] {
        buffer.append(chunk)
        var lines: [String] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            if let s = String(data: line, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { lines.append(s) }
        }
        return lines
    }

    mutating func finish() -> [String] {
        defer { buffer.removeAll() }
        guard let s = String(data: buffer, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return [] }
        return [s]
    }
}

enum AgentOutput {
    /// Parses one stdout line (Claude Code / Antigravity stream-json, Codex exec --json). Unknown shapes give no events.
    static func parse(line: String) -> [AgentEvent] {
        guard let data = line.data(using: .utf8), let any = try? JSONSerialization.jsonObject(with: data),
              let obj = any as? [String: Any] else { return [] }
        let type = obj["type"] as? String

        // Claude Code style.
        if type == "assistant" || type == "user", let message = obj["message"] as? [String: Any],
           let content = message["content"] as? [[String: Any]] {
            var events: [AgentEvent] = []
            for block in content {
                switch block["type"] as? String {
                case "text":
                    if type == "assistant", let t = block["text"] as? String, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        events.append(.message(t))
                    }
                case "tool_use":
                    let id = block["id"] as? String ?? UUID().uuidString
                    let input = block["input"] as? [String: Any]
                    if let cmd = input?["command"] as? String { events.append(.commandStarted(id: id, text: cmd)) }
                case "tool_result":
                    if let id = block["tool_use_id"] as? String {
                        events.append(.commandFinished(id: id, ok: !(block["is_error"] as? Bool ?? false)))
                    }
                default: break
                }
            }
            return events
        }
        if type == "result" {
            let text = obj["result"] as? String ?? ""
            let isError = (obj["is_error"] as? Bool ?? false) || ((obj["subtype"] as? String).map { $0.hasPrefix("error") } ?? false)
            return [.result(text, isError: isError)]
        }

        // Codex exec --json style.
        if let item = obj["item"] as? [String: Any], let itemType = item["type"] as? String {
            let id = item["id"] as? String ?? UUID().uuidString
            switch (type, itemType) {
            case ("item.started", "command_execution"):
                return [.commandStarted(id: id, text: item["command"] as? String ?? "")]
            case ("item.completed", "command_execution"):
                let code = item["exit_code"] as? Int
                let ok = code.map { $0 == 0 } ?? ((item["status"] as? String) == "completed")
                var events: [AgentEvent] = []
                if let cmd = item["command"] as? String { events.append(.commandStarted(id: id, text: cmd)) }
                events.append(.commandFinished(id: id, ok: ok))
                return events
            case ("item.completed", "agent_message"):
                if let t = item["text"] as? String { return [.message(t)] }
            default: break
            }
        }
        if type == "turn.failed" || type == "error" {
            let msg = (obj["error"] as? [String: Any])?["message"] as? String ?? obj["message"] as? String ?? "The agent reported an error."
            return [.result(msg, isError: true)]
        }
        return []
    }

    /// Labels for the laochen commands inside a shell command line: `laochen zoom add --start 3` -> "zoom add".
    /// Commands that do not run laochen give nothing.
    static func chipLabels(forShell command: String) -> [String] {
        var labels: [String] = []
        let separators = CharacterSet(charactersIn: ";&|\n")
        for part in command.components(separatedBy: separators) {
            let tokens = part.split(whereSeparator: { $0 == " " || $0 == "\t" }).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
            guard let idx = tokens.firstIndex(where: { ($0 as NSString).lastPathComponent == "laochen" }) else { continue }
            var words: [String] = []
            for t in tokens[(idx + 1)...] {
                guard !t.hasPrefix("-"), t.range(of: "^[a-z][a-z-]*$", options: .regularExpression) != nil, words.count < 2 else { break }
                words.append(t)
            }
            // `laochen --help` has no subcommand.
            labels.append(words.isEmpty ? "help" : words.joined(separator: " "))
        }
        return labels
    }
}

/// The panel's state for one run: laochen command chips and the final message. Applies parsed events.
struct AgentTranscript: Equatable {
    struct Chip: Equatable, Identifiable {
        enum State: Equatable { case running, done, failed }
        var id: String
        var label: String
        var state: State
    }

    var chips: [Chip] = []
    var messages: [String] = []
    var finalText: String?
    var finalIsError = false
    private var chipIdsByCommand: [String: [String]] = [:]

    mutating func apply(_ event: AgentEvent) {
        switch event {
        case .commandStarted(let id, let text):
            guard chipIdsByCommand[id] == nil else { return }
            let labels = AgentOutput.chipLabels(forShell: text)
            var ids: [String] = []
            for (i, label) in labels.enumerated() {
                let chipId = "\(id)#\(i)"
                chips.append(Chip(id: chipId, label: label, state: .running))
                ids.append(chipId)
            }
            chipIdsByCommand[id] = ids
        case .commandFinished(let id, let ok):
            for cid in chipIdsByCommand[id] ?? [] {
                if let i = chips.firstIndex(where: { $0.id == cid }) { chips[i].state = ok ? .done : .failed }
            }
        case .message(let t):
            messages.append(t)
        case .result(let t, let isError):
            finalText = t; finalIsError = isError
        }
    }

    /// Anything still spinning when the process ended is closed as failed or done.
    mutating func finishRunning(ok: Bool) {
        for i in chips.indices where chips[i].state == .running { chips[i].state = ok ? .done : .failed }
    }

    /// The text to show as the agent's answer.
    var answer: String? { finalText?.isEmpty == false ? finalText : messages.last }
}
