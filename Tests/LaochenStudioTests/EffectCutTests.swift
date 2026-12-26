import LaochenCore
@testable import LaochenStudioKit
import XCTest

final class EffectCutTests: XCTestCase {
    func testMaskTrimsPreserveInterpolatedGeometry() throws {
        var project = Project.make(name: "Cut", size: [1920, 1080], fps: 60, duration: 20)
        project.masks = [MaskSegment(id: "m1", start: 2, end: 8, rect: [0, 0, 0.2, 0.2], keyframes: [
            MaskKeyframe(time: 2, rect: [0, 0, 0.2, 0.2]), MaskKeyframe(time: 8, rect: [0.6, 0, 0.2, 0.2])
        ])]
        for operation in [EffectCut.Operation.trimLeft, .trimRight] {
            var result = project
            let ops = try XCTUnwrap(EffectCut.ops(project: project, selection: .mask("m1"), timelineTime: 5, operation: operation))
            for op in ops { _ = try result.apply(op) }
            XCTAssertEqual(result.masks.count, 1)
            for mask in result.masks {
                XCTAssertEqual(mask.rect(atSourceTime: 5)[0], 0.3, accuracy: 1e-9)
                XCTAssertTrue((mask.keyframes ?? []).allSatisfy { $0.time >= mask.start && $0.time <= mask.end })
            }
        }
        var split = project
        for op in try XCTUnwrap(EffectCut.ops(project: project, selection: .mask("m1"), timelineTime: 5, operation: .split)) { _ = try split.apply(op) }
        XCTAssertEqual(split.masks.count, 2)
        let left = try XCTUnwrap(split.masks.first { $0.start == 2 })
        let right = try XCTUnwrap(split.masks.first { $0.start == 5 })
        XCTAssertFalse(left.fadeOut)
        XCTAssertFalse(right.fadeIn)
        for time in [4.99, 5.0, 5.01] {
            XCTAssertEqual(split.masks.map { $0.opacity(atSourceTime: time) }.max()!, 1, accuracy: 1e-9)
        }
        XCTAssertEqual(left.rect(atSourceTime: 5)[0], 0.3, accuracy: 1e-9)
        XCTAssertEqual(right.rect(atSourceTime: 5)[0], 0.3, accuracy: 1e-9)
    }

    func testZoomAndTiltSplitRetainAttributes() throws {
        var project = Project.make(name: "Cut", size: [1920, 1080], fps: 60, duration: 20)
        project.zoomSegments = [ZoomSegment(id: "z1", start: 2, end: 8, center: [0.3, 0.4], scale: 2, origin: .auto)]
        project.tiltSegments = [TiltSegment(id: "t1", start: 2, end: 8, rotateX: 20, offsetY: 0.1)]
        for selection in [EffectCut.Selection.zoom("z1"), .tilt("t1")] {
            var result = project
            for op in try XCTUnwrap(EffectCut.ops(project: project, selection: selection, timelineTime: 5, operation: .split)) { _ = try result.apply(op) }
            switch selection {
            case .zoom:
                XCTAssertEqual(result.zoomSegments.count, 2)
                XCTAssertTrue(result.zoomSegments.allSatisfy { $0.center == [0.3, 0.4] && $0.origin == .auto })
            case .tilt:
                XCTAssertEqual(result.tiltSegments.count, 2)
                XCTAssertTrue(result.tiltSegments.allSatisfy { $0.rotateX == 20 && $0.offsetY == 0.1 })
            default: XCTFail("Unexpected selection")
            }
        }
    }
}

@MainActor
final class EffectClipboardTests: XCTestCase {
    func testCopyPasteDuplicateAndUndoAllEffectTypes() throws {
        var project = Project.make(name: "Effects", size: [1920, 1080], fps: 60, duration: 20)
        project.sources.camera = CameraSource(file: "camera.mov", size: [640, 480], fps: 30)
        project.zoomSegments = [ZoomSegment(id: "z1", start: 2, end: 4, center: [0.4, 0.5], scale: 2)]
        project.tiltSegments = [TiltSegment(id: "t1", start: 2, end: 4, rotateX: 12)]
        project.camera.segments = [CameraSegment(id: "cam1", start: 2, end: 4, mode: .hidden)]
        project.masks = [MaskSegment(id: "m1", start: 2, end: 4, rect: [0.1, 0.1, 0.2, 0.2], style: .mosaic, keyframes: [MaskKeyframe(time: 2, rect: [0.1, 0.1, 0.2, 0.2]), MaskKeyframe(time: 4, rect: [0.3, 0.1, 0.2, 0.2])])]
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("Effects.laochen")
        _ = try ProjectPackage.create(at: url, project: project)
        let host = AppModel()
        _ = try host.open(path: url.path)
        let session = try host.session(for: nil)
        for selection in [EffectCut.Selection.zoom("z1"), .tilt("t1"), .camera("cam1"), .mask("m1")] {
            let original = session.project
            let copy = try XCTUnwrap(EffectClipboard(project: original, selection: selection))
            let ops = try XCTUnwrap(copy.paste(project: original, sourceStart: 8))
            _ = try session.apply(label: "Paste", ops: ops, dryRun: false, author: .user)
            if case .mask = selection {
                let pasted = try XCTUnwrap(session.project.masks.first { $0.start == 8 })
                XCTAssertEqual(pasted.style, .mosaic)
                XCTAssertEqual(pasted.keyframes?.map(\.time), [8, 10])
            }
            _ = try session.undo(steps: 1)
            XCTAssertEqual(session.project, original)
            let duplicate = try XCTUnwrap(copy.duplicate(project: original))
            _ = try session.apply(label: "Duplicate", ops: duplicate, dryRun: false, author: .user)
            _ = try session.undo(steps: 1)
            XCTAssertEqual(session.project, original)
            if case .mask = selection {} else { XCTAssertNil(copy.paste(project: original, sourceStart: 3)) }
        }
    }
}
