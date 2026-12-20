import Foundation
import LaochenCore
import Observation

/// One open project: the package on disk plus its undo history. This is the layer the SwiftUI
/// GUI observes. Every write goes validate -> apply -> save -> push undo, and the
/// in-memory state only advances once the save succeeded.
@MainActor
@Observable
final class ProjectSession {
    private(set) var package: ProjectPackage
    private(set) var edit: EditSession
    /// Bumped after every committed change so views and watchers can react.
    private(set) var revision = 0
    /// A not-yet-committed variant of the project shown while a slider is dragged. Never saved, never in the
    /// undo history; `commitDraft` turns the final value into one ordinary undo step.
    private(set) var draft: Project?
    /// A different, valid `project.json` found on disk that the host did not write (see `ExternalChange`).
    private(set) var pendingReload: Project?
    /// `project.json` changed on disk into something unreadable.
    private(set) var externalProblem: String?

    private var lastWritten: Data?
    @ObservationIgnored private var watcher: PackageWatcher?

    var project: Project { edit.project }
    /// What views and the renderer show: the draft while dragging, else the committed project.
    var displayProject: Project { draft ?? edit.project }

    init(package: ProjectPackage, project: Project) {
        self.package = package
        self.edit = EditSession(project: project)
        self.lastWritten = try? Data(contentsOf: package.projectFileURL)
    }

    /// Starts watching the package folder for edits made outside the host.
    func startWatching() {
        guard watcher == nil else { return }
        watcher = PackageWatcher(directory: package.url) { [weak self] in self?.checkExternalChange() }
    }

    func stopWatching() { watcher?.stop(); watcher = nil }

    /// The package folder was moved to `url` (a rename) and now carries `name`. The undo history stays; the
    /// new name is written into `project.json` and into every history step, so undo never restores the old one.
    func relocate(to url: URL, name: String) throws {
        let wasWatching = watcher != nil
        stopWatching()
        package = ProjectPackage(url: url)
        var next = edit
        next.setName(name)
        if next.project != edit.project {
            try package.save(next.project)
            lastWritten = try? Data(contentsOf: package.projectFileURL)
        }
        edit = next
        draft = nil
        revision += 1
        if wasWatching { startWatching() }
    }

    /// Sets the project's group in memory and on disk without touching undo history.
    func setGroup(_ group: String?) throws {
        var next = edit
        next.setGroup(group)
        if next.project != edit.project {
            try package.save(next.project)
            lastWritten = try? Data(contentsOf: package.projectFileURL)
        }
        edit = next
        if var d = draft {
            d.group = group
            draft = d
        }
        revision += 1
        pendingReload = nil
        externalProblem = nil
    }

    /// Compares `project.json` with what the host last wrote (called by the watcher; tests call it directly).
    func checkExternalChange() {
        let current = try? Data(contentsOf: package.projectFileURL)
        switch ExternalChange.decide(lastWritten: lastWritten, current: current, hostProject: project) {
        case .ignore: pendingReload = nil; externalProblem = nil
        case .offerReload(let p): pendingReload = p; externalProblem = nil
        case .unreadable(let why): pendingReload = nil; externalProblem = why
        }
    }

    /// Applies the on-disk version as one undoable step.
    func reloadFromDisk(author: EditAuthor = .user) throws {
        guard let next = pendingReload else { return }
        var copy = edit
        try copy.replace(with: next, label: "reload from disk", author: author)
        try commit(copy)
        lastWritten = try? Data(contentsOf: package.projectFileURL)
        pendingReload = nil
        externalProblem = nil
    }

    /// Dismisses the offer and writes the host's version back, so disk and memory agree again.
    func keepHostVersion() throws {
        try package.save(project)
        lastWritten = try? Data(contentsOf: package.projectFileURL)
        pendingReload = nil
        externalProblem = nil
    }

    // MARK: Drafts (live slider previews)

    /// Shows `ops` applied to the committed project without touching history or disk.
    func previewDraft(ops: [EditOp]) throws { draft = try edit.preview(ops: ops) }

    func cancelDraft() { draft = nil }

    /// Ends a drag: clears the draft and applies the final ops as ONE undo step.
    @discardableResult
    func commitDraft(label: String?, ops: [EditOp], author: EditAuthor = .user) throws -> ApplyReport {
        draft = nil
        return try apply(label: label, ops: ops, dryRun: false, author: author)
    }

    func info() throws -> ProjectInfo {
        ProjectInfo(project: project, package: package, session: edit, checkpoints: try package.listCheckpoints().count)
    }

    // MARK: Writes

    func apply(label: String?, ops: [EditOp], dryRun: Bool, author: EditAuthor = .cli) throws -> ApplyReport {
        if dryRun { return try edit.dryRun(label: label, ops: ops) }
        var next = edit
        let report = try next.apply(label: label, ops: ops, author: author)
        if report.changed {
            try commit(next)
            RecordingDefaults.remember(after: ops, author: author, project: next.project)
        }
        return report
    }

    func undo(steps: Int) throws -> [String] {
        var next = edit
        let labels = try next.undo(steps: steps)
        try commit(next)
        return labels
    }

    func redo(steps: Int) throws -> [String] {
        var next = edit
        let labels = try next.redo(steps: steps)
        try commit(next)
        return labels
    }

    // MARK: Cursor-driven edits

    /// Replaces auto zoom segments from cursor.jsonl. One undo step; manual segments are never touched.
    /// Uses an image (a Mac wallpaper or any picture) as the background: a downscaled copy goes into the package's
    /// `backgrounds/` folder, then `style.set` points at it, as one undo step.
    @discardableResult
    func setWallpaper(_ image: URL, label: String = "wallpaper", author: EditAuthor = .cli) throws -> ApplyReport {
        let relative = try Wallpapers.importImage(image, into: package.url)
        let report = try apply(label: label, ops: [.styleSet(StyleSetOp(background: .image(relative)))], dryRun: false, author: author)
        RecordingDefaults.rememberWallpaper(image, author: author)
        return report
    }

    func regenerateZooms(range: ClosedRange<Double>?, params: AutoZoomParameters, label: String = "zoom regenerate",
                         author: EditAuthor = .cli) throws -> ZoomRegenerateReport {
        let track = try package.loadCursorTrack(for: project)
        let plan = try project.autoZoomPlan(track: track, params: params, sourceRange: range)
        var notes: [String] = []
        if let meta = track.meta, !meta.keyEventsCaptured { notes.append("This recording has no key events; zooms come from clicks only.") }
        if track.clickCount == 0 && track.keyEventCount == 0 { notes.append("The recording has no clicks or typing, so there is nothing to zoom on.") }
        if !plan.ops.isEmpty { _ = try apply(label: label, ops: plan.ops, dryRun: false, author: author) }
        return ZoomRegenerateReport(removed: plan.removed, added: plan.added, changed: !plan.ops.isEmpty,
                                    totalZooms: project.zoomSegments.count, notes: notes)
    }

    /// Detects idle stretches and, unless `listOnly`, speeds them up or cuts them as one undo step.
    func compressIdle(range: ClosedRange<Double>?, params: IdleParameters, listOnly: Bool, author: EditAuthor = .cli) throws -> IdleReport {
        let track = try package.loadCursorTrack(for: project)
        let plan = try project.idlePlan(track: track, params: params, sourceRange: range)
        var applied = false
        if !listOnly, !plan.ops.isEmpty {
            _ = try apply(label: "edit idle (\(params.mode.rawValue))", ops: plan.ops, dryRun: false, author: author)
            applied = true
        }
        return IdleReport(mode: params.mode, minDuration: params.minDuration, factor: params.mode == .speedUp ? params.factor : nil,
                          applied: applied, listOnly: listOnly, ranges: plan.ranges, savedSeconds: plan.savedSeconds,
                          timelineDuration: project.timelineDuration)
    }

    func createCheckpoint(name: String, note: String?) throws -> CheckpointInfo {
        try package.createCheckpoint(name: name, note: note, project: project)
    }

    /// Restoring is itself one undoable step. Returns false if the project already matched.
    func restoreCheckpoint(name: String, author: EditAuthor = .cli) throws -> Bool {
        let saved = try package.loadCheckpoint(name: name)
        var next = edit
        try next.replace(with: saved, label: "restore checkpoint \"\(name)\"", author: author)
        guard next.project != edit.project else { return false }
        try commit(next)
        return true
    }

    private func commit(_ next: EditSession) throws {
        try package.save(next.project)
        lastWritten = try? Data(contentsOf: package.projectFileURL)
        edit = next
        draft = nil
        revision += 1
        // A host write replaces whatever was on disk, so an earlier external-change offer is moot.
        pendingReload = nil
        externalProblem = nil
    }
}

struct ZoomRegenerateReport: Codable, Equatable {
    var removed: [String]
    var added: [ZoomDraft]
    var changed: Bool
    var totalZooms: Int
    var notes: [String]
}

struct IdleReport: Codable, Equatable {
    var mode: IdleMode
    var minDuration: Double
    var factor: Double?
    var applied: Bool
    var listOnly: Bool
    var ranges: [IdleRange]
    var savedSeconds: Double
    /// Timeline duration after the edit (or the current one when nothing was applied).
    var timelineDuration: Double
}
