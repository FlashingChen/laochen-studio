import Foundation

/// Decides how to place incoming audio buffers on the video timeline so a track file starts at video
/// time zero, has no holes and stays the same length as the video. Pure arithmetic, no I/O.
public struct AudioGapPlanner: Sendable {
    public struct Step: Equatable, Sendable {
        /// Frames of silence to write before the buffer.
        public var silenceFrames: Int
        /// Leading frames of the buffer to drop (they overlap what was already written, or lie before time zero).
        public var skipFrames: Int
    }

    public let sampleRate: Double
    /// Differences below this many seconds are treated as clock jitter and ignored.
    public let tolerance: Double
    public private(set) var framesWritten: Int = 0

    public init(sampleRate: Double, tolerance: Double = 0.015) {
        self.sampleRate = sampleRate
        self.tolerance = tolerance
    }

    /// `start` is the buffer's first sample time in seconds on the video clock (time zero = first video frame).
    /// Call `didWrite` with the number of frames then written.
    public func plan(start: Double, frames: Int) -> Step {
        let startFrame = Int((start * sampleRate).rounded())
        let tol = Int((tolerance * sampleRate).rounded())
        let delta = startFrame - framesWritten
        if delta > tol { return Step(silenceFrames: delta, skipFrames: 0) }
        if delta < -tol { return Step(silenceFrames: 0, skipFrames: min(frames, -delta)) }
        return Step(silenceFrames: 0, skipFrames: 0)
    }

    public mutating func didWrite(_ frames: Int) { framesWritten += frames }

    /// Frames of silence needed so the track is exactly `duration` seconds long.
    public func tailFrames(duration: Double) -> Int {
        max(0, Int((duration * sampleRate).rounded()) - framesWritten)
    }
}
