import AVFoundation
import LaochenCore
import LaochenRender
import SwiftUI

// MARK: - Shared row

/// A titled slider that shows a live draft while dragging and commits one undo step on release.
struct OpSlider: View {
    var model: EditorModel
    var title: String
    var valueText: String
    var value: Double
    var range: ClosedRange<Double>
    var step: Double
    var label: String
    var commitLabel: String
    var enabled = true
    var ops: (Double) -> [EditOp]?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            FieldHeader(title: title, value: valueText)
            CapsuleSlider(value: value, range: range, step: step, label: label,
                          onChange: { model.dragChange(ops($0)) },
                          onEnd: { model.dragEnd(commitLabel, ops($0)) })
        }
        .opacity(enabled ? 1 : 0.4)
        .allowsHitTesting(enabled)
    }
}

// MARK: - Tab control

struct SidebarTabs: View {
    @Bindable var model: EditorModel
    @Namespace private var ns

    /// Persistent top-bar tabs: style (default), camera (only when present), audio.
    /// Zoom and tilt are contextual panels entered when selecting a segment/keyframe;
    /// cursor controls live inside Style; Agent opens from the toolbar.
    private var tabs: [SidebarTab] {
        var result: [SidebarTab] = [.style]
        if model.hasCamera { result.append(.camera) }
        result.append(.audio)
        return result
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(tabs) { tab in
                let on = model.tab == tab
                Button { withAnimation(Motion.spring) { model.tab = tab } } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tab.symbol)
                            .font(.system(size: 13, weight: on ? .medium : .regular))
                            .frame(width: 16)
                        Text(tab.title)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(on ? Palette.accent : Palette.muted)
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background {
                        if on {
                            Capsule().fill(Palette.control)
                                .matchedGeometryEffect(id: "tabthumb", in: ns)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScale(scale: 0.96))
                .help(tab.title)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        // Programmatic switches (selecting a zoom, tilt or camera segment) glide too.
        .animation(Motion.spring, value: model.tab)
        .padding(.horizontal, 10)
        .frame(height: 44)
        .frame(maxWidth: .infinity)
        .hairline(.bottom)
    }
}

private struct ContextualHeader: View {
    var title: String
    var onBack: () -> Void

    var body: some View {
        ZStack {
            HStack {
                Button(action: onBack) {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 12, weight: .semibold))
                        Text("返回")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .foregroundStyle(Palette.accent)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(Capsule().fill(Palette.control.opacity(0.01)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScale(scale: 0.96))
                .accessibilityLabel("返回")
                Spacer()
            }
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.ink)
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        .frame(maxWidth: .infinity)
        .hairline(.bottom)
    }
}

struct Sidebar: View {
    @Bindable var model: EditorModel

    private var isContextual: Bool { model.tab == .zoom || model.tab == .tilt || model.tab == .mask }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if isContextual {
                    ContextualHeader(title: model.tab.title) {
                        withAnimation(Motion.spring) { model.clearSelection() }
                    }
                } else {
                    SidebarTabs(model: model)
                }
            }
            .transition(.opacity)
            .animation(Motion.spring, value: isContextual)

            if model.tab != .agent && !isContextual {
                HStack {
                    Text(model.tab.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink)
                    Spacer()
                }
                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 2)
            }
            ZStack {
                switch model.tab {
                case .zoom: ZoomPanel(model: model)
                case .tilt: TiltPanel(model: model)
                case .mask: MaskPanel(model: model)
                case .camera: CameraPanel(model: model)
                case .cursor: CursorPanel(model: model)
                case .style: StylePanel(model: model)
                case .audio: AudioPanel(model: model)
                case .agent: AgentPanel(model: model, agent: model.agent)
                }
            }
            .id(model.tab)
            .transition(.opacity)
            .animation(Motion.fade, value: model.tab)
        }
        .animation(Motion.spring, value: model.tab)
    }
}

private struct PanelScroll<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) { content }
                .padding(.bottom, 20)
        }
    }
}

// MARK: - Zoom

struct ZoomPanel: View {
    var model: EditorModel
    @State private var draggingCenter: [Double]?

    private var zooms: [ZoomSegment] { model.project.zoomSegments.sorted { $0.start < $1.start } }
    private var selected: ZoomSegment? { zooms.first { $0.id == model.selectedZoomId } }
    private var hasCursorData: Bool { model.cursorTrack != nil }

    private var screenAspect: CGFloat {
        if let s = model.project.sources.screen.size, s.count == 2, s[0] > 0, s[1] > 0 {
            return CGFloat(s[0]) / CGFloat(s[1])
        }
        return 16.0 / 10.0
    }

    var body: some View {
        PanelScroll {
            if let z = selected {
                let rawCenter = currentCenter(for: z)
                let shown = Self.clampCenter(rawCenter, scale: z.scale)
                let effectiveAuto = z.origin == .auto && draggingCenter == nil

                ControlGroup {
                    VStack(alignment: .leading, spacing: 6) {
                        FieldHeader(title: "定位方式", value: effectiveAuto ? "自动跟随" : "手动定位")
                        CapsuleSegmented(items: [
                            SegItem(id: ZoomOrigin.auto, title: "自动跟随", symbol: "cursorarrow.motionlines",
                                    accessibility: "自动跟随", enabled: hasCursorData),
                            SegItem(id: ZoomOrigin.manual, title: "手动定位", symbol: "hand.point.up.left",
                                    accessibility: "手动定位"),
                        ], selection: effectiveAuto ? ZoomOrigin.auto : ZoomOrigin.manual) { origin in
                            guard origin != .auto || hasCursorData else { return }
                            model.commit("缩放定位", EditorOps.zoomOrigin(z.id, origin))
                        }
                        if !hasCursorData {
                            Text("无光标数据")
                                .font(.system(size: 11))
                                .foregroundStyle(Palette.muted)
                        }
                    }
                }

                ControlGroup {
                    VStack(alignment: .leading, spacing: 8) {
                        FieldHeader(title: "当前位置", value: String(format: "%.0f%%, %.0f%%", shown[0] * 100, shown[1] * 100))
                        ZoomFocusPreview(
                            center: shown,
                            scale: z.scale,
                            screenAspect: screenAspect,
                            isAutoFollow: effectiveAuto,
                            onDragChange: { next in
                                draggingCenter = next
                                model.dragChange(EditorOps.zoomCenter(z.id, next, manual: true))
                            },
                            onDragEnd: { next in
                                draggingCenter = nil
                                model.dragEnd("缩放位置", EditorOps.zoomCenter(z.id, next, manual: true))
                            }
                        )
                    }
                }

                ControlGroup {
                    OpSlider(model: model, title: "倍率", valueText: String(format: "%.1f×", z.scale),
                             value: z.scale, range: 1.2...4.0, step: 0.1,
                             label: "缩放倍率", commitLabel: "缩放") { EditorOps.zoomScale(z.id, $0) }
                    VStack(alignment: .leading, spacing: 6) {
                        FieldHeader(title: "缓动", value: easeName(z.ease))
                        CapsuleSegmented(items: [
                            SegItem(id: Ease.inOut, title: "柔和", symbol: "scribble.variable", accessibility: "柔和缓动"),
                            SegItem(id: Ease.out, title: "利落", symbol: "bolt", accessibility: "利落缓动"),
                            SegItem(id: Ease.linear, title: "线性", symbol: "line.diagonal", accessibility: "线性缓动"),
                        ], selection: z.ease) { e in model.commit("缩放", EditorOps.zoomEase(z.id, e)) }
                    }
                    Button {
                        model.removeZoom(z.id)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "trash").font(.system(size: 12))
                            Text("删除缩放").font(.system(size: 12.5, weight: .medium))
                        }
                        .foregroundStyle(Palette.record)
                        .frame(maxWidth: .infinity).frame(height: 28)
                        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.record.opacity(0.08)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScale(scale: 0.97))
                    .accessibilityLabel("删除缩放")
                }
            }
        }
        .onChange(of: model.selectedZoomId) { _, _ in draggingCenter = nil }
    }

    private func currentCenter(for z: ZoomSegment) -> [Double] {
        if let draggingCenter { return draggingCenter }
        let fallback: [Double] = z.center.count == 2
            ? [min(max(z.center[0], 0), 1), min(max(z.center[1], 0), 1)]
            : [0.5, 0.5]
        if z.origin == .auto, let track = model.cursorTrack {
            let t = min(max(model.sourceTimeAtPlayhead, z.start), z.end)
            if let p = EditorOps.cursorPosition(in: track, at: t, earliest: z.start - 0.5) {
                return p
            }
        }
        return fallback
    }

    static func clampCenter(_ center: [Double], scale: Double) -> [Double] {
        let half = 0.5 / max(scale, 1)
        guard half < 0.5 else { return [0.5, 0.5] }
        let cx = center.count == 2 ? center[0] : 0.5
        let cy = center.count == 2 ? center[1] : 0.5
        return [min(max(cx, half), 1 - half), min(max(cy, half), 1 - half)]
    }

    private func easeName(_ e: Ease) -> String {
        switch e { case .inOut: "柔和"; case .out: "利落"; case .linear: "线性"; case .in: "渐入" }
    }
}

/// Interactive miniature screen showing the zoom's current viewport and center crosshair.
private struct ZoomFocusPreview: View {
    var center: [Double]
    var scale: Double
    var screenAspect: CGFloat
    var isAutoFollow: Bool
    var onDragChange: ([Double]) -> Void
    var onDragEnd: ([Double]) -> Void

    var body: some View {
        GeometryReader { g in
            let boxW = max(g.size.width, 1)
            let boxH = max(g.size.height, 1)
            let s = max(scale, 1)
            let rectW = boxW / s
            let rectH = boxH / s
            let cx = CGFloat(center[0]) * boxW
            let cy = CGFloat(center[1]) * boxH
            let rx = min(max(cx - rectW / 2, 0), boxW - rectW)
            let ry = min(max(cy - rectH / 2, 0), boxH - rectH)
            let vx = rx + rectW / 2
            let vy = ry + rectH / 2

            ZStack(alignment: .topLeading) {
                // Subtle screen ground + light guide grid
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Palette.lane)

                Path { path in
                    for i in 1..<4 {
                        let gx = boxW * CGFloat(i) / 4
                        let gy = boxH * CGFloat(i) / 4
                        path.move(to: CGPoint(x: gx, y: 0))
                        path.addLine(to: CGPoint(x: gx, y: boxH))
                        path.move(to: CGPoint(x: 0, y: gy))
                        path.addLine(to: CGPoint(x: boxW, y: gy))
                    }
                }
                .stroke(Color.black.opacity(0.055), lineWidth: 0.75)

                // Current focus viewport rectangle
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Palette.zoom.opacity(0.18))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(Palette.zoom, lineWidth: 1.5)
                    )
                    .frame(width: rectW, height: rectH)
                    .position(x: vx, y: vy)

                // Subtle corner ticks
                cornerTicks(rect: CGRect(x: rx, y: ry, width: rectW, height: rectH))
                    .stroke(Palette.zoomInk, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))

                // Crosshair + center dot
                Path { path in
                    let arm: CGFloat = 5
                    path.move(to: CGPoint(x: vx - arm, y: vy))
                    path.addLine(to: CGPoint(x: vx + arm, y: vy))
                    path.move(to: CGPoint(x: vx, y: vy - arm))
                    path.addLine(to: CGPoint(x: vx, y: vy + arm))
                }
                .stroke(Palette.zoom.opacity(0.7), lineWidth: 1)

                Circle()
                    .fill(Palette.zoom)
                    .frame(width: 6, height: 6)
                    .overlay(Circle().strokeBorder(Color.white, lineWidth: 1.5))
                    .position(x: vx, y: vy)

                // Auto-follow badge
                if isAutoFollow {
                    HStack(spacing: 3) {
                        Image(systemName: "cursorarrow.motionlines")
                            .font(.system(size: 9, weight: .semibold))
                        Text("自动跟随")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(Palette.zoomInk)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(Color.white.opacity(0.88)))
                    .overlay(Capsule().strokeBorder(Palette.zoom.opacity(0.25), lineWidth: 0.5))
                    .padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Palette.hairline, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        onDragChange(normalizedPoint(value.location, boxW: boxW, boxH: boxH))
                    }
                    .onEnded { value in
                        onDragEnd(normalizedPoint(value.location, boxW: boxW, boxH: boxH))
                    }
            )
        }
        .aspectRatio(screenAspect, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .accessibilityElement()
        .accessibilityLabel("缩放位置预览")
        .accessibilityValue(String(format: "%.0f%%, %.0f%%", center[0] * 100, center[1] * 100))
    }

    private func normalizedPoint(_ p: CGPoint, boxW: CGFloat, boxH: CGFloat) -> [Double] {
        let raw = [Double(p.x / boxW), Double(p.y / boxH)]
        let clamped = ZoomPanel.clampCenter(raw, scale: scale)
        let rounded = clamped.map { ($0 * 1000).rounded() / 1000 }
        return ZoomPanel.clampCenter(rounded, scale: scale)
    }

    private func cornerTicks(rect r: CGRect) -> Path {
        let len = min(7, min(r.width, r.height) * 0.24)
        var path = Path()
        // Top-left
        path.move(to: CGPoint(x: r.minX, y: r.minY + len))
        path.addLine(to: CGPoint(x: r.minX, y: r.minY))
        path.addLine(to: CGPoint(x: r.minX + len, y: r.minY))
        // Top-right
        path.move(to: CGPoint(x: r.maxX - len, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX, y: r.minY + len))
        // Bottom-left
        path.move(to: CGPoint(x: r.minX, y: r.maxY - len))
        path.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        path.addLine(to: CGPoint(x: r.minX + len, y: r.maxY))
        // Bottom-right
        path.move(to: CGPoint(x: r.maxX - len, y: r.maxY))
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY - len))
        return path
    }
}

// MARK: - Tilt

struct TiltPanel: View {
    var model: EditorModel

    private var selected: TiltSegment? { model.selectedTilt }
    private var committed: TiltSegment? {
        guard let id = model.selectedTiltId else { return nil }
        return model.committedProject.tiltSegments.first { $0.id == id }
    }

    private var screenAspect: Double {
        if let s = model.project.sources.screen.size, s.count == 2, s[0] > 0, s[1] > 0 {
            return Double(s[0]) / Double(s[1])
        }
        return 16.0 / 9.0
    }

    private var canvasAspect: CGFloat {
        let ratio = (try? AspectRatio.parse(model.project.export.aspect)
            .ratio(sourceSize: model.project.sources.screen.size)) ?? 16.0 / 9.0
        return CGFloat(max(ratio, 0.25))
    }

    private var effectivePadding: Double {
        let key = AspectRatio(rawValue: model.project.export.aspect)?.rawValue
        let aspectKey = (key == "source") ? nil : key
        return model.project.style.effectivePadding(aspect: aspectKey)
    }

    var body: some View {
        PanelScroll {
            if let t = selected {
                let isModified = abs(t.rotateX) > 1e-4 || abs(t.rotateY) > 1e-4 || abs(t.rotateZ) > 1e-4
                    || abs(t.scale - 1.0) > 1e-4 || abs(t.offsetX) > 1e-4 || abs(t.offsetY) > 1e-4
                    || abs(t.perspective - 0.5) > 1e-4

                ControlGroup {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Text("3D 姿态预览").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.ink)
                            Spacer()
                            Text(String(format: "%.0f°, %.0f° · %.2f×", t.rotateX, t.rotateY, t.scale))
                                .font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Palette.muted)
                            Button {
                                model.commit("重置 3D 姿态", EditorOps.tiltUpdate(
                                    t.id, rotateX: 0, rotateY: 0, rotateZ: 0,
                                    perspective: 0.5, scale: 1.0, offsetX: 0, offsetY: 0
                                ))
                            } label: {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(isModified ? Palette.tiltInk : Palette.faint)
                                    .frame(width: 22, height: 22)
                                    .background(Circle().fill(isModified ? Palette.tilt.opacity(0.12) : Palette.control.opacity(0.6)))
                            }
                            .buttonStyle(PressScale(scale: 0.94))
                            .disabled(!isModified)
                            .help("重置 3D 姿态")
                            .accessibilityLabel("重置 3D 姿态")
                        }

                        TiltStagePreview(
                            segment: t,
                            committed: committed ?? t,
                            canvasAspect: canvasAspect,
                            screenAspect: screenAspect,
                            padding: effectivePadding,
                            onRotateChange: { rx, ry in
                                model.dragChange(EditorOps.tiltUpdate(t.id, rotateX: rx, rotateY: ry))
                            },
                            onRotateEnd: { rx, ry in
                                model.dragEnd("3D 旋转", EditorOps.tiltUpdate(t.id, rotateX: rx, rotateY: ry))
                            },
                            onOffsetChange: { ox, oy in
                                model.dragChange(EditorOps.tiltUpdate(t.id, offsetX: ox, offsetY: oy))
                            },
                            onOffsetEnd: { ox, oy in
                                model.dragEnd("3D 位置", EditorOps.tiltUpdate(t.id, offsetX: ox, offsetY: oy))
                            },
                            onResetOffset: {
                                model.commit("居中 3D 卡片", EditorOps.tiltUpdate(t.id, offsetX: 0, offsetY: 0))
                            }
                        )
                    }
                }

                ControlGroup {
                    FieldHeader(title: "预设", value: nil)
                    CapsuleSegmented(items: [
                        SegItem(id: 0, title: "平面", symbol: "rectangle", accessibility: "平面"),
                        SegItem(id: 1, title: "轻柔", symbol: "rectangle.portrait.rotate", accessibility: "轻柔倾斜"),
                        SegItem(id: 2, title: "深邃", symbol: "perspective", accessibility: "深邃倾斜"),
                    ], selection: presetIndex(t)) { i in
                        switch i {
                        case 0:
                            model.commit("3D 倾斜", EditorOps.tiltUpdate(
                                t.id, rotateX: 0, rotateY: 0, rotateZ: 0,
                                perspective: 0.5, scale: 1.0, offsetX: 0, offsetY: 0
                            ))
                        case 1:
                            model.commit("3D 倾斜", EditorOps.tiltUpdate(
                                t.id, rotateX: 8, rotateY: -10, rotateZ: 0,
                                perspective: 0.5, scale: 0.92
                            ))
                        default:
                            model.commit("3D 倾斜", EditorOps.tiltUpdate(
                                t.id, rotateX: 16, rotateY: -20, rotateZ: 0,
                                perspective: 0.65, scale: 0.85
                            ))
                        }
                    }

                    OpSlider(model: model, title: "缩放", valueText: String(format: "%.2f×", t.scale),
                             value: t.scale, range: 0.5...2.5, step: 0.05,
                             label: "3D 缩放", commitLabel: "3D 缩放") {
                        EditorOps.tiltUpdate(t.id, scale: $0)
                    }
                    OpSlider(model: model, title: "X 轴旋转", valueText: String(format: "%.0f°", t.rotateX),
                             value: t.rotateX, range: -30...30, step: 1,
                             label: "X 轴旋转", commitLabel: "3D 倾斜") {
                        EditorOps.tiltUpdate(t.id, rotateX: $0)
                    }
                    OpSlider(model: model, title: "Y 轴旋转", valueText: String(format: "%.0f°", t.rotateY),
                             value: t.rotateY, range: -30...30, step: 1,
                             label: "Y 轴旋转", commitLabel: "3D 倾斜") {
                        EditorOps.tiltUpdate(t.id, rotateY: $0)
                    }
                    OpSlider(model: model, title: "Z 轴旋转", valueText: String(format: "%.0f°", t.rotateZ),
                             value: t.rotateZ, range: -30...30, step: 1,
                             label: "Z 轴旋转", commitLabel: "3D 倾斜") {
                        EditorOps.tiltUpdate(t.id, rotateZ: $0)
                    }
                    OpSlider(model: model, title: "透视", valueText: String(format: "%.2f", t.perspective),
                             value: t.perspective, range: 0...1, step: 0.05,
                             label: "透视", commitLabel: "3D 倾斜") {
                        EditorOps.tiltUpdate(t.id, perspective: $0)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        FieldHeader(title: "缓动", value: easeName(t.ease))
                        CapsuleSegmented(items: [
                            SegItem(id: Ease.inOut, title: "柔和", symbol: "scribble.variable", accessibility: "柔和缓动"),
                            SegItem(id: Ease.out, title: "利落", symbol: "bolt", accessibility: "利落缓动"),
                            SegItem(id: Ease.linear, title: "线性", symbol: "line.diagonal", accessibility: "线性缓动"),
                        ], selection: t.ease) { e in
                            model.commit("3D 倾斜", EditorOps.tiltUpdate(t.id, ease: e))
                        }
                    }

                    Button {
                        model.removeTilt(t.id)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "trash").font(.system(size: 12))
                            Text("删除 3D 片段").font(.system(size: 12.5, weight: .medium))
                        }
                        .foregroundStyle(Palette.record)
                        .frame(maxWidth: .infinity).frame(height: 28)
                        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.record.opacity(0.08)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScale(scale: 0.97))
                    .accessibilityLabel("删除 3D 片段")
                }
            }
        }
    }

    private func presetIndex(_ t: TiltSegment) -> Int? {
        if abs(t.rotateX) < 0.5 && abs(t.rotateY) < 0.5 && abs(t.rotateZ) < 0.5
            && abs(t.scale - 1.0) < 0.02 && abs(t.offsetX) < 0.01 && abs(t.offsetY) < 0.01 { return 0 }
        if abs(t.rotateX - 8) < 0.5 && abs(t.rotateY - (-10)) < 0.5 && abs(t.scale - 0.92) < 0.02 { return 1 }
        if abs(t.rotateX - 16) < 0.5 && abs(t.rotateY - (-20)) < 0.5 && abs(t.scale - 0.85) < 0.02 { return 2 }
        return nil
    }

    private func easeName(_ e: Ease) -> String {
        switch e { case .inOut: "柔和"; case .out: "利落"; case .linear: "线性"; case .in: "渐入" }
    }
}

/// Interactive 3D perspective thumbnail card: drag on the card to rotate X/Y, drag the bottom handle to move X/Y.
private struct TiltStagePreview: View {
    var segment: TiltSegment
    var committed: TiltSegment
    var canvasAspect: CGFloat
    var screenAspect: Double
    var padding: Double
    var onRotateChange: (Double, Double) -> Void
    var onRotateEnd: (Double, Double) -> Void
    var onOffsetChange: (Double, Double) -> Void
    var onOffsetEnd: (Double, Double) -> Void
    var onResetOffset: () -> Void

    @State private var orbitStart: (x: Double, y: Double)?
    @State private var offsetStart: (x: Double, y: Double)?
    @State private var draggingMode: DragMode?

    private enum DragMode { case rotate, position }

    var body: some View {
        GeometryReader { g in
            let boxW = max(g.size.width, 1)
            let boxH = max(g.size.height, 1)
            let miniCanvas = CanvasSize(width: max(Int(boxW.rounded()), 2), height: max(Int(boxH.rounded()), 2))
            let cardSize = CardLayout.cardSize(canvas: miniCanvas, padding: padding, sourceAspect: screenAspect)
            let tiltState = TiltState(
                rotateX: segment.rotateX, rotateY: segment.rotateY, rotateZ: segment.rotateZ,
                perspective: segment.perspective, scale: segment.scale,
                offsetX: segment.offsetX, offsetY: segment.offsetY
            )
            let half = cardSize / 2
            let corners = [Vec2(-half.x, -half.y), Vec2(half.x, -half.y), Vec2(half.x, half.y), Vec2(-half.x, half.y)]
            let baseCenter = Vec2(Double(boxW) / 2, Double(boxH) / 2)
            let shift = Vec2(segment.offsetX * Double(boxW), segment.offsetY * Double(boxH))
            let cardCenter = baseCenter + shift

            let projected: [CGPoint] = corners.map { c in
                let q = TiltTrack.project(c, tilt: tiltState, cardWidth: cardSize.x) ?? c
                let pt = cardCenter + q * segment.scale
                return CGPoint(x: pt.x, y: pt.y)
            }
            let shadowOffset = Vec2(0, 6 * segment.scale)
            let shadowPts: [CGPoint] = corners.map { c in
                let q = TiltTrack.project(c, tilt: tiltState, cardWidth: cardSize.x) ?? c
                let pt = cardCenter + q * segment.scale + shadowOffset
                return CGPoint(x: pt.x, y: pt.y)
            }
            // Bottom-center handle anchor follows the projected card's bottom edge, clamped inside the preview box.
            let bottomMid = CGPoint(
                x: (projected[2].x + projected[3].x) / 2,
                y: (projected[2].y + projected[3].y) / 2
            )
            let handlePos = CGPoint(
                x: min(max(bottomMid.x, 18), boxW - 18),
                y: min(max(bottomMid.y + 12, 18), boxH - 14)
            )

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Palette.lane)

                // Subtle 4x4 alignment grid
                Path { path in
                    for i in 1..<4 {
                        let gx = boxW * CGFloat(i) / 4
                        let gy = boxH * CGFloat(i) / 4
                        path.move(to: CGPoint(x: gx, y: 0))
                        path.addLine(to: CGPoint(x: gx, y: boxH))
                        path.move(to: CGPoint(x: 0, y: gy))
                        path.addLine(to: CGPoint(x: boxW, y: gy))
                    }
                }
                .stroke(Color.black.opacity(0.055), lineWidth: 0.75)

                // Canvas center cross mark
                Path { path in
                    let arm: CGFloat = 5
                    path.move(to: CGPoint(x: boxW / 2 - arm, y: boxH / 2))
                    path.addLine(to: CGPoint(x: boxW / 2 + arm, y: boxH / 2))
                    path.move(to: CGPoint(x: boxW / 2, y: boxH / 2 - arm))
                    path.addLine(to: CGPoint(x: boxW / 2, y: boxH / 2 + arm))
                }
                .stroke(Color.black.opacity(0.16), lineWidth: 1)

                // Projected drop shadow
                quadPath(shadowPts)
                    .fill(Color.black.opacity(0.12))
                    .blur(radius: 4)

                // Projected 3D card surface
                quadPath(projected)
                    .fill(
                        LinearGradient(
                            colors: [Color.white, Color(hex: 0xEEF6F6)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        quadPath(projected)
                            .fill(Palette.tilt.opacity(draggingMode == .rotate ? 0.14 : 0.08))
                    )
                    .overlay(
                        quadPath(projected)
                            .stroke(Palette.tilt, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                    )

                // Subtle mock content lines projected inside the card so 3D perspective reads immediately
                projectedInnerBar(cardSize: cardSize, tilt: tiltState, center: cardCenter, scale: segment.scale)
                    .fill(Palette.tilt.opacity(0.24))

                // Card center dot
                Circle()
                    .fill(Palette.tilt)
                    .frame(width: 5, height: 5)
                    .position(x: cardCenter.x, y: cardCenter.y)

                // Subtle hint pill while idle
                if draggingMode == nil {
                    Text("拖动旋转 3D")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(Palette.tiltInk.opacity(0.85))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.white.opacity(0.82)))
                        .position(x: cardCenter.x, y: max(14, min(cardCenter.y - 16, boxH - 28)))
                        .allowsHitTesting(false)
                }

                // Dedicated position handle at the bottom edge of the projected card
                ZStack {
                    Capsule()
                        .fill(draggingMode == .position ? Palette.tilt : Color.white)
                        .frame(width: 30, height: 18)
                        .overlay(
                            Capsule().strokeBorder(Palette.tilt, lineWidth: 1.25)
                        )
                        .shadow(color: Color.black.opacity(0.16), radius: 2, y: 1)
                    Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(draggingMode == .position ? Color.white : Palette.tiltInk)
                }
                .frame(width: 36, height: 26)
                .contentShape(Rectangle())
                .position(handlePos)
                .onTapGesture(count: 2) { onResetOffset() }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            if offsetStart == nil {
                                offsetStart = (committed.offsetX, committed.offsetY)
                                draggingMode = .position
                            }
                            let next = clampedOffset(
                                x: offsetStart!.x + Double(v.translation.width / boxW),
                                y: offsetStart!.y + Double(v.translation.height / boxH)
                            )
                            onOffsetChange(next.x, next.y)
                        }
                        .onEnded { v in
                            let base = offsetStart ?? (committed.offsetX, committed.offsetY)
                            let next = clampedOffset(
                                x: base.x + Double(v.translation.width / boxW),
                                y: base.y + Double(v.translation.height / boxH)
                            )
                            offsetStart = nil
                            draggingMode = nil
                            onOffsetEnd(next.x, next.y)
                        }
                )
                .help("拖动调整卡片位置（双击居中）")
                .accessibilityLabel("3D 卡片位置手柄")
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Palette.hairline, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { v in
                        if orbitStart == nil {
                            orbitStart = (committed.rotateX, committed.rotateY)
                            draggingMode = .rotate
                        }
                        let next = clampedRotation(
                            x: orbitStart!.x - Double(v.translation.height / boxH) * 60,
                            y: orbitStart!.y + Double(v.translation.width / boxW) * 60
                        )
                        onRotateChange(next.x, next.y)
                    }
                    .onEnded { v in
                        let base = orbitStart ?? (committed.rotateX, committed.rotateY)
                        let next = clampedRotation(
                            x: base.x - Double(v.translation.height / boxH) * 60,
                            y: base.y + Double(v.translation.width / boxW) * 60
                        )
                        orbitStart = nil
                        draggingMode = nil
                        onRotateEnd(next.x, next.y)
                    }
            )
        }
        .aspectRatio(canvasAspect, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("3D 姿态预览卡片")
    }

    private func quadPath(_ pts: [CGPoint]) -> Path {
        Path { p in
            guard pts.count == 4 else { return }
            p.move(to: pts[0])
            p.addLine(to: pts[1])
            p.addLine(to: pts[2])
            p.addLine(to: pts[3])
            p.closeSubpath()
        }
    }

    private func projectedInnerBar(cardSize: Vec2, tilt: TiltState, center: Vec2, scale: Double) -> Path {
        let half = cardSize / 2
        let barCorners = [
            Vec2(-half.x * 0.72, -half.y * 0.65),
            Vec2(half.x * 0.72, -half.y * 0.65),
            Vec2(half.x * 0.72, -half.y * 0.45),
            Vec2(-half.x * 0.72, -half.y * 0.45),
        ]
        let pts = barCorners.map { c -> CGPoint in
            let q = TiltTrack.project(c, tilt: tilt, cardWidth: cardSize.x) ?? c
            let pt = center + q * scale
            return CGPoint(x: pt.x, y: pt.y)
        }
        return quadPath(pts)
    }

    private func clampedRotation(x: Double, y: Double) -> (x: Double, y: Double) {
        let rx = min(max(x, -30), 30).rounded()
        let ry = min(max(y, -30), 30).rounded()
        return (rx, ry)
    }

    private func clampedOffset(x: Double, y: Double) -> (x: Double, y: Double) {
        let ox = (min(max(x, -0.5), 0.5) * 1000).rounded() / 1000
        let oy = (min(max(y, -0.5), 0.5) * 1000).rounded() / 1000
        return (ox, oy)
    }
}

// MARK: - Mask

struct MaskPanel: View {
    var model: EditorModel

    private var mask: MaskSegment? { model.selectedMask }

    var body: some View {
        PanelScroll {
            if let m = mask {
                let rawSource = model.sourceTimeAtPlayhead
                let clampedSource = min(max(rawSource, m.start), m.end)
                let rectRaw = m.rect(atSourceTime: clampedSource)
                let rect = rectRaw.count == 4 ? rectRaw : [0.35, 0.35, 0.30, 0.16]
                let spans = model.committedProject.timeMap.spans(forSource: m.start, m.end)
                let startText = spans.first.map { String(format: "%.1f s", $0.timelineStart) } ?? String(format: "源 %.1f s", m.start)
                let endText = spans.last.map { String(format: "%.1f s", $0.timelineEnd) } ?? String(format: "源 %.1f s", m.end)
                let kfCount = m.keyframes?.count ?? 0
                let isAtKeyframe = m.keyframeIndex(near: clampedSource) != nil
                let isPlayheadInside = rawSource >= m.start - 1e-3 && rawSource <= m.end + 1e-3

                ControlGroup {
                    Button("添加另一个打码", systemImage: "plus") {
                        if let a = spans.first?.timelineStart, let b = spans.last?.timelineEnd, a < b {
                            model.addMask(over: a...b)
                        }
                    }
                    ForEach(model.committedProject.masks.filter { $0.id != m.id && $0.start <= rawSource && rawSource < $0.end }, id: \.id) { other in
                        Button(other.style == .blur ? "切换到模糊打码" : "切换到马赛克打码") {
                            model.selectMask(other.id)
                        }
                    }
                }

                ControlGroup {
                    FieldHeader(title: "打码样式", value: m.style == .blur ? "模糊" : "马赛克")
                    CapsuleSegmented(items: [
                        SegItem(id: MaskStyle.blur, title: "模糊", symbol: "aqi.medium", accessibility: "模糊"),
                        SegItem(id: MaskStyle.mosaic, title: "马赛克", symbol: "squareshape.split.2x2", accessibility: "马赛克"),
                    ], selection: m.style) { style in
                        model.setMaskStyle(m.id, style)
                    }
                    OpSlider(
                        model: model,
                        title: "强度",
                        valueText: "\(Int((m.intensity * 100).rounded()))%",
                        value: m.intensity,
                        range: MaskSegment.intensityRange,
                        step: 0.05,
                        label: "打码强度",
                        commitLabel: "隐私打码"
                    ) { v in
                        EditorOps.maskUpdate(m.id, intensity: (v * 100).rounded() / 100)
                    }
                }

                ControlGroup {
                    FieldHeader(
                        title: "位置关键帧",
                        value: kfCount > 0 ? "\(kfCount) 个" : "静态"
                    )
                    Button {
                        withAnimation(Motion.spring) {
                            model.upsertMaskKeyframe(m.id, at: clampedSource, rect: rect)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: isAtKeyframe ? "diamond.fill" : "diamond")
                                .font(.system(size: 11.5))
                            Text(isAtKeyframe ? "更新此处关键帧" : "在此处添加关键帧")
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .foregroundStyle(isPlayheadInside ? Palette.accent : Palette.muted)
                        .frame(maxWidth: .infinity).frame(height: 28)
                        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                            .fill(isPlayheadInside ? Palette.accent.opacity(0.10) : Palette.control))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScale(scale: 0.97))
                    .disabled(!isPlayheadInside)
                    .opacity(isPlayheadInside ? 1 : 0.5)
                    .accessibilityLabel(isAtKeyframe ? "更新此处关键帧" : "在此处添加关键帧")

                    if m.hasKeyframes {
                        HStack(spacing: 6) {
                            if isAtKeyframe {
                                Button {
                                    withAnimation(Motion.spring) {
                                        model.removeMaskKeyframe(m.id, at: clampedSource)
                                    }
                                } label: {
                                    Text("移除此关键帧")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(Palette.ink)
                                        .frame(maxWidth: .infinity).frame(height: 26)
                                        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.control))
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(PressScale(scale: 0.97))
                                .accessibilityLabel("移除此处关键帧")
                            }
                            Button {
                                withAnimation(Motion.spring) {
                                    model.clearMaskKeyframes(m.id)
                                }
                            } label: {
                                Text("恢复静态")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Palette.muted)
                                    .frame(maxWidth: .infinity).frame(height: 26)
                                    .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.control))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(PressScale(scale: 0.97))
                            .accessibilityLabel("移除所有关键帧并恢复静态")
                        }
                    }
                }

                ControlGroup {
                    FieldHeader(title: "时间范围", value: "\(startText) – \(endText)")
                    maskCoordSlider("X", value: rect[0], maxValue: max(0, 1 - rect[2]), sourceTime: clampedSource) { x in
                        [x, rect[1], rect[2], rect[3]]
                    }
                    maskCoordSlider("Y", value: rect[1], maxValue: max(0, 1 - rect[3]), sourceTime: clampedSource) { y in
                        [rect[0], y, rect[2], rect[3]]
                    }
                    maskCoordSlider("宽", value: rect[2], minValue: 0.02, maxValue: max(0.02, 1 - rect[0]), sourceTime: clampedSource) { w in
                        [rect[0], rect[1], w, rect[3]]
                    }
                    maskCoordSlider("高", value: rect[3], minValue: 0.02, maxValue: max(0.02, 1 - rect[1]), sourceTime: clampedSource) { h in
                        [rect[0], rect[1], rect[2], h]
                    }
                }

                ControlGroup {
                    Button {
                        withAnimation(Motion.spring) { model.removeMask(m.id) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "trash").font(.system(size: 12))
                            Text("删除打码").font(.system(size: 12.5, weight: .medium))
                        }
                        .foregroundStyle(Palette.record)
                        .frame(maxWidth: .infinity).frame(height: 28)
                        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.record.opacity(0.08)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScale(scale: 0.97))
                    .accessibilityLabel("删除打码")
                }
            }
        }
    }

    private func maskCoordSlider(
        _ title: String,
        value: Double,
        minValue: Double = 0,
        maxValue: Double,
        sourceTime: Double,
        build: @escaping (Double) -> [Double]
    ) -> some View {
        let m = mask!
        let upper = max(minValue + 0.001, maxValue)
        return OpSlider(
            model: model,
            title: title,
            valueText: String(format: "%.0f%%", value * 100),
            value: min(max(value, minValue), upper),
            range: minValue...upper,
            step: 0.01,
            label: "打码\(title)",
            commitLabel: "隐私打码"
        ) { v in
            let rounded = (v * 1000).rounded() / 1000
            let nextRect = build(rounded)
            if m.hasKeyframes {
                let updated = m.upsertingKeyframe(at: sourceTime, rect: nextRect)
                return [.maskUpdate(MaskUpdateOp(id: m.id, keyframes: updated, source: true))]
            }
            return EditorOps.maskUpdate(m.id, rect: nextRect)
        }
    }
}

// MARK: - Camera

/// Decodes real frames from `camera.mov` off the main thread for the sidebar preview. Never opens a live camera.
private actor CameraFrameCache {
    static let shared = CameraFrameCache()

    struct Key: Hashable {
        var path: String
        var halfSeconds: Int
    }

    private var cache: [Key: CGImage] = [:]
    private var order: [Key] = []
    private static let capacity = 40

    func image(for url: URL, halfSeconds: Int) async -> CGImage? {
        let key = Key(path: url.path, halfSeconds: max(0, halfSeconds))
        if let hit = cache[key] { return hit }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 2)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 2)
        let cmTime = CMTime(value: CMTimeValue(key.halfSeconds), timescale: 2)
        guard let (cg, _) = try? await generator.image(at: cmTime) else { return nil }
        if cache[key] == nil {
            cache[key] = cg
            order.append(key)
            if order.count > Self.capacity {
                let old = order.removeFirst()
                cache[old] = nil
            }
        }
        return cg
    }
}

/// The webcam's interactive focus preview, look controls and the mode of the selected segment.
struct CameraPanel: View {
    var model: EditorModel
    @State private var draggingFocus: [Double]?

    private var camera: CameraSettings { model.project.camera }
    private var selected: CameraSegment? { camera.segments.first { $0.id == model.selectedCameraId } }
    private var key: String { model.committedProject.export.aspect }
    private var hasLayout: Bool { model.committedProject.camera.layouts[key].map { !$0.isEmpty } ?? false }
    private var cameraURL: URL? {
        model.project.sources.camera.map { model.session.package.url.appendingPathComponent($0.file) }
    }
    private var cameraAspect: Double {
        if let s = model.project.sources.camera?.size, s.count == 2, s[0] > 0, s[1] > 0 {
            return Double(s[0]) / Double(s[1])
        }
        return 4.0 / 3.0
    }
    private var currentFocus: [Double] {
        if let draggingFocus { return draggingFocus }
        if let f = camera.layouts[key]?.focus, f.count == 2 { return f }
        return [0.5, 0.5]
    }
    private var effectiveFocus: [Double] {
        let crop = CameraOverlay.crop(cameraAspect: cameraAspect, rectAspect: 1.0, focus: currentFocus)
        return [crop.center.x, crop.center.y]
    }

    var body: some View {
        let shown = effectiveFocus
        let timeBucket = Int((max(model.sourceTimeAtPlayhead, 0) * 2).rounded())
        PanelScroll {
            if let c = selected {
                ControlGroup {
                    FieldHeader(title: "片段", value: String(format: "%.1f 秒", c.end - c.start))
                    CapsuleSegmented(items: [
                        SegItem(id: CameraMode.full, title: "全屏", symbol: "rectangle.inset.filled", accessibility: "全屏摄像头"),
                        SegItem(id: CameraMode.hidden, title: "隐藏", symbol: "video.slash", accessibility: "隐藏摄像头"),
                    ], selection: c.mode) { m in model.setCameraMode(c.id, m) }
                    Button {
                        model.removeCamera(c.id)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "trash").font(.system(size: 12))
                            Text("删除片段").font(.system(size: 12.5, weight: .medium))
                        }
                        .foregroundStyle(Palette.record)
                        .frame(maxWidth: .infinity).frame(height: 28)
                        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.record.opacity(0.08)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScale(scale: 0.97))
                    .accessibilityLabel("删除摄像头片段")
                }
            }
            ControlGroup {
                VStack(alignment: .leading, spacing: 8) {
                    FieldHeader(title: "画面对准", value: String(format: "%.0f%%, %.0f%%", shown[0] * 100, shown[1] * 100))
                    CameraFocusPreview(
                        cameraURL: cameraURL,
                        halfSeconds: timeBucket,
                        cameraAspect: cameraAspect,
                        focus: currentFocus,
                        mirror: camera.mirror,
                        roundness: camera.roundness,
                        border: camera.border,
                        onDragChange: { next in
                            draggingFocus = next
                            model.dragChange(EditorOps.cameraFocus(aspect: key, next))
                        },
                        onDragEnd: { next in
                            draggingFocus = nil
                            model.dragEnd("摄像头对准", EditorOps.cameraFocus(aspect: key, next))
                        }
                    )
                }
            }
            ControlGroup {
                HStack {
                    Text("边框").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.ink)
                    Spacer()
                    CapsuleToggle(isOn: camera.border, label: "摄像头边框") { model.commit("摄像头", EditorOps.camera(border: $0)) }
                }
                .frame(height: 26)
                HStack {
                    Text("放大时缩小").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.ink)
                    Spacer()
                    CapsuleToggle(isOn: camera.shrinkOnZoom, label: "放大时缩小摄像头") { model.commit("摄像头", EditorOps.camera(shrinkOnZoom: $0)) }
                }
                .frame(height: 26)
                HStack {
                    Text("镜像").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.ink)
                    Spacer()
                    CapsuleToggle(isOn: camera.mirror, label: "镜像摄像头") { model.commit("摄像头", EditorOps.camera(mirror: $0)) }
                }
                .frame(height: 26)
                OpSlider(model: model, title: "圆角", valueText: String(format: "%.0f%%", camera.roundness * 200), value: camera.roundness,
                         range: 0...0.5, step: 0.01, label: "圆角", commitLabel: "摄像头") { EditorOps.camera(roundness: $0) }
            }
            ControlGroup {
                Button { model.commit("摄像头", EditorOps.cameraReset(aspect: key)) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.counterclockwise").font(.system(size: 12))
                        Text("重置 \(key) 布局").font(.system(size: 12.5, weight: .medium))
                    }
                    .foregroundStyle(Palette.ink)
                    .frame(maxWidth: .infinity).frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.control))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScale(scale: 0.97))
                .disabled(!hasLayout)
                .opacity(hasLayout ? 1 : 0.4)
                .accessibilityLabel("重置摄像头布局")
            }
            ControlGroup {
                let camOverrides = model.project.trackOverrides.camera
                FieldHeader(title: "素材源", value: camOverrides.isEmpty ? (model.project.sources.camera != nil ? "原始录制" : "无") : "已替换 \(camOverrides.count)")
                HStack(spacing: 8) {
                    Button { model.replaceTrackFromPanel(track: .camera) } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 11))
                            Text("替换素材…").font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(Palette.ink)
                        .frame(maxWidth: .infinity).frame(height: 26)
                        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.control))
                    }
                    .buttonStyle(PressScale(scale: 0.97))
                    .accessibilityLabel("替换摄像头素材")
                    if !camOverrides.isEmpty {
                        Button { model.clearTrackOverrides(track: .camera) } label: {
                            Text("恢复")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Palette.ink)
                                .frame(height: 26).padding(.horizontal, 10)
                                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.control))
                        }
                        .buttonStyle(PressScale(scale: 0.97))
                        .accessibilityLabel("恢复原始摄像头")
                    }
                }
            }
        }
        .onChange(of: key) { _, _ in draggingFocus = nil }
    }
}

/// Interactive real-frame camera preview showing the uncropped feed and live square crop cutout.
private struct CameraFocusPreview: View {
    var cameraURL: URL?
    var halfSeconds: Int
    var cameraAspect: Double
    var focus: [Double]
    var mirror: Bool
    var roundness: Double
    var border: Bool
    var onDragChange: ([Double]) -> Void
    var onDragEnd: ([Double]) -> Void

    @State private var frame: CGImage?
    @State private var isDragging = false

    private var taskKey: String { "\(cameraURL?.path ?? "")#\(halfSeconds)" }

    var body: some View {
        GeometryReader { g in
            let boxW = max(g.size.width, 1)
            let boxH = max(g.size.height, 1)
            let crop = CameraOverlay.crop(cameraAspect: cameraAspect, rectAspect: 1.0, focus: focus)
            let visX = mirror ? (1.0 - crop.x - crop.width) : crop.x
            let cropRect = CGRect(
                x: CGFloat(visX) * boxW,
                y: CGFloat(crop.y) * boxH,
                width: CGFloat(crop.width) * boxW,
                height: CGFloat(crop.height) * boxH
            )
            let cornerRadius = min(CGFloat(roundness) * cropRect.width, min(cropRect.width, cropRect.height) / 2)
            let cx = cropRect.midX
            let cy = cropRect.midY

            ZStack(alignment: .topLeading) {
                // Full uncropped camera picture (or clean dark fallback with silhouette guides).
                if let frame {
                    Image(decorative: frame, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: boxW, height: boxH)
                        .scaleEffect(x: mirror ? -1 : 1, y: 1)
                } else {
                    fallbackFrame(width: boxW, height: boxH)
                }

                // Dim outer cropped-out regions around the live cutout.
                Path { path in
                    path.addRect(CGRect(x: 0, y: 0, width: boxW, height: boxH))
                    path.addRoundedRect(in: cropRect, cornerSize: CGSize(width: cornerRadius, height: cornerRadius),
                                        style: .continuous)
                }
                .fill(Color.black.opacity(0.48), style: FillStyle(eoFill: true))

                // Cutout border matching camera.border live.
                if border {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.92), lineWidth: 2)
                        .frame(width: cropRect.width, height: cropRect.height)
                        .overlay {
                            if isDragging {
                                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                    .strokeBorder(Palette.accent.opacity(0.85), lineWidth: 1)
                                    .padding(-1.5)
                            }
                        }
                        .position(x: cx, y: cy)
                } else {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(isDragging ? Palette.accent : Color.white.opacity(0.55),
                                      style: StrokeStyle(lineWidth: isDragging ? 1.5 : 1, dash: [4, 3]))
                        .frame(width: cropRect.width, height: cropRect.height)
                        .position(x: cx, y: cy)
                }

                // Subtle center crosshair + focus dot.
                Path { path in
                    let arm: CGFloat = 6
                    path.move(to: CGPoint(x: cx - arm, y: cy))
                    path.addLine(to: CGPoint(x: cx + arm, y: cy))
                    path.move(to: CGPoint(x: cx, y: cy - arm))
                    path.addLine(to: CGPoint(x: cx, y: cy + arm))
                }
                .stroke(Color.white.opacity(0.75), lineWidth: 1)

                Circle()
                    .fill(isDragging ? Palette.accent : Color.white)
                    .frame(width: 5, height: 5)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.35), lineWidth: 0.75))
                    .position(x: cx, y: cy)

                // Hint pill.
                Text("拖动对准人物")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.95))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.black.opacity(0.55)))
                    .position(x: boxW / 2, y: boxH - 14)
                    .opacity(isDragging ? 0 : 1)
                    .animation(Motion.fade, value: isDragging)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Palette.hairline, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        isDragging = true
                        onDragChange(focusPoint(for: value.location, boxW: boxW, boxH: boxH, crop: crop))
                    }
                    .onEnded { value in
                        isDragging = false
                        onDragEnd(focusPoint(for: value.location, boxW: boxW, boxH: boxH, crop: crop))
                    }
            )
        }
        .aspectRatio(CGFloat(max(cameraAspect, 0.25)), contentMode: .fit)
        .frame(maxWidth: .infinity)
        .task(id: taskKey) {
            guard let cameraURL else { frame = nil; return }
            frame = await CameraFrameCache.shared.image(for: cameraURL, halfSeconds: halfSeconds)
        }
        .accessibilityElement()
        .accessibilityLabel("摄像头画面对准预览")
        .accessibilityValue(String(format: "%.0f%%, %.0f%%", focus[0] * 100, focus[1] * 100))
    }

    private func fallbackFrame(width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            LinearGradient(
                colors: [Color(hex: 0x262A33), Color(hex: 0x171A21)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            // Subtle framing guide grid.
            Path { path in
                for i in 1..<3 {
                    let gx = width * CGFloat(i) / 3
                    let gy = height * CGFloat(i) / 3
                    path.move(to: CGPoint(x: gx, y: 0))
                    path.addLine(to: CGPoint(x: gx, y: height))
                    path.move(to: CGPoint(x: 0, y: gy))
                    path.addLine(to: CGPoint(x: width, y: gy))
                }
            }
            .stroke(Color.white.opacity(0.06), lineWidth: 0.75)

            // Subtle person silhouette guide.
            Image(systemName: "person.fill")
                .resizable()
                .scaledToFit()
                .frame(height: height * 0.56)
                .foregroundStyle(Color.white.opacity(0.14))
                .offset(y: height * 0.08)
                .scaleEffect(x: mirror ? -1 : 1, y: 1)
        }
        .frame(width: width, height: height)
    }

    private func focusPoint(for location: CGPoint, boxW: CGFloat, boxH: CGFloat, crop: WebcamRect) -> [Double] {
        let vx = Double(location.x / boxW)
        let vy = Double(location.y / boxH)
        let rawFx = mirror ? (1.0 - vx) : vx
        let rawFy = vy
        let fx = crop.width >= 1 ? 0.5 : min(max(rawFx, crop.width / 2), 1 - crop.width / 2)
        let fy = crop.height >= 1 ? 0.5 : min(max(rawFy, crop.height / 2), 1 - crop.height / 2)
        let rounded = [(fx * 1000).rounded() / 1000, (fy * 1000).rounded() / 1000]
        return [
            crop.width >= 1 ? 0.5 : min(max(rounded[0], crop.width / 2), 1 - crop.width / 2),
            crop.height >= 1 ? 0.5 : min(max(rounded[1], crop.height / 2), 1 - crop.height / 2),
        ]
    }
}

// MARK: - Cursor

private struct CursorSectionContent: View {
    var model: EditorModel

    var body: some View {
        let c = model.project.cursor
        VStack(alignment: .leading, spacing: 10) {
            OpSlider(model: model, title: "大小", valueText: String(format: "%.1f×", c.size), value: c.size, range: 0.5...3, step: 0.1,
                     label: "光标大小", commitLabel: "光标") { EditorOps.cursor(size: $0) }
            OpSlider(model: model, title: "平滑", valueText: String(format: "%.2f", c.smoothing), value: c.smoothing, range: 0...1, step: 0.05,
                     label: "光标平滑", commitLabel: "光标") { EditorOps.cursor(smoothing: $0) }
            VStack(alignment: .leading, spacing: 6) {
                FieldHeader(title: "点击效果", value: nil)
                CapsuleSegmented(items: [
                    SegItem(id: ClickEffect.ripple, title: "波纹", symbol: "circle.dashed", accessibility: "波纹"),
                    SegItem(id: ClickEffect.pulse, title: "脉冲", symbol: "circle.fill", accessibility: "脉冲"),
                    SegItem(id: ClickEffect.none, title: "无", symbol: "nosign", accessibility: "无点击效果"),
                ], selection: c.clickEffect) { e in model.commit("光标", EditorOps.cursor(effect: e)) }
            }
            .padding(.top, 2)
            HStack {
                Text("显示光标").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.ink)
                Spacer()
                CapsuleToggle(isOn: c.visible, label: "显示光标") { model.commit("光标", EditorOps.cursor(visible: $0)) }
            }
            .frame(height: 26)
            HStack {
                Text("闲置时隐藏").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.ink)
                Spacer()
                CapsuleToggle(isOn: c.hideWhenIdle, label: "闲置时隐藏光标") { model.commit("光标", EditorOps.cursor(hideWhenIdle: $0)) }
            }
            .frame(height: 26)
        }
    }
}

struct CursorPanel: View {
    var model: EditorModel

    var body: some View {
        PanelScroll {
            ControlGroup {
                CursorSectionContent(model: model)
            }
        }
    }
}

// MARK: - Style

struct BackgroundSwatch: Identifiable, Equatable {
    var id: String
    var name: String
    var colors: [String]
    /// Quiet, low-saturation backdrops; the Mac's wallpapers above them are the colorful choice.
    static let all: [BackgroundSwatch] = [
        .init(id: "graphite", name: "石墨", colors: ["#3A3F48", "#1C1F24"]),
        .init(id: "ink", name: "墨蓝", colors: ["#2B3A55", "#141B2A"]),
        .init(id: "moss", name: "苔绿", colors: ["#46523F", "#1F261E"]),
        .init(id: "clay", name: "陶土", colors: ["#B8A28E", "#8A7462"]),
        .init(id: "fog", name: "雾灰", colors: ["#E9EAEE", "#C6CAD3"]),
        .init(id: "paper", name: "纸白", colors: ["#F4F1EA", "#DED7C9"]),
        .init(id: "slate", name: "岩灰", colors: ["#1f2937", "#4b5563"]),
    ]
    func matches(_ b: Background) -> Bool {
        b.type == .gradient && (b.colors ?? []).map { $0.lowercased() } == colors.map { $0.lowercased() }
    }
}

struct StylePanel: View {
    var model: EditorModel
    @State private var wallpapers: [Wallpapers.Item] = []

    var body: some View {
        let s = model.project.style
        PanelScroll {
            if !model.project.cameraOnly {
                ControlGroup {
                    FieldHeader(title: "壁纸", value: nil)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(wallpapers) { w in
                        let on = s.background.type == .image && s.background.path == Wallpapers.packagePath(for: URL(fileURLWithPath: w.path))
                        Button { model.useWallpaper(w.path) } label: { WallpaperThumb(item: w, selected: on) }
                            .buttonStyle(PressScale(scale: 0.97))
                            .help(w.name)
                            .accessibilityLabel("\(w.name) 壁纸")
                            .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
            ControlGroup {
                FieldHeader(title: "颜色", value: BackgroundSwatch.all.first { $0.matches(s.background) }?.name)
                HStack(spacing: 0) {
                    ForEach(BackgroundSwatch.all) { sw in
                        let on = sw.matches(s.background)
                        Button { model.commit("样式", EditorOps.style(background: .gradient(sw.colors))) } label: {
                            Circle()
                                .fill(LinearGradient(colors: sw.colors.compactMap { Color(hexString: $0) }, startPoint: .topLeading, endPoint: .bottomTrailing))
                                .frame(width: 24, height: 24)
                                .overlay(Circle().strokeBorder(Color.black.opacity(0.1), lineWidth: 0.5))
                                .padding(3)
                                .overlay(Circle().strokeBorder(on ? Palette.accent : .clear, lineWidth: 1.5))
                        }
                        .buttonStyle(PressScale(scale: 0.94))
                        .help(sw.name)
                        .accessibilityLabel("\(sw.name) 背景")
                        .accessibilityAddTraits(on ? .isSelected : [])
                        if sw.id != BackgroundSwatch.all.last?.id { Spacer(minLength: 0) }
                    }
                }
            }
                ControlGroup {
                    OpSlider(model: model, title: "阴影", valueText: String(format: "%.0f%%", s.shadow.opacity * 100), value: s.shadow.opacity * 100, range: 0...100, step: 5,
                             label: "阴影强度", commitLabel: "样式") { EditorOps.style(shadow: ShadowPatch(opacity: $0 / 100)) }
                    OpSlider(model: model, title: "阴影柔度", valueText: String(format: "%.0f", s.shadow.radius), value: s.shadow.radius, range: 0...120, step: 5,
                             label: "阴影柔度", commitLabel: "样式") { EditorOps.style(shadow: ShadowPatch(radius: $0)) }
                }
            }
            ControlGroup {
                FieldHeader(title: "光标", value: nil)
                CursorSectionContent(model: model)
            }
        }
        .onAppear { if wallpapers.isEmpty { wallpapers = Wallpapers.list() } }
    }
}

/// A 16:10 preview of a wallpaper, decoded off the main thread.
struct WallpaperThumb: View {
    var item: Wallpapers.Item
    var selected: Bool
    @State private var image: CGImage?

    var body: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(Palette.track)
            .overlay {
                if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
            }
            .aspectRatio(1.6, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5))
            .padding(2.5)
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(selected ? Palette.accent : .clear, lineWidth: 1.5))
            .task(id: item.path) { image = await WallpaperThumbnails.shared.image(for: item.path) }
    }
}

// MARK: - Audio

struct AudioPanel: View {
    var model: EditorModel

    var body: some View {
        let p = model.project
        PanelScroll {
            track(kind: .mic, title: "麦克风", symbol: "mic",
                  present: p.sources.mic != nil || !p.trackOverrides.mic.isEmpty,
                  overrides: p.trackOverrides.mic, settings: p.audio.mic,
                  gainOps: { AudioSetOp(mic: AudioPatch(gain: $0)) }, muteOps: { AudioSetOp(mic: AudioPatch(muted: $0)) })
            track(kind: .system, title: "系统音频", symbol: "speaker.wave.2",
                  present: p.sources.system != nil || !p.trackOverrides.system.isEmpty,
                  overrides: p.trackOverrides.system, settings: p.audio.system,
                  gainOps: { AudioSetOp(system: AudioPatch(gain: $0)) }, muteOps: { AudioSetOp(system: AudioPatch(muted: $0)) })
        }
    }

    private func track(kind: TrackKind, title: String, symbol: String, present: Bool,
                       overrides: [TrackOverride], settings: AudioTrackSettings,
                       gainOps: @escaping (Double) -> AudioSetOp, muteOps: @escaping (Bool) -> AudioSetOp) -> some View {
        ControlGroup {
            FieldHeader(title: title, value: present ? (settings.muted ? "已静音" : String(format: "%+.0f dB", settings.gain)) : "—")
            HStack(spacing: 10) {
                CapsuleSlider(value: settings.gain, range: -30...12, step: 1, label: "\(title)增益",
                              onChange: { model.dragChange([.audioSet(gainOps($0))]) },
                              onEnd: { model.dragEnd("音频", [.audioSet(gainOps($0))]) })
                Button { model.commit("音频", [.audioSet(muteOps(!settings.muted))]) } label: {
                    Image(systemName: settings.muted ? (symbol == "mic" ? "mic.slash" : "speaker.slash") : symbol)
                        .font(.system(size: 13))
                        .foregroundStyle(settings.muted ? Color.white : Palette.ink)
                        .frame(width: 28, height: 28)
                        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(settings.muted ? Palette.ink : Palette.control))
                }
                .buttonStyle(PressScale())
                .accessibilityLabel(settings.muted ? "取消静音\(title)" : "静音\(title)")
                .accessibilityAddTraits(.isButton)
            }
            .opacity(present ? 1 : 0.4)
            .allowsHitTesting(present)
            HStack(spacing: 8) {
                Button { model.replaceTrackFromPanel(track: kind) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 10.5))
                        Text(overrides.isEmpty ? "替换音轨…" : "替换 (\(overrides.count))…")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(Palette.ink)
                    .frame(maxWidth: .infinity).frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.control))
                }
                .buttonStyle(PressScale(scale: 0.97))
                .accessibilityLabel("替换\(title)素材")
                if !overrides.isEmpty {
                    Button { model.clearTrackOverrides(track: kind) } label: {
                        Text("恢复")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Palette.ink)
                            .frame(height: 24).padding(.horizontal, 10)
                            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.control))
                    }
                    .buttonStyle(PressScale(scale: 0.97))
                    .accessibilityLabel("恢复原始\(title)")
                }
            }
        }
    }
}
