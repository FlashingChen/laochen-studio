import AVFoundation
import CoreGraphics
import Foundation

/// Thumbnails of `screen.mov` for the timeline's video track, generated off the main thread and cached by
/// source time (milliseconds, quantized by `TimelineScene.filmTiles`). `onUpdate` runs on the main actor when
/// new frames arrive, so the timeline can redraw.
@MainActor
final class Filmstrip {
    let url: URL
    private let generator: AVAssetImageGenerator
    private var images: [Int: CGImage] = [:]
    private var order: [Int] = []
    private var pending = Set<Int>()
    var onUpdate: () -> Void = {}

    static let capacity = 800

    init(url: URL, thumbnailHeight: CGFloat) {
        self.url = url
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: 0, height: thumbnailHeight)
        // Any nearby frame is fine for a thumbnail and decodes much faster than an exact one.
        g.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 10)
        g.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
        generator = g
    }

    /// The thumbnail for `millis`, or the nearest one already decoded (so tiles are never blank while loading).
    func image(for millis: Int) -> CGImage? {
        if let img = images[millis] { return img }
        return images.min { abs($0.key - millis) < abs($1.key - millis) }?.value
    }

    func has(_ millis: Int) -> Bool { images[millis] != nil }

    /// Starts decoding the thumbnails not cached or already on their way.
    func request(_ millis: [Int]) {
        let wanted = Array(Set(millis)).filter { images[$0] == nil && !pending.contains($0) }.sorted()
        guard !wanted.isEmpty else { return }
        pending.formUnion(wanted)
        let times = wanted.map { NSValue(time: CMTime(value: CMTimeValue($0), timescale: 1000)) }
        generator.generateCGImagesAsynchronously(forTimes: times) { [weak self] requested, image, _, _, _ in
            let key = Int(CMTimeConvertScale(requested, timescale: 1000, method: .roundHalfAwayFromZero).value)
            Task { @MainActor in self?.store(key, image) }
        }
    }

    private func store(_ key: Int, _ image: CGImage?) {
        pending.remove(key)
        guard let image else { return }
        if images[key] == nil { order.append(key) }
        images[key] = image
        if order.count > Self.capacity {
            for k in order.prefix(order.count - Self.capacity) { images[k] = nil }
            order.removeFirst(order.count - Self.capacity)
        }
        onUpdate()
    }
}
