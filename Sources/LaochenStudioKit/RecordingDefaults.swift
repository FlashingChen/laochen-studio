import Foundation
import LaochenCore
import LaochenRender

/// What the person last chose in the editor, applied to the next recording started from the GUI:
/// the stage aspect, the aspects one export writes, and the camera look (per-aspect layouts, mirror, roundness).
/// Only edits made by a person in the GUI are remembered; the CLI and agents never change it.
struct RecordingDefaults: Codable, Equatable {
    var aspect: String?
    var exportAspects: [String]?
    var layouts: [String: CameraLayout]?
    var mirror: Bool?
    var roundness: Double?

    static let key = "RecordingDefaults.v1"
    /// Off in snapshot runs, so rendering a view never changes what the next recording looks like.
    nonisolated(unsafe) static var remembering = true

    static func load(_ defaults: UserDefaults = .standard) -> RecordingDefaults {
        guard let data = defaults.data(forKey: key), let value = try? JSONDecoder().decode(RecordingDefaults.self, from: data) else {
            return RecordingDefaults()
        }
        return value
    }

    func save(_ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    /// The remembered values updated with what `project` has now. Camera values only count when the project has a
    /// camera (otherwise they are the model's defaults, not a choice).
    func updated(from project: Project) -> RecordingDefaults {
        var next = self
        next.aspect = project.export.aspect
        next.exportAspects = project.export.exportAspects
        if project.sources.camera != nil {
            next.layouts = project.camera.layouts
            next.mirror = project.camera.mirror
            next.roundness = project.camera.roundness
        }
        return next
    }

    /// Ops that bring a new project to the remembered look. Camera ops are left out when it has no camera.
    func ops(for project: Project) -> [EditOp] {
        var ops: [EditOp] = []
        let known = Set(AspectRatio.allCases.map(\.rawValue))
        let aspect = self.aspect.flatMap { known.contains($0) ? $0 : nil }
        let exports = exportAspects.flatMap { list in list.allSatisfy(known.contains) && !list.isEmpty ? list : nil }
        if (aspect != nil && aspect != project.export.aspect) || (exports != nil && exports != project.export.exportAspects) {
            ops.append(.outputSet(OutputSetOp(aspect: aspect, exportAspects: exports)))
        }
        if project.sources.camera != nil {
            if let layouts {
                for key in layouts.keys.sorted() where known.contains(key) {
                    let l = layouts[key]!
                    ops.append(.cameraSet(CameraSetOp(aspect: key, center: l.center, size: l.size, focus: l.focus)))
                }
            }
            if mirror != nil || roundness != nil {
                ops.append(.cameraSet(CameraSetOp(mirror: mirror, roundness: roundness)))
            }
        }
        return ops
    }

    /// Called after every successful write; remembers it when a person made it and it touched what is remembered.
    static func remember(after ops: [EditOp], author: EditAuthor, project: Project, defaults: UserDefaults = .standard) {
        guard remembering, author == .user else { return }
        let touches = ops.contains { op in
            switch op { case .outputSet, .cameraSet: true; default: false }
        }
        guard touches else { return }
        RecordingDefaults.load(defaults).updated(from: project).save(defaults)
    }
}

/// Persisted user choices from the Record HUD, restored whenever the HUD reopens.
/// Respects `RecordingDefaults.remembering` so snapshot renders never overwrite user settings.
struct RecordHUDPrefs: Codable, Equatable {
    var mic: Bool = false
    var systemAudio: Bool = false
    var camera: Bool = false
    var cameraID: String? = nil
    var source: Int = RecordModel.Source.display.rawValue

    static let key = "RecordHUDPrefs.v1"

    static func load(_ defaults: UserDefaults = .standard) -> RecordHUDPrefs {
        guard let data = defaults.data(forKey: key),
              let value = try? JSONDecoder().decode(RecordHUDPrefs.self, from: data) else {
            return RecordHUDPrefs()
        }
        return value
    }

    func save(_ defaults: UserDefaults = .standard) {
        guard RecordingDefaults.remembering else { return }
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.key)
        }
    }
}
