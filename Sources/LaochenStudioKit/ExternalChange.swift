import Foundation
import LaochenCore

/// What to do when `project.json` changes on disk. Pure, so the decision is tested without a file watcher.
///
/// Behaviour: the host's in-memory project stays the truth and is never replaced
/// silently. A change that is not the host's own last write is offered as a small Reload capsule. Reload
/// applies the disk version as one undoable step; "keep mine" writes the host version back over it.
public enum ExternalChange {
    public enum Decision: Equatable, Sendable {
        /// The file is what the host wrote, or decodes to the same project.
        case ignore
        /// A different, valid project is on disk.
        case offerReload(Project)
        /// The file is missing or not a valid project; nothing to reload.
        case unreadable(String)
    }

    public static func decide(lastWritten: Data?, current: Data?, hostProject: Project) -> Decision {
        guard let current else { return .unreadable("project.json is missing") }
        if let lastWritten, lastWritten == current { return .ignore }
        let decoded: Project
        do { decoded = try ProjectCoding.decoder().decode(Project.self, from: current) }
        catch { return .unreadable("project.json on disk is not valid") }
        if decoded == hostProject { return .ignore }
        do { try decoded.validate() }
        catch let e as LaochenError { return .unreadable(e.message) }
        catch { return .unreadable("project.json on disk is not valid") }
        return .offerReload(decoded)
    }
}

/// Watches a package folder (project.json is replaced atomically, so the folder is the thing to watch) and
/// calls `onChange` on the main actor after the burst of events settles.
@MainActor
final class PackageWatcher {
    private var source: DispatchSourceFileSystemObject?
    private var pending: Task<Void, Never>?
    private let onChange: @MainActor () -> Void

    init?(directory: URL, debounce: Duration = .milliseconds(250), onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend], queue: .main)
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pending?.cancel()
                self.pending = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: debounce)
                    guard !Task.isCancelled else { return }
                    self?.onChange()
                }
            }
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    func stop() {
        pending?.cancel()
        source?.cancel()
        source = nil
    }

    deinit { source?.cancel() }
}
