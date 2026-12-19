import AppKit
import Observation
import QuartzCore

@MainActor
private final class DisplayLinkTarget: NSObject {
    var handler: (() -> Void)?
    @objc func tick(_ link: CADisplayLink) { handler?() }
}

/// The playhead. A display link advances a `PlayheadClock` at display rate, tells the preview to draw, and
/// keeps the audio player in step (the wall clock is the master; audio is corrected when it drifts).
@MainActor
@Observable
final class PlaybackEngine {
    static let speeds: [Double] = [0.5, 1, 2]

    private(set) var time = 0.0
    private(set) var isPlaying = false
    private(set) var rate = 1.0
    private(set) var duration = 0.0

    @ObservationIgnored private var clock = PlayheadClock(duration: 0)
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private let target = DisplayLinkTarget()
    @ObservationIgnored private var fallback: Timer?
    @ObservationIgnored var onFrame: (() -> Void)?
    @ObservationIgnored let audio = PreviewAudio()
    @ObservationIgnored private var lastDriftCheck = 0.0
    /// Reduced-motion or not, playback itself must run; only decorative animation is disabled elsewhere.
    @ObservationIgnored private var wall: Double { CACurrentMediaTime() }

    /// The playhead read without observation: for views that follow it on their own display link, so a playing
    /// editor does not re-run SwiftUI bodies every frame.
    var untrackedTime: Double { clock.time }
    var untrackedIsPlaying: Bool { clock.isPlaying }

    init() {
        target.handler = { [weak self] in self?.tick() }
    }

    func setDuration(_ d: Double) {
        duration = d
        clock.duration = d
        if time > d { seek(to: d) }
    }

    func seek(to t: Double) {
        clock.seek(to: t, at: wall)
        time = clock.time
        if isPlaying { audio.play(from: time, rate: rate) }
        onFrame?()
    }

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        guard duration > 0, !isPlaying else { return }
        clock.play(at: wall)
        time = clock.time
        isPlaying = true
        audio.play(from: time, rate: rate)
        startLink()
    }

    func pause() {
        guard isPlaying else { return }
        clock.pause()
        isPlaying = false
        audio.pause()
        stopLink()
    }

    func cycleSpeed() {
        let i = Self.speeds.firstIndex(of: rate) ?? 1
        rate = Self.speeds[(i + 1) % Self.speeds.count]
        clock.setRate(rate, at: wall)
        audio.setRate(rate)
    }

    func step(frames: Int, fps: Double = 30) { seek(to: time + Double(frames) / fps) }

    func shutdown() { pause(); audio.stop() }

    private func startLink() {
        stopLink()
        if let screen = NSScreen.main {
            let l = screen.displayLink(target: target, selector: #selector(DisplayLinkTarget.tick(_:)))
            l.add(to: .main, forMode: .common)
            link = l
        } else {
            fallback = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        }
    }

    private func stopLink() {
        link?.invalidate(); link = nil
        fallback?.invalidate(); fallback = nil
    }

    private func tick() {
        let ended = clock.tick(at: wall)
        time = clock.time
        onFrame?()
        if ended { pause(); return }
        let now = wall
        if now - lastDriftCheck > 0.5 {
            lastDriftCheck = now
            if audio.hasAudio, abs(audio.currentTime - time) > 0.15 { audio.play(from: time, rate: rate) }
        }
    }
}
