import XCTest
import LaochenCapture
import LaochenCore
import LaochenIPC
@testable import LaochenStudioKit

@MainActor
private final class MockActionApprover: ActionApproving {
    var nextResult: ActionApprovalResult = .approved
    private(set) var requestCount = 0
    private(set) var lastEstimate: ActionEstimate?
    private(set) var lastTimeout: TimeInterval?
    private(set) var beginCount = 0
    private(set) var endCount = 0
    var onBeginExecution: ((ActionCancellationToken) -> Void)?

    func requestApproval(estimate: ActionEstimate, timeout: TimeInterval) async -> ActionApprovalResult {
        requestCount += 1
        lastEstimate = estimate
        lastTimeout = timeout
        return nextResult
    }

    func beginExecution(estimate: ActionEstimate, cancellation: ActionCancellationToken) {
        beginCount += 1
        onBeginExecution?(cancellation)
    }

    func endExecution() {
        endCount += 1
    }
}

private final class ExecutorSpy: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return _count
    }
    var didRun: Bool { count > 0 }
    func record(_ steps: Int) {
        lock.lock(); defer { lock.unlock() }
        _count = steps
    }
}

@MainActor
final class ActIPCTests: XCTestCase {
    func testActRunRejectsEmptyStepsBeforePrompt() async {
        let approver = MockActionApprover()
        let router = Router(model: AppModel(), quit: {}, actionApprover: approver) { _, _ in
            XCTFail("Executor must not run for empty steps")
            return ActionRunReport(steps: 0, duration: 0, endX: 0, endY: 0)
        }
        let res = await router.handle(IPCRequest(method: "act.run", params: ["steps": []]))
        XCTAssertFalse(res.ok)
        XCTAssertEqual(res.error?.code, ErrorCode.invalidValue.rawValue)
        XCTAssertEqual(approver.requestCount, 0)
    }

    func testActRunRejectsMissingStepsKey() async {
        let approver = MockActionApprover()
        let router = Router(model: AppModel(), quit: {}, actionApprover: approver) { _, _ in
            XCTFail("Executor must not run when steps key is missing")
            return ActionRunReport(steps: 0, duration: 0, endX: 0, endY: 0)
        }
        let res = await router.handle(IPCRequest(method: "act.run", params: [:]))
        XCTAssertFalse(res.ok)
        XCTAssertEqual(res.error?.code, ErrorCode.invalidRequest.rawValue)
        XCTAssertEqual(approver.requestCount, 0)
    }

    func testActRunRejectsInvalidStepsBeforePromptOrEvents() async {
        let approver = MockActionApprover()
        let router = Router(model: AppModel(), quit: {}, actionApprover: approver) { _, _ in
            XCTFail("Executor must not run for invalid steps")
            return ActionRunReport(steps: 0, duration: 0, endX: 0, endY: 0)
        }

        let missingY = await router.handle(IPCRequest(method: "act.run", params: [
            "steps": [["action": "move", "x": 100]],
        ]))
        XCTAssertFalse(missingY.ok)
        XCTAssertEqual(missingY.error?.code, ErrorCode.missingArgument.rawValue)

        let badWait = await router.handle(IPCRequest(method: "act.run", params: [
            "steps": [["action": "wait", "seconds": 120]],
        ]))
        XCTAssertFalse(badWait.ok)
        XCTAssertEqual(badWait.error?.code, ErrorCode.invalidValue.rawValue)

        let emptyText = await router.handle(IPCRequest(method: "act.run", params: [
            "steps": [["action": "type", "text": ""]],
        ]))
        XCTAssertFalse(emptyText.ok)
        XCTAssertEqual(emptyText.error?.code, ErrorCode.missingArgument.rawValue)

        XCTAssertEqual(approver.requestCount, 0)
    }

    func testActRunApproveExecutesAndClosesHUD() async {
        let approver = MockActionApprover()
        approver.nextResult = .approved
        let spy = ExecutorSpy()
        let router = Router(model: AppModel(), quit: {}, actionApprover: approver, approvalTimeout: 45) { steps, _ in
            spy.record(steps.count)
            return ActionRunReport(steps: steps.count, duration: 1.5, endX: 120, endY: 240)
        }

        let res = await router.handle(IPCRequest(method: "act.run", params: [
            "steps": [
                ["action": "wait", "seconds": 1.0],
                ["action": "click"],
            ],
        ]))

        XCTAssertTrue(res.ok)
        XCTAssertEqual(approver.requestCount, 1)
        XCTAssertEqual(approver.lastTimeout, 45)
        XCTAssertEqual(approver.lastEstimate?.stepCount, 2)
        XCTAssertEqual(approver.beginCount, 1)
        XCTAssertEqual(approver.endCount, 1)
        XCTAssertEqual(spy.count, 2)
    }

    func testActRunDeniedBlocksExecution() async {
        let approver = MockActionApprover()
        approver.nextResult = .denied
        let spy = ExecutorSpy()
        let router = Router(model: AppModel(), quit: {}, actionApprover: approver) { _, _ in
            spy.record(1)
            return ActionRunReport(steps: 0, duration: 0, endX: 0, endY: 0)
        }

        let res = await router.handle(IPCRequest(method: "act.run", params: [
            "steps": [["action": "wait", "seconds": 0.5]],
        ]))

        XCTAssertFalse(res.ok)
        XCTAssertEqual(res.error?.code, ErrorCode.userDenied.rawValue)
        XCTAssertFalse(spy.didRun)
        XCTAssertEqual(approver.beginCount, 0)
        XCTAssertEqual(approver.endCount, 0)
    }

    func testActRunTimeoutBlocksExecution() async {
        let approver = MockActionApprover()
        approver.nextResult = .timedOut
        let spy = ExecutorSpy()
        let router = Router(model: AppModel(), quit: {}, actionApprover: approver, approvalTimeout: 60) { _, _ in
            spy.record(1)
            return ActionRunReport(steps: 0, duration: 0, endX: 0, endY: 0)
        }

        let res = await router.handle(IPCRequest(method: "act.run", params: [
            "steps": [["action": "wait", "seconds": 0.5]],
        ]))

        XCTAssertFalse(res.ok)
        XCTAssertEqual(res.error?.code, ErrorCode.approvalTimeout.rawValue)
        XCTAssertFalse(spy.didRun)
        XCTAssertEqual(approver.beginCount, 0)
        XCTAssertEqual(approver.endCount, 0)
    }

    func testActRunCancelMidExecutionStopsAndClosesHUD() async {
        let approver = MockActionApprover()
        approver.nextResult = .approved
        approver.onBeginExecution = { token in
            token.cancel()
        }

        let router = Router(model: AppModel(), quit: {}, actionApprover: approver) { _, cancellation in
            try cancellation.check()
            return ActionRunReport(steps: 1, duration: 0.1, endX: 0, endY: 0)
        }

        let res = await router.handle(IPCRequest(method: "act.run", params: [
            "steps": [["action": "wait", "seconds": 5.0]],
        ]))

        XCTAssertFalse(res.ok)
        XCTAssertEqual(res.error?.code, ErrorCode.actionCancelled.rawValue)
        XCTAssertEqual(approver.beginCount, 1)
        XCTAssertEqual(approver.endCount, 1)
    }

    func testApprovalModelTransitionsAndTopRightPlacement() {
        let estimate = HumanMotion.estimate(steps: [
            ActionStep(action: "click"),
            ActionStep(action: "wait", seconds: 3.0),
        ])
        let model = ActApprovalModel(estimate: estimate, approvalTimeout: 60)
        XCTAssertEqual(model.phase, .approval)
        XCTAssertEqual(model.approvalRemaining, 60)

        model.updateApprovalRemaining(19.2)
        XCTAssertEqual(model.approvalRemaining, 20)

        model.enterExecution(estimate: estimate)
        XCTAssertEqual(model.phase, .executing)
        model.updateExecutionRemaining(2.3)
        XCTAssertEqual(model.executionRemainingLabel, "AI 演示中 · 剩余 3s")

        let visible = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = ActApprovalHUDController.topRightFrame(
            for: CGSize(width: ActApprovalModel.approvalWidth, height: ActApprovalModel.approvalHeight),
            in: visible
        )
        XCTAssertEqual(frame.maxX, 1440 - ActApprovalHUDController.screenMargin, accuracy: 0.01)
        XCTAssertEqual(frame.maxY, 900 - ActApprovalHUDController.screenMargin, accuracy: 0.01)
        XCTAssertTrue(CaptureTargets.hudWindowTitles.contains(ActApprovalHUDController.windowTitle))
    }
}
