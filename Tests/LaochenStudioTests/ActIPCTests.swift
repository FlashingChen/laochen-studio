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

private final class StepsCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var _steps: [ActionStep] = []
    var steps: [ActionStep] {
        lock.lock(); defer { lock.unlock() }
        return _steps
    }
    func set(_ steps: [ActionStep]) {
        lock.lock(); defer { lock.unlock() }
        _steps = steps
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

    func testApprovalPanelBlocksScreenCapture() {
        let estimate = HumanMotion.estimate(steps: [ActionStep(action: "click")])
        let model = ActApprovalModel(estimate: estimate, approvalTimeout: 60)
        let panel = ActApprovalHUDController.makePanel(with: model)
        XCTAssertEqual(panel.sharingType, .none)
        XCTAssertEqual(panel.title, ActApprovalHUDController.windowTitle)
    }

    func testApprovalPhaseIgnoresReturnAndEnterKeys() {
        let controller = ActApprovalHUDController.shared
        // Return (36) and Numpad Enter (76) must not be consumed/mapped to approval.
        XCTAssertFalse(controller.handleKeyDown(keyCode: 36, forApproval: true))
        XCTAssertFalse(controller.handleKeyDown(keyCode: 76, forApproval: true))
        // Escape (53) remains handled as cancel/deny.
        XCTAssertTrue(controller.handleKeyDown(keyCode: 53, forApproval: true))
    }

    func testActRunResolvesWindowRelativeCoordinatesAndActivatesTarget() async {
        let approver = MockActionApprover()
        approver.nextResult = .approved
        var activatedCount = 0
        let capture = StepsCapture()
        let target = WindowTarget(
            id: 42,
            title: "Demo App",
            app: "Demo",
            bundleId: "com.example.demo",
            pid: 9999,
            frame: [100, 200, 800, 600],
            onScreen: true,
            display: 1
        )
        let router = Router(
            model: AppModel(),
            quit: {},
            actionApprover: approver,
            actionExecutor: { steps, _ in
                capture.set(steps)
                return ActionRunReport(steps: steps.count, duration: 0.2, endX: 500, endY: 500)
            },
            windowResolver: { _ in target },
            windowActivator: { _ in activatedCount += 1; return true }
        )

        let res = await router.handle(IPCRequest(method: "act.run", params: [
            "targetWindow": "Demo App",
            "coordinateSpace": "window",
            "steps": [
                ["action": "click", "x": 0.5, "y": 0.25],
            ],
        ]))
        XCTAssertTrue(res.ok)
        XCTAssertEqual(activatedCount, 2) // pre-approval + post-approval re-activation
        let executedSteps = capture.steps
        XCTAssertEqual(executedSteps.count, 1)
        XCTAssertEqual(executedSteps[0].x ?? -1, 500, accuracy: 0.01)
        XCTAssertEqual(executedSteps[0].y ?? -1, 350, accuracy: 0.01)
    }

    func testActRunAbortsWhenWindowCannotBeRaised() async {
        for failingAttempt in 1...2 {
            let approver = MockActionApprover()
            let spy = ExecutorSpy()
            var attempts = 0
            let target = WindowTarget(id: 42, title: "Demo", app: "Demo", frame: [0, 0, 800, 600], onScreen: true)
            let router = Router(model: AppModel(), quit: {}, actionApprover: approver,
                actionExecutor: { _, _ in
                    spy.record(1)
                    return ActionRunReport(steps: 1, duration: 0, endX: 0, endY: 0)
                }, windowResolver: { _ in target }, windowActivator: { _ in
                    attempts += 1
                    return attempts != failingAttempt
                })
            let result = await router.handle(IPCRequest(method: "act.run", params: [
                "targetWindow": "42", "steps": [["action": "click", "x": 10, "y": 10]],
            ]))
            XCTAssertEqual(result.error?.code, ErrorCode.windowNotFrontmost.rawValue)
            XCTAssertFalse(spy.didRun)
            XCTAssertEqual(approver.requestCount, failingAttempt == 1 ? 0 : 1)
        }
    }

    func testActRunAbortsWhenTargetWindowDriftsDuringApproval() async {
        let approver = MockActionApprover()
        approver.nextResult = .approved
        var resolveCall = 0
        let spy = ExecutorSpy()
        let router = Router(
            model: AppModel(),
            quit: {},
            actionApprover: approver,
            actionExecutor: { _, _ in
                spy.record(1)
                return ActionRunReport(steps: 1, duration: 0.1, endX: 0, endY: 0)
            },
            windowResolver: { _ in
                resolveCall += 1
                let x = resolveCall == 1 ? 100.0 : 250.0 // moved 150 pt > 24 pt threshold
                return WindowTarget(id: 42, title: "Demo App", app: "Demo", frame: [x, 200, 800, 600], onScreen: true)
            },
            windowActivator: { _ in true }
        )

        let res = await router.handle(IPCRequest(method: "act.run", params: [
            "targetWindow": "Demo App",
            "coordinateSpace": "window",
            "steps": [
                ["action": "click", "x": 0.5, "y": 0.5],
            ],
        ]))
        XCTAssertFalse(res.ok)
        XCTAssertEqual(res.error?.code, ErrorCode.targetNotFound.rawValue)
        XCTAssertFalse(spy.didRun)
        XCTAssertEqual(approver.beginCount, 0)
    }

    func testRouterVersionReadsBundleOrFallsBackToDev() {
        let expected: String
        if let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
            let trimmed = short.trimmingCharacters(in: .whitespacesAndNewlines)
            expected = trimmed.isEmpty ? "dev" : trimmed
        } else {
            expected = "dev"
        }
        XCTAssertEqual(Router.version, expected)
        XCTAssertNotEqual(Router.version, "0.4.0-m4")
    }
}
