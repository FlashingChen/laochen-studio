import AppKit
import Foundation
import LaochenCore
import Observation

/// State for the Assistant prompt-handoff & skill-installer panel.
@MainActor
@Observable
final class AgentPanelModel {
    var requestText: String = ""
    var skillStatus: SkillInstaller.Status
    var copiedFeedback: Bool = false
    var checkpointFeedback: String?
    var errorMessage: String?
    var cliPath: String

    @ObservationIgnored private let session: ProjectSession
    @ObservationIgnored private let skillHome: String
    @ObservationIgnored private let bundledSkillURLProvider: () -> URL?
    @ObservationIgnored private let pasteboardWriter: (String) -> Void
    @ObservationIgnored private var copyResetTask: Task<Void, Never>?
    @ObservationIgnored private var checkpointResetTask: Task<Void, Never>?

    init(
        session: ProjectSession,
        skillHome: String = NSHomeDirectory(),
        bundledSkillURLProvider: @escaping () -> URL? = { SkillInstaller.bundledSkillURL() },
        cliResolver: () -> String = AgentPanelModel.resolveCLI,
        pasteboardWriter: @escaping (String) -> Void = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    ) {
        self.session = session
        self.skillHome = skillHome
        self.bundledSkillURLProvider = bundledSkillURLProvider
        self.cliPath = cliResolver()
        self.pasteboardWriter = pasteboardWriter
        self.skillStatus = SkillInstaller.status(home: skillHome, bundledURL: bundledSkillURLProvider())
    }

    /// Kept for compatibility with existing callers (`EditorView`, `StudioController`).
    var isRunning: Bool { false }
    func stop() {}

    var projectPath: String { session.package.url.path }
    var projectDisplayName: String { session.package.url.lastPathComponent }
    var cliDisplayName: String { (cliPath as NSString).lastPathComponent }

    var fullPrompt: String {
        AgentPromptBuilder.buildPrompt(projectPath: projectPath, cliPath: cliPath, request: requestText)
    }

    /// Resolves `laochen` next to the app bundle, in `build/`, on `PATH`, or standard install paths.
    nonisolated static func resolveCLI() -> String {
        let fm = FileManager.default
        var candidates: [String] = []
        if let env = ProcessInfo.processInfo.environment["LAOCHEN_CLI"], !env.isEmpty {
            candidates.append(env)
        }
        candidates.append(Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("laochen").path)
        if let exe = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("laochen").path {
            candidates.append(exe)
        }
        candidates.append(URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("build/laochen").path)
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") where !dir.isEmpty {
                candidates.append("\(dir)/laochen")
            }
        }
        candidates += [
            "\(NSHomeDirectory())/.local/bin/laochen",
            "/usr/local/bin/laochen",
            "/opt/homebrew/bin/laochen",
        ]
        return candidates.first { fm.isExecutableFile(atPath: $0) } ?? "laochen"
    }

    func refreshSkillStatus() {
        skillStatus = SkillInstaller.status(home: skillHome, bundledURL: bundledSkillURLProvider())
    }

    func installSkill() {
        errorMessage = nil
        do {
            _ = try SkillInstaller.install(home: skillHome, bundledURL: bundledSkillURLProvider())
            refreshSkillStatus()
        } catch {
            errorMessage = (error as? LaochenError)?.message ?? error.localizedDescription
            refreshSkillStatus()
        }
    }

    func applyPreset(_ preset: AgentPromptBuilder.Preset) {
        requestText = preset.prompt
    }

    func copyPrompt() {
        pasteboardWriter(fullPrompt)
        copiedFeedback = true
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.copiedFeedback = false
        }
    }

    func createSafetyCheckpoint() {
        errorMessage = nil
        let f = DateFormatter()
        f.dateFormat = "HH.mm.ss"
        let name = "AI 剪辑前 \(f.string(from: Date()))"
        do {
            _ = try session.createCheckpoint(name: name, note: "在交由外部 AI 剪辑前创建")
            checkpointFeedback = "已保存检查点"
            checkpointResetTask?.cancel()
            checkpointResetTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2.5))
                guard !Task.isCancelled else { return }
                self?.checkpointFeedback = nil
            }
        } catch {
            errorMessage = "无法保存检查点：\((error as? LaochenError)?.message ?? error.localizedDescription)"
        }
    }

    /// For UI snapshots only.
    func loadDemo() {
        skillStatus = .installed
        if let first = AgentPromptBuilder.Preset.all.first {
            requestText = first.prompt
        }
    }
}
