import LaochenCore

/// Builds atomic edits in source time, retaining interpolated mask geometry at cut edges.
enum EffectCut {
    enum Selection { case zoom(String), tilt(String), mask(String), camera(String) }
    enum Operation { case split, trimLeft, trimRight }

    static func ops(project: Project, selection: Selection, timelineTime: Double, operation: Operation) -> [EditOp]? {
        guard let source = project.timeMap.source(forTimeline: timelineTime)?.source else { return nil }
        func valid(_ start: Double, _ end: Double) -> Bool { source > start + 1e-6 && source < end - 1e-6 }
        switch selection {
        case .zoom(let id):
            guard let s = project.zoomSegments.first(where: { $0.id == id }), valid(s.start, s.end) else { return nil }
            let update = EditOp.zoomUpdate(ZoomUpdateOp(id: id, start: operation == .trimLeft ? source : nil, end: operation == .trimLeft ? nil : source, source: true))
            guard operation == .split else { return [update] }
            return [update, .zoomAdd(ZoomAddOp(start: source, end: s.end, at: s.center, scale: s.scale, ease: s.ease, source: true, origin: s.origin))]
        case .tilt(let id):
            guard let s = project.tiltSegments.first(where: { $0.id == id }), valid(s.start, s.end) else { return nil }
            let update = EditOp.tiltUpdate(TiltUpdateOp(id: id, start: operation == .trimLeft ? source : nil, end: operation == .trimLeft ? nil : source, source: true))
            guard operation == .split else { return [update] }
            return [update, .tiltAdd(TiltAddOp(start: source, end: s.end, rotateX: s.rotateX, rotateY: s.rotateY, rotateZ: s.rotateZ, perspective: s.perspective, scale: s.scale, offsetX: s.offsetX, offsetY: s.offsetY, ease: s.ease, source: true))]
        case .camera(let id):
            guard let s = project.camera.segments.first(where: { $0.id == id }), valid(s.start, s.end) else { return nil }
            let update = EditOp.cameraUpdate(CameraUpdateOp(id: id, start: operation == .trimLeft ? source : nil, end: operation == .trimLeft ? nil : source, source: true))
            guard operation == .split else { return [update] }
            return [update, .cameraAdd(CameraAddOp(start: source, end: s.end, mode: s.mode, source: true))]
        case .mask(let id):
            // Independent mask fades would reveal the underlying content at a split seam.
            guard operation != .split else { return nil }
            guard let s = project.masks.first(where: { $0.id == id }), valid(s.start, s.end) else { return nil }
            let boundary = MaskKeyframe(time: source, rect: s.rect(atSourceTime: source))
            let left = s.hasKeyframes ? (s.keyframes ?? []).filter { $0.time < source - 1e-9 } + [boundary] : nil
            let right = s.hasKeyframes ? [boundary] + (s.keyframes ?? []).filter { $0.time > source + 1e-9 } : nil
            let update = EditOp.maskUpdate(MaskUpdateOp(id: id, start: operation == .trimLeft ? source : nil, end: operation == .trimLeft ? nil : source, keyframes: operation == .trimLeft ? right : left, source: true))
            guard operation == .split else { return [update] }
            return [update, .maskAdd(MaskAddOp(start: source, end: s.end, rect: s.rect, keyframes: right, style: s.style, intensity: s.intensity, source: true))]
        }
    }
}
