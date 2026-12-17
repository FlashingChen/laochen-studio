import CoreMedia
import Foundation

/// Seconds on the host time clock: the clock ScreenCaptureKit stamps its samples with.
func hostSeconds() -> Double {
    CMClockGetTime(CMClockGetHostTimeClock()).seconds
}

/// The recording's shared clock. Time zero is the first video frame. Paused stretches are removed, so
/// video, audio and cursor events all land on one gap-free timeline.
final class RecordingClock: @unchecked Sendable {
    private let lock = NSLock()
    private var origin: Double?
    private var closedPauses: [(start: Double, end: Double)] = []
    private var openPause: Double?

    var hasOrigin: Bool {
        lock.lock(); defer { lock.unlock() }
        return origin != nil
    }

    var isPaused: Bool {
        lock.lock(); defer { lock.unlock() }
        return openPause != nil
    }

    var originValue: Double? {
        lock.lock(); defer { lock.unlock() }
        return origin
    }

    func setOrigin(_ t: Double) {
        lock.lock(); defer { lock.unlock() }
        if origin == nil { origin = t }
    }

    func pause(at t: Double) {
        lock.lock(); defer { lock.unlock() }
        if openPause == nil { openPause = t }
    }

    func resume(at t: Double) {
        lock.lock(); defer { lock.unlock() }
        if let p = openPause {
            closedPauses.append((p, max(t, p)))
            openPause = nil
        }
    }

    /// Time on the recording timeline for a host-clock time, or nil while paused or before the origin is known.
    /// Times before the origin come back negative.
    func relative(_ t: Double) -> Double? {
        lock.lock(); defer { lock.unlock() }
        guard let origin else { return nil }
        if let p = openPause, t >= p { return nil }
        var removed = 0.0
        for pause in closedPauses {
            if t >= pause.end { removed += pause.end - pause.start }
            else if t > pause.start { return nil }
        }
        return t - origin - removed
    }

    /// Length of the recording for a host-clock stop time.
    func duration(stoppingAt t: Double) -> Double {
        lock.lock(); defer { lock.unlock() }
        guard let origin else { return 0 }
        var end = t
        var removed = 0.0
        for pause in closedPauses { removed += pause.end - pause.start }
        if let p = openPause { removed += max(0, t - p); end = t }
        return max(0, end - origin - removed)
    }
}
