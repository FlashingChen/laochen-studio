import Foundation

/// A playhead that advances with a wall clock. Pure value logic: the display link feeds it `now`.
struct PlayheadClock: Equatable {
    var duration: Double
    var rate = 1.0
    private(set) var isPlaying = false
    private var anchorWall = 0.0
    private var anchorTime = 0.0
    private(set) var time = 0.0

    init(duration: Double) { self.duration = duration }

    mutating func play(at wall: Double) {
        if time >= duration - 1e-6 { time = 0 }
        anchorWall = wall; anchorTime = time; isPlaying = true
    }

    mutating func pause() { isPlaying = false }

    mutating func seek(to t: Double, at wall: Double) {
        time = min(max(t, 0), duration)
        anchorWall = wall; anchorTime = time
    }

    mutating func setRate(_ r: Double, at wall: Double) {
        if isPlaying { anchorTime = time; anchorWall = wall }
        rate = r
    }

    /// Advances to `wall`. Returns true when playback reached the end and stopped.
    @discardableResult
    mutating func tick(at wall: Double) -> Bool {
        guard isPlaying else { return false }
        let t = anchorTime + (wall - anchorWall) * rate
        if t >= duration {
            time = duration; isPlaying = false
            return true
        }
        time = max(0, t)
        return false
    }

    static func timecode(_ t: Double) -> String {
        let t = max(0, t)
        let m = Int(t) / 60, s = Int(t) % 60, cs = Int((t - floor(t)) * 100)
        return String(format: "%d:%02d.%02d", m, s, cs)
    }
}
