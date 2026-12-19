import AVFoundation
import CoreVideo
import Foundation
import LaochenCore

/// Frames of `screen.mov` (or `camera.mov`) by time. The file is variable frame rate, so `frame(at:)` returns the last frame
/// whose presentation time is at or before the requested time. Sequential requests keep one AVAssetReader
/// open and just decode forward; a jump backwards or far ahead (a cut, a speed change) starts a new reader.
/// Not thread-safe: use one per consumer.
public final class SourceVideo {
    public let url: URL
    public let naturalSize: CGSize
    public let duration: Double

    private let asset: AVURLAsset
    private let track: AVAssetTrack
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var current: (buffer: CVPixelBuffer, pts: Double)?
    private var pending: (buffer: CVPixelBuffer, pts: Double)?
    private var exhausted = false
    private var readerStart = 0.0
    /// A forward jump larger than this restarts the reader instead of decoding through.
    private let restartGap = 1.5
    /// How far before a jump target a new reader starts. The decoder starts at the previous keyframe anyway; a
    /// longer window only converts and hands over frames nobody shows (1 s cost about 50 ms more per jump).
    private let seekBack = 0.15
    private let eps = 1e-4

    private init(url: URL, asset: AVURLAsset, track: AVAssetTrack, size: CGSize, duration: Double) {
        self.url = url
        self.asset = asset
        self.track = track
        naturalSize = size
        self.duration = duration
    }

    /// `label` names the video in errors ("screen", "camera").
    public static func open(url: URL, label: String = "screen") async throws -> SourceVideo {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw LaochenError(.videoUnreadable, "The \(label) video is missing: \(url.lastPathComponent)")
        }
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let natural = try? await track.load(.naturalSize) else {
            throw LaochenError(.videoUnreadable, "\(url.lastPathComponent) has no video track.")
        }
        let transform = (try? await track.load(.preferredTransform)) ?? .identity
        let r = CGRect(origin: .zero, size: natural).applying(transform)
        let duration = (try? await asset.load(.duration).seconds) ?? 0
        guard r.width > 0 else { throw LaochenError(.videoUnreadable, "\(url.lastPathComponent) has no video track.") }
        return SourceVideo(url: url, asset: asset, track: track, size: CGSize(width: abs(r.width), height: abs(r.height)), duration: duration)
    }

    public func frame(at time: Double) throws -> CVPixelBuffer? {
        let target = max(0, time)
        if needsRestart(for: target) { try restart(at: target, back: seekBack) }
        advance(to: target)
        // Nothing at or before the target in the window read: the screen did not change for a while (variable
        // frame rate). Look further back, then from the start.
        if current == nil, readerStart > 0 {
            try restart(at: target, back: 4)
            advance(to: target)
        }
        if current == nil, readerStart > 0 {
            try restart(at: target, back: .infinity)
            advance(to: target)
        }
        return current?.buffer ?? pending?.buffer
    }

    private func needsRestart(for target: Double) -> Bool {
        guard reader != nil else { return true }
        if let cur = current {
            if target < cur.pts - eps { return true }
            let reach = pending?.pts ?? cur.pts
            return target - reach > restartGap && !exhausted
        }
        return target < readerStart - eps || target - readerStart > restartGap
    }

    private func restart(at target: Double, back: Double) throws {
        reader?.cancelReading()
        reader = nil; output = nil; current = nil; pending = nil; exhausted = false
        let start = max(0, target - back)
        readerStart = start
        let r: AVAssetReader
        do { r = try AVAssetReader(asset: asset) } catch {
            throw LaochenError(.videoUnreadable, "Cannot read \(url.lastPathComponent): \(error.localizedDescription)")
        }
        let settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        out.alwaysCopiesSampleData = false
        guard r.canAdd(out) else { throw LaochenError(.videoUnreadable, "Cannot decode \(url.lastPathComponent).") }
        r.add(out)
        if start > 0 {
            r.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 60_000), end: .positiveInfinity)
        }
        guard r.startReading() else {
            throw LaochenError(.videoUnreadable, "Cannot decode \(url.lastPathComponent): \(r.error?.localizedDescription ?? "unknown error")")
        }
        reader = r
        output = out
    }

    private func readNext() -> (buffer: CVPixelBuffer, pts: Double)? {
        guard let output else { return nil }
        while let sample = output.copyNextSampleBuffer() {
            guard let image = CMSampleBufferGetImageBuffer(sample) else { continue }
            return (image, CMSampleBufferGetPresentationTimeStamp(sample).seconds)
        }
        return nil
    }

    private func advance(to target: Double) {
        while true {
            if pending == nil && !exhausted {
                pending = readNext()
                if pending == nil { exhausted = true }
            }
            guard let p = pending, p.pts <= target + eps else { return }
            current = p
            pending = nil
        }
    }

    deinit { reader?.cancelReading() }
}
