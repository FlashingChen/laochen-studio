import AVFoundation
import Foundation
import LaochenCore

/// The audio of an export: `mic.wav` and `system.wav` laid onto the timeline through an AVMutableComposition,
/// with per-track gain (dB) and mute from `project.audio`. Cut ranges are simply absent from the timeline.
///
/// Speed: a clip played at up to `maxStretchSpeed` has its audio time-stretched with pitch preserved
/// (`scaleTimeRange` + the reader's spectral time-pitch algorithm). Faster clips (idle compression is 8x by
/// default) are silent: stretched speech at that rate is noise, not information.
final class ExportAudio: @unchecked Sendable {
    static let sampleRate = 48_000.0
    static let maxStretchSpeed = 2.0

    let reader: AVAssetReader
    let output: AVAssetReaderAudioMixOutput
    let duration: Double
    let note: String?

    init(reader: AVAssetReader, output: AVAssetReaderAudioMixOutput, duration: Double, note: String?) {
        self.reader = reader
        self.output = output
        self.duration = duration
        self.note = note
    }

    /// Nil when the project has no audible track in this range.
    static func prepare(project: Project, packageURL: URL, range: ClosedRange<Double>) async throws -> ExportAudio? {
        let duration = range.upperBound - range.lowerBound
        let spans = project.timeMap.spans(forTimeline: range.lowerBound, range.upperBound)
        let composition = AVMutableComposition()
        let mix = AVMutableAudioMix()
        var params: [AVMutableAudioMixInputParameters] = []
        var tracks: [AVAssetTrack] = []
        var skippedFast = false
        let scale: CMTimeScale = 600_000

        let candidates: [(FileSource?, AudioTrackSettings)] = [(project.sources.mic, project.audio.mic), (project.sources.system, project.audio.system)]
        for (source, settings) in candidates {
            guard let file = source?.file, !settings.muted else { continue }
            let url = packageURL.appendingPathComponent(file)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let asset = AVURLAsset(url: url)
            guard let sourceTrack = try? await asset.loadTracks(withMediaType: .audio).first,
                  let comp = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            let assetDuration = (try? await asset.load(.duration).seconds) ?? 0
            for span in spans {
                let at = CMTime(seconds: span.timelineStart - range.lowerBound, preferredTimescale: scale)
                let timelineLength = CMTime(seconds: span.timelineEnd - span.timelineStart, preferredTimescale: scale)
                let srcStart = span.sourceStart, srcEnd = min(span.sourceEnd, assetDuration)
                if span.speed > maxStretchSpeed + 1e-9 || srcEnd - srcStart <= 0.001 {
                    if span.speed > maxStretchSpeed + 1e-9 { skippedFast = true }
                    comp.insertEmptyTimeRange(CMTimeRange(start: at, duration: timelineLength))
                    continue
                }
                let srcRange = CMTimeRange(start: CMTime(seconds: srcStart, preferredTimescale: scale),
                                           duration: CMTime(seconds: srcEnd - srcStart, preferredTimescale: scale))
                do { try comp.insertTimeRange(srcRange, of: sourceTrack, at: at) } catch {
                    throw LaochenError(.exportFailed, "Cannot place \(file) on the timeline: \(error.localizedDescription)")
                }
                if abs(span.speed - 1) > 1e-9 {
                    comp.scaleTimeRange(CMTimeRange(start: at, duration: srcRange.duration),
                                        toDuration: CMTime(seconds: (srcEnd - srcStart) / span.speed, preferredTimescale: scale))
                }
            }
            let p = AVMutableAudioMixInputParameters(track: comp)
            p.setVolume(Float(pow(10.0, settings.gain / 20.0)), at: .zero)
            params.append(p)
            tracks.append(comp)
        }
        guard !tracks.isEmpty else { return nil }
        mix.inputParameters = params

        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: composition) } catch {
            throw LaochenError(.exportFailed, "Cannot read the audio: \(error.localizedDescription)")
        }
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.audioMix = mix
        output.audioTimePitchAlgorithm = .spectral
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw LaochenError(.exportFailed, "Cannot decode the audio tracks.") }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: duration, preferredTimescale: scale))
        guard reader.startReading() else {
            throw LaochenError(.exportFailed, "Cannot decode the audio: \(reader.error?.localizedDescription ?? "unknown error")")
        }
        let note = skippedFast ? "Audio is silent in clips faster than \(Int(maxStretchSpeed))x." : nil
        return ExportAudio(reader: reader, output: output, duration: duration, note: note)
    }

    /// Feeds the writer input until the reader is done, filling gaps (empty ranges) and the tail with silence
    /// so the audio is exactly `duration` long. Blocks; run it on its own thread.
    static func pump(_ audio: ExportAudio, into input: AVAssetWriterInput, writer: AVAssetWriter, cancel: CancellationFlag) {
        var expected = 0  // frames written so far
        let total = Int((audio.duration * sampleRate).rounded())
        var format: CMAudioFormatDescription?
        var asbd = AudioStreamBasicDescription(mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
                                               mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                               mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
                                               mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
                                       magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        guard let format else { input.markAsFinished(); return }

        func waitReady() -> Bool {
            while !input.isReadyForMoreMediaData {
                if cancel.isCancelled || writer.status == .failed || writer.status == .cancelled { return false }
                usleep(500)
            }
            return !cancel.isCancelled
        }
        func writeSilence(frames: Int) -> Bool {
            var left = frames
            while left > 0 {
                let n = min(left, 48_000)
                guard waitReady(), let sb = silence(frames: n, at: expected, format: format), input.append(sb) else { return false }
                expected += n
                left -= n
            }
            return true
        }

        while let sb = audio.output.copyNextSampleBuffer() {
            let count = CMSampleBufferGetNumSamples(sb)
            let start = Int((CMSampleBufferGetPresentationTimeStamp(sb).seconds * sampleRate).rounded())
            if start > expected + 4, !writeSilence(frames: start - expected) { return finish(input, cancel) }
            guard count > 0 else { continue }
            if start >= total { break }      // time-stretching can run past the requested end
            var end = start + count
            if end <= expected { continue }  // overlap, already covered
            guard waitReady() else { return finish(input, cancel) }
            var out = sb
            if end > total {
                var trimmed: CMSampleBuffer?
                CMSampleBufferCopySampleBufferForRange(allocator: kCFAllocatorDefault, sampleBuffer: sb,
                                                       sampleRange: CFRange(location: 0, length: total - start), sampleBufferOut: &trimmed)
                if let trimmed { out = trimmed; end = total }
            }
            if start < expected {
                // Re-time a slightly overlapping buffer so timestamps stay monotonic.
                var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: Int32(sampleRate)),
                                                presentationTimeStamp: CMTime(value: Int64(expected), timescale: Int32(sampleRate)),
                                                decodeTimeStamp: .invalid)
                var copy: CMSampleBuffer?
                CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sb, sampleTimingEntryCount: 1,
                                                      sampleTimingArray: &timing, sampleBufferOut: &copy)
                if let copy { out = copy }
            }
            guard input.append(out) else { return finish(input, cancel) }
            expected = end
        }
        if expected < total { _ = writeSilence(frames: total - expected) }
        finish(input, cancel)
    }

    private static func finish(_ input: AVAssetWriterInput, _ cancel: CancellationFlag) {
        input.markAsFinished()
    }

    private static func silence(frames: Int, at start: Int, format: CMAudioFormatDescription) -> CMSampleBuffer? {
        let bytes = frames * 8
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                 blockBufferOut: &block) == noErr, let block else { return nil }
        CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: frames,
            presentationTimeStamp: CMTime(value: Int64(start), timescale: Int32(sampleRate)), packetDescriptions: nil,
            sampleBufferOut: &sample)
        return sample
    }
}
