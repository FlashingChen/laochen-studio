@preconcurrency import AVFoundation
import Foundation
import LaochenCore

/// Audio for the preview: mic and system laid onto the timeline like `ExportAudio` does, played by an AVPlayer.
/// Clips faster than `maxStretchSpeed` are silent, muted tracks are skipped, gain comes from `project.audio`.
@MainActor
final class PreviewAudio {
    static let maxStretchSpeed = 2.0

    private let player = AVPlayer()
    private(set) var hasAudio = false
    private var buildToken = 0
    private var pendingPlay: (time: Double, rate: Double)?

    init() { player.automaticallyWaitsToMinimizeStalling = false }

    /// Rebuilds the composition for the current project (call after edits). Resumes where it was if playing.
    func rebuild(project: Project, packageURL: URL, at time: Double, playing: Bool, rate: Double) {
        buildToken += 1
        let token = buildToken
        Task { [weak self] in
            let item = await Self.makeItem(project: project, packageURL: packageURL)
            guard let self, token == self.buildToken else { return }
            self.hasAudio = item != nil
            self.player.replaceCurrentItem(with: item)
            if item != nil, playing { self.play(from: time, rate: rate) }
        }
    }

    func play(from time: Double, rate: Double) {
        guard player.currentItem != nil else { return }
        player.currentItem?.audioTimePitchAlgorithm = .timeDomain
        let t = CMTime(seconds: time, preferredTimescale: 600)
        player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in self?.player.rate = Float(rate) }
        }
    }

    func pause() { player.pause() }

    func setRate(_ rate: Double) { if player.rate != 0 { player.rate = Float(rate) } }

    /// Seconds the player is at, for drift checks.
    var currentTime: Double { player.currentTime().seconds }

    func stop() { player.pause(); player.replaceCurrentItem(with: nil); hasAudio = false }

    private static func makeItem(project: Project, packageURL: URL) async -> AVPlayerItem? {
        let spans = project.timeMap.spans(forTimeline: 0, project.timelineDuration)
        let composition = AVMutableComposition()
        var params: [AVMutableAudioMixInputParameters] = []
        let scale: CMTimeScale = 600_000
        let candidates: [(FileSource?, AudioTrackSettings)] = [(project.sources.mic, project.audio.mic), (project.sources.system, project.audio.system)]
        for (source, settings) in candidates {
            guard let file = source?.file, !settings.muted else { continue }
            let url = packageURL.appendingPathComponent(file)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let asset = AVURLAsset(url: url)
            guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
                  let comp = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            let assetDuration = (try? await asset.load(.duration).seconds) ?? 0
            for span in spans {
                let at = CMTime(seconds: span.timelineStart, preferredTimescale: scale)
                let length = CMTime(seconds: span.timelineEnd - span.timelineStart, preferredTimescale: scale)
                let s0 = span.sourceStart, s1 = min(span.sourceEnd, assetDuration)
                if span.speed > maxStretchSpeed + 1e-9 || s1 - s0 <= 0.001 {
                    comp.insertEmptyTimeRange(CMTimeRange(start: at, duration: length))
                    continue
                }
                let src = CMTimeRange(start: CMTime(seconds: s0, preferredTimescale: scale), duration: CMTime(seconds: s1 - s0, preferredTimescale: scale))
                guard (try? comp.insertTimeRange(src, of: track, at: at)) != nil else { continue }
                if abs(span.speed - 1) > 1e-9 {
                    comp.scaleTimeRange(CMTimeRange(start: at, duration: src.duration),
                                        toDuration: CMTime(seconds: (s1 - s0) / span.speed, preferredTimescale: scale))
                }
            }
            let p = AVMutableAudioMixInputParameters(track: comp)
            p.setVolume(Float(pow(10.0, settings.gain / 20.0)), at: .zero)
            params.append(p)
        }
        guard !params.isEmpty else { return nil }
        let item = AVPlayerItem(asset: composition)
        let mix = AVMutableAudioMix()
        mix.inputParameters = params
        item.audioMix = mix
        return item
    }
}
