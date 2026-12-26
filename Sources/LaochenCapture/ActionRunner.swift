import CoreGraphics
import Foundation
import LaochenCore

/// Thread-safe cooperative cancellation token for stopping a running `ActionRunner` script between steps.
public final class ActionCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    public init() {}

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    public func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    public func check() throws {
        if isCancelled || Task.isCancelled {
            throw LaochenError(.actionCancelled, "Action script was stopped by the user.")
        }
    }
}

/// Summary returned by `ActionRunner.run` and `act.run`.
public struct ActionRunReport: Codable, Equatable, Sendable {
    public var steps: Int
    public var duration: Double
    public var endX: Double
    public var endY: Double
    public var startedAtSourceTime: Double?
    public var completedAtSourceTime: Double?

    public init(steps: Int, duration: Double, endX: Double, endY: Double) {
        self.steps = steps
        self.duration = duration
        self.endX = endX
        self.endY = endY
    }
}

/// Executes human-like pointer and keyboard scripts via real CoreGraphics events inside the host app.
public enum ActionRunner {
    /// Validates a script without checking permissions or posting events.
    public static func validate(_ steps: [ActionStep]) throws {
        guard !steps.isEmpty else {
            throw LaochenError(
                .invalidValue,
                "Action script has no steps.",
                hint: "Provide at least one action step."
            )
        }
        for (index, step) in steps.enumerated() {
            do {
                try step.validate()
            } catch let error as LaochenError {
                throw error.prefixed("step \(index + 1)")
            }
        }
    }

    /// Reads the live cursor position in global screen points for duration estimation.
    public static func currentPointerLocation() -> (Double, Double) {
        let pt = CGEvent(source: nil)?.location ?? .zero
        return (Double(pt.x), Double(pt.y))
    }

    public static func run(
        _ steps: [ActionStep],
        cancellation: ActionCancellationToken? = nil
    ) async throws -> ActionRunReport {
        try validate(steps)
        guard Permissions.accessibility() else {
            throw LaochenError(
                .permissionDenied,
                "Accessibility permission is required for `laochen act`.",
                hint: "Open \(PermissionPane.accessibility) and enable \(PermissionPane.appPath), then retry."
            )
        }

        return try await Task.detached(priority: .userInitiated) {
            try await executeSteps(steps, cancellation: cancellation)
        }.value
    }

    private static func executeSteps(
        _ steps: [ActionStep],
        cancellation: ActionCancellationToken?
    ) async throws -> ActionRunReport {
        let startTime = ProcessInfo.processInfo.systemUptime
        let source = CGEventSource(stateID: .hidSystemState)
        let startPoint = CGEvent(source: nil)?.location ?? .zero
        var current = (Double(startPoint.x), Double(startPoint.y))

        func checkStop() throws {
            if let cancellation {
                try cancellation.check()
            } else if Task.isCancelled {
                throw LaochenError(.actionCancelled, "Action script was stopped by the user.")
            }
        }

        func sleepSeconds(_ seconds: Double) async throws {
            guard seconds > 0 else { return }
            var remaining = seconds
            let slice = 0.05
            while remaining > 0 {
                try checkStop()
                let chunk = min(remaining, slice)
                let ns = UInt64((chunk * 1_000_000_000).rounded())
                if ns > 0 {
                    try await Task.sleep(nanoseconds: ns)
                }
                remaining -= chunk
            }
            try checkStop()
        }

        func moveSmoothly(to target: (Double, Double), duration: Double?, arc: Double?, dragged: Bool = false) async throws {
            let path = HumanMotion.cursorPath(
                from: current,
                to: target,
                duration: duration,
                fps: 90,
                arc: arc ?? 0.12
            )
            let eventType: CGEventType = dragged ? .leftMouseDragged : .mouseMoved
            for point in path {
                try checkStop()
                try await sleepSeconds(point.dt)
                CGEvent(
                    mouseEventSource: source,
                    mouseType: eventType,
                    mouseCursorPosition: CGPoint(x: point.x, y: point.y),
                    mouseButton: .left
                )?.post(tap: .cghidEventTap)
                current = (point.x, point.y)
            }
        }

        func postMouse(_ type: CGEventType, button: CGMouseButton, at point: CGPoint, clickState: Int64? = nil) {
            guard let event = CGEvent(
                mouseEventSource: source,
                mouseType: type,
                mouseCursorPosition: point,
                mouseButton: button
            ) else { return }
            if let clickState {
                event.setIntegerValueField(.mouseEventClickState, value: clickState)
            }
            event.post(tap: .cghidEventTap)
        }

        func postVirtualKey(_ keyCode: CGKeyCode, flags: CGEventFlags = [], hold: Double = HumanMotion.defaultKeyHold) async throws {
            let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true)
            let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
            down?.flags = flags
            up?.flags = flags
            down?.post(tap: .cghidEventTap)
            try await sleepSeconds(hold)
            up?.post(tap: .cghidEventTap)
        }

        for step in steps {
            try checkStop()
            switch step.action {
            case "move":
                try await moveSmoothly(to: (step.x!, step.y!), duration: step.duration, arc: step.arc)

            case "click", "doubleClick", "rightClick":
                if let x = step.x, let y = step.y {
                    try await moveSmoothly(to: (x, y), duration: step.duration, arc: step.arc)
                    try await sleepSeconds(step.hoverPause ?? HumanMotion.defaultHoverPause)
                } else if let hover = step.hoverPause {
                    try await sleepSeconds(hover)
                }
                let point = CGPoint(x: current.0, y: current.1)
                if step.action == "rightClick" {
                    postMouse(.rightMouseDown, button: .right, at: point, clickState: 1)
                    try await sleepSeconds(HumanMotion.defaultClickHold)
                    postMouse(.rightMouseUp, button: .right, at: point, clickState: 1)
                } else if step.action == "click" {
                    postMouse(.leftMouseDown, button: .left, at: point, clickState: 1)
                    try await sleepSeconds(HumanMotion.defaultClickHold)
                    postMouse(.leftMouseUp, button: .left, at: point, clickState: 1)
                } else {
                    postMouse(.leftMouseDown, button: .left, at: point, clickState: 1)
                    try await sleepSeconds(HumanMotion.defaultClickHold)
                    postMouse(.leftMouseUp, button: .left, at: point, clickState: 1)
                    try await sleepSeconds(HumanMotion.defaultDoubleClickGap)
                    postMouse(.leftMouseDown, button: .left, at: point, clickState: 2)
                    try await sleepSeconds(HumanMotion.defaultClickHold)
                    postMouse(.leftMouseUp, button: .left, at: point, clickState: 2)
                }
                try await sleepSeconds(step.afterPause ?? HumanMotion.defaultAfterPause)

            case "drag":
                if let x = step.x, let y = step.y {
                    try await moveSmoothly(to: (x, y), duration: step.duration, arc: step.arc)
                    try await sleepSeconds(step.hoverPause ?? HumanMotion.defaultHoverPause)
                }
                let startPt = CGPoint(x: current.0, y: current.1)
                postMouse(.leftMouseDown, button: .left, at: startPt, clickState: 1)
                try await sleepSeconds(HumanMotion.defaultDragDownHold)
                try await moveSmoothly(to: (step.toX!, step.toY!), duration: step.duration, arc: step.arc, dragged: true)
                let endPt = CGPoint(x: current.0, y: current.1)
                try await sleepSeconds(HumanMotion.defaultDragUpHold)
                postMouse(.leftMouseUp, button: .left, at: endPt, clickState: 1)
                try await sleepSeconds(step.afterPause ?? HumanMotion.defaultAfterPause)

            case "scroll":
                if let x = step.x, let y = step.y {
                    try await moveSmoothly(to: (x, y), duration: nil, arc: step.arc)
                    try await sleepSeconds(step.hoverPause ?? HumanMotion.defaultHoverPause)
                }
                let scrollSteps = HumanMotion.scrollSteps(
                    dx: step.dx ?? 0,
                    dy: step.dy ?? 0,
                    duration: step.duration ?? HumanMotion.defaultScrollDuration,
                    fps: 60
                )
                var remX = 0.0
                var remY = 0.0
                for s in scrollSteps {
                    try checkStop()
                    try await sleepSeconds(s.dt)
                    remX += s.x
                    remY += s.y
                    let ix = Int32(remX.rounded())
                    let iy = Int32(remY.rounded())
                    remX -= Double(ix)
                    remY -= Double(iy)
                    if ix != 0 || iy != 0 {
                        CGEvent(
                            scrollWheelEvent2Source: source,
                            units: .pixel,
                            wheelCount: 2,
                            wheel1: iy,
                            wheel2: ix,
                            wheel3: 0
                        )?.post(tap: .cghidEventTap)
                    }
                }
                if let after = step.afterPause {
                    try await sleepSeconds(after)
                }

            case "type":
                let text = step.text!
                let delays = HumanMotion.typingDelays(for: text, wpm: step.wpm ?? HumanMotion.defaultTypingWPM)
                for (ch, delay) in zip(text, delays) {
                    try checkStop()
                    if ch == "\n" || ch == "\r" {
                        try await postVirtualKey(36, hold: HumanMotion.defaultTypeKeyHold)
                    } else if ch == "\t" {
                        try await postVirtualKey(48, hold: HumanMotion.defaultTypeKeyHold)
                    } else {
                        let utf16 = Array(String(ch).utf16)
                        let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true)
                        let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
                        down?.flags = []
                        up?.flags = []
                        utf16.withUnsafeBufferPointer { buf in
                            down?.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: buf.baseAddress)
                            up?.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: buf.baseAddress)
                        }
                        down?.post(tap: .cghidEventTap)
                        try await sleepSeconds(HumanMotion.defaultTypeKeyHold)
                        up?.post(tap: .cghidEventTap)
                    }
                    try await sleepSeconds(delay)
                }
                if let after = step.afterPause {
                    try await sleepSeconds(after)
                }

            case "key":
                let code = HumanMotion.keyCode(for: step.key!)!
                var flags: CGEventFlags = []
                for rawMod in step.modifiers ?? [] {
                    switch HumanMotion.canonicalModifier(rawMod) {
                    case "cmd": flags.insert(.maskCommand)
                    case "shift": flags.insert(.maskShift)
                    case "alt": flags.insert(.maskAlternate)
                    case "ctrl": flags.insert(.maskControl)
                    default: break
                    }
                }
                try await postVirtualKey(CGKeyCode(code), flags: flags)
                try await sleepSeconds(step.afterPause ?? HumanMotion.defaultAfterPause)

            case "wait":
                try await sleepSeconds(step.seconds!)

            default:
                break
            }
        }

        return ActionRunReport(
            steps: steps.count,
            duration: ProcessInfo.processInfo.systemUptime - startTime,
            endX: current.0,
            endY: current.1
        )
    }
}
