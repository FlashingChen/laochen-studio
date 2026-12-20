import Foundation

// The project library: every `.laochen` package in the projects folder plus recently opened ones elsewhere,
// read without opening them in the host. Pure file reads; the host decides what to do with the result.

/// What a package on disk is.
public enum ProjectState: String, Codable, Sendable {
    /// `project.json` is there and valid.
    case ready
    /// The host is recording into it right now.
    case recording
    /// No `project.json`: a recording that never stopped (crash, power loss) or an empty folder.
    case incomplete
    /// `project.json` exists but cannot be read.
    case unreadable
}

public struct LibraryEntry: Codable, Equatable, Sendable, Identifiable {
    public var id: String { path }
    public var path: String
    /// The project's name, or the folder name when there is no readable project.
    public var name: String
    /// Logical group/collection stored in `project.json`. Nil means uncategorized.
    public var group: String?
    public var state: ProjectState
    public var createdAt: Date?
    /// Last change to `project.json` (or to the folder when there is none).
    public var modifiedAt: Date
    /// Timeline duration (after cuts and speed changes).
    public var duration: Double?
    public var sourceDuration: Double?
    public var screenSize: [Int]?
    public var aspect: String?
    public var clips: Int?
    public var zoomSegments: Int?
    public var hasMic: Bool
    public var hasCamera: Bool
    /// Why the project is unreadable or incomplete.
    public var problem: String?

    public init(path: String, name: String, group: String? = nil, state: ProjectState, createdAt: Date?, modifiedAt: Date, duration: Double? = nil,
                sourceDuration: Double? = nil, screenSize: [Int]? = nil, aspect: String? = nil, clips: Int? = nil,
                zoomSegments: Int? = nil, hasMic: Bool = false, hasCamera: Bool = false, problem: String? = nil) {
        self.path = path; self.name = name; self.group = group; self.state = state; self.createdAt = createdAt; self.modifiedAt = modifiedAt
        self.duration = duration; self.sourceDuration = sourceDuration; self.screenSize = screenSize; self.aspect = aspect
        self.clips = clips; self.zoomSegments = zoomSegments; self.hasMic = hasMic; self.hasCamera = hasCamera; self.problem = problem
    }
}

public struct LibraryGroupSummary: Codable, Equatable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var count: Int
    public var latestModifiedAt: Date

    public init(name: String, count: Int, latestModifiedAt: Date) {
        self.name = name
        self.count = count
        self.latestModifiedAt = latestModifiedAt
    }
}

public enum ProjectLibrary {
    /// The marker a recording writes into its package until it stops (same name as `RecordingSession.marker`).
    public static let recordingMarker = "recording.json"

    public static func isPackage(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return url.pathExtension == ProjectPackage.packageExtension
            && FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// Reads one package. Nil when `url` is not a `.laochen` folder.
    public static func entry(at url: URL, recordingPath: String? = nil) -> LibraryEntry? {
        let url = url.standardizedFileURL
        guard isPackage(url) else { return nil }
        let fm = FileManager.default
        let pkg = ProjectPackage(url: url)
        let folderName = url.deletingPathExtension().lastPathComponent
        let folderAttrs = try? fm.attributesOfItem(atPath: url.path)
        let created = folderAttrs?[.creationDate] as? Date
        let folderModified = folderAttrs?[.modificationDate] as? Date ?? created ?? .distantPast

        if fm.fileExists(atPath: pkg.projectFileURL.path) {
            let modified = (try? fm.attributesOfItem(atPath: pkg.projectFileURL.path))?[.modificationDate] as? Date ?? folderModified
            do {
                let (_, p) = try ProjectPackage.open(at: url)
                return LibraryEntry(path: url.path, name: p.name, group: ProjectGroupNaming.normalize(p.group),
                                    state: .ready, createdAt: created, modifiedAt: modified,
                                    duration: p.timelineDuration, sourceDuration: p.sources.screen.duration,
                                    screenSize: p.sources.screen.size, aspect: p.export.aspect, clips: p.timeline.clips.count,
                                    zoomSegments: p.zoomSegments.count, hasMic: p.sources.mic != nil, hasCamera: p.sources.camera != nil)
            } catch {
                return LibraryEntry(path: url.path, name: folderName, state: .unreadable, createdAt: created, modifiedAt: modified,
                                    problem: (error as? LaochenError)?.message ?? error.localizedDescription)
            }
        }
        let recording = recordingPath.map { URL(fileURLWithPath: $0).standardizedFileURL.path == url.path } ?? false
        let marker = fm.fileExists(atPath: url.appendingPathComponent(recordingMarker).path)
        return LibraryEntry(path: url.path, name: folderName, state: recording ? .recording : .incomplete,
                            createdAt: created, modifiedAt: folderModified,
                            problem: recording ? nil : (marker ? "The recording did not stop cleanly, so it has no project."
                                                                : "The package has no project.json."))
    }

    /// The packages directly inside `folder`, plus `extra` packages (recently opened ones stored elsewhere),
    /// newest change first. Missing extras are skipped; duplicates are listed once.
    public static func scan(folder: URL?, extra: [URL] = [], recordingPath: String? = nil) -> [LibraryEntry] {
        var urls: [URL] = []
        if let folder {
            urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                 options: [.skipsHiddenFiles])) ?? []
        }
        var seen = Set<String>()
        var entries: [LibraryEntry] = []
        for u in urls + extra {
            let key = u.resolvingSymlinksInPath().standardizedFileURL.path
            guard seen.insert(key).inserted, let e = entry(at: URL(fileURLWithPath: key), recordingPath: recordingPath) else { continue }
            entries.append(e)
        }
        return sorted(entries)
    }

    public static func sorted(_ entries: [LibraryEntry]) -> [LibraryEntry] {
        entries.sorted { a, b in
            a.modifiedAt != b.modifiedAt ? a.modifiedAt > b.modifiedAt : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// Case- and diacritic-insensitive match on every word of `query` against the name or group.
    public static func filter(_ entries: [LibraryEntry], query: String) -> [LibraryEntry] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return entries }
        return entries.filter { e in
            words.allSatisfy { w in
                e.name.range(of: w, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                    || (e.group?.range(of: w, options: [.caseInsensitive, .diacriticInsensitive]) != nil)
            }
        }
    }

    /// Summary of non-empty groups across `entries`, sorted by latest modification time descending then name.
    public static func groups(in entries: [LibraryEntry]) -> [LibraryGroupSummary] {
        var byName: [String: (count: Int, latest: Date)] = [:]
        for e in entries {
            guard let g = ProjectGroupNaming.normalize(e.group) else { continue }
            if let existing = byName[g] {
                byName[g] = (existing.count + 1, max(existing.latest, e.modifiedAt))
            } else {
                byName[g] = (1, e.modifiedAt)
            }
        }
        return byName.map { LibraryGroupSummary(name: $0.key, count: $0.value.count, latestModifiedAt: $0.value.latest) }
            .sorted { a, b in
                a.latestModifiedAt != b.latestModifiedAt
                    ? a.latestModifiedAt > b.latestModifiedAt
                    : a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }
}

public enum ProjectGroupNaming {
    public static let maxLength = 80

    public static func normalize(_ name: String?) -> String? {
        guard let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    public static func validate(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxLength,
              trimmed.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw LaochenError(.invalidValue, "Invalid project group \"\(name)\".",
                               hint: "Use 1 to \(maxLength) characters without control characters.")
        }
        return trimmed
    }
}

// MARK: - Names

public enum ProjectNaming {
    public static let maxLength = 120

    /// A valid project (and folder) name, trimmed. Slashes and colons would change the path; a leading dot hides it.
    public static func validate(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let bad = CharacterSet(charactersIn: "/:\\").union(.controlCharacters)
        guard !trimmed.isEmpty, trimmed.count <= maxLength, !trimmed.hasPrefix("."), trimmed.rangeOfCharacter(from: bad) == nil else {
            throw LaochenError(.invalidValue, "Invalid project name \"\(name)\".",
                               hint: "Use 1 to \(maxLength) characters, not starting with a dot and without / \\ or :.")
        }
        return trimmed
    }

    /// `<dir>/<name>.laochen`, or `<name> 2`, `<name> 3`, ... when taken.
    public static func availableURL(in directory: URL, name: String, exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        func url(_ n: String) -> URL {
            directory.appendingPathComponent(n + "." + ProjectPackage.packageExtension, isDirectory: true).standardizedFileURL
        }
        if !exists(url(name)) { return url(name) }
        var i = 2
        while exists(url("\(name) \(i)")) { i += 1 }
        return url("\(name) \(i)")
    }

    /// "Demo" -> "Demo copy". A name that already ends in "copy" keeps it; `availableURL` numbers further copies.
    public static func copyName(_ name: String) -> String {
        name.hasSuffix(" copy") ? name : name + " copy"
    }
}

// MARK: - File operations (the host calls these; they never touch an open session)

public enum ProjectFiles {
    /// Moves a package folder to `<same dir>/<name>.laochen`. A change of case only is allowed on
    /// case-insensitive volumes (it goes through a temporary name).
    public static func movePackage(_ url: URL, toName name: String) throws -> URL {
        let fm = FileManager.default
        let from = url.standardizedFileURL
        let to = from.deletingLastPathComponent().appendingPathComponent(name + "." + ProjectPackage.packageExtension, isDirectory: true)
            .standardizedFileURL
        if to.path == from.path { return from }
        let sameItem = to.path.lowercased() == from.path.lowercased()
        if fm.fileExists(atPath: to.path) && !sameItem {
            throw LaochenError(.projectExists, "A project named \"\(name)\" already exists in \(from.deletingLastPathComponent().path).",
                               hint: "Pick another name.")
        }
        do {
            if sameItem {
                let temp = from.deletingLastPathComponent().appendingPathComponent(".rename-\(UUID().uuidString).laochen")
                try fm.moveItem(at: from, to: temp)
                try fm.moveItem(at: temp, to: to)
            } else {
                try fm.moveItem(at: from, to: to)
            }
        } catch {
            throw LaochenError(.ioError, "Could not rename \(from.lastPathComponent): \(error.localizedDescription)")
        }
        return to
    }

    /// Sets the name stored in a CLOSED package's `project.json`.
    public static func writeName(_ name: String, package url: URL) throws {
        let (pkg, project) = try ProjectPackage.open(at: url)
        guard project.name != name else { return }
        var p = project
        p.name = name
        try pkg.save(p)
    }

    /// Sets the group stored in a CLOSED package's `project.json`.
    public static func writeGroup(_ group: String?, package url: URL) throws {
        let (pkg, project) = try ProjectPackage.open(at: url)
        guard project.group != group else { return }
        var p = project
        p.group = group
        try pkg.save(p)
    }

    /// Copies a ready package next to itself as `<name> copy` (or `name`), with the new name in `project.json`.
    /// On APFS the copy is a clone, so large source files take no extra space until they differ.
    public static func duplicate(_ url: URL, name: String? = nil) throws -> URL {
        let (_, project) = try ProjectPackage.open(at: url)
        let base = try ProjectNaming.validate(name ?? ProjectNaming.copyName(project.name))
        let target = ProjectNaming.availableURL(in: url.deletingLastPathComponent(), name: base)
        do { try FileManager.default.copyItem(at: url, to: target) }
        catch { throw LaochenError(.ioError, "Could not copy \(url.lastPathComponent): \(error.localizedDescription)") }
        do {
            try writeName(target.deletingPathExtension().lastPathComponent, package: target)
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
        return target
    }
}

// MARK: - Recently opened

public struct RecentProject: Codable, Equatable, Sendable {
    public var path: String
    public var openedAt: Date
    public init(path: String, openedAt: Date) { self.path = path; self.openedAt = openedAt }
}

/// Most recently opened projects, newest first, at most `limit`. Stored by the host as `recents.json`.
public struct RecentProjects: Codable, Equatable, Sendable {
    public static let limit = 20
    public private(set) var items: [RecentProject] = []

    public init(items: [RecentProject] = []) { self.items = Array(items.prefix(Self.limit)) }

    public var paths: [String] { items.map(\.path) }

    public mutating func touch(_ path: String, at date: Date = Date()) {
        items.removeAll { $0.path == path }
        items.insert(RecentProject(path: path, openedAt: date), at: 0)
        if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
    }

    public mutating func remove(_ path: String) { items.removeAll { $0.path == path } }

    /// A renamed package keeps its place in the list.
    public mutating func move(_ from: String, to: String) {
        guard let i = items.firstIndex(where: { $0.path == from }) else { return }
        items.removeAll { $0.path == to }
        let j = items.firstIndex(where: { $0.path == from }) ?? i
        items[j].path = to
    }

    /// Drops entries whose package is gone.
    public mutating func prune(exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) {
        items.removeAll { !exists($0.path) }
    }

    public static func load(from url: URL) -> RecentProjects {
        guard let data = try? Data(contentsOf: url),
              let r = try? ProjectCoding.decoder().decode(RecentProjects.self, from: data) else { return RecentProjects() }
        return RecentProjects(items: r.items)
    }

    public func save(to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? ProjectCoding.encoder().encode(self).write(to: url, options: .atomic)
    }
}
