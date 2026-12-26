import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
import LaochenCore
import LaochenIPC
@testable import LaochenStudioKit

@MainActor
final class WallpaperTests: XCTestCase {
    private nonisolated(unsafe) var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("laochen-wall-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    /// A plain PNG of the given size, standing in for a desktop picture.
    private func writeImage(_ name: String, width: Int, height: Int) throws -> URL {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let url = dir.appendingPathComponent(name)
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private func makeSession() throws -> ProjectSession {
        let project = Project.make(name: "W", size: [1920, 1080], fps: 60, duration: 10)
        let pkg = try ProjectPackage.create(at: dir.appendingPathComponent("W.laochen"), project: project)
        let (p, loaded) = try ProjectPackage.open(at: pkg.url)
        return ProjectSession(package: p, project: loaded)
    }

    func testPackagePathIsStableAndSafe() {
        let a = Wallpapers.packagePath(for: URL(fileURLWithPath: "/System/Library/Desktop Pictures/Mac Blue.heic"))
        XCTAssertEqual(a, Wallpapers.packagePath(for: URL(fileURLWithPath: "/System/Library/Desktop Pictures/Mac Blue.heic")))
        XCTAssertTrue(a.hasPrefix("backgrounds/Mac-Blue-"))
        XCTAssertTrue(a.hasSuffix(".jpg"))
        XCTAssertNotEqual(a, Wallpapers.packagePath(for: URL(fileURLWithPath: "/elsewhere/Mac Blue.heic")))
    }

    func testImportDownscalesIntoPackage() throws {
        let big = try writeImage("big.png", width: 6000, height: 3000)
        XCTAssertTrue(Wallpapers.isUsableImage(big))
        let pkg = dir.appendingPathComponent("P", isDirectory: true)
        let rel = try Wallpapers.importImage(big, into: pkg)
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(pkg.appendingPathComponent(rel) as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, Wallpapers.importedMaxPixels)
        XCTAssertEqual(props[kCGImagePropertyPixelHeight] as? Int, Wallpapers.importedMaxPixels / 2)
        XCTAssertEqual(try Wallpapers.importImage(big, into: pkg), rel, "importing again reuses the copy")
    }

    func testTinyImagesAreNotWallpapers() throws {
        XCTAssertFalse(Wallpapers.isUsableImage(try writeImage("thumb.png", width: 214, height: 130)))
    }

    func testSetWallpaperIsOneUndoStepWithRelativePath() throws {
        let s = try makeSession()
        let before = s.project.style.background
        try s.setWallpaper(try writeImage("desk.png", width: 2000, height: 1250), author: .user)
        XCTAssertEqual(s.project.style.background.type, .image)
        let path = try XCTUnwrap(s.project.style.background.path)
        XCTAssertFalse(path.hasPrefix("/"), "stored inside the package, so the project stays portable")
        XCTAssertTrue(FileManager.default.fileExists(atPath: s.package.url.appendingPathComponent(path).path))
        _ = try s.undo(steps: 1)
        XCTAssertEqual(s.project.style.background, before)
    }

    func testApplyWallpaperBatchCanUndo() async throws {
        let initial = try makeSession()
        let image = try writeImage("batch.png", width: 1280, height: 720)
        let host = AppModel()
        let session = try host.open(path: initial.package.url.path)
        let before = session.project.style
        let router = Router(model: host, quit: {})
        let response = await router.handle(IPCRequest(method: "apply", params: ["ops": [
            ["op": "style.set", "wallpaper": .string(image.path), "padding": 0.12]
        ]]))
        XCTAssertTrue(response.ok, "\(String(describing: response.error))")
        XCTAssertEqual(session.project.style.background.type, .image)
        let path = try XCTUnwrap(session.project.style.background.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: session.package.url.appendingPathComponent(path).path))
        _ = try session.undo(steps: 1)
        XCTAssertEqual(session.project.style, before)
    }

    func testMissingAbsoluteImageIsStillRejected() throws {
        let s = try makeSession()
        let op = try EditOp.decodeList(from: Data(#"{"ops":[{"op":"style.set","background":{"type":"image","path":"/nope/missing.png"}}]}"#.utf8))
        XCTAssertThrowsError(try s.apply(label: nil, ops: op, dryRun: false))
    }

    func testBundledWallpapersAreDiscoveredBeforeSystemAndImported() throws {
        let bundled = dir.appendingPathComponent("BundledWallpapers", isDirectory: true)
        try FileManager.default.createDirectory(at: bundled, withIntermediateDirectories: true)

        func writeBundled(_ name: String, width: Int, height: Int, type: UTType) throws -> URL {
            let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(CGColor(red: 0.1, green: 0.5, blue: 0.9, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let url = bundled.appendingPathComponent(name)
            let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
            XCTAssertTrue(CGImageDestinationFinalize(dest))
            return url
        }

        let validPNG = try writeBundled("Alpha Wave.png", width: 1280, height: 720, type: .png)
        let validJPG = try writeBundled("Beta Wave.jpg", width: 1600, height: 900, type: .jpeg)
        _ = try writeBundled("Too Small.png", width: 640, height: 480, type: .png)
        try Data("not an image".utf8).write(to: bundled.appendingPathComponent("README.txt"))

        let items = Wallpapers.list(bundledFolders: [bundled, bundled])
        let alphaIdx = try XCTUnwrap(items.firstIndex(where: { $0.path == validPNG.standardizedFileURL.path }))
        let betaIdx = try XCTUnwrap(items.firstIndex(where: { $0.path == validJPG.standardizedFileURL.path }))
        XCTAssertEqual(items[alphaIdx].name, "Alpha Wave")
        XCTAssertFalse(items[alphaIdx].current)
        XCTAssertEqual(items[betaIdx].name, "Beta Wave")
        XCTAssertFalse(items[betaIdx].current)
        XCTAssertLessThan(alphaIdx, betaIdx)
        XCTAssertEqual(items.filter { $0.path == validPNG.standardizedFileURL.path }.count, 1, "deduplicated across folders")
        XCTAssertFalse(items.contains(where: { $0.name == "Too Small" }))
        XCTAssertFalse(items.contains(where: { $0.name == "README" }))

        if let lastCurrentIdx = items.lastIndex(where: \.current) {
            XCTAssertLessThan(lastCurrentIdx, alphaIdx, "bundled wallpapers appear after current desktop pictures")
        }
        if let firstSystemIdx = items.firstIndex(where: { $0.path.hasPrefix(Wallpapers.systemFolder.path + "/") }) {
            XCTAssertLessThan(betaIdx, firstSystemIdx, "bundled wallpapers appear before system wallpapers")
        }

        let pkg = dir.appendingPathComponent("BundledPkg", isDirectory: true)
        let importedPNG = try Wallpapers.importImage(URL(fileURLWithPath: items[alphaIdx].path), into: pkg)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pkg.appendingPathComponent(importedPNG).path))
        let importedJPG = try Wallpapers.importImage(URL(fileURLWithPath: items[betaIdx].path), into: pkg)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pkg.appendingPathComponent(importedJPG).path))
    }
}
