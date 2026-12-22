import AppKit
import CoreGraphics
import LaochenCore
import LaochenRender
import Metal
import MetalKit

/// Draws the preview into an MTKView with the one renderer (`ProjectRenderer`): compose at the playhead,
/// fetch the source frame, encode into the drawable. Everything visual comes from `FrameComposer`.
///
/// The work runs on `PreviewWorker`'s serial queue, never on the main thread: a jump in the video (skimming,
/// scrubbing) decodes from the previous keyframe, 50-120 ms for a Retina HEVC recording, and must not freeze the
/// pointer or the timeline. Requests coalesce: while a frame is being made only the newest request waits.
@MainActor
final class PreviewController: NSObject {
    private weak var view: MTKView?
    private var worker: PreviewWorker?
    private var opening = false
    private var project: Project
    private var cursorTrack: CursorTrack?
    private var revision = 0
    private let packageURL: URL
    private let timeProvider: @MainActor () -> Double
    private(set) var failure: String?
    var onFailure: (@MainActor (String?) -> Void)?
    private var sizeObserver: NSObjectProtocol?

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
        view.delegate = nil
        (view.layer as? CAMetalLayer)?.isOpaque = false
        (view.layer as? CAMetalLayer)?.maximumDrawableCount = 3
        view.postsFrameChangedNotifications = true
        sizeObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.redraw() }
        }
        openRenderer()
    }

    func update(project: Project, cursorTrack: CursorTrack?) {
        let overridesChanged = project.trackOverrides != self.project.trackOverrides || project.mediaAssets != self.project.mediaAssets
        self.project = project
        self.cursorTrack = cursorTrack
        revision += 1
        if overridesChanged, let worker {
            let p = project
            let url = packageURL
            Task { [weak self] in
                await worker.preloadAssets(for: p, packageURL: url)
                self?.redraw()
            }
        }
        redraw()
    }

    /// Asks for a frame at the current time. Cheap: the frame is made on the worker queue.
    func redraw() {
        guard let worker, let view, let layer = view.layer as? CAMetalLayer else { return }
        let scale = view.window?.backingScaleFactor ?? 2
        let size = CGSize(width: (view.bounds.width * scale).rounded(), height: (view.bounds.height * scale).rounded())
        guard size.width >= 2, size.height >= 2 else { return }
        if layer.drawableSize != size { layer.drawableSize = size }
        let t = min(max(timeProvider(), 0), max(project.timelineDuration, 0))
        worker.request(.init(time: t, size: size, revision: revision, project: project, cursorTrack: cursorTrack, layer: LayerRef(layer)))
    }

    private func openRenderer() {
        guard worker == nil, !opening else { return }
        opening = true
        let p = project, url = packageURL, track = cursorTrack
        Task { [weak self] in
            do {
                let r = try await ProjectRenderer.open(project: p, packageURL: url, cursorTrack: track)
                guard let self else { return }
                self.opening = false
                self.worker = PreviewWorker(renderer: r)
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
}

/// A CAMetalLayer handed to the worker queue (getting a drawable and presenting are fine off the main thread).
struct LayerRef: @unchecked Sendable {
    let layer: CAMetalLayer
    init(_ layer: CAMetalLayer) { self.layer = layer }
}

/// Owns the preview's `ProjectRenderer` (not thread-safe) and uses it only on its serial queue.
final class PreviewWorker: @unchecked Sendable {
    struct Job: Sendable {
        var time: Double
        var size: CGSize
        var revision: Int
        var project: Project
        var cursorTrack: CursorTrack?
        var layer: LayerRef
    }

    private let renderer: ProjectRenderer
    private let queue = DispatchQueue(label: "laochen.preview", qos: .userInteractive)
    private let lock = NSLock()
    private var pending: Job?
    private var busy = false
    private var appliedRevision = -1

    init(renderer: ProjectRenderer) { self.renderer = renderer }

    func request(_ job: Job) {
        lock.lock()
        pending = job
        let start = !busy
        busy = true
        lock.unlock()
        if start { queue.async { self.drain() } }
    }

    func preloadAssets(for project: Project, packageURL: URL) async {
        let opened = await ProjectRenderer.openVideoAssets(for: project, packageURL: packageURL)
        let box = OpenedVideosBox(opened)
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async {
                for (file, video) in box.items {
                    self.renderer.registerAssetVideo(video, forFile: file)
                }
                cont.resume()
            }
        }
    }

    private func drain() {
        while true {
            lock.lock()
            guard let job = pending else { busy = false; lock.unlock(); return }
            pending = nil
            lock.unlock()
            autoreleasepool { render(job) }
        }
    }

    private func render(_ job: Job) {
        guard let ctx = MetalContext.shared else { return }
        if job.revision != appliedRevision {
            renderer.update(project: job.project, cursorTrack: job.cursorTrack)
            appliedRevision = job.revision
        }
        let canvas = CanvasSize(width: Int(job.size.width), height: Int(job.size.height))
        do {
            let description = try renderer.compose(timelineTime: job.time, canvas: canvas)
            let screenSrc = renderer.resolveSource(track: .screen, atSourceTime: description.sourceTime)
            let frame = try screenSrc.video?.frame(at: screenSrc.time)
            var cameraBuffer: CVPixelBuffer?
            if description.webcam != nil {
                let camSrc = renderer.resolveSource(track: .camera, atSourceTime: description.sourceTime)
                cameraBuffer = try? camSrc.video?.frame(at: camSrc.time)
            }
            // Only now take a drawable: holding one through a slow decode would starve the layer.
            guard let drawable = job.layer.layer.nextDrawable(), let cb = ctx.queue.makeCommandBuffer() else { return }
            var hold: CVMetalTexture?
            var sourceTexture: MTLTexture?
            if let frame {
                let (tex, cv) = try renderer.sourceTexture(for: frame)
                sourceTexture = tex; hold = cv
            }
            var cameraFrame: (MTLTexture, CVMetalTexture)?
            if let cameraBuffer { cameraFrame = try renderer.sourceTexture(for: cameraBuffer) }
            guard drawable.texture.width == canvas.width, drawable.texture.height == canvas.height else { return }
            try renderer.encode(description, source: sourceTexture, camera: cameraFrame?.0, target: drawable.texture, commandBuffer: cb)
            let keepAlive = TextureHold(hold, cameraFrame?.1)
            cb.addCompletedHandler { _ in withExtendedLifetime(keepAlive) {} }
            cb.present(drawable)
            cb.commit()
        } catch {
            // A failed frame is skipped; the next request tries again.
        }
    }
}

private final class OpenedVideosBox: @unchecked Sendable {
    let items: [(String, SourceVideo)]
    init(_ items: [(String, SourceVideo)]) { self.items = items }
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
    private var openedAssetsSignature: String = ""

    func image(project: Project, packageURL: URL, cursorTrack: CursorTrack?, time: Double, canvas: CanvasSize) async throws -> CGImage {
        let signature = project.mediaAssets.map { "\($0.id):\($0.file)" }.joined(separator: ",")
        if renderer == nil || openedFor != packageURL || openedAssetsSignature != signature {
            renderer = try await ProjectRenderer.open(project: project, packageURL: packageURL, cursorTrack: cursorTrack)
            openedFor = packageURL
            openedAssetsSignature = signature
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
