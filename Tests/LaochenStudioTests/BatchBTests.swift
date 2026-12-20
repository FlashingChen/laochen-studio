import XCTest
import LaochenCore
import LaochenIPC
import LaochenRender
@testable import LaochenStudioKit

@MainActor
final class BatchBTests: XCTestCase {
    private func tempDir(_ prefix: String = "laochen-batchb") throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func makeSession(in dir: URL, name: String = "Demo", duration: Double = 10) throws -> (ProjectSession, URL) {
        let project = Project.make(name: name, size: [1920, 1080], fps: 60, duration: duration)
        let pkg = try ProjectPackage.create(at: dir.appendingPathComponent("\(name).laochen"), project: project)
        let (p, loaded) = try ProjectPackage.open(at: pkg.url)
        return (ProjectSession(package: p, project: loaded), pkg.url)
    }

    // MARK: - Async GIF export via ExportManager & Router

    func testExportManagerRunsAndReportsGifJob() async throws {
        let dir = try tempDir()
        let (session, pkgURL) = try makeSession(in: dir)
        let out = dir.appendingPathComponent("anim.gif")
        let plan = try ExportPlan.resolveGif(
            project: session.project,
            output: out,
            aspect: "16:9",
            width: 640,
            fps: 10,
            layer: .composed
        )

        let manager = ExportManager()
        let job = try manager.start(project: session.project, packageURL: pkgURL, plan: plan) { _, _, options, _, progress in
            XCTAssertNotNil(options.gif)
            XCTAssertEqual(options.gif?.width, 640)
            progress(ExportProgress(framesDone: 5, totalFrames: 10, fraction: 0.5, elapsed: 0.2))
            try Data("GIF89a".utf8).write(to: options.output)
            return ExportResult(
                path: options.output.path,
                width: options.canvas.width,
                height: options.canvas.height,
                fps: options.fps,
                codec: "gif",
                frames: 10,
                duration: 1,
                hasAudio: false,
                audioNote: "GIF has no audio",
                bytes: 6,
                seconds: 0.3,
                speedFactor: 3.3,
                framesPerSecond: 33
            )
        }

        for _ in 0..<200 where job.status().state == .running {
            try await Task.sleep(for: .milliseconds(10))
        }
        let status = job.status()
        XCTAssertEqual(status.state, .finished)
        XCTAssertEqual(status.codec, "gif")
        XCTAssertEqual(status.fraction, 1, accuracy: 1e-9)
        XCTAssertEqual(status.result?.codec, "gif")
        XCTAssertEqual(status.result?.hasAudio, false)
    }

    func testRouterExportStartGifRejectsInvalidOptionsAndCancels() async throws {
        let dir = try tempDir()
        let (_, pkgURL) = try makeSession(in: dir)
        let host = AppModel()
        _ = try host.open(path: pkgURL.path)
        let router = Router(model: host, quit: {})

        let badCodec = await router.handle(IPCRequest(
            method: "export.start",
            project: pkgURL.path,
            params: ["out": .string(dir.appendingPathComponent("a.gif").path), "format": "gif", "codec": "h264"]
        ))
        XCTAssertFalse(badCodec.ok)
        XCTAssertEqual(badCodec.error?.code, "invalid_value")

        let badMulti = await router.handle(IPCRequest(
            method: "export.start",
            project: pkgURL.path,
            params: ["out": .string(dir.appendingPathComponent("b.gif").path), "format": "gif", "aspects": ["16:9", "9:16"]]
        ))
        XCTAssertFalse(badMulti.ok)

        let badWidth = await router.handle(IPCRequest(
            method: "export.start",
            project: pkgURL.path,
            params: ["out": .string(dir.appendingPathComponent("c.gif").path), "format": "gif", "width": 80]
        ))
        XCTAssertFalse(badWidth.ok)
    }

    // MARK: - ExportModel GIF mode & size estimation

    func testExportModelGifModeDefaultsAndNaming() throws {
        let dir = try tempDir()
        let (session, _) = try makeSession(in: dir)
        let model = ExportModel(session: session, host: AppModel(), time: 0, cursorTrack: nil, outputDirectory: dir)
        defer { model.shutdown() }

        XCTAssertEqual(model.fileExtension, "mp4")
        model.format = .gif
        XCTAssertEqual(model.fileExtension, "gif")
        XCTAssertEqual(model.gifFps, 12)
        XCTAssertEqual(model.gifWidth, 900)
        XCTAssertEqual(model.gifLayer, .composed)

        model.gifFps = 99
        XCTAssertEqual(model.gifFps, 30)
        model.gifFps = 0
        XCTAssertEqual(model.gifFps, 1)
        model.gifWidth = 5000
        XCTAssertEqual(model.gifWidth, 1920)
        model.gifWidth = 10
        XCTAssertEqual(model.gifWidth, 160)

        XCTAssertEqual(ExportModel.sanitizeFileName("clip.gif"), "clip")
        XCTAssertEqual(ExportModel.sanitizeFileName("CLIP.GIF"), "CLIP")
        let gifURLs = ExportModel.uniqueURLs(directory: dir, name: "clip.gif", aspects: [.widescreen], ext: "gif") {
            $0.lastPathComponent == "clip.gif"
        }
        XCTAssertEqual(gifURLs.map(\.lastPathComponent), ["clip 2.gif"])

        model.gifWidth = 900
        model.gifFps = 12
        let gifCanvas = model.canvas(for: .widescreen)
        XCTAssertEqual(gifCanvas.width, 900)
        XCTAssertEqual(
            model.estimatedBytes,
            ExportModel.estimateGifBytes(canvas: gifCanvas, fps: 12, duration: session.project.timelineDuration),
            accuracy: 1
        )
    }

    func testSourceAwareSizeEstimate() {
        let hd = CanvasSize(width: 1920, height: 1080)
        // 10s of 1080p60 at 10 MB source -> 8 Mbps base bitrate.
        let hevc = ExportModel.estimateBytes(
            canvas: hd, fps: 60, codec: .hevc, duration: 10,
            sourceBytes: 10_000_000, sourceDuration: 10, sourceSize: [1920, 1080], sourceFps: 60
        )
        XCTAssertEqual(hevc, 10_000_000, accuracy: 1)

        // H.264 uses 1.5x factor vs HEVC.
        let h264 = ExportModel.estimateBytes(
            canvas: hd, fps: 60, codec: .h264, duration: 10,
            sourceBytes: 10_000_000, sourceDuration: 10, sourceSize: [1920, 1080], sourceFps: 60
        )
        XCTAssertEqual(h264, 15_000_000, accuracy: 1)

        // Half fps -> half estimate.
        let halfFps = ExportModel.estimateBytes(
            canvas: hd, fps: 30, codec: .hevc, duration: 10,
            sourceBytes: 10_000_000, sourceDuration: 10, sourceSize: [1920, 1080], sourceFps: 60
        )
        XCTAssertEqual(halfFps, 5_000_000, accuracy: 1)

        // Missing source falls back to conservative formula.
        let fallback = ExportModel.estimateBytes(
            canvas: hd, fps: 60, codec: .hevc, duration: 10,
            sourceBytes: nil, sourceDuration: nil, sourceSize: nil, sourceFps: nil
        )
        XCTAssertEqual(fallback, ExportModel.estimateBytes(canvas: hd, fps: 60, codec: .hevc, duration: 10), accuracy: 1)

        // GIF estimate is positive and scales with duration/fps.
        let g1 = ExportModel.estimateGifBytes(canvas: CanvasSize(width: 900, height: 506), fps: 12, duration: 10)
        let g2 = ExportModel.estimateGifBytes(canvas: CanvasSize(width: 900, height: 506), fps: 12, duration: 20)
        XCTAssertGreaterThan(g1, 1_000_000)
        XCTAssertEqual(g2, g1 * 2, accuracy: 1)
    }

    // MARK: - CLIInstaller pure planning & temp-dir install

    func testCLIInstallerCandidatePaths() {
        let app = URL(fileURLWithPath: "/Applications/LaochenStudio.app")
        let candidates = CLIInstaller.candidateBinaryURLs(bundleURL: app)
        XCTAssertEqual(candidates.first?.path, "/Applications/laochen")
        XCTAssertTrue(candidates.contains(where: { $0.path == "/Applications/LaochenStudio.app/Contents/MacOS/laochen" }))
        XCTAssertTrue(candidates.contains(where: { $0.path == "/Applications/LaochenStudio.app/Contents/Resources/laochen" }))
    }

    func testCLIInstallerPlanVariantsAndInstallInTempDir() throws {
        let dir = try tempDir("laochen-cli-install")
        let fakeBin = dir.appendingPathComponent("laochen")
        try Data("#!/bin/sh\necho ok\n".utf8).write(to: fakeBin)

        let writableBinDir = dir.appendingPathComponent("homebrew-bin", isDirectory: true)
        let otherBinDir = dir.appendingPathComponent("local-bin", isDirectory: true)
        try FileManager.default.createDirectory(at: writableBinDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: otherBinDir, withIntermediateDirectories: true)

        // Ready -> prefers first writable directory.
        let readyPlan = CLIInstaller.plan(
            binaryCandidates: [fakeBin],
            pathDirectories: [writableBinDir.path, otherBinDir.path]
        )
        XCTAssertEqual(readyPlan.status, .ready(
            source: fakeBin.standardizedFileURL,
            destination: writableBinDir.appendingPathComponent("laochen")
        ))

        // Install into temp dir only (never touches /opt/homebrew/bin or /usr/local/bin).
        let installed = try CLIInstaller.install(plan: readyPlan)
        XCTAssertEqual(installed.path, writableBinDir.appendingPathComponent("laochen").path)
        let symlinkTarget = try FileManager.default.destinationOfSymbolicLink(atPath: installed.path)
        XCTAssertEqual(symlinkTarget, fakeBin.standardizedFileURL.path)

        // Already installed detects existing link to same binary.
        let alreadyPlan = CLIInstaller.plan(
            binaryCandidates: [fakeBin],
            pathDirectories: [writableBinDir.path, otherBinDir.path]
        )
        XCTAssertEqual(alreadyPlan.status, .alreadyInstalled(
            source: fakeBin.standardizedFileURL,
            destination: installed
        ))

        // Non-writable directories -> manual sudo command fallback.
        let manualPlan = CLIInstaller.plan(
            binaryCandidates: [fakeBin],
            pathDirectories: ["/opt/homebrew/bin", "/usr/local/bin"],
            fileExists: { $0 == fakeBin.path },
            isDirectory: { $0 == "/opt/homebrew/bin" || $0 == "/usr/local/bin" },
            isWritable: { _ in false },
            readSymlink: { _ in nil }
        )
        if case .needsManualInstall(let src, let dst, let cmd) = manualPlan.status {
            XCTAssertEqual(src.path, fakeBin.standardizedFileURL.path)
            XCTAssertEqual(dst.path, "/opt/homebrew/bin/laochen")
            XCTAssertTrue(cmd.contains("sudo ln -sf"))
        } else {
            XCTFail("Expected needsManualInstall, got \(manualPlan.status)")
        }

        // Missing binary.
        let missing = dir.appendingPathComponent("nope")
        let missingPlan = CLIInstaller.plan(binaryCandidates: [missing], pathDirectories: [writableBinDir.path])
        XCTAssertEqual(missingPlan.status, .binaryMissing(searched: [missing]))
    }
}
