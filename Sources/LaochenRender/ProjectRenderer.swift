import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import LaochenCore
import Metal
import UniformTypeIdentifiers

/// The one renderer: preview, `render --frame` and export all go through it.
///
/// Composition is pure (`FrameComposer`: project + time -> `FrameDescription`). This class fetches the
/// source frame, and draws the description with Metal into any `MTLTexture` of format
/// `MetalContext.outputFormat`, so a GUI can pass an MTKView drawable's texture (`encode(_:source:target:commandBuffer:)`)
/// and own presentation. Not thread-safe: one instance per consumer, used from one thread at a time.
public final class ProjectRenderer {
    public let context: MetalContext
    public let packageURL: URL
    public private(set) var composer: FrameComposer
    public let video: SourceVideo
    /// `camera.mov`, nil when the project has no camera or the file cannot be read (then no webcam is drawn).
    public let cameraVideo: SourceVideo?
    /// Replacement videos opened from `media/` keyed by package-relative path (`media/...`).
    private var assetVideos: [String: SourceVideo]

    private var textureCache: CVMetalTextureCache?
    private var backgroundTextures: [String: (MTLTexture, SIMD2<Float>)] = [:]
    private var framesSinceFlush = 0
    private var overlay: MTLTexture?
    /// The camera frame copied into a texture with mip levels, so a 1760 px picture shrunk into a small window is filtered.
    private var cameraMip: MTLTexture?
    /// Motion-blur exposure in timeline seconds. Export sets it from its frame rate (180 degrees: half a frame).
    public var shutter: Double = FrameComposer.defaultShutter

    public static func open(project: Project, packageURL: URL, cursorTrack: CursorTrack?,
                            context: MetalContext? = nil) async throws -> sending ProjectRenderer {
        guard let ctx = context ?? MetalContext.shared else { throw LaochenError(.renderFailed, "No Metal device is available.") }
        let video = try await SourceVideo.open(url: packageURL.appendingPathComponent(project.sources.screen.file))
        var camera: SourceVideo?
        if let source = project.sources.camera {
            camera = try? await SourceVideo.open(url: packageURL.appendingPathComponent(source.file), label: "camera")
        }
        var assetVideos: [String: SourceVideo] = [:]
        let neededIds = Set((project.trackOverrides.screen + project.trackOverrides.camera).map(\.assetId))
        for asset in project.mediaAssets where asset.kind == .video && neededIds.contains(asset.id) {
            if assetVideos[asset.file] == nil,
               let opened = try? await SourceVideo.open(url: packageURL.appendingPathComponent(asset.file), label: asset.displayName) {
                assetVideos[asset.file] = opened
            }
        }
        return ProjectRenderer(context: ctx, project: project, packageURL: packageURL, cursorTrack: cursorTrack, video: video,
                               cameraVideo: camera, assetVideos: assetVideos)
    }

    init(context: MetalContext, project: Project, packageURL: URL, cursorTrack: CursorTrack?, video: SourceVideo,
         cameraVideo: SourceVideo? = nil, assetVideos: [String: SourceVideo] = [:]) {
        self.context = context
        self.packageURL = packageURL
        self.video = video
        self.cameraVideo = cameraVideo
        self.assetVideos = assetVideos
        composer = FrameComposer(project: project, cursor: cursorTrack)
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, context.device, nil, &textureCache)
    }

    /// Swaps in an edited project (and its cursor track) without reopening the base video.
    public func update(project: Project, cursorTrack: CursorTrack?) {
        composer = FrameComposer(project: project, cursor: cursorTrack)
    }

    /// Returns `(asset.file, absoluteURL)` pairs for replacement videos not yet opened.
    public func missingVideoAssets(for project: Project) -> [(file: String, url: URL)] {
        let neededIds = Set((project.trackOverrides.screen + project.trackOverrides.camera).map(\.assetId))
        var out: [(String, URL)] = []
        var seen = Set<String>()
        for asset in project.mediaAssets where asset.kind == .video && neededIds.contains(asset.id) {
            if assetVideos[asset.file] == nil && seen.insert(asset.file).inserted {
                out.append((asset.file, packageURL.appendingPathComponent(asset.file)))
            }
        }
        return out
    }

    /// Registers a previously opened replacement `SourceVideo` for `asset.file`.
    public func registerAssetVideo(_ video: SourceVideo, forFile file: String) {
        assetVideos[file] = video
    }

    /// Opens any newly referenced replacement video assets in `media/` (safe to call off the main thread).
    public static func openVideoAssets(for project: Project, packageURL: URL) async -> [(file: String, video: SourceVideo)] {
        let neededIds = Set((project.trackOverrides.screen + project.trackOverrides.camera).map(\.assetId))
        var opened: [(String, SourceVideo)] = []
        var seen = Set<String>()
        for asset in project.mediaAssets where asset.kind == .video && neededIds.contains(asset.id) {
            guard seen.insert(asset.file).inserted else { continue }
            if let v = try? await SourceVideo.open(url: packageURL.appendingPathComponent(asset.file), label: asset.displayName) {
                opened.append((asset.file, v))
            }
        }
        return opened
    }

    /// Resolves which `SourceVideo` and asset timestamp should supply a frame at `sourceTime`.
    public func resolveSource(track: TrackKind, atSourceTime sourceTime: Double) -> (video: SourceVideo?, time: Double) {
        let base: SourceVideo? = track == .screen ? video : cameraVideo
        if let ov = project.trackOverride(for: track, atSourceTime: sourceTime),
           let asset = project.mediaAsset(id: ov.assetId),
           let ovVideo = assetVideos[asset.file] {
            switch ov.assetTime(atSourceTime: sourceTime) {
            case .sample(let t, _, _):
                return (ovVideo, min(max(0, t), max(0, ovVideo.duration)))
            case .ended:
                return (base, sourceTime)
            }
        }
        return (base, sourceTime)
    }

    public var project: Project { composer.project }

    public func compose(timelineTime: Double, canvas: CanvasSize) throws -> FrameDescription {
        let loc = project.timeMap.source(forTimeline: timelineTime) ?? project.timeMap.source(forTimeline: timelineTime, edge: .end)
        let screenSize: CGSize
        let camSize: CGSize?
        if let s = loc?.source {
            let screenSrc = resolveSource(track: .screen, atSourceTime: s)
            screenSize = screenSrc.video?.naturalSize ?? video.naturalSize
            let camSrc = resolveSource(track: .camera, atSourceTime: s)
            camSize = camSrc.video?.naturalSize
        } else {
            screenSize = video.naturalSize
            camSize = cameraVideo?.naturalSize
        }
        return try composer.compose(timelineTime: timelineTime, canvas: canvas, sourceSize: screenSize,
                                    cameraSize: camSize, shutter: shutter)
    }

    // MARK: Rendering

    /// Renders one frame into a pixel buffer (BGRA, Metal compatible) and waits for the GPU.
    @discardableResult
    public func render(timelineTime: Double, canvas: CanvasSize, into pixelBuffer: CVPixelBuffer) throws -> FrameDescription {
        let (texture, hold) = try targetTexture(for: pixelBuffer)
        let description = try render(timelineTime: timelineTime, canvas: canvas, into: texture)
        withExtendedLifetime(hold) {}
        return description
    }

    /// Renders one frame into a texture and waits for the GPU.
    @discardableResult
    public func render(timelineTime: Double, canvas: CanvasSize, into target: MTLTexture) throws -> FrameDescription {
        let description = try compose(timelineTime: timelineTime, canvas: canvas)
        let screenSrc = resolveSource(track: .screen, atSourceTime: description.sourceTime)
        let frame = try screenSrc.video?.frame(at: screenSrc.time)
        guard let cb = context.queue.makeCommandBuffer() else { throw LaochenError(.renderFailed, "No command buffer.") }
        var hold: CVMetalTexture?
        var sourceTex: MTLTexture?
        if let frame { let (t, c) = try makeTexture(for: frame); sourceTex = t; hold = c }
        var cameraHold: CVMetalTexture?
        var cameraTex: MTLTexture?
        if description.webcam != nil {
            let camSrc = resolveSource(track: .camera, atSourceTime: description.sourceTime)
            if let buffer = try? camSrc.video?.frame(at: camSrc.time) {
                let (t, c) = try makeTexture(for: buffer); cameraTex = t; cameraHold = c
            }
        }
        try encode(description, source: sourceTex, camera: cameraTex, target: target, commandBuffer: cb)
        cb.commit()
        cb.waitUntilCompleted()
        withExtendedLifetime(hold) {}
        withExtendedLifetime(cameraHold) {}
        if cb.status == .error { throw LaochenError(.renderFailed, "GPU error: \(cb.error?.localizedDescription ?? "unknown")") }
        framesSinceFlush += 1
        if framesSinceFlush >= 60, let cache = textureCache {
            CVMetalTextureCacheFlush(cache, 0)
            framesSinceFlush = 0
        }
        return description
    }

    /// Draws a composed frame into `target`. The caller owns the command buffer (commit, present, wait).
    /// `source` is the screen frame texture for `description.sourceTime` (nil draws a placeholder card).
    /// `camera` is the camera frame texture for the same source time (`cameraVideo.frame(at:)`); nil draws the webcam
    /// as a dark placeholder. Without `description.webcam` it is not used.
    public func encode(_ f: FrameDescription, source: MTLTexture?, camera: MTLTexture? = nil, target: MTLTexture,
                       commandBuffer: MTLCommandBuffer) throws {
        var maskedSource = source
        if let source, !f.masks.isEmpty {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: MetalContext.outputFormat,
                width: source.width, height: source.height, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .private
            guard let first = context.device.makeTexture(descriptor: descriptor),
                  let second = context.device.makeTexture(descriptor: descriptor) else {
                throw LaochenError(.renderFailed, "Could not allocate privacy mask textures.")
            }
            for (index, mask) in f.masks.enumerated() {
                let destination = index.isMultiple(of: 2) ? first : second
                let maskPass = MTLRenderPassDescriptor()
                maskPass.colorAttachments[0].texture = destination
                maskPass.colorAttachments[0].loadAction = .dontCare
                maskPass.colorAttachments[0].storeAction = .store
                guard let maskEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: maskPass) else {
                    throw LaochenError(.renderFailed, "Could not create privacy mask encoder.")
                }
                var data = MaskData(rect: SIMD4(Float(mask.rect.x), Float(mask.rect.y), Float(mask.rect.z), Float(mask.rect.w)),
                    params: SIMD4(mask.style == .mosaic ? 0 : 1, Float(mask.intensity), Float(mask.opacity), 0))
                maskEncoder.setRenderPipelineState(context.maskPipeline)
                maskEncoder.setFragmentBytes(&data, length: MemoryLayout<MaskData>.stride, index: 0)
                maskEncoder.setFragmentTexture(maskedSource, index: 0)
                maskEncoder.setFragmentSamplerState(context.sampler, index: 0)
                maskEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                maskEncoder.endEncoding()
                maskedSource = destination
            }
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            throw LaochenError(.renderFailed, "No render encoder.")
        }
        enc.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(f.canvas.width), height: Double(f.canvas.height), znear: 0, zfar: 1))

        // Scene: background, shadow, card (averaged over its motion-blur sub-samples).
        var u = SceneUniforms()
        u.canvasSize = SIMD2(Float(f.canvas.width), Float(f.canvas.height))
        u.halfCard = SIMD2(Float(f.cardSize.x / 2), Float(f.cardSize.y / 2))
        u.cornerRadius = Float(f.cornerRadius)
        u.shadowSigma = Float(f.shadowRadius / 2)
        u.shadowOpacity = Float(f.shadowOpacity)
        u.shadowOffsetY = Float(f.shadowOffsetY)
        u.edgeWidth = Float(max(1, 1.2 * f.canvas.styleUnit))
        u.hasSource = source == nil ? 0 : 1
        u.cardOpacity = Float(f.cardOpacity)
        if let source { u.srcSize = SIMD2(Float(source.width), Float(source.height)) }
        var maskBuffer = [MaskData()]
        u.maskCount = 0 // Masks are already applied to the source by the ordered passes above.
        let samples = f.cardSamples.isEmpty ? [f.canvasToLocal] : f.cardSamples
        var mats = samples.map { m in
            InvMat(r0: SIMD4(Float(m[0, 0]), Float(m[0, 1]), Float(m[0, 2]), 0),
                   r1: SIMD4(Float(m[1, 0]), Float(m[1, 1]), Float(m[1, 2]), 0),
                   r2: SIMD4(Float(m[2, 0]), Float(m[2, 1]), Float(m[2, 2]), 0))
        }
        u.sampleCount = Int32(mats.count)
        var colors = [SIMD4<Float>](repeating: SIMD4(0, 0, 0, 1), count: 8)
        var bgTexture = context.blankTexture
        switch f.background.type {
        case .solid, .gradient:
            let hex = f.background.colors ?? ["#000000"]
            for (i, c) in hex.prefix(8).enumerated() { colors[i] = Self.parseHex(c) }
            u.bgKind = f.background.type == .solid ? 0 : 1
            u.bgCount = Int32(min(max(hex.count, 1), 8))
            if u.bgKind == 1 && u.bgCount < 2 { u.bgKind = 0 }
        case .image:
            if let path = f.background.path, let (tex, size) = backgroundImage(path) {
                bgTexture = tex
                u.bgKind = 2
                u.bgImageSize = size
            } else {
                colors[0] = SIMD4(0.1, 0.1, 0.12, 1)
            }
        }
        enc.setRenderPipelineState(context.scenePipeline)
        enc.setFragmentBytes(&u, length: MemoryLayout<SceneUniforms>.stride, index: 0)
        colors.withUnsafeBytes { enc.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1) }
        mats.withUnsafeMutableBytes { enc.setFragmentBytes($0.baseAddress!, length: $0.count, index: 2) }
        guard let maskGPUBuffer = maskBuffer.withUnsafeBytes({ bytes in
            context.device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
        }) else {
            enc.endEncoding()
            throw LaochenError(.renderFailed, "Could not allocate privacy mask buffer.")
        }
        enc.setFragmentBuffer(maskGPUBuffer, offset: 0, index: 3)
        enc.setFragmentTexture(maskedSource ?? context.blankTexture, index: 0)
        enc.setFragmentTexture(bgTexture, index: 1)
        enc.setFragmentSamplerState(context.sampler, index: 0)
        enc.setFragmentSamplerState(context.spriteSampler, index: 1)   // trilinear: a 4K wallpaper on a 1080p canvas
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()

        try encodeSprites(f, canvasSize: u.canvasSize, target: target, commandBuffer: commandBuffer)
        if let webcam = f.webcam { try encodeWebcam(f, webcam, camera: camera, target: target, commandBuffer: commandBuffer) }
    }

    /// Sprites: click effects, then the cursor's exposures, summed into the overlay through the card's transform.
    private func encodeSprites(_ f: FrameDescription, canvasSize: SIMD2<Float>, target: MTLTexture, commandBuffer: MTLCommandBuffer) throws {
        let cursorSamples = f.cursorSamples
        let cardOpacity = Float(f.cardOpacity)
        guard !f.clicks.isEmpty || !cursorSamples.isEmpty, cardOpacity > 0.002 else { return }
        let overlay = try overlayTexture(width: f.canvas.width, height: f.canvas.height)
        let opass = MTLRenderPassDescriptor()
        opass.colorAttachments[0].texture = overlay
        opass.colorAttachments[0].loadAction = .clear
        opass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        opass.colorAttachments[0].storeAction = .store
        guard let senc = commandBuffer.makeRenderCommandEncoder(descriptor: opass) else {
            throw LaochenError(.renderFailed, "No render encoder.")
        }
        senc.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(f.canvas.width), height: Double(f.canvas.height), znear: 0, zfar: 1))
        senc.setRenderPipelineState(context.spritePipeline)
        senc.setFragmentSamplerState(context.spriteSampler, index: 0)
        func base(_ h: Matrix3) -> SpriteUniforms {
            var s = SpriteUniforms()
            s.row0 = SIMD4(Float(h[0, 0]), Float(h[0, 1]), Float(h[0, 2]), 0)
            s.row1 = SIMD4(Float(h[1, 0]), Float(h[1, 1]), Float(h[1, 2]), 0)
            s.row2 = SIMD4(Float(h[2, 0]), Float(h[2, 1]), Float(h[2, 2]), 0)
            s.canvasSize = canvasSize
            return s
        }
        for click in f.clicks {
            var s = base(f.localToCanvas)
            s.center = SIMD2(Float(click.center.x), Float(click.center.y))
            s.pivot = s.center
            s.halfSize = Float(click.halfSize)
            s.progress = Float(click.progress)
            s.kind = click.effect == .pulse ? 2 : 1
            s.color = click.effect == .pulse ? SIMD4(0.35, 0.6, 1.0, cardOpacity) : SIMD4(0.25, 0.55, 1.0, cardOpacity)
            senc.setVertexBytes(&s, length: MemoryLayout<SpriteUniforms>.stride, index: 0)
            senc.setFragmentBytes(&s, length: MemoryLayout<SpriteUniforms>.stride, index: 0)
            senc.setFragmentTexture(context.blankTexture, index: 0)
            senc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        let weight = 1 / Float(max(cursorSamples.count, 1))
        for sample in cursorSamples {
            let cursor = sample.sprite
            var s = base(sample.localToCanvas)
            s.center = SIMD2(Float(cursor.center.x), Float(cursor.center.y))
            s.pivot = SIMD2(Float(cursor.pivot.x), Float(cursor.pivot.y))
            s.rotation = Float(cursor.rotation)
            s.halfSize = Float(cursor.halfSize)
            s.kind = 0
            s.color = SIMD4(1, 1, 1, Float(cursor.opacity) * weight * cardOpacity)
            senc.setVertexBytes(&s, length: MemoryLayout<SpriteUniforms>.stride, index: 0)
            senc.setFragmentBytes(&s, length: MemoryLayout<SpriteUniforms>.stride, index: 0)
            senc.setFragmentTexture(context.cursorTextures[cursor.shape], index: 0)
            senc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        senc.endEncoding()

        let cpass = MTLRenderPassDescriptor()
        cpass.colorAttachments[0].texture = target
        cpass.colorAttachments[0].loadAction = .load
        cpass.colorAttachments[0].storeAction = .store
        guard let cenc = commandBuffer.makeRenderCommandEncoder(descriptor: cpass) else {
            throw LaochenError(.renderFailed, "No render encoder.")
        }
        cenc.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(f.canvas.width), height: Double(f.canvas.height), znear: 0, zfar: 1))
        cenc.setRenderPipelineState(context.overlayPipeline)
        cenc.setFragmentTexture(overlay, index: 0)
        cenc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        cenc.endEncoding()
    }

    /// The webcam pass: shadow and picture over everything drawn so far.
    private func encodeWebcam(_ f: FrameDescription, _ sprite: WebcamSprite, camera: MTLTexture?, target: MTLTexture,
                              commandBuffer: MTLCommandBuffer) throws {
        var picture = context.blankTexture
        var hasPicture: Int32 = 0
        if let camera, let mip = try mippedCamera(camera, commandBuffer: commandBuffer) { picture = mip; hasPicture = 1 }
        var u = WebcamUniforms()
        u.canvasSize = SIMD2(Float(f.canvas.width), Float(f.canvas.height))
        u.count = Int32(max(sprite.samples.count, 1))
        u.mirror = sprite.mirror ? 1 : 0
        u.hasPicture = hasPicture
        u.shadowSigma = Float(sprite.shadowRadius / 2)
        u.shadowOpacity = Float(sprite.shadowOpacity)
        u.shadowOffsetY = Float(sprite.shadowOffsetY)
        u.edgeWidth = Float(max(1, 1.2 * f.canvas.styleUnit))
        u.borderWidth = sprite.border ? Float(max(1.0, 2.5 * f.canvas.styleUnit)) : 0
        var samples = (sprite.samples.isEmpty ? [sprite.pose] : sprite.samples).map { p in
            WebcamSampleData(
                rect: SIMD4(Float(p.rect.center.x), Float(p.rect.center.y), Float(p.rect.width / 2), Float(p.rect.height / 2)),
                crop: SIMD4(Float(p.crop.x), Float(p.crop.y), Float(p.crop.width), Float(p.crop.height)),
                params: SIMD4(Float(p.cornerRadius), Float(p.opacity), Float(p.shadowScale), Float(p.borderOpacity)))
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .load
        pass.colorAttachments[0].storeAction = .store
        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            throw LaochenError(.renderFailed, "No render encoder.")
        }
        enc.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(f.canvas.width), height: Double(f.canvas.height), znear: 0, zfar: 1))
        enc.setRenderPipelineState(context.webcamPipeline)
        enc.setFragmentBytes(&u, length: MemoryLayout<WebcamUniforms>.stride, index: 0)
        samples.withUnsafeMutableBytes { enc.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1) }
        enc.setFragmentTexture(picture, index: 0)
        enc.setFragmentSamplerState(context.spriteSampler, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }

    /// Copies a camera frame into the renderer's own texture and builds its mip chain.
    private func mippedCamera(_ camera: MTLTexture, commandBuffer: MTLCommandBuffer) throws -> MTLTexture? {
        let w = camera.width, h = camera.height
        if cameraMip == nil || cameraMip!.width != w || cameraMip!.height != h {
            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: true)
            td.usage = [.shaderRead]
            td.storageMode = .private
            guard let t = context.device.makeTexture(descriptor: td) else { throw LaochenError(.renderFailed, "Cannot allocate the camera texture.") }
            cameraMip = t
        }
        guard let mip = cameraMip, let blit = commandBuffer.makeBlitCommandEncoder() else {
            throw LaochenError(.renderFailed, "No blit encoder.")
        }
        blit.copy(from: camera, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: w, height: h, depth: 1), to: mip, destinationSlice: 0, destinationLevel: 0,
                  destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.generateMipmaps(for: mip)
        blit.endEncoding()
        return mip
    }

    private func overlayTexture(width: Int, height: Int) throws -> MTLTexture {
        if let o = overlay, o.width == width, o.height == height { return o }
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: MetalContext.overlayFormat, width: width, height: height, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]
        td.storageMode = .private
        guard let t = context.device.makeTexture(descriptor: td) else { throw LaochenError(.renderFailed, "Cannot allocate the overlay texture.") }
        overlay = t
        return t
    }

    // MARK: Textures

    /// A Metal texture over a decoded source frame. Keep the returned `CVMetalTexture` alive until the GPU is done.
    public func sourceTexture(for buffer: CVPixelBuffer) throws -> (MTLTexture, CVMetalTexture) {
        try makeTexture(for: buffer)
    }

    private func targetTexture(for buffer: CVPixelBuffer) throws -> (MTLTexture, CVMetalTexture) {
        try makeTexture(for: buffer)
    }

    private func makeTexture(for buffer: CVPixelBuffer) throws -> (MTLTexture, CVMetalTexture) {
        guard let cache = textureCache else { throw LaochenError(.renderFailed, "No texture cache.") }
        var cv: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, buffer, nil, MetalContext.outputFormat,
            CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), 0, &cv)
        guard status == kCVReturnSuccess, let cv, let tex = CVMetalTextureGetTexture(cv) else {
            throw LaochenError(.renderFailed, "Could not wrap a pixel buffer as a Metal texture (\(status)).")
        }
        return (tex, cv)
    }

    private func backgroundImage(_ path: String) -> (MTLTexture, SIMD2<Float>)? {
        if let cached = backgroundTextures[path] { return cached }
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : packageURL.appendingPathComponent(path)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let ok = bytes.withUnsafeMutableBytes { raw -> Bool in
            let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: true)
        guard let tex = context.device.makeTexture(descriptor: td) else { return nil }
        bytes.withUnsafeBytes { tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w * 4) }
        if let cb = context.queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: tex)
            blit.endEncoding()
            cb.commit()
            cb.waitUntilCompleted()
        }
        let entry = (tex, SIMD2<Float>(Float(w), Float(h)))
        backgroundTextures[path] = entry
        return entry
    }

    static func parseHex(_ text: String) -> SIMD4<Float> {
        let digits = text.dropFirst()
        guard digits.count == 6 || digits.count == 8, let v = UInt64(digits, radix: 16) else { return SIMD4(0, 0, 0, 1) }
        let shift: UInt64 = digits.count == 8 ? 8 : 0
        let rgb = digits.count == 8 ? v >> shift : v
        return SIMD4(Float((rgb >> 16) & 255) / 255, Float((rgb >> 8) & 255) / 255, Float(rgb & 255) / 255, 1)
    }

    // MARK: Stills

    /// Renders a frame and returns tightly packed BGRA bytes.
    public func renderBGRA(timelineTime: Double, canvas: CanvasSize) throws -> (bytes: [UInt8], description: FrameDescription) {
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: MetalContext.outputFormat, width: canvas.width,
                                                          height: canvas.height, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]
        td.storageMode = .shared
        guard let target = context.device.makeTexture(descriptor: td) else { throw LaochenError(.renderFailed, "Cannot allocate the output texture.") }
        let description = try render(timelineTime: timelineTime, canvas: canvas, into: target)
        var bytes = [UInt8](repeating: 0, count: canvas.width * canvas.height * 4)
        bytes.withUnsafeMutableBytes {
            target.getBytes($0.baseAddress!, bytesPerRow: canvas.width * 4, from: MTLRegionMake2D(0, 0, canvas.width, canvas.height), mipmapLevel: 0)
        }
        return (bytes, description)
    }

    /// Renders a frame and writes it as a PNG.
    @discardableResult
    public func renderPNG(timelineTime: Double, canvas: CanvasSize, to url: URL) throws -> FrameDescription {
        let (bytes, description) = try renderBGRA(timelineTime: timelineTime, canvas: canvas)
        try Self.writePNG(bgra: bytes, width: canvas.width, height: canvas.height, to: url)
        return description
    }

    public static func writePNG(bgra: [UInt8], width: Int, height: Int, to url: URL) throws {
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let provider = CGDataProvider(data: Data(bgra) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: info),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw LaochenError(.ioError, "Cannot create the PNG at \(url.path).")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw LaochenError(.ioError, "Cannot write the PNG at \(url.path).") }
    }
}

