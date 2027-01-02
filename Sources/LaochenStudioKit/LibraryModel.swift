import AppKit
import CryptoKit
import Foundation
import ImageIO
import LaochenCore
import LaochenIPC
import LaochenRender
import Observation
import UniformTypeIdentifiers

/// Styled poster frames for the library, drawn by the one renderer (`StillRenderer`) and cached on disk by
/// package path and `project.json` change time, so an edited project gets a fresh picture.
actor ThumbnailStore {
    static let shared = ThumbnailStore()

    private let still = StillRenderer()
    private let cacheDir: URL

    init(cacheDir: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LaochenStudio/Thumbnails", isDirectory: true)) {
        self.cacheDir = cacheDir
    }

    static func cacheKey(path: String, modifiedAt: Date) -> String {
        let digest = SHA256.hash(data: Data("\(path)|\(modifiedAt.timeIntervalSince1970)".utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// The moment shown: a quarter in, where a demo is usually under way, not the first frame.
    static func posterTime(duration: Double) -> Double { max(0, min(duration * 0.25, duration - 0.05)) }

    func image(for entry: LibraryEntry, width: Int = 560) async -> CGImage? {
        guard entry.state == .ready else { return nil }
        let file = cacheDir.appendingPathComponent(Self.cacheKey(path: entry.path, modifiedAt: entry.modifiedAt) + ".jpg")
        if let src = CGImageSourceCreateWithURL(file as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) { return img }
        do {
            let (package, project) = try ProjectPackage.open(at: URL(fileURLWithPath: entry.path))
            let track = try? package.loadCursorTrack(for: project)
            let aspect = (try? AspectRatio.parse(project.export.aspect).ratio(sourceSize: project.sources.screen.size)) ?? 16.0 / 9.0
            let canvas = CanvasSize(width: width, height: max(2, Int((Double(width) / aspect / 2).rounded()) * 2))
            let img = try await still.image(project: project, packageURL: package.url, cursorTrack: track,
                                            time: Self.posterTime(duration: project.timelineDuration), canvas: canvas)
            try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
            if let dest = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
                CGImageDestinationFinalize(dest)
            }
            return img
        } catch {
            return nil
        }
    }
}

/// The project library window content: what is on disk, the search, the selection and the rename field.
@MainActor
@Observable
final class LibraryModel {
    private static let groupModeKey = "LibraryGroupMode.v1"

    let host: AppModel
    private(set) var entries: [LibraryEntry] = []
    private(set) var folder: URL = ProjectsFolder.current
    private(set) var loaded = false
    var query = ""
    /// Current single-layer folder view: nil = library root (folders + ungrouped projects), non-nil = inside that folder.
    var activeFolder: String? {
        didSet {
            selection = nil
            renaming = nil
        }
    }
    /// User-created folders that may be empty (persisted as a lightweight name index, never on disk as folders).
    private(set) var customFolders: [String] = []
    var groupMode: LibraryLogic.GroupMode {
        didSet {
            guard RecordingDefaults.remembering else { return }
            UserDefaults.standard.set(groupMode.rawValue, forKey: Self.groupModeKey)
        }
    }
    /// `nil` = all, `""` = ungrouped, `"<name>"` = specific group (active in `.project` mode).
    var selectedGroupFilter: String? = nil
    var selection: String?
    /// The entry whose name is being edited in place.
    var renaming: String?
    private(set) var thumbnails: [String: CGImage] = [:]
    /// Set by the controller: open a package in the editor.
    @ObservationIgnored var onOpen: ((URL) -> Void)?
    @ObservationIgnored var onError: ((Error) -> Void)?

    @ObservationIgnored private var watcher: PackageWatcher?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var thumbKeys: [String: String] = [:]
    @ObservationIgnored private var thumbTasks: [String: Task<Void, Never>] = [:]

    /// A fixed folder instead of the person's projects folder (snapshots).
    @ObservationIgnored private let fixedFolder: URL?
    @ObservationIgnored private let folderIndexURL: URL?

    static var defaultFolderIndexURL: URL {
        IPCPaths.supportDirectory.appendingPathComponent("library-folders.json")
    }

    init(host: AppModel, folder: URL? = nil, folderIndexURL: URL? = nil) {
        self.host = host
        self.fixedFolder = folder
        // Fixed folders (tests, snapshots) stay in memory unless an index URL is given explicitly.
        self.folderIndexURL = folderIndexURL ?? (folder == nil ? Self.defaultFolderIndexURL : nil)
        if RecordingDefaults.remembering,
           let raw = UserDefaults.standard.string(forKey: Self.groupModeKey),
           let mode = LibraryLogic.GroupMode(rawValue: raw) {
            self.groupMode = mode
        } else {
            self.groupMode = .project
        }
        loadCustomFolders()
        observeHost()
    }

    var groups: [LibraryGroupSummary] { ProjectLibrary.groups(in: entries) }

    var ungroupedCount: Int {
        entries.reduce(0) { $0 + (ProjectGroupNaming.normalize($1.group) == nil ? 1 : 0) }
    }

    // MARK: Single-layer folder view

    var folderSummaries: [LibraryLogic.FolderSummary] {
        LibraryLogic.folders(in: entries, customFolders: customFolders)
    }

    var allFolderNames: [String] {
        LibraryLogic.allFolderNames(in: entries, customFolders: customFolders)
    }

    var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Root view projects (ungrouped only); when searching, matches across every folder.
    var rootProjects: [LibraryEntry] {
        isSearching ? ProjectLibrary.filter(entries, query: query) : LibraryLogic.ungrouped(entries)
    }

    var activeFolderEntries: [LibraryEntry] {
        guard let name = activeFolder else { return [] }
        return LibraryLogic.entries(entries, inFolder: name)
    }

    private struct FolderIndexFile: Codable { var folders: [String] }

    private func loadCustomFolders() {
        guard let url = folderIndexURL, let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(FolderIndexFile.self, from: data) else { return }
        var seen = Set<String>()
        var out: [String] = []
        for raw in decoded.folders {
            guard let g = ProjectGroupNaming.normalize(raw), seen.insert(g.lowercased()).inserted else { continue }
            out.append(g)
        }
        customFolders = out
    }

    private func saveCustomFolders() {
        customFolders = Array(Set(customFolders)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard let folderIndexURL else { return }
        do {
            try FileManager.default.createDirectory(at: folderIndexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(FolderIndexFile(folders: customFolders))
            try data.write(to: folderIndexURL, options: .atomic)
        } catch { onError?(error) }
    }

    @discardableResult
    func createFolder(named raw: String) throws -> String {
        let name = try ProjectGroupNaming.validate(raw)
        if allFolderNames.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            throw LaochenError(.invalidValue, "文件夹「\(name)」已存在。")
        }
        customFolders.append(name)
        saveCustomFolders()
        return name
    }

    /// Renames the logical folder: every member project's `group` moves along, packages stay at the root on disk.
    func renameFolder(from oldName: String, to rawNew: String) throws {
        let newName = try ProjectGroupNaming.validate(rawNew)
        guard oldName.caseInsensitiveCompare(newName) != .orderedSame else { return }
        guard tryProjectFolderExists(oldName) else {
            throw LaochenError(.projectNotFound, "文件夹「\(oldName)」不存在。")
        }
        if allFolderNames.contains(where: { $0.caseInsensitiveCompare(newName) == .orderedSame }) {
            throw LaochenError(.invalidValue, "文件夹「\(newName)」已存在。")
        }
        _ = try host.renameGroup(from: oldName, to: newName, folder: folder)
        customFolders.removeAll { $0.caseInsensitiveCompare(oldName) == .orderedSame }
        customFolders.append(newName)
        saveCustomFolders()
        for i in entries.indices where ProjectGroupNaming.normalize(entries[i].group) == oldName {
            entries[i].group = newName
        }
        if activeFolder == oldName { activeFolder = newName }
        if selectedGroupFilter == oldName { selectedGroupFilter = newName }
        refresh()
    }

    /// Dissolves the folder only: its recordings return to the ungrouped root and are never deleted.
    func deleteFolder(_ name: String) throws {
        _ = try host.renameGroup(from: name, to: nil, folder: folder)
        customFolders.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
        saveCustomFolders()
        for i in entries.indices where ProjectGroupNaming.normalize(entries[i].group) == name {
            entries[i].group = nil
        }
        if activeFolder == name { activeFolder = nil }
        if selectedGroupFilter == name { selectedGroupFilter = nil }
        refresh()
    }

    private func tryProjectFolderExists(_ name: String) -> Bool {
        allFolderNames.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    @discardableResult
    func moveProject(path: String, toFolder name: String?) -> Bool {
        // Reuse an existing folder's exact spelling when moving case-insensitively.
        let target: String?
        if let normalized = ProjectGroupNaming.normalize(name) {
            target = allFolderNames.first { $0.caseInsensitiveCompare(normalized) == .orderedSame } ?? normalized
        } else {
            target = nil
        }
        do {
            let updated = try host.setGroup(path: path, to: target)
            if let i = entries.firstIndex(where: { $0.path == updated.path }) {
                entries[i] = updated
            }
            return true
        } catch {
            onError?(error)
            return false
        }
    }

    /// Shared by the library's "新建文件夹并移入" and the editor toolbar's native folder menu.
    /// Creates the logical folder only when needed, then moves through `ProjectLibraryHost` so open
    /// sessions and `project.json` stay in sync without moving packages on disk.
    @discardableResult
    func createFolderAndMove(path: String, named rawName: String) throws -> String {
        let trimmed = try ProjectGroupNaming.validate(rawName)
        let folderName: String
        if let existing = allFolderNames.first(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            folderName = existing
        } else {
            folderName = try createFolder(named: trimmed)
        }
        let updated = try host.setGroup(path: path, to: folderName)
        if let i = entries.firstIndex(where: { $0.path == updated.path }) {
            entries[i] = updated
        } else {
            entries.append(updated)
        }
        return folderName
    }

    /// Executes a dropped project payload onto a folder (`nil` = ungrouped root).
    @discardableResult
    func handleProjectDrop(_ payloads: [String], toFolder name: String?) -> Bool {
        guard let path = payloads.lazy.compactMap(ProjectDragPayload.parse).first else { return false }
        return moveProject(path: path, toFolder: name)
    }

    var visible: [LibraryEntry] {
        let searched = ProjectLibrary.filter(entries, query: query)
        guard groupMode == .project, let filter = selectedGroupFilter else { return searched }
        if filter.isEmpty {
            return searched.filter { ProjectGroupNaming.normalize($0.group) == nil }
        }
        return searched.filter { ProjectGroupNaming.normalize($0.group) == filter }
    }

    func sections(now: Date = Date()) -> [LibraryLogic.Section] {
        switch groupMode {
        case .project: LibraryLogic.projectSections(visible)
        case .date: LibraryLogic.sections(visible, now: now)
        }
    }

    func entry(_ path: String?) -> LibraryEntry? { path.flatMap { p in entries.first { $0.path == p } } }

    // MARK: Loading

    /// Starts watching the projects folder and scans it.
    func activate() {
        folder = fixedFolder ?? ProjectsFolder.current
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        watcher?.stop()
        watcher = PackageWatcher(directory: folder) { [weak self] in self?.refresh() }
        refresh()
    }

    /// Scans and draws every thumbnail before returning (snapshots).
    func loadNow() async {
        folder = fixedFolder ?? ProjectsFolder.current
        let folder = self.folder
        entries = await Task.detached { ProjectLibrary.scan(folder: folder) }.value
        loaded = true
        for e in entries where e.state == .ready {
            if let img = await ThumbnailStore.shared.image(for: e) { thumbnails[e.path] = img }
        }
    }

    func deactivate() { watcher?.stop(); watcher = nil }

    /// Rescans off the main thread (decoding many `project.json` files), then publishes the result.
    func refresh() {
        let folder = self.folder
        let extra = (host.recents.paths + host.openPaths).map { URL(fileURLWithPath: $0) }
        let recordingPath = host.recording.packagePath
        scanTask?.cancel()
        scanTask = Task { [weak self] in
            let found = await Task.detached { ProjectLibrary.scan(folder: folder, extra: extra, recordingPath: recordingPath) }.value
            guard !Task.isCancelled, let self else { return }
            self.entries = found
            self.loaded = true
            if let s = self.selection, !found.contains(where: { $0.path == s }) { self.selection = nil }
            if let filter = self.selectedGroupFilter {
                if filter.isEmpty {
                    if !found.contains(where: { ProjectGroupNaming.normalize($0.group) == nil }) {
                        self.selectedGroupFilter = nil
                    }
                } else if !found.contains(where: { ProjectGroupNaming.normalize($0.group) == filter }) {
                    self.selectedGroupFilter = nil
                }
            }
            self.loadThumbnails()
        }
    }

    private func observeHost() {
        withObservationTracking {
            _ = host.libraryRevision
            _ = host.recents
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.watcher != nil { self.refresh() }
                self.observeHost()
            }
        }
    }

    private func loadThumbnails() {
        for e in entries where e.state == .ready {
            let key = ThumbnailStore.cacheKey(path: e.path, modifiedAt: e.modifiedAt)
            guard thumbKeys[e.path] != key, thumbTasks[e.path] == nil else { continue }
            thumbTasks[e.path] = Task { [weak self] in
                let img = await ThumbnailStore.shared.image(for: e)
                guard let self else { return }
                self.thumbTasks[e.path] = nil
                self.thumbKeys[e.path] = key
                if let img { self.thumbnails[e.path] = img }
            }
        }
    }

    // MARK: Actions

    func open(_ path: String) {
        guard let e = entry(path), e.state == .ready else { return }
        onOpen?(URL(fileURLWithPath: path))
    }

    func openSelection() { if let s = selection { open(s) } }

    func beginRename(_ path: String) {
        guard let e = entry(path), e.state != .recording else { return }
        selection = path
        renaming = path
    }

    func commitRename(_ path: String, to name: String) {
        renaming = nil
        guard let e = entry(path), name.trimmingCharacters(in: .whitespacesAndNewlines) != e.name else { return }
        do {
            let renamed = try host.rename(path: path, to: name)
            if selection == path { selection = renamed.path }
            if let img = thumbnails.removeValue(forKey: path) { thumbnails[renamed.path] = img }
        } catch { onError?(error) }
    }

    func duplicate(_ path: String) {
        do {
            let copy = try host.duplicate(path: path)
            selection = copy.path
        } catch { onError?(error) }
    }

    func setGroup(path: String, group: String?) {
        do {
            let updated = try host.setGroup(path: path, to: group)
            if let i = entries.firstIndex(where: { $0.path == path }) {
                entries[i] = updated
            }
        } catch { onError?(error) }
    }

    func renameGroup(from oldName: String, to newName: String?) {
        do {
            let report = try host.renameGroup(from: oldName, to: newName, folder: folder)
            for i in entries.indices where ProjectGroupNaming.normalize(entries[i].group) == oldName {
                entries[i].group = report.to
            }
            if selectedGroupFilter == oldName {
                selectedGroupFilter = report.to
            }
        } catch { onError?(error) }
    }

    func libraryOrganizePrompt(request: String) -> String {
        AgentPromptBuilder.buildLibraryOrganizePrompt(
            folderPath: folder.path,
            cliPath: AgentPanelModel.resolveCLI(),
            existingGroups: groups.map(\.name),
            totalProjects: entries.count,
            ungroupedCount: ungroupedCount,
            request: request
        )
    }

    func trash(_ path: String) {
        let next = LibraryLogic.neighbour(of: path, in: visible)
        do {
            try host.trash(path: path)
            thumbnails[path] = nil
            if selection == path { selection = next }
        } catch { onError?(error) }
    }

    func trashSelection() { if let s = selection { trash(s) } }

    func reveal(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }

    func revealFolder() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }

    /// Changes where new recordings go and what the library lists.
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        panel.prompt = "使用此文件夹"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        ProjectsFolder.set(url.standardizedFileURL.path == ProjectsFolder.defaultURL.standardizedFileURL.path ? nil : url)
        activate()
    }

    func useDefaultFolder() {
        ProjectsFolder.set(nil)
        activate()
    }

    /// Moves the selection with the arrow keys (left/right in reading order).
    func moveSelection(by delta: Int) {
        let list = visible
        guard !list.isEmpty else { return }
        guard let s = selection, let i = list.firstIndex(where: { $0.path == s }) else {
            selection = (delta >= 0 ? list.first : list.last)?.path
            return
        }
        selection = list[min(max(i + delta, 0), list.count - 1)].path
    }

    /// A `.laochen` opens; a video becomes a new project in the projects folder, named after the file.
    func drop(_ urls: [URL]) {
        for url in urls {
            switch LibraryLogic.dropAction(url) {
            case .open(let u): onOpen?(u)
            case .importVideo(let u): importVideo(u)
            case .ignore: break
            }
        }
    }

    func importVideo(_ url: URL) {
        let folder = self.folder
        Task {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let base = (try? ProjectNaming.validate(url.deletingPathExtension().lastPathComponent)) ?? "导入的视频"
                let name = ProjectNaming.availableURL(in: folder, name: base).deletingPathExtension().lastPathComponent
                let session = try await host.createProject(name: name, directory: folder.path, fromVideo: url.path)
                onOpen?(session.package.url)
            } catch { onError?(error) }
        }
    }
}
