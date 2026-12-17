import AppKit
import CoreGraphics
import LaochenCore
import LaochenRender
import Metal
import MetalKit

/// Draws the preview into an MTKView with the one renderer (`ProjectRenderer`): compose at the playhead,
/// fetch the source frame, encode into the drawable. Everything visual comes from `FrameComposer`.
@MainActor
final class PreviewController: NSObject, MTKViewDelegate {
    private weak var view: MTKView?
    private var renderer: ProjectRenderer?
    private var opening = false
    private var project: Project
    private var cursorTrack: CursorTrack?
    private let packageURL: URL
    private let timeProvider: @MainActor () -> Double
    private(set) var failure: String?
    var onFailure: (@MainActor (String?) -> Void)?

    init(project: Project, packageURL: URL, cursorTrack: CursorTrack?, timeProvider: @escaping @MainActor () -> Double) {
        self.project = project
        self.packageURL = packageURL
        self.cursorTrack = cursorTrack
        self.timeProvider = timeProvider
        super.init()
    }

    func attach(_ view: MTKView) {
        self.view = view
        view.device = MetalContext.shared?.device
        view.colorPixelFormat = MetalContext.outputFormat
        view.framebufferOnly = true
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        view.autoResizeDrawable = true
        view.delegate = self
        (view.layer as? CAMetalLayer)?.isOpaque = false
        openRenderer()
    }

    func update(project: Project, cursorTrack: CursorTrack?) {
        self.project = project
        self.cursorTrack = cursorTrack
        renderer?.update(project: project, cursorTrack: cursorTrack)
        redraw()
    }

    func redraw() { view?.draw() }

    private func openRenderer() {
        guard renderer == nil, !opening else { return }
        opening = true
        let p = project, url = packageURL, track = cursorTrack
        Task { [weak self] in
            do {
                let r = try await ProjectRenderer.open(project: p, packageURL: url, cursorTrack: track)
                guard let self else { return }
                self.opening = false
                r.update(project: self.project, cursorTrack: self.cursorTrack)
                self.renderer = r
                self.failure = nil
                self.onFailure?(nil)
                self.redraw()
            } catch {
                guard let self else { return }
                self.opening = false
                let message = (error as? LaochenError)?.message ?? error.localizedDescription
                self.failure = message
                self.onFailure?(message)
            }
        }
    }

    // MARK: MTKViewDelegate

    nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        MainActor.assumeIsolated { self.redraw() }
    }

    nonisolated func draw(in view: MTKView) {
        MainActor.assumeIsolated { self.drawFrame(in: view) }
    }

    private func drawFrame(in view: MTKView) {
        guard let renderer, let ctx = MetalContext.shared else { return }
        let size = view.drawableSize
        guard size.width >= 2, size.height >= 2, let drawable = view.currentDrawable else { return }
        let canvas = CanvasSize(width: Int(size.width), height: Int(size.height))
        let t = min(max(timeProvider(), 0), max(project.timelineDuration, 0))
        do {
            let description = try renderer.compose(timelineTime: t, canvas: canvas)
            let frame = try renderer.video.frame(at: description.sourceTime)
            guard let cb = ctx.queue.makeCommandBuffer() else { return }
            var hold: CVMetalTexture?
            var sourceTexture: MTLTexture?
            if let frame {
                let (tex, cv) = try renderer.sourceTexture(for: frame)
                sourceTexture = tex; hold = cv
            }
            var cameraFrame: (MTLTexture, CVMetalTexture)?
            if description.webcam != nil, let buffer = try? renderer.cameraVideo?.frame(at: description.sourceTime) {
                cameraFrame = try renderer.sourceTexture(for: buffer)
            }
            try renderer.encode(description, source: sourceTexture, camera: cameraFrame?.0, target: drawable.texture, commandBuffer: cb)
            let keepAlive = TextureHold(hold, cameraFrame?.1)
            cb.addCompletedHandler { _ in withExtendedLifetime(keepAlive) {} }
            cb.present(drawable)
            cb.commit()
        } catch {
            // A failed frame is skipped; the next tick tries again.
        }
    }
}

/// Keeps the wrapped source textures alive until the GPU has finished with the frame.
private final class TextureHold: @unchecked Sendable {
    private let textures: [CVMetalTexture?]
    init(_ textures: CVMetalTexture?...) { self.textures = textures }
}

/// Renders stills (export preview, offscreen snapshots) through the same `ProjectRenderer`, one frame at a time.
actor StillRenderer {
    private var renderer: ProjectRenderer?
    private var openedFor: URL?

    func image(project: Project, packageURL: URL, cursorTrack: CursorTrack?, time: Double, canvas: CanvasSize) async throws -> CGImage {
        if renderer == nil || openedFor != packageURL {
            renderer = try await ProjectRenderer.open(project: project, packageURL: packageURL, cursorTrack: cursorTrack)
            openedFor = packageURL
        }
        guard let renderer else { throw LaochenError(.renderFailed, "No renderer.") }
        renderer.update(project: project, cursorTrack: cursorTrack)
        let (bytes, _) = try renderer.renderBGRA(timelineTime: min(max(time, 0), project.timelineDuration), canvas: canvas)
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: canvas.width, height: canvas.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: canvas.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil,
                                  shouldInterpolate: true, intent: .defaultIntent) else {
            throw LaochenError(.renderFailed, "Could not make an image from the frame.")
        }
        return image
    }
}
