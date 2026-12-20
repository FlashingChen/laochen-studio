import Foundation

/// A single step in a human-like UI action script executed by `laochen act`.
public struct ActionStep: Codable, Equatable, Sendable {
    public static let supportedActions: Set<String> = [
        "move", "click", "doubleClick", "rightClick", "drag", "scroll", "type", "key", "wait",
    ]

    public var action: String
    public var x: Double?
    public var y: Double?
    public var toX: Double?
    public var toY: Double?
    public var dx: Double?
    public var dy: Double?
    public var text: String?
    public var wpm: Double?
    public var key: String?
    public var modifiers: [String]?
    public var duration: Double?
    public var hoverPause: Double?
    public var afterPause: Double?
    public var seconds: Double?
    public var arc: Double?

    public init(
        action: String,
        x: Double? = nil,
        y: Double? = nil,
        toX: Double? = nil,
        toY: Double? = nil,
        dx: Double? = nil,
        dy: Double? = nil,
        text: String? = nil,
        wpm: Double? = nil,
        key: String? = nil,
        modifiers: [String]? = nil,
        duration: Double? = nil,
        hoverPause: Double? = nil,
        afterPause: Double? = nil,
        seconds: Double? = nil,
        arc: Double? = nil
    ) {
        self.action = action
        self.x = x
        self.y = y
        self.toX = toX
        self.toY = toY
        self.dx = dx
        self.dy = dy
        self.text = text
        self.wpm = wpm
        self.key = key
        self.modifiers = modifiers
        self.duration = duration
        self.hoverPause = hoverPause
        self.afterPause = afterPause
        self.seconds = seconds
        self.arc = arc
    }

    /// Validates all parameters and bounds for this step.
    public func validate() throws {
        guard Self.supportedActions.contains(action) else {
            throw LaochenError(
                .invalidValue,
                "Unknown action \"\(action)\".",
                hint: "Use move, click, doubleClick, rightClick, drag, scroll, type, key, or wait."
            )
        }
        try validateCoordinatePair(x: x, y: y, xName: "x", yName: "y")
        try validateCoordinatePair(x: toX, y: toY, xName: "toX", yName: "toY")
        if let duration {
            guard duration.isFinite, duration >= 0, duration <= 30 else {
                throw LaochenError(.invalidValue, "duration must be between 0 and 30 seconds.")
            }
        }
        if let hoverPause {
            guard hoverPause.isFinite, hoverPause >= 0, hoverPause <= 10 else {
                throw LaochenError(.invalidValue, "hoverPause must be between 0 and 10 seconds.")
            }
        }
        if let afterPause {
            guard afterPause.isFinite, afterPause >= 0, afterPause <= 10 else {
                throw LaochenError(.invalidValue, "afterPause must be between 0 and 10 seconds.")
            }
        }
        if let arc {
            guard arc.isFinite, abs(arc) <= 1.0 else {
                throw LaochenError(.invalidValue, "arc must be between -1 and 1.")
            }
        }

        switch action {
        case "move":
            guard x != nil, y != nil else {
                throw LaochenError(.missingArgument, "move requires x and y coordinates.")
            }
        case "click", "doubleClick", "rightClick":
            break
        case "drag":
            guard toX != nil, toY != nil else {
                throw LaochenError(.missingArgument, "drag requires toX and toY coordinates.")
            }
        case "scroll":
            if let dx {
                guard dx.isFinite else { throw LaochenError(.invalidValue, "dx must be finite.") }
            }
            if let dy {
                guard dy.isFinite else { throw LaochenError(.invalidValue, "dy must be finite.") }
            }
            guard dx != nil || dy != nil else {
                throw LaochenError(.missingArgument, "scroll requires dx or dy.")
            }
        case "type":
            guard let text, !text.isEmpty else {
                throw LaochenError(.missingArgument, "type requires non-empty text.")
            }
            if let wpm {
                guard wpm.isFinite, wpm >= 10, wpm <= 300 else {
                    throw LaochenError(.invalidValue, "wpm must be between 10 and 300.")
                }
            }
        case "key":
            guard let key, !key.isEmpty else {
                throw LaochenError(.missingArgument, "key requires a non-empty key name.")
            }
            guard HumanMotion.keyCode(for: key) != nil else {
                throw LaochenError(
                    .invalidValue,
                    "Unknown key \"\(key)\".",
                    hint: "Use return, tab, escape, delete, space, up, down, left, right, or a single letter/digit."
                )
            }
            if let modifiers {
                for mod in modifiers {
                    guard HumanMotion.canonicalModifier(mod) != nil else {
                        throw LaochenError(
                            .invalidValue,
                            "Unknown modifier \"\(mod)\".",
                            hint: "Use cmd, shift, alt, or ctrl."
                        )
                    }
                }
            }
        case "wait":
            guard let seconds else {
                throw LaochenError(.missingArgument, "wait requires seconds.")
            }
            guard seconds.isFinite, seconds >= 0, seconds <= 60 else {
                throw LaochenError(.invalidValue, "wait seconds must be between 0 and 60.")
            }
        default:
            break
        }
    }

    private func validateCoordinatePair(x: Double?, y: Double?, xName: String, yName: String) throws {
        switch (x, y) {
        case (nil, nil):
            return
        case (let xv?, let yv?):
            guard xv.isFinite, yv.isFinite else {
                throw LaochenError(.invalidValue, "\(xName) and \(yName) must be finite numbers.")
            }
        default:
            throw LaochenError(.missingArgument, "Provide both \(xName) and \(yName), or neither.")
        }
    }
}

/// Pure human-motion trajectory, scroll, and typing cadence math.
public enum HumanMotion {
    public struct MotionPoint: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var dt: Double

        public init(x: Double, y: Double, dt: Double) {
            self.x = x
            self.y = y
            self.dt = dt
        }
    }

    /// Fitts-law movement duration in seconds, clamped to `[0.18, 0.90]` (or `0.05` when `distance < 2`).
    public static func defaultMoveDuration(distance: Double) -> Double {
        guard distance.isFinite, distance >= 2.0 else { return 0.05 }
        let raw = 0.16 + 0.11 * log2(distance / 24.0 + 1.0)
        return min(0.90, max(0.18, raw))
    }

    /// Generates a quadratic Bézier cursor path with quintic ease-in-out timing that lands exactly on `to`.
    public static func cursorPath(
        from: (Double, Double),
        to: (Double, Double),
        duration: Double? = nil,
        fps: Double = 90,
        arc: Double = 0.12
    ) -> [MotionPoint] {
        let dx = to.0 - from.0
        let dy = to.1 - from.1
        let distance = hypot(dx, dy)
        let totalDuration = max(0.0, duration ?? defaultMoveDuration(distance: distance))
        guard distance >= 1e-6, totalDuration > 0 else {
            return [MotionPoint(x: to.0, y: to.1, dt: totalDuration)]
        }

        let steps = max(2, Int((totalDuration * max(1.0, fps)).rounded()))
        let stepDt = totalDuration / Double(steps)

        // Deterministic perpendicular offset so moves curve gently without jittering randomly.
        let nx = -dy / distance
        let ny = dx / distance
        let directionalSign: Double = (dx * 0.7 + dy * 1.3) >= 0 ? 1.0 : -1.0
        let arcSign = arc >= 0 ? directionalSign : -directionalSign
        let offset = arcSign * min(distance * abs(arc), 65.0)
        let midX = (from.0 + to.0) * 0.5 + nx * offset
        let midY = (from.1 + to.1) * 0.5 + ny * offset

        var points: [MotionPoint] = []
        points.reserveCapacity(steps)
        for i in 1...steps {
            if i == steps {
                points.append(MotionPoint(x: to.0, y: to.1, dt: stepDt))
            } else {
                let t = Double(i) / Double(steps)
                let u = quinticEase(t)
                let inv = 1.0 - u
                let x = inv * inv * from.0 + 2.0 * inv * u * midX + u * u * to.0
                let y = inv * inv * from.1 + 2.0 * inv * u * midY + u * u * to.1
                points.append(MotionPoint(x: x, y: y, dt: stepDt))
            }
        }
        return points
    }

    /// Generates smooth eased scroll delta increments whose cumulative sum equals `(dx, dy)`.
    public static func scrollSteps(
        dx: Double,
        dy: Double,
        duration: Double = 0.45,
        fps: Double = 60
    ) -> [MotionPoint] {
        guard abs(dx) > 1e-9 || abs(dy) > 1e-9 else { return [] }
        let totalDuration = max(0.0, duration)
        guard totalDuration > 0 else {
            return [MotionPoint(x: dx, y: dy, dt: 0)]
        }

        let steps = max(2, Int((totalDuration * max(1.0, fps)).rounded()))
        let stepDt = totalDuration / Double(steps)
        var out: [MotionPoint] = []
        out.reserveCapacity(steps)
        var prevX = 0.0
        var prevY = 0.0
        for i in 1...steps {
            let u = (i == steps) ? 1.0 : quinticEase(Double(i) / Double(steps))
            let cumX = dx * u
            let cumY = dy * u
            out.append(MotionPoint(x: cumX - prevX, y: cumY - prevY, dt: stepDt))
            prevX = cumX
            prevY = cumY
        }
        return out
    }

    /// Deterministic natural per-character delays in seconds around `60 / (wpm * 5)` per character.
    public static func typingDelays(for text: String, wpm: Double = 68) -> [Double] {
        let clampedWpm = min(300.0, max(10.0, wpm))
        let base = 60.0 / (clampedWpm * 5.0)
        var delays: [Double] = []
        delays.reserveCapacity(text.count)

        for (index, ch) in text.enumerated() {
            let scalar = ch.unicodeScalars.first?.value ?? 0
            // Subtle deterministic micro-variation in [-0.07, +0.07]
            let micro = sin(Double(index) * 1.73 + Double(scalar) * 0.29) * 0.07
            let categoryFactor: Double
            if ch == "." || ch == "!" || ch == "?" || ch == "\n" || ch == "\r" {
                categoryFactor = 1.95
            } else if ch == "," || ch == ";" || ch == ":" {
                categoryFactor = 1.65
            } else if ch == " " || ch == "\t" {
                categoryFactor = 1.30
            } else if ch.isASCII && ch.isUppercase {
                categoryFactor = 1.18
            } else if ch.isASCII && ch.isLowercase {
                categoryFactor = 0.88
            } else {
                categoryFactor = 1.12
            }
            delays.append(max(0.01, base * (categoryFactor + micro)))
        }
        return delays
    }

    /// Maps a key name or single character to its macOS virtual key code.
    public static func keyCode(for key: String) -> UInt16? {
        if key == " " { return 0x31 }
        let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }
        return keyCodeTable[normalized]
    }

    /// Normalizes a modifier name to `"cmd"`, `"shift"`, `"alt"`, or `"ctrl"`, or returns `nil` if invalid.
    public static func canonicalModifier(_ modifier: String) -> String? {
        switch modifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "cmd", "command": return "cmd"
        case "shift": return "shift"
        case "alt", "option", "opt": return "alt"
        case "ctrl", "control": return "ctrl"
        default: return nil
        }
    }

    private static func quinticEase(_ t: Double) -> Double {
        let c = min(1.0, max(0.0, t))
        return c * c * c * (c * (c * 6.0 - 15.0) + 10.0)
    }

    private static let keyCodeTable: [String: UInt16] = [
        // Named keys
        "return": 0x24, "enter": 0x24,
        "tab": 0x30,
        "space": 0x31,
        "delete": 0x33, "backspace": 0x33,
        "escape": 0x35, "esc": 0x35,
        "forwarddelete": 0x75,
        "left": 0x7B, "right": 0x7C, "down": 0x7D, "up": 0x7E,
        "home": 0x73, "end": 0x77, "pageup": 0x74, "pagedown": 0x79,
        // Function keys
        "f1": 0x7A, "f2": 0x78, "f3": 0x63, "f4": 0x76,
        "f5": 0x60, "f6": 0x61, "f7": 0x62, "f8": 0x64,
        "f9": 0x65, "f10": 0x6D, "f11": 0x67, "f12": 0x6F,
        // Letters
        "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05,
        "z": 0x06, "x": 0x07, "c": 0x08, "v": 0x09, "b": 0x0B, "q": 0x0C,
        "w": 0x0D, "e": 0x0E, "r": 0x0F, "y": 0x10, "t": 0x11, "o": 0x1F,
        "u": 0x20, "i": 0x22, "p": 0x23, "l": 0x25, "j": 0x26, "k": 0x28,
        "n": 0x2D, "m": 0x2E,
        // Digits
        "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16,
        "5": 0x17, "9": 0x19, "7": 0x1A, "8": 0x1C, "0": 0x1D,
        // Punctuation
        "=": 0x18, "-": 0x1B, "]": 0x1E, "[": 0x21, "'": 0x27,
        ";": 0x29, "\\": 0x2A, ",": 0x2B, "/": 0x2C, ".": 0x2F, "`": 0x32,
    ]
}
