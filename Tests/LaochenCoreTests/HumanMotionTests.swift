import XCTest
@testable import LaochenCore

final class HumanMotionTests: XCTestCase {
    func testDefaultMoveDurationFittsLawBounds() {
        XCTAssertEqual(HumanMotion.defaultMoveDuration(distance: 0), 0.05, accuracy: 1e-6)
        XCTAssertEqual(HumanMotion.defaultMoveDuration(distance: 1.5), 0.05, accuracy: 1e-6)

        let short = HumanMotion.defaultMoveDuration(distance: 20)
        let medium = HumanMotion.defaultMoveDuration(distance: 400)
        let long = HumanMotion.defaultMoveDuration(distance: 4000)

        XCTAssertGreaterThanOrEqual(short, 0.18)
        XCTAssertLessThanOrEqual(long, 0.90)
        XCTAssertLessThan(short, medium)
        XCTAssertLessThanOrEqual(medium, long)
    }

    func testCursorPathStartsNearFromEndsExactlyOnToAndCurvesSmoothly() {
        let from = (100.0, 200.0)
        let to = (700.0, 500.0)
        let path = HumanMotion.cursorPath(from: from, to: to, fps: 90, arc: 0.12)

        XCTAssertGreaterThan(path.count, 10)
        let first = path.first!
        let last = path.last!

        // Starts very close to `from` (ease-in) and lands exactly on `to`.
        XCTAssertLessThan(hypot(first.x - from.0, first.y - from.1), 5.0)
        XCTAssertEqual(last.x, to.0, accuracy: 1e-9)
        XCTAssertEqual(last.y, to.1, accuracy: 1e-9)

        // Duration matches Fitts-law default.
        let totalDt = path.reduce(0.0) { $0 + $1.dt }
        let expectedDur = HumanMotion.defaultMoveDuration(distance: hypot(to.0 - from.0, to.1 - from.1))
        XCTAssertEqual(totalDt, expectedDur, accuracy: 1e-6)

        // Non-linear ease-in-out: middle step covers more distance than first or last step.
        let stepDistances = zip([(from.0, from.1)] + path.dropLast().map { ($0.x, $0.y) }, path).map { a, b in
            hypot(b.x - a.0, b.y - a.1)
        }
        let midStep = stepDistances[stepDistances.count / 2]
        XCTAssertGreaterThan(midStep, stepDistances.first! * 3.0)
        XCTAssertGreaterThan(midStep, stepDistances.last! * 3.0)

        // Perpendicular arc offset is non-zero and gentle (midpoint deviation <= 32.5 px for 65 px control cap).
        let dx = to.0 - from.0
        let dy = to.1 - from.1
        let len = hypot(dx, dy)
        let perpDistances = path.map { p -> Double in
            abs((p.x - from.0) * (-dy / len) + (p.y - from.1) * (dx / len))
        }
        let maxDeviation = perpDistances.max() ?? 0
        XCTAssertGreaterThan(maxDeviation, 5.0)
        XCTAssertLessThanOrEqual(maxDeviation, 33.0)
    }

    func testCursorPathZeroDistanceLandsImmediately() {
        let path = HumanMotion.cursorPath(from: (50, 80), to: (50, 80))
        XCTAssertEqual(path.count, 1)
        XCTAssertEqual(path[0].x, 50, accuracy: 1e-9)
        XCTAssertEqual(path[0].y, 80, accuracy: 1e-9)
        XCTAssertEqual(path[0].dt, 0.05, accuracy: 1e-9)
    }

    func testScrollStepsSumAccuratelyAndEase() {
        let steps = HumanMotion.scrollSteps(dx: 42.5, dy: -360.0, duration: 0.45, fps: 60)
        XCTAssertEqual(steps.count, 27)
        let sumX = steps.reduce(0.0) { $0 + $1.x }
        let sumY = steps.reduce(0.0) { $0 + $1.y }
        let sumDt = steps.reduce(0.0) { $0 + $1.dt }

        XCTAssertEqual(sumX, 42.5, accuracy: 1e-9)
        XCTAssertEqual(sumY, -360.0, accuracy: 1e-9)
        XCTAssertEqual(sumDt, 0.45, accuracy: 1e-9)

        let mid = abs(steps[steps.count / 2].y)
        XCTAssertGreaterThan(mid, abs(steps.first!.y) * 3.0)
        XCTAssertGreaterThan(mid, abs(steps.last!.y) * 3.0)

        XCTAssertTrue(HumanMotion.scrollSteps(dx: 0, dy: 0).isEmpty)
    }

    func testTypingDelaysPositiveDeterministicAndLongerOnPunctuation() {
        let text = "hello, world.\n"
        let d1 = HumanMotion.typingDelays(for: text, wpm: 68)
        let d2 = HumanMotion.typingDelays(for: text, wpm: 68)
        XCTAssertEqual(d1, d2)
        XCTAssertEqual(d1.count, text.count)
        XCTAssertTrue(d1.allSatisfy { $0 > 0 })

        // Indices: 0:'h', 5:',', 6:' ', 12:'.', 13:'\n'
        let lowercaseAvg = (d1[0] + d1[1] + d1[2] + d1[3] + d1[4]) / 5.0
        XCTAssertGreaterThan(d1[5], lowercaseAvg * 1.4)
        XCTAssertGreaterThan(d1[6], lowercaseAvg * 1.15)
        XCTAssertGreaterThan(d1[12], lowercaseAvg * 1.6)
        XCTAssertGreaterThan(d1[13], lowercaseAvg * 1.6)

        // Higher WPM produces shorter total typing time.
        let slow = HumanMotion.typingDelays(for: "abcdef", wpm: 30).reduce(0, +)
        let fast = HumanMotion.typingDelays(for: "abcdef", wpm: 120).reduce(0, +)
        XCTAssertGreaterThan(slow, fast * 3.0)
    }

    func testActionStepCodableRoundTrip() throws {
        let steps = [
            ActionStep(action: "move", x: 120, y: 340, duration: 0.4, arc: 0.1),
            ActionStep(action: "click", x: 500, y: 300, hoverPause: 0.15, afterPause: 0.2),
            ActionStep(action: "drag", x: 100, y: 100, toX: 250, toY: 220, duration: 0.5),
            ActionStep(action: "scroll", dx: 0, dy: -240, duration: 0.45),
            ActionStep(action: "type", text: "Hello!", wpm: 75),
            ActionStep(action: "key", key: "return", modifiers: ["cmd", "shift"]),
            ActionStep(action: "wait", seconds: 0.5),
        ]
        for step in steps { try step.validate() }

        let data = try JSONEncoder().encode(steps)
        let decoded = try JSONDecoder().decode([ActionStep].self, from: data)
        XCTAssertEqual(decoded, steps)
    }

    func testActionStepValidationRejectsInvalidCases() {
        XCTAssertThrowsError(try ActionStep(action: "teleport", x: 10, y: 10).validate()) { err in
            XCTAssertEqual((err as? LaochenError)?.code, .invalidValue)
        }
        XCTAssertThrowsError(try ActionStep(action: "move", x: 10).validate()) { err in
            XCTAssertEqual((err as? LaochenError)?.code, .missingArgument)
        }
        XCTAssertThrowsError(try ActionStep(action: "click", x: 10).validate()) { err in
            XCTAssertEqual((err as? LaochenError)?.code, .missingArgument)
        }
        XCTAssertThrowsError(try ActionStep(action: "drag", x: 10, y: 20).validate()) { err in
            XCTAssertEqual((err as? LaochenError)?.code, .missingArgument)
        }
        XCTAssertThrowsError(try ActionStep(action: "scroll").validate()) { err in
            XCTAssertEqual((err as? LaochenError)?.code, .missingArgument)
        }
        XCTAssertThrowsError(try ActionStep(action: "type", text: "").validate()) { err in
            XCTAssertEqual((err as? LaochenError)?.code, .missingArgument)
        }
        XCTAssertThrowsError(try ActionStep(action: "type", text: "hi", wpm: 500).validate()) { err in
            XCTAssertEqual((err as? LaochenError)?.code, .invalidValue)
        }
        XCTAssertThrowsError(try ActionStep(action: "key", key: "nonexistentKey").validate()) { err in
            XCTAssertEqual((err as? LaochenError)?.code, .invalidValue)
        }
        XCTAssertThrowsError(try ActionStep(action: "key", key: "a", modifiers: ["hyper"]).validate()) { err in
            XCTAssertEqual((err as? LaochenError)?.code, .invalidValue)
        }
        XCTAssertThrowsError(try ActionStep(action: "wait", seconds: 90).validate()) { err in
            XCTAssertEqual((err as? LaochenError)?.code, .invalidValue)
        }
        XCTAssertThrowsError(try ActionStep(action: "move", x: 10, y: 20, duration: 45).validate()) { err in
            XCTAssertEqual((err as? LaochenError)?.code, .invalidValue)
        }
        XCTAssertThrowsError(try ActionStep(action: "move", x: 10, y: 20, arc: 2.0).validate()) { err in
            XCTAssertEqual((err as? LaochenError)?.code, .invalidValue)
        }
    }

    func testEstimateDurationMatchesPerStepTimingsAndChainedPointerPosition() {
        let start = (100.0, 100.0)
        let steps: [ActionStep] = [
            ActionStep(action: "move", x: 400, y: 500),
            ActionStep(action: "click", x: 600, y: 500),
            ActionStep(action: "doubleClick"),
            ActionStep(action: "rightClick", hoverPause: 0.1, afterPause: 0.2),
            ActionStep(action: "drag", x: 600, y: 500, toX: 800, toY: 500, duration: 0.5),
            ActionStep(action: "scroll", dy: -300, duration: 0.4),
            ActionStep(action: "type", text: "Hello!", wpm: 60),
            ActionStep(action: "key", key: "return"),
            ActionStep(action: "wait", seconds: 1.25),
        ]

        let estimate = HumanMotion.estimate(steps: steps, from: start)

        let move1 = HumanMotion.defaultMoveDuration(distance: hypot(300.0, 400.0))
        let move2 = HumanMotion.defaultMoveDuration(distance: 200.0)
        let click1 = move2 + HumanMotion.defaultHoverPause + HumanMotion.defaultClickHold + HumanMotion.defaultAfterPause
        let dblClick = HumanMotion.defaultClickHold + HumanMotion.defaultDoubleClickGap + HumanMotion.defaultClickHold + HumanMotion.defaultAfterPause
        let rightClick = 0.1 + HumanMotion.defaultClickHold + 0.2
        let drag = 0.5 + HumanMotion.defaultHoverPause
            + HumanMotion.defaultDragDownHold + 0.5 + HumanMotion.defaultDragUpHold + HumanMotion.defaultAfterPause
        let scroll = 0.4
        let typeDelays = HumanMotion.typingDelays(for: "Hello!", wpm: 60)
        let typeDur = Double(typeDelays.count) * HumanMotion.defaultTypeKeyHold + typeDelays.reduce(0.0, +)
        let keyDur = HumanMotion.defaultKeyHold + HumanMotion.defaultAfterPause
        let waitDur = 1.25

        let expected = move1 + click1 + dblClick + rightClick + drag + scroll + typeDur + keyDur + waitDur
        XCTAssertEqual(estimate.stepCount, 9)
        XCTAssertEqual(estimate.estimatedDuration, expected, accuracy: 1e-6)
        XCTAssertEqual(HumanMotion.estimateDuration(steps: steps, from: start), expected, accuracy: 1e-6)
        XCTAssertEqual(estimate.actionCounts["click"], 1)
        XCTAssertEqual(estimate.actionCounts["doubleClick"], 1)
        XCTAssertEqual(estimate.actionCounts["rightClick"], 1)
        XCTAssertEqual(estimate.summaryText, "9 步：点击 · 输入 · 按键 · 滚动 · 拖拽 · 移动 · 等待")
    }

    func testEstimateDurationFormattingAndEmptyScript() {
        XCTAssertEqual(ActionEstimate.formatDuration(0), "~0 秒")
        XCTAssertEqual(ActionEstimate.formatDuration(0.42), "~0.4 秒")
        XCTAssertEqual(ActionEstimate.formatDuration(16.2), "~16 秒")
        XCTAssertEqual(ActionEstimate.formatDuration(60), "~1 分")
        XCTAssertEqual(ActionEstimate.formatDuration(72.4), "~1 分 12 秒")

        let empty = HumanMotion.estimate(steps: [])
        XCTAssertEqual(empty.stepCount, 0)
        XCTAssertEqual(empty.estimatedDuration, 0, accuracy: 1e-9)
        XCTAssertEqual(empty.summaryText, "0 步")
        XCTAssertEqual(empty.formattedDuration, "~0 秒")

        let single = HumanMotion.estimate(steps: [ActionStep(action: "click")])
        XCTAssertEqual(single.summaryText, "1 步：点击")
    }
}
