import AVFoundation
import CoreVideo
import Foundation
import XCTest
import LaochenCore
@testable import LaochenRender

extension XCTestCase {
    func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("laochen-render-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}

enum Fixture {
    /// Writes an H.264 movie of solid-color frames (BGRA `color`) at `fps`.
    static func writeVideo(to url: URL, size: CGSize, seconds: Double, fps: Int = 30, color: (b: UInt8, g: UInt8, r: UInt8) = (0, 0, 255)) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        let frames = Int(seconds * Double(fps))
        for i in 0..<frames {
            while !input.isReadyForMoreMediaData { usleep(1000) }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
            let buffer = try XCTUnwrap(pb)
            CVPixelBufferLockBaseAddress(buffer, [])
            let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<Int(size.height) {
                for x in 0..<Int(size.width) {
                    let o = y * stride + x * 4
                    base[o] = color.b; base[o + 1] = color.g; base[o + 2] = color.r; base[o + 3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(i), timescale: Int32(fps)))
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw XCTSkip("could not write the fixture video: \(String(describing: writer.error))") }
    }

    /// Writes a 32-bit float WAV with a sine tone.
    static func writeWav(to url: URL, seconds: Double, frequency: Double, channels: AVAudioChannelCount = 1, amplitude: Float = 0.5) throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: channels, interleaved: false)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(seconds * 48_000)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for c in 0..<Int(channels) {
            let p = buffer.floatChannelData![c]
            for i in 0..<Int(frames) { p[i] = amplitude * Float(sin(2 * Double.pi * frequency * Double(i) / 48_000)) }
        }
        try file.write(from: buffer)
    }

    /// A package folder with a screen video, optional tracks and a project that points at them.
    static func makePackage(in dir: URL, seconds: Double = 2, size: CGSize = CGSize(width: 640, height: 360),
                            audio: Bool = false, cursor: CursorTrack? = nil) throws -> (url: URL, project: Project) {
        let pkg = dir.appendingPathComponent("Test.laochen", isDirectory: true)
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        try writeVideo(to: pkg.appendingPathComponent("screen.mov"), size: size, seconds: seconds)
        var project = Project.make(name: "Test", size: [Int(size.width), Int(size.height)], fps: 30, duration: seconds)
        project.style = StyleSettings(background: .solid("#204080"), padding: 0.1, cornerRadius: 16, shadow: Shadow(radius: 40, opacity: 0.4, offsetY: 20))
        if audio {
            try writeWav(to: pkg.appendingPathComponent("mic.wav"), seconds: seconds, frequency: 440)
            try writeWav(to: pkg.appendingPathComponent("system.wav"), seconds: seconds, frequency: 660, channels: 2)
            project.sources.mic = FileSource(file: "mic.wav")
            project.sources.system = FileSource(file: "system.wav")
        }
        if let cursor {
            try cursor.jsonlData().write(to: pkg.appendingPathComponent("cursor.jsonl"))
            project.sources.cursor = FileSource(file: "cursor.jsonl")
        }
        return (pkg, project)
    }
}

func XCTAssertThrowsCode<T>(_ expression: @autoclosure () throws -> T, _ code: ErrorCode,
                            file: StaticString = #filePath, line: UInt = #line) {
    do {
        _ = try expression()
        XCTFail("Expected error \(code.rawValue)", file: file, line: line)
    } catch let e as LaochenError {
        XCTAssertEqual(e.code, code, "message: \(e.message)", file: file, line: line)
    } catch {
        XCTFail("Unexpected error \(error)", file: file, line: line)
    }
}

extension Project {
    /// Applies ops given in the JSON shape of `laochen apply` files.
    @discardableResult
    mutating func run(_ json: String) throws -> [OpResult] {
        try EditOp.decodeList(from: Data("{\"ops\": \(json)}".utf8)).map { try apply($0) }
    }
}
