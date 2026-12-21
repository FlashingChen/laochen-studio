import AVFoundation
import Foundation

public struct VideoInfo: Equatable, Sendable {
    public var duration: Double
    public var size: [Int]?
    public var fps: Double?
    public var hasAudio: Bool

    public init(duration: Double, size: [Int]? = nil, fps: Double? = nil, hasAudio: Bool = false) {
        self.duration = duration
        self.size = size
        self.fps = fps
        self.hasAudio = hasAudio
    }
}

public struct AudioInfo: Equatable, Sendable {
    public var duration: Double
    public var hasVideo: Bool

    public init(duration: Double, hasVideo: Bool = false) {
        self.duration = duration
        self.hasVideo = hasVideo
    }
}

/// Reads basic facts about a video or audio file with AVFoundation.
public enum VideoProbe {
    public static func probe(_ url: URL) async throws -> VideoInfo {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw LaochenError(.videoUnreadable, "Video not found: \(url.path)")
        }
        let asset = AVURLAsset(url: url)
        do {
            let duration = try await asset.load(.duration).seconds
            guard duration.isFinite, duration > 0 else {
                throw LaochenError(.videoUnreadable, "The video has no duration: \(url.lastPathComponent)")
            }
            var size: [Int]?
            var fps: Double?
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            if let track = videoTracks.first {
                let natural = try await track.load(.naturalSize)
                let transform = try await track.load(.preferredTransform)
                let rect = CGRect(origin: .zero, size: natural).applying(transform)
                size = [Int(abs(rect.width).rounded()), Int(abs(rect.height).rounded())]
                let rate = try await track.load(.nominalFrameRate)
                fps = rate > 0 ? Double(rate) : nil
            }
            return VideoInfo(duration: duration, size: size, fps: fps, hasAudio: !audioTracks.isEmpty)
        } catch let e as LaochenError {
            throw e
        } catch {
            throw LaochenError(.videoUnreadable, "Could not read \(url.lastPathComponent) as a video: \(error.localizedDescription)")
        }
    }

    public static func probeAudio(_ url: URL) async throws -> AudioInfo {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw LaochenError(.videoUnreadable, "Audio file not found: \(url.path)")
        }
        let asset = AVURLAsset(url: url)
        do {
            let duration = try await asset.load(.duration).seconds
            guard duration.isFinite, duration > 0 else {
                throw LaochenError(.videoUnreadable, "The audio file has no duration: \(url.lastPathComponent)")
            }
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            guard !audioTracks.isEmpty else {
                throw LaochenError(.videoUnreadable, "\(url.lastPathComponent) has no audio track.")
            }
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            return AudioInfo(duration: duration, hasVideo: !videoTracks.isEmpty)
        } catch let e as LaochenError {
            throw e
        } catch {
            throw LaochenError(.videoUnreadable, "Could not read \(url.lastPathComponent) as audio: \(error.localizedDescription)")
        }
    }
}
