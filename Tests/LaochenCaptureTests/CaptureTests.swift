import AVFoundation
import CoreMedia
import CoreVideo
import XCTest
import LaochenCore
@testable import LaochenCapture

// These tests need no macOS permission: they feed synthetic frames and audio through the same writers a
// real recording uses.

final class RecordingClockTests: XCTestCase {
    func testOriginAndPauseRemoval() {
        let clock = RecordingClock()
        XCTAssertNil(clock.relative(100))
        clock.setOrigin(100)
        XCTAssertEqual(clock.relative(101.5), 1.5)
        XCTAssertEqual(clock.relative(99.9)!, -0.1, accuracy: 1e-9, "before the origin is negative")

        clock.pause(at: 103)
        XCTAssertTrue(clock.isPaused)
        XCTAssertNil(clock.relative(104), "paused")
        clock.resume(at: 108)
        XCTAssertNil(clock.relative(105), "inside the closed pause")
        XCTAssertEqual(clock.relative(102)!, 2, accuracy: 1e-9)
        XCTAssertEqual(clock.relative(108)!, 3, accuracy: 1e-9, "5 s pause removed")
        XCTAssertEqual(clock.relative(110)!, 5, accuracy: 1e-9)
        XCTAssertEqual(clock.duration(stoppingAt: 112), 7, accuracy: 1e-9)
    }

    func testDurationWhileStillPaused() {
        let clock = RecordingClock()
        clock.setOrigin(10)
        clock.pause(at: 14)
        XCTAssertEqual(clock.duration(stoppingAt: 20), 4, accuracy: 1e-9)
    }
}

final class WriterTests: XCTestCase {
    private func videoSample(size: CGSize, shade: UInt8) throws -> CMSampleBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:]]
        CVPixelBufferCreate(kCFAllocatorDefault, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA,
                            attrs as CFDictionary, &pixelBuffer)
        let buffer = try XCTUnwrap(pixelBuffer)
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            memset(base, Int32(shade), CVPixelBufferGetDataSize(buffer))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer,
                                                 formatDescription: try XCTUnwrap(format), sampleTiming: &timing,
                                                 sampleBufferOut: &sample)
        return try XCTUnwrap(sample)
    }

    private func audioSample(frames: Int, rate: Double = 48_000, value: Float = 0.25) throws -> CMSampleBuffer {
        var asbd = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
                                               mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                               mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                                               mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
                                       magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        let data = [Float](repeating: value, count: frames)
        var block: CMBlockBuffer?
        let bytes = frames * 4
        CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes,
                                           blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                           dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        let b = try XCTUnwrap(block)
        data.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: b, offsetIntoDestination: 0, dataLength: bytes) }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: kCFAllocatorDefault, dataBuffer: b,
                                                             formatDescription: try XCTUnwrap(format), sampleCount: frames,
                                                             presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &sample)
        return try XCTUnwrap(sample)
    }

    func testScreenWriterProducesHEVCMovieOfTheRecordedLength() async throws {
        let dir = try makeTempDirectory()
        let url = dir.appendingPathComponent("screen.mov")
        let size = CGSize(width: 640, height: 360)
        let writer = try ScreenFileWriter(url: url, size: size, codec: "hevc", fps: 30)
        for i in 0..<30 {
            writer.append(try videoSample(size: size, shade: UInt8(i * 8)), at: Double(i) / 30)
            try await Task.sleep(for: .milliseconds(20)) // real frames arrive in real time; do not outrun the encoder
        }
        try await writer.finish(duration: 3.0)
        XCTAssertEqual(writer.frames, 30)

        let info = try await VideoProbe.probe(url)
        XCTAssertEqual(info.size, [640, 360])
        XCTAssertEqual(info.duration, 3.0, accuracy: 0.1, "the last frame is held until the end of the recording")
        let tracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let descriptions = try await track.load(.formatDescriptions)
        XCTAssertEqual(CMFormatDescriptionGetMediaSubType(descriptions[0]), kCMVideoCodecType_HEVC)
    }

    func testScreenWriterH264() async throws {
        let url = try makeTempDirectory().appendingPathComponent("screen.mov")
        let writer = try ScreenFileWriter(url: url, size: CGSize(width: 320, height: 180), codec: "h264", fps: 30)
        XCTAssertEqual(writer.codecName, "h264")
        for i in 0..<10 {
            writer.append(try videoSample(size: CGSize(width: 320, height: 180), shade: 100), at: Double(i) / 30)
            try await Task.sleep(for: .milliseconds(20))
        }
        try await writer.finish(duration: 1.0)
        let info = try await VideoProbe.probe(url)
        XCTAssertEqual(info.duration, 1.0, accuracy: 0.1)
    }

    func testWavWriterAlignsLateStartFillsGapsAndPadsTheTail() throws {
        let url = try makeTempDirectory().appendingPathComponent("mic.wav")
        let writer = WavTrackWriter(url: url)
        // Audio starts 0.5 s late, then 0.25 s is missing before the second buffer.
        writer.append(try audioSample(frames: 24_000), start: 0.5)   // 0.5 ... 1.0
        writer.append(try audioSample(frames: 24_000), start: 1.25)  // 1.25 ... 1.75 (gap 1.0 ... 1.25)
        XCTAssertTrue(writer.finish(duration: 3.0))                  // tail pad to 3.0

        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.processingFormat.sampleRate, 48_000)
        XCTAssertEqual(Double(file.length) / 48_000, 3.0, accuracy: 0.001)

        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        XCTAssertEqual(samples[12_000], 0, "leading silence at 0.25 s")
        XCTAssertEqual(samples[36_000], 0.25, accuracy: 1e-6, "audio at 0.75 s")
        XCTAssertEqual(samples[54_000], 0, "gap at 1.125 s")
        XCTAssertEqual(samples[72_000], 0.25, accuracy: 1e-6, "audio at 1.5 s")
        XCTAssertEqual(samples[120_000], 0, "tail silence at 2.5 s")
    }

    func testWavWriterDropsAudioBeforeTimeZero() throws {
        let url = try makeTempDirectory().appendingPathComponent("system.wav")
        let writer = WavTrackWriter(url: url)
        writer.append(try audioSample(frames: 48_000), start: -0.5) // half is before the first video frame
        XCTAssertTrue(writer.finish(duration: 1.0))
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(Double(file.length) / 48_000, 1.0, accuracy: 0.001)
    }

    func testWavWriterWithNoAudioWritesNothing() throws {
        let url = try makeTempDirectory().appendingPathComponent("none.wav")
        XCTAssertFalse(WavTrackWriter(url: url).finish(duration: 1))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}

final class CursorLogTests: XCTestCase {
    func testMapsHostTimeToVideoTimeAndRemovesPausedEvents() {
        let clock = RecordingClock()
        clock.setOrigin(100)
        let log = CursorLog()
        log.append(.move(t: 0, nx: 0.1, ny: 0.1), at: 99.0)     // before the first frame: becomes the start point
        log.append(.move(t: 0, nx: 0.2, ny: 0.2), at: 99.5)     // latest of those wins
        log.append(.click(t: 0, nx: 0.3, ny: 0.3), at: 101.0)
        clock.pause(at: 102)
        log.append(.move(t: 0, nx: 0.4, ny: 0.4), at: 103.0)    // paused: dropped
        clock.resume(at: 104)
        log.append(.key(t: 0), at: 105.0)                       // 1 s after resume -> t = 3
        log.append(.move(t: 0, nx: 0.9, ny: 0.9), at: 500)      // after the end: dropped
        let events = log.events(clock: clock, duration: 10)
        XCTAssertEqual(events.map(\.type), [.move, .click, .key])
        XCTAssertEqual(events[0].t, 0)
        XCTAssertEqual(events[0].nx, 0.2)
        XCTAssertEqual(events[1].t, 1.0, accuracy: 1e-9)
        XCTAssertEqual(events[2].t, 3.0, accuracy: 1e-9)
    }

    func testSpecialKeysAreNavigationOnly() {
        XCTAssertEqual(CursorRecorder.specialKey(36), "return")
        XCTAssertEqual(CursorRecorder.specialKey(126), "up")
        XCTAssertEqual(CursorRecorder.specialKey(51), "delete")
        XCTAssertNil(CursorRecorder.specialKey(0), "the A key is just 'a key'")
        XCTAssertNil(CursorRecorder.specialKey(49), "space is typed text, not recorded as special")
    }
}

final class TargetOrderingTests: XCTestCase {
    func testSortFrontToBackPreservesZOrder() {
        let a = WindowTarget(id: 10, title: "Alpha", app: "AAA", bundleId: nil, pid: nil, frame: [0, 0, 100, 100], onScreen: true, display: 1)
        let b = WindowTarget(id: 20, title: "Zeta", app: "ZZZ", bundleId: nil, pid: nil, frame: [0, 0, 100, 100], onScreen: true, display: 1)
        let c = WindowTarget(id: 30, title: "Beta", app: "BBB", bundleId: nil, pid: nil, frame: [0, 0, 100, 100], onScreen: true, display: 1)
        let unknown1 = WindowTarget(id: 40, title: "Two", app: "MMM", bundleId: nil, pid: nil, frame: [0, 0, 100, 100], onScreen: true, display: 1)
        let unknown2 = WindowTarget(id: 50, title: "One", app: "CCC", bundleId: nil, pid: nil, frame: [0, 0, 100, 100], onScreen: true, display: 1)

        let sorted = CaptureTargets.sortFrontToBack([a, unknown1, b, c, unknown2], zOrder: [20: 0, 30: 1, 10: 2])
        XCTAssertEqual(sorted.map(\.id), [20, 30, 10, 50, 40])
    }
}

extension XCTestCase {
    func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("laochen-capture-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}

final class OwnWindowClickTests: XCTestCase {
    func testOnlyClicksDeliveredToOwnWindowAreFiltered() {
        func window(_ pid: Int32, _ rect: CGRect, layer: Int = 0) -> [String: Any] {
            [kCGWindowOwnerPID as String: pid, kCGWindowBounds as String: rect.dictionaryRepresentation,
             kCGWindowLayer as String: layer, kCGWindowAlpha as String: 1.0]
        }
        let own = window(10, CGRect(x: 100, y: 100, width: 100, height: 100), layer: 3)
        let other = window(20, CGRect(x: 0, y: 0, width: 300, height: 300))
        XCTAssertTrue(CursorRecorder.isOwnWindowClick(at: CGPoint(x: 120, y: 120), windows: [own, other], ownPID: 10))
        XCTAssertFalse(CursorRecorder.isOwnWindowClick(at: CGPoint(x: 20, y: 20), windows: [own, other], ownPID: 10))
        XCTAssertFalse(CursorRecorder.isOwnWindowClick(at: CGPoint(x: 120, y: 120), windows: [other, own], ownPID: 10))
    }
}

@MainActor
final class WindowSnapshotGridTests: XCTestCase {
    func testGridPreservesPixelDimensions() throws {
        let context = CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
        let input = context.makeImage()!
        let result = try CaptureTargets.drawSnapshotGrid(input, frame: CGRect(x: 20, y: 30, width: 200, height: 100), step: 50)
        XCTAssertEqual(result.width, 400)
        XCTAssertEqual(result.height, 200)
        XCTAssertNotEqual(result.dataProvider?.data as Data?, input.dataProvider?.data as Data?)
    }
}

final class CursorAutoZoomIntegrationTests: XCTestCase {
    func testOwnApprovalAndHUDClicksAreOmittedBeforeAutoZoomPlanning() throws {
        let log = CursorLog()
        let geometry = CaptureGeometry(rect: CGRect(x: 0, y: 0, width: 1000, height: 800),
                                       pixelSize: CGSize(width: 2000, height: 1600), scale: 2, windowID: nil)
        let recorder = CursorRecorder(log: log, geometry: geometry, isOwnClick: { point in
            func window(_ pid: Int32, _ bounds: CGRect, layer: Int) -> [String: Any] {
                [kCGWindowOwnerPID as String: pid, kCGWindowBounds as String: bounds.dictionaryRepresentation,
                 kCGWindowLayer as String: layer, kCGWindowAlpha as String: 1.0]
            }
            let windows = [window(10, CGRect(x: 800, y: 20, width: 180, height: 80), layer: 3),
                           window(10, CGRect(x: 650, y: 20, width: 140, height: 80), layer: 3),
                           window(20, CGRect(x: 0, y: 0, width: 1000, height: 800), layer: 0)]
            return CursorRecorder.isOwnWindowClick(at: point, windows: windows, ownPID: 10)
        })
        let clock = RecordingClock()
        clock.setOrigin(100)
        for (point, time) in [(CGPoint(x: 900, y: 60), 101.0), (CGPoint(x: 700, y: 60), 103.0)] {
            recorder.emitClick("left", down: true, at: point, abs: time)
            recorder.emitClick("left", down: false, at: point, abs: time + 0.05)
        }
        let hudEvents = log.events(clock: clock, duration: 20)
        XCTAssertTrue(hudEvents.isEmpty, "Approval and recording HUD clicks must not enter the log")
        let project = Project.make(name: "Test", size: [2000, 1600], fps: 60, duration: 20)
        XCTAssertTrue(try project.autoZoomPlan(track: CursorTrack(events: hudEvents)).added.isEmpty)

        recorder.emitClick("left", down: true, at: CGPoint(x: 350, y: 400), abs: 110)
        recorder.emitClick("left", down: false, at: CGPoint(x: 350, y: 400), abs: 110.05)
        let events = log.events(clock: clock, duration: 20)
        XCTAssertEqual(events.count, 2)
        XCTAssertTrue(events.allSatisfy { $0.type == .click && $0.nx == 0.35 && $0.ny == 0.5 })
        let plan = try project.autoZoomPlan(track: CursorTrack(events: events))
        XCTAssertEqual(plan.added.count, 1)
        let zoom = try XCTUnwrap(plan.added.first)
        XCTAssertEqual(zoom.center[0], 0.35, accuracy: 0.0001)
        XCTAssertEqual(zoom.center[1], 0.5, accuracy: 0.0001)
        XCTAssertGreaterThan(zoom.start, 9, "No zoom should be created for either HUD click")
    }
}
