import XCTest
import LaochenCore
import LaochenIPC
@testable import LaochenStudioKit

@MainActor
final class ActIPCTests: XCTestCase {
    func testActRunRejectsEmptySteps() async {
        let router = Router(model: AppModel(), quit: {})
        let res = await router.handle(IPCRequest(method: "act.run", params: ["steps": []]))
        XCTAssertFalse(res.ok)
        XCTAssertEqual(res.error?.code, ErrorCode.invalidValue.rawValue)
    }

    func testActRunRejectsMissingStepsKey() async {
        let router = Router(model: AppModel(), quit: {})
        let res = await router.handle(IPCRequest(method: "act.run", params: [:]))
        XCTAssertFalse(res.ok)
        XCTAssertEqual(res.error?.code, ErrorCode.invalidRequest.rawValue)
    }

    func testActRunRejectsInvalidStepsBeforePostingEvents() async {
        let router = Router(model: AppModel(), quit: {})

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
    }
}
