import Foundation
import LaochenCore

/// One row of the History panel: an edit with its author badge, or a checkpoint flag.
struct HistoryItem: Identifiable, Equatable {
    enum Kind: Equatable { case edit(EditAuthor), checkpoint(name: String) }
    var id: String
    var title: String
    var date: Date
    var kind: Kind
    /// Undone steps (they can still be redone) are shown faded above the live ones.
    var isRedo = false
}

enum HistoryItems {
    /// Newest first: redo steps on top, then undo steps and checkpoints interleaved by time.
    static func merge(undo: [HistoryEntry], redo: [HistoryEntry], checkpoints: [CheckpointInfo]) -> [HistoryItem] {
        var live: [HistoryItem] = undo.enumerated().map { i, e in
            HistoryItem(id: "u\(i)", title: displayTitle(e.label), date: e.date, kind: .edit(e.author))
        }
        for c in checkpoints {
            live.append(HistoryItem(id: "c-\(c.name)", title: c.name, date: c.createdAt, kind: .checkpoint(name: c.name)))
        }
        // Stable for equal dates: edits keep their order (most recent first).
        live = live.enumerated().sorted { a, b in
            a.element.date != b.element.date ? a.element.date > b.element.date : a.offset < b.offset
        }.map(\.element)
        let future = redo.enumerated().reversed().map { i, e in
            HistoryItem(id: "r\(i)", title: displayTitle(e.label), date: e.date, kind: .edit(e.author), isRedo: true)
        }
        return future + live
    }

    /// Short words like the design: "zoom.update" -> "Zoom", "edit.delete-range" -> "Cut".
    static func displayTitle(_ label: String) -> String {
        let l = label.trimmingCharacters(in: .whitespaces)
        if l.hasPrefix("restore checkpoint") { return "Restore" }
        if l.hasPrefix("batch of") { return "Batch" }
        if l.hasPrefix("edit idle") { return "Idle" }
        if l == "auto-zoom" || l.hasPrefix("zoom regenerate") { return "Auto zoom" }
        let map: [String: String] = [
            "edit.split": "Split", "edit.delete-range": "Cut", "edit.trim": "Trim", "edit.speed": "Speed",
            "cursor.set": "Cursor", "style.set": "Style", "audio.set": "Audio",
        ]
        if let m = map[l] { return m }
        if l.hasPrefix("zoom.") { return "Zoom" }
        if l.hasPrefix("tilt.") { return "Tilt" }
        return l.isEmpty ? l : l.prefix(1).uppercased() + l.dropFirst()
    }
}
