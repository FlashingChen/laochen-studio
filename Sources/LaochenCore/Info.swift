import Foundation

public struct ProjectInfo: Codable, Equatable, Sendable {
    public var name: String
    public var group: String?
    public var path: String
    public var schemaVersion: Int
    public var timelineDuration: Double
    public var sourceDuration: Double
    public var screenSize: [Int]?
    public var screenFps: Double?
    public var clips: Int
    public var zoomSegments: Int
    public var tiltSegments: Int
    public var cameraSegments: Int
    /// The camera recording, nil when the project has none.
    public var camera: CameraSource?
    public var tracks: TracksInfo
    public var cursor: CursorSettings
    public var style: StyleSettings
    public var audio: AudioSettings
    public var export: ExportSettings
    public var canUndo: Bool
    public var canRedo: Bool
    public var checkpoints: Int

    public init(project p: Project, package: ProjectPackage, session: EditSession, checkpoints: Int) {
        name = p.name
        group = ProjectGroupNaming.normalize(p.group)
        path = package.url.path
        schemaVersion = p.schemaVersion
        timelineDuration = p.timelineDuration
        sourceDuration = p.sources.screen.duration
        screenSize = p.sources.screen.size
        screenFps = p.sources.screen.fps
        clips = p.timeline.clips.count
        zoomSegments = p.zoomSegments.count
        tiltSegments = p.tiltSegments.count
        cameraSegments = p.camera.segments.count
        camera = p.sources.camera
        tracks = package.tracks(for: p)
        cursor = p.cursor
        style = p.style
        audio = p.audio
        export = p.export
        canUndo = session.canUndo
        canRedo = session.canRedo
        self.checkpoints = checkpoints
    }
}
