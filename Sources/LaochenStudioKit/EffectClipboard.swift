import LaochenCore

/// A value snapshot, independent of subsequent changes to the original segment.
enum EffectClipboard {
    case zoom(ZoomSegment), tilt(TiltSegment), mask(MaskSegment), camera(CameraSegment)

    init?(project: Project, selection: EffectCut.Selection) {
        switch selection {
        case .zoom(let id): guard let s = project.zoomSegments.first(where: { $0.id == id }) else { return nil }; self = .zoom(s)
        case .tilt(let id): guard let s = project.tiltSegments.first(where: { $0.id == id }) else { return nil }; self = .tilt(s)
        case .mask(let id): guard let s = project.masks.first(where: { $0.id == id }) else { return nil }; self = .mask(s)
        case .camera(let id): guard let s = project.camera.segments.first(where: { $0.id == id }) else { return nil }; self = .camera(s)
        }
    }

    var bounds: (Double, Double) {
        switch self {
        case .zoom(let s): (s.start, s.end)
        case .tilt(let s): (s.start, s.end)
        case .mask(let s): (s.start, s.end)
        case .camera(let s): (s.start, s.end)
        }
    }

    /// The insertion is rejected if it would overlap a non-mask effect or overrun the source.
    func paste(project: Project, sourceStart start: Double, offsetMask: Bool = false) -> [EditOp]? {
        let (oldStart, oldEnd) = bounds
        let end = start + oldEnd - oldStart
        guard start >= 0, end <= project.sources.screen.duration + 1e-9, end > start else { return nil }
        func free(_ ranges: [(Double, Double)]) -> Bool {
            !ranges.contains { $0.0 < end - 1e-9 && $0.1 > start + 1e-9 }
        }
        switch self {
        case .zoom(let s):
            guard free(project.zoomSegments.map { ($0.start, $0.end) }) else { return nil }
            return [.zoomAdd(ZoomAddOp(start: start, end: end, at: s.center, scale: s.scale, ease: s.ease, source: true, origin: s.origin))]
        case .tilt(let s):
            guard free(project.tiltSegments.map { ($0.start, $0.end) }) else { return nil }
            return [.tiltAdd(TiltAddOp(start: start, end: end, rotateX: s.rotateX, rotateY: s.rotateY, rotateZ: s.rotateZ, perspective: s.perspective, scale: s.scale, offsetX: s.offsetX, offsetY: s.offsetY, ease: s.ease, source: true))]
        case .camera(let s):
            guard free(project.camera.segments.map { ($0.start, $0.end) }) else { return nil }
            return [.cameraAdd(CameraAddOp(start: start, end: end, mode: s.mode, source: true))]
        case .mask(let s):
            func shifted(_ r: [Double]) -> [Double] {
                guard offsetMask, r.count == 4 else { return r }
                let dx = r[0] + r[2] + 0.02 <= 1 ? 0.02 : -min(0.02, r[0])
                let dy = r[1] + r[3] + 0.02 <= 1 ? 0.02 : -min(0.02, r[1])
                return [r[0] + dx, r[1] + dy, r[2], r[3]]
            }
            let frames = s.keyframes?.map { MaskKeyframe(time: start + $0.time - oldStart, rect: shifted($0.rect)) }
            return [.maskAdd(MaskAddOp(start: start, end: end, rect: shifted(s.rect), keyframes: frames, style: s.style, intensity: s.intensity, fadeIn: s.fadeIn, fadeOut: s.fadeOut, source: true))]
        }
    }

    func duplicate(project: Project) -> [EditOp]? {
        if case .mask = self { return paste(project: project, sourceStart: bounds.0, offsetMask: true) }
        let end = bounds.1
        let ranges: [(Double, Double)]
        switch self {
        case .zoom: ranges = project.zoomSegments.map { ($0.start, $0.end) }
        case .tilt: ranges = project.tiltSegments.map { ($0.start, $0.end) }
        case .camera: ranges = project.camera.segments.map { ($0.start, $0.end) }
        case .mask: return nil
        }
        var candidate = end
        for range in ranges.sorted(by: { $0.0 < $1.0 }) {
            if candidate + (bounds.1 - bounds.0) <= range.0 + 1e-9 { break }
            if range.1 > candidate { candidate = range.1 }
        }
        return paste(project: project, sourceStart: candidate)
    }
}
