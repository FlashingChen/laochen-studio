import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
import LaochenCore
@testable import LaochenStudioKit

@MainActor
final class WallpaperTests: XCTestCase {
    private var dir: URL!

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

    func testMissingAbsoluteImageIsStillRejected() throws {
        let s = try makeSession()
        let op = try EditOp.decodeList(from: Data(#"{"ops":[{"op":"style.set","background":{"type":"image","path":"/nope/missing.png"}}]}"#.utf8))
        XCTAssertThrowsError(try s.apply(label: nil, ops: op, dryRun: false))
    }
}
