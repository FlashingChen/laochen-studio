import Darwin
import Foundation

/// Runs one headless agent. Output arrives as lines on background threads; `onExit` fires once, after both
/// pipes are drained. Cancellation is escalating: SIGINT, then SIGTERM to the process and its children, then SIGKILL.
final class AgentProcess: @unchecked Sendable {
    struct Exit: Equatable, Sendable {
        var status: Int32
        var wasCancelled: Bool
        var launchFailure: String?
    }

    private let command: AgentCommand
    private let process = Process()
    private let lock = NSLock()
    private var cancelled = false
    private var finished = false

    init(command: AgentCommand) { self.command = command }

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    func start(onStdout: @escaping @Sendable (String) -> Void,
               onStderr: @escaping @Sendable (String) -> Void,
               onExit: @escaping @Sendable (Exit) -> Void) {
        process.executableURL = URL(fileURLWithPath: command.executable)
        process.arguments = command.arguments
        process.environment = command.environment
        process.currentDirectoryURL = URL(fileURLWithPath: command.workingDirectory)
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch {
            onExit(Exit(status: -1, wasCancelled: false, launchFailure: error.localizedDescription))
            return
        }
        let group = DispatchGroup()
        func pump(_ handle: FileHandle, _ sink: @escaping @Sendable (String) -> Void) {
            group.enter()
            Thread.detachNewThread {
                var splitter = LineSplitter()
                while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty { break }
                    splitter.push(chunk).forEach(sink)
                }
                splitter.finish().forEach(sink)
                group.leave()
            }
        }
        pump(out.fileHandleForReading, onStdout)
        pump(err.fileHandleForReading, onStderr)
        Thread.detachNewThread { [self] in
            process.waitUntilExit()
            group.wait()
            lock.lock(); finished = true; let c = cancelled; lock.unlock()
            onExit(Exit(status: process.terminationStatus, wasCancelled: c, launchFailure: nil))
        }
    }

    /// Stops the agent and whatever it started. Safe to call more than once, or after it exited.
    func cancel() {
        lock.lock()
        if cancelled || finished { lock.unlock(); return }
        cancelled = true
        lock.unlock()
        let pid = process.processIdentifier
        guard process.isRunning, pid > 0 else { return }
        kill(pid, SIGINT)
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { [self] in
            guard !isFinished else { return }
            Self.signalChildren(of: pid, signal: "TERM")
            kill(pid, SIGTERM)
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
                guard !isFinished else { return }
                Self.signalChildren(of: pid, signal: "KILL")
                kill(pid, SIGKILL)
            }
        }
    }

    private var isFinished: Bool { lock.lock(); defer { lock.unlock() }; return finished }

    private static func signalChildren(of pid: Int32, signal: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        p.arguments = ["-\(signal)", "-P", "\(pid)"]
        try? p.run()
        p.waitUntilExit()
    }
}

/// The login-shell PATH, so node-based agent CLIs find node when the app was started from Finder.
enum ShellEnvironment {
    static func loginPath() -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "printf %s \"$PATH\""]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return ProcessInfo.processInfo.environment["PATH"] ?? "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let s = String(data: data, encoding: .utf8) ?? ""
        return s.isEmpty ? (ProcessInfo.processInfo.environment["PATH"] ?? "") : s
    }
}
