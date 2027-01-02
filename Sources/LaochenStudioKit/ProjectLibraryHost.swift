import Foundation
import LaochenCore

/// Where new recordings go (the library folder). A person can change it; `~/Movies/Laochen Studio` by default.
enum ProjectsFolder {
    static let key = "ProjectsFolder.v1"

    static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/Laochen Studio", isDirectory: true)
    }

    static var current: URL {
        if let path = UserDefaults.standard.string(forKey: key), !path.isEmpty { return URL(fileURLWithPath: path, isDirectory: true) }
        return defaultURL
    }

    static func set(_ url: URL?) {
        if let url { UserDefaults.standard.set(url.standardizedFileURL.path, forKey: key) }
        else { UserDefaults.standard.removeObject(forKey: key) }
    }
}

struct LibraryListing: Codable, Equatable {
    var folder: String
    var projects: [LibraryEntry]
    var groups: [LibraryGroupSummary]
}

struct GroupRenameReport: Codable, Equatable, Sendable {
    var from: String
    var to: String?
    var updated: Int
}

struct LibraryBatchOp: Codable, Equatable, Sendable {
    var op: String
    var project: String?
    var name: String?
    var group: String?
    var from: String?
    var to: String?
    var folder: String?
}

struct LibraryBatchItemResult: Codable, Equatable, Sendable {
    var index: Int
    var op: String
    var ok: Bool
    var project: String?
    var entry: LibraryEntry?
    var groupRename: GroupRenameReport?
    var trashed: String?
    var error: LaochenError?
}

struct LibraryBatchReport: Codable, Equatable, Sendable {
    var applied: Int
    var failed: Int
    var results: [LibraryBatchItemResult]
}

/// Library operations of the host. They work on packages whether or not they are open: an open project is
/// moved together with its session (undo history kept); a closed one is changed on disk.
extension AppModel {
    /// The projects folder, plus recently opened and currently open packages stored elsewhere.
    func library(folder: URL = ProjectsFolder.current, group: String? = nil) -> LibraryListing {
        let extra = (recents.paths + openPaths).map { URL(fileURLWithPath: $0) }
        let all = ProjectLibrary.scan(folder: folder, extra: extra, recordingPath: recording.packagePath)
        let groups = ProjectLibrary.groups(in: all)
        let projects: [LibraryEntry]
        if let group {
            let trimmed = group.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == "__ungrouped__" {
                projects = all.filter { ProjectGroupNaming.normalize($0.group) == nil }
            } else {
                projects = all.filter {
                    $0.group?.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                }
            }
        } else {
            projects = all
        }
        return LibraryListing(folder: folder.path, projects: projects, groups: groups)
    }

    func groups(folder: URL = ProjectsFolder.current) -> [LibraryGroupSummary] {
        library(folder: folder).groups
    }

    /// Why `key` cannot be moved or trashed right now, if it cannot.
    private func ensureMovable(_ key: String, action: String) throws {
        if recording.packagePath == key {
            throw LaochenError(.recordingActive, "This project is being recorded.", hint: "Stop the recording before you \(action) it.")
        }
        if exports.hasRunning {
            throw LaochenError(.exportFailed, "An export is running.", hint: "Wait for it to finish before you \(action) a project.")
        }
        if let reason = relocationBlocker?(key) {
            throw LaochenError(.notSupported, reason)
        }
    }

    private func packageKey(_ path: String?) throws -> String {
        if let path {
            let key = Self.key(URL(fileURLWithPath: path))
            guard ProjectLibrary.isPackage(URL(fileURLWithPath: key)) else {
                throw LaochenError(.projectNotFound, "No project at \(key).", hint: "A project is a folder named Name.laochen.")
            }
            return key
        }
        guard let current = currentPath else {
            throw LaochenError(.noProject, "No project is open.", hint: "Pass --project <path>.")
        }
        return current
    }

    /// Renames the package folder and the project. An open project stays open, with its undo history.
    @discardableResult
    func rename(path: String?, to newName: String) throws -> LibraryEntry {
        let key = try packageKey(path)
        let name = try ProjectNaming.validate(newName)
        let oldURL = URL(fileURLWithPath: key)
        let unchangedFolder = oldURL.deletingPathExtension().lastPathComponent == name
        if !unchangedFolder { try ensureMovable(key, action: "rename") }

        if let session = sessions[key] {
            if !unchangedFolder { onClose?(key) }   // the editor lets go of the source files before they move
            let newURL: URL
            do { newURL = try ProjectFiles.movePackage(oldURL, toName: name) }
            catch {
                if !unchangedFolder { onOpen?(key, session) }
                throw error
            }
            let newKey = Self.key(newURL)
            try session.relocate(to: newURL, name: name)
            if newKey != key {
                rekey(key, to: newKey)
                updateRecents { $0.move(key, to: newKey) }
            }
            if !unchangedFolder { onOpen?(newKey, session) }
            libraryChanged()
            return try entry(newKey)
        }

        guard !unchangedFolder || FileManager.default.fileExists(atPath: oldURL.appendingPathComponent(ProjectPackage.projectFileName).path) else {
            return try entry(key)
        }
        let newURL = try ProjectFiles.movePackage(oldURL, toName: name)
        let newKey = Self.key(newURL)
        if FileManager.default.fileExists(atPath: newURL.appendingPathComponent(ProjectPackage.projectFileName).path) {
            try ProjectFiles.writeName(name, package: newURL)
        }
        updateRecents { $0.move(key, to: newKey) }
        libraryChanged()
        return try entry(newKey)
    }

    /// Copies a project next to itself ("<name> copy"). Does not open the copy.
    @discardableResult
    func duplicate(path: String?, name: String? = nil) throws -> LibraryEntry {
        let key = try packageKey(path)
        if recording.packagePath == key {
            throw LaochenError(.recordingActive, "This project is being recorded.", hint: "Stop the recording first.")
        }
        let copy = try ProjectFiles.duplicate(URL(fileURLWithPath: key), name: name)
        libraryChanged()
        return try entry(Self.key(copy))
    }

    /// Moves a package to the Trash (recoverable from Finder). An open project is closed first.
    /// Returns where it went in the Trash.
    @discardableResult
    func trash(path: String) throws -> String {
        let key = try packageKey(path)
        try ensureMovable(key, action: "trash")
        let wasOpen = sessions[key] != nil
        if wasOpen { _ = try close(path: key) }
        let trashedURL: URL
        do { trashedURL = try trasher(URL(fileURLWithPath: key)) }
        catch {
            // A failed move to the Trash leaves the package on disk: restore the open session cleanly.
            if wasOpen { _ = try? open(path: key) }
            throw LaochenError(.ioError, "Could not move \(URL(fileURLWithPath: key).lastPathComponent) to the Trash: \(error.localizedDescription)")
        }
        updateRecents { $0.remove(key) }
        libraryChanged()
        return trashedURL.path
    }

    /// Sets or clears a project's logical group (`project.json`), keeping open sessions and disk in sync.
    @discardableResult
    func setGroup(path: String?, to group: String?) throws -> LibraryEntry {
        let key = try packageKey(path)
        if recording.packagePath == key {
            throw LaochenError(.recordingActive, "This project is being recorded.", hint: "Stop the recording before changing its group.")
        }
        let normalized: String?
        if let group {
            let trimmed = group.trimmingCharacters(in: .whitespacesAndNewlines)
            normalized = trimmed.isEmpty ? nil : try ProjectGroupNaming.validate(trimmed)
        } else {
            normalized = nil
        }
        let url = URL(fileURLWithPath: key)
        if let session = sessions[key] {
            try session.setGroup(normalized)
        } else {
            guard FileManager.default.fileExists(atPath: url.appendingPathComponent(ProjectPackage.projectFileName).path) else {
                throw LaochenError(.invalidProject, "This project has no project.json yet.")
            }
            try ProjectFiles.writeGroup(normalized, package: url)
        }
        libraryChanged()
        return try entry(key)
    }

    /// Renames `oldName` to `newName` (or dissolves it to uncategorized when `newName` is nil/empty) across
    /// all ready projects in the library.
    @discardableResult
    func renameGroup(from oldName: String, to newName: String?, folder: URL = ProjectsFolder.current) throws -> GroupRenameReport {
        let from = try ProjectGroupNaming.validate(oldName)
        let normalizedTo: String?
        if let newName {
            let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
            normalizedTo = trimmed.isEmpty ? nil : try ProjectGroupNaming.validate(trimmed)
        } else {
            normalizedTo = nil
        }
        if normalizedTo == from {
            return GroupRenameReport(from: from, to: normalizedTo, updated: 0)
        }
        let all = library(folder: folder).projects
        var updated = 0
        for item in all where item.state == .ready && item.group == from {
            let key = AppModel.key(URL(fileURLWithPath: item.path))
            if recording.packagePath == key { continue }
            if let session = sessions[key] {
                try session.setGroup(normalizedTo)
            } else {
                try ProjectFiles.writeGroup(normalizedTo, package: URL(fileURLWithPath: key))
            }
            updated += 1
        }
        if updated > 0 { libraryChanged() }
        return GroupRenameReport(from: from, to: normalizedTo, updated: updated)
    }

    /// Executes a batch of project-library organization ops through the host.
    @discardableResult
    func applyLibraryBatch(_ ops: [LibraryBatchOp], stopOnError: Bool = false) throws -> LibraryBatchReport {
        guard !ops.isEmpty else {
            throw LaochenError(.invalidOp, "The batch has no ops.")
        }
        var results: [LibraryBatchItemResult] = []
        var applied = 0
        var failed = 0
        for (index, item) in ops.enumerated() {
            do {
                let outcome = try runLibraryBatchOp(item)
                applied += 1
                results.append(LibraryBatchItemResult(
                    index: index, op: item.op, ok: true,
                    project: outcome.project, entry: outcome.entry,
                    groupRename: outcome.groupRename, trashed: outcome.trashed, error: nil
                ))
            } catch let e as LaochenError {
                if stopOnError { throw e.prefixed("ops[\(index)] (\(item.op))") }
                failed += 1
                results.append(LibraryBatchItemResult(
                    index: index, op: item.op, ok: false,
                    project: item.project, entry: nil, groupRename: nil, trashed: nil, error: e
                ))
            } catch {
                let wrapped = LaochenError(.internalError, error.localizedDescription)
                if stopOnError { throw wrapped.prefixed("ops[\(index)] (\(item.op))") }
                failed += 1
                results.append(LibraryBatchItemResult(
                    index: index, op: item.op, ok: false,
                    project: item.project, entry: nil, groupRename: nil, trashed: nil, error: wrapped
                ))
            }
        }
        return LibraryBatchReport(applied: applied, failed: failed, results: results)
    }

    private func runLibraryBatchOp(_ item: LibraryBatchOp) throws -> (project: String?, entry: LibraryEntry?, groupRename: GroupRenameReport?, trashed: String?) {
        func requireProject() throws -> String {
            guard let p = item.project?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty else {
                throw LaochenError(.missingArgument, "Op \"\(item.op)\" requires \"project\".")
            }
            return item.project!
        }

        switch item.op {
        case "rename":
            let path = try requireProject()
            guard let name = item.name else {
                throw LaochenError(.missingArgument, "Op \"rename\" requires \"name\".")
            }
            let entry = try rename(path: path, to: name)
            return (entry.path, entry, nil, nil)

        case "group.set":
            let path = try requireProject()
            guard let group = item.group else {
                throw LaochenError(.missingArgument, "Op \"group.set\" requires \"group\".")
            }
            let entry = try setGroup(path: path, to: group)
            return (entry.path, entry, nil, nil)

        case "group.clear":
            let path = try requireProject()
            let entry = try setGroup(path: path, to: nil)
            return (entry.path, entry, nil, nil)

        case "group.rename":
            guard let from = item.from else {
                throw LaochenError(.missingArgument, "Op \"group.rename\" requires \"from\".")
            }
            let folder = item.folder.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? ProjectsFolder.current
            let report = try renameGroup(from: from, to: item.to, folder: folder)
            return (nil, nil, report, nil)

        case "trash":
            let path = try requireProject()
            let trashed = try trash(path: path)
            return (path, nil, nil, trashed)

        default:
            throw LaochenError(.invalidOp, "Unknown library batch op \"\(item.op)\".",
                               hint: "Use rename, group.set, group.clear, group.rename, or trash.")
        }
    }

    private func entry(_ key: String) throws -> LibraryEntry {
        guard let e = ProjectLibrary.entry(at: URL(fileURLWithPath: key), recordingPath: recording.packagePath) else {
            throw LaochenError(.projectNotFound, "No project at \(key).")
        }
        return e
    }
}
