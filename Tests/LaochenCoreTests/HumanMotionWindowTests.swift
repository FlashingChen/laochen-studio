import XCTest
@testable import LaochenCore

final class HumanMotionWindowTests: XCTestCase {
    func testWindowFrameConversion() throws {
        let frame = try XCTUnwrap(ActionWindowFrame(array: [120, 80, 1000, 600]))
        let pt = frame.toScreenPoint(nx: 0.25, ny: 0.5)
        XCTAssertEqual(pt.0, 370, accuracy: 0.001)
        XCTAssertEqual(pt.1, 380, accuracy: 0.001)

        let steps = [
            ActionStep(action: "move", x: 0.1, y: 0.2),
            ActionStep(action: "drag", x: 0.2, y: 0.3, toX: 0.8, toY: 0.9),
            ActionStep(action: "wait", seconds: 0.5),
        ]
        let resolved = try ActionWindowGeometry.resolve(steps: steps, coordinateSpace: .window, windowFrame: frame)
        XCTAssertEqual(resolved[0].x ?? -1, 220, accuracy: 0.001)
        XCTAssertEqual(resolved[0].y ?? -1, 200, accuracy: 0.001)
        XCTAssertEqual(resolved[1].x ?? -1, 320, accuracy: 0.001)
        XCTAssertEqual(resolved[1].y ?? -1, 260, accuracy: 0.001)
        XCTAssertEqual(resolved[1].toX ?? -1, 920, accuracy: 0.001)
        XCTAssertEqual(resolved[1].toY ?? -1, 620, accuracy: 0.001)
        XCTAssertEqual(resolved[2], steps[2])
    }

    func testScreenCoordinateSpaceIsUnchanged() throws {
        let steps = [ActionStep(action: "click", x: 420, y: 260)]
        let resolved = try ActionWindowGeometry.resolve(steps: steps, coordinateSpace: .screen, windowFrame: nil)
        XCTAssertEqual(resolved, steps)
    }

    func testWindowCoordinateValidation() {
        let steps = [ActionStep(action: "click", x: 0.5, y: 0.5)]
        XCTAssertThrowsError(try ActionWindowGeometry.validate(steps: steps, coordinateSpace: .window, targetWindow: nil))
        XCTAssertThrowsError(try ActionWindowGeometry.validate(steps: steps, coordinateSpace: .window, targetWindow: "   "))
        XCTAssertNoThrow(try ActionWindowGeometry.validate(steps: steps, coordinateSpace: .window, targetWindow: "Safari"))

        let outOfBounds = [ActionStep(action: "move", x: 1.2, y: 0.5)]
        XCTAssertThrowsError(try ActionWindowGeometry.validate(steps: outOfBounds, coordinateSpace: .window, targetWindow: "Safari"))
    }

    func testDriftDetection() {
        let initial = ActionWindowFrame(x: 100, y: 100, width: 800, height: 600)
        let smallMove = ActionWindowFrame(x: 112, y: 108, width: 800, height: 600)
        XCTAssertFalse(initial.hasDrifted(from: smallMove))
        XCTAssertNoThrow(try ActionWindowGeometry.checkDrift(initial: initial, current: smallMove, windowLabel: "Demo"))

        let bigMove = ActionWindowFrame(x: 140, y: 100, width: 800, height: 600)
        XCTAssertTrue(initial.hasDrifted(from: bigMove))
        XCTAssertThrowsError(try ActionWindowGeometry.checkDrift(initial: initial, current: bigMove, windowLabel: "Demo"))

        let bigResize = ActionWindowFrame(x: 100, y: 100, width: 860, height: 600)
        XCTAssertTrue(initial.hasDrifted(from: bigResize))
        XCTAssertThrowsError(try ActionWindowGeometry.checkDrift(initial: initial, current: bigResize, windowLabel: "Demo"))
    }
}
