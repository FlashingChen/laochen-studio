import AppKit
import Foundation
import LaochenCapture
import LaochenCore
import LaochenRender
import Observation

enum SidebarTab: Int, CaseIterable, Identifiable {
    case zoom, tilt, camera, cursor, style, audio, agent
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .zoom: "Zoom"
        case .tilt: "Tilt"
        case .camera: "Camera"
        case .cursor: "Cursor"
        case .style: "Style"
        case .audio: "Audio"
        case .agent: "Agent"
        }
    }
    var symbol: String {
        switch self {
        case .zoom: "plus.magnifyingglass"
        case .tilt: "cube"
        case .camera: "video"
        case .cursor: "cursorarrow"
        case .style: "drop"
        case .audio: "mic"
        case .agent: "bubble.left"
        }
    }
}

enum EditorOverlay: Equatable { case none, history }

/// Everything the editor window shows and does for one open project. Views read it; every change goes through
/// the shared `ProjectSession` (validate, apply, save, one undo step) tagged as the user's.
@MainActor
@Observable
final class EditorModel {
    let host: AppModel
    let session: ProjectSession
    let playback = PlaybackEngine()
    let agent: AgentPanelModel

    var tab: SidebarTab = .zoom {
        didSet { if oldValue != .agent, tab == .agent { tabBeforeAgent = oldValue } }
    }
    /// The inspector tab to go back to when the Agent button is pressed again.
    @ObservationIgnored private(set) var tabBeforeAgent: SidebarTab = .zoom
    var selectedZoomId: String? { didSet { if oldValue != selectedZoomId { stageModeChanged() } } }
    /// The selected tilt keyframe (one selection at a time: zoom, keyframe, clip or range).
    var selectedTiltId: String?
    /// The selected camera segment (one selection at a time, like a zoom).
    var selectedCameraId: String?
    /// The small webcam window itself is selected on the stage (its outline and corner grips stay visible).
    var cameraWindowSelected = false
    var selection = TimelineSelection()
    var overlay: EditorOverlay = .none
    var exportModel: ExportModel?
    var banner: String?
    /// Set by the snapshot tool: a still from the renderer shown instead of the live Metal view.
    var stillImage: CGImage?

    private(set) var scene: TimelineScene
    private(set) var cursorTrack: CursorTrack?
    private(set) var micPeaks: WaveformPeaks?
    private(set) var systemPeaks: WaveformPeaks?
    private(set) var checkpoints: [CheckpointInfo] = []
    private(set) var previewFailure: String?

    @ObservationIgnored private var lastAudioKey: AudioKey?
    @ObservationIgnored private var audioTask: Task<Void, Never>?
    @ObservationIgnored private var bannerTask: Task<Void, Never>?
    @ObservationIgnored private(set) lazy var preview = PreviewController(
        project: stageProject, packageURL: session.package.url, cursorTrack: cursorTrack,
        timeProvider: { [weak self] in
            guard let self else { return 0 }
            if let s = self.skimTime, !self.playback.isPlaying { return s }
            return self.playback.time
        })

    /// The timeline time under the pointer while paused (skimming): the stage shows it instead of the playhead.
    /// Off in framing mode, where the stage must stay on the selected segment.
    var skimTime: Double? {
        didSet { if skimTime != oldValue { preview.redraw() } }
    }

    private struct AudioKey: Equatable { var timeline: Timeline; var audio: AudioSettings; var mic: String?; var system: String? }

    var project: Project { session.displayProject }

    // MARK: Stage

    /// Framing: a zoom segment is selected and playback is paused. The stage then shows the whole flat card
    /// (no zoom, no tilt) with the segment's framing box on it, so the zoom is edited where it shows.
    var isFraming: Bool { selectedZoomId != nil && !playback.isPlaying }

    /// The project the stage renders: the edited one, or in framing mode the same without zoom and tilt.
    var stageProject: Project {
        guard isFraming else { return session.displayProject }
        var p = session.displayProject
        p.zoomSegments = []
        p.tiltKeyframes = []
        return p
    }

    var selectedZoom: ZoomSegment? { selectedZoomId.flatMap { id in project.zoomSegments.first { $0.id == id } } }

    private func stageModeChanged() {
        preview.update(project: stageProject, cursorTrack: cursorTrack)
    }

    private func observeStageMode() {
        withObservationTracking {
            _ = playback.isPlaying
        } onChange: { [weak self] in
            Task { @MainActor in
                // Playing shows the video as it will be; pausing must not drop back into a framing box the
                // person left long ago, so playing ends the zoom selection.
                if self?.playback.isPlaying == true { self?.selectedZoomId = nil }
                self?.stageModeChanged()
                self?.observeStageMode()
            }
        }
    }
    var committedProject: Project { session.project }

    init(session: ProjectSession, host: AppModel) {
        self.session = session
        self.host = host
        self.agent = AgentPanelModel(session: session)
        let track = try? session.package.loadCursorTrack(for: session.project)
        cursorTrack = track
        scene = TimelineScene.build(project: session.displayProject, track: track)
        playback.setDuration(session.displayProject.timelineDuration)
        playback.onFrame = { [weak self] in self?.preview.redraw() }
        preview.onFailure = { [weak self] in self?.previewFailure = $0 }
        refreshCheckpoints()
        loadWaveforms()
        rebuildAudio()
        observeProject()
        observeStageMode()
    }

    func shutdown() {
        playback.shutdown()
        audioTask?.cancel()
        agent.stop()
    }

    // MARK: Observing the session

    private func observeProject() {
        withObservationTracking {
            _ = session.displayProject
            _ = session.revision
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.projectChanged()
                self?.observeProject()
            }
        }
    }

    private func projectChanged() {
        let p = session.displayProject
        scene = TimelineScene.build(project: p, track: cursorTrack)
        playback.setDuration(p.timelineDuration)
        preview.update(project: stageProject, cursorTrack: cursorTrack)
        if let id = selectedZoomId, !p.zoomSegments.contains(where: { $0.id == id }) { selectedZoomId = nil }
        if let id = selectedTiltId, !p.tiltKeyframes.contains(where: { $0.id == id }) { selectedTiltId = nil }
        if let id = selectedCameraId, !p.camera.segments.contains(where: { $0.id == id }) { selectedCameraId = nil }
        if p.sources.camera == nil { selectedCameraId = nil; cameraWindowSelected = false }
        if let id = selection.clipId, !scene.clips.contains(where: { $0.id == id }) { selection.clipId = nil }
        if let r = selection.range, r.upperBound > scene.duration + 1e-6 { selection.range = nil }
        refreshCheckpoints()
        let c = session.project
        let key = AudioKey(timeline: c.timeline, audio: c.audio, mic: c.sources.mic?.file, system: c.sources.system?.file)
        if key != lastAudioKey { rebuildAudio() }
    }

    private func rebuildAudio() {
        let c = session.project
        lastAudioKey = AudioKey(timeline: c.timeline, audio: c.audio, mic: c.sources.mic?.file, system: c.sources.system?.file)
        audioTask?.cancel()
        let url = session.package.url
        audioTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self else { return }
            self.playback.audio.rebuild(project: c, packageURL: url, at: self.playback.time,
                                        playing: self.playback.isPlaying, rate: self.playback.rate)
        }
    }

    private func loadWaveforms() {
        let p = session.project, url = session.package.url
        if let f = p.sources.mic?.file {
            Task { [weak self] in
                let peaks = await WaveformCache.shared.peaks(for: url.appendingPathComponent(f))
                self?.micPeaks = peaks
            }
        }
        if let f = p.sources.system?.file {
            Task { [weak self] in
                let peaks = await WaveformCache.shared.peaks(for: url.appendingPathComponent(f))
                self?.systemPeaks = peaks
            }
        }
    }

    func refreshCheckpoints() { checkpoints = (try? session.package.listCheckpoints()) ?? [] }

    // MARK: Writing (always through the session)

    func showError(_ text: String) {
        banner = text
        bannerTask?.cancel()
        bannerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { self?.banner = nil }
        }
    }

    private func message(_ error: Error) -> String { (error as? LaochenError)?.message ?? error.localizedDescription }

    /// Uses a wallpaper (copied into the package) as the video background: one undo step.
    func useWallpaper(_ path: String) {
        do { try session.setWallpaper(URL(fileURLWithPath: path), label: "Background", author: .user) }
        catch { showError(message(error)) }
    }

    @discardableResult
    func commit(_ label: String, _ ops: [EditOp]) -> Bool {
        do {
            _ = try session.apply(label: label, ops: ops, dryRun: false, author: .user)
            return true
        } catch {
            session.cancelDraft()
            showError(message(error))
            return false
        }
    }

    /// Slider and drag edits: `change` shows a draft, `end` commits it as one undo step.
    func dragChange(_ ops: [EditOp]?) {
        guard let ops else { return }
        try? session.previewDraft(ops: ops)
    }

    func dragEnd(_ label: String, _ ops: [EditOp]?) {
        guard let ops else { session.cancelDraft(); return }
        do { _ = try session.commitDraft(label: label, ops: ops, author: .user) }
        catch {
            session.cancelDraft()
            showError(message(error))
        }
    }

    func undo() {
        do { _ = try session.undo(steps: 1) } catch { /* nothing to undo */ }
    }

    func redo() {
        do { _ = try session.redo(steps: 1) } catch { /* nothing to redo */ }
    }

    var canUndo: Bool { session.edit.canUndo }
    var canRedo: Bool { session.edit.canRedo }

    // MARK: Timeline actions

    var sourceTimeAtPlayhead: Double {
        committedProject.timeMap.source(forTimeline: playback.time)?.source ?? 0
    }

    func split() {
        let t = playback.time
        guard t > 0.001, t < scene.duration - 0.001 else { return }
        commit("Split", [.split(SplitOp(time: t))])
    }

    func deleteSelection() {
        if selection.isEmpty, let id = selectedZoomId { removeZoom(id); return }
        if selection.isEmpty, let id = selectedTiltId { removeTilt(id); return }
        if selection.isEmpty, let id = selectedCameraId { removeCamera(id); return }
        guard let ops = selection.deleteOps(scene: scene) else { return }
        if commit("Cut", ops) { selection = TimelineSelection() }
    }

    /// Selecting a zoom frames it on the stage; the playhead moves into the segment (its middle) when it is
    /// elsewhere, so the box is drawn over the moment it applies to.
    func selectZoom(_ id: String?) {
        selectedZoomId = id
        guard let id, let z = committedProject.zoomSegments.first(where: { $0.id == id }) else { return }
        selectedTiltId = nil
        clearCameraSelection()
        selection = TimelineSelection()
        if playback.isPlaying { playback.pause() }
        tab = .zoom
        let spans = committedProject.timeMap.spans(forSource: z.start, z.end)
        guard let a = spans.first?.timelineStart, let b = spans.last?.timelineEnd else { return }
        let t = playback.time
        if t < a || t > b { seek(to: (a + b) / 2) }
    }

    /// One selection at a time: a clip or a range on the timeline drops the zoom and keyframe selection.
    func selectClip(_ id: String?) {
        selection.clipId = id
        if id != nil { selection.range = nil; selectedZoomId = nil; selectedTiltId = nil; clearCameraSelection() }
    }

    func selectRange(_ r: ClosedRange<Double>?) {
        selection.range = r
        if r != nil { selection.clipId = nil; selectedZoomId = nil; selectedTiltId = nil; clearCameraSelection() }
    }

    func clearSelection() {
        selection = TimelineSelection()
        selectedZoomId = nil
        selectedTiltId = nil
        clearCameraSelection()
    }

    /// Esc: closes what floats first (export, history), then drops the selection. False when nothing changed.
    @discardableResult
    func escape() -> Bool {
        if let e = exportModel { if !e.isBusy { exportModel = nil }; return true }
        if overlay != .none { overlay = .none; return true }
        guard selectedZoomId != nil || selectedTiltId != nil || hasCameraSelection || !selection.isEmpty else { return false }
        clearSelection()
        return true
    }

    /// Selecting a keyframe puts the playhead on it, so the stage shows its pose and the Tilt inspector edits it.
    func selectTilt(_ id: String) {
        selectedZoomId = nil
        clearCameraSelection()
        selection = TimelineSelection()
        selectedTiltId = id
        tab = .tilt
        if let t = scene.tilts.first(where: { $0.id == id })?.time { seek(to: t) }
    }

    /// Dragging a keyframe along its row moves it in time (a draft; release commits one undo step).
    private func tiltMoveOps(_ id: String, to t: Double) -> [EditOp]? {
        let p = committedProject
        guard let loc = p.timeMap.source(forTimeline: min(max(t, 0), scene.duration), edge: .start) else { return nil }
        if p.tiltKeyframes.contains(where: { $0.id != id && abs($0.time - loc.source) < 0.02 }) { return nil }
        return [.tiltUpdate(TiltUpdateOp(id: id, time: loc.source, source: true))]
    }

    func tiltMoveChanged(id: String, to t: Double) {
        dragChange(tiltMoveOps(id, to: t))
        seek(to: t)
    }

    func tiltMoveEnded(id: String, to t: Double) {
        dragEnd("Move keyframe", tiltMoveOps(id, to: t))
        seek(to: t)
    }

    /// The zoom segment in effect at the playhead (what the stage shows zoomed in), if any.
    var zoomAtPlayhead: String? {
        let t = playback.time
        return scene.zooms.first { z in z.pieces.contains { t >= $0.lowerBound - 0.05 && t <= $0.upperBound + 0.05 } }?.id
    }

    func seek(to t: Double) { playback.seek(to: min(max(t, 0), scene.duration)) }

    func timelineResizeChanged(id: String, edge: ZoomEdge, to t: Double) {
        dragChange(TimelineScene.resizeOps(project: committedProject, zoomId: id, edge: edge, toTimeline: t))
    }

    func timelineResizeEnded(id: String, edge: ZoomEdge, to t: Double) {
        dragEnd("Zoom", TimelineScene.resizeOps(project: committedProject, zoomId: id, edge: edge, toTimeline: t))
    }

    /// Adds a 2 s zoom at the playhead looking at `center` (normalized card coordinates) and selects it.
    func addZoomAtPlayhead(center: [Double] = [0.5, 0.5], scale: Double = 2) {
        let t = playback.time
        let end = min(t + 2, scene.duration)
        guard end - t >= TimelineMetrics.minZoomDuration else { return }
        let before = Set(session.project.zoomSegments.map(\.id))
        if commit("Zoom", [.zoomAdd(ZoomAddOp(start: t, end: end, at: center, scale: scale, origin: .manual))]) {
            selectedZoomId = session.project.zoomSegments.first { !before.contains($0.id) }?.id
        }
    }

    /// Stage drags: framing box moves and scales, padding and corner radius. `ended` commits one undo step.
    func stageEdit(_ label: String, _ ops: [EditOp]?, ended: Bool) {
        if ended { dragEnd(label, ops) } else { dragChange(ops) }
    }

    func removeSelectedZoom() {
        guard let id = selectedZoomId else { return }
        removeZoom(id)
    }

    func removeZoom(_ id: String) {
        if commit("Zoom", [.zoomRemove(ZoomRemoveOp(id: id))]), selectedZoomId == id { selectedZoomId = nil }
    }

    /// A click or drag on the empty zoom lane: adds a zoom over that timeline range, aimed where the recorded
    /// pointer was, then selects it so the stage shows its framing box.
    func addZoom(over slot: ClosedRange<Double>) {
        let p = committedProject
        var center = [0.5, 0.5]
        if let track = cursorTrack,
           let a = p.timeMap.source(forTimeline: slot.lowerBound, edge: .start),
           let b = p.timeMap.source(forTimeline: slot.upperBound, edge: .end),
           let c = EditorOps.followCursor(track: track, start: a.source, end: b.source) { center = c }
        let before = Set(p.zoomSegments.map(\.id))
        guard commit("Zoom", TimelineScene.addZoomOps(slot, center: center)),
              let id = session.project.zoomSegments.first(where: { !before.contains($0.id) })?.id else { return }
        selection = TimelineSelection()
        selectZoom(id)
    }

    func timelineMoveChanged(id: String, to start: Double) {
        dragChange(TimelineScene.moveOps(project: committedProject, zoomId: id, toTimelineStart: start))
    }

    func timelineMoveEnded(id: String, to start: Double) {
        dragEnd("Move zoom", TimelineScene.moveOps(project: committedProject, zoomId: id, toTimelineStart: start))
    }

    /// A click on the empty keyframe row: a tilt keyframe there, holding the pose the card already has.
    func addTilt(atTimeline t: Double) {
        seek(to: t)
        tab = .tilt
        guard let loc = committedProject.timeMap.source(forTimeline: min(max(t, 0), scene.duration), edge: .start),
              EditorOps.nearestTilt(committedProject, atSource: loc.source, tolerance: 0.08) == nil else { return }
        let before = Set(committedProject.tiltKeyframes.map(\.id))
        if commit("Tilt", EditorOps.tilt(committedProject, atSource: loc.source)),
           let id = session.project.tiltKeyframes.first(where: { !before.contains($0.id) })?.id {
            selectedZoomId = nil
            clearCameraSelection()
            selection = TimelineSelection()
            selectedTiltId = id
        }
    }

    func removeTilt(_ id: String) {
        commit("Tilt", [.tiltRemove(TiltRemoveOp(id: id))])
    }

    func regenerateZooms() {
        do { _ = try session.regenerateZooms(range: nil, params: AutoZoomParameters(), author: .user) }
        catch { showError(message(error)) }
    }

    func addTiltAtPlayhead() {
        let s = sourceTimeAtPlayhead
        guard EditorOps.nearestTilt(committedProject, atSource: s, tolerance: 0.08) == nil else { return }
        commit("Tilt", EditorOps.tilt(committedProject, atSource: s))
    }

    func removeTiltAtPlayhead() {
        guard let k = EditorOps.nearestTilt(committedProject, atSource: sourceTimeAtPlayhead, tolerance: 0.08) else { return }
        commit("Tilt", [.tiltRemove(TiltRemoveOp(id: k.id))])
    }

    /// Moves the playhead to the previous or next tilt keyframe.
    func jumpTilt(forward: Bool) {
        let map = committedProject.timeMap
        let times = committedProject.tiltKeyframes.compactMap { k -> Double? in
            if case .at(let t, _, _) = map.timeline(forSource: k.time) { return t } else { return nil }
        }.sorted()
        let now = playback.time
        if forward, let t = times.first(where: { $0 > now + 0.02 }) { seek(to: t) }
        if !forward, let t = times.last(where: { $0 < now - 0.02 }) { seek(to: t) }
    }

    // MARK: Camera

    var hasCamera: Bool { committedProject.sources.camera != nil }
    var hasCameraSelection: Bool { selectedCameraId != nil || cameraWindowSelected }

    func clearCameraSelection() {
        selectedCameraId = nil
        cameraWindowSelected = false
    }

    private func dropOtherSelections() {
        selectedZoomId = nil
        selectedTiltId = nil
        selection = TimelineSelection()
    }

    /// Selecting a camera segment opens the Camera tab and puts the playhead inside it (its middle) when it is
    /// elsewhere, so the stage shows the webcam as that segment makes it.
    func selectCamera(_ id: String?) {
        guard let id, let c = committedProject.camera.segments.first(where: { $0.id == id }) else {
            selectedCameraId = nil
            return
        }
        dropOtherSelections()
        cameraWindowSelected = false
        selectedCameraId = id
        if playback.isPlaying { playback.pause() }
        tab = .camera
        let spans = committedProject.timeMap.spans(forSource: c.start, c.end)
        guard let a = spans.first?.timelineStart, let b = spans.last?.timelineEnd else { return }
        let t = playback.time
        if t < a || t > b { seek(to: (a + b) / 2) }
    }

    /// A press on the small window on the stage selects it: its grips stay up and the Camera tab opens.
    func selectCameraWindow() {
        guard hasCamera else { return }
        if cameraWindowSelected, selectedCameraId == nil { return }
        dropOtherSelections()
        selectedCameraId = nil
        cameraWindowSelected = true
        tab = .camera
    }

    func removeCamera(_ id: String) {
        if commit("Camera", [.cameraRemove(CameraRemoveOp(id: id))]), selectedCameraId == id { selectedCameraId = nil }
    }

    func setCameraMode(_ id: String, _ mode: CameraMode) {
        commit("Camera", [.cameraUpdate(CameraUpdateOp(id: id, mode: mode))])
    }

    /// A click or drag on the empty camera lane: a full segment over that timeline range, selected.
    func addCamera(over slot: ClosedRange<Double>) {
        let p = committedProject
        let before = Set(p.camera.segments.map(\.id))
        guard let ops = CameraLane.addOps(project: p, slot: slot), commit("Camera", ops),
              let id = session.project.camera.segments.first(where: { !before.contains($0.id) })?.id else { return }
        selectCamera(id)
    }

    func cameraMoveChanged(id: String, to start: Double) {
        dragChange(CameraLane.moveOps(project: committedProject, id: id, toTimelineStart: start))
    }

    func cameraMoveEnded(id: String, to start: Double) {
        dragEnd("Move camera", CameraLane.moveOps(project: committedProject, id: id, toTimelineStart: start))
    }

    func cameraResizeChanged(id: String, edge: ZoomEdge, to t: Double) {
        dragChange(CameraLane.resizeOps(project: committedProject, id: id, edge: edge, toTimeline: t))
    }

    func cameraResizeEnded(id: String, edge: ZoomEdge, to t: Double) {
        dragEnd("Camera", CameraLane.resizeOps(project: committedProject, id: id, edge: edge, toTimeline: t))
    }

    /// Double-click on the webcam: leaves the full segment under the playhead, or makes the camera full from
    /// here (3 s, cut down to the free stretch). One undo step either way; nothing happens without room.
    func toggleFullAtPlayhead() {
        let t = min(max(playback.time, 0), scene.duration)
        guard let ops = CameraLane.toggleFullOps(project: committedProject, atTimeline: t, slot: scene.newCameraSlot(at: t)) else { return }
        let before = Set(committedProject.camera.segments.map(\.id))
        guard commit("Camera", ops) else { return }
        if let id = session.project.camera.segments.first(where: { !before.contains($0.id) })?.id {
            dropOtherSelections()
            cameraWindowSelected = false
            selectedCameraId = id
            tab = .camera
            // The move into full only begins at the playhead, so nothing would change on the stage: go to where it has settled.
            // (From the saved project: `scene` follows a moment later.)
            let p = session.project
            if let e = CameraOverlay(settings: p.camera, timeMap: p.timeMap).entries.first(where: { $0.id == id }) {
                seek(to: min(e.start + CameraOverlay.fullRamp, (e.start + e.end) / 2))
            }
        } else if let id = selectedCameraId, !session.project.camera.segments.contains(where: { $0.id == id }) {
            selectedCameraId = nil
        }
    }

    // MARK: Checkpoints

    func addCheckpoint(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let f = DateFormatter()
        f.dateFormat = "HH.mm.ss"
        let final = trimmed.isEmpty ? "Checkpoint \(f.string(from: Date()))" : trimmed
        do { _ = try session.createCheckpoint(name: final, note: nil); refreshCheckpoints() }
        catch { showError(message(error)) }
    }

    func restore(checkpoint name: String) {
        do { _ = try session.restoreCheckpoint(name: name, author: .user) } catch { showError(message(error)) }
    }

    var historyItems: [HistoryItem] {
        let h = session.edit.history
        return HistoryItems.merge(undo: h.undo, redo: h.redo, checkpoints: checkpoints)
    }

    // MARK: External changes

    func reloadExternal() {
        do { try session.reloadFromDisk(author: .user) } catch { showError(message(error)) }
    }

    func keepMine() {
        do { try session.keepHostVersion() } catch { showError(message(error)) }
    }

    // MARK: Export

    func openExport() {
        playback.pause()
        exportModel = ExportModel(session: session, host: host, time: playback.time, cursorTrack: cursorTrack)
    }
}
