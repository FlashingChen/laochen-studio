import CoreVideo
import Foundation
import LaochenCore
import Metal

struct SceneUniforms {
    var canvasSize = SIMD2<Float>()
    var halfCard = SIMD2<Float>()
    var cornerRadius: Float = 0
    var shadowSigma: Float = 0
    var shadowOpacity: Float = 0
    var shadowOffsetY: Float = 0
    var srcSize = SIMD2<Float>()
    var bgImageSize = SIMD2<Float>()
    var bgKind: Int32 = 0
    var bgCount: Int32 = 0
    var hasSource: Int32 = 0
    var sampleCount: Int32 = 1
    var edgeWidth: Float = 1
    /// Opacity of the card and its shadow (1 unless the webcam is growing to full).
    var cardOpacity: Float = 1
    var maskCount: Int32 = 0
    var pad2: Float = 0
}

/// One privacy mask for the scene shader: rect (x, y, w, h in normalized 0..1 screen coords),
/// params (style: 0=mosaic, 1=blur, intensity, 0, 0).
struct MaskData {
    var rect = SIMD4<Float>()
    var params = SIMD4<Float>()
}

/// One canvas-to-card-local transform for the scene shader (rows, xyz used).
struct InvMat {
    var r0 = SIMD4<Float>(), r1 = SIMD4<Float>(), r2 = SIMD4<Float>()
}

struct SpriteUniforms {
    var row0 = SIMD4<Float>(), row1 = SIMD4<Float>(), row2 = SIMD4<Float>()
    var canvasSize = SIMD2<Float>()
    var center = SIMD2<Float>()
    var halfSize: Float = 0
    var progress: Float = 0
    var kind: Int32 = 0
    var pad: Int32 = 0
    var color = SIMD4<Float>()
    var pivot = SIMD2<Float>()
    var rotation: Float = 0
    var pad2: Float = 0
}

struct WebcamUniforms {
    var canvasSize = SIMD2<Float>()
    var count: Int32 = 1
    var mirror: Int32 = 0
    var hasPicture: Int32 = 0
    var pad0: Int32 = 0, pad1: Int32 = 0, pad2: Int32 = 0
    var shadowSigma: Float = 0
    var shadowOpacity: Float = 0
    var shadowOffsetY: Float = 0
    var edgeWidth: Float = 1
    var borderWidth: Float = 0
    var pad3: Float = 0, pad4: Float = 0, pad5: Float = 0
}

/// One webcam exposure for the shader: rect (center xy, half size zw), crop (xywh), params (radius, opacity, shadow scale, border opacity).
struct WebcamSampleData {
    var rect = SIMD4<Float>(), crop = SIMD4<Float>(), params = SIMD4<Float>()
}

/// Device-level Metal state shared by every renderer: queue, compiled pipelines, samplers and the cursor
/// artwork textures. Created once (`MetalContext.shared`), never mutated afterwards.
public final class MetalContext: @unchecked Sendable {
    public let device: MTLDevice
    public let queue: MTLCommandQueue
    let maskPipeline: MTLRenderPipelineState
    let scenePipeline: MTLRenderPipelineState
    let spritePipeline: MTLRenderPipelineState
    let overlayPipeline: MTLRenderPipelineState
    let webcamPipeline: MTLRenderPipelineState
    let sampler: MTLSamplerState
    let spriteSampler: MTLSamplerState
    let cursorTextures: [CursorShape: MTLTexture]
    let blankTexture: MTLTexture
    /// Pixel format of everything the renderer draws into. Drawables of an MTKView must use it too.
    public static let outputFormat = MTLPixelFormat.bgra8Unorm
    /// Format of the sprite overlay (cursor exposures and click effects are summed into it).
    static let overlayFormat = MTLPixelFormat.rgba16Float

    public static let shared: MetalContext? = try? MetalContext()

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw LaochenError(.renderFailed, "No Metal device is available.")
        }
        self.device = device
        self.queue = queue
        let library: MTLLibrary
        do { library = try device.makeLibrary(source: ShaderSource.metal, options: nil) }
        catch { throw LaochenError(.renderFailed, "Shader compilation failed: \(error)") }

        enum Blend { case none, over, add }
        func pipeline(_ vs: String, _ fs: String, format: MTLPixelFormat, blend: Blend) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vs)
            d.fragmentFunction = library.makeFunction(name: fs)
            d.colorAttachments[0].pixelFormat = format
            if blend != .none {
                let a = d.colorAttachments[0]!
                a.isBlendingEnabled = true
                a.sourceRGBBlendFactor = .one
                a.sourceAlphaBlendFactor = .one
                a.destinationRGBBlendFactor = blend == .add ? .one : .oneMinusSourceAlpha
                a.destinationAlphaBlendFactor = blend == .add ? .one : .oneMinusSourceAlpha
            }
            do { return try device.makeRenderPipelineState(descriptor: d) }
            catch { throw LaochenError(.renderFailed, "Pipeline creation failed: \(error)") }
        }
        maskPipeline = try pipeline("sceneVS", "maskFS", format: Self.outputFormat, blend: .none)
        scenePipeline = try pipeline("sceneVS", "sceneFS", format: Self.outputFormat, blend: .none)
        spritePipeline = try pipeline("spriteVS", "spriteFS", format: Self.overlayFormat, blend: .add)
        overlayPipeline = try pipeline("sceneVS", "overlayFS", format: Self.outputFormat, blend: .over)
        webcamPipeline = try pipeline("sceneVS", "webcamFS", format: Self.outputFormat, blend: .over)

        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear; sd.magFilter = .linear
        sd.sAddressMode = .clampToEdge; sd.tAddressMode = .clampToEdge
        guard let s = device.makeSamplerState(descriptor: sd) else { throw LaochenError(.renderFailed, "Sampler creation failed.") }
        sampler = s
        sd.mipFilter = .linear
        guard let s2 = device.makeSamplerState(descriptor: sd) else { throw LaochenError(.renderFailed, "Sampler creation failed.") }
        spriteSampler = s2

        func texture(width: Int, height: Int, bytes: [UInt8], mipmapped: Bool) throws -> MTLTexture {
            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: mipmapped)
            td.usage = [.shaderRead]
            guard let t = device.makeTexture(descriptor: td) else { throw LaochenError(.renderFailed, "Texture creation failed.") }
            bytes.withUnsafeBytes {
                t.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: width * 4)
            }
            return t
        }
        var textures: [CursorShape: MTLTexture] = [:]
        for shape in CursorShape.allCases {
            textures[shape] = try texture(width: CursorArtwork.size, height: CursorArtwork.size,
                                          bytes: CursorArtwork.bitmap(for: shape), mipmapped: true)
        }
        cursorTextures = textures
        blankTexture = try texture(width: 1, height: 1, bytes: [0, 0, 0, 255], mipmapped: false)
        if let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
            for t in textures.values { blit.generateMipmaps(for: t) }
            blit.endEncoding()
            cb.commit()
            cb.waitUntilCompleted()
        }
    }
}
