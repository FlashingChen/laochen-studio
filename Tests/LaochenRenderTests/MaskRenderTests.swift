import AVFoundation
import CoreVideo
import ImageIO
import LaochenCore
@testable import LaochenRender
import XCTest

final class MaskRenderTests: XCTestCase {
    private let videoSize = CGSize(width: 320, height: 180)
    private let canvas = CanvasSize(width: 320, height: 180)

    /// Writes a high-contrast checkerboard video so mosaic and blur visibly alter pixels inside the mask rect.
    private func writeCheckerVideo(to url: URL, cell: Int = 8) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(videoSize.width),
            AVVideoHeightKey: Int(videoSize.height),
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(videoSize.width),
                kCVPixelBufferHeightKey as String: Int(videoSize.height),
            ]
        )
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        let w = Int(videoSize.width), h = Int(videoSize.height)
        for frame in 0..<10 {
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.002) }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
            let buffer = pb!
            CVPixelBufferLockBaseAddress(buffer, [])
            let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            let bpr = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<h {
                for x in 0..<w {
                    let bright = ((x / cell) + (y / cell)) % 2 == 0
                    let o = y * bpr + x * 4
                    base[o] = bright ? 255 : 0       // B
                    base[o + 1] = bright ? 255 : 0   // G
                    base[o + 2] = bright ? 255 : 0   // R
                    base[o + 3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 5))
        }
        input.markAsFinished()
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
        XCTAssertEqual(writer.status, .completed)
    }

    private func makeProjectAndPackage(masks: [MaskSegment], zooms: [ZoomSegment] = [], tilts: [TiltSegment] = []) throws -> (URL, Project) {
        let dir = try makeTempDirectory()
        let pkg = dir.appendingPathComponent("MaskTest.laochen")
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        try writeCheckerVideo(to: pkg.appendingPathComponent("screen.mov"))
        var p = Project.make(name: "MaskTest", size: [Int(videoSize.width), Int(videoSize.height)], fps: 5, duration: 2.0)
        p.style.padding = 0
        p.style.cornerRadius = 0
        p.style.shadow = Shadow(radius: 0, opacity: 0, offsetY: 0)
        p.cursor.visible = false
        p.masks = masks
        p.zoomSegments = zooms
        p.tiltSegments = tilts
        try p.validate()
        return (pkg, p)
    }

    private func luma(_ bytes: [UInt8], width: Int, x: Int, y: Int) -> Double {
        let o = (y * width + x) * 4
        return (Double(bytes[o + 2]) + Double(bytes[o + 1]) + Double(bytes[o])) / 3.0
    }

    private func meanAbsDiff(_ a: [UInt8], _ b: [UInt8], width: Int, rect: (x0: Int, y0: Int, x1: Int, y1: Int)) -> Double {
        var sum = 0.0
        var count = 0
        for y in rect.y0..<rect.y1 {
            for x in rect.x0..<rect.x1 {
                sum += abs(luma(a, width: width, x: x, y: y) - luma(b, width: width, x: x, y: y))
                count += 1
            }
        }
        return count > 0 ? sum / Double(count) : 0
    }

    func testSplitMaskRedactsEveryFrameAroundSeam() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        let (pkg, base) = try makeProjectAndPackage(masks: [])
        let renderer = try await ProjectRenderer.open(project: base, packageURL: pkg, cursorTrack: nil)
        var split = base
        split.masks = [
            MaskSegment(id: "left", start: 0, end: 1, rect: [0.1, 0.2, 0.3, 0.4], style: .mosaic, intensity: 0.7, fadeOut: false),
            MaskSegment(id: "right", start: 1, end: 2, rect: [0.1, 0.2, 0.3, 0.4], style: .mosaic, intensity: 0.7, fadeIn: false)
        ]
        for time in [0.98, 1.0, 1.02] {
            renderer.update(project: base, cursorTrack: nil)
            let (original, _) = try renderer.renderBGRA(timelineTime: time, canvas: canvas)
            renderer.update(project: split, cursorTrack: nil)
            let (redacted, frame) = try renderer.renderBGRA(timelineTime: time, canvas: canvas)
            XCTAssertTrue(frame.masks.contains { $0.opacity > 0.999 })
            XCTAssertGreaterThan(meanAbsDiff(original, redacted, width: canvas.width, rect: (36, 40, 124, 104)), 40)
        }
    }

    func testMosaicAndBlurRedactInsideRectAndLeaveOutsideIntact() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        let (pkg, base) = try makeProjectAndPackage(masks: [])
        let baseRenderer = try await ProjectRenderer.open(project: base, packageURL: pkg, cursorTrack: nil)
        let (unmasked, _) = try baseRenderer.renderBGRA(timelineTime: 1.0, canvas: canvas)

        // Mosaic covering left-middle rect [0.1, 0.2, 0.3, 0.4] -> x: 32..128, y: 36..108
        var mosaicProject = base
        mosaicProject.masks = [MaskSegment(id: "m1", start: 0, end: 2, rect: [0.1, 0.2, 0.3, 0.4], style: .mosaic, intensity: 0.7)]
        baseRenderer.update(project: mosaicProject, cursorTrack: nil)
        let (mosaicBytes, mosaicDesc) = try baseRenderer.renderBGRA(timelineTime: 1.0, canvas: canvas)
        XCTAssertEqual(mosaicDesc.masks.count, 1)

        let insideMosaicDiff = meanAbsDiff(unmasked, mosaicBytes, width: canvas.width, rect: (36, 40, 124, 104))
        let outsideMosaicDiff = meanAbsDiff(unmasked, mosaicBytes, width: canvas.width, rect: (200, 40, 300, 140))
        XCTAssertGreaterThan(insideMosaicDiff, 40.0, "mosaic must substantially change pixels inside rect")
        XCTAssertLessThan(outsideMosaicDiff, 1.0, "mosaic must not leak outside rect")

        // Blur covering the same rect
        var blurProject = base
        blurProject.masks = [MaskSegment(id: "m1", start: 0, end: 2, rect: [0.1, 0.2, 0.3, 0.4], style: .blur, intensity: 0.8)]
        baseRenderer.update(project: blurProject, cursorTrack: nil)
        let (blurBytes, blurDesc) = try baseRenderer.renderBGRA(timelineTime: 1.0, canvas: canvas)
        XCTAssertEqual(blurDesc.masks.count, 1)

        let insideBlurDiff = meanAbsDiff(unmasked, blurBytes, width: canvas.width, rect: (36, 40, 124, 104))
        let outsideBlurDiff = meanAbsDiff(unmasked, blurBytes, width: canvas.width, rect: (200, 40, 300, 140))
        XCTAssertGreaterThan(insideBlurDiff, 25.0, "blur must substantially soften pixels inside rect")
        XCTAssertLessThan(outsideBlurDiff, 1.0, "blur must not bleed outside rect")
    }

    func testThreeConcurrentMixedMasksChangeEachRegion() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        let (pkg, base) = try makeProjectAndPackage(masks: [])
        let renderer = try await ProjectRenderer.open(project: base, packageURL: pkg, cursorTrack: nil)
        let (original, _) = try renderer.renderBGRA(timelineTime: 1, canvas: canvas)
        var p = base
        p.masks = [
            MaskSegment(id: "a", start: 0, end: 2, rect: [0.05, 0.2, 0.25, 0.5], style: .blur, intensity: 0.8),
            MaskSegment(id: "b", start: 0, end: 2, rect: [0.38, 0.2, 0.25, 0.5], style: .mosaic, intensity: 0.8),
            MaskSegment(id: "c", start: 0, end: 2, rect: [0.70, 0.2, 0.25, 0.5], style: .blur, intensity: 0.8),
        ]
        try p.validate()
        renderer.update(project: p, cursorTrack: nil)
        let (masked, description) = try renderer.renderBGRA(timelineTime: 1, canvas: canvas)
        XCTAssertEqual(description.masks.count, 3)
        for rect in [(20, 45, 90, 120), (125, 45, 195, 120), (230, 45, 300, 120)] {
            XCTAssertGreaterThan(meanAbsDiff(original, masked, width: canvas.width, rect: rect), 15)
        }
    }

    func testMasksBeyond128ReachMetalShader() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        let (pkg, base) = try makeProjectAndPackage(masks: [])
        let renderer = try await ProjectRenderer.open(project: base, packageURL: pkg, cursorTrack: nil)
        let (original, _) = try renderer.renderBGRA(timelineTime: 1, canvas: canvas)
        var p = base
        p.masks = (0..<128).map { MaskSegment(id: "m\($0)", start: 0, end: 2, rect: [0, 0, 0.02, 0.02], style: .mosaic) }
        p.masks.append(MaskSegment(id: "last", start: 0, end: 2, rect: [0.4, 0.2, 0.4, 0.6], style: .blur, intensity: 0.8))
        renderer.update(project: p, cursorTrack: nil)
        let (masked, description) = try renderer.renderBGRA(timelineTime: 1, canvas: canvas)
        XCTAssertEqual(description.masks.count, 129)
        XCTAssertGreaterThan(meanAbsDiff(original, masked, width: canvas.width, rect: (140, 50, 240, 120)), 15)
    }

    private func imageBytes(_ image: CGImage) throws -> [UInt8] {
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        try bytes.withUnsafeMutableBytes { data in
            let context = try XCTUnwrap(CGContext(data: data.baseAddress, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return bytes
    }

    func testOverlappingMasksApplyInSequence() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        let (pkg, base) = try makeProjectAndPackage(masks: [])
        let renderer = try await ProjectRenderer.open(project: base, packageURL: pkg, cursorTrack: nil)
        let blur = MaskSegment(id: "blur", start: 0, end: 2, rect: [0.15, 0.1, 0.7, 0.8], style: .blur, intensity: 0.95)
        let mosaic = MaskSegment(id: "mosaic", start: 0, end: 2, rect: [0.25, 0.2, 0.5, 0.6], style: .mosaic, intensity: 0.8)
        var p = base
        p.masks = [mosaic]
        renderer.update(project: p, cursorTrack: nil)
        let (mosaicOnly, _) = try renderer.renderBGRA(timelineTime: 1, canvas: canvas)
        p.masks = [blur, mosaic]
        renderer.update(project: p, cursorTrack: nil)
        let (both, _) = try renderer.renderBGRA(timelineTime: 1, canvas: canvas)
        XCTAssertGreaterThan(meanAbsDiff(mosaicOnly, both, width: canvas.width, rect: (100, 60, 220, 120)), 10,
            "the second mask must sample the already blurred source")
    }

    func testOverlappingStylesPreserveEarlierMaskDuringFade() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        let (pkg, base) = try makeProjectAndPackage(masks: [])
        let renderer = try await ProjectRenderer.open(project: base, packageURL: pkg, cursorTrack: nil)
        for firstStyle in [MaskStyle.blur, .mosaic] {
            for secondStyle in [MaskStyle.blur, .mosaic] {
                let first = MaskSegment(id: "first", start: 0, end: 2, rect: [0.15, 0.1, 0.7, 0.8], style: firstStyle, intensity: 0.9)
                let second = MaskSegment(id: "second", start: 0.9, end: 1.8, rect: [0.25, 0.2, 0.5, 0.6], style: secondStyle, intensity: 0.8)
                var p = base
                p.masks = [second]
                renderer.update(project: p, cursorTrack: nil)
                let (onlySecond, _) = try renderer.renderBGRA(timelineTime: 1, canvas: canvas)
                p.masks = [first, second]
                renderer.update(project: p, cursorTrack: nil)
                let (both, desc) = try renderer.renderBGRA(timelineTime: 1, canvas: canvas)
                XCTAssertGreaterThan(desc.masks[1].opacity, 0)
                XCTAssertLessThan(desc.masks[1].opacity, 1)
                XCTAssertGreaterThan(meanAbsDiff(onlySecond, both, width: canvas.width, rect: (100, 60, 220, 120)), 10,
                    "earlier \(firstStyle) must survive fading \(secondStyle)")
            }
        }
    }

    func testFiveAndEightMasksAcrossFrameMP4AndGIF() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        let (pkg, base) = try makeProjectAndPackage(masks: [])
        let renderer = try await ProjectRenderer.open(project: base, packageURL: pkg, cursorTrack: nil)
        let (original, _) = try renderer.renderBGRA(timelineTime: 1, canvas: canvas)
        for count in [5, 8] {
            var p = base
            p.masks = (0..<count).map { i in
                let x = Double(i % 4) * 0.25, y = Double(i / 4) * 0.5
                return MaskSegment(id: "m\(i)", start: 0, end: 2,
                    rect: [max(0, x - 0.02), max(0, y - 0.02), min(1 - max(0, x - 0.02), 0.27), min(1 - max(0, y - 0.02), 0.52)],
                    style: i.isMultiple(of: 2) ? .blur : .mosaic, intensity: 0.9)
            }
            try p.validate()
            for layer in [RenderLayer.clean, .cursor, .composed] {
                renderer.update(project: RenderService.applyLayer(layer, to: p), cursorTrack: nil)
                let (frame, desc) = try renderer.renderBGRA(timelineTime: 1, canvas: canvas)
                XCTAssertEqual(desc.masks.count, count)
                for i in 0..<count {
                    let x = (i % 4) * 80, y = (i / 4) * 90
                    XCTAssertGreaterThan(meanAbsDiff(original, frame, width: 320, rect: (x+10, y+12, x+70, y+78)), 15, "frame \(layer) mask \(i)")
                }
            }
            let mp4 = pkg.deletingLastPathComponent().appendingPathComponent("masked-\(count).mp4")
            _ = try await Exporter.export(project: p, packageURL: pkg,
                options: ExportOptions(output: mp4, codec: .h264, canvas: canvas, fps: 5, range: 0.8...1.2)) { _ in }
            let asset = AVURLAsset(url: mp4)
            let generator = AVAssetImageGenerator(asset: asset)
            let (mp4Image, _) = try await generator.image(at: CMTime(seconds: 0.2, preferredTimescale: 600))
            let mp4Bytes = try imageBytes(mp4Image)
            let gif = pkg.deletingLastPathComponent().appendingPathComponent("masked-\(count).gif")
            _ = try await GifExporter.export(project: p, packageURL: pkg, out: gif, range: 0.8...1.2, aspect: "16:9", width: 320, fps: 5)
            let gifSource = try XCTUnwrap(CGImageSourceCreateWithURL(gif as CFURL, nil))
            let gifBytes = try imageBytes(try XCTUnwrap(CGImageSourceCreateImageAtIndex(gifSource, 0, nil)))
            for i in 0..<count {
                let x = (i % 4) * 80, y = (i / 4) * 90
                let rect = (x+10, y+12, x+70, y+78)
                XCTAssertGreaterThan(meanAbsDiff(original, mp4Bytes, width: 320, rect: rect), 15, "MP4 mask \(i)")
                XCTAssertGreaterThan(meanAbsDiff(original, gifBytes, width: 320, rect: rect), 15, "GIF mask \(i)")
            }
        }
    }

    func testFadeInOutSmoothlyTransitionsRenderedPixels() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        let (pkg, base) = try makeProjectAndPackage(masks: [])
        let renderer = try await ProjectRenderer.open(project: base, packageURL: pkg, cursorTrack: nil)
        let (unmasked, _) = try renderer.renderBGRA(timelineTime: 1.0, canvas: canvas)

        var p = base
        p.masks = [MaskSegment(id: "m1", start: 0.2, end: 1.8, rect: [0.2, 0.2, 0.6, 0.6], style: .blur, intensity: 0.5)]
        renderer.update(project: p, cursorTrack: nil)

        // Mid fade-in (0.2 + 0.11 = 0.31s), steady middle (1.0s), mid fade-out (1.8 - 0.11 = 1.69s)
        let (fadeInBytes, fadeInDesc) = try renderer.renderBGRA(timelineTime: 0.31, canvas: canvas)
        let (midBytes, midDesc) = try renderer.renderBGRA(timelineTime: 1.0, canvas: canvas)
        let (fadeOutBytes, fadeOutDesc) = try renderer.renderBGRA(timelineTime: 1.69, canvas: canvas)

        XCTAssertEqual(fadeInDesc.masks.first?.opacity ?? -1, 0.5, accuracy: 0.08)
        XCTAssertEqual(midDesc.masks.first?.opacity ?? -1, 1.0, accuracy: 1e-4)
        XCTAssertEqual(fadeOutDesc.masks.first?.opacity ?? -1, 0.5, accuracy: 0.08)

        let roi = (80, 50, 240, 130)
        let diffFadeIn = meanAbsDiff(unmasked, fadeInBytes, width: canvas.width, rect: roi)
        let diffMid = meanAbsDiff(unmasked, midBytes, width: canvas.width, rect: roi)
        let diffFadeOut = meanAbsDiff(unmasked, fadeOutBytes, width: canvas.width, rect: roi)
        XCTAssertGreaterThan(diffFadeIn, 5.0)
        XCTAssertGreaterThan(diffFadeOut, 5.0)
        XCTAssertGreaterThan(diffMid, diffFadeIn, "full-strength middle must differ more than mid fade-in")
        XCTAssertGreaterThan(diffMid, diffFadeOut, "full-strength middle must differ more than mid fade-out")
    }

    func testMaskRemainsLockedUnderZoomAndTilt() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        let mask = MaskSegment(id: "m1", start: 0, end: 2, rect: [0.25, 0.25, 0.5, 0.5], style: .blur, intensity: 0.9)
        let zoom = ZoomSegment(id: "z1", start: 0, end: 2, center: [0.5, 0.5], scale: 2.0, origin: .manual)
        let tilt = TiltSegment(id: "t1", start: 0, end: 2, rotateX: 12, rotateY: -10, rotateZ: 0, perspective: 0.5, scale: 0.9)
        let (pkg, withoutMask) = try makeProjectAndPackage(masks: [], zooms: [zoom], tilts: [tilt])
        let renderer = try await ProjectRenderer.open(project: withoutMask, packageURL: pkg, cursorTrack: nil)
        let (unmaskedBytes, _) = try renderer.renderBGRA(timelineTime: 1.0, canvas: canvas)

        var withMask = withoutMask
        withMask.masks = [mask]
        renderer.update(project: withMask, cursorTrack: nil)
        let (maskedBytes, desc) = try renderer.renderBGRA(timelineTime: 1.0, canvas: canvas)
        XCTAssertEqual(desc.masks.count, 1)
        XCTAssertGreaterThan(desc.zoom.effectiveScale, 1.2)

        // The zoomed & tilted center of the frame falls right inside the masked screen rect [0.25..0.75, 0.25..0.75].
        let centerDiff = meanAbsDiff(unmaskedBytes, maskedBytes, width: canvas.width, rect: (120, 60, 200, 120))
        XCTAssertGreaterThan(centerDiff, 20.0, "mask must redact the zoomed & tilted screen content at the projected region")
    }

    func testRenderServicePreservesMasksOnCleanAndCursorLayers() throws {
        var p = Project.make(name: "LayerTest", size: [1280, 720], fps: 30, duration: 10)
        p.masks = [MaskSegment(id: "m1", start: 1, end: 4, rect: [0.1, 0.1, 0.3, 0.2], style: .mosaic, intensity: 0.7)]
        for layer in [RenderLayer.composed, .cursor, .clean] {
            let effective = RenderService.applyLayer(layer, to: p)
            XCTAssertEqual(effective.masks, p.masks, "masks must remain active on layer \(layer.rawValue)")
        }
    }

    func testKeyframeMaskTracksAcrossTime() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        let (pkg, base) = try makeProjectAndPackage(masks: [])
        let renderer = try await ProjectRenderer.open(project: base, packageURL: pkg, cursorTrack: nil)
        let (unmasked, _) = try renderer.renderBGRA(timelineTime: 1.0, canvas: canvas)

        var p = base
        p.masks = [MaskSegment(
            id: "m1",
            start: 0.0,
            end: 2.0,
            rect: [0.05, 0.25, 0.25, 0.5],
            style: .mosaic,
            intensity: 0.85,
            keyframes: [
                MaskKeyframe(time: 0.4, rect: [0.05, 0.25, 0.25, 0.5]),
                MaskKeyframe(time: 1.6, rect: [0.70, 0.25, 0.25, 0.5]),
            ]
        )]
        renderer.update(project: p, cursorTrack: nil)

        let leftROI = (20, 50, 90, 130)
        let rightROI = (230, 50, 300, 130)

        let (earlyBytes, earlyDesc) = try renderer.renderBGRA(timelineTime: 0.4, canvas: canvas)
        XCTAssertEqual(earlyDesc.masks.first?.rect.x ?? -1, 0.05, accuracy: 1e-4)
        XCTAssertGreaterThan(meanAbsDiff(unmasked, earlyBytes, width: canvas.width, rect: leftROI), 25.0)
        XCTAssertLessThan(meanAbsDiff(unmasked, earlyBytes, width: canvas.width, rect: rightROI), 1.5)

        let (_, midDesc) = try renderer.renderBGRA(timelineTime: 1.0, canvas: canvas)
        XCTAssertEqual(midDesc.masks.first?.rect.x ?? -1, 0.375, accuracy: 1e-3)

        let (lateBytes, lateDesc) = try renderer.renderBGRA(timelineTime: 1.6, canvas: canvas)
        XCTAssertEqual(lateDesc.masks.first?.rect.x ?? -1, 0.70, accuracy: 1e-4)
        XCTAssertLessThan(meanAbsDiff(unmasked, lateBytes, width: canvas.width, rect: leftROI), 1.5)
        XCTAssertGreaterThan(meanAbsDiff(unmasked, lateBytes, width: canvas.width, rect: rightROI), 25.0)
    }
}
