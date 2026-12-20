import AppKit
import CryptoKit
import Foundation
import ImageIO
import LaochenCore
import UniformTypeIdentifiers

/// The Mac's own wallpapers as video backgrounds: the current desktop picture and the full-size pictures in
/// `/System/Library/Desktop Pictures` (the `.madesktop` entries are download-on-demand assets with only a tiny
/// thumbnail on disk, so they are skipped). A chosen wallpaper is copied into the package, downscaled, as
/// `backgrounds/<name>.jpg`, so the project stays portable and renders do not decode a 6K HEIC each time.
enum Wallpapers {
    struct Item: Codable, Equatable, Sendable, Identifiable {
        var name: String
        var path: String
        /// True for the current desktop picture.
        var current: Bool
        var id: String { path }
    }

    static let systemFolder = URL(fileURLWithPath: "/System/Library/Desktop Pictures", isDirectory: true)
    static let imageExtensions: Set<String> = ["heic", "jpg", "jpeg", "png", "tif", "tiff"]
    /// Longest side of the copy stored in the package (covers a 4K export).
    static let importedMaxPixels = 4096
    static let folder = "backgrounds"

    /// Candidate directories for wallpapers bundled with the app (inside the `.app` bundle first, then repo-root fallbacks
    /// for `swift run` / `swift test`).
    static var bundledFolders: [URL] {
        var candidates: [URL] = []
        if let resourceURL = Bundle.main.resourceURL {
            candidates.append(resourceURL.appendingPathComponent("Wallpapers", isDirectory: true))
        }
        candidates.append(
            Bundle.main.bundleURL
                .deletingLastPathComponent()
                .appendingPathComponent("Resources/Wallpapers", isDirectory: true)
        )
        candidates.append(
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
                .appendingPathComponent("Resources/Wallpapers", isDirectory: true)
        )
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // LaochenStudioKit
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // repo root
        candidates.append(repoRoot.appendingPathComponent("Resources/Wallpapers", isDirectory: true))

        var seen = Set<String>()
        return candidates.compactMap { url in
            let std = url.standardizedFileURL
            guard seen.insert(std.path).inserted else { return nil }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: std.path, isDirectory: &isDir), isDir.boolValue else {
                return nil
            }
            return std
        }
    }

    /// Current desktop pictures first (one per screen, deduplicated), then bundled wallpapers, then the system wallpapers by name.
    @MainActor
    static func list(bundledFolders: [URL] = bundledFolders) -> [Item] {
        var items: [Item] = []
        var seen = Set<String>()
        for screen in NSScreen.screens {
            if let url = NSWorkspace.shared.desktopImageURL(for: screen), isUsableImage(url) {
                let path = url.standardizedFileURL.path
                if seen.insert(path).inserted {
                    items.append(Item(name: url.deletingPathExtension().lastPathComponent, path: path, current: true))
                }
            }
        }
        for dir in bundledFolders {
            let bundled = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil,
                                                                        options: [.skipsHiddenFiles])) ?? []
            for url in bundled.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending })
            where imageExtensions.contains(url.pathExtension.lowercased()) && isUsableImage(url) {
                let path = url.standardizedFileURL.path
                if seen.insert(path).inserted {
                    items.append(Item(name: url.deletingPathExtension().lastPathComponent, path: path, current: false))
                }
            }
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: systemFolder, includingPropertiesForKeys: nil,
                                                                 options: [.skipsHiddenFiles])) ?? []
        for url in files.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending })
        where imageExtensions.contains(url.pathExtension.lowercased()) {
            let path = url.standardizedFileURL.path
            if seen.insert(path).inserted {
                items.append(Item(name: url.deletingPathExtension().lastPathComponent, path: path, current: false))
            }
        }
        return items
    }

    /// The background a new recording starts with: the desktop picture of the main screen when the app can read
    /// it (a picture in a protected folder such as Downloads may not be), else a built-in macOS wallpaper.
    @MainActor
    static func current() -> URL? {
        if let screen = NSScreen.main ?? NSScreen.screens.first, let url = NSWorkspace.shared.desktopImageURL(for: screen),
           isUsableImage(url) { return url }
        let system = list().filter { !$0.current }
        let pick = system.first { $0.name == "Sonoma" } ?? system.first { $0.name.hasPrefix("Mac ") } ?? system.first
        return pick.map { URL(fileURLWithPath: $0.path) }
    }

    static func isUsableImage(_ url: URL) -> Bool {
        guard imageExtensions.contains(url.pathExtension.lowercased()),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else { return false }
        return min(w, h) >= 720
    }

    /// A wallpaper by name (case-insensitive, from `list()`) or by file path.
    @MainActor
    static func resolve(_ nameOrPath: String) throws -> URL {
        let expanded = (nameOrPath as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            let url = URL(fileURLWithPath: expanded)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw LaochenError(.imageNotFound, "No image at \(url.path).")
            }
            guard isUsableImage(url) else {
                throw LaochenError(.invalidValue, "\(url.lastPathComponent) is not a readable image of at least 720 px.")
            }
            return url
        }
        let all = list()
        if nameOrPath.lowercased() == "current" {
            if let c = all.first(where: \.current) { return URL(fileURLWithPath: c.path) }
            throw LaochenError(.invalidValue, "The desktop picture cannot be read.",
                               hint: "It may be in a protected folder (Downloads, Desktop, Documents). Pick a name from `laochen style wallpapers`.")
        }
        guard let hit = all.first(where: { $0.name.lowercased() == nameOrPath.lowercased() }) else {
            throw LaochenError(.invalidValue, "No wallpaper named \"\(nameOrPath)\".",
                               hint: "See `laochen style wallpapers`, use `current`, or give an image path.")
        }
        return URL(fileURLWithPath: hit.path)
    }

    /// Copies a downscaled JPEG of `source` into the package and returns its package-relative path.
    /// The same source always maps to the same file, so choosing it again does not copy it again.
    static func importImage(_ source: URL, into package: URL) throws -> String {
        let relative = packagePath(for: source)
        let dest = package.appendingPathComponent(relative)
        if FileManager.default.fileExists(atPath: dest.path) { return relative }
        guard let image = thumbnail(source, maxPixels: importedMaxPixels) else {
            throw LaochenError(.invalidValue, "Cannot read the image \(source.lastPathComponent).")
        }
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let out = CGImageDestinationCreateWithURL(dest as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw LaochenError(.ioError, "Cannot write \(dest.path).")
        }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(out) else { throw LaochenError(.ioError, "Cannot write \(dest.path).") }
        return relative
    }

    /// Where `importImage` stores `source` inside a package (stable, so the picker can tell which one is in use).
    static func packagePath(for source: URL) -> String {
        let digest = SHA256.hash(data: Data(source.standardizedFileURL.path.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        let base = source.deletingPathExtension().lastPathComponent
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "-")
        return "\(folder)/\(base.isEmpty ? "wallpaper" : base)-\(digest).jpg"
    }

    /// An image scaled so its longest side is at most `maxPixels` (ImageIO decodes HEIC at reduced size quickly).
    static func thumbnail(_ url: URL, maxPixels: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}

/// Small wallpaper previews for the Style panel, decoded once off the main thread.
actor WallpaperThumbnails {
    static let shared = WallpaperThumbnails()
    private var cache: [String: CGImage] = [:]

    func image(for path: String) -> CGImage? {
        if let c = cache[path] { return c }
        guard let img = Wallpapers.thumbnail(URL(fileURLWithPath: path), maxPixels: 160) else { return nil }
        cache[path] = img
        return img
    }
}
