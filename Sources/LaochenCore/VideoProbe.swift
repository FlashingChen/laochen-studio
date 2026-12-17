import AVFoundation
import Foundation

public struct VideoInfo: Equatable, Sendable {
    public var duration: Double
    public var size: [Int]?
    public var fps: Double?
}

/// Reads basic facts about a video file with AVFoundation.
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
            if let track = try await asset.loadTracks(withMediaType: .video).first {
                let natural = try await track.load(.naturalSize)
                let transform = try await track.load(.preferredTransform)
                let rect = CGRect(origin: .zero, size: natural).applying(transform)
                size = [Int(abs(rect.width).rounded()), Int(abs(rect.height).rounded())]
                let rate = try await track.load(.nominalFrameRate)
                fps = rate > 0 ? Double(rate) : nil
            }
            return VideoInfo(duration: duration, size: size, fps: fps)
        } catch let e as LaochenError {
            throw e
        } catch {
            throw LaochenError(.videoUnreadable, "Could not read \(url.lastPathComponent) as a video: \(error.localizedDescription)")
        }
    }
}
