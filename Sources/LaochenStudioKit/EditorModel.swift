import AppKit
import Foundation
import LaochenCapture
import LaochenCore
import LaochenRender
import Observation

enum SidebarTab: Int, CaseIterable, Identifiable {
    case zoom, tilt, mask, camera, cursor, style, audio, agent
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .zoom: "缩放"
        case .tilt: "3D 倾斜"
        case .mask: "隐私打码"
        case .camera: "摄像头"
        case .cursor: "光标"
        case .style: "样式"
        case .audio: "音频"
        case .agent: "助手"
        }
    }
    var symbol: String {
        switch self {
        case .zoom: "plus.magnifyingglass"
        case .tilt: "cube"
        case .mask: "eye.slash"
        case .camera: "video"
        case .cursor: "cursorarrow"
        case .style: "photo.on.rectangle"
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

    var tab: SidebarTab = .style {
        didSet {
            if oldValue != .agent, tab == .agent { tabBeforeAgent = oldValue }
            if tab == .style || tab == .camera || tab == .audio { lastPersistentTab = tab }
        }
    }
    /// The inspector tab to go back to when the Agent button is pressed again.
    @ObservationIgnored private(set) var tabBeforeAgent: SidebarTab = .style
    /// The last persistent top-bar tab (style, camera, or audio), restored when leaving contextual zoom/tilt panels.
    @ObservationIgnored private(set) var lastPersistentTab: SidebarTab = .style
    var selectedZoomId: String? {
        didSet {
            if oldValue != selectedZoomId { stageModeChanged() }
            if selectedZoomId == nil, tab == .zoom { returnToPersistentTab() }
        }
    }
    /// The selected 3D tilt segment (one selection at a time: zoom, tilt, mask, camera, clip or range).
    var selectedTiltId: String? {
        didSet {
            if selectedTiltId == nil, tab == .tilt { returnToPersistentTab() }
        }
    }
    /// The selected privacy mask (one selection at a time).
    var selectedMaskId: String? {
        didSet {
            if oldValue != selectedMaskId { stageModeChanged() }
            if selectedMaskId == nil, tab == .mask { returnToPersistentTab() }
        }
    }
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
    @ObservationIgnored private var lastScreenOverrides: [TrackOverride] = []
    @ObservationIgnored private var lastMediaAssets: [MediaAsset] = []
    private(set) var micPeaks: WaveformPeaks?
    private(set) var systemPeaks: WaveformPeaks?
    private(set) var checkpoints: [CheckpointInfo] = []
    /// The few project values the editor's frame shows, kept as their own properties: a view that read
    /// `project` would re-run on every drag tick (each draft is a new project), and the whole window with it.
    private(set) var stageAspect: String
    private(set) var projectName: String
    @ObservationIgnored private var lastRevision = -1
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

    private struct AudioKey: Equatable {
        var timeline: Timeline
        var audio: AudioSettings
        var mic: String?
        var system: String?
        var micOverrides: [TrackOverride]
        var systemOverrides: [TrackOverride]
    }

    var project: Project { session.displayProject }

    // MARK: Stage

    /// Framing: a zoom segment is selected and playback is paused. The stage then shows the whole flat card
    /// (no zoom, no tilt) with the segment's framing box on it, so the zoom is edited where it shows.
    var isFraming: Bool { selectedZoomId != nil && !playback.isPlaying }
    /// Mask editing: a privacy mask is selected and playback is paused. The stage shows the flat card so the
    /// normalized mask rectangle aligns 1:1 with the underlying screen content.
    var isMaskEditing: Bool { selectedMaskId != nil && !playback.isPlaying }

    /// The project the stage renders: the edited one, or in framing/mask mode the same without zoom and tilt.
    var stageProject: Project {
        guard isFraming || isMaskEditing else { return session.displayProject }
        var p = session.displayProject
        p.zoomSegments = []
        p.tiltSegments = []
        return p
    }

    var selectedZoom: ZoomSegment? { selectedZoomId.flatMap { id in project.zoomSegments.first { $0.id == id } } }
    var selectedTilt: TiltSegment? { selectedTiltId.flatMap { id in project.tiltSegments.first { $0.id == id } } }
    var selectedMask: MaskSegment? { selectedMaskId.flatMap { id in project.masks.first { $0.id == id } } }

    private func returnToPersistentTab() {
        let target = (lastPersistentTab == .camera && !hasCamera) ? .style : lastPersistentTab
        if tab != target { tab = target }
    }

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
                if self?.playback.isPlaying == true { self?.selectedZoomId = nil; self?.selectedMaskId = nil }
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
        let track = session.package.loadEffectiveCursorTrack(for: session.project)
        cursorTrack = track
        visibleAuxTracks = Self.defaultVisibleAuxTracks(for: session.displayProject)
        scene = TimelineScene.build(project: session.displayProject, track: track)
        stageAspect = session.displayProject.export.aspect
        projectName = session.displayProject.name
        playback.setDuration(session.displayProject.timelineDuration)
        playback.onFrame = { [weak self] in self?.preview.redraw() }
        preview.onFailure = { [weak self] in self?.previewFailure = $0 }
        refreshCheckpoints()
        loadWaveforms()
        rebuildAudio()
        observeProject()
        observeStageMode()
        // Profiling aid: `LAOCHEN_DEBUG_AUTOPLAY=1` plays the project in a loop, `=skim` sweeps the skim time, `=drag`
        // resizes the first zoom back and forth (a draft, never committed).
        if let mode = ProcessInfo.processInfo.environment["LAOCHEN_DEBUG_AUTOPLAY"] { startDebugAutoplay(mode) }
    }

    private func startDebugAutoplay(_ mode: String) {
        // Main-thread latency: how late a 4 ms timer fires (what a person feels as lag), logged every 2 s.
        LatencyProbe.shared.start()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            var k = 0
            while let self {
                if mode == "drag", let z = self.committedProject.zoomSegments.first,
                   let end = TimelineScene.build(project: self.committedProject, track: nil).zooms.first(where: { $0.id == z.id })?.end {
                    // A slow back-and-forth drag of the first zoom's end, like a person resizing it.
                    self.selectedZoomId = z.id
                    self.timelineResizeChanged(id: z.id, edge: .end, to: end - 0.3 + 0.3 * sin(Double(k) / 20))
                    k += 1
                    try? await Task.sleep(for: .milliseconds(8))
                } else if mode == "skim" {
                    let d = self.scene.duration
                    self.skimTime = Double((k * 7919) % 211) / 211 * d
                    k += 1
                    try? await Task.sleep(for: .milliseconds(16))
                } else {
                    if !self.playback.isPlaying { self.playback.seek(to: 0); self.playback.play() }
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
        }
    }

    func shutdown() {
        playback.shutdown()
        audioTask?.cancel()
        exportModel?.shutdown()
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
        if lastScreenOverrides != p.trackOverrides.screen || lastMediaAssets != p.mediaAssets {
            lastScreenOverrides = p.trackOverrides.screen
            lastMediaAssets = p.mediaAssets
            cursorTrack = session.package.loadEffectiveCursorTrack(for: p)
        }
        scene = TimelineScene.build(project: p, track: cursorTrack)
        playback.setDuration(p.timelineDuration)
        preview.update(project: stageProject, cursorTrack: cursorTrack)
        if let id = selectedZoomId, !p.zoomSegments.contains(where: { $0.id == id }) { selectedZoomId = nil }
        if let id = selectedTiltId, !p.tiltSegments.contains(where: { $0.id == id }) { selectedTiltId = nil }
        if let id = selectedMaskId, !p.masks.contains(where: { $0.id == id }) { selectedMaskId = nil }
        if let id = selectedCameraId, !p.camera.segments.contains(where: { $0.id == id }) { selectedCameraId = nil }
        if !p.hasCamera {
            selectedCameraId = nil
            cameraWindowSelected = false
            visibleAuxTracks.remove(.camera)
        }
        if let id = selection.clipId, !scene.clips.contains(where: { $0.id == id }) { selection.clipId = nil }
        if let r = selection.range, r.upperBound > scene.duration + 1e-6 { selection.range = nil }
        if stageAspect != p.export.aspect { stageAspect = p.export.aspect }
        if projectName != p.name { projectName = p.name }
        // Checkpoints change with saved edits, not with drag drafts.
        if session.revision != lastRevision {
            lastRevision = session.revision
            refreshCheckpoints()
        }
        let c = session.project
        let key = AudioKey(timeline: c.timeline, audio: c.audio, mic: c.sources.mic?.file, system: c.sources.system?.file,
                           micOverrides: c.trackOverrides.mic, systemOverrides: c.trackOverrides.system)
        if key != lastAudioKey { rebuildAudio() }
    }

    private func rebuildAudio() {
        let c = session.project
        lastAudioKey = AudioKey(timeline: c.timeline, audio: c.audio, mic: c.sources.mic?.file, system: c.sources.system?.file,
                                micOverrides: c.trackOverrides.mic, systemOverrides: c.trackOverrides.system)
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

    func refreshCheckpoints() {
        let list = (try? session.package.listCheckpoints()) ?? []
        if list != checkpoints { checkpoints = list }
    }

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
        do { try session.setWallpaper(URL(fileURLWithPath: path), label: "背景", author: .user) }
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

    /// Returns auxiliary tracks that already have segments in `project` (empty for fresh projects).
    static func defaultVisibleAuxTracks(for project: Project) -> Set<AuxiliaryTrack> {
        var result = Set<AuxiliaryTrack>()
        if !project.tiltSegments.isEmpty { result.insert(.tilt) }
        if !project.masks.isEmpty { result.insert(.mask) }
        if project.hasCamera && !project.camera.segments.isEmpty { result.insert(.camera) }
        return result
    }

    /// Which auxiliary timeline lanes (3D tilt, mask, camera) are expanded.
    /// Fresh projects start collapsed; existing projects auto-expand lanes that already contain segments.
    var visibleAuxTracks: Set<AuxiliaryTrack> = []
    var timelineHeight: Double {
        var visibleScene = scene
        visibleScene.visibleAuxTracks = visibleAuxTracks
        return visibleScene.height
    }
    /// Effective expanded auxiliary track count (ignores camera when project has no camera source).
    var visibleAuxTrackCount: Int {
        AuxiliaryTrack.displayOrder.filter { visibleAuxTracks.contains($0) && ($0 != .camera || hasCamera) }.count
    }
    /// Toggles a single auxiliary lane independently (multi-select).
    func toggleAuxTrack(_ track: AuxiliaryTrack) {
        if track == .camera && !hasCamera { return }
        if visibleAuxTracks.contains(track) {
            visibleAuxTracks.remove(track)
        } else {
            visibleAuxTracks.insert(track)
        }
    }
    /// Timeline magnification, 1 = the whole timeline fits (`TimelineViewport.zoom`). The slider over the timeline
    /// writes it; pinching or Command-scrolling on the timeline reports back here.
    var timelineZoom = 1.0

    /// Moves the playhead to the previous or next cut or clip edge.
    func jumpCut(forward: Bool) { seek(to: scene.edge(from: playback.time, forward: forward)) }

    var selectedEffect: EffectCut.Selection? {
        if let id = selectedZoomId { return .zoom(id) }
        if let id = selectedTiltId { return .tilt(id) }
        if let id = selectedMaskId { return .mask(id) }
        if let id = selectedCameraId { return .camera(id) }
        return nil
    }

    private var effectClipboard: EffectClipboard?

    var canCopyEffect: Bool { selectedEffect != nil }
    var hasEffectClipboard: Bool { effectClipboard != nil }
    var canPasteEffect: Bool {
        guard let copy = effectClipboard, let start = committedProject.timeMap.source(forTimeline: playback.time)?.source else { return false }
        return copy.paste(project: committedProject, sourceStart: start) != nil
    }
    var canDuplicateEffect: Bool {
        guard let selection = selectedEffect, let copy = EffectClipboard(project: committedProject, selection: selection) else { return false }
        return copy.duplicate(project: committedProject) != nil
    }
    var canCutEffect: Bool {
        guard let selection = selectedEffect else { return false }
        return EffectCut.ops(project: committedProject, selection: selection, timelineTime: playback.time, operation: .split) != nil
    }
    func copyEffect() {
        guard let selection = selectedEffect else { return }
        effectClipboard = EffectClipboard(project: committedProject, selection: selection)
    }
    func pasteEffect() {
        guard let copy = effectClipboard else { return }
        guard let start = committedProject.timeMap.source(forTimeline: playback.time)?.source,
              let ops = copy.paste(project: committedProject, sourceStart: start) else {
            showError("无法粘贴：目标空间不足或与同类片段重叠。")
            return
        }
        commit("粘贴动效", ops)
    }
    func duplicateEffect() {
        guard let selection = selectedEffect, let copy = EffectClipboard(project: committedProject, selection: selection) else { return }
        guard let ops = copy.duplicate(project: committedProject) else {
            showError("无法创建副本：没有足够的可用空间。")
            return
        }
        commit("创建动效副本", ops)
    }

    private func cutEffect(_ operation: EffectCut.Operation) -> Bool {
        guard let selectedEffect else { return false }
        if let ops = EffectCut.ops(project: committedProject, selection: selectedEffect, timelineTime: playback.time, operation: operation) {
            commit("编辑动效片段", ops)
        } else {
            showError("请将播放头移到所选动效片段内部。")
        }
        return true
    }

    func split() {
        if cutEffect(.split) { return }
        let t = playback.time
        guard t > 0.001, t < scene.duration - 0.001 else { return }
        commit("分割", [.split(SplitOp(time: t))])
    }

    /// Ripple trim the start of the clip under the playhead to the playhead (Q).
    func trimLeft() {
        if cutEffect(.trimLeft) { return }
        let current = TimelineScene.build(project: committedProject, track: nil)
        guard let result = current.trimLeftOps(at: playback.time) else { return }
        if playback.isPlaying { playback.pause() }
        if commit("切除左侧", result.ops) {
            selection = TimelineSelection()
            seek(to: min(result.seekTo, session.project.timelineDuration))
        }
    }

    /// Ripple trim the end of the clip under the playhead to the playhead (W).
    func trimRight() {
        if cutEffect(.trimRight) { return }
        let current = TimelineScene.build(project: committedProject, track: nil)
        guard let result = current.trimRightOps(at: playback.time) else { return }
        if playback.isPlaying { playback.pause() }
        if commit("切除右侧", result.ops) {
            selection = TimelineSelection()
            seek(to: min(result.seekTo, session.project.timelineDuration))
        }
    }

    func deleteSelection() {
        if selection.isEmpty, let id = selectedZoomId { removeZoom(id); return }
        if selection.isEmpty, let id = selectedTiltId { removeTilt(id); return }
        if selection.isEmpty, let id = selectedMaskId { removeMask(id); return }
        if selection.isEmpty, let id = selectedCameraId { removeCamera(id); return }
        guard let ops = selection.deleteOps(scene: scene) else { return }
        if commit("删除", ops) { selection = TimelineSelection() }
    }

    /// Selecting a zoom frames it on the stage; the playhead moves into the segment (its middle) when it is
    /// elsewhere, so the box is drawn over the moment it applies to.
    func selectZoom(_ id: String?) {
        selectedZoomId = id
        guard let id, let z = committedProject.zoomSegments.first(where: { $0.id == id }) else { return }
        tab = .zoom
        selectedTiltId = nil
        selectedMaskId = nil
        clearCameraSelection()
        selection = TimelineSelection()
        if playback.isPlaying { playback.pause() }
        let spans = committedProject.timeMap.spans(forSource: z.start, z.end)
        guard let a = spans.first?.timelineStart, let b = spans.last?.timelineEnd else { return }
        let t = playback.time
        if t < a || t > b { seek(to: (a + b) / 2) }
    }

    /// One selection at a time: a clip or a range on the timeline drops the zoom and keyframe selection.
    func selectClip(_ id: String?) {
        selection.clipId = id
        if id != nil { selection.range = nil; selectedZoomId = nil; selectedTiltId = nil; selectedMaskId = nil; clearCameraSelection() }
    }

    func selectRange(_ r: ClosedRange<Double>?) {
        selection.range = r
        if r != nil { selection.clipId = nil; selectedZoomId = nil; selectedTiltId = nil; selectedMaskId = nil; clearCameraSelection() }
    }

    func clearSelection() {
        selection = TimelineSelection()
        selectedZoomId = nil
        selectedTiltId = nil
        selectedMaskId = nil
        clearCameraSelection()
        if tab == .zoom || tab == .tilt || tab == .mask { returnToPersistentTab() }
    }

    /// Esc: closes what floats first (export, history), then drops the selection. False when nothing changed.
    @discardableResult
    func escape() -> Bool {
        if exportModel != nil { closeExport(); return true }
        if overlay != .none { overlay = .none; return true }
        guard selectedZoomId != nil || selectedTiltId != nil || selectedMaskId != nil || hasCameraSelection || !selection.isEmpty else { return false }
        clearSelection()
        return true
    }

    /// Selecting a 3D tilt segment opens the Tilt inspector and moves the playhead into the segment if elsewhere.
    func selectTilt(_ id: String?) {
        selectedTiltId = id
        guard let id, let t = committedProject.tiltSegments.first(where: { $0.id == id }) else { return }
        visibleAuxTracks.insert(.tilt)
        tab = .tilt
        selectedZoomId = nil
        selectedMaskId = nil
        clearCameraSelection()
        selection = TimelineSelection()
        if playback.isPlaying { playback.pause() }
        let spans = committedProject.timeMap.spans(forSource: t.start, t.end)
        guard let a = spans.first?.timelineStart, let b = spans.last?.timelineEnd else { return }
        let now = playback.time
        if now < a || now > b { seek(to: (a + b) / 2) }
    }

    func tiltMoveChanged(id: String, to start: Double) {
        dragChange(TimelineScene.moveTiltOps(project: committedProject, tiltId: id, toTimelineStart: start))
    }

    func tiltMoveEnded(id: String, to start: Double) {
        dragEnd("移动 3D 片段", TimelineScene.moveTiltOps(project: committedProject, tiltId: id, toTimelineStart: start))
    }

    func tiltResizeChanged(id: String, edge: ZoomEdge, to t: Double) {
        dragChange(TimelineScene.resizeTiltOps(project: committedProject, tiltId: id, edge: edge, toTimeline: t))
    }

    func tiltResizeEnded(id: String, edge: ZoomEdge, to t: Double) {
        dragEnd("3D 倾斜", TimelineScene.resizeTiltOps(project: committedProject, tiltId: id, edge: edge, toTimeline: t))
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
        dragEnd("缩放", TimelineScene.resizeOps(project: committedProject, zoomId: id, edge: edge, toTimeline: t))
    }

    func clipResizeChanged(id: String, edge: ResizeEdge, deltaTimeline: Double) {
        if playback.isPlaying { playback.pause() }
        skimTime = nil
        dragChange(TimelineScene.clipResizeOps(project: committedProject, clipId: id, edge: edge, deltaTimeline: deltaTimeline))
        previewClipResizeFrame(id: id, edge: edge)
    }

    func clipResizeEnded(id: String, edge: ResizeEdge, deltaTimeline: Double) {
        let ops = TimelineScene.clipResizeOps(project: committedProject, clipId: id, edge: edge, deltaTimeline: deltaTimeline)
        dragEnd("裁剪片段", ops)
        previewClipResizeFrame(id: id, edge: edge)
    }

    /// Keeps the stage on the edited edge while dragging so newly recovered source frames are immediately visible.
    private func previewClipResizeFrame(id: String, edge: ResizeEdge) {
        let p = session.displayProject
        guard let seg = p.timeMap.segments.first(where: { $0.clipId == id }) else { return }
        let t: Double
        switch edge {
        case .start: t = seg.timelineStart
        case .end: t = max(seg.timelineStart, seg.timelineEnd - 0.001)
        }
        playback.seek(to: min(max(t, 0), p.timelineDuration))
    }

    /// Adds a 2 s zoom at the playhead looking at `center` (normalized card coordinates) and selects it.
    func addZoomAtPlayhead(center: [Double] = [0.5, 0.5], scale: Double = 2) {
        let t = playback.time
        let end = min(t + 2, scene.duration)
        guard end - t >= TimelineMetrics.minZoomDuration else { return }
        let before = Set(session.project.zoomSegments.map(\.id))
        if commit("缩放", [.zoomAdd(ZoomAddOp(start: t, end: end, at: center, scale: scale, origin: .manual))]),
           let id = session.project.zoomSegments.first(where: { !before.contains($0.id) })?.id {
            selectZoom(id)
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
        if commit("缩放", [.zoomRemove(ZoomRemoveOp(id: id))]), selectedZoomId == id { selectedZoomId = nil }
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
        guard commit("缩放", TimelineScene.addZoomOps(slot, center: center)),
              let id = session.project.zoomSegments.first(where: { !before.contains($0.id) })?.id else { return }
        selection = TimelineSelection()
        selectZoom(id)
    }

    func timelineMoveChanged(id: String, to start: Double) {
        dragChange(TimelineScene.moveOps(project: committedProject, zoomId: id, toTimelineStart: start))
    }

    func timelineMoveEnded(id: String, to start: Double) {
        dragEnd("移动缩放", TimelineScene.moveOps(project: committedProject, zoomId: id, toTimelineStart: start))
    }

    /// A drag on the empty 3D tilt lane: adds a 3D segment over that timeline range and selects it.
    func addTilt(over slot: ClosedRange<Double>) {
        let before = Set(committedProject.tiltSegments.map(\.id))
        guard commit("3D 倾斜", TimelineScene.addTiltOps(slot)),
              let id = session.project.tiltSegments.first(where: { !before.contains($0.id) })?.id else { return }
        selection = TimelineSelection()
        selectTilt(id)
    }

    func removeTilt(_ id: String) {
        if commit("3D 倾斜", [.tiltRemove(TiltRemoveOp(id: id))]), selectedTiltId == id { selectedTiltId = nil }
    }

    // MARK: Privacy Masks

    func selectMask(_ id: String?) {
        selectedMaskId = id
        guard let id, let m = committedProject.masks.first(where: { $0.id == id }) else { return }
        visibleAuxTracks.insert(.mask)
        tab = .mask
        selectedZoomId = nil
        selectedTiltId = nil
        clearCameraSelection()
        selection = TimelineSelection()
        if playback.isPlaying { playback.pause() }
        let spans = committedProject.timeMap.spans(forSource: m.start, m.end)
        guard let a = spans.first?.timelineStart, let b = spans.last?.timelineEnd else { return }
        let now = playback.time
        if now < a || now > b { seek(to: (a + b) / 2) }
    }

    func addMask(over slot: ClosedRange<Double>) {
        let before = Set(committedProject.masks.map(\.id))
        let count = committedProject.masks.filter { m in
            committedProject.timeMap.spans(forSource: m.start, m.end).contains { $0.timelineStart < slot.upperBound && slot.lowerBound < $0.timelineEnd }
        }.count
        let offset = Double(count % 7) * 0.055
        let rect = [0.25 + offset, 0.25 + offset, 0.30, 0.16]
        guard commit("隐私打码", TimelineScene.addMaskOps(slot, rect: rect)),
              let id = session.project.masks.first(where: { !before.contains($0.id) })?.id else { return }
        selection = TimelineSelection()
        selectMask(id)
    }

    func setMaskStyle(_ id: String, _ style: MaskStyle) {
        commit("隐私打码", [.maskUpdate(MaskUpdateOp(id: id, style: style))])
    }

    func upsertMaskKeyframe(_ id: String, at sourceTime: Double, rect: [Double]) {
        guard let m = committedProject.masks.first(where: { $0.id == id }) else { return }
        let updated = m.upsertingKeyframe(at: sourceTime, rect: rect)
        commit("打码关键帧", [.maskUpdate(MaskUpdateOp(id: id, keyframes: updated, source: true))])
    }

    func removeMaskKeyframe(_ id: String, at sourceTime: Double) {
        guard let m = committedProject.masks.first(where: { $0.id == id }),
              var kfs = m.keyframes,
              let idx = m.keyframeIndex(near: sourceTime) else { return }
        kfs.remove(at: idx)
        if kfs.isEmpty {
            let fallback = m.rect(atSourceTime: sourceTime)
            commit("移除打码关键帧", [.maskUpdate(MaskUpdateOp(id: id, rect: fallback, clearKeyframes: true))])
        } else {
            commit("移除打码关键帧", [.maskUpdate(MaskUpdateOp(id: id, keyframes: kfs, source: true))])
        }
    }

    func clearMaskKeyframes(_ id: String) {
        guard let m = committedProject.masks.first(where: { $0.id == id }), m.hasKeyframes else { return }
        let current = m.rect(atSourceTime: sourceTimeAtPlayhead)
        commit("恢复静态打码", [.maskUpdate(MaskUpdateOp(id: id, rect: current, clearKeyframes: true))])
    }

    func removeMask(_ id: String) {
        if commit("隐私打码", [.maskRemove(MaskRemoveOp(id: id))]), selectedMaskId == id { selectedMaskId = nil }
    }

    func maskMoveChanged(id: String, to start: Double) {
        dragChange(TimelineScene.moveMaskOps(project: committedProject, maskId: id, toTimelineStart: start))
    }

    func maskMoveEnded(id: String, to start: Double) {
        dragEnd("移动打码", TimelineScene.moveMaskOps(project: committedProject, maskId: id, toTimelineStart: start))
    }

    func maskResizeChanged(id: String, edge: ZoomEdge, to t: Double) {
        dragChange(TimelineScene.resizeMaskOps(project: committedProject, maskId: id, edge: edge, toTimeline: t))
    }

    func maskResizeEnded(id: String, edge: ZoomEdge, to t: Double) {
        dragEnd("隐私打码", TimelineScene.resizeMaskOps(project: committedProject, maskId: id, edge: edge, toTimeline: t))
    }

    func regenerateZooms() {
        do { _ = try session.regenerateZooms(range: nil, params: AutoZoomParameters(), author: .user) }
        catch { showError(message(error)) }
    }

    // MARK: Camera

    var hasCamera: Bool { committedProject.hasCamera }

    // MARK: Replaceable tracks (GUI)

    func replaceTrackFromPanel(track: TrackKind, start: Double? = nil, end: Double? = nil, source: Bool = false) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = "替换 \(track.rawValue) 轨道素材"
        panel.message = track.isVideo
            ? "选择视频文件 (.mov / .mp4) 或 .laochen 工程包"
            : "选择音频或视频文件 (.wav / .m4a / .mp3 / .mp4 / .mov) 或 .laochen 工程包"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.session.replaceTrack(
                    track: track,
                    fromPath: url.path,
                    start: start,
                    end: end,
                    source: source,
                    fromStart: nil,
                    fromEnd: nil,
                    fit: .speed,
                    regenerateZoom: track == .screen,
                    author: .user
                )
                self.banner = nil
            } catch let e as LaochenError {
                self.banner = e.message
            } catch {
                self.banner = error.localizedDescription
            }
        }
    }

    func revertTrackOverride(id: String) {
        commit("track revert \(id)", [.trackRevert(TrackRevertOp(id: id))])
    }

    func clearTrackOverrides(track: TrackKind) {
        commit("track clear \(track.rawValue)", [.trackClear(TrackClearOp(track: track))])
    }
    var hasCameraSelection: Bool { selectedCameraId != nil || cameraWindowSelected }

    func clearCameraSelection() {
        selectedCameraId = nil
        cameraWindowSelected = false
    }

    private func dropOtherSelections() {
        selectedZoomId = nil
        selectedTiltId = nil
        selectedMaskId = nil
        selection = TimelineSelection()
    }

    /// Selecting a camera segment opens the Camera tab and puts the playhead inside it (its middle) when it is
    /// elsewhere, so the stage shows the webcam as that segment makes it.
    func selectCamera(_ id: String?) {
        guard let id, let c = committedProject.camera.segments.first(where: { $0.id == id }) else {
            selectedCameraId = nil
            return
        }
        visibleAuxTracks.insert(.camera)
        tab = .camera
        dropOtherSelections()
        cameraWindowSelected = false
        selectedCameraId = id
        if playback.isPlaying { playback.pause() }
        let spans = committedProject.timeMap.spans(forSource: c.start, c.end)
        guard let a = spans.first?.timelineStart, let b = spans.last?.timelineEnd else { return }
        let t = playback.time
        if t < a || t > b { seek(to: (a + b) / 2) }
    }

    /// A press on the small window on the stage selects it: its grips stay up and the Camera tab opens.
    func selectCameraWindow() {
        guard hasCamera else { return }
        if cameraWindowSelected, selectedCameraId == nil { return }
        tab = .camera
        dropOtherSelections()
        selectedCameraId = nil
        cameraWindowSelected = true
    }

    func removeCamera(_ id: String) {
        if commit("摄像头", [.cameraRemove(CameraRemoveOp(id: id))]), selectedCameraId == id { selectedCameraId = nil }
    }

    func setCameraMode(_ id: String, _ mode: CameraMode) {
        commit("摄像头", [.cameraUpdate(CameraUpdateOp(id: id, mode: mode))])
    }

    /// A click or drag on the empty camera lane: a full segment over that timeline range, selected.
    func addCamera(over slot: ClosedRange<Double>) {
        let p = committedProject
        let before = Set(p.camera.segments.map(\.id))
        guard let ops = CameraLane.addOps(project: p, slot: slot), commit("摄像头", ops),
              let id = session.project.camera.segments.first(where: { !before.contains($0.id) })?.id else { return }
        selectCamera(id)
    }

    func cameraMoveChanged(id: String, to start: Double) {
        dragChange(CameraLane.moveOps(project: committedProject, id: id, toTimelineStart: start))
    }

    func cameraMoveEnded(id: String, to start: Double) {
        dragEnd("移动摄像头", CameraLane.moveOps(project: committedProject, id: id, toTimelineStart: start))
    }

    func cameraResizeChanged(id: String, edge: ZoomEdge, to t: Double) {
        dragChange(CameraLane.resizeOps(project: committedProject, id: id, edge: edge, toTimeline: t))
    }

    func cameraResizeEnded(id: String, edge: ZoomEdge, to t: Double) {
        dragEnd("摄像头", CameraLane.resizeOps(project: committedProject, id: id, edge: edge, toTimeline: t))
    }

    /// Double-click on the webcam: leaves the full segment under the playhead, or makes the camera full from
    /// here (3 s, cut down to the free stretch). One undo step either way; nothing happens without room.
    func toggleFullAtPlayhead() {
        let t = min(max(playback.time, 0), scene.duration)
        guard let ops = CameraLane.toggleFullOps(project: committedProject, atTimeline: t, slot: scene.newCameraSlot(at: t)) else { return }
        let before = Set(committedProject.camera.segments.map(\.id))
        guard commit("摄像头", ops) else { return }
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
        let final = trimmed.isEmpty ? "快照 \(f.string(from: Date()))" : trimmed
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

    func closeExport() {
        guard let e = exportModel, !e.isBusy else { return }
        e.shutdown()
        exportModel = nil
    }
}

/// Debug only (`LAOCHEN_DEBUG_AUTOPLAY`): logs how late a 4 ms main-thread timer fires, p50 / p95 / max.
@MainActor
final class LatencyProbe: NSObject {
    static let shared = LatencyProbe()
    private var late: [Double] = []
    private var expected = 0.0
    private var lastLog = 0.0
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        expected = CACurrentMediaTime() + 0.004
        lastLog = CACurrentMediaTime()
        let t = Timer(timeInterval: 0.004, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        late.append(max(0, now - expected) * 1000)
        expected = now + 0.004
        guard now - lastLog > 2, !late.isEmpty else { return }
        lastLog = now
        late.sort()
        let line = String(format: "latency ms p50 %.1f p95 %.1f max %.1f (n %d)\n", late[late.count / 2], late[late.count * 95 / 100],
                          late.last ?? 0, late.count)
        FileHandle.standardError.write(Data(line.utf8))
        late.removeAll()
    }
}
