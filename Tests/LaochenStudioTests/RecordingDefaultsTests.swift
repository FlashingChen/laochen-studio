import XCTest
import LaochenCapture
import LaochenCore
@testable import LaochenStudioKit

final class RecordingDefaultsTests: XCTestCase {
    private var suite: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        suiteName = "laochen-defaults-\(UUID().uuidString)"
        suite = UserDefaults(suiteName: suiteName)
        RecordingDefaults.remembering = true
    }

    override func tearDown() { suite.removePersistentDomain(forName: suiteName) }

    private func project(camera: Bool) -> Project {
        var p = Project.make(name: "R", size: [1920, 1080], fps: 60, duration: 10)
        if camera { p.sources.camera = CameraSource(file: "camera.mov", size: [1760, 1328], fps: 30) }
        return p
    }

    private func run(_ p: inout Project, _ json: String) throws {
        for op in try EditOp.decodeList(from: Data("{\"ops\": \(json)}".utf8)) { _ = try p.apply(op) }
    }

    func testNothingStoredGivesNoOps() {
        XCTAssertTrue(RecordingDefaults.load(suite).ops(for: project(camera: true)).isEmpty)
    }

    func testOnlyPersonEditsOfOutputAndCameraAreRemembered() throws {
        var p = project(camera: true)
        try run(&p, #"[{"op":"output.set","aspect":"3:4","exportAspects":["4:3","3:4"]},{"op":"camera.set","aspect":"3:4","center":[0.7,0.2],"size":0.3,"mirror":true,"roundness":0.5}]"#)
        RecordingDefaults.remember(after: [.cameraSet(CameraSetOp(mirror: true))], author: .agent, project: p, defaults: suite)
        XCTAssertNil(suite.data(forKey: RecordingDefaults.key), "agent edits are not remembered")
        RecordingDefaults.remember(after: [.styleSet(StyleSetOp(padding: 0.1))], author: .user, project: p, defaults: suite)
        XCTAssertNil(suite.data(forKey: RecordingDefaults.key), "other ops are not remembered")
        RecordingDefaults.remember(after: [.cameraSet(CameraSetOp(mirror: true))], author: .user, project: p, defaults: suite)
        let stored = RecordingDefaults.load(suite)
        XCTAssertEqual(stored.aspect, "3:4")
        XCTAssertEqual(stored.exportAspects, ["4:3", "3:4"])
        XCTAssertEqual(stored.layouts?["3:4"]?.size, 0.3)
        XCTAssertEqual(stored.mirror, true)
        XCTAssertEqual(stored.roundness, 0.5)

        // A new recording with a camera gets all of it; one without gets only the aspects.
        var withCamera = project(camera: true)
        for op in stored.ops(for: withCamera) { _ = try withCamera.apply(op) }
        XCTAssertEqual(withCamera.export.aspect, "3:4")
        XCTAssertEqual(withCamera.export.exportAspects, ["4:3", "3:4"])
        XCTAssertEqual(withCamera.camera.layouts["3:4"]?.center, [0.7, 0.2])
        XCTAssertTrue(withCamera.camera.mirror)
        XCTAssertEqual(withCamera.camera.roundness, 0.5)

        let without = project(camera: false)
        let ops = stored.ops(for: without)
        XCTAssertEqual(ops.count, 1)
        var copy = without
        for op in ops { _ = try copy.apply(op) }
        XCTAssertEqual(copy.export.aspect, "3:4")
    }

    func testProjectWithoutCameraNeverOverwritesCameraChoices() throws {
        var stored = RecordingDefaults()
        stored.mirror = true
        stored.roundness = 0.5
        let next = stored.updated(from: project(camera: false))
        XCTAssertEqual(next.mirror, true)
        XCTAssertEqual(next.roundness, 0.5)
    }

    func testUnknownAspectsInStoredValuesAreIgnored() {
        var stored = RecordingDefaults()
        stored.aspect = "5:7"
        stored.exportAspects = ["5:7"]
        XCTAssertTrue(stored.ops(for: project(camera: false)).isEmpty)
    }

    // MARK: - Record HUD Preferences & Multi-Display Picker

    @MainActor
    private func makeHost() -> AppModel {
        AppModel(recentsURL: FileManager.default.temporaryDirectory.appendingPathComponent("recents-\(UUID().uuidString).json"))
    }

    private func sampleDisplays() throws -> [DisplayTarget] {
        try JSONDecoder().decode([DisplayTarget].self, from: Data(#"""
        [{"id":1,"name":"Built-in Retina Display","frame":[0,0,1512,982],"pixelSize":[3024,1964],"scale":2,"isMain":true},
         {"id":5,"name":"External Display","frame":[-273,-1080,1920,1080],"pixelSize":[3840,2160],"scale":2,"isMain":false}]
        """#.utf8))
    }

    @MainActor
    func testRecordHUDPreferencesPersistAndRestore() {
        let host = makeHost()
        let first = RecordModel(host: host, defaults: suite)
        // With camera == false, changing mic, systemAudio, cameraID, and source persists via didSet without touching hardware.
        first.mic = true
        first.systemAudio = true
        first.cameraID = "cam-b"
        first.source = .area

        let raw = suite.data(forKey: RecordHUDPrefs.key)
        XCTAssertNotNil(raw)
        XCTAssertEqual(RecordHUDPrefs.key, "RecordHUDPrefs.v1")

        let restored = RecordModel(host: host, defaults: suite)
        XCTAssertTrue(restored.mic)
        XCTAssertTrue(restored.systemAudio)
        XCTAssertFalse(restored.camera)
        XCTAssertEqual(restored.cameraID, "cam-b")
        XCTAssertEqual(restored.source, .area)
        XCTAssertFalse(restored.cameraLive, "restoring preferences must not start hardware in init")

        // Verify camera == true restores as well (written directly to avoid starting a real camera in tests).
        RecordHUDPrefs(mic: true, systemAudio: true, camera: true, cameraID: "cam-b", source: RecordModel.Source.area.rawValue)
            .save(suite)
        let restoredWithCamera = RecordModel(host: host, defaults: suite)
        XCTAssertTrue(restoredWithCamera.camera)
        XCTAssertEqual(restoredWithCamera.cameraID, "cam-b")
        XCTAssertFalse(restoredWithCamera.cameraLive, "restoring camera preference must not start hardware in init")
    }

    @MainActor
    func testRecordHUDPreferencesRespectRememberingFlag() {
        let host = makeHost()
        let rm = RecordModel(host: host, defaults: suite)
        rm.mic = true
        rm.systemAudio = false
        rm.source = .window

        RecordingDefaults.remembering = false
        rm.mic = false
        rm.systemAudio = true
        rm.source = .area
        RecordingDefaults.remembering = true

        let loaded = RecordHUDPrefs.load(suite)
        XCTAssertTrue(loaded.mic)
        XCTAssertFalse(loaded.systemAudio)
        XCTAssertEqual(loaded.source, RecordModel.Source.window.rawValue)
    }

    @MainActor
    func testRecordHUDPreferencesFallbackForUnknownSource() {
        RecordHUDPrefs(mic: true, systemAudio: true, camera: false, cameraID: nil, source: 999).save(suite)
        let restored = RecordModel(host: makeHost(), defaults: suite)
        XCTAssertEqual(restored.source, .display)
        XCTAssertTrue(restored.mic)
        XCTAssertTrue(restored.systemAudio)
    }

    @MainActor
    func testSuspendCameraPreviewPreservesCameraPreference() {
        RecordHUDPrefs(mic: true, systemAudio: false, camera: true, cameraID: "cam-1", source: RecordModel.Source.display.rawValue)
            .save(suite)
        let rm = RecordModel(host: makeHost(), defaults: suite)
        XCTAssertTrue(rm.camera)
        XCTAssertFalse(rm.cameraPreviewSuspended)

        // cameraLive is false, so suspending never touches real camera hardware.
        rm.suspendCameraPreview()
        XCTAssertTrue(rm.cameraPreviewSuspended)
        XCTAssertTrue(rm.camera, "suspendCameraPreview must preserve the user's camera preference")
        XCTAssertTrue(RecordHUDPrefs.load(suite).camera, "stored camera preference must stay true after hiding HUD")

        // Guard resume with snapshot flag so tests never open a real camera.
        rm.setSnapshotCamera(true, cameras: [])
        rm.resumeCameraPreviewIfNeeded()
        XCTAssertFalse(rm.cameraPreviewSuspended)
        XCTAssertTrue(rm.camera)

        // A fresh model still restores camera == true.
        let next = RecordModel(host: makeHost(), defaults: suite)
        XCTAssertTrue(next.camera)
        XCTAssertEqual(next.cameraID, "cam-1")
    }

    @MainActor
    func testHUDPanelHeightDoesNotExpandForMultipleCamerasOrDisplays() throws {
        let rm = RecordModel(host: makeHost(), defaults: suite)
        rm.source = .display
        let baseIdleH = rm.hudPanelHeight()

        rm.displays = try sampleDisplays()
        rm.setSnapshotCamera(true, cameras: [
            CameraTarget(id: "a", name: "Cam A", isDefault: true, format: "1280x720 @ 30"),
            CameraTarget(id: "b", name: "Cam B", isDefault: false, format: "1920x1080 @ 30"),
        ])
        XCTAssertEqual(rm.hudPanelHeight(), baseIdleH,
                       "removed cameraList and displayList bars must not inflate hudPanelHeight()")

        rm.source = .window
        XCTAssertGreaterThan(rm.hudPanelHeight(), baseIdleH,
                             "selectedWindowPill still needs room in .window mode")

        rm.setSnapshotPhase(.countdown(2))
        let countdownH = rm.hudPanelHeight()
        XCTAssertLessThan(countdownH, baseIdleH + 52)
    }

    @MainActor
    func testShouldShowDisplayPickers() throws {
        let rm = RecordModel(host: makeHost(), defaults: suite)
        let twoDisplays = try sampleDisplays()

        XCTAssertFalse(rm.shouldShowDisplayPickers, "0 displays should not show picker")
        rm.displays = [twoDisplays[0]]
        XCTAssertFalse(rm.shouldShowDisplayPickers, "1 display should not show picker")

        rm.displays = twoDisplays
        XCTAssertTrue(rm.shouldShowDisplayPickers, "2 displays in idle .display mode should show picker")

        rm.source = .window
        XCTAssertFalse(rm.shouldShowDisplayPickers)
        rm.source = .area
        XCTAssertFalse(rm.shouldShowDisplayPickers)
        rm.source = .display
        XCTAssertTrue(rm.shouldShowDisplayPickers)

        rm.setSnapshotPhase(.countdown(3))
        XCTAssertFalse(rm.shouldShowDisplayPickers)
        rm.setSnapshotPhase(.recording, elapsed: 2)
        XCTAssertFalse(rm.shouldShowDisplayPickers)
        rm.setSnapshotPhase(.paused, elapsed: 2)
        XCTAssertFalse(rm.shouldShowDisplayPickers)
        rm.setSnapshotPhase(.idle)
        XCTAssertTrue(rm.shouldShowDisplayPickers)
    }

    @MainActor
    func testCameraDrawerExpandsAndCollapsesHUDPanelHeight() {
        let rm = RecordModel(host: makeHost(), defaults: suite)
        rm.source = .display
        let baseIdleH = rm.hudPanelHeight()
        XCTAssertFalse(rm.cameraDrawerOpen)

        var layoutChanges = 0
        rm.onLayoutChanged = { layoutChanges += 1 }

        // Drawer open with 0 cameras expands height by drawer height + VStack spacing (12).
        rm.setSnapshotCamera(false, cameras: [])
        rm.cameraDrawerOpen = true
        XCTAssertEqual(rm.hudPanelHeight(), baseIdleH + RecordModel.cameraDrawerHeight(cameraCount: 0) + 12)
        XCTAssertGreaterThan(layoutChanges, 0)

        // Height grows for 1 and 2 cameras, and caps the visible list at 3 rows for 4+ cameras.
        let oneCam = [CameraTarget(id: "a", name: "Cam A", isDefault: true, format: "1280x720 @ 30")]
        let twoCams = oneCam + [CameraTarget(id: "b", name: "Cam B", isDefault: false, format: "1920x1080 @ 30")]
        let fourCams = twoCams + [
            CameraTarget(id: "c", name: "Cam C", isDefault: false, format: "1920x1080 @ 30"),
            CameraTarget(id: "d", name: "Cam D", isDefault: false, format: "1920x1080 @ 30"),
        ]

        rm.setSnapshotCamera(false, cameras: oneCam)
        let h1 = rm.hudPanelHeight()
        XCTAssertEqual(h1, baseIdleH + RecordModel.cameraDrawerHeight(cameraCount: 1) + 12)

        rm.setSnapshotCamera(false, cameras: twoCams)
        let h2 = rm.hudPanelHeight()
        XCTAssertGreaterThan(h2, h1)
        XCTAssertEqual(h2, baseIdleH + RecordModel.cameraDrawerHeight(cameraCount: 2) + 12)

        rm.setSnapshotCamera(false, cameras: fourCams)
        let h4 = rm.hudPanelHeight()
        XCTAssertEqual(h4, baseIdleH + RecordModel.cameraDrawerHeight(cameraCount: 3) + 12,
                       "device picker list height should cap at 3 visible rows")

        // Window mode includes both selectedWindowPill and the camera drawer.
        rm.source = .window
        XCTAssertEqual(rm.hudPanelHeight(), h4 + 52)
        rm.source = .display

        // Closing collapses right back to base idle height.
        rm.cameraDrawerOpen = false
        XCTAssertEqual(rm.hudPanelHeight(), baseIdleH)
    }

    @MainActor
    func testCameraDrawerClosesAutomaticallyWhenPhaseLeavesIdle() {
        let rm = RecordModel(host: makeHost(), defaults: suite)
        rm.source = .display
        let baseIdleH = rm.hudPanelHeight()
        rm.setSnapshotCamera(false, cameras: [
            CameraTarget(id: "a", name: "Cam A", isDefault: true, format: "1280x720 @ 30"),
        ])

        for nonIdle: RecordModel.Phase in [.countdown(3), .starting, .recording, .paused, .stopping] {
            rm.setSnapshotPhase(.idle)
            rm.cameraDrawerOpen = true
            XCTAssertTrue(rm.cameraDrawerOpen)
            XCTAssertGreaterThan(rm.hudPanelHeight(), baseIdleH)

            rm.setSnapshotPhase(nonIdle, elapsed: 1)
            XCTAssertFalse(rm.cameraDrawerOpen, "cameraDrawerOpen must close when entering \(nonIdle)")
            XCTAssertLessThan(rm.hudPanelHeight(), baseIdleH + 20, "hudPanelHeight must collapse when leaving .idle")
        }
    }

    @MainActor
    func testToggleCameraDrawerAutoEnablesCameraAndGuardsNonIdle() {
        let rm = RecordModel(host: makeHost(), defaults: suite)
        let cam = CameraTarget(id: "a", name: "Cam A", isDefault: true, format: "1280x720 @ 30")

        // With 0 cameras, opening the drawer leaves camera off.
        rm.setSnapshotCamera(false, cameras: [])
        rm.toggleCameraDrawer()
        XCTAssertTrue(rm.cameraDrawerOpen)
        XCTAssertFalse(rm.camera)
        rm.toggleCameraDrawer()
        XCTAssertFalse(rm.cameraDrawerOpen)

        // With cameras available, opening the drawer turns camera on (safe in snapshot mode).
        rm.setSnapshotCamera(false, cameras: [cam])
        rm.toggleCameraDrawer()
        XCTAssertTrue(rm.cameraDrawerOpen)
        XCTAssertTrue(rm.camera)
        rm.toggleCameraDrawer()
        XCTAssertFalse(rm.cameraDrawerOpen)
        XCTAssertTrue(rm.camera, "closing the drawer keeps the camera on for the bubble")

        // Cannot open the drawer while recording.
        rm.setSnapshotPhase(.recording, elapsed: 2)
        rm.toggleCameraDrawer()
        XCTAssertFalse(rm.cameraDrawerOpen)
    }

    @MainActor
    func testHUDBarFrameGeometry() {
        let screenFrame = NSRect(x: 100, y: 50, width: 1440, height: 900)
        let bar = StudioController.hudBarFrame(on: screenFrame)
        XCTAssertEqual(RecordHUD.idleWidth, 520)
        XCTAssertEqual(RecordHUD.recordingWidth, 228)
        XCTAssertEqual(bar.width, RecordHUD.idleWidth)
        XCTAssertEqual(bar.height, 56)
        XCTAssertEqual(bar.midX, screenFrame.midX, accuracy: 0.001)
        XCTAssertEqual(bar.minY, screenFrame.minY + 60 + 16, accuracy: 0.001)
    }

    // MARK: - Wallpaper & Background Defaults

    private func makeUsablePNG(named name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("laochen-wp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("\(name).png")
        let width = 720
        let height = 720
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        let data = rep.representation(using: .png, properties: [:])!
        try data.write(to: url)
        return url
    }

    func testRememberWallpaperRespectsAuthorAndRememberingFlag() {
        let url = URL(fileURLWithPath: "/tmp/SomeWallpaper.png")

        RecordingDefaults.rememberWallpaper(url, author: .cli, defaults: suite)
        XCTAssertNil(suite.data(forKey: RecordingDefaults.key), "cli edits must not be remembered")

        RecordingDefaults.rememberWallpaper(url, author: .agent, defaults: suite)
        XCTAssertNil(suite.data(forKey: RecordingDefaults.key), "agent edits must not be remembered")

        RecordingDefaults.remembering = false
        RecordingDefaults.rememberWallpaper(url, author: .user, defaults: suite)
        XCTAssertNil(suite.data(forKey: RecordingDefaults.key), "remembering == false must not persist")
        RecordingDefaults.remembering = true

        RecordingDefaults.rememberWallpaper(url, author: .user, defaults: suite)
        let loaded = RecordingDefaults.load(suite)
        XCTAssertEqual(loaded.wallpaperPath, url.standardizedFileURL.path)
        XCTAssertEqual(loaded.wallpaperName, "SomeWallpaper")
        XCTAssertNil(loaded.background)
    }

    @MainActor
    func testResolvedWallpaperURLDirectFallbackAndMissing() throws {
        let directURL = try makeUsablePNG(named: "OceanWave")
        let bundledURL = try makeUsablePNG(named: "DesertDusk")
        let items = [Wallpapers.Item(name: "DesertDusk", path: bundledURL.path, current: false)]

        RecordingDefaults.rememberWallpaper(directURL, author: .user, defaults: suite)
        var loaded = RecordingDefaults.load(suite)
        XCTAssertEqual(loaded.resolvedWallpaperURL(wallpapers: items), directURL.standardizedFileURL)

        // When the original file is gone, fall back to matching wallpaperName (case-insensitive).
        try FileManager.default.removeItem(at: directURL)
        loaded.wallpaperName = "desertdusk"
        XCTAssertEqual(loaded.resolvedWallpaperURL(wallpapers: items), bundledURL)

        // When neither path nor name resolves, return nil.
        loaded.wallpaperName = "NonExistentWallpaper"
        XCTAssertNil(loaded.resolvedWallpaperURL(wallpapers: items))

        // When a solid/gradient background is stored, resolvedWallpaperURL returns nil.
        loaded.wallpaperPath = bundledURL.path
        loaded.wallpaperName = "DesertDusk"
        loaded.background = .solid("#112233")
        XCTAssertNil(loaded.resolvedWallpaperURL(wallpapers: items))
    }

    func testRememberSolidAndGradientBackgroundAndClearOnWallpaper() throws {
        let wpURL = try makeUsablePNG(named: "Forest")
        RecordingDefaults.rememberWallpaper(wpURL, author: .user, defaults: suite)
        XCTAssertEqual(RecordingDefaults.load(suite).wallpaperName, "Forest")

        var p = project(camera: false)
        let solid = Background.solid("#102030")
        _ = try p.apply(.styleSet(StyleSetOp(background: solid)))

        // Non-user edits do not overwrite.
        RecordingDefaults.remember(after: [.styleSet(StyleSetOp(background: solid))], author: .cli, project: p, defaults: suite)
        XCTAssertNil(RecordingDefaults.load(suite).background)
        XCTAssertEqual(RecordingDefaults.load(suite).wallpaperName, "Forest")

        // User solid background stores background and clears wallpaperPath/wallpaperName.
        RecordingDefaults.remember(after: [.styleSet(StyleSetOp(background: solid))], author: .user, project: p, defaults: suite)
        var stored = RecordingDefaults.load(suite)
        XCTAssertEqual(stored.background, solid)
        XCTAssertNil(stored.wallpaperPath)
        XCTAssertNil(stored.wallpaperName)

        var fresh = project(camera: false)
        let ops = stored.ops(for: fresh)
        XCTAssertTrue(ops.contains(.styleSet(StyleSetOp(background: solid))))
        for op in ops { _ = try fresh.apply(op) }
        XCTAssertEqual(fresh.style.background, solid)

        // User gradient background updates stored background.
        let grad = Background.gradient(["#111111", "#222222"])
        _ = try p.apply(.styleSet(StyleSetOp(background: grad)))
        RecordingDefaults.remember(after: [.styleSet(StyleSetOp(background: grad))], author: .user, project: p, defaults: suite)
        stored = RecordingDefaults.load(suite)
        XCTAssertEqual(stored.background, grad)
        XCTAssertTrue(stored.ops(for: project(camera: false)).contains(.styleSet(StyleSetOp(background: grad))))

        // Image style.set op does not overwrite remembered wallpaper or trigger background clearing.
        _ = try p.apply(.styleSet(StyleSetOp(background: .image("backgrounds/custom.jpg"))))
        RecordingDefaults.remember(after: [.styleSet(StyleSetOp(background: .image("backgrounds/custom.jpg")))], author: .user, project: p, defaults: suite)
        XCTAssertEqual(RecordingDefaults.load(suite).background, grad)

        // Choosing a wallpaper again clears background.
        RecordingDefaults.rememberWallpaper(wpURL, author: .user, defaults: suite)
        stored = RecordingDefaults.load(suite)
        XCTAssertNil(stored.background)
        XCTAssertEqual(stored.wallpaperPath, wpURL.standardizedFileURL.path)
        XCTAssertEqual(stored.wallpaperName, "Forest")
        XCTAssertFalse(stored.ops(for: project(camera: false)).contains {
            if case .styleSet = $0 { return true }
            return false
        })
    }
}
