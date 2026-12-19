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
}

/// Library operations of the host. They work on packages whether or not they are open: an open project is
/// moved together with its session (undo history kept); a closed one is changed on disk.
extension AppModel {
    /// The projects folder, plus recently opened and currently open packages stored elsewhere.
    func library(folder: URL = ProjectsFolder.current) -> LibraryListing {
        let extra = (recents.paths + openPaths).map { URL(fileURLWithPath: $0) }
        return LibraryListing(folder: folder.path,
                              projects: ProjectLibrary.scan(folder: folder, extra: extra, recordingPath: recording.packagePath))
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
        if sessions[key] != nil { _ = try close(path: key) }
        let trashedURL: URL
        do { trashedURL = try trasher(URL(fileURLWithPath: key)) }
        catch { throw LaochenError(.ioError, "Could not move \(URL(fileURLWithPath: key).lastPathComponent) to the Trash: \(error.localizedDescription)") }
        updateRecents { $0.remove(key) }
        libraryChanged()
        return trashedURL.path
    }

    private func entry(_ key: String) throws -> LibraryEntry {
        guard let e = ProjectLibrary.entry(at: URL(fileURLWithPath: key), recordingPath: recording.packagePath) else {
            throw LaochenError(.projectNotFound, "No project at \(key).")
        }
        return e
    }
}
