import AppKit
import Foundation
import LaochenCore

/// Plans and installs a symlink to the bundled `laochen` CLI into a standard writable PATH directory.
enum CLIInstaller {
    static let defaultPathDirectories = ["/opt/homebrew/bin", "/usr/local/bin"]

    struct Plan: Equatable, Sendable {
        enum Status: Equatable, Sendable {
            /// A writable PATH directory is available; creating the symlink should succeed without privileges.
            case ready(source: URL, destination: URL)
            /// The symlink already points to the exact same `laochen` binary.
            case alreadyInstalled(source: URL, destination: URL)
            /// The binary was found, but none of the standard PATH directories are writable by the current user.
            case needsManualInstall(source: URL, destination: URL, command: String)
            /// No `laochen` CLI binary was found next to or inside the app bundle.
            case binaryMissing(searched: [URL])
        }

        var status: Status
    }

    static func candidateBinaryURLs(bundleURL: URL, executableURL: URL? = nil) -> [URL] {
        var candidates: [URL] = []
        if bundleURL.pathExtension == "app" {
            candidates.append(bundleURL.deletingLastPathComponent().appendingPathComponent("laochen"))
            candidates.append(bundleURL.appendingPathComponent("Contents/MacOS/laochen"))
            candidates.append(bundleURL.appendingPathComponent("Contents/Resources/laochen"))
        } else {
            candidates.append(bundleURL.appendingPathComponent("laochen"))
        }
        if let exec = executableURL {
            candidates.append(exec.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("laochen"))
        }
        var seen = Set<String>()
        return candidates.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func manualInstallCommand(source: URL, destination: URL, directoryExists: Bool) -> String {
        let dir = destination.deletingLastPathComponent().path
        let link = "sudo ln -sf \(shellQuote(source.path)) \(shellQuote(destination.path))"
        return directoryExists ? link : "sudo mkdir -p \(shellQuote(dir)) && \(link)"
    }

    static func plan(
        binaryCandidates: [URL],
        pathDirectories: [String] = defaultPathDirectories,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        isDirectory: (String) -> Bool = { path in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
        },
        isWritable: (String) -> Bool = { FileManager.default.isWritableFile(atPath: $0) },
        readSymlink: (String) -> String? = { try? FileManager.default.destinationOfSymbolicLink(atPath: $0) }
    ) -> Plan {
        guard let source = binaryCandidates.first(where: { fileExists($0.path) })?.standardizedFileURL else {
            return Plan(status: .binaryMissing(searched: binaryCandidates))
        }

        // Check if already linked to the exact same binary.
        for dir in pathDirectories {
            let dest = URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent("laochen")
            if let target = readSymlink(dest.path) {
                let resolvedTarget = URL(fileURLWithPath: target, relativeTo: dest.deletingLastPathComponent())
                    .standardizedFileURL.path
                if resolvedTarget == source.path {
                    return Plan(status: .alreadyInstalled(source: source, destination: dest))
                }
            }
        }

        // Pick the first writable existing directory.
        for dir in pathDirectories where isDirectory(dir) && isWritable(dir) {
            let dest = URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent("laochen")
            return Plan(status: .ready(source: source, destination: dest))
        }

        // Fallback: no writable standard directory; return a copyable sudo command.
        let chosenDir = pathDirectories.first(where: { isDirectory($0) })
            ?? pathDirectories.first
            ?? "/usr/local/bin"
        let dest = URL(fileURLWithPath: chosenDir, isDirectory: true).appendingPathComponent("laochen")
        let cmd = manualInstallCommand(source: source, destination: dest, directoryExists: isDirectory(chosenDir))
        return Plan(status: .needsManualInstall(source: source, destination: dest, command: cmd))
    }

    static func install(plan: Plan, fileManager: FileManager = .default) throws -> URL {
        switch plan.status {
        case .alreadyInstalled(_, let destination):
            return destination
        case .ready(let source, let destination):
            // Remove an existing file or symlink (including a dangling symlink).
            var isExisting = false
            if (try? fileManager.attributesOfItem(atPath: destination.path)) != nil {
                isExisting = true
            }
            if isExisting {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.createSymbolicLink(atPath: destination.path, withDestinationPath: source.path)
            return destination
        case .needsManualInstall(_, _, let command):
            throw LaochenError(
                .permissionDenied,
                "标准 PATH 目录不可写，无法自动安装命令行工具。",
                hint: "请在终端运行：\(command)"
            )
        case .binaryMissing:
            throw LaochenError(
                .notSupported,
                "未找到 laochen 命令行工具可执行文件。",
                hint: "请确保 laochen 位于 LaochenStudio.app 同级目录。"
            )
        }
    }

    @MainActor
    static func presentInstaller() {
        let candidates = candidateBinaryURLs(
            bundleURL: Bundle.main.bundleURL,
            executableURL: Bundle.main.executableURL
        )
        let currentPlan = plan(binaryCandidates: candidates)
        let alert = NSAlert()

        switch currentPlan.status {
        case .alreadyInstalled(_, let destination):
            alert.alertStyle = .informational
            alert.messageText = "命令行工具已安装"
            alert.informativeText = "已链接到：\n\(destination.path)\n\n可在终端直接运行 `laochen --help` 验证。"
            alert.addButton(withTitle: "好")
            alert.runModal()

        case .ready(let source, let destination):
            do {
                let installed = try install(plan: currentPlan)
                alert.alertStyle = .informational
                alert.messageText = "已安装命令行工具 (laochen)"
                alert.informativeText = "软链已创建：\n\(installed.path) → \(source.path)\n\n在终端运行 `laochen --help` 或 `which laochen` 即可验证。"
                alert.addButton(withTitle: "好")
                alert.runModal()
            } catch {
                let cmd = manualInstallCommand(source: source, destination: destination, directoryExists: true)
                alert.alertStyle = .warning
                alert.messageText = "安装失败"
                alert.informativeText = "\(error.localizedDescription)\n\n可在终端手动运行：\n\(cmd)"
                alert.addButton(withTitle: "复制命令")
                alert.addButton(withTitle: "好")
                if alert.runModal() == .alertFirstButtonReturn {
                    copyToPasteboard(cmd)
                }
            }

        case .needsManualInstall(_, _, let command):
            alert.alertStyle = .warning
            alert.messageText = "无法写入标准 PATH 目录"
            alert.informativeText = "/opt/homebrew/bin 和 /usr/local/bin 均不可写。请在终端运行以下命令完成安装：\n\n\(command)"
            alert.addButton(withTitle: "复制命令")
            alert.addButton(withTitle: "取消")
            if alert.runModal() == .alertFirstButtonReturn {
                copyToPasteboard(command)
            }

        case .binaryMissing(let searched):
            alert.alertStyle = .warning
            alert.messageText = "未找到 laochen 可执行文件"
            alert.informativeText = "请确认 laochen 位于 LaochenStudio.app 同级目录。已检查：\n" + searched.map(\.path).joined(separator: "\n")
            alert.addButton(withTitle: "好")
            alert.runModal()
        }
    }

    @MainActor
    private static func copyToPasteboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }
}
