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
        XCTAssertNil(EffectCut.ops(project: project, selection: .mask("m1"), timelineTime: 5, operation: .split))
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
