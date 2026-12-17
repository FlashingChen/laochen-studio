import AVFoundation
import CoreMedia
import CoreVideo
import XCTest
import LaochenCore
@testable import LaochenCapture

// Camera tests need no camera and no permission: the format choice is a pure function and the writer is fed
// synthetic sample buffers.

final class CameraFormatTests: XCTestCase {
    private func f(_ w: Int, _ h: Int, _ rates: [ClosedRange<Double>] = [1...30]) -> CameraFormatCandidate {
        CameraFormatCandidate(width: w, height: h, frameRates: rates)
    }

    func testMacBookListPicks1760x1328() throws {
        let list = [f(640, 480), f(1280, 720), f(1760, 1328), f(1328, 1760), f(1552, 1552), f(1920, 1080), f(1080, 1920)]
        let choice = try XCTUnwrap(CameraFormatChooser.choose(list))
        XCTAssertEqual(choice.index, 2)
        XCTAssertEqual([choice.width, choice.height], [1760, 1328])
        XCTAssertEqual(choice.fps, 30)
    }

    func testSixteenByNineOnlyCameraPicks1080p() throws {
        let list = [f(640, 360), f(1280, 720), f(1920, 1080), f(3840, 2160)]
        let choice = try XCTUnwrap(CameraFormatChooser.choose(list))
        XCTAssertEqual([choice.width, choice.height], [1920, 1080], "4K is over the limit")
    }

    func testFourThreeBeyondLimitIsIgnoredAndSmallerOneWins() throws {
        let list = [f(2560, 1920), f(1600, 1200), f(1920, 1080)]
        XCTAssertEqual(CameraFormatChooser.choose(list)?.index, 1)
    }

    func testTinyFourThreeLosesToHd() throws {
        let list = [f(640, 480), f(1920, 1080)]
        XCTAssertEqual(CameraFormatChooser.choose(list)?.index, 1, "a 640x480 face is not worth the 4:3 shape")
        XCTAssertEqual(CameraFormatChooser.choose([f(640, 480)])?.index, 0, "...but it beats nothing")
    }

    func testEmptyAndUnusableLists() {
        XCTAssertNil(CameraFormatChooser.choose([]))
        XCTAssertNil(CameraFormatChooser.choose([f(3840, 2160)]), "nothing within 1920x1080")
        XCTAssertNil(CameraFormatChooser.choose([f(1920, 1080, [])]), "no frame rate")
    }

    func testFrameRateIsHighestUpTo30() {
        XCTAssertEqual(CameraFormatChooser.choose([f(1920, 1080, [1...60])])?.fps, 30)
        XCTAssertEqual(CameraFormatChooser.choose([f(1920, 1080, [1...24])])?.fps, 24)
        XCTAssertEqual(CameraFormatChooser.choose([f(1920, 1080, [60...60])])?.fps, 60, "a 60-only format cannot do 30")
        XCTAssertEqual(CameraFormatChooser.choose([f(1920, 1080, [15...15, 60...60])])?.fps, 15)
    }

    func testSameSizePrefersFasterFormatThenFirst() {
        let list = [f(1920, 1080, [1...15]), f(1920, 1080, [1...30]), f(1920, 1080, [1...30])]
        XCTAssertEqual(CameraFormatChooser.choose(list)?.index, 1)
    }
}

final class CameraFrameGateTests: XCTestCase {
    func testLastFrameBeforeZeroIsWrittenAtZero() {
        var gate = CameraFrameGate<String>()
        XCTAssertTrue(gate.offer("a", at: -0.20).isEmpty)
        XCTAssertTrue(gate.offer("b", at: -0.05).isEmpty)
        let out = gate.offer("c", at: 0.03)
        XCTAssertEqual(out.map(\.frame), ["b", "c"])
        XCTAssertEqual(out.map(\.time), [0, 0.03])
    }

    func testFirstFrameAtExactlyZeroReplacesTheHeldOne() {
        var gate = CameraFrameGate<String>()
        _ = gate.offer("a", at: -0.1)
        XCTAssertEqual(gate.offer("b", at: 0).map(\.frame), ["b"])
    }

    func testFirstFrameWithoutEarlierOneOpensTheFileAtZero() {
        var gate = CameraFrameGate<String>()
        let out = gate.offer("a", at: 0.4)
        XCTAssertEqual(out.map(\.time), [0])
    }

    func testTimesIncreaseAndDuplicatesAreDropped() {
        var gate = CameraFrameGate<Int>()
        _ = gate.offer(0, at: 0)
        XCTAssertEqual(gate.offer(1, at: 0.1).count, 1)
        XCTAssertTrue(gate.offer(2, at: 0.1).isEmpty)
        XCTAssertTrue(gate.offer(3, at: 0.05).isEmpty)
        XCTAssertEqual(gate.offer(4, at: 0.2).map(\.time), [0.2])
    }

    func testFlushWritesAHeldFrameOnlyWhenNothingWasWritten() {
        var gate = CameraFrameGate<String>()
        gate.hold("a")
        XCTAssertEqual(gate.flush()?.time, 0)
        XCTAssertNil(gate.flush())
        var other = CameraFrameGate<String>()
        _ = other.offer("x", at: 0)
        other.hold("y")
        XCTAssertNil(other.flush())
    }
}

final class CameraWriterTests: XCTestCase {
    private func makeDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("laochen-cam-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func sample(size: CGSize, shade: UInt8) throws -> CMSampleBuffer {
        var pixelBuffer: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixelBuffer)
        let buffer = try XCTUnwrap(pixelBuffer)
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) { memset(base, Int32(shade), CVPixelBufferGetDataSize(buffer)) }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var out: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer,
                                                 formatDescription: try XCTUnwrap(format), sampleTiming: &timing, sampleBufferOut: &out)
        return try XCTUnwrap(out)
    }

    /// Presentation times of every sample in the file, in seconds.
    private func frameTimes(_ url: URL) async throws -> [Double] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var times: [Double] = []
        while let s = output.copyNextSampleBuffer() {
            // The reader also returns empty marker buffers; only real pictures count.
            if CMSampleBufferGetNumSamples(s) > 0, s.presentationTimeStamp.isValid { times.append(s.presentationTimeStamp.seconds) }
        }
        return times.sorted()
    }

    func testHostClockConversionIsIdentityOnTheHostClock() {
        let pts = CMTime(seconds: 123.456, preferredTimescale: 1_000_000)
        XCTAssertEqual(CameraCapture.hostSeconds(pts, from: CMClockGetHostTimeClock()), 123.456, accuracy: 1e-6)
        XCTAssertEqual(CameraCapture.hostSeconds(pts, from: nil), 123.456, accuracy: 1e-9)
    }

    /// 1760x1328 as the MacBook camera delivers it: size, frame times (first at 0, pause removed), duration (end padded).
    func testWritesRealSizeAlignsAtZeroRemovesPauseAndPadsToTheVideoLength() async throws {
        let url = try makeDir().appendingPathComponent("camera.mov")
        let size = CGSize(width: 1760, height: 1328)
        let clock = RecordingClock()
        let writer = CameraTrackWriter(url: url, clock: clock, fps: 30)
        let base = 5_000.0

        // Before the screen's first frame: no origin yet. Three pictures arrive.
        for i in 0..<3 {
            writer.handle(try sample(size: size, shade: 40), hostTime: base + Double(i) / 30)
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertEqual(writer.firstFrameSize, size, "the writer takes the first real buffer's size")
        XCTAssertEqual(writer.frames, 0, "nothing is written before time zero is known")

        // The screen's first frame: time zero. Frames at 0.0 ... 0.5 s, then a pause of 1 s, then 1.5 ... 2.0 on the host clock.
        let origin = base + 0.10
        clock.setOrigin(origin)
        for i in 0...15 { // 0.00 ... 0.50
            writer.handle(try sample(size: size, shade: 120), hostTime: origin + Double(i) / 30)
            try await Task.sleep(for: .milliseconds(15))
        }
        clock.pause(at: origin + 0.55)
        for i in 0..<10 { // inside the pause: dropped
            writer.handle(try sample(size: size, shade: 200), hostTime: origin + 0.6 + Double(i) / 30)
        }
        clock.resume(at: origin + 1.55)
        for i in 0...10 { // 1.55 ... 1.90 host = 0.55 ... 0.90 recording
            writer.handle(try sample(size: size, shade: 240), hostTime: origin + 1.55 + Double(i) / 30)
            try await Task.sleep(for: .milliseconds(15))
        }
        let wrote = try await writer.finish(duration: 2.0)
        XCTAssertTrue(wrote)

        let info = try await VideoProbe.probe(url)
        XCTAssertEqual(info.size, [1760, 1328])
        XCTAssertEqual(info.duration, 2.0, accuracy: 0.1, "the last picture is held to the video's length")

        let times = try await frameTimes(url)
        XCTAssertEqual(times.first ?? -1, 0, accuracy: 1e-6, "the picture from before zero is written at 0")
        XCTAssertGreaterThan(times.count, 20)
        for (a, b) in zip(times, times.dropFirst()) {
            XCTAssertGreaterThan(b, a)
            XCTAssertLessThan(b - a, 0.15, "the paused second leaves no hole: \(a) -> \(b)")
        }
        let last = try XCTUnwrap(times.last)
        XCTAssertLessThan(last, 1.0, "the pause (1 s) is gone: last frame near 0.9, not 1.9")
        XCTAssertGreaterThan(last, 0.8)
    }

    func testFramesOfAnotherSizeAreSkippedAndCounted() async throws {
        let url = try makeDir().appendingPathComponent("camera.mov")
        let clock = RecordingClock()
        clock.setOrigin(0)
        let writer = CameraTrackWriter(url: url, clock: clock, fps: 30)
        writer.handle(try sample(size: CGSize(width: 320, height: 240), shade: 50), hostTime: 0.0)
        writer.handle(try sample(size: CGSize(width: 640, height: 480), shade: 50), hostTime: 0.1)
        XCTAssertEqual(writer.mismatchedFrames, 1)
        _ = try await writer.finish(duration: 0.5)
        let info = try await VideoProbe.probe(url)
        XCTAssertEqual(info.size, [320, 240])
    }

    func testNothingWrittenRemovesTheFile() async throws {
        let url = try makeDir().appendingPathComponent("camera.mov")
        let writer = CameraTrackWriter(url: url, clock: RecordingClock(), fps: 30)
        let wrote = try await writer.finish(duration: 1)
        XCTAssertFalse(wrote)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testOnlyPicturesBeforeZeroStillGiveOneFrameAtZero() async throws {
        let url = try makeDir().appendingPathComponent("camera.mov")
        let writer = CameraTrackWriter(url: url, clock: RecordingClock(), fps: 30)
        writer.handle(try sample(size: CGSize(width: 320, height: 240), shade: 90), hostTime: 10)
        let wrote = try await writer.finish(duration: 1)
        XCTAssertTrue(wrote)
        let times = try await frameTimes(url)
        XCTAssertEqual(times, [0])
    }

    /// Cameras report rates like 29.97 or a fixed 30.00003; a duration outside the range crashes AVFoundation.
    func testFrameDurationStaysInsideTheReportedRange() {
        let ntsc = CMTime(value: 1001, timescale: 30000), odd = CMTime(value: 1_000_000, timescale: 30_000_030)
        let slow = CMTime(value: 1, timescale: 1), thirty = CMTime(value: 1, timescale: 30)
        XCTAssertEqual(CameraDevices.frameDuration(fps: 29.97, ranges: [(ntsc, slow)]), ntsc)
        XCTAssertEqual(CameraDevices.frameDuration(fps: 30.00003, ranges: [(odd, odd)]), odd)
        XCTAssertEqual(CameraDevices.frameDuration(fps: 30, ranges: [(odd, slow)]), thirty)
    }
}
