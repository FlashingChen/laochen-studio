import Foundation
import LaochenCore
import Observation

/// The Agent tab's state: which agent, the run in progress, and what it printed. All process handling is in
/// `AgentProcess`; parsing is in `AgentOutput`. Edits the agent makes arrive through IPC like any CLI client's.
@MainActor
@Observable
final class AgentPanelModel {
    enum RunState: Equatable { case idle, running, finished, failed(String), cancelled }

    var kind: AgentKind = .claude
    var draft = ""
    private(set) var available: [AgentKind: String] = [:]
    private(set) var state: RunState = .idle
    private(set) var transcript = AgentTranscript()
    private(set) var lastRequest: String?
    private(set) var checkpointName: String?
    /// Timeline length after the run minus before, in seconds.
    private(set) var durationDelta: Double?
    private(set) var stderrTail = ""

    @ObservationIgnored private let session: ProjectSession
    @ObservationIgnored private let detector: AgentDetector
    @ObservationIgnored private let cliLocator: () -> String?
    @ObservationIgnored private var process: AgentProcess?
    @ObservationIgnored private var runToken = 0
    @ObservationIgnored private var durationBefore = 0.0
    @ObservationIgnored private lazy var shellPath: String = ShellEnvironment.loginPath()

    init(session: ProjectSession, detector: AgentDetector = AgentDetector(), cliLocator: @escaping () -> String? = AgentPanelModel.locateCLI) {
        self.session = session
        self.detector = detector
        self.cliLocator = cliLocator
        refreshAvailability()
    }

    var isRunning: Bool { state == .running }
    var hasAnyAgent: Bool { !available.isEmpty }
    var canSend: Bool { !isRunning && available[kind] != nil && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var canUndoAll: Bool { checkpointName != nil && !isRunning }

    func refreshAvailability() {
        available = detector.detectAll()
        if available[kind] == nil, let first = AgentKind.allCases.first(where: { available[$0] != nil }) { kind = first }
    }

    /// `laochen` next to the app bundle (build/), or on the usual paths.
    nonisolated static func locateCLI() -> String? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let env = ProcessInfo.processInfo.environment["LAOCHEN_CLI"] { candidates.append(env) }
        candidates.append(Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("laochen").path)
        if let exe = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("laochen").path { candidates.append(exe) }
        candidates += ["\(NSHomeDirectory())/.local/bin/laochen", "/usr/local/bin/laochen", "/opt/homebrew/bin/laochen"]
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    /// For snapshots only: a finished run with a few command chips.
    func loadDemo() {
        lastRequest = "Cut the silences"
        var t = AgentTranscript()
        for (i, cmd) in ["laochen checkpoint create x", "laochen project tracks --json", "laochen edit idle --mode cut", "laochen zoom regenerate", "laochen render --frame 4 --out /tmp/c.png"].enumerated() {
            t.apply(.commandStarted(id: "d\(i)", text: cmd))
            if i < 4 { t.apply(.commandFinished(id: "d\(i)", ok: true)) }
        }
        t.apply(.result("Removed the long pauses and refreshed the zooms.", isError: false))
        transcript = t
        checkpointName = "demo"
        durationDelta = -48
        state = .finished
    }

    // MARK: Run

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend, let executable = available[kind] else { return }
        guard let cli = cliLocator() else {
            state = .failed("The laochen command line tool was not found next to the app.")
            return
        }
        // AI-6: a checkpoint before every hand-off, so the user can always roll back.
        let f = DateFormatter()
        f.dateFormat = "HH.mm.ss"
        let name = "before agent \(f.string(from: Date()))"
        do { _ = try session.createCheckpoint(name: name, note: "Created before an assistant request") } catch {
            state = .failed("Could not create a checkpoint: \((error as? LaochenError)?.message ?? error.localizedDescription)")
            return
        }
        checkpointName = name
        durationBefore = session.project.timelineDuration
        durationDelta = nil
        lastRequest = text
        draft = ""
        transcript = AgentTranscript()
        stderrTail = ""
        state = .running
        runToken += 1
        let token = runToken

        let command = AgentLauncher.command(kind: kind, executable: executable, userText: text, cliPath: cli,
                                            projectPath: session.package.url.path, shellPath: shellPath)
        let proc = AgentProcess(command: command)
        process = proc
        proc.start(
            onStdout: { [weak self] line in
                let events = AgentOutput.parse(line: line)
                Task { @MainActor in self?.receive(events, rawLine: events.isEmpty ? line : nil, token: token) }
            },
            onStderr: { [weak self] line in
                Task { @MainActor in self?.appendStderr(line, token: token) }
            },
            onExit: { [weak self] exit in
                Task { @MainActor in self?.finish(exit, token: token) }
            })
    }

    func stop() {
        guard isRunning else { return }
        process?.cancel()
    }

    /// Restores the checkpoint made before the last request (one undoable step).
    func undoAll() {
        guard let name = checkpointName, !isRunning else { return }
        do { _ = try session.restoreCheckpoint(name: name, author: .user) } catch {
            state = .failed((error as? LaochenError)?.message ?? error.localizedDescription)
        }
    }

    // MARK: Events

    private func receive(_ events: [AgentEvent], rawLine: String?, token: Int) {
        guard token == runToken else { return }
        for e in events { transcript.apply(e) }
        // Agents without JSON output (or lines we do not know) still show up as text.
        if let raw = rawLine, !raw.hasPrefix("{") { transcript.apply(.message(raw)) }
    }

    private func appendStderr(_ line: String, token: Int) {
        guard token == runToken else { return }
        stderrTail = String((stderrTail + line + "\n").suffix(2000))
    }

    private func finish(_ exit: AgentProcess.Exit, token: Int) {
        guard token == runToken else { return }
        process = nil
        durationDelta = session.project.timelineDuration - durationBefore
        if let why = exit.launchFailure {
            transcript.finishRunning(ok: false)
            state = .failed("Could not start \(kind.displayName): \(why)")
        } else if exit.wasCancelled {
            transcript.finishRunning(ok: false)
            state = .cancelled
        } else if exit.status != 0 || transcript.finalIsError {
            transcript.finishRunning(ok: false)
            let detail = transcript.finalIsError ? (transcript.finalText ?? "") : stderrTail.trimmingCharacters(in: .whitespacesAndNewlines)
            state = .failed(detail.isEmpty ? "\(kind.displayName) exited with code \(exit.status)." : detail)
        } else {
            transcript.finishRunning(ok: true)
            state = .finished
        }
    }
}
