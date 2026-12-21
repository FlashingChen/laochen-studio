import Foundation
import XCTest
@testable import LaochenCore

final class ReplaceableTracksTests: XCTestCase {
    func testLegacyProjectJSONDecodesWithEmptyOverrides() throws {
        let json = """
        {
          "schemaVersion": 1,
          "name": "Legacy",
          "sources": { "screen": { "file": "screen.mov", "duration": 10.0 } },
          "timeline": { "clips": [ { "id": "c1", "sourceStart": 0.0, "sourceEnd": 10.0, "speed": 1.0 } ] },
          "zoomSegments": [],
          "tiltSegments": [],
          "cursor": { "visible": true, "smoothing": 0.6, "size": 1.2, "clickEffect": "ripple" },
          "style": {
            "background": { "type": "solid", "colors": ["#000000"] },
            "padding": 0.08,
            "cornerRadius": 16,
            "shadow": { "radius": 40, "opacity": 0.4, "offsetY": 20 }
          },
          "audio": { "mic": { "gain": 0, "muted": false }, "system": { "gain": 0, "muted": false } },
          "export": { "codec": "hevc", "aspect": "16:9", "resolution": [1920, 1080], "fps": 60 },
          "idCounters": { "clip": 1, "zoom": 0, "tilt": 0 }
        }
        """
        let project = try ProjectCoding.decoder().decode(Project.self, from: Data(json.utf8))
        try project.validate()
        XCTAssertTrue(project.mediaAssets.isEmpty)
        XCTAssertTrue(project.trackOverrides.isEmpty)
        XCTAssertEqual(project.idCounters.asset, 0)
        XCTAssertEqual(project.idCounters.trackOverride, 0)
        XCTAssertFalse(project.hasCamera)
    }

    func testFitModesTimeMapping() {
        // speed: 10s media fitted into 5s slot -> 2x
        let speedOv = TrackOverride(id: "ov1", track: .screen, assetId: "a1", start: 4, end: 9, sourceStart: 0, sourceEnd: 10, fit: .speed)
        XCTAssertEqual(speedOv.effectiveSpeed, 2.0, accuracy: 1e-6)
        XCTAssertEqual(speedOv.assetTime(atSourceTime: 4), .sample(time: 0, rate: 2.0, holding: false))
        XCTAssertEqual(speedOv.assetTime(atSourceTime: 6.5), .sample(time: 5.0, rate: 2.0, holding: false))
        XCTAssertEqual(speedOv.assetTime(atSourceTime: 9), .sample(time: 10.0, rate: 2.0, holding: false))
        XCTAssertEqual(speedOv.projectSourceTime(forAssetTime: 5.0) ?? -1, 6.5, accuracy: 1e-6)

        // trim: 3s media in 5s slot -> plays 0..3 then ended
        let trimOv = TrackOverride(id: "ov2", track: .screen, assetId: "a1", start: 2, end: 7, sourceStart: 0, sourceEnd: 3, fit: .trim)
        XCTAssertEqual(trimOv.assetTime(atSourceTime: 3.5), .sample(time: 1.5, rate: 1.0, holding: false))
        XCTAssertEqual(trimOv.assetTime(atSourceTime: 5.5), .ended)

        // hold: 3s media in 5s slot -> plays 0..3 then freezes at 3.0
        let holdOv = TrackOverride(id: "ov3", track: .screen, assetId: "a1", start: 2, end: 7, sourceStart: 0, sourceEnd: 3, fit: .hold)
        XCTAssertEqual(holdOv.assetTime(atSourceTime: 3.5), .sample(time: 1.5, rate: 1.0, holding: false))
        XCTAssertEqual(holdOv.assetTime(atSourceTime: 6.0), .sample(time: 3.0, rate: 0.0, holding: true))
    }

    func testCarveSplittingOverlappingOverrides() throws {
        var p = Project.make(name: "Carve", size: [1920, 1080], fps: 60, duration: 20)
        p.mediaAssets = [
            MediaAsset(id: "a1", file: "media/a1.mov", kind: .video, displayName: "Take1", duration: 20),
            MediaAsset(id: "a2", file: "media/a2.mov", kind: .video, displayName: "Take2", duration: 5),
        ]
        _ = try p.apply(.trackReplace(TrackReplaceOp(track: .screen, assetId: "a1", fit: .trim)))
        XCTAssertEqual(p.trackOverrides.screen.count, 1)

        // Replace middle [6, 12] -> splits a1 into [0, 6] and [12, 20] around a2 [6, 12].
        _ = try p.apply(.trackReplace(TrackReplaceOp(track: .screen, assetId: "a2", start: 6, end: 12, source: true, fit: .speed)))
        XCTAssertEqual(p.trackOverrides.screen.count, 3)
        XCTAssertEqual(p.trackOverrides.screen[0].start, 0, accuracy: 1e-6)
        XCTAssertEqual(p.trackOverrides.screen[0].end, 6, accuracy: 1e-6)
        XCTAssertEqual(p.trackOverrides.screen[1].assetId, "a2")
        XCTAssertEqual(p.trackOverrides.screen[1].start, 6, accuracy: 1e-6)
        XCTAssertEqual(p.trackOverrides.screen[1].end, 12, accuracy: 1e-6)
        XCTAssertEqual(p.trackOverrides.screen[2].start, 12, accuracy: 1e-6)
        XCTAssertEqual(p.trackOverrides.screen[2].end, 20, accuracy: 1e-6)
        XCTAssertEqual(p.trackOverrides.screen[2].sourceStart, 12, accuracy: 1e-6)
        try p.validate()
    }

    func testEffectiveCursorTrackSplicesAndPreventsBleeding() throws {
        var p = Project.make(name: "CursorSplice", size: [1920, 1080], fps: 60, duration: 20)
        p.mediaAssets = [
            MediaAsset(id: "a1", file: "media/a1.mov", kind: .video, displayName: "ActTake", duration: 4, cursorFile: "media/a1-cursor.jsonl"),
            MediaAsset(id: "a2", file: "media/a2.mp4", kind: .video, displayName: "ExternalMP4", duration: 4, cursorFile: nil),
        ]
        // [4, 12] replaced by a1 (4s -> 8s => 0.5x speed). Asset click at t=1.0 maps to project source t=6.0!
        _ = try p.apply(.trackReplace(TrackReplaceOp(track: .screen, assetId: "a1", start: 4, end: 12, source: true, fit: .speed)))
        // [12, 16] replaced by a2 (external MP4 with NO cursor).
        _ = try p.apply(.trackReplace(TrackReplaceOp(track: .screen, assetId: "a2", start: 12, end: 16, source: true, fit: .speed)))

        let baseCursor = CursorTrack(events: [
            .click(t: 2.0, nx: 0.1, ny: 0.1),   // kept (outside override)
            .click(t: 7.0, nx: 0.9, ny: 0.9),   // must be suppressed (inside a1)
            .click(t: 14.0, nx: 0.8, ny: 0.8),  // must be suppressed (inside a2)
            .click(t: 18.0, nx: 0.2, ny: 0.2),  // kept (after overrides)
        ])
        let assetCursor = CursorTrack(events: [
            .click(t: 1.0, nx: 0.5, ny: 0.4),   // mapped to project source t=6.0
        ])

        let spliced = p.effectiveCursorTrack(baseCursor: baseCursor) { asset in
            asset.id == "a1" ? assetCursor : nil
        }
        XCTAssertEqual(spliced.events.count, 3)
        XCTAssertEqual(spliced.events[0].t, 2.0, accuracy: 1e-6)
        XCTAssertEqual(spliced.events[0].nx ?? -1, 0.1, accuracy: 1e-6)
        XCTAssertEqual(spliced.events[1].t, 6.0, accuracy: 1e-6)
        XCTAssertEqual(spliced.events[1].nx ?? -1, 0.5, accuracy: 1e-6)
        XCTAssertEqual(spliced.events[2].t, 18.0, accuracy: 1e-6)

        // autoZoomPlan should generate a zoom centered around the NEW click (0.5, 0.4), never (0.9, 0.9) or (0.8, 0.8).
        let plan = try p.autoZoomPlan(track: spliced, sourceRange: 4...12)
        XCTAssertEqual(plan.added.count, 1)
        XCTAssertEqual(plan.added[0].center[0], 0.5, accuracy: 0.05)
        XCTAssertEqual(plan.added[0].center[1], 0.4, accuracy: 0.05)
    }

    func testCameraOverrideEnablesCameraAndClearCleansSegments() throws {
        var p = Project.make(name: "NoCam", size: [1920, 1080], fps: 60, duration: 10)
        XCTAssertFalse(p.hasCamera)
        XCTAssertThrowsCode(try p.apply(.cameraAdd(CameraAddOp(start: 1, end: 3, mode: .full, source: true))), .notSupported)

        p.mediaAssets = [MediaAsset(id: "a1", file: "media/a1.mov", kind: .video, displayName: "Cam", duration: 10, size: [1280, 720])]
        _ = try p.apply(.trackReplace(TrackReplaceOp(track: .camera, assetId: "a1", fit: .speed)))
        XCTAssertTrue(p.hasCamera)

        _ = try p.apply(.cameraAdd(CameraAddOp(start: 1, end: 3, mode: .full, source: true)))
        XCTAssertEqual(p.camera.segments.count, 1)
        try p.validate()

        _ = try p.apply(.trackClear(TrackClearOp(track: .camera)))
        XCTAssertFalse(p.hasCamera)
        XCTAssertTrue(p.camera.segments.isEmpty)
        try p.validate()
    }
}
