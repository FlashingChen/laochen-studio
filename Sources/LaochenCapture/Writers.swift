import AVFoundation
import CoreMedia
import Foundation
import LaochenCore

// MARK: - Video

/// Writes the screen video with AVAssetWriter. Frames are re-stamped onto the recording clock, so the
/// movie starts at zero and paused stretches leave no hole.
final class ScreenFileWriter: @unchecked Sendable {
    static let timescale: CMTimeScale = 600_000

    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private var started = false
    private(set) var frames = 0
    private(set) var dropped = 0
    let codecName: String
    private let fileName: String

    init(url: URL, size: CGSize, codec requested: String, fps: Int) throws {
        writer = try AVAssetWriter(url: url, fileType: .mov)
        fileName = url.lastPathComponent
        let pixels = size.width * size.height
        let bitrate = Int(min(max(pixels * Double(fps) * 0.1, 8_000_000), 100_000_000))
        func settings(_ codec: AVVideoCodecType) -> [String: Any] {
            [
                AVVideoCodecKey: codec,
                AVVideoWidthKey: Int(size.width),
                AVVideoHeightKey: Int(size.height),
                AVVideoColorPropertiesKey: [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
                ],
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: bitrate,
                    AVVideoExpectedSourceFrameRateKey: fps,
                    AVVideoMaxKeyFrameIntervalDurationKey: 2,
                    AVVideoAllowFrameReorderingKey: false,
                ] as [String: Any],
            ]
        }
        var codec: AVVideoCodecType = requested == "h264" ? .h264 : .hevc
        if !writer.canApply(outputSettings: settings(codec), forMediaType: .video) { codec = .h264 }
        codecName = codec == .hevc ? "hevc" : "h264"
        input = AVAssetWriterInput(mediaType: .video, outputSettings: settings(codec))
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else {
            throw LaochenError(.captureFailed, "The video writer rejected the video settings (\(Int(size.width))x\(Int(size.height)) \(codecName)).")
        }
        writer.add(input)
        guard writer.startWriting() else {
            throw LaochenError(.captureFailed, "Could not start writing \(url.lastPathComponent): \(writer.error?.localizedDescription ?? "unknown error").")
        }
    }

    var error: Error? { writer.error }

    /// Appends one frame at `time` seconds on the recording clock.
    func append(_ sample: CMSampleBuffer, at time: Double) {
        guard writer.status == .writing else { return }
        if !started {
            writer.startSession(atSourceTime: .zero)
            started = true
        }
        guard input.isReadyForMoreMediaData else { dropped += 1; return }
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMTime(seconds: max(0, time), preferredTimescale: Self.timescale),
                                        decodeTimeStamp: .invalid)
        var retimed: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sample,
                                                           sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                                           sampleBufferOut: &retimed)
        guard status == noErr, let retimed else { dropped += 1; return }
        if input.append(retimed) { frames += 1 } else { dropped += 1 }
    }

    /// Closes the file. The last frame is held until `duration`, so a still screen keeps its full length.
    func finish(duration: Double) async throws {
        guard writer.status == .writing else {
            throw LaochenError(.captureFailed, "Writing \(fileName) failed: \(writer.error?.localizedDescription ?? "writer stopped early").")
        }
        input.markAsFinished()
        if started { writer.endSession(atSourceTime: CMTime(seconds: duration, preferredTimescale: Self.timescale)) }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            writer.finishWriting { c.resume() }
        }
        guard writer.status == .completed else {
            throw LaochenError(.captureFailed, "Writing \(fileName) failed: \(writer.error?.localizedDescription ?? "unknown error").")
        }
    }

    func cancel() { writer.cancelWriting() }
}

// MARK: - Audio

/// Writes one audio track as a WAV file that starts at recording time zero and has no holes:
/// silence is inserted where samples are missing and overlapping samples are dropped.
final class WavTrackWriter: @unchecked Sendable {
    private let url: URL
    private var file: AVAudioFile?
    private var planner: AudioGapPlanner?
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?
    private(set) var failure: String?
    private(set) var sampleRate: Double = 0

    init(url: URL) { self.url = url }

    var hasData: Bool { file != nil }

    /// `start` is the buffer's first sample on the recording clock, in seconds.
    func append(_ sample: CMSampleBuffer, start: Double) {
        guard failure == nil else { return }
        let frames = CMSampleBufferGetNumSamples(sample)
        guard frames > 0, let desc = CMSampleBufferGetFormatDescription(sample) else { return }
        let format = AVAudioFormat(cmAudioFormatDescription: desc)
        do {
            if file == nil { try open(for: format) }
            guard let file, var planner else { return }
            guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
            pcm.frameLength = AVAudioFrameCount(frames)
            let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames),
                                                                      into: pcm.mutableAudioBufferList)
            guard status == noErr else { return }
            let step = planner.plan(start: start, frames: frames)
            if step.silenceFrames > 0 { try writeSilence(step.silenceFrames, to: file, planner: &planner) }
            if step.skipFrames < frames {
                let usable = step.skipFrames == 0 ? pcm : Self.slice(pcm, from: step.skipFrames)
                if let usable, let out = try convert(usable, to: file.processingFormat, from: format) {
                    try file.write(from: out)
                    planner.didWrite(Int(out.frameLength))
                }
            }
            self.planner = planner
        } catch {
            failure = error.localizedDescription
        }
    }

    /// Appends an AVAudioEngine tap buffer on the shared host clock (camera-only recording path).
    func append(_ pcm: AVAudioPCMBuffer, start: Double) {
        guard failure == nil, pcm.frameLength > 0 else { return }
        let format = pcm.format
        do {
            if file == nil { try open(for: format) }
            guard let file, var planner else { return }
            let frames = Int(pcm.frameLength)
            let step = planner.plan(start: start, frames: frames)
            if step.silenceFrames > 0 { try writeSilence(step.silenceFrames, to: file, planner: &planner) }
            if step.skipFrames < frames {
                let usable = step.skipFrames == 0 ? pcm : Self.slice(pcm, from: step.skipFrames)
                if let usable, let out = try convert(usable, to: file.processingFormat, from: format) {
                    try file.write(from: out)
                    planner.didWrite(Int(out.frameLength))
                }
            }
            self.planner = planner
        } catch { failure = error.localizedDescription }
    }

    /// Pads with silence to `duration` and closes the file. Returns false when no audio ever arrived.
    func finish(duration: Double) -> Bool {
        defer { file = nil }
        guard let file, var planner else { return false }
        let tail = planner.tailFrames(duration: duration)
        if tail > 0 { try? writeSilence(tail, to: file, planner: &planner) }
        return true
    }

    private func open(for format: AVAudioFormat) throws {
        let channels = Int(min(format.channelCount, 2))
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        planner = AudioGapPlanner(sampleRate: format.sampleRate)
        sampleRate = format.sampleRate
        sourceFormat = format
    }

    private func writeSilence(_ count: Int, to file: AVAudioFile, planner: inout AudioGapPlanner) throws {
        let format = file.processingFormat
        let chunk = Int(format.sampleRate)
        var remaining = count
        while remaining > 0 {
            let n = min(remaining, chunk)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else { return }
            buffer.frameLength = AVAudioFrameCount(n)
            if let data = buffer.floatChannelData {
                for c in 0..<Int(format.channelCount) { data[c].update(repeating: 0, count: n) }
            }
            try file.write(from: buffer)
            planner.didWrite(n)
            remaining -= n
        }
    }

    private func convert(_ buffer: AVAudioPCMBuffer, to target: AVAudioFormat, from source: AVAudioFormat) throws -> AVAudioPCMBuffer? {
        if source == target { return buffer }
        if converter == nil || converter?.inputFormat != source { converter = AVAudioConverter(from: source, to: target) }
        guard let converter,
              let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: buffer.frameLength) else { return nil }
        final class Once: @unchecked Sendable { var done = false }
        let once = Once()
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if once.done { status.pointee = .noDataNow; return nil }
            once.done = true
            status.pointee = .haveData
            return buffer
        }
        if let error { throw error }
        return out
    }

    private static func slice(_ buffer: AVAudioPCMBuffer, from offset: Int) -> AVAudioPCMBuffer? {
        let remaining = Int(buffer.frameLength) - offset
        guard remaining > 0,
              let out = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: AVAudioFrameCount(remaining)) else { return nil }
        out.frameLength = AVAudioFrameCount(remaining)
        let stride = buffer.stride // samples per frame within one channel pointer: channels if interleaved, else 1
        let pointers = buffer.format.isInterleaved ? 1 : Int(buffer.format.channelCount)
        if let src = buffer.floatChannelData, let dst = out.floatChannelData {
            for c in 0..<pointers { dst[c].update(from: src[c] + offset * stride, count: remaining * stride) }
            return out
        }
        if let src = buffer.int16ChannelData, let dst = out.int16ChannelData {
            for c in 0..<pointers { dst[c].update(from: src[c] + offset * stride, count: remaining * stride) }
            return out
        }
        return nil
    }
}
