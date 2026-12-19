import Foundation
import LaochenCore
import LaochenIPC
import Observation

/// Owns every open project. The GUI will observe this; the IPC router drives it.
@MainActor
@Observable
final class AppModel {
    private(set) var sessions: [String: ProjectSession] = [:]
    private(set) var currentPath: String?
    let startedAt = Date()
    @ObservationIgnored lazy var recording = RecordingController(model: self)
    @ObservationIgnored let exports = ExportManager()
    /// Recently opened projects (any folder), newest first; persisted in `recents.json`.
    private(set) var recents: RecentProjects
    /// Nil: recents live in memory only (snapshots, tests).
    @ObservationIgnored let recentsURL: URL?
    /// Bumped whenever a package is created, renamed, duplicated or trashed, so the library rescans.
    private(set) var libraryRevision = 0
    /// Asked before a package is moved or trashed: a reason it cannot be, or nil (the GUI refuses while its agent runs).
    @ObservationIgnored var relocationBlocker: ((String) -> String?)?
    /// Moves a package to the Trash and returns where it went. Tests replace it so they never fill the real Trash.
    @ObservationIgnored var trasher: (URL) throws -> URL = { url in
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        return (resulting as URL?) ?? url
    }

    init(recentsURL: URL? = nil) {
        self.recentsURL = recentsURL
        var r = recentsURL.map(RecentProjects.load(from:)) ?? RecentProjects()
        r.prune()
        self.recents = r
    }

    static var defaultRecentsURL: URL { IPCPaths.supportDirectory.appendingPathComponent("recents.json") }

    func noteOpened(_ key: String) { updateRecents { $0.touch(key) } }

    func updateRecents(_ change: (inout RecentProjects) -> Void) {
        var r = recents
        change(&r)
        guard r != recents else { return }
        recents = r
        if let recentsURL { r.save(to: recentsURL) }
        onRecentsChanged?()
    }

    func libraryChanged() { libraryRevision += 1 }
    /// The GUI layer reports what it shows here (for `app status`).
    @ObservationIgnored var uiProvider: (@MainActor () -> UIStatus)?
    var ui: UIStatus { uiProvider?() ?? UIStatus() }

    struct UIStatus {
        var showsWindows = false
        var windowCount = 0
        var activationPolicy = "accessory"
        var menuTitles: [String] = []
    }
    /// Called when a project is opened or closed, so the GUI can build or drop its editor model.
    @ObservationIgnored var onOpen: ((String, ProjectSession) -> Void)?
    @ObservationIgnored var onClose: ((String) -> Void)?
    /// The GUI mirrors recents into the system's Open Recent list.
    @ObservationIgnored var onRecentsChanged: (() -> Void)?

    var openPaths: [String] { sessions.keys.sorted() }

    static func key(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

    /// Opens a package (or returns the session if it is already open) and makes it current.
    @discardableResult
    func open(path: String) throws -> ProjectSession {
        let url = URL(fileURLWithPath: path)
        let key = Self.key(url)
        if let existing = sessions[key] {
            currentPath = key
            noteOpened(key)
            return existing
        }
        let (package, project) = try ProjectPackage.open(at: URL(fileURLWithPath: key))
        let session = ProjectSession(package: package, project: project)
        session.startWatching()
        sessions[key] = session
        onOpen?(key, session)
        currentPath = key
        noteOpened(key)
        return session
    }

    /// Creates `<directory>/<name>.laochen` from an existing video file and opens it.
    func createProject(name: String, directory: String, fromVideo: String) async throws -> ProjectSession {
        let trimmed = try ProjectNaming.validate(name)
        let videoURL = URL(fileURLWithPath: fromVideo)
        let info = try await VideoProbe.probe(videoURL)
        let packageURL = URL(fileURLWithPath: directory, isDirectory: true)
            .appendingPathComponent(trimmed + "." + ProjectPackage.packageExtension, isDirectory: true)
        let project = Project.make(name: trimmed, size: info.size, fps: info.fps, duration: info.duration)
        let package = try ProjectPackage.create(at: packageURL, project: project)
        do {
            try FileManager.default.copyItem(at: videoURL, to: package.url.appendingPathComponent(project.sources.screen.file))
        } catch {
            try? FileManager.default.removeItem(at: package.url)
            throw LaochenError(.ioError, "Could not copy the video into the project: \(error.localizedDescription)")
        }
        libraryChanged()
        return try open(path: package.url.path)
    }

    /// A session's package moved from `old` to `new` (rename): re-key it, keeping it current if it was.
    func rekey(_ old: String, to new: String) {
        guard old != new, let s = sessions[old] else { return }
        sessions[old] = nil
        sessions[new] = s
        if currentPath == old { currentPath = new }
    }

    func close(path: String?) throws -> String {
        let session = try session(for: path)
        let key = Self.key(session.package.url)
        session.stopWatching()
        sessions[key] = nil
        onClose?(key)
        if currentPath == key { currentPath = sessions.keys.sorted().first }
        return key
    }

    /// The session for `path`, opening it on demand, or the current one.
    func session(for path: String?) throws -> ProjectSession {
        if let path {
            let key = Self.key(URL(fileURLWithPath: path))
            if let s = sessions[key] { return s }
            return try open(path: key)
        }
        guard let current = currentPath, let s = sessions[current] else {
            throw LaochenError(.noProject, "No project is open.",
                               hint: "Run `laochen project open <path>` or `laochen project new <name> --from-video <file>`, or pass --project.")
        }
        return s
    }
}
