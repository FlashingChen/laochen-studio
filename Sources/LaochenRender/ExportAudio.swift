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

        let candidates: [(TrackKind, FileSource?, AudioTrackSettings)] = [
            (.mic, project.sources.mic, project.audio.mic),
            (.system, project.sources.system, project.audio.system),
        ]
        for (trackKind, baseSource, settings) in candidates {
            guard !settings.muted else { continue }
            let overrides = project.trackOverrides[trackKind]
            guard baseSource != nil || !overrides.isEmpty else { continue }

            // Break each timeline span at override boundaries so every sub-span maps to a single audio source.
            struct SubSpan {
                var timelineStart: Double
                var timelineEnd: Double
                var sourceStart: Double
                var sourceEnd: Double
                var clipSpeed: Double
                var override: TrackOverride?
            }
            var subSpans: [SubSpan] = []
            for span in spans {
                var breaks: [Double] = [span.sourceStart, span.sourceEnd]
                for ov in overrides {
                    if ov.start > span.sourceStart + 1e-6 && ov.start < span.sourceEnd - 1e-6 { breaks.append(ov.start) }
                    if ov.end > span.sourceStart + 1e-6 && ov.end < span.sourceEnd - 1e-6 { breaks.append(ov.end) }
                }
                breaks.sort()
                for (a, b) in zip(breaks, breaks.dropFirst()) where b - a > 1e-6 {
                    let mid = (a + b) * 0.5
                    let ov = overrides.first { mid >= $0.start - 1e-9 && mid < $0.end - 1e-9 }
                    let tlStart = span.timelineStart + (a - span.sourceStart) / span.speed
                    let tlEnd = span.timelineStart + (b - span.sourceStart) / span.speed
                    subSpans.append(SubSpan(timelineStart: tlStart, timelineEnd: tlEnd, sourceStart: a, sourceEnd: b,
                                            clipSpeed: span.speed, override: ov))
                }
            }

            guard let comp = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            var loadedAssets: [String: (asset: AVURLAsset, track: AVAssetTrack, duration: Double)] = [:]
            func loadAudioTrack(file: String) async -> (asset: AVURLAsset, track: AVAssetTrack, duration: Double)? {
                if let cached = loadedAssets[file] { return cached }
                let url = packageURL.appendingPathComponent(file)
                guard FileManager.default.fileExists(atPath: url.path) else { return nil }
                let asset = AVURLAsset(url: url)
                guard let track = try? await asset.loadTracks(withMediaType: .audio).first else { return nil }
                let dur = (try? await asset.load(.duration).seconds) ?? 0
                let entry = (asset, track, dur)
                loadedAssets[file] = entry
                return entry
            }

            var placedAny = false
            for sub in subSpans {
                let at = CMTime(seconds: sub.timelineStart - range.lowerBound, preferredTimescale: scale)
                let timelineLen = sub.timelineEnd - sub.timelineStart
                let timelineDuration = CMTime(seconds: timelineLen, preferredTimescale: scale)

                if let ov = sub.override, let assetMeta = project.mediaAsset(id: ov.assetId) {
                    let effectiveSpeed = sub.clipSpeed * ov.effectiveSpeed
                    if effectiveSpeed > maxStretchSpeed + 1e-9 {
                        skippedFast = true
                        comp.insertEmptyTimeRange(CMTimeRange(start: at, duration: timelineDuration))
                        continue
                    }
                    guard let entry = await loadAudioTrack(file: assetMeta.file) else {
                        comp.insertEmptyTimeRange(CMTimeRange(start: at, duration: timelineDuration))
                        continue
                    }
                    let mappedStart = ov.assetTime(atSourceTime: sub.sourceStart)
                    let mappedEnd = ov.assetTime(atSourceTime: sub.sourceEnd)
                    let aStart: Double
                    let aEnd: Double
                    let subSlotDur = sub.sourceEnd - sub.sourceStart
                    switch (mappedStart, mappedEnd) {
                    case (.sample(let s, _, false), .sample(let e, _, false)):
                        aStart = s
                        aEnd = min(e, entry.duration)
                    case (.sample(let s, _, false), .sample(let e, _, true)):
                        aStart = s
                        aEnd = min(e, entry.duration)
                    case (.sample(let s, _, false), .ended):
                        aStart = s
                        aEnd = min(ov.sourceEnd, entry.duration)
                    default:
                        comp.insertEmptyTimeRange(CMTimeRange(start: at, duration: timelineDuration))
                        continue
                    }
                    let audioLen = aEnd - aStart
                    guard audioLen > 0.001 else {
                        comp.insertEmptyTimeRange(CMTimeRange(start: at, duration: timelineDuration))
                        continue
                    }
                    let srcRange = CMTimeRange(start: CMTime(seconds: aStart, preferredTimescale: scale),
                                               duration: CMTime(seconds: audioLen, preferredTimescale: scale))
                    do { try comp.insertTimeRange(srcRange, of: entry.track, at: at) } catch {
                        throw LaochenError(.exportFailed, "Cannot place \(assetMeta.file) on the timeline: \(error.localizedDescription)")
                    }
                    placedAny = true
                    let targetAudioTL = (ov.fit == .speed) ? timelineLen : min(timelineLen, audioLen / max(sub.clipSpeed, 1e-9))
                    if abs(targetAudioTL - audioLen) > 1e-4 {
                        comp.scaleTimeRange(CMTimeRange(start: at, duration: srcRange.duration),
                                            toDuration: CMTime(seconds: targetAudioTL, preferredTimescale: scale))
                    }
                    if targetAudioTL < timelineLen - 0.001 && subSlotDur > 0 {
                        let tailAt = CMTime(seconds: (sub.timelineStart - range.lowerBound) + targetAudioTL, preferredTimescale: scale)
                        let tailDur = CMTime(seconds: timelineLen - targetAudioTL, preferredTimescale: scale)
                        comp.insertEmptyTimeRange(CMTimeRange(start: tailAt, duration: tailDur))
                    }
                } else if let file = baseSource?.file, let entry = await loadAudioTrack(file: file) {
                    let srcStart = sub.sourceStart, srcEnd = min(sub.sourceEnd, entry.duration)
                    if sub.clipSpeed > maxStretchSpeed + 1e-9 || srcEnd - srcStart <= 0.001 {
                        if sub.clipSpeed > maxStretchSpeed + 1e-9 { skippedFast = true }
                        comp.insertEmptyTimeRange(CMTimeRange(start: at, duration: timelineDuration))
                        continue
                    }
                    let srcRange = CMTimeRange(start: CMTime(seconds: srcStart, preferredTimescale: scale),
                                               duration: CMTime(seconds: srcEnd - srcStart, preferredTimescale: scale))
                    do { try comp.insertTimeRange(srcRange, of: entry.track, at: at) } catch {
                        throw LaochenError(.exportFailed, "Cannot place \(file) on the timeline: \(error.localizedDescription)")
                    }
                    placedAny = true
                    if abs(sub.clipSpeed - 1) > 1e-9 {
                        comp.scaleTimeRange(CMTimeRange(start: at, duration: srcRange.duration),
                                            toDuration: CMTime(seconds: (srcEnd - srcStart) / sub.clipSpeed, preferredTimescale: scale))
                    }
                } else {
                    comp.insertEmptyTimeRange(CMTimeRange(start: at, duration: timelineDuration))
                }
            }
            if !placedAny {
                composition.removeTrack(comp)
                continue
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
