import AppKit
import LaochenCore
import LaochenRender
import SwiftUI

/// Direct manipulation on the stage, drawn over the preview. Every drag is a draft that is committed as one undo
/// step on release (`EditorModel.stageEdit`), so a person, the CLI and an agent still share one write path.
///
/// - Framing (a zoom segment selected, paused): the stage shows the flat card; the segment's framing box can be
///   dragged, scaled from its corners or with a pinch, and a click elsewhere on the card re-aims it. A click off
///   the card ends framing.
/// - Otherwise, while paused on a flat unzoomed frame: grips on the card edges set the padding, the grip in the
///   top-left corner sets the corner radius, and a double-click on the card adds a zoom looking at that point.
/// - The webcam (when the project has one, paused, not framing): it sits above the card, so it takes the clicks
///   on it. The small window is dragged to move and resized from its corners; the full picture is dragged to
///   move its crop. A double-click on either switches full on or off at the playhead. Hidden, it is no target.
struct StageOverlay: View {
    var model: EditorModel
    let size: CGSize

    @State private var hovering = false
    @State private var moveStart: Vec2?
    @State private var maskMoveStart: [Double]?
    @State private var maskResizeStart: [Double]?
    @State private var pinchStart: Double?
    @State private var activeGrip: String?
    /// A drag on the webcam: the window as it was when the press began, and whether the pointer has travelled.
    @State private var camDrag: CameraDrag?
    @State private var camGuides: CameraStage.Guides?
    @State private var camNear = false
    @State private var focusStart: Vec2?

    struct CameraDrag { var start: CGRect; var moved = false }

    private static let space = "stage"

    var body: some View {
        let layout = StageLayout(size: size, project: model.project)
        let cam = CameraStage(stage: layout, project: model.project)
        let playing = model.playback.isPlaying
        // While playing nothing here is interactive: do not read the time then, or this re-runs every frame.
        let time = playing ? 0 : model.playback.time
        // While the camera is full the card is not on screen: its grips and clicks must not work on thin air.
        let cardGone = !playing && (cam?.state(atTimeline: time).cardOpacity ?? 1) < 0.05
        ZStack(alignment: .topLeading) {
            if playing {
                Color.clear.allowsHitTesting(false)
            } else if model.isFraming, let z = model.selectedZoom {
                framing(layout, z)
                    .transition(.opacity)
            } else if model.isMaskEditing, let m = model.selectedMask {
                maskEditor(layout, m)
                    .transition(.opacity)
            } else if cardGone {
                Color.clear.allowsHitTesting(false)
            } else if StageLayout.showsFlatCard(model.project, timelineTime: time) {
                cardGrips(layout)
            } else if let id = model.zoomAtPlayhead {
                // The frame is zoomed: a click on it selects that zoom, which opens its framing box here.
                Color.white.opacity(0.001)
                    .frame(width: size.width, height: size.height)
                    .onTapGesture { withAnimation(Motion.spring) { model.selectZoom(id) } }
                    .onHover { inside in if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
                    .accessibilityLabel("编辑缩放")
                    .accessibilityAddTraits(.isButton)
            }
            // The webcam is above the card, so it is the last layer: its hit areas win over the card's.
            if !model.playback.isPlaying, !model.isFraming, !model.isMaskEditing, let cam {
                cameraLayer(cam, mode: cam.interaction(atTimeline: time))
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .coordinateSpace(name: Self.space)
        .onContinuousHover { phase in
            if case .active(let p) = phase {
                if !hovering { withAnimation(Motion.fade) { hovering = true } }
                let near = cam.map { $0.windowRect.insetBy(dx: -18, dy: -18).contains(p) } ?? false
                if near != camNear { withAnimation(Motion.fade) { camNear = near } }
            } else {
                withAnimation(Motion.fade) { hovering = false; camNear = false }
            }
        }
        .animation(Motion.spring, value: model.isFraming)
    }

    // MARK: Framing

    private func framing(_ layout: StageLayout, _ z: ZoomSegment) -> some View {
        let box = layout.framingRect(z)
        let card = layout.cardRect
        return ZStack(alignment: .topLeading) {
            // Dim everything but the framed part, so the box reads as "this is what the video shows".
            Path { p in
                p.addRect(CGRect(origin: .zero, size: size))
                p.addRoundedRect(in: box, cornerSize: CGSize(width: 8, height: 8))
            }
            .fill(Color.black.opacity(0.42), style: FillStyle(eoFill: true))
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture(coordinateSpace: .named(Self.space)).onEnded { v in
                if card.contains(v.location) {
                    model.commit("缩放", layout.recenterOps(committed(z), at: v.location))
                } else {
                    withAnimation(Motion.spring) { model.selectZoom(nil) }
                }
            })

            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.white, lineWidth: 2)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.001)))
                .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
                .frame(width: box.width, height: box.height)
                .offset(x: box.minX, y: box.minY)
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
                    .onChanged { v in
                        let c = committed(z)
                        if moveStart == nil { moveStart = StageLayout.center(c) }
                        model.stageEdit("缩放", layout.moveOps(c, from: moveStart!, translation: v.translation), ended: false)
                    }
                    .onEnded { v in
                        let c = committed(z)
                        model.stageEdit("缩放", layout.moveOps(c, from: moveStart ?? StageLayout.center(c), translation: v.translation), ended: true)
                        moveStart = nil
                    })
                .accessibilityLabel("缩放取景框")

            ForEach(Array(corners(box).enumerated()), id: \.offset) { i, p in
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().strokeBorder(Palette.accent, lineWidth: 1.5))
                    .frame(width: 11, height: 11)
                    .scaleEffect(activeGrip == "corner\(i)" ? 1.25 : 1)
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
                    .position(p)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                        .onChanged { v in
                            if activeGrip == nil { withAnimation(Motion.snap) { activeGrip = "corner\(i)" } }
                            model.stageEdit("缩放", layout.scaleOps(committed(z), corner: v.location), ended: false)
                        }
                        .onEnded { v in
                            model.stageEdit("缩放", layout.scaleOps(committed(z), corner: v.location), ended: true)
                            withAnimation(Motion.snap) { activeGrip = nil }
                        })
                    .accessibilityLabel("缩放比例")
            }

            if box.width > 90, box.height > 50 {
                Text(String(format: "%.1f×", z.scale))
                    .font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8).frame(height: 20)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.black.opacity(0.62)))
                    .position(x: box.midX, y: box.maxY - 20)
                    .allowsHitTesting(false)
                    .contentTransition(.numericText())
            }
        }
        .gesture(MagnifyGesture()
            .onChanged { v in
                let c = committed(z)
                if pinchStart == nil { pinchStart = c.scale }
                model.stageEdit("缩放", layout.scaleOps(c, scale: pinchStart! * v.magnification), ended: false)
            }
            .onEnded { v in
                let c = committed(z)
                model.stageEdit("缩放", layout.scaleOps(c, scale: (pinchStart ?? c.scale) * v.magnification), ended: true)
                pinchStart = nil
            })
    }

    private func corners(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
    }

    /// The segment as saved (drags compute from it, not from the draft they are producing).
    private func committed(_ z: ZoomSegment) -> ZoomSegment {
        model.committedProject.zoomSegments.first { $0.id == z.id } ?? z
    }

    // MARK: Mask editing

    private func committedMask(_ m: MaskSegment) -> MaskSegment {
        model.committedProject.masks.first { $0.id == m.id } ?? m
    }

    private func maskSourceTime(_ m: MaskSegment) -> Double {
        min(max(model.sourceTimeAtPlayhead, m.start), m.end)
    }

    private func maskRectAtPlayhead(_ m: MaskSegment) -> [Double] {
        let r = m.rect(atSourceTime: maskSourceTime(m))
        return r.count == 4 ? r : [0.35, 0.35, 0.30, 0.16]
    }

    private func maskUpdateOps(_ m: MaskSegment, rect next: [Double]) -> [EditOp] {
        if m.hasKeyframes {
            let updated = m.upsertingKeyframe(at: maskSourceTime(m), rect: next)
            return [.maskUpdate(MaskUpdateOp(id: m.id, keyframes: updated, source: true))]
        }
        return EditorOps.maskUpdate(m.id, rect: next)
    }

    private func maskRectInStage(_ m: MaskSegment, layout: StageLayout) -> CGRect {
        let r = maskRectAtPlayhead(m)
        let a = layout.stagePoint(Vec2(r[0], r[1]))
        let b = layout.stagePoint(Vec2(r[0] + r[2], r[1] + r[3]))
        return CGRect(x: a.x, y: a.y, width: max(b.x - a.x, 4), height: max(b.y - a.y, 4))
    }

    private func maskEditor(_ layout: StageLayout, _ m: MaskSegment) -> some View {
        let box = maskRectInStage(m, layout: layout)
        let card = layout.cardRect
        let amber = Color(red: 0.85, green: 0.47, blue: 0.02)
        return ZStack(alignment: .topLeading) {
            // Clicking outside the mask box ends mask editing.
            Color.white.opacity(0.001)
                .frame(width: size.width, height: size.height)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture(coordinateSpace: .named(Self.space)).onEnded { v in
                    if !card.contains(v.location) || !box.contains(v.location) {
                        withAnimation(Motion.spring) { model.selectMask(nil) }
                    }
                })

            ForEach(model.project.masks.filter { $0.id != m.id && $0.start <= model.sourceTimeAtPlayhead && model.sourceTimeAtPlayhead < $0.end }, id: \.id) { other in
                let otherBox = maskRectInStage(other, layout: layout)
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(amber.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .background(Color.white.opacity(0.001))
                    .frame(width: otherBox.width, height: otherBox.height)
                    .offset(x: otherBox.minX, y: otherBox.minY)
                    .onTapGesture { model.selectMask(other.id) }
                    .accessibilityLabel("选择其他打码区域")
            }

            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(amber, lineWidth: 2)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.white.opacity(0.001)))
                .shadow(color: .black.opacity(0.28), radius: 4, y: 1)
                .frame(width: box.width, height: box.height)
                .offset(x: box.minX, y: box.minY)
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
                    .onChanged { v in
                        let c = committedMask(m)
                        if maskMoveStart == nil { maskMoveStart = maskRectAtPlayhead(c) }
                        let base = maskMoveStart!
                        let dx = Double(v.translation.width / max(card.width, 1))
                        let dy = Double(v.translation.height / max(card.height, 1))
                        let nx = min(max(base[0] + dx, 0), max(0, 1 - base[2]))
                        let ny = min(max(base[1] + dy, 0), max(0, 1 - base[3]))
                        let next = [nx, ny, base[2], base[3]].map { ($0 * 1000).rounded() / 1000 }
                        model.stageEdit("隐私打码", maskUpdateOps(c, rect: next), ended: false)
                    }
                    .onEnded { v in
                        let c = committedMask(m)
                        let base = maskMoveStart ?? maskRectAtPlayhead(c)
                        let dx = Double(v.translation.width / max(card.width, 1))
                        let dy = Double(v.translation.height / max(card.height, 1))
                        let nx = min(max(base[0] + dx, 0), max(0, 1 - base[2]))
                        let ny = min(max(base[1] + dy, 0), max(0, 1 - base[3]))
                        let next = [nx, ny, base[2], base[3]].map { ($0 * 1000).rounded() / 1000 }
                        model.stageEdit("隐私打码", maskUpdateOps(c, rect: next), ended: true)
                        maskMoveStart = nil
                    })
                .accessibilityLabel("隐私打码区域")

            ForEach(Array(corners(box).enumerated()), id: \.offset) { i, p in
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().strokeBorder(amber, lineWidth: 1.5))
                    .frame(width: 11, height: 11)
                    .scaleEffect(activeGrip == "mask\(i)" ? 1.25 : 1)
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
                    .position(p)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                        .onChanged { v in
                            if activeGrip == nil { withAnimation(Motion.snap) { activeGrip = "mask\(i)" } }
                            let c = committedMask(m)
                            if maskResizeStart == nil { maskResizeStart = maskRectAtPlayhead(c) }
                            let next = resizeMaskRect(maskResizeStart!, corner: i, translation: v.translation, cardSize: card.size)
                            model.stageEdit("隐私打码", maskUpdateOps(c, rect: next), ended: false)
                        }
                        .onEnded { v in
                            let c = committedMask(m)
                            let base = maskResizeStart ?? maskRectAtPlayhead(c)
                            let next = resizeMaskRect(base, corner: i, translation: v.translation, cardSize: card.size)
                            model.stageEdit("隐私打码", maskUpdateOps(c, rect: next), ended: true)
                            maskResizeStart = nil
                            withAnimation(Motion.snap) { activeGrip = nil }
                        })
                    .accessibilityLabel("调整打码大小")
            }

            if box.width > 76, box.height > 28 {
                let badge = m.hasKeyframes
                    ? "\(m.style == .mosaic ? "马赛克" : "模糊") · \(m.keyframes?.count ?? 0)帧"
                    : (m.style == .mosaic ? "马赛克" : "模糊")
                Text(badge)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7).frame(height: 18)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(amber.opacity(0.88)))
                    .position(x: box.midX, y: max(14, box.minY - 12))
                    .allowsHitTesting(false)
            }
        }
    }

    private func resizeMaskRect(_ base: [Double], corner: Int, translation: CGSize, cardSize: CGSize) -> [Double] {
        let minSide = 0.02
        var x0 = base[0], y0 = base[1], x1 = base[0] + base[2], y1 = base[1] + base[3]
        let dx = Double(translation.width / max(cardSize.width, 1))
        let dy = Double(translation.height / max(cardSize.height, 1))
        switch corner {
        case 0: // top-left
            x0 = min(max(x0 + dx, 0), x1 - minSide)
            y0 = min(max(y0 + dy, 0), y1 - minSide)
        case 1: // top-right
            x1 = max(min(x1 + dx, 1), x0 + minSide)
            y0 = min(max(y0 + dy, 0), y1 - minSide)
        case 2: // bottom-right
            x1 = max(min(x1 + dx, 1), x0 + minSide)
            y1 = max(min(y1 + dy, 1), y0 + minSide)
        default: // bottom-left
            x0 = min(max(x0 + dx, 0), x1 - minSide)
            y1 = max(min(y1 + dy, 1), y0 + minSide)
        }
        return [x0, y0, x1 - x0, y1 - y0].map { ($0 * 1000).rounded() / 1000 }
    }

    // MARK: Card grips

    private func cardGrips(_ layout: StageLayout) -> some View {
        let card = layout.cardRect
        let show = hovering || activeGrip != nil
        return ZStack(alignment: .topLeading) {
            Color.white.opacity(0.001)
                .frame(width: card.width, height: card.height)
                .offset(x: card.minX, y: card.minY)
                .gesture(SpatialTapGesture(count: 2, coordinateSpace: .named(Self.space)).onEnded { v in
                    let n = layout.cardPoint(v.location)
                    guard layout.contains(cardPoint: n) else { return }
                    let c = ZoomFraming.clampCenter(n, scale: 2, canvas: layout.canvas, cardSize: layout.cardSize)
                    withAnimation(Motion.spring) { model.addZoomAtPlayhead(center: [c.x, c.y], scale: 2) }
                })
                .accessibilityLabel("画面卡片")

            ForEach(StageLayout.Edge.allCases, id: \.self) { edge in
                let horizontal = edge == .left || edge == .right
                let id = "edge\(edge)"
                Capsule()
                    .fill(Color.white)
                    .frame(width: horizontal ? 6 : 36, height: horizontal ? 36 : 6)
                    .scaleEffect(activeGrip == id ? 1.25 : 1)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                    .frame(width: horizontal ? 24 : 56, height: horizontal ? 56 : 24)
                    .contentShape(Rectangle())
                    .position(layout.gripCenter(edge))
                    .opacity(show ? 1 : 0)
                    .onHover { inside in
                        if inside { (horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push() } else { NSCursor.pop() }
                    }
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                        .onChanged { v in
                            if activeGrip == nil { withAnimation(Motion.snap) { activeGrip = id } }
                            model.stageEdit("样式", layout.paddingOps(edge: edge, to: v.location), ended: false)
                        }
                        .onEnded { v in
                            model.stageEdit("样式", layout.paddingOps(edge: edge, to: v.location), ended: true)
                            withAnimation(Motion.snap) { activeGrip = nil }
                        })
                    .accessibilityLabel("边距")
            }

            Circle()
                .fill(Color.white)
                .overlay(Circle().strokeBorder(Palette.accent, lineWidth: 1.5))
                .frame(width: 10, height: 10)
                .scaleEffect(activeGrip == "radius" ? 1.25 : 1)
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                .frame(width: 28, height: 28)
                .contentShape(Circle())
                .position(layout.radiusGrip)
                .opacity(show ? 1 : 0)
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                    .onChanged { v in
                        if activeGrip == nil { withAnimation(Motion.snap) { activeGrip = "radius" } }
                        model.stageEdit("样式", layout.radiusOps(to: v.location), ended: false)
                    }
                    .onEnded { v in
                        model.stageEdit("样式", layout.radiusOps(to: v.location), ended: true)
                        withAnimation(Motion.snap) { activeGrip = nil }
                    })
                .accessibilityLabel("圆角")
        }
    }
}


// MARK: - Webcam

extension StageOverlay {
    /// The webcam as it was saved (drags compute from it, not from the draft they are producing).
    private func committedCamera() -> CameraStage? {
        let p = model.committedProject
        return CameraStage(stage: StageLayout(size: size, project: p), project: p)
    }

    @ViewBuilder
    func cameraLayer(_ cam: CameraStage, mode: CameraStage.Interaction) -> some View {
        switch mode {
        case .none: EmptyView()
        case .window: windowHandles(cam)
        case .full: fullHandles(cam)
        case .transition: doubleClickArea(cam.rect(atTimeline: model.playback.time))
        }
    }

    private func doubleClickArea(_ r: CGRect) -> some View {
        Color.white.opacity(0.001)
            .frame(width: r.width, height: r.height)
            .offset(x: r.minX, y: r.minY)
            .onTapGesture(count: 2) { withAnimation(Motion.spring) { model.toggleFullAtPlayhead() } }
            .accessibilityHidden(true)
    }

    // MARK: Small window

    private func windowHandles(_ cam: CameraStage) -> some View {
        let rect = cam.windowRect
        let radius = cam.windowRadius
        let active = camNear || model.cameraWindowSelected || camDrag != nil
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Color.white.opacity(0.001))
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                .pointerStyle(.grabIdle)
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                    .onChanged { v in
                        guard let c = committedCamera() else { return }
                        if camDrag == nil {
                            camDrag = CameraDrag(start: c.windowRect)
                            model.selectCameraWindow()
                        }
                        guard var d = camDrag, d.moved || hypot(v.translation.width, v.translation.height) > CameraStage.dragSlop else { return }
                        d.moved = true
                        camDrag = d
                        let r = c.moveOps(from: d.start, translation: v.translation, snap: !NSEvent.modifierFlags.contains(.option))
                        camGuides = r.guides.isEmpty ? nil : r.guides
                        model.stageEdit("摄像头", r.ops, ended: false)
                    }
                    .onEnded { v in
                        defer { camDrag = nil; camGuides = nil }
                        guard let c = committedCamera(), let d = camDrag, d.moved else { return }
                        let r = c.moveOps(from: d.start, translation: v.translation, snap: !NSEvent.modifierFlags.contains(.option))
                        model.stageEdit("摄像头", r.ops, ended: true)
                    })
                .simultaneousGesture(TapGesture(count: 2).onEnded { withAnimation(Motion.spring) { model.toggleFullAtPlayhead() } })
                .accessibilityLabel("摄像头窗口")
                .accessibilityHint("拖动以移动，双击切换全屏")
                .accessibilityAddTraits(.isButton)

            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Color.white, lineWidth: 2)
                .shadow(color: .black.opacity(0.3), radius: 5, y: 1)
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                .opacity(active ? 1 : 0)
                .allowsHitTesting(false)

            if let g = camGuides {
                if let x = g.x { guide(horizontal: false).offset(x: x - 0.5) }
                if let y = g.y { guide(horizontal: true).offset(y: y - 0.5) }
            }

            ForEach(Array(CameraStage.Corner.allCases.enumerated()), id: \.offset) { i, corner in
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().strokeBorder(Palette.accent, lineWidth: 1.5))
                    .frame(width: 11, height: 11)
                    .scaleEffect(activeGrip == "cam\(i)" ? 1.25 : 1)
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
                    .position(cam.gripCenter(corner, in: rect, radius: radius))
                    .opacity(active ? 1 : 0)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                        .onChanged { v in
                            guard let c = committedCamera() else { return }
                            if camDrag == nil {
                                camDrag = CameraDrag(start: c.windowRect)
                                model.selectCameraWindow()
                                withAnimation(Motion.snap) { activeGrip = "cam\(i)" }
                            }
                            guard var d = camDrag, d.moved || hypot(v.translation.width, v.translation.height) > CameraStage.dragSlop else { return }
                            d.moved = true
                            camDrag = d
                            model.stageEdit("摄像头", c.resizeOps(from: d.start, corner: corner, translation: v.translation), ended: false)
                        }
                        .onEnded { v in
                            defer { camDrag = nil; withAnimation(Motion.snap) { activeGrip = nil } }
                            guard let c = committedCamera(), let d = camDrag, d.moved else { return }
                            model.stageEdit("摄像头", c.resizeOps(from: d.start, corner: corner, translation: v.translation), ended: true)
                        })
                    .accessibilityLabel("摄像头大小")
            }
        }
    }

    private func guide(horizontal: Bool) -> some View {
        Rectangle()
            .fill(Color.white.opacity(0.9))
            .frame(width: horizontal ? size.width : 1, height: horizontal ? 1 : size.height)
            .shadow(color: .black.opacity(0.35), radius: 1)
            .allowsHitTesting(false)
    }

    // MARK: Full picture

    private func fullHandles(_ cam: CameraStage) -> some View {
        let rect = cam.fullRect
        let movable = cam.fullCanMoveFocus
        return Color.white.opacity(0.001)
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
            .pointerStyle(movable ? .grabIdle : nil)
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.space))
                .onChanged { v in
                    guard let c = committedCamera() else { return }
                    if focusStart == nil { focusStart = c.fullCrop.center }
                    model.stageEdit("摄像头", c.focusOps(startFocus: focusStart!, translation: v.translation), ended: false)
                }
                .onEnded { v in
                    defer { focusStart = nil }
                    guard let c = committedCamera() else { return }
                    model.stageEdit("摄像头", c.focusOps(startFocus: focusStart ?? c.fullCrop.center, translation: v.translation), ended: true)
                })
            .simultaneousGesture(TapGesture(count: 2).onEnded { withAnimation(Motion.spring) { model.toggleFullAtPlayhead() } })
            .accessibilityLabel("摄像头画面")
            .accessibilityAddTraits(.isButton)
    }
}
