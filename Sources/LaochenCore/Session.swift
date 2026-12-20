import Foundation

public struct ProjectSummary: Codable, Equatable, Sendable {
    public var timelineDuration: Double
    public var clips: Int
    public var zoomSegments: Int
    public var tiltSegments: Int

    public init(_ p: Project) {
        timelineDuration = p.timelineDuration
        clips = p.timeline.clips.count
        zoomSegments = p.zoomSegments.count
        tiltSegments = p.tiltSegments.count
    }
}

public struct ApplyReport: Codable, Equatable, Sendable {
    public var label: String
    public var dryRun: Bool
    /// False when the batch left the project unchanged (nothing was pushed on the undo stack).
    public var changed: Bool
    public var ops: [OpResult]
    public var before: ProjectSummary
    public var after: ProjectSummary

    public init(label: String, dryRun: Bool, changed: Bool, ops: [OpResult], before: ProjectSummary, after: ProjectSummary) {
        self.label = label; self.dryRun = dryRun; self.changed = changed
        self.ops = ops; self.before = before; self.after = after
    }

    /// A report for a request that turned out to need no edits.
    public static func unchanged(label: String, project: Project, dryRun: Bool) -> ApplyReport {
        ApplyReport(label: label, dryRun: dryRun, changed: false, ops: [],
                    before: ProjectSummary(project), after: ProjectSummary(project))
    }
}

/// Who made an edit. The GUI tags its own edits `user`; IPC requests are `cli` unless they say otherwise;
/// the in-app assistant's agent runs set `agent` (through `LAOCHEN_AUTHOR`, which the CLI forwards).
public enum EditAuthor: String, Codable, CaseIterable, Sendable {
    case user, agent, cli

    /// Lenient parse for wire input: anything unknown counts as `cli`.
    public static func parse(_ text: String?) -> EditAuthor {
        guard let text, let a = EditAuthor(rawValue: text.lowercased()) else { return .cli }
        return a
    }
}

public struct HistoryEntry: Codable, Equatable, Sendable {
    public var label: String
    public var date: Date
    public var author: EditAuthor

    public init(label: String, date: Date, author: EditAuthor = .cli) {
        self.label = label; self.date = date; self.author = author
    }
}

public struct HistoryListing: Codable, Equatable, Sendable {
    /// Most recent first.
    public var undo: [HistoryEntry]
    /// Next redo first.
    public var redo: [HistoryEntry]
}

/// A project plus the one undo/redo history shared by people and agents. Pure value logic:
/// no file I/O, so the host decides when to persist.
public struct EditSession: Sendable {
    private struct Step: Sendable {
        var label: String
        var date: Date
        var author: EditAuthor
        var before: Project
        var after: Project
    }

    public static let maxHistory = 200

    public private(set) var project: Project
    private var undoStack: [Step] = []
    private var redoStack: [Step] = []

    public init(project: Project) { self.project = project }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public var history: HistoryListing {
        HistoryListing(
            undo: undoStack.reversed().map { HistoryEntry(label: $0.label, date: $0.date, author: $0.author) },
            redo: redoStack.reversed().map { HistoryEntry(label: $0.label, date: $0.date, author: $0.author) }
        )
    }

    // MARK: Apply

    /// Runs all ops on a copy. Any failure throws and leaves the session untouched.
    private func run(_ ops: [EditOp]) throws -> (Project, [OpResult]) {
        guard !ops.isEmpty else { throw LaochenError(.invalidOp, "The batch has no ops.") }
        var working = project
        var results: [OpResult] = []
        for (index, op) in ops.enumerated() {
            do { results.append(try working.apply(op)) }
            catch let e as LaochenError { throw e.prefixed("ops[\(index)] (\(op.name)) failed, nothing was applied") }
        }
        return (working, results)
    }

    public static func defaultLabel(for ops: [EditOp]) -> String {
        ops.count == 1 ? ops[0].name : "batch of \(ops.count) ops"
    }

    /// Validates the batch and reports what would change, without applying it.
    public func dryRun(label: String? = nil, ops: [EditOp]) throws -> ApplyReport {
        let (next, results) = try run(ops)
        return ApplyReport(label: label ?? Self.defaultLabel(for: ops), dryRun: true, changed: next != project,
                           ops: results, before: ProjectSummary(project), after: ProjectSummary(next))
    }

    /// The project the batch would produce, without applying it (live previews while a slider is dragged).
    public func preview(ops: [EditOp]) throws -> Project { try run(ops).0 }

    /// Applies the batch atomically as ONE undo step.
    @discardableResult
    public mutating func apply(label: String? = nil, ops: [EditOp], author: EditAuthor = .cli, now: Date = Date()) throws -> ApplyReport {
        let (next, results) = try run(ops)
        let name = label ?? Self.defaultLabel(for: ops)
        let report = ApplyReport(label: name, dryRun: false, changed: next != project, ops: results,
                                 before: ProjectSummary(project), after: ProjectSummary(next))
        if report.changed { commit(next, label: name, author: author, date: now) }
        return report
    }

    /// Replaces the whole project (used by checkpoint restore). Validated, and undoable.
    public mutating func replace(with next: Project, label: String, author: EditAuthor = .cli, now: Date = Date()) throws {
        try next.validate()
        if next != project { commit(next, label: label, author: author, date: now) }
    }

    private mutating func commit(_ next: Project, label: String, author: EditAuthor, date: Date) {
        undoStack.append(Step(label: label, date: date, author: author, before: project, after: next))
        if undoStack.count > Self.maxHistory { undoStack.removeFirst(undoStack.count - Self.maxHistory) }
        redoStack.removeAll()
        project = next
    }

    /// Renames the project everywhere in the session, history included: the name follows the package folder,
    /// so undo and redo never bring an old name back. Not an undo step itself.
    public mutating func setName(_ name: String) {
        project.name = name
        for i in undoStack.indices { undoStack[i].before.name = name; undoStack[i].after.name = name }
        for i in redoStack.indices { redoStack[i].before.name = name; redoStack[i].after.name = name }
    }

    /// Sets the project's group everywhere in the session, history included: grouping is library metadata,
    /// so undo and redo never bring an old group back. Not an undo step itself.
    public mutating func setGroup(_ group: String?) {
        project.group = group
        for i in undoStack.indices { undoStack[i].before.group = group; undoStack[i].after.group = group }
        for i in redoStack.indices { redoStack[i].before.group = group; redoStack[i].after.group = group }
    }

    // MARK: Undo / redo

    /// Undoes up to `steps` steps. Throws `nothing_to_undo` if there is nothing at all.
    @discardableResult
    public mutating func undo(steps: Int = 1) throws -> [String] {
        guard steps >= 1 else { throw LaochenError(.invalidValue, "steps must be at least 1.") }
        guard canUndo else { throw LaochenError(.nothingToUndo, "There is nothing to undo.") }
        var labels: [String] = []
        for _ in 0..<steps {
            guard let step = undoStack.popLast() else { break }
            project = step.before
            redoStack.append(step)
            labels.append(step.label)
        }
        return labels
    }

    @discardableResult
    public mutating func redo(steps: Int = 1) throws -> [String] {
        guard steps >= 1 else { throw LaochenError(.invalidValue, "steps must be at least 1.") }
        guard canRedo else { throw LaochenError(.nothingToRedo, "There is nothing to redo.") }
        var labels: [String] = []
        for _ in 0..<steps {
            guard let step = redoStack.popLast() else { break }
            project = step.after
            undoStack.append(step)
            labels.append(step.label)
        }
        return labels
    }
}
