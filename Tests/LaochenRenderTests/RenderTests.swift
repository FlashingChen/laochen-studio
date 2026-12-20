import AVFoundation
import XCTest
import LaochenCore
@testable import LaochenRender

private struct Pixels {
    let bytes: [UInt8]
    let width: Int
    func bgr(_ x: Int, _ y: Int) -> (b: Int, g: Int, r: Int) {
        let o = (y * width + x) * 4
        return (Int(bytes[o]), Int(bytes[o + 1]), Int(bytes[o + 2]))
    }
}

final class RenderIntegrationTests: XCTestCase {
    private let canvas = CanvasSize(width: 640, height: 360)

    private func renderer(project: Project, package: URL, cursor: CursorTrack?) async throws -> ProjectRenderer {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        return try await ProjectRenderer.open(project: project, packageURL: package, cursorTrack: cursor)
    }

    private func cursorTrack() -> CursorTrack {
        CursorTrack(meta: nil, events: [.move(t: 0, nx: 0.5, ny: 0.5), .move(t: 2, nx: 0.5, ny: 0.5)])
    }

    func testBackgroundCardCursorAndDeterminism() async throws {
        let (pkg, project) = try Fixture.makePackage(in: try makeTempDirectory(), cursor: cursorTrack())
        var withCursor = project
        withCursor.cursor.smoothing = 0
        let r = try await renderer(project: withCursor, package: pkg, cursor: cursorTrack())
        let (bytes, description) = try r.renderBGRA(timelineTime: 0.5, canvas: canvas)
        let px = Pixels(bytes: bytes, width: canvas.width)

        // Corner: the solid background #204080 (the shadow is far away).
        let corner = px.bgr(2, 2)
        XCTAssertEqual(corner.r, 0x20, accuracy: 3)
        XCTAssertEqual(corner.g, 0x40, accuracy: 3)
        XCTAssertEqual(corner.b, 0x80, accuracy: 3)

        // Card: the source is solid red; sample away from the cursor and the rounded corners.
        let card = px.bgr(canvas.width / 2 - 120, canvas.height / 2 - 70)
        XCTAssertGreaterThan(card.r, 200, "red source (the fixture has no color tags, so decoding is not exactly 255)")
        XCTAssertLessThan(card.g, 60)
        XCTAssertLessThan(card.b, 60)

        // The card's rounded corner shows the background (not the card) at its very corner pixel.
        let cardRect = (x: (Double(canvas.width) - description.cardSize.x) / 2, y: (Double(canvas.height) - description.cardSize.y) / 2)
        let cornerPixel = px.bgr(Int(cardRect.x), Int(cardRect.y))   // coverage blends in linear light, so sample the very corner
        XCTAssertLessThan(cornerPixel.r, 120, "rounded corner is cut away")

        // The shadow darkens the background just below the card compared with the corner.
        let belowCard = px.bgr(canvas.width / 2, Int(cardRect.y + description.cardSize.y) + 6)
        XCTAssertLessThan(belowCard.b, corner.b - 8, "soft shadow under the card")

        // Cursor: with it hidden the same frame has no dark pixels near the pointer position; with it, there are.
        var hidden = withCursor
        hidden.cursor.visible = false
        r.update(project: hidden, cursorTrack: cursorTrack())
        let (plain, _) = try r.renderBGRA(timelineTime: 0.5, canvas: canvas)
        r.update(project: withCursor, cursorTrack: cursorTrack())
        let (drawn, _) = try r.renderBGRA(timelineTime: 0.5, canvas: canvas)
        var minX = Int.max, minY = Int.max, maxX = 0, maxY = 0
        for y in 0..<canvas.height {
            for x in 0..<canvas.width {
                let o = (y * canvas.width + x) * 4
                if abs(Int(drawn[o + 2]) - Int(plain[o + 2])) > 60 {
                    minX = min(minX, x); minY = min(minY, y); maxX = max(maxX, x); maxY = max(maxY, y)
                }
            }
        }
        XCTAssertLessThan(minX, Int.max, "the cursor is drawn")
        let tip = (x: Double(canvas.width) / 2, y: Double(canvas.height) / 2)  // normalized (0.5, 0.5) is the card center = canvas center
        XCTAssertEqual(Double(minX), tip.x, accuracy: 4, "the arrow tip sits on the recorded position")
        XCTAssertEqual(Double(minY), tip.y, accuracy: 4)
        XCTAssertLessThan(maxX - minX, 40)
        XCTAssertLessThan(maxY - minY, 50)

        // Rendering the same moment twice gives the same pixels.
        let (again, _) = try r.renderBGRA(timelineTime: 0.5, canvas: canvas)
        XCTAssertEqual(again, drawn, "deterministic")
    }

    func testZoomMagnifiesAndTiltMovesTheCard() async throws {
        var (pkg, project) = try Fixture.makePackage(in: try makeTempDirectory())
        project.cursor.visible = false
        project.style.shadow.opacity = 0
        let flat = try await renderer(project: project, package: pkg, cursor: nil)
        let (a, _) = try flat.renderBGRA(timelineTime: 0.5, canvas: canvas)
        // Unzoomed: the background shows in the corner. Zoomed: the card fills the corner.
        XCTAssertEqual(Pixels(bytes: a, width: canvas.width).bgr(2, 2).r, 0x20, accuracy: 3)

        try project.run(#"[{"op":"zoom.add","start":0.2,"end":1.8,"at":[0.5,0.5],"scale":2,"source":true}]"#)
        flat.update(project: project, cursorTrack: nil)
        let (zoomed, d) = try flat.renderBGRA(timelineTime: 1.0, canvas: canvas)
        XCTAssertEqual(d.zoom.magnification, 2, accuracy: 0.02, "the camera has settled on the segment")
        let z = Pixels(bytes: zoomed, width: canvas.width)
        let zc = z.bgr(2, 2)
        XCTAssertGreaterThan(zc.r, 200, "zoomed card covers the whole canvas")
        XCTAssertLessThan(zc.b, 60)

        try project.run(#"[{"op":"tilt.add","start":0.2,"end":2.0,"rotateX":0,"rotateY":35,"source":true}]"#)
        project.zoomSegments = []
        flat.update(project: project, cursorTrack: nil)
        let (tilted, td) = try flat.renderBGRA(timelineTime: 1.1, canvas: canvas)
        XCTAssertEqual(td.tilt.rotateY, 35, accuracy: 1e-9)
        let t = Pixels(bytes: tilted, width: canvas.width)
        // The receding (right) edge is shorter: near the right edge the top card row is further from the canvas top than on the left.
        func firstCardRow(column: Int) -> Int {
            for y in 0..<canvas.height where t.bgr(column, y).r > 150 { return y }
            return canvas.height
        }
        let left = firstCardRow(column: 140), right = firstCardRow(column: canvas.width - 140)
        XCTAssertGreaterThan(right, left + 5, "the right edge recedes, so the card is shorter there")
    }

    func testRenderPNGWritesAValidImageOfTheRequestedSize() async throws {
        let (pkg, project) = try Fixture.makePackage(in: try makeTempDirectory(), cursor: cursorTrack())
        let out = pkg.deletingLastPathComponent().appendingPathComponent("frame.png")
        let result = try await RenderService.renderFrame(project: project, packageURL: pkg, time: 0.5,
                                                         canvas: CanvasSize(width: 360, height: 640), output: out)
        XCTAssertEqual(result.width, 360)
        XCTAssertEqual(result.height, 640)
        let image = try XCTUnwrap(CGImageSourceCreateWithURL(out as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        XCTAssertEqual(image.width, 360)
        XCTAssertEqual(image.height, 640)
        XCTAssertTrue(result.cursorVisible)
    }

    func testRenderGridProducesContactSheetAndMetadata() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        var (pkg, project) = try Fixture.makePackage(in: try makeTempDirectory(), seconds: 2, cursor: cursorTrack())
        try project.run(#"[{"op":"zoom.add","start":0.8,"end":1.6,"at":[0.5,0.5],"scale":2,"source":true}]"#)
        try project.run(#"[{"op":"tilt.add","start":0.8,"end":1.6,"rotateX":0,"rotateY":20,"source":true}]"#)

        let pngOut = pkg.deletingLastPathComponent().appendingPathComponent("grid.png")
        let result = try await RenderService.renderGrid(
            project: project, packageURL: pkg, times: [0.1, 0.5, 1.2, 1.8],
            tileWidth: 320, columns: nil, aspect: "16:9", out: pngOut
        )
        // 4 frames -> 2 columns x 2 rows, tile 320x180, 8 px gutter around & between tiles.
        XCTAssertEqual(result.columns, 2)
        XCTAssertEqual(result.rows, 2)
        XCTAssertEqual(result.width, 2 * 320 + 3 * 8)
        XCTAssertEqual(result.height, 2 * 180 + 3 * 8)
        XCTAssertEqual(result.frames.count, 4)
        XCTAssertEqual(result.frames[0].timelineTime, 0.1, accuracy: 1e-6)
        XCTAssertEqual(result.frames[2].timelineTime, 1.2, accuracy: 1e-6)
        XCTAssertGreaterThan(result.frames[2].zoom, 1.5)
        XCTAssertEqual(result.frames[2].tilt["rotateY"] ?? 0, 20, accuracy: 1e-6)

        let pngSrc = try XCTUnwrap(CGImageSourceCreateWithURL(pngOut as CFURL, nil))
        let pngImg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(pngSrc, 0, nil))
        XCTAssertEqual(pngImg.width, result.width)
        XCTAssertEqual(pngImg.height, result.height)

        // JPEG output with 5 frames and explicit 3 columns -> 3x2 grid.
        let jpgOut = pkg.deletingLastPathComponent().appendingPathComponent("grid.jpg")
        let jpgRes = try await RenderService.renderGrid(
            project: project, packageURL: pkg, times: [0.1, 0.4, 0.8, 1.2, 1.7],
            tileWidth: 320, columns: 3, aspect: "16:9", out: jpgOut
        )
        XCTAssertEqual(jpgRes.columns, 3)
        XCTAssertEqual(jpgRes.rows, 2)
        XCTAssertEqual(jpgRes.width, 3 * 320 + 4 * 8)
        XCTAssertEqual(jpgRes.height, 2 * 180 + 3 * 8)
        let jpgSrc = try XCTUnwrap(CGImageSourceCreateWithURL(jpgOut as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(jpgSrc) as String?, "public.jpeg")

        // Validation errors.
        do {
            _ = try await RenderService.renderGrid(project: project, packageURL: pkg, times: [], tileWidth: 320, columns: nil, aspect: nil, out: pngOut)
            XCTFail("expected invalidValue")
        } catch let e as LaochenError { XCTAssertEqual(e.code, .invalidValue) }

        do {
            let tooMany = (0..<26).map { Double($0) * 0.05 }
            _ = try await RenderService.renderGrid(project: project, packageURL: pkg, times: tooMany, tileWidth: 320, columns: nil, aspect: nil, out: pngOut)
            XCTFail("expected invalidValue")
        } catch let e as LaochenError { XCTAssertEqual(e.code, .invalidValue) }

        do {
            _ = try await RenderService.renderGrid(project: project, packageURL: pkg, times: [0.2], tileWidth: 320, columns: 0, aspect: nil, out: pngOut)
            XCTFail("expected invalidValue")
        } catch let e as LaochenError { XCTAssertEqual(e.code, .invalidValue) }
    }

    func testRenderLayersAndRangeTimesAndJPEGFrame() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        var (pkg, project) = try Fixture.makePackage(in: try makeTempDirectory(), seconds: 2, cursor: cursorTrack())
        try project.run(#"[{"op":"zoom.add","start":0.2,"end":1.8,"at":[0.5,0.5],"scale":2,"source":true}]"#)
        try project.run(#"[{"op":"tilt.add","start":0.2,"end":1.8,"rotateY":20,"source":true}]"#)

        let cleanProj = RenderService.applyLayer(.clean, to: project)
        XCTAssertEqual(cleanProj.style.padding, 0)
        XCTAssertTrue(cleanProj.style.paddings.isEmpty)
        XCTAssertEqual(cleanProj.style.cornerRadius, 0)
        XCTAssertEqual(cleanProj.style.shadow.radius, 0)
        XCTAssertFalse(cleanProj.cursor.visible)
        XCTAssertNil(cleanProj.sources.camera)
        XCTAssertTrue(cleanProj.zoomSegments.isEmpty)
        XCTAssertTrue(cleanProj.tiltSegments.isEmpty)

        let cursorProj = RenderService.applyLayer(.cursor, to: project)
        XCTAssertTrue(cursorProj.cursor.visible)
        XCTAssertTrue(cursorProj.zoomSegments.isEmpty)

        // Clean frame in JPEG format fills the corner with the red screen source (no blue padding).
        let jpgOut = pkg.deletingLastPathComponent().appendingPathComponent("clean.jpg")
        let cleanRes = try await RenderService.renderFrame(
            project: project, packageURL: pkg, time: 0.5,
            canvas: CanvasSize(width: 640, height: 360), output: jpgOut, layer: .clean
        )
        XCTAssertEqual(cleanRes.layer, "clean")
        XCTAssertEqual(cleanRes.width, 640)
        XCTAssertEqual(cleanRes.height, 360)
        XCTAssertGreaterThan(cleanRes.bytes, 0)
        XCTAssertFalse(cleanRes.cursorVisible)
        let jpgSrc = try XCTUnwrap(CGImageSourceCreateWithURL(jpgOut as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(jpgSrc) as String?, "public.jpeg")

        // Cursor layer reports cursorVisible = true.
        let cursorOut = pkg.deletingLastPathComponent().appendingPathComponent("cursor.png")
        let cursorRes = try await RenderService.renderFrame(
            project: project, packageURL: pkg, time: 0.5,
            canvas: CanvasSize(width: 640, height: 360), output: cursorOut, layer: .cursor
        )
        XCTAssertEqual(cursorRes.layer, "cursor")
        XCTAssertTrue(cursorRes.cursorVisible)

        // rangeTimes tests
        let stepped = try RenderService.rangeTimes(from: 0, to: 10, every: 5)
        XCTAssertEqual(stepped, [0, 5, 10])
        let capped = try RenderService.rangeTimes(from: 0, to: 100, every: 1, maxFrames: 25)
        XCTAssertEqual(capped.count, 25)
        XCTAssertEqual(capped.first ?? -1, 0, accuracy: 1e-9)
        XCTAssertEqual(capped.last ?? -1, 100, accuracy: 1e-9)
        XCTAssertThrowsCode(try RenderService.rangeTimes(from: 5, to: 2, every: 1), .invalidRange)
        XCTAssertThrowsCode(try RenderService.rangeTimes(from: 0, to: 5, every: 0), .invalidValue)
    }

    func testGifExporterProducesValidAnimatedGif() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        let dir = try makeTempDirectory()
        var (pkg, project) = try Fixture.makePackage(in: dir, seconds: 2, cursor: cursorTrack())
        try project.run(#"[{"op":"zoom.add","start":0.4,"end":1.6,"at":[0.5,0.5],"scale":2,"source":true}]"#)

        let out = dir.appendingPathComponent("demo.gif")
        let res = try await GifExporter.export(
            project: project, packageURL: pkg, out: out,
            range: 0.2...1.2, aspect: "16:9", width: 320, fps: 10, layer: .composed
        )
        XCTAssertEqual(res.format, "gif")
        XCTAssertEqual(res.width, 320)
        XCTAssertEqual(res.height, 180)
        XCTAssertEqual(res.fps, 10)
        XCTAssertEqual(res.frames, 10)
        XCTAssertEqual(res.duration, 1.0, accuracy: 1e-9)
        XCTAssertEqual(res.layer, "composed")
        XCTAssertGreaterThan(res.bytes, 0)

        let src = try XCTUnwrap(CGImageSourceCreateWithURL(out as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(src) as String?, "com.compuserve.gif")
        XCTAssertEqual(CGImageSourceGetCount(src), 10)
        let img = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
        XCTAssertEqual(img.width, 320)
        XCTAssertEqual(img.height, 180)

        // Validation errors
        do {
            _ = try await GifExporter.export(project: project, packageURL: pkg, out: out, range: nil, aspect: nil, width: 320, fps: 60)
            XCTFail("expected invalidValue")
        } catch let e as LaochenError { XCTAssertEqual(e.code, .invalidValue) }

        do {
            _ = try await GifExporter.export(project: project, packageURL: pkg, out: out, range: nil, aspect: nil, width: 100, fps: 12)
            XCTFail("expected invalidValue")
        } catch let e as LaochenError { XCTAssertEqual(e.code, .invalidValue) }
    }
}

final class ExportTests: XCTestCase {
    private func tracks(_ url: URL) async throws -> (video: AVAssetTrack, audio: [AVAssetTrack], asset: AVURLAsset) {
        let asset = AVURLAsset(url: url)
        let video = try await asset.loadTracks(withMediaType: .video)
        return (try XCTUnwrap(video.first), try await asset.loadTracks(withMediaType: .audio), asset)
    }

    private func rms(of track: AVAssetTrack, asset: AVAsset, from: Double, to: Double) throws -> Double {
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(out)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 600), end: CMTime(seconds: to, preferredTimescale: 600))
        XCTAssertTrue(reader.startReading())
        var sum = 0.0, n = 0.0
        while let sb = out.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(sb) {
            var length = 0
            var ptr: UnsafeMutablePointer<Int8>?
            CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &ptr)
            let floats = UnsafeBufferPointer(start: UnsafeRawPointer(ptr!).assumingMemoryBound(to: Float.self), count: length / 4)
            for f in floats { sum += Double(f * f); n += 1 }
        }
        return n > 0 ? (sum / n).squareRoot() : 0
    }

    func testExportsH264WithAudioAtTheTimelineDuration() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        let dir = try makeTempDirectory()
        var (pkg, project) = try Fixture.makePackage(in: dir, seconds: 3, audio: true,
                                                     cursor: CursorTrack(meta: nil, events: [.move(t: 0, nx: 0.3, ny: 0.3), .move(t: 3, nx: 0.7, ny: 0.6)]))
        // 3 s source: 0...1 at 1x, 1...2 cut, 2...3 at 2x -> 1 + 0.5 = 1.5 s timeline.
        try project.run(#"[{"op":"edit.speed","start":2,"end":3,"factor":2,"source":true},{"op":"edit.delete-range","start":1,"end":2,"source":true}]"#)
        XCTAssertEqual(project.timelineDuration, 1.5, accuracy: 1e-9)

        let out = dir.appendingPathComponent("out.mp4")
        final class Progress: @unchecked Sendable { var last = 0.0 }
        let seen = Progress()
        let options = ExportOptions(output: out, codec: .h264, canvas: CanvasSize(width: 320, height: 180), fps: 30)
        let result = try await Exporter.export(project: project, packageURL: pkg, options: options) { seen.last = $0.fraction }
        XCTAssertEqual(result.frames, 45)
        XCTAssertTrue(result.hasAudio)
        XCTAssertEqual(seen.last, 1, accuracy: 1e-9)

        let (video, audio, asset) = try await tracks(out)
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, 1.5, accuracy: 0.06)
        let rate = try await video.load(.nominalFrameRate)
        XCTAssertEqual(rate, 30, accuracy: 0.5)
        let size = try await video.load(.naturalSize)
        XCTAssertEqual(Int(size.width), 320)
        XCTAssertEqual(Int(size.height), 180)
        let descriptions = try await video.load(.formatDescriptions)
        XCTAssertEqual(CMFormatDescriptionGetMediaSubType(descriptions[0]), kCMVideoCodecType_H264)
        XCTAssertEqual(audio.count, 1)
        let audioDuration = try await audio[0].load(.timeRange).duration.seconds
        XCTAssertEqual(audioDuration, 1.5, accuracy: 0.1)
        XCTAssertGreaterThan(try rms(of: audio[0], asset: asset, from: 0.1, to: 1.4), 0.05, "mic + system are audible")
    }

    func testHEVCRangeMuteAndFastClipsAreSilent() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        let dir = try makeTempDirectory()
        var (pkg, project) = try Fixture.makePackage(in: dir, seconds: 3, audio: true)
        try project.run(#"[{"op":"edit.speed","start":1,"end":2,"factor":8,"source":true}]"#)  // 0...1 @1x, 1...2 @8x (0.125 s), 2...3 @1x
        XCTAssertEqual(project.timelineDuration, 2.125, accuracy: 1e-9)
        let out = dir.appendingPathComponent("hevc.mp4")
        // Range 0.5 ... 1.5 covers the second half of clip 1, the 8x clip and a bit of clip 3.
        let options = ExportOptions(output: out, codec: .hevc, canvas: CanvasSize(width: 320, height: 180), fps: 24, range: 0.5...1.5)
        let result = try await Exporter.export(project: project, packageURL: pkg, options: options) { _ in }
        XCTAssertEqual(result.frames, 24)
        XCTAssertNotNil(result.audioNote, "fast clips are silent and the result says so")
        let (video, audio, asset) = try await tracks(out)
        let hevcDuration = try await asset.load(.duration).seconds
        XCTAssertEqual(hevcDuration, 1.0, accuracy: 0.08)
        let descriptions = try await video.load(.formatDescriptions)
        XCTAssertEqual(CMFormatDescriptionGetMediaSubType(descriptions[0]), kCMVideoCodecType_HEVC)
        XCTAssertEqual(audio.count, 1)
        XCTAssertGreaterThan(try rms(of: audio[0], asset: asset, from: 0.05, to: 0.45), 0.05, "normal speed has sound")
        XCTAssertLessThan(try rms(of: audio[0], asset: asset, from: 0.55, to: 0.62), 0.005, "the 8x clip (0.5 ... 0.625 s of the export) is silent")

        // Muting both tracks leaves no audio track.
        project.audio.mic.muted = true
        project.audio.system.muted = true
        let mutedOut = dir.appendingPathComponent("muted.mp4")
        let muted = try await Exporter.export(project: project, packageURL: pkg,
                                              options: ExportOptions(output: mutedOut, codec: .h264, canvas: CanvasSize(width: 320, height: 180), fps: 24, range: 0...1)) { _ in }
        XCTAssertFalse(muted.hasAudio)
        let (_, noAudio, _) = try await tracks(mutedOut)
        XCTAssertTrue(noAudio.isEmpty)
    }

    func testBadRangeAndCancel() async throws {
        try XCTSkipIf(MetalContext.shared == nil, "no Metal device")
        let dir = try makeTempDirectory()
        let (pkg, project) = try Fixture.makePackage(in: dir, seconds: 2)
        let out = dir.appendingPathComponent("x.mp4")
        let canvas = CanvasSize(width: 320, height: 180)
        do {
            _ = try await Exporter.export(project: project, packageURL: pkg, options: ExportOptions(output: out, codec: .h264, canvas: canvas, fps: 30, range: 1...5)) { _ in }
            XCTFail("expected an error")
        } catch let e as LaochenError { XCTAssertEqual(e.code, .invalidRange) }
        let flag = CancellationFlag()
        flag.cancel()
        do {
            _ = try await Exporter.export(project: project, packageURL: pkg, options: ExportOptions(output: out, codec: .h264, canvas: canvas, fps: 30), cancel: flag) { _ in }
            XCTFail("expected cancellation")
        } catch let e as LaochenError { XCTAssertEqual(e.code, .exportCancelled) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path), "no partial file is left behind")
    }
}
