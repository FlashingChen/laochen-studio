import AppKit
import LaochenCore
import SwiftUI
import XCTest
@testable import LaochenStudioKit

@MainActor
final class RecordHUDSnapshotTests: XCTestCase {
    func testDumpHUDPNGsWhenRequested() throws {
        guard ProcessInfo.processInfo.environment["LAOCHEN_DUMP_HUD_PNG"] == "1" else { throw XCTSkip("Set LAOCHEN_DUMP_HUD_PNG=1 to render HUD review images.") }
        Motion.snapshotMode = true
        defer { Motion.snapshotMode = false }
        let host = AppModel(recentsURL: FileManager.default.temporaryDirectory.appendingPathComponent("hud-recents-\(UUID().uuidString).json"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tabs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let project = Project.makeCameraOnly(name: "Snapshot", size: [1280, 720], fps: 30, duration: 2)
        let pkg = try ProjectPackage.create(at: dir.appendingPathComponent("T.laochen"), project: project)
        let session = ProjectSession(package: pkg, project: project)
        let editor = EditorModel(session: session, host: host)
        editor.tab = .style
        try render(SidebarTabs(model: editor), width: 300, to: "/tmp/laochen-inspector-tabs-style.png")
        editor.tab = .audio
        try render(SidebarTabs(model: editor), width: 300, to: "/tmp/laochen-inspector-tabs-audio.png")
        let screen = RecordModel(host: host)
        screen.setSnapshotCamera(false, cameras: [])
        screen.source = .display
        screen.systemAudio = true
        XCTAssertEqual(screen.source, .display)
        screen.setSnapshotPhase(.idle)
        try render(RecordHUD(model: screen), width: RecordHUD.idleWidth, to: "/tmp/laochen-hud-idle-screen.png")

        let camera = RecordModel(host: host)
        camera.setSnapshotCamera(true, cameras: [])
        camera.source = .cameraOnly
        camera.setSnapshotCamera(true, cameras: [])
        XCTAssertEqual(camera.source, .cameraOnly)
        XCTAssertTrue(camera.camera)
        camera.setSnapshotPhase(.idle)
        try render(RecordHUD(model: camera), width: RecordHUD.idleWidth, to: "/tmp/laochen-hud-idle-camera-only.png")

        let recording = RecordModel(host: host)
        recording.setSnapshotPhase(.recording, elapsed: 12.4)
        try render(RecordHUD(model: recording), width: RecordHUD.recordingWidth, to: "/tmp/laochen-hud-recording.png")
    }

    private func render<V: View>(_ view: V, width: CGFloat, to path: String) throws {
        let hosting = NSHostingView(rootView: view.preferredColorScheme(.light))
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: 100)
        hosting.layoutSubtreeIfNeeded()
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { XCTFail("No bitmap representation"); return }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { XCTFail("PNG encoding failed"); return }
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
