import Foundation
import LaochenCore

/// Pure helpers for the project library (tested without views).
enum LibraryLogic {
    enum GroupMode: String, CaseIterable, Sendable {
        case project
        case date
    }

    static let ungroupedTitle = "未归类"

    struct Section: Equatable, Identifiable {
        var id: String { groupName.map { "group:\($0)" } ?? "other:\(title)" }
        var title: String
        var groupName: String? = nil
        var entries: [LibraryEntry]
    }

    /// Groups entries by their `group` field, ordered by each group's most recent `modifiedAt` desc then name,
    /// with ungrouped entries placed last under "未归类".
    static func projectSections(_ entries: [LibraryEntry]) -> [Section] {
        var byGroup: [String: [LibraryEntry]] = [:]
        var ungrouped: [LibraryEntry] = []
        for e in ProjectLibrary.sorted(entries) {
            if let g = ProjectGroupNaming.normalize(e.group) {
                byGroup[g, default: []].append(e)
            } else {
                ungrouped.append(e)
            }
        }
        let orderedGroups = ProjectLibrary.groups(in: entries)
        var out: [Section] = orderedGroups.compactMap { summary in
            guard let items = byGroup[summary.name], !items.isEmpty else { return nil }
            return Section(title: summary.name, groupName: summary.name, entries: items)
        }
        if !ungrouped.isEmpty {
            out.append(Section(title: ungroupedTitle, groupName: nil, entries: ungrouped))
        }
        return out
    }

    /// Groups entries (already newest first) by when they last changed: Today, Yesterday, This Week, This Month,
    /// then one section per month ("November 2026").
    static func sections(_ entries: [LibraryEntry], now: Date, calendar: Calendar = .current) -> [Section] {
        var out: [Section] = []
        let today = calendar.startOfDay(for: now)
        let monthFormat = DateFormatter()
        monthFormat.calendar = calendar
        monthFormat.timeZone = calendar.timeZone
        monthFormat.locale = Locale(identifier: "en_US_POSIX")
        monthFormat.dateFormat = "MMMM yyyy"
        for e in entries {
            let day = calendar.startOfDay(for: e.modifiedAt)
            let days = calendar.dateComponents([.day], from: day, to: today).day ?? 0
            let title: String
            if days <= 0 { title = "Today" }
            else if days == 1 { title = "Yesterday" }
            else if days < 7 { title = "This Week" }
            else if calendar.isDate(e.modifiedAt, equalTo: now, toGranularity: .month) { title = "This Month" }
            else { title = monthFormat.string(from: e.modifiedAt) }
            if out.last?.title == title { out[out.count - 1].entries.append(e) }
            else { out.append(Section(title: title, entries: [e])) }
        }
        return out
    }

    /// "21:23" today, "Yesterday 21:23", "Mon 21:23" this week, "Dec 3" this year, else "Dec 3, 2025".
    static func dateLabel(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 0 { f.dateFormat = "HH:mm" }
        else if days == 1 { f.dateFormat = "'Yesterday' HH:mm" }
        else if days < 7 { f.dateFormat = "EEE HH:mm" }
        else if calendar.isDate(date, equalTo: now, toGranularity: .year) { f.dateFormat = "MMM d" }
        else { f.dateFormat = "MMM d, yyyy" }
        return f.string(from: date)
    }

    /// "0:42", "12:05", "1:02:03".
    static func duration(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    /// The entry to select after `removed` disappears: the next one, else the previous one.
    static func neighbour(of removed: String, in entries: [LibraryEntry]) -> String? {
        guard let i = entries.firstIndex(where: { $0.path == removed }) else { return nil }
        if i + 1 < entries.count { return entries[i + 1].path }
        return i > 0 ? entries[i - 1].path : nil
    }

    /// How many cards of at least `minimum` points fit in `width`.
    static func columns(width: Double, minimum: Double, spacing: Double) -> Int {
        max(1, Int(((width + spacing) / (minimum + spacing)).rounded(.down)))
    }

    static let videoExtensions: Set<String> = ["mov", "mp4", "m4v"]

    /// What a file dropped on the library does.
    enum DropAction: Equatable { case open(URL), importVideo(URL), ignore }

    static func dropAction(_ url: URL) -> DropAction {
        let ext = url.pathExtension.lowercased()
        if ext == ProjectPackage.packageExtension { return .open(url) }
        if videoExtensions.contains(ext) { return .importVideo(url) }
        return .ignore
    }

    // MARK: Single-layer folders (logical view only; packages stay flat on disk)

    struct FolderSummary: Equatable, Identifiable {
        var id: String { name }
        var name: String
        var entries: [LibraryEntry]
        var count: Int { entries.count }
    }

    /// All logical folders: every non-empty `group` in `entries` plus persisted (possibly empty) custom folders,
    /// deduplicated and sorted by name. Counts reflect projects currently carrying that group.
    static func folders(in entries: [LibraryEntry], customFolders: [String]) -> [FolderSummary] {
        var byName: [String: [LibraryEntry]] = [:]
        for name in customFolders {
            if let g = ProjectGroupNaming.normalize(name) { byName[g] = byName[g] ?? [] }
        }
        for e in ProjectLibrary.sorted(entries) {
            if let g = ProjectGroupNaming.normalize(e.group) { byName[g, default: []].append(e) }
        }
        return byName.map { FolderSummary(name: $0.key, entries: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func allFolderNames(in entries: [LibraryEntry], customFolders: [String]) -> [String] {
        folders(in: entries, customFolders: customFolders).map(\.name)
    }

    /// Projects at the library root: only those without a `group`.
    static func ungrouped(_ entries: [LibraryEntry]) -> [LibraryEntry] {
        ProjectLibrary.sorted(entries.filter { ProjectGroupNaming.normalize($0.group) == nil })
    }

    static func entries(_ entries: [LibraryEntry], inFolder name: String) -> [LibraryEntry] {
        let target = ProjectGroupNaming.normalize(name)
        return ProjectLibrary.sorted(entries.filter { ProjectGroupNaming.normalize($0.group) == target })
    }
}

/// Testable core of deleting the open project from the editor: pauses playback first, then goes through the
/// host's normal trash path (which closes the session, fires `onClose` and bumps `libraryRevision`).
enum EditorDeleteFlow {
    @MainActor
    static func perform(host: AppModel, path: String, pausePlayback: () -> Void) throws {
        pausePlayback()
        _ = try host.trash(path: path)
    }
}

/// Typed payload for dragging a library project onto a folder (or the root-folder back button).
/// Base64 keeps arbitrary file paths (spaces, Chinese, newlines) unambiguous and lets drop targets
/// ignore ordinary text dragged from elsewhere.
enum ProjectDragPayload {
    static let prefix = "laochen-project:v1:"

    static func encode(path: String) -> String {
        prefix + Data(path.utf8).base64EncodedString()
    }

    static func parse(_ raw: String) -> String? {
        guard raw.hasPrefix(prefix) else { return nil }
        let token = String(raw.dropFirst(prefix.count))
        guard let data = Data(base64Encoded: token), !data.isEmpty,
              let path = String(data: data, encoding: .utf8), !path.isEmpty else { return nil }
        return path
    }
}
