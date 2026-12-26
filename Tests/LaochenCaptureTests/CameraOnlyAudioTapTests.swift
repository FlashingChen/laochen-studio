import AVFoundation
import XCTest
@testable import LaochenCapture

private final class TapInvocation: @unchecked Sendable {
    let block: AVAudioNodeTapBlock
    let buffer: AVAudioPCMBuffer
    let time: AVAudioTime
    init(block: @escaping AVAudioNodeTapBlock, buffer: AVAudioPCMBuffer, time: AVAudioTime) {
        self.block = block; self.buffer = buffer; self.time = time
    }
}

final class CameraOnlyAudioTapTests: XCTestCase {
    @MainActor
    func testTapCreatedFromMainActorRunsOnBackgroundQueue() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
        buffer.frameLength = 480
        buffer.floatChannelData![0].update(repeating: 0.25, count: 480)
        let host = AVAudioTime.hostTime(forSeconds: 10)
        let clock = RecordingClock()
        clock.setOrigin(10)
        let writer = WavTrackWriter(url: url)
        let invocation = TapInvocation(block: CameraOnlyAudioTap.callback(clock: clock, writer: writer), buffer: buffer, time: AVAudioTime(hostTime: host))
        let done = DispatchSemaphore(value: 0)
        DispatchQueue(label: "test.audio.callback").async {
            invocation.block(invocation.buffer, invocation.time)
            done.signal()
        }
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        XCTAssertTrue(writer.finish(duration: 0.01))
        let file = try AVAudioFile(forReading: url)
        XCTAssertGreaterThanOrEqual(file.length, 480)
    }
}
