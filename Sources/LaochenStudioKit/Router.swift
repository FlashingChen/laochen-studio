import Foundation
import LaochenCapture
import LaochenCore
import LaochenIPC
import LaochenRender

/// Maps IPC methods to model operations. Pure plumbing: all rules live in LaochenCore.
@MainActor
final class Router {
    static let version: String = {
        if let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
            let trimmed = short.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return "dev"
    }()

    private let model: AppModel
    private let quit: @MainActor () -> Void
    private let actionApprover: any ActionApproving
    private let actionExecutor: @Sendable ([ActionStep], ActionCancellationToken) async throws -> ActionRunReport
    private let snapshotProvider: @MainActor (String, Bool, Double, URL) async throws -> WindowSnapshot
    private let windowResolver: @MainActor (String) async throws -> WindowTarget
    private let windowActivator: @MainActor (WindowTarget) async -> Bool
    private let approvalTimeout: TimeInterval
    private var recording: RecordingController { model.recording }
    private var exports: ExportManager { model.exports }

    init(
        model: AppModel,
        quit: @escaping @MainActor () -> Void,
        actionApprover: (any ActionApproving)? = nil,
        approvalTimeout: TimeInterval = ActApprovalHUDController.defaultApprovalTimeout,
        actionExecutor: @escaping @Sendable ([ActionStep], ActionCancellationToken) async throws -> ActionRunReport = { steps, cancellation in
            try await ActionRunner.run(steps, cancellation: cancellation)
        },
        windowResolver: (@MainActor (String) async throws -> WindowTarget)? = nil,
        windowActivator: (@MainActor (WindowTarget) async -> Bool)? = nil,
        snapshotProvider: (@MainActor (String, Bool, Double, URL) async throws -> WindowSnapshot)? = nil
    ) {
        self.model = model
        self.quit = quit
        self.actionApprover = actionApprover ?? ActApprovalHUDController.shared
        self.approvalTimeout = approvalTimeout
        self.windowResolver = windowResolver ?? { query in try await CaptureTargets.findWindow(query: query) }
        self.windowActivator = windowActivator ?? { target in await CaptureTargets.activateWindow(target) }
        self.snapshotProvider = snapshotProvider ?? { query, grid, step, output in
            try await CaptureTargets.snapshotWindow(query: query, grid: grid, gridStep: step, output: output)
        }
        self.actionExecutor = actionExecutor
    }

    private func ensureWindowFrontmost(_ target: WindowTarget) async throws {
        guard await windowActivator(target) else {
            throw LaochenError(.windowNotFrontmost, "Could not bring the target window to the front.",
                               hint: "Uncover the window, grant Accessibility permission, and retry. No input events were sent.")
        }
    }

    func handle(_ request: IPCRequest) async -> IPCResponse {
        do {
            return IPCResponse(id: request.id, result: try await dispatch(request))
        } catch let e as LaochenError {
            return IPCResponse(id: request.id, error: IPCError(code: e.code.rawValue, message: e.message, hint: e.hint))
        } catch let e as DecodingError {
            return IPCResponse(id: request.id, error: IPCError(code: ErrorCode.invalidRequest.rawValue, message: describe(e)))
        } catch {
            return IPCResponse(id: request.id, error: IPCError(code: ErrorCode.internalError.rawValue, message: "\(error)"))
        }
    }

    // MARK: Params

    private struct NewParams: Decodable { var name: String; var directory: String; var fromVideo: String? }
    private struct PathParams: Decodable { var path: String }
    private struct NameParams: Decodable { var name: String }
    private struct DuplicateParams: Decodable { var name: String? }
    private struct ListParams: Decodable { var folder: String?; var group: String? }
    private struct GroupSetParams: Decodable { var group: String? }
    private struct GroupRenameParams: Decodable { var from: String; var to: String?; var folder: String? }
    private struct ProjectBatchParams: Decodable { var ops: [LibraryBatchOp]; var stopOnError: Bool? }
    private struct TimesParams: Decodable { var times: [Double] }
    private struct StepsParams: Decodable { var steps: Int? }
    private struct CheckpointParams: Decodable { var name: String; var note: String? }
    private struct RangeParams: Decodable { var start: Double?; var end: Double?; var source: Bool? }
    private struct RegenerateParams: Decodable {
        var start: Double?; var end: Double?; var source: Bool?
        var params: AutoZoomParameters?
    }
    private struct MomentsParams: Decodable {
        var kind: String?; var from: Double?; var to: Double?; var source: Bool?; var dedupe: Double?
    }
    private struct RenderFrameParams: Decodable {
        var time: Double; var out: String; var width: Int?; var aspect: String?; var source: Bool?; var layer: String?
    }
    private struct RenderGridParams: Decodable {
        var times: [Double]?
        var autoCount: Int?
        var from: Double?
        var to: Double?
        var every: Double?
        var source: Bool?
        var layer: String?
        var out: String
        var tileWidth: Int?
        var columns: Int?
        var aspect: String?
    }
    private struct ExportStartParams: Decodable {
        var out: String; var codec: String?; var aspect: String?; var aspects: [String]?; var resolution: String?; var fps: Double?
        var start: Double?; var end: Double?
        /// Optional output format: `"mp4"` (default) or `"gif"`.
        var format: String?
        /// GIF export width in pixels (160–1920, default 900).
        var width: Int?
        /// GIF render layer: `composed` (default), `cursor`, or `clean`.
        var layer: String?
        /// Also write the whole camera picture (same cuts, speed and range) to this file.
        var cameraOut: String?
    }
    private struct ExportGifParams: Decodable {
        var out: String; var start: Double?; var end: Double?; var aspect: String?; var width: Int?; var fps: Double?; var layer: String?
    }
    private struct JobParams: Decodable { var job: String? }
    private struct IdleParams: Decodable {
        var start: Double?; var end: Double?; var source: Bool?
        var mode: String?; var minDuration: Double?; var factor: Double?; var padding: Double?; var list: Bool?
    }
    private struct ActRunParams: Decodable {
        var steps: [ActionStep]
        var targetWindow: String?
        var coordinateSpace: ActionCoordinateSpace?
    }
    private struct TrackListParams: Decodable { var track: String? }
    private struct TrackReplaceParams: Decodable {
        var track: String
        var from: String
        var start: Double?
        var end: Double?
        var all: Bool?
        var source: Bool?
        var fromStart: Double?
        var fromEnd: Double?
        var fit: String?
        var regenerateZoom: Bool?
    }
    private struct TrackRevertParams: Decodable { var id: String }
    private struct TrackClearParams: Decodable { var track: String }

    private func params<T: Decodable>(_ request: IPCRequest, _ type: T.Type) throws -> T {
        do { return try (request.params ?? .object([:])).decoded(T.self) }
        catch let e as DecodingError { throw LaochenError(.invalidRequest, describe(e)) }
    }

    private func describe(_ e: DecodingError) -> String {
        switch e {
        case .keyNotFound(let k, _): "Missing parameter \"\(k.stringValue)\"."
        case .typeMismatch(_, let c), .valueNotFound(_, let c), .dataCorrupted(let c): "Invalid parameters: \(c.debugDescription)"
        @unknown default: "Invalid parameters."
        }
    }

    private func maskOpObject(_ opName: String, from params: JSONValue?) -> [String: JSONValue] {
        var obj = params?.objectValue ?? [:]
        obj["op"] = .string(opName)
        return obj
    }

    private func encode<T: Encodable>(_ v: T) throws -> JSONValue {
        do { return try JSONValue(encoding: v) }
        catch { throw LaochenError(.internalError, "Could not encode result: \(error)") }
    }

    /// A writable output file path; its folder must exist.
    private func outputURL(_ path: String) throws -> URL {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path, isDirectory: &isDir), isDir.boolValue else {
            throw LaochenError(.ioError, "The folder for \(url.path) does not exist.", hint: "Create it first.")
        }
        return url
    }

    /// An optional user time range, as a source range. Both ends or neither.
    private func sourceRange(_ session: ProjectSession, start: Double?, end: Double?, source: Bool?) throws -> ClosedRange<Double>? {
        switch (start, end) {
        case (nil, nil): return nil
        case (let s?, let e?): return try session.project.sourceRange(start: s, end: e, source: source ?? false)
        default: throw LaochenError(.missingArgument, "Give both start and end, or neither.")
        }
    }

    // MARK: Dispatch

    private func dispatch(_ request: IPCRequest) async throws -> JSONValue {
        switch request.method {
        case "ping":
            return ["pong": true, "pid": .number(Double(ProcessInfo.processInfo.processIdentifier))]

        case "app.status":
            return [
                "running": true,
                "pid": .number(Double(ProcessInfo.processInfo.processIdentifier)),
                "version": .string(Self.version),
                "socket": .string(IPCPaths.socketURL.path),
                "startedAt": try encode(model.startedAt),
                "openProjects": .array(model.openPaths.map(JSONValue.string)),
                "currentProject": model.currentPath.map(JSONValue.string) ?? .null,
                "gui": .bool(model.ui.showsWindows),
                "windows": .number(Double(model.ui.windowCount)),
                "activationPolicy": .string(model.ui.activationPolicy),
                "menus": .array(model.ui.menuTitles.map(JSONValue.string)),
            ]

        case "app.quit":
            if exports.hasRunning {
                throw LaochenError(.exportFailed, "An export is running.", hint: "Wait for it (`laochen export status`) or cancel it, so the file is not lost.")
            }
            if recording.isActive {
                throw LaochenError(.recordingActive, "A recording is running.", hint: "Run `laochen record stop` first, so the recording is saved.")
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                self.quit()
            }
            return ["quitting": true]

        case "project.new":
            let p = try params(request, NewParams.self)
            guard let video = p.fromVideo else {
                throw LaochenError(.videoRequired, "Creating a project needs a source video for now.",
                                   hint: "Pass --from-video <file>, or run `laochen record start` to record into a new project.")
            }
            let session = try await model.createProject(name: p.name, directory: p.directory, fromVideo: video)
            return try encode(session.info())

        case "project.open":
            let p = try params(request, PathParams.self)
            return try encode(model.open(path: p.path).info())

        case "project.info":
            return try encode(model.session(for: request.project).info())

        case "project.tracks":
            let s = try model.session(for: request.project)
            return try encode(s.package.tracks(for: s.project))

        case "project.moments":
            let p = try params(request, MomentsParams.self)
            let session = try model.session(for: request.project)
            let kind: MomentKind
            if let raw = p.kind {
                guard let parsed = MomentKind(rawValue: raw.lowercased().trimmingCharacters(in: .whitespaces)) else {
                    throw LaochenError(.invalidValue, "Unknown moment kind \"\(raw)\".", hint: "Use click, zoom, tilt, or all.")
                }
                kind = parsed
            } else {
                kind = .all
            }
            let dedupe = p.dedupe ?? 0.6
            guard dedupe.isFinite, dedupe >= 0 else {
                throw LaochenError(.invalidValue, "dedupe must be finite and non-negative.")
            }
            if let f = p.from, let t = p.to, t < f {
                throw LaochenError(.invalidRange, "Range end (\(t)) must be >= start (\(f)).")
            }
            let cursorTrack = session.package.loadEffectiveCursorTrack(for: session.project)
            let moments = ProjectMoments.extract(
                project: session.project,
                cursor: cursorTrack,
                kind: kind,
                from: p.from,
                to: p.to,
                source: p.source ?? false,
                dedupeWindow: dedupe
            )
            return [
                "project": .string(session.project.name),
                "count": .number(Double(moments.count)),
                "moments": try encode(moments),
            ]

        case "project.dump":
            let session = try model.session(for: request.project)
            let p = session.project
            return [
                "info": try encode(try session.info()),
                "tracks": try encode(session.package.tracks(for: p)),
                "clips": try encode(p.clipListings),
                "zooms": try encode(p.zoomListings),
                "tilts": try encode(p.tiltListings),
                "masks": try encode(p.maskListings),
                "camera": [
                    "settings": try encode(p.camera),
                    "segments": try encode(p.cameraListings),
                ],
                "style": try encode(p.style),
                "cursor": try encode(p.cursor),
                "audio": try encode(p.audio),
                "output": try encode(p.export),
                "mediaAssets": try encode(p.mediaAssets),
                "trackOverrides": try encode(p.trackOverrides),
                "checkpoints": try encode(try session.package.listCheckpoints()),
            ]

        case "project.batch":
            let p = try params(request, ProjectBatchParams.self)
            return try encode(try model.applyLibraryBatch(p.ops, stopOnError: p.stopOnError ?? false))

        case "project.list":
            let p = try params(request, ListParams.self)
            let folder = p.folder.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? ProjectsFolder.current
            return try encode(model.library(folder: folder, group: p.group))

        case "project.group.list":
            let p = try params(request, ListParams.self)
            let folder = p.folder.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? ProjectsFolder.current
            return ["groups": try encode(model.groups(folder: folder))]

        case "project.group.set":
            let p = try params(request, GroupSetParams.self)
            return try encode(try model.setGroup(path: request.project, to: p.group))

        case "project.group.rename":
            let p = try params(request, GroupRenameParams.self)
            let folder = p.folder.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? ProjectsFolder.current
            return try encode(try model.renameGroup(from: p.from, to: p.to, folder: folder))

        case "project.rename":
            let p = try params(request, NameParams.self)
            return try encode(model.rename(path: request.project, to: p.name))

        case "project.duplicate":
            let p = try params(request, DuplicateParams.self)
            return try encode(model.duplicate(path: request.project, name: p.name))

        case "project.trash":
            // The path is a required parameter, never the current project by default: trashing must be explicit.
            let p = try params(request, PathParams.self)
            return ["trashed": .string(try model.trash(path: p.path))]

        case "project.close":
            let closed = try model.close(path: request.project)
            return ["closed": .string(closed)]

        case "record.permissions":
            return try encode(PermissionStatus.current())

        case "record.list-targets":
            return try encode(await CaptureTargets.list())

        case "record.snapshot":
            struct P: Decodable { var window: String; var grid: Bool?; var gridStep: Double?; var out: String }
            let p = try params(request, P.self)
            let step = p.gridStep ?? 100
            try CaptureTargets.validateSnapshot(query: p.window, gridStep: step, output: p.out)
            return try encode(await snapshotProvider(p.window, p.grid ?? false, step, URL(fileURLWithPath: p.out)))

        case "record.start":
            let p = try params(request, RecordingController.StartParams.self)
            let status = try await recording.start(p, group: p.group)
            return try encode(status)

        case "record.status":
            return try encode(recording.status())

        case "record.pause":
            return try encode(try recording.pause())

        case "record.resume":
            return try encode(try recording.resume())

        case "act.run":
            let p = try params(request, ActRunParams.self)
            try ActionRunner.validate(p.steps)
            let space = p.coordinateSpace ?? .screen
            let trimmedTarget = p.targetWindow?.trimmingCharacters(in: .whitespacesAndNewlines)
            let activeTarget = (trimmedTarget?.isEmpty == false) ? trimmedTarget : nil
            try ActionWindowGeometry.validate(steps: p.steps, coordinateSpace: space, targetWindow: activeTarget)

            var initialFrame: ActionWindowFrame?
            if let query = activeTarget {
                let target = try await windowResolver(query)
                guard let frame = ActionWindowFrame(array: target.frame) else {
                    throw LaochenError(.targetNotFound, "Target window \"\(query)\" reported an invalid frame.")
                }
                try await ensureWindowFrontmost(target)
                initialFrame = frame
            }

            let previewSteps = try ActionWindowGeometry.resolve(
                steps: p.steps,
                coordinateSpace: space,
                windowFrame: initialFrame
            )
            let estimate = HumanMotion.estimate(steps: previewSteps, from: ActionRunner.currentPointerLocation())
            let decision = await actionApprover.requestApproval(estimate: estimate, timeout: approvalTimeout)
            switch decision {
            case .denied:
                throw LaochenError(
                    .userDenied,
                    "User denied permission for `laochen act` to control the mouse and keyboard.",
                    hint: "No mouse or keyboard events were sent. Re-run only when the user is ready to approve."
                )
            case .timedOut:
                throw LaochenError(
                    .approvalTimeout,
                    "Approval prompt timed out after \(Int(approvalTimeout.rounded())) seconds without a response.",
                    hint: "No mouse or keyboard events were sent. Retry when the user can click Approve."
                )
            case .approved:
                break
            }

            var executionSteps = previewSteps
            if let query = activeTarget, let expectedFrame = initialFrame {
                let currentTarget = try await windowResolver(query)
                guard let currentFrame = ActionWindowFrame(array: currentTarget.frame) else {
                    throw LaochenError(.targetNotFound, "Target window \"\(query)\" is no longer valid after approval.")
                }
                try ActionWindowGeometry.checkDrift(initial: expectedFrame, current: currentFrame, windowLabel: query)
                try await ensureWindowFrontmost(currentTarget)
                executionSteps = try ActionWindowGeometry.resolve(
                    steps: p.steps,
                    coordinateSpace: space,
                    windowFrame: currentFrame
                )
            }

            let cancellation = ActionCancellationToken()
            actionApprover.beginExecution(estimate: estimate, cancellation: cancellation)
            defer { actionApprover.endExecution() }
            let recordingPath = recording.packagePath
            let start = recordingPath == nil ? nil : recording.status().elapsed
            var report = try await actionExecutor(executionSteps, cancellation)
            if let recordingPath, recording.packagePath == recordingPath {
                report.startedAtSourceTime = start
                report.completedAtSourceTime = recording.status().elapsed
            }
            return try encode(report)

        case "record.stop":
            let outcome = try await recording.stop()
            var result: [String: JSONValue] = [
                "project": try encode(outcome.project.info()),
                "recording": try encode(outcome.status),
                "warnings": .array(outcome.warnings.map(JSONValue.string)),
            ]
            if let z = outcome.autoZoom { result["autoZoom"] = try encode(z) }
            return .object(result)

        case "zoom.regenerate":
            let p = try params(request, RegenerateParams.self)
            let session = try model.session(for: request.project)
            let range = try sourceRange(session, start: p.start, end: p.end, source: p.source)
            return try encode(session.regenerateZooms(range: range, params: p.params ?? AutoZoomParameters(), author: EditAuthor.parse(request.author)))

        case "edit.idle":
            let p = try params(request, IdleParams.self)
            let session = try model.session(for: request.project)
            var idle = IdleParameters()
            if let m = p.mode {
                guard let mode = IdleMode(rawValue: m) else {
                    throw LaochenError(.invalidValue, "mode must be speed-up or cut.")
                }
                idle.mode = mode
            }
            if let v = p.minDuration { idle.minDuration = v }
            if let v = p.factor { idle.factor = v }
            if let v = p.padding { idle.padding = v }
            let range = try sourceRange(session, start: p.start, end: p.end, source: p.source)
            return try encode(session.compressIdle(range: range, params: idle, listOnly: p.list ?? false, author: EditAuthor.parse(request.author)))

        case "render.frame":
            let p = try params(request, RenderFrameParams.self)
            let session = try model.session(for: request.project)
            let project = session.project, url = session.package.url
            let layer = try p.layer.map(RenderLayer.parse) ?? .composed
            let timelineTime: Double
            if p.source == true {
                let srcDur = project.sources.screen.duration
                guard p.time.isFinite, p.time >= 0, p.time <= srcDur + Limits.timeTolerance else {
                    throw LaochenError(.outOfRange, "Source time \(String(format: "%.3f", p.time)) is outside 0...\(String(format: "%.3f", srcDur)).")
                }
                switch project.timeMap.timeline(forSource: p.time) {
                case .at(let t, _, _): timelineTime = t
                case .cut:
                    throw LaochenError(.outOfRange, "Source time \(String(format: "%.3f", p.time)) is not on the timeline (it was cut out).")
                }
            } else {
                timelineTime = p.time
            }
            let effectiveAspect = RenderService.effectiveAspect(p.aspect, layer: layer)
            let sourceSize = project.sources.screen.size
            let base = try OutputSizing.resolve(aspect: effectiveAspect, resolution: nil, defaults: project.export, sourceSize: sourceSize)
            let canvas = try OutputSizing.resolve(aspect: effectiveAspect, resolution: nil, width: p.width ?? (base.width > base.height ? 1280 : 720),
                                                  defaults: project.export, sourceSize: sourceSize)
            let out = try outputURL(p.out)
            return try encode(try await RenderService.renderFrame(project: project, packageURL: url, time: timelineTime, canvas: canvas, output: out, layer: layer))

        case "render.grid":
            let p = try params(request, RenderGridParams.self)
            let session = try model.session(for: request.project)
            let project = session.project, url = session.package.url
            let layer = try p.layer.map(RenderLayer.parse) ?? .composed
            let times: [Double]
            if p.from != nil || p.to != nil || p.every != nil {
                guard let from = p.from, let to = p.to, let every = p.every else {
                    throw LaochenError(.missingArgument, "Give from, to, and every together.")
                }
                let raw = try RenderService.rangeTimes(from: from, to: to, every: every)
                if p.source == true {
                    let srcDur = project.sources.screen.duration
                    guard from >= 0, to <= srcDur + Limits.timeTolerance else {
                        throw LaochenError(.outOfRange, "Source range \(String(format: "%.3f", from))...\(String(format: "%.3f", to)) is outside 0...\(String(format: "%.3f", srcDur)).")
                    }
                    times = raw.compactMap { s in
                        if case .at(let t, _, _) = project.timeMap.timeline(forSource: s) { return t }
                        return nil
                    }
                    guard !times.isEmpty else {
                        throw LaochenError(.outOfRange, "No moments in source range \(String(format: "%.3f", from))...\(String(format: "%.3f", to)) are on the timeline.")
                    }
                } else {
                    times = raw
                }
            } else if let explicit = p.times, !explicit.isEmpty {
                if p.source == true {
                    let srcDur = project.sources.screen.duration
                    times = try explicit.map { s in
                        guard s.isFinite, s >= 0, s <= srcDur + Limits.timeTolerance else {
                            throw LaochenError(.outOfRange, "Source time \(String(format: "%.3f", s)) is outside 0...\(String(format: "%.3f", srcDur)).")
                        }
                        switch project.timeMap.timeline(forSource: s) {
                        case .at(let t, _, _): return t
                        case .cut:
                            throw LaochenError(.outOfRange, "Source time \(String(format: "%.3f", s)) is not on the timeline (it was cut out).")
                        }
                    }
                } else {
                    times = explicit
                }
            } else {
                let count = p.autoCount ?? 6
                guard count >= 1, count <= RenderService.maxGridFrames else {
                    throw LaochenError(.invalidValue, "autoCount must be between 1 and \(RenderService.maxGridFrames).")
                }
                let dur = project.timelineDuration
                guard dur > 0 else {
                    throw LaochenError(.emptyTimeline, "Timeline is empty.")
                }
                if count == 1 {
                    times = [dur * 0.5]
                } else {
                    let lo = dur * 0.05
                    let hi = dur * 0.95
                    times = (0..<count).map { i in lo + (hi - lo) * Double(i) / Double(count - 1) }
                }
            }
            let out = try outputURL(p.out)
            return try encode(try await RenderService.renderGrid(
                project: project, packageURL: url, times: times,
                tileWidth: p.tileWidth ?? 640, columns: p.columns, aspect: p.aspect, layer: layer, out: out
            ))

        case "export.gif":
            let p = try params(request, ExportGifParams.self)
            let session = try model.session(for: request.project)
            let project = session.project
            let out = try outputURL(p.out)
            let layer = try p.layer.map(RenderLayer.parse) ?? .composed
            var range: ClosedRange<Double>?
            switch (p.start, p.end) {
            case (nil, nil): break
            case (let s?, let e?):
                guard s >= 0, e > s, e <= project.timelineDuration + 1e-6 else {
                    throw LaochenError(.invalidRange, "Export range must be within 0...\(String(format: "%.3f", project.timelineDuration)) and end after it starts.")
                }
                range = s...e
            default:
                throw LaochenError(.missingArgument, "Give both range start and end, or neither.")
            }
            return try encode(try await GifExporter.export(
                project: project,
                packageURL: session.package.url,
                out: out,
                range: range,
                aspect: p.aspect,
                width: p.width ?? 900,
                fps: p.fps ?? 12,
                layer: layer
            ))

        case "export.start":
            let p = try params(request, ExportStartParams.self)
            let session = try model.session(for: request.project)
            let project = session.project
            var range: ClosedRange<Double>?
            switch (p.start, p.end) {
            case (nil, nil): break
            case (let s?, let e?):
                guard s >= 0, e > s, e <= project.timelineDuration + 1e-6 else {
                    throw LaochenError(.invalidRange, "Export range must be within 0...\(String(format: "%.3f", project.timelineDuration)) and end after it starts.")
                }
                range = s...e
            default: throw LaochenError(.missingArgument, "Give both range start and end, or neither.")
            }
            let format = (p.format ?? "mp4").lowercased().trimmingCharacters(in: .whitespaces)
            let plan: ExportPlan
            if format == "gif" {
                if let aspects = p.aspects, aspects.count > 1 {
                    throw LaochenError(.invalidValue, "GIF export supports a single aspect.")
                }
                if p.codec != nil { throw LaochenError(.invalidValue, "codec only applies to mp4 export.") }
                if p.cameraOut != nil { throw LaochenError(.invalidValue, "cameraOut only applies to mp4 export.") }
                if p.resolution != nil { throw LaochenError(.invalidValue, "Use width instead of resolution for GIF export.") }
                let chosenAspect = p.aspect ?? p.aspects?.first
                let layer = try p.layer.map(RenderLayer.parse) ?? .composed
                plan = try ExportPlan.resolveGif(
                    project: project,
                    output: try outputURL(p.out),
                    aspect: chosenAspect,
                    width: p.width ?? 900,
                    fps: p.fps ?? 12,
                    layer: layer,
                    range: range
                )
            } else if format == "mp4" {
                var cameraOut: URL?
                var cameraSize: [Int]?
                if let path = p.cameraOut {
                    cameraOut = try outputURL(path)
                    if let source = project.sources.camera, source.size == nil {
                        cameraSize = try await VideoProbe.probe(session.package.url.appendingPathComponent(source.file)).size
                    }
                }
                plan = try ExportPlan.resolve(project: project, output: try outputURL(p.out), codec: p.codec, aspect: p.aspect,
                                                  aspects: p.aspects, resolution: p.resolution, fps: p.fps, range: range,
                                                  cameraOut: cameraOut, cameraSize: cameraSize)
            } else {
                throw LaochenError(.invalidValue, "Unknown format \"\(format)\".", hint: "Use mp4 or gif.")
            }
            let job = try exports.start(project: project, packageURL: session.package.url, plan: plan)
            return try encode(job.status())

        case "export.status":
            return try encode(try exports.job(try params(request, JobParams.self).job).status())

        case "export.cancel":
            let job = try exports.job(try params(request, JobParams.self).job)
            job.cancel.cancel()
            return try encode(job.status())

        case "timemap.segments":
            return try encode(model.session(for: request.project).project.segmentsListing)

        case "timemap.to-timeline":
            let p = try params(request, TimesParams.self)
            return ["results": try encode(model.session(for: request.project).project.timelineTimes(forSource: p.times))]

        case "timemap.to-source":
            let p = try params(request, TimesParams.self)
            return ["results": try encode(model.session(for: request.project).project.sourceTimes(forTimeline: p.times))]

        case "edit.list":
            return ["clips": try encode(model.session(for: request.project).project.clipListings)]
        case "zoom.list":
            return ["zooms": try encode(model.session(for: request.project).project.zoomListings)]
        case "tilt.list":
            return ["tilts": try encode(model.session(for: request.project).project.tiltListings)]
        case "mask.list":
            return ["masks": try encode(model.session(for: request.project).project.maskListings)]
        case "mask.add":
            let opData = try JSONEncoder().encode(JSONValue.object(["ops": .array([.object(maskOpObject("mask.add", from: request.params))])]))
            let ops = try EditOp.decodeList(from: opData)
            let session = try model.session(for: request.project)
            return try encode(try session.apply(label: "mask add", ops: ops, dryRun: false, author: EditAuthor.parse(request.author)))
        case "mask.update":
            let opData = try JSONEncoder().encode(JSONValue.object(["ops": .array([.object(maskOpObject("mask.update", from: request.params))])]))
            let ops = try EditOp.decodeList(from: opData)
            let session = try model.session(for: request.project)
            return try encode(try session.apply(label: "mask update", ops: ops, dryRun: false, author: EditAuthor.parse(request.author)))
        case "mask.remove":
            let opData = try JSONEncoder().encode(JSONValue.object(["ops": .array([.object(maskOpObject("mask.remove", from: request.params))])]))
            let ops = try EditOp.decodeList(from: opData)
            let session = try model.session(for: request.project)
            return try encode(try session.apply(label: "mask remove", ops: ops, dryRun: false, author: EditAuthor.parse(request.author)))
        case "camera.list":
            return try encode(model.session(for: request.project).project.cameraList)

        case "track.list":
            let p = try params(request, TrackListParams.self)
            let filter = try p.track.map(TrackKind.parse)
            return try encode(model.session(for: request.project).project.trackList(filter: filter))

        case "track.replace":
            let p = try params(request, TrackReplaceParams.self)
            let track = try TrackKind.parse(p.track)
            let fit = try p.fit.map(FitMode.parse) ?? .speed
            let start = p.all == true ? nil : p.start
            let end = p.all == true ? nil : p.end
            let session = try model.session(for: request.project)
            let report = try await session.replaceTrack(
                track: track,
                fromPath: p.from,
                start: start,
                end: end,
                source: p.source ?? false,
                fromStart: p.fromStart,
                fromEnd: p.fromEnd,
                fit: fit,
                regenerateZoom: p.regenerateZoom ?? false,
                author: EditAuthor.parse(request.author)
            )
            return try encode(report)

        case "track.revert":
            let p = try params(request, TrackRevertParams.self)
            let session = try model.session(for: request.project)
            return try encode(try session.apply(label: "track revert \(p.id)",
                                                ops: [.trackRevert(TrackRevertOp(id: p.id))],
                                                dryRun: false,
                                                author: EditAuthor.parse(request.author)))

        case "track.clear":
            let p = try params(request, TrackClearParams.self)
            let track = try TrackKind.parse(p.track)
            let session = try model.session(for: request.project)
            return try encode(try session.apply(label: "track clear \(track.rawValue)",
                                                ops: [.trackClear(TrackClearOp(track: track))],
                                                dryRun: false,
                                                author: EditAuthor.parse(request.author)))

        case "cursor.get":
            return try encode(model.session(for: request.project).project.cursor)
        case "style.get":
            let style = try model.session(for: request.project).project.style
            var result = try encode(style)
            var effective: [String: JSONValue] = [:]
            for a in ExportSettings.aspectOrder { effective[a] = .number(style.effectivePadding(aspect: a)) }
            if case .object(var o) = result { o["effectivePadding"] = .object(effective); result = .object(o) }
            return result
        case "style.wallpapers":
            return ["wallpapers": try encode(Wallpapers.list())]
        case "style.wallpaper":
            struct P: Decodable { var wallpaper: String }
            let p = try params(request, P.self)
            let session = try model.session(for: request.project)
            let report = try session.setWallpaper(try Wallpapers.resolve(p.wallpaper), author: EditAuthor.parse(request.author))
            return try encode(report)

        case "apply":
            let session = try model.session(for: request.project)
            let body = request.params ?? .object([:])
            guard let opsValue = body["ops"], opsValue.arrayValue != nil else {
                throw LaochenError(.invalidOp, "The batch needs an \"ops\" array.",
                                   hint: "Example: { \"label\": \"rough cut\", \"ops\": [ { \"op\": \"edit.split\", \"time\": 4 } ] }")
            }
            let dryRun = body["dryRun"]?.boolValue ?? false
            var wallpapers: [URL] = []
            let normalized = try opsValue.arrayValue!.map { value -> JSONValue in
                guard var object = value.objectValue, object["op"]?.stringValue == "style.set",
                      let wallpaper = object.removeValue(forKey: "wallpaper") else { return value }
                guard let name = wallpaper.stringValue, !name.isEmpty, object["background"] == nil else {
                    throw LaochenError(.invalidValue, "style.set wallpaper requires a name or path and cannot be combined with background.")
                }
                let source = try Wallpapers.resolve(name)
                wallpapers.append(source)
                object["background"] = ["type": "image", "path": .string(Wallpapers.packagePath(for: source))]
                return .object(object)
            }
            let data = try JSONEncoder().encode(JSONValue.object(["ops": .array(normalized)]))
            let ops = try EditOp.decodeList(from: data)
            // Validate the entire batch before importing any files or committing the single undo step.
            _ = try session.apply(label: body["label"]?.stringValue, ops: ops, dryRun: true,
                                  author: EditAuthor.parse(request.author))
            if !dryRun {
                for image in wallpapers { _ = try Wallpapers.importImage(image, into: session.package.url) }
            }
            let report = try session.apply(label: body["label"]?.stringValue, ops: ops, dryRun: dryRun,
                                       author: EditAuthor.parse(request.author))
            return try encode(report)

        case "undo", "redo":
            let session = try model.session(for: request.project)
            let steps = try params(request, StepsParams.self).steps ?? 1
            let isUndo = request.method == "undo"
            let labels: [String]
            if isUndo { labels = try session.undo(steps: steps) } else { labels = try session.redo(steps: steps) }
            return [
                "steps": .number(Double(labels.count)),
                isUndo ? "undone" : "redone": .array(labels.map(JSONValue.string)),
                "canUndo": .bool(session.edit.canUndo),
                "canRedo": .bool(session.edit.canRedo),
                "timelineDuration": .number(session.project.timelineDuration),
            ]

        case "history":
            return try encode(model.session(for: request.project).edit.history)

        case "checkpoint.create":
            let p = try params(request, CheckpointParams.self)
            return try encode(model.session(for: request.project).createCheckpoint(name: p.name, note: p.note))

        case "checkpoint.list":
            return ["checkpoints": try encode(model.session(for: request.project).package.listCheckpoints())]

        case "checkpoint.restore":
            let p = try params(request, CheckpointParams.self)
            let session = try model.session(for: request.project)
            let changed = try session.restoreCheckpoint(name: p.name, author: EditAuthor.parse(request.author))
            return [
                "restored": .string(p.name),
                "changed": .bool(changed),
                "canUndo": .bool(session.edit.canUndo),
                "timelineDuration": .number(session.project.timelineDuration),
            ]

        default:
            throw LaochenError(.unknownMethod, "Unknown method \"\(request.method)\".")
        }
    }
}
