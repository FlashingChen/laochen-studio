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

    /// The tabs the sidebar shows: the Agent tab lives in the toolbar, the Camera tab only with a camera.
    private var tabs: [SidebarTab] {
        SidebarTab.allCases.filter { $0 != .agent && ($0 != .camera || model.hasCamera) }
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
                        // Only the selected tab names itself, inside the sliding pill.
                        if on {
                            Text(tab.title)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .transition(.asymmetric(
                                    insertion: .opacity.combined(with: .scale(scale: 0.9, anchor: .leading)),
                                    removal: .opacity))
                        }
                    }
                    .foregroundStyle(on ? Palette.accent : Palette.muted)
                    .padding(.horizontal, on ? 10 : 0)
                    // The selected tab keeps its ideal width; the others share what is left evenly.
                    .frame(minWidth: 30, maxWidth: on ? nil : .infinity)
                    .frame(height: 30)
                    .background {
                        if on {
                            Capsule().fill(Palette.control)
                                .matchedGeometryEffect(id: "tabthumb", in: ns)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .layoutPriority(on ? 1 : 0)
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

struct Sidebar: View {
    @Bindable var model: EditorModel

    var body: some View {
        VStack(spacing: 0) {
            SidebarTabs(model: model)
            if model.tab != .agent {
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
    @State private var spin = 0.0

    private var zooms: [ZoomSegment] { model.project.zoomSegments.sorted { $0.start < $1.start } }
    private var selected: ZoomSegment? { zooms.first { $0.id == model.selectedZoomId } }

    var body: some View {
        PanelScroll {
            if let z = selected {
            ControlGroup {
                VStack(alignment: .leading, spacing: 6) {
                    FieldHeader(title: "缓动", value: easeName(z.ease))
                    CapsuleSegmented(items: [
                        SegItem(id: Ease.inOut, title: "柔和", symbol: "scribble.variable", accessibility: "柔和缓动"),
                        SegItem(id: Ease.out, title: "利落", symbol: "bolt", accessibility: "利落缓动"),
                        SegItem(id: Ease.linear, title: "线性", symbol: "line.diagonal", accessibility: "线性缓动"),
                    ], selection: z.ease) { e in model.commit("缩放", EditorOps.zoomEase(z.id, e)) }
                }
            }
            }
            ControlGroup {
                Button {
                    withAnimation(Motion.spring) { spin += 360 }
                    model.regenerateZooms()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 12)).rotationEffect(.degrees(spin))
                        Text("重新生成自动缩放").font(.system(size: 12.5, weight: .medium))
                    }
                    .foregroundStyle(Palette.ink)
                    .frame(maxWidth: .infinity).frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.control))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScale(scale: 0.97))
                .disabled(model.cursorTrack == nil)
                .opacity(model.cursorTrack == nil ? 0.4 : 1)
                .accessibilityLabel("重新生成自动缩放")
            }
        }
    }

    private func easeName(_ e: Ease) -> String {
        switch e { case .inOut: "柔和"; case .out: "利落"; case .linear: "线性"; case .in: "渐入" }
    }
}

// MARK: - Tilt

struct TiltPanel: View {
    var model: EditorModel

    private var source: Double { model.sourceTimeAtPlayhead }
    private var keyframe: TiltKeyframe? { EditorOps.nearestTilt(model.committedProject, atSource: source, tolerance: 0.08) }
    private var pose: (x: Double, y: Double, p: Double) {
        let s = TiltTrack(keyframes: model.project.tiltKeyframes).state(atSource: source)
        return (s.rotateX, s.rotateY, s.perspective)
    }

    var body: some View {
        PanelScroll {
            ControlGroup {
                // Keyframe navigation only when there are keyframes to move between.
                if !model.committedProject.tiltKeyframes.isEmpty {
                HStack(spacing: 6) {
                    IconButton(symbol: "chevron.left", label: "上一个关键帧", size: 28) { model.jumpTilt(forward: false) }
                    Text(keyframeLabel)
                        .font(.system(size: 12)).monospacedDigit().foregroundStyle(Palette.muted)
                        .frame(maxWidth: .infinity).frame(height: 28)
                    IconButton(symbol: "chevron.right", label: "下一个关键帧", size: 28) { model.jumpTilt(forward: true) }
                    IconButton(symbol: "trash", label: "删除关键帧", size: 28, enabled: keyframe != nil) { model.removeTiltAtPlayhead() }
                }
                }
                FieldHeader(title: "预设", value: nil)
                CapsuleSegmented(items: [
                    SegItem(id: 0, title: "平面", symbol: "rectangle", accessibility: "平面"),
                    SegItem(id: 1, title: "轻柔", symbol: "rectangle.portrait.rotate", accessibility: "轻柔倾斜"),
                    SegItem(id: 2, title: "深邃", symbol: "perspective", accessibility: "深邃倾斜"),
                ], selection: presetIndex) { i in
                    let p = [(0.0, 0.0), (8.0, -10.0), (16.0, -20.0)][i]
                    model.commit("倾斜", EditorOps.tilt(model.committedProject, atSource: source, rotateX: p.0, rotateY: p.1))
                }
                OpSlider(model: model, title: "X 轴旋转", valueText: String(format: "%.0f°", pose.x), value: pose.x, range: -30...30, step: 1,
                         label: "X 轴旋转", commitLabel: "倾斜") { EditorOps.tilt(model.committedProject, atSource: source, rotateX: $0) }
                OpSlider(model: model, title: "Y 轴旋转", valueText: String(format: "%.0f°", pose.y), value: pose.y, range: -30...30, step: 1,
                         label: "Y 轴旋转", commitLabel: "倾斜") { EditorOps.tilt(model.committedProject, atSource: source, rotateY: $0) }
                OpSlider(model: model, title: "透视", valueText: String(format: "%.2f", pose.p), value: pose.p, range: 0...1, step: 0.05,
                         label: "透视", commitLabel: "倾斜") { EditorOps.tilt(model.committedProject, atSource: source, perspective: $0) }
            }
        }
    }

    private var keyframeLabel: String {
        let all = model.committedProject.tiltKeyframes.sorted { $0.time < $1.time }
        guard let k = keyframe, let i = all.firstIndex(where: { $0.id == k.id }) else { return all.isEmpty ? "—" : "– / \(all.count)" }
        return "\(i + 1) / \(all.count)"
    }

    private var presetIndex: Int? {
        let presets = [(0.0, 0.0), (8.0, -10.0), (16.0, -20.0)]
        return presets.firstIndex { abs($0.0 - pose.x) < 0.5 && abs($0.1 - pose.y) < 0.5 }
    }
}

// MARK: - Camera

/// The webcam's look and the mode of the selected segment. Where the window sits and how big it is are set on
/// the stage, by dragging; nothing here moves it.
struct CameraPanel: View {
    var model: EditorModel

    private var camera: CameraSettings { model.project.camera }
    private var selected: CameraSegment? { camera.segments.first { $0.id == model.selectedCameraId } }
    private var key: String { model.committedProject.export.aspect }
    private var hasLayout: Bool { model.committedProject.camera.layouts[key].map { !$0.isEmpty } ?? false }

    var body: some View {
        PanelScroll {
            if let c = selected {
                ControlGroup {
                    FieldHeader(title: "片段", value: String(format: "%.1f 秒", c.end - c.start))
                    CapsuleSegmented(items: [
                        SegItem(id: CameraMode.full, title: "全屏", symbol: "rectangle.inset.filled", accessibility: "全屏摄像头"),
                        SegItem(id: CameraMode.hidden, title: "隐藏", symbol: "video.slash", accessibility: "隐藏摄像头"),
                    ], selection: c.mode) { m in model.setCameraMode(c.id, m) }
                }
            }
            ControlGroup {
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
        }
    }
}

// MARK: - Cursor

struct CursorPanel: View {
    var model: EditorModel

    var body: some View {
        let c = model.project.cursor
        PanelScroll {
            ControlGroup {
                OpSlider(model: model, title: "大小", valueText: String(format: "%.1f×", c.size), value: c.size, range: 0.5...3, step: 0.1,
                         label: "光标大小", commitLabel: "光标") { EditorOps.cursor(size: $0) }
                OpSlider(model: model, title: "平滑", valueText: String(format: "%.2f", c.smoothing), value: c.smoothing, range: 0...1, step: 0.05,
                         label: "光标平滑", commitLabel: "光标") { EditorOps.cursor(smoothing: $0) }
            }
            ControlGroup {
                FieldHeader(title: "点击效果", value: nil)
                CapsuleSegmented(items: [
                    SegItem(id: ClickEffect.ripple, title: "波纹", symbol: "circle.dashed", accessibility: "波纹"),
                    SegItem(id: ClickEffect.pulse, title: "脉冲", symbol: "circle.fill", accessibility: "脉冲"),
                    SegItem(id: ClickEffect.none, title: "无", symbol: "nosign", accessibility: "无点击效果"),
                ], selection: c.clickEffect) { e in model.commit("光标", EditorOps.cursor(effect: e)) }
            }
            ControlGroup {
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
            track(title: "麦克风", symbol: "mic", present: p.sources.mic != nil, settings: p.audio.mic,
                  gainOps: { AudioSetOp(mic: AudioPatch(gain: $0)) }, muteOps: { AudioSetOp(mic: AudioPatch(muted: $0)) })
            track(title: "系统音频", symbol: "speaker.wave.2", present: p.sources.system != nil, settings: p.audio.system,
                  gainOps: { AudioSetOp(system: AudioPatch(gain: $0)) }, muteOps: { AudioSetOp(system: AudioPatch(muted: $0)) })
        }
    }

    private func track(title: String, symbol: String, present: Bool, settings: AudioTrackSettings,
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
        }
        .opacity(present ? 1 : 0.4)
        .allowsHitTesting(present)
    }
}
