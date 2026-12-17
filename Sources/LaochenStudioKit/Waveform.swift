import AVFoundation
import Foundation

/// Peak amplitudes of an audio file, `bucketsPerSecond` buckets per second of source time.
struct WaveformPeaks: Sendable, Equatable {
    static let bucketsPerSecond = 100.0
    var peaks: [Float]

    /// Largest peak over a source-time range (0 when the range is outside the file).
    func peak(from a: Double, to b: Double) -> Float {
        guard !peaks.isEmpty else { return 0 }
        let lo = max(0, Int((a * Self.bucketsPerSecond).rounded(.down)))
        let hi = min(peaks.count - 1, max(lo, Int((b * Self.bucketsPerSecond).rounded(.up)) - 1))
        guard lo <= hi else { return 0 }
        var m: Float = 0
        for i in lo...hi { m = max(m, peaks[i]) }
        return m
    }

    /// Buckets samples (interleaved or mono) into peaks. Pure; used by the file reader and tests.
    static func compute(samples: [Float], channels: Int, sampleRate: Double) -> WaveformPeaks {
        let frames = samples.count / max(channels, 1)
        let per = max(1, Int(sampleRate / bucketsPerSecond))
        var out: [Float] = []
        out.reserveCapacity(frames / per + 1)
        var i = 0
        while i < frames {
            var m: Float = 0
            let end = min(frames, i + per)
            for f in i..<end { for c in 0..<channels { m = max(m, abs(samples[f * channels + c])) } }
            out.append(m)
            i = end
        }
        return WaveformPeaks(peaks: out)
    }
}

/// Computes each file's peaks once and keeps them: in memory, and on disk under Caches keyed by path, size and
/// modification date. Source audio is never modified, so a cache entry stays valid until the file changes.
actor WaveformCache {
    static let shared = WaveformCache()
    private var memory: [String: WaveformPeaks] = [:]
    private var inFlight: [String: Task<WaveformPeaks?, Never>] = [:]

    func peaks(for url: URL) async -> WaveformPeaks? {
        guard let key = Self.cacheKey(url) else { return nil }
        if let hit = memory[key] { return hit }
        if let task = inFlight[key] { return await task.value }
        let task = Task.detached(priority: .utility) { () -> WaveformPeaks? in
            if let disk = Self.readDisk(key) { return disk }
            guard let computed = Self.read(url: url) else { return nil }
            Self.writeDisk(key, computed)
            return computed
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        if let result { memory[key] = result }
        return result
    }

    // MARK: Reading

    static func read(url: URL) -> WaveformPeaks? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let channels = Int(format.channelCount)
        let per = max(1, Int(format.sampleRate / WaveformPeaks.bucketsPerSecond))
        let chunk = AVAudioFrameCount(per * 400)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return nil }
        var out: [Float] = []
        while file.framePosition < file.length {
            do { try file.read(into: buffer, frameCount: chunk) } catch { break }
            let n = Int(buffer.frameLength)
            if n == 0 { break }
            guard let data = buffer.floatChannelData else { return nil }
            var i = 0
            while i < n {
                var m: Float = 0
                let end = min(n, i + per)
                for c in 0..<channels {
                    let p = data[c]
                    for f in i..<end { m = max(m, abs(p[f])) }
                }
                out.append(m)
                i = end
            }
        }
        return WaveformPeaks(peaks: out)
    }

    // MARK: Disk cache

    private static func cacheKey(_ url: URL) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber, let date = attrs[.modificationDate] as? Date else { return nil }
        let raw = "\(url.standardizedFileURL.path)|\(size)|\(Int(date.timeIntervalSince1970))"
        var h: UInt64 = 0xcbf29ce484222325
        for b in raw.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    private static var cacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LaochenStudio/waveforms", isDirectory: true)
    }

    private static func readDisk(_ key: String) -> WaveformPeaks? {
        guard let data = try? Data(contentsOf: cacheDirectory.appendingPathComponent(key + ".peaks")), data.count % 4 == 0 else { return nil }
        let floats = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        return WaveformPeaks(peaks: floats)
    }

    private static func writeDisk(_ key: String, _ w: WaveformPeaks) {
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        let data = w.peaks.withUnsafeBufferPointer { Data(buffer: $0) }
        try? data.write(to: cacheDirectory.appendingPathComponent(key + ".peaks"), options: .atomic)
    }
}
