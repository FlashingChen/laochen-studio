import Foundation

/// What one applied op did.
public struct OpResult: Codable, Equatable, Sendable {
    public var op: String
    public var summary: String
    /// Ids created or affected by the op.
    public var ids: [String]
}

// MARK: - Dispatch

extension Project {
    /// Applies one op and validates the result. If anything throws, the project is left unchanged.
    public mutating func apply(_ op: EditOp) throws -> OpResult {
        var working = self
        let result = try working.applyUnchecked(op)
        try working.validate()
        self = working
        return result
    }

    private mutating func applyUnchecked(_ op: EditOp) throws -> OpResult {
        switch op {
        case .split(let o): try split(o)
        case .deleteRange(let o): try deleteRange(o)
        case .trim(let o): try trim(o)
        case .speed(let o): try setSpeed(o)
        case .zoomAdd(let o): try addZoom(o)
        case .zoomUpdate(let o): try updateZoom(o)
        case .zoomRemove(let o): try removeZoom(o)
        case .tiltAdd(let o): try addTilt(o)
        case .tiltUpdate(let o): try updateTilt(o)
        case .tiltRemove(let o): try removeTilt(o)
        case .maskAdd(let o): try addMask(o)
        case .maskUpdate(let o): try updateMask(o)
        case .maskRemove(let o): try removeMask(o)
        case .cameraAdd(let o): try addCamera(o)
        case .cameraUpdate(let o): try updateCamera(o)
        case .cameraRemove(let o): try removeCamera(o)
        case .cameraSet(let o): try setCamera(o)
        case .cursorSet(let o): try setCursor(o)
        case .styleSet(let o): try setStyle(o)
        case .audioSet(let o): try setAudio(o)
        case .outputSet(let o): try setOutput(o)
        case .trackReplace(let o): try replaceTrack(o)
        case .trackRevert(let o): try revertTrack(o)
        case .trackClear(let o): try clearTrack(o)
        }
    }
}

// MARK: - Time helpers

extension Project {
    private var sourceDuration: Double { sources.screen.duration }

    private func checkTime(_ t: Double, _ what: String) throws {
        guard t.isFinite, t >= 0 else {
            throw LaochenError(.invalidTime, "\(what) must be a finite number of seconds >= 0 (got \(fmt(t))).")
        }
    }

    /// Converts a user time to source time. `source == true` means it already is one.
    func toSourceTime(_ t: Double, source: Bool?, edge: BoundaryEdge, what: String) throws -> Double {
        try checkTime(t, what)
        if source == true {
            guard t <= sourceDuration + Limits.timeTolerance else {
                throw LaochenError(.outOfRange, "\(what) \(fmt(t)) is after the end of the source (\(fmt(sourceDuration))).")
            }
            return min(t, sourceDuration)
        }
        guard let loc = timeMap.source(forTimeline: t, edge: edge) else {
            throw LaochenError(.outOfRange, "\(what) \(fmt(t)) is outside the timeline (0...\(fmt(timelineDuration))).",
                               hint: "Use --source if this is a source time.")
        }
        return loc.source
    }

    /// Replaces the clip `id` with pieces. The first piece keeps the id, the others get new ids.
    @discardableResult
    private mutating func replaceClip(_ id: String, with pieces: [(start: Double, end: Double, speed: Double)]) throws -> [String] {
        guard let idx = timeline.clips.firstIndex(where: { $0.id == id }) else {
            throw LaochenError(.clipNotFound, "No clip with id \(id).", hint: "Run `laochen edit list` to see clip ids.")
        }
        var clips: [Clip] = []
        for (n, p) in pieces.enumerated() {
            clips.append(Clip(id: n == 0 ? id : nextId(.clip), sourceStart: p.start, sourceEnd: p.end, speed: p.speed))
        }
        timeline.clips.replaceSubrange(idx...idx, with: clips)
        return clips.map(\.id)
    }

    /// Source ranges affected by a timeline or source time range, per clip.
    private func resolveSpans(start: Double, end: Double, source: Bool?) throws -> [TimeMapSpan] {
        try checkTime(start, "start")
        try checkTime(end, "end")
        guard end > start else {
            throw LaochenError(.invalidRange, "end (\(fmt(end))) must be greater than start (\(fmt(start))).")
        }
        if source == true {
            guard end <= sourceDuration + Limits.timeTolerance else {
                throw LaochenError(.outOfRange, "end \(fmt(end)) is after the end of the source (\(fmt(sourceDuration))).")
            }
            let spans = timeMap.spans(forSource: start, end)
            guard !spans.isEmpty else {
                throw LaochenError(.nothingToDelete, "Source range \(fmt(start))...\(fmt(end)) is already cut out.",
                                   hint: "Run `laochen timemap segments` to see what is still on the timeline.")
            }
            return spans
        }
        let duration = timelineDuration
        guard end <= duration + Limits.timeTolerance else {
            throw LaochenError(.outOfRange, "end \(fmt(end)) is after the end of the timeline (\(fmt(duration))).",
                               hint: "Use --source if these are source times.")
        }
        return timeMap.spans(forTimeline: start, min(end, duration))
    }
}

// MARK: - Clip edits

extension Project {
    mutating func split(_ o: SplitOp) throws -> OpResult {
        try checkTime(o.time, "time")
        let map = timeMap
        let eps = Limits.minClipLength
        let target: (id: String, at: Double)
        if o.source == true {
            guard o.time <= sourceDuration + Limits.timeTolerance else {
                throw LaochenError(.outOfRange, "time \(fmt(o.time)) is after the end of the source (\(fmt(sourceDuration))).")
            }
            guard let seg = map.segments.first(where: { o.time > $0.sourceStart + eps && o.time < $0.sourceEnd - eps }) else {
                if case .cut = map.timeline(forSource: o.time) {
                    throw LaochenError(.timeCut, "Source time \(fmt(o.time)) has been cut out of the timeline.")
                }
                throw LaochenError(.invalidTime, "Source time \(fmt(o.time)) is already a clip boundary.")
            }
            target = (seg.clipId, o.time)
        } else {
            guard o.time <= map.duration + Limits.timeTolerance else {
                throw LaochenError(.outOfRange, "time \(fmt(o.time)) is outside the timeline (0...\(fmt(map.duration))).",
                                   hint: "Use --source if this is a source time.")
            }
            guard let seg = map.segments.first(where: { o.time > $0.timelineStart + eps && o.time < $0.timelineEnd - eps }),
                  let loc = map.source(forTimeline: o.time) else {
                throw LaochenError(.invalidTime, "Timeline time \(fmt(o.time)) is already a clip boundary or an edge.")
            }
            target = (seg.clipId, loc.source)
        }
        guard let clip = timeline.clips.first(where: { $0.id == target.id }) else {
            throw LaochenError(.clipNotFound, "No clip with id \(target.id).")
        }
        let ids = try replaceClip(clip.id, with: [
            (clip.sourceStart, target.at, clip.speed),
            (target.at, clip.sourceEnd, clip.speed),
        ])
        return OpResult(op: SplitOp.opName, summary: "Split clip \(clip.id) at source \(fmt(target.at)).", ids: ids)
    }

    mutating func deleteRange(_ o: DeleteRangeOp) throws -> OpResult {
        guard o.ripple ?? true else {
            throw LaochenError(.notSupported, "Deleting without ripple (leaving a gap) is not supported yet.",
                               hint: "Omit --ripple or use ripple: true. The timeline always closes the gap.")
        }
        let before = timelineDuration
        let spans = try resolveSpans(start: o.start, end: o.end, source: o.source)
        var touched: [String] = []
        for span in spans {
            guard let clip = timeline.clips.first(where: { $0.id == span.clipId }) else { continue }
            let a = span.sourceStart - clip.sourceStart <= Limits.minClipLength ? clip.sourceStart : span.sourceStart
            let b = clip.sourceEnd - span.sourceEnd <= Limits.minClipLength ? clip.sourceEnd : span.sourceEnd
            var pieces: [(start: Double, end: Double, speed: Double)] = []
            if a > clip.sourceStart { pieces.append((clip.sourceStart, a, clip.speed)) }
            if b < clip.sourceEnd { pieces.append((b, clip.sourceEnd, clip.speed)) }
            if pieces.isEmpty {
                timeline.clips.removeAll { $0.id == clip.id }
            } else {
                try replaceClip(clip.id, with: pieces)
            }
            touched.append(clip.id)
        }
        let removed = before - timelineDuration
        return OpResult(op: DeleteRangeOp.opName,
                        summary: "Deleted \(fmt(removed))s of timeline; new duration \(fmt(timelineDuration))s.",
                        ids: touched)
    }

    mutating func trim(_ o: TrimOp) throws -> OpResult {
        guard o.start != nil || o.end != nil else {
            throw LaochenError(.missingArgument, "trim needs start and/or end.", hint: "Times are source times of the clip's new edges.")
        }
        guard let clip = timeline.clips.first(where: { $0.id == o.clip }) else {
            throw LaochenError(.clipNotFound, "No clip with id \(o.clip).", hint: "Run `laochen edit list` to see clip ids.")
        }
        let start = o.start ?? clip.sourceStart
        let end = o.end ?? clip.sourceEnd
        try checkTime(start, "start")
        try checkTime(end, "end")
        guard end - start > Limits.minClipLength else {
            throw LaochenError(.invalidRange, "Trimmed clip would have no length (start \(fmt(start)), end \(fmt(end))).")
        }
        guard end <= sourceDuration + Limits.timeTolerance else {
            throw LaochenError(.outOfRange, "end \(fmt(end)) is after the end of the source (\(fmt(sourceDuration))).")
        }
        try replaceClip(clip.id, with: [(start, min(end, sourceDuration), clip.speed)])
        return OpResult(op: TrimOp.opName,
                        summary: "Clip \(clip.id) now covers source \(fmt(start))...\(fmt(end)).", ids: [clip.id])
    }

    mutating func setSpeed(_ o: SpeedOp) throws -> OpResult {
        guard o.factor.isFinite, o.factor >= Limits.minSpeed, o.factor <= Limits.maxSpeed else {
            throw LaochenError(.invalidValue, "factor \(fmt(o.factor)) must be between \(Limits.minSpeed) and \(Limits.maxSpeed).")
        }
        let spans = try resolveSpans(start: o.start, end: o.end, source: o.source)
        var ids: [String] = []
        for span in spans {
            guard let clip = timeline.clips.first(where: { $0.id == span.clipId }) else { continue }
            let a = span.sourceStart - clip.sourceStart <= Limits.minClipLength ? clip.sourceStart : span.sourceStart
            let b = clip.sourceEnd - span.sourceEnd <= Limits.minClipLength ? clip.sourceEnd : span.sourceEnd
            var pieces: [(start: Double, end: Double, speed: Double)] = []
            if a > clip.sourceStart { pieces.append((clip.sourceStart, a, clip.speed)) }
            pieces.append((a, b, o.factor))
            if b < clip.sourceEnd { pieces.append((b, clip.sourceEnd, clip.speed)) }
            let created = try replaceClip(clip.id, with: pieces)
            ids.append(created[a > clip.sourceStart ? 1 : 0])
        }
        return OpResult(op: SpeedOp.opName, summary: "Set speed \(fmt(o.factor))x; new duration \(fmt(timelineDuration))s.",
                        ids: ids)
    }
}

// MARK: - Zoom

extension Project {
    private func zoomIndex(_ id: String) throws -> Int {
        guard let i = zoomSegments.firstIndex(where: { $0.id == id }) else {
            throw LaochenError(.zoomNotFound, "No zoom segment with id \(id).", hint: "Run `laochen zoom list` to see ids.")
        }
        return i
    }

    mutating func addZoom(_ o: ZoomAddOp) throws -> OpResult {
        let start = try toSourceTime(o.start, source: o.source, edge: .start, what: "start")
        let end = try toSourceTime(o.end, source: o.source, edge: .end, what: "end")
        guard end > start else { throw LaochenError(.invalidRange, "end (\(fmt(o.end))) must be greater than start (\(fmt(o.start))).") }
        let z = ZoomSegment(id: nextId(.zoom), start: start, end: end, center: o.at, scale: o.scale,
                            origin: o.origin ?? .manual, ease: o.ease ?? .inOut)
        zoomSegments.append(z)
        return OpResult(op: ZoomAddOp.opName, summary: "Added zoom \(z.id) at source \(fmt(start))...\(fmt(end)).", ids: [z.id])
    }

    mutating func updateZoom(_ o: ZoomUpdateOp) throws -> OpResult {
        let i = try zoomIndex(o.id)
        guard o.start != nil || o.end != nil || o.at != nil || o.scale != nil || o.ease != nil || o.origin != nil else {
            throw LaochenError(.missingArgument, "zoom.update needs at least one field to change.")
        }
        if let s = o.start { zoomSegments[i].start = try toSourceTime(s, source: o.source, edge: .start, what: "start") }
        if let e = o.end { zoomSegments[i].end = try toSourceTime(e, source: o.source, edge: .end, what: "end") }
        if let at = o.at { zoomSegments[i].center = at }
        if let s = o.scale { zoomSegments[i].scale = s }
        if let e = o.ease { zoomSegments[i].ease = e }
        if let origin = o.origin { zoomSegments[i].origin = origin }
        return OpResult(op: ZoomUpdateOp.opName, summary: "Updated zoom \(o.id).", ids: [o.id])
    }

    mutating func removeZoom(_ o: ZoomRemoveOp) throws -> OpResult {
        let i = try zoomIndex(o.id)
        zoomSegments.remove(at: i)
        return OpResult(op: ZoomRemoveOp.opName, summary: "Removed zoom \(o.id).", ids: [o.id])
    }
}

// MARK: - Tilt

extension Project {
    private func tiltIndex(_ id: String) throws -> Int {
        guard let i = tiltSegments.firstIndex(where: { $0.id == id }) else {
            throw LaochenError(.tiltNotFound, "No tilt segment with id \(id).", hint: "Run `laochen tilt list` to see ids.")
        }
        return i
    }

    mutating func addTilt(_ o: TiltAddOp) throws -> OpResult {
        let start = try toSourceTime(o.start, source: o.source, edge: .start, what: "start")
        let end = try toSourceTime(o.end, source: o.source, edge: .end, what: "end")
        guard end > start else {
            throw LaochenError(.invalidRange, "end (\(fmt(o.end))) must be greater than start (\(fmt(o.start))).")
        }
        let t = TiltSegment(
            id: nextId(.tilt),
            start: start,
            end: end,
            rotateX: o.rotateX ?? 0,
            rotateY: o.rotateY ?? 0,
            rotateZ: o.rotateZ ?? 0,
            perspective: o.perspective ?? 0.5,
            scale: o.scale ?? 1.0,
            offsetX: o.offsetX ?? 0.0,
            offsetY: o.offsetY ?? 0.0,
            ease: o.ease ?? .inOut
        )
        tiltSegments.append(t)
        tiltSegments.sort { $0.start < $1.start }
        return OpResult(op: TiltAddOp.opName, summary: "Added tilt \(t.id) at source \(fmt(start))...\(fmt(end)).", ids: [t.id])
    }

    mutating func updateTilt(_ o: TiltUpdateOp) throws -> OpResult {
        let i = try tiltIndex(o.id)
        guard o.start != nil || o.end != nil || o.rotateX != nil || o.rotateY != nil || o.rotateZ != nil ||
                o.perspective != nil || o.scale != nil || o.offsetX != nil || o.offsetY != nil || o.ease != nil else {
            throw LaochenError(.missingArgument, "tilt.update needs at least one field to change.")
        }
        if let s = o.start { tiltSegments[i].start = try toSourceTime(s, source: o.source, edge: .start, what: "start") }
        if let e = o.end { tiltSegments[i].end = try toSourceTime(e, source: o.source, edge: .end, what: "end") }
        if let v = o.rotateX { tiltSegments[i].rotateX = v }
        if let v = o.rotateY { tiltSegments[i].rotateY = v }
        if let v = o.rotateZ { tiltSegments[i].rotateZ = v }
        if let v = o.perspective { tiltSegments[i].perspective = v }
        if let v = o.scale { tiltSegments[i].scale = v }
        if let v = o.offsetX { tiltSegments[i].offsetX = v }
        if let v = o.offsetY { tiltSegments[i].offsetY = v }
        if let v = o.ease { tiltSegments[i].ease = v }
        tiltSegments.sort { $0.start < $1.start }
        return OpResult(op: TiltUpdateOp.opName, summary: "Updated tilt \(o.id).", ids: [o.id])
    }

    mutating func removeTilt(_ o: TiltRemoveOp) throws -> OpResult {
        let i = try tiltIndex(o.id)
        tiltSegments.remove(at: i)
        return OpResult(op: TiltRemoveOp.opName, summary: "Removed tilt \(o.id).", ids: [o.id])
    }
}

// MARK: - Masks

extension Project {
    private func maskIndex(_ id: String) throws -> Int {
        guard let i = masks.firstIndex(where: { $0.id == id }) else {
            throw LaochenError(.maskNotFound, "No mask with id \(id).", hint: "Run `laochen mask list` to see ids.")
        }
        return i
    }

    mutating func addMask(_ o: MaskAddOp) throws -> OpResult {
        let start = try toSourceTime(o.start, source: o.source, edge: .start, what: "start")
        let end = try toSourceTime(o.end, source: o.source, edge: .end, what: "end")
        guard end > start else {
            throw LaochenError(.invalidRange, "end (\(fmt(o.end))) must be greater than start (\(fmt(o.start))).")
        }
        if o.endRect != nil && o.keyframes != nil {
            throw LaochenError(.invalidValue, "mask.add accepts either endRect or keyframes, not both.")
        }
        var resolvedKeyframes: [MaskKeyframe]?
        if let kfs = o.keyframes {
            if !kfs.isEmpty {
                resolvedKeyframes = try kfs.map { kf in
                    let t = try toSourceTime(kf.time, source: o.source, edge: .start, what: "keyframe time")
                    return MaskKeyframe(time: t, rect: kf.rect)
                }
            }
        } else if let endRect = o.endRect {
            resolvedKeyframes = [
                MaskKeyframe(time: start, rect: o.rect),
                MaskKeyframe(time: end, rect: endRect),
            ]
        }
        let m = MaskSegment(
            id: nextId(.mask),
            start: start,
            end: end,
            rect: o.rect,
            style: o.style ?? .blur,
            intensity: o.intensity ?? MaskSegment.defaultIntensity,
            keyframes: resolvedKeyframes, fadeIn: o.fadeIn ?? true, fadeOut: o.fadeOut ?? true
        )
        masks.append(m)
        masks.sort { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }
        return OpResult(op: MaskAddOp.opName, summary: "Added mask \(m.id) (\(m.style.rawValue)) at source \(fmt(start))...\(fmt(end)).", ids: [m.id])
    }

    mutating func updateMask(_ o: MaskUpdateOp) throws -> OpResult {
        let i = try maskIndex(o.id)
        guard o.start != nil || o.end != nil || o.rect != nil || o.endRect != nil
            || o.keyframes != nil || o.clearKeyframes != nil || o.style != nil || o.intensity != nil
            || o.fadeIn != nil || o.fadeOut != nil else {
            throw LaochenError(.missingArgument, "mask.update needs at least one field to change.")
        }
        if o.endRect != nil && o.keyframes != nil {
            throw LaochenError(.invalidValue, "mask.update accepts either endRect or keyframes, not both.")
        }
        if let s = o.start { masks[i].start = try toSourceTime(s, source: o.source, edge: .start, what: "start") }
        if let e = o.end { masks[i].end = try toSourceTime(e, source: o.source, edge: .end, what: "end") }
        if let r = o.rect { masks[i].rect = r }
        if let st = o.style { masks[i].style = st }
        if let k = o.intensity { masks[i].intensity = k }
        if let v = o.fadeIn { masks[i].fadeIn = v }
        if let v = o.fadeOut { masks[i].fadeOut = v }
        if o.clearKeyframes == true {
            masks[i].keyframes = nil
        } else if let kfs = o.keyframes {
            if kfs.isEmpty {
                masks[i].keyframes = nil
            } else {
                masks[i].keyframes = try kfs.map { kf in
                    let t = try toSourceTime(kf.time, source: o.source, edge: .start, what: "keyframe time")
                    return MaskKeyframe(time: t, rect: kf.rect)
                }
            }
        } else if let endRect = o.endRect {
            let startRect = o.rect ?? masks[i].rect
            masks[i].keyframes = [
                MaskKeyframe(time: masks[i].start, rect: startRect),
                MaskKeyframe(time: masks[i].end, rect: endRect),
            ]
        }
        masks.sort { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }
        return OpResult(op: MaskUpdateOp.opName, summary: "Updated mask \(o.id).", ids: [o.id])
    }

    mutating func removeMask(_ o: MaskRemoveOp) throws -> OpResult {
        let i = try maskIndex(o.id)
        masks.remove(at: i)
        return OpResult(op: MaskRemoveOp.opName, summary: "Removed mask \(o.id).", ids: [o.id])
    }
}

// MARK: - Camera

extension Project {
    private func requireCamera(_ op: String) throws {
        guard hasCamera else {
            throw LaochenError(.notSupported, "This project has no camera recording, so \(op) cannot be used.",
                               hint: "Record with `laochen record start --camera` or import a camera video with `laochen track replace camera --from <video>`.")
        }
    }

    private func cameraIndex(_ id: String) throws -> Int {
        guard let i = camera.segments.firstIndex(where: { $0.id == id }) else {
            throw LaochenError(.cameraNotFound, "No camera segment with id \(id).", hint: "Run `laochen camera list` to see ids.")
        }
        return i
    }

    mutating func addCamera(_ o: CameraAddOp) throws -> OpResult {
        try requireCamera(CameraAddOp.opName)
        let start = try toSourceTime(o.start, source: o.source, edge: .start, what: "start")
        let end = try toSourceTime(o.end, source: o.source, edge: .end, what: "end")
        guard end > start else { throw LaochenError(.invalidRange, "end (\(fmt(o.end))) must be greater than start (\(fmt(o.start))).") }
        let seg = CameraSegment(id: nextId(.camera), start: start, end: end, mode: o.mode ?? .full)
        camera.segments.append(seg)
        camera.segments.sort { $0.start < $1.start }
        return OpResult(op: CameraAddOp.opName, summary: "Added camera \(seg.mode.rawValue) \(seg.id) at source \(fmt(start))...\(fmt(end)).", ids: [seg.id])
    }

    mutating func updateCamera(_ o: CameraUpdateOp) throws -> OpResult {
        try requireCamera(CameraUpdateOp.opName)
        let i = try cameraIndex(o.id)
        guard o.start != nil || o.end != nil || o.mode != nil else {
            throw LaochenError(.missingArgument, "camera.update needs at least one of start, end, mode.")
        }
        if let s = o.start { camera.segments[i].start = try toSourceTime(s, source: o.source, edge: .start, what: "start") }
        if let e = o.end { camera.segments[i].end = try toSourceTime(e, source: o.source, edge: .end, what: "end") }
        if let m = o.mode { camera.segments[i].mode = m }
        camera.segments.sort { $0.start < $1.start }
        return OpResult(op: CameraUpdateOp.opName, summary: "Updated camera segment \(o.id).", ids: [o.id])
    }

    mutating func removeCamera(_ o: CameraRemoveOp) throws -> OpResult {
        try requireCamera(CameraRemoveOp.opName)
        let i = try cameraIndex(o.id)
        camera.segments.remove(at: i)
        return OpResult(op: CameraRemoveOp.opName, summary: "Removed camera segment \(o.id).", ids: [o.id])
    }

    mutating func setCamera(_ o: CameraSetOp) throws -> OpResult {
        try requireCamera(CameraSetOp.opName)
        let layoutFields = o.center != nil || o.size != nil || o.focus != nil
        guard layoutFields || o.reset == true || o.mirror != nil || o.roundness != nil || o.border != nil || o.shrinkOnZoom != nil else {
            throw LaochenError(.missingArgument, "camera.set needs at least one of center, size, focus, reset, mirror, roundness, border, shrinkOnZoom.")
        }
        if o.aspect != nil, !layoutFields, o.reset != true {
            throw LaochenError(.missingArgument, "aspect only applies together with center, size, focus or reset.")
        }
        var summary: [String] = []
        if layoutFields || o.reset == true {
            let key = (o.aspect ?? export.aspect).trimmingCharacters(in: .whitespaces)
            guard ExportSettings.aspects[key] != nil else {
                throw LaochenError(.invalidValue, "Unknown aspect \"\(key)\".", hint: "Use source, 16:9, 4:3, 1:1, 3:4 or 9:16.")
            }
            if o.reset == true { camera.layouts[key] = nil; summary.append("reset \(key)") }
            if layoutFields {
                var layout = camera.layouts[key] ?? CameraLayout()
                if let c = o.center { layout.center = c }
                if let s = o.size { layout.size = s }
                if let f = o.focus { layout.focus = f }
                camera.layouts[key] = layout
                summary.append("layout \(key)")
            }
        }
        if let m = o.mirror { camera.mirror = m; summary.append("mirror \(m ? "on" : "off")") }
        if let r = o.roundness { camera.roundness = r; summary.append("roundness \(fmt(r))") }
        if let b = o.border { camera.border = b; summary.append("border \(b ? "on" : "off")") }
        if let s = o.shrinkOnZoom { camera.shrinkOnZoom = s; summary.append("shrinkOnZoom \(s ? "on" : "off")") }
        return OpResult(op: CameraSetOp.opName, summary: "Camera: \(summary.joined(separator: ", ")).", ids: [])
    }
}

// MARK: - Cursor and style

extension Project {
    /// Aspect, codec, fps and export aspects of the output. Changing the aspect keeps the short side of the stored size.
    /// When only `aspect` changes and `exportAspects` was exactly the old `[aspect]`, it follows the new aspect.
    mutating func setOutput(_ o: OutputSetOp) throws -> OpResult {
        guard o.aspect != nil || o.codec != nil || o.fps != nil || o.exportAspects != nil else {
            throw LaochenError(.missingArgument, "output.set needs at least one of aspect, codec, fps, exportAspects.")
        }
        let hint = "Use source, 16:9, 4:3, 1:1, 3:4 or 9:16."
        var newAspects: [String]?
        if let list = o.exportAspects {
            let names = list.map { $0.trimmingCharacters(in: .whitespaces) }
            guard !names.isEmpty else {
                throw LaochenError(.invalidValue, "exportAspects must list at least one aspect.", hint: hint)
            }
            for n in names where ExportSettings.aspects[n] == nil {
                throw LaochenError(.invalidValue, "Unknown aspect \"\(n)\".", hint: hint)
            }
            guard Set(names).count == names.count else {
                throw LaochenError(.invalidValue, "exportAspects lists an aspect twice.", hint: "List each aspect once, such as 4:3,3:4.")
            }
            newAspects = ExportSettings.ordered(names)
        }
        if let a = o.aspect {
            let a = a.trimmingCharacters(in: .whitespaces)
            guard let r = ExportSettings.aspects[a] else {
                throw LaochenError(.invalidValue, "Unknown aspect \"\(a)\".", hint: hint)
            }
            let short = export.resolution.count == 2 ? max(2, min(export.resolution[0], export.resolution[1])) : 1080
            if newAspects == nil, export.exportAspects == [export.aspect] { newAspects = [a] }
            export.aspect = a
            if a == "source" {
                if let s = sources.screen.size, s.count == 2, s[0] > 0, s[1] > 0 {
                    let sr = Double(s[0]) / Double(s[1])
                    if sr >= 1 {
                        export.resolution = [max(2, Int((1080.0 * sr / 2).rounded()) * 2), 1080]
                    } else {
                        export.resolution = [1080, max(2, Int((1080.0 / sr / 2).rounded()) * 2)]
                    }
                } else {
                    export.resolution = [1920, 1080]
                }
            } else {
                let long = Int((Double(short) * max(r, 1 / r)).rounded() / 2) * 2
                export.resolution = r > 1.01 ? [long, short] : (r < 0.99 ? [short, long] : [short, short])
            }
        }
        if let n = newAspects { export.exportAspects = n }
        if let c = o.codec { export.codec = c.lowercased() }
        if let f = o.fps { export.fps = f }
        return OpResult(op: OutputSetOp.opName,
                        summary: "Output is \(export.aspect) (export \(export.exportAspects.joined(separator: ", "))), \(export.codec), \(Int(export.fps)) fps.", ids: [])
    }

    mutating func setCursor(_ o: CursorSetOp) throws -> OpResult {
        guard o.smoothing != nil || o.size != nil || o.clickEffect != nil || o.visible != nil || o.hideWhenIdle != nil else {
            throw LaochenError(.missingArgument, "cursor.set needs at least one of smoothing, size, clickEffect, visible, hideWhenIdle.")
        }
        if let v = o.smoothing { cursor.smoothing = v }
        if let v = o.size { cursor.size = v }
        if let v = o.clickEffect { cursor.clickEffect = v }
        if let v = o.visible { cursor.visible = v }
        if let v = o.hideWhenIdle { cursor.hideWhenIdle = v }
        return OpResult(op: CursorSetOp.opName, summary: "Updated cursor settings.", ids: [])
    }

    mutating func setStyle(_ o: StyleSetOp) throws -> OpResult {
        guard o.background != nil || o.padding != nil || o.cornerRadius != nil || o.shadow != nil else {
            throw LaochenError(.missingArgument, "style.set needs at least one of background, padding, cornerRadius, shadow.")
        }
        if let bg = o.background {
            // Absolute paths are checked here; relative ones are inside the package (the host writes them, e.g.
            // imported wallpapers in backgrounds/) and Core does not know where the package is.
            if bg.type == .image, let path = bg.path, path.hasPrefix("/"), !FileManager.default.fileExists(atPath: path) {
                throw LaochenError(.imageNotFound, "Background image not found: \(path)")
            }
            style.background = bg
        }
        if o.aspect != nil, o.padding == nil {
            throw LaochenError(.missingArgument, "style.set aspect only applies together with padding.")
        }
        if let v = o.padding {
            if let a = o.aspect {
                let key = a.trimmingCharacters(in: .whitespaces)
                guard ExportSettings.aspects[key] != nil else {
                    throw LaochenError(.invalidValue, "Unknown aspect \"\(key)\".", hint: "Use source, 16:9, 4:3, 1:1, 3:4 or 9:16.")
                }
                style.paddings[key] = v
            } else if export.aspect == "3:4" || style.paddings[export.aspect] != nil {
                style.paddings[export.aspect] = v
            } else {
                style.padding = v
            }
        }
        if let v = o.cornerRadius { style.cornerRadius = v }
        if let s = o.shadow {
            if let v = s.radius { style.shadow.radius = v }
            if let v = s.opacity { style.shadow.opacity = v }
            if let v = s.offsetY { style.shadow.offsetY = v }
        }
        return OpResult(op: StyleSetOp.opName, summary: "Updated style.", ids: [])
    }
}

// MARK: - Audio

extension Project {
    mutating func setAudio(_ o: AudioSetOp) throws -> OpResult {
        guard o.mic != nil || o.system != nil else {
            throw LaochenError(.missingArgument, "audio.set needs mic and/or system.")
        }
        for (name, patch) in [("mic", o.mic), ("system", o.system)] {
            guard let patch else { continue }
            guard patch.gain != nil || patch.muted != nil else {
                throw LaochenError(.missingArgument, "audio.set \(name) needs gain and/or muted.")
            }
            if name == "mic", sources.mic == nil && trackOverrides.mic.isEmpty {
                throw LaochenError(.notSupported, "This project has no microphone track.")
            }
            if name == "system", sources.system == nil && trackOverrides.system.isEmpty {
                throw LaochenError(.notSupported, "This project has no system audio track.")
            }
        }
        if let p = o.mic { apply(p, to: &audio.mic) }
        if let p = o.system { apply(p, to: &audio.system) }
        return OpResult(op: AudioSetOp.opName, summary: "Updated audio settings.", ids: [])
    }

    private func apply(_ p: AudioPatch, to t: inout AudioTrackSettings) {
        if let g = p.gain { t.gain = g }
        if let m = p.muted { t.muted = m }
    }
}

// MARK: - Replaceable tracks

extension Project {
    mutating func replaceTrack(_ o: TrackReplaceOp) throws -> OpResult {
        guard let asset = mediaAsset(id: o.assetId) else {
            throw LaochenError(.assetNotFound, "No media asset with id \(o.assetId).",
                               hint: "Import media with `laochen track replace <track> --from <file-or-.laochen>`.")
        }
        if o.track.isVideo && asset.kind != .video {
            throw LaochenError(.invalidValue, "Track \(o.track.rawValue) requires a video asset (got \(asset.kind.rawValue) \"\(asset.displayName)\").")
        }
        if o.track.isAudio && asset.kind == .video && asset.hasAudio == false {
            throw LaochenError(.invalidValue, "Asset \"\(asset.displayName)\" has no audio track for \(o.track.rawValue).")
        }

        let start: Double
        let end: Double
        switch (o.start, o.end) {
        case (nil, nil):
            start = 0
            end = sourceDuration
        case (let s?, let e?):
            start = try toSourceTime(s, source: o.source, edge: .start, what: "start")
            end = try toSourceTime(e, source: o.source, edge: .end, what: "end")
        default:
            throw LaochenError(.missingArgument, "track.replace needs both start and end, or neither (for whole-track replacement).")
        }
        guard end - start > Limits.minClipLength else {
            throw LaochenError(.invalidRange, "end (\(fmt(end))) must be greater than start (\(fmt(start))).")
        }

        let aStart = o.sourceStart ?? 0
        let aEnd = o.sourceEnd ?? asset.duration
        guard aStart.isFinite, aEnd.isFinite, aStart >= 0, aEnd > aStart + Limits.minClipLength else {
            throw LaochenError(.invalidRange, "Asset subrange \(fmt(aStart))...\(fmt(aEnd)) is invalid (must satisfy 0 <= sourceStart < sourceEnd).")
        }
        guard aEnd <= asset.duration + Limits.timeTolerance else {
            throw LaochenError(.outOfRange, "sourceEnd \(fmt(aEnd)) is after the end of asset \"\(asset.displayName)\" (\(fmt(asset.duration))).")
        }
        let clampedEnd = min(aEnd, asset.duration)

        carveTrackOverrides(for: o.track, start: start, end: end)
        let fit = o.fit ?? .speed
        let ov = TrackOverride(
            id: nextId(.trackOverride),
            track: o.track,
            assetId: asset.id,
            start: start,
            end: end,
            sourceStart: aStart,
            sourceEnd: clampedEnd,
            fit: fit
        )
        var list = trackOverrides[o.track]
        list.append(ov)
        list.sort { $0.start < $1.start }
        trackOverrides[o.track] = list

        return OpResult(
            op: TrackReplaceOp.opName,
            summary: "Replaced \(o.track.rawValue) source \(fmt(start))...\(fmt(end)) with \(asset.displayName) (\(fit.rawValue)).",
            ids: [ov.id]
        )
    }

    mutating func revertTrack(_ o: TrackRevertOp) throws -> OpResult {
        for kind in TrackKind.allCases {
            if let idx = trackOverrides[kind].firstIndex(where: { $0.id == o.id }) {
                var list = trackOverrides[kind]
                list.remove(at: idx)
                trackOverrides[kind] = list
                var note = ""
                if kind == .camera && !hasCamera && (!camera.segments.isEmpty || !camera.layouts.isEmpty) {
                    camera.segments = []
                    camera.layouts = [:]
                    note = " Cleared camera segments/layouts because no camera source remains."
                }
                return OpResult(
                    op: TrackRevertOp.opName,
                    summary: "Reverted \(kind.rawValue) override \(o.id).\(note)",
                    ids: [o.id]
                )
            }
        }
        throw LaochenError(.overrideNotFound, "No track override with id \(o.id).",
                           hint: "Run `laochen track list` to see active override ids.")
    }

    mutating func clearTrack(_ o: TrackClearOp) throws -> OpResult {
        let count = trackOverrides[o.track].count
        let ids = trackOverrides[o.track].map(\.id)
        trackOverrides[o.track] = []
        var note = ""
        if o.track == .camera && !hasCamera && (!camera.segments.isEmpty || !camera.layouts.isEmpty) {
            camera.segments = []
            camera.layouts = [:]
            note = " Cleared camera segments/layouts because no camera source remains."
        }
        return OpResult(
            op: TrackClearOp.opName,
            summary: "Cleared \(count) override(s) on \(o.track.rawValue).\(note)",
            ids: ids
        )
    }
}
