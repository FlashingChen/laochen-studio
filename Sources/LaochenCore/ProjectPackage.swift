import Foundation

public struct TracksInfo: Codable, Equatable, Sendable {
    public var screen: String?
    public var mic: String?
    public var system: String?
    public var cursor: String?
    public var camera: String?
}

public struct CheckpointInfo: Codable, Equatable, Sendable {
    public var name: String
    public var note: String?
    public var createdAt: Date
    public var timelineDuration: Double
    public var clips: Int
    public var zoomSegments: Int
}

struct CheckpointFile: Codable {
    var name: String
    var note: String?
    var createdAt: Date
    var project: Project
}

/// A `Name.laochen/` folder: `project.json`, the source tracks and `checkpoints/`.
public struct ProjectPackage: Sendable, Equatable {
    public static let projectFileName = "project.json"
    public static let checkpointsFolderName = "checkpoints"
    public static let packageExtension = "laochen"

    public let url: URL

    public init(url: URL) { self.url = url.standardizedFileURL }

    public var projectFileURL: URL { url.appendingPathComponent(Self.projectFileName) }
    public var checkpointsURL: URL { url.appendingPathComponent(Self.checkpointsFolderName, isDirectory: true) }

    // MARK: Create / open / save

    /// Creates a new package folder and writes the first `project.json`.
    public static func create(at url: URL, project: Project) throws -> ProjectPackage {
        let pkg = ProjectPackage(url: url)
        if FileManager.default.fileExists(atPath: pkg.url.path) {
            throw LaochenError(.projectExists, "\(pkg.url.path) already exists.", hint: "Choose another name, or open it with `laochen project open`.")
        }
        do {
            try FileManager.default.createDirectory(at: pkg.checkpointsURL, withIntermediateDirectories: true)
        } catch {
            throw LaochenError(.ioError, "Could not create \(pkg.url.path): \(error.localizedDescription)")
        }
        try pkg.save(project)
        return pkg
    }

    /// Creates the package folder without a `project.json`. Recording fills the folder and writes the
    /// project when it stops, because a project needs a video duration.
    public static func createEmpty(at url: URL) throws -> ProjectPackage {
        let pkg = ProjectPackage(url: url)
        if FileManager.default.fileExists(atPath: pkg.url.path) {
            throw LaochenError(.projectExists, "\(pkg.url.path) already exists.", hint: "Choose another --out path.")
        }
        do {
            try FileManager.default.createDirectory(at: pkg.checkpointsURL, withIntermediateDirectories: true)
        } catch {
            throw LaochenError(.ioError, "Could not create \(pkg.url.path): \(error.localizedDescription)")
        }
        return pkg
    }

    public static func open(at url: URL) throws -> (package: ProjectPackage, project: Project) {
        let pkg = ProjectPackage(url: url)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: pkg.url.path, isDirectory: &isDir), isDir.boolValue,
              FileManager.default.fileExists(atPath: pkg.projectFileURL.path) else {
            throw LaochenError(.projectNotFound, "No project at \(pkg.url.path).",
                               hint: "A project is a folder named Name.laochen that contains project.json.")
        }
        let data: Data
        do { data = try Data(contentsOf: pkg.projectFileURL) }
        catch { throw LaochenError(.ioError, "Could not read project.json: \(error.localizedDescription)") }
        let project: Project
        do { project = try ProjectCoding.decoder().decode(Project.self, from: data) }
        catch let e as DecodingError { throw LaochenError(.invalidProject, "project.json is invalid. \(describe(e))") }
        catch { throw LaochenError(.invalidProject, "project.json is invalid: \(error.localizedDescription)") }
        try project.validate()
        return (pkg, project)
    }

    /// Validates and writes `project.json` atomically (temp file + rename).
    public func save(_ project: Project) throws {
        try project.validate()
        do {
            let data = try ProjectCoding.encoder().encode(project)
            try data.write(to: projectFileURL, options: .atomic)
        } catch {
            throw LaochenError(.ioError, "Could not write project.json: \(error.localizedDescription)")
        }
    }

    public func tracks(for project: Project) -> TracksInfo {
        func path(_ file: String?) -> String? {
            guard let file else { return nil }
            let u = url.appendingPathComponent(file)
            return FileManager.default.fileExists(atPath: u.path) ? u.path : nil
        }
        return TracksInfo(screen: path(project.sources.screen.file), mic: path(project.sources.mic?.file),
                          system: path(project.sources.system?.file), cursor: path(project.sources.cursor?.file),
                          camera: path(project.sources.camera?.file))
    }

    // MARK: Checkpoints

    static func validateCheckpointName(_ name: String) throws {
        let bad = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty, name.count <= 100,
              !name.hasPrefix("."), name.rangeOfCharacter(from: bad) == nil else {
            throw LaochenError(.invalidCheckpointName, "Invalid checkpoint name \"\(name)\".",
                               hint: "Use 1 to 100 characters, not starting with a dot and without / \\ or :.")
        }
    }

    private func checkpointURL(_ name: String) -> URL {
        checkpointsURL.appendingPathComponent(name + ".json")
    }

    /// Stores a copy of the project state under `name`. Sources never change, so this is enough.
    @discardableResult
    public func createCheckpoint(name: String, note: String?, project: Project, now: Date = Date()) throws -> CheckpointInfo {
        try Self.validateCheckpointName(name)
        let target = checkpointURL(name)
        guard !FileManager.default.fileExists(atPath: target.path) else {
            throw LaochenError(.checkpointExists, "Checkpoint \"\(name)\" already exists.", hint: "Pick another name.")
        }
        let file = CheckpointFile(name: name, note: note, createdAt: now, project: project)
        do {
            try FileManager.default.createDirectory(at: checkpointsURL, withIntermediateDirectories: true)
            try ProjectCoding.encoder().encode(file).write(to: target, options: .atomic)
        } catch {
            throw LaochenError(.ioError, "Could not write checkpoint: \(error.localizedDescription)")
        }
        return Self.info(file)
    }

    public func listCheckpoints() throws -> [CheckpointInfo] {
        guard FileManager.default.fileExists(atPath: checkpointsURL.path) else { return [] }
        let urls = (try? FileManager.default.contentsOfDirectory(at: checkpointsURL, includingPropertiesForKeys: nil)) ?? []
        let files = urls.filter { $0.pathExtension == "json" }.compactMap { u -> CheckpointFile? in
            guard let data = try? Data(contentsOf: u) else { return nil }
            return try? ProjectCoding.decoder().decode(CheckpointFile.self, from: data)
        }
        return files.sorted { $0.createdAt < $1.createdAt }.map(Self.info)
    }

    public func loadCheckpoint(name: String) throws -> Project {
        try Self.validateCheckpointName(name)
        guard let data = try? Data(contentsOf: checkpointURL(name)) else {
            throw LaochenError(.checkpointNotFound, "No checkpoint named \"\(name)\".", hint: "Run `laochen checkpoint list`.")
        }
        do { return try ProjectCoding.decoder().decode(CheckpointFile.self, from: data).project }
        catch { throw LaochenError(.invalidProject, "Checkpoint \"\(name)\" is unreadable: \(error.localizedDescription)") }
    }

    private static func info(_ f: CheckpointFile) -> CheckpointInfo {
        CheckpointInfo(name: f.name, note: f.note, createdAt: f.createdAt, timelineDuration: f.project.timelineDuration,
                       clips: f.project.timeline.clips.count, zoomSegments: f.project.zoomSegments.count)
    }
}
