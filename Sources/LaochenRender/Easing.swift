import Foundation
import LaochenCore

/// Easing curves for zoom ramps and tilt interpolation. All map 0...1 to 0...1.
public enum Easing {
    public static func apply(_ ease: Ease, _ t: Double) -> Double {
        let x = min(max(t, 0), 1)
        switch ease {
        case .linear: return x
        case .in: return x * x * x
        case .out: let y = 1 - x; return 1 - y * y * y
        case .inOut: return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
        }
    }

    public static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
}
