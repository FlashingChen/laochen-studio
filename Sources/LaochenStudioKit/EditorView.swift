import AppKit
import LaochenCore
import LaochenRender
import MetalKit
import SwiftUI

struct PreviewRepresentable: NSViewRepresentable {
    var controller: PreviewController
    func makeNSView(context: Context) -> MTKView {
        let v = MTKView(frame: .zero)
        controller.attach(v)
        return v
    }
    func updateNSView(_ v: MTKView, context: Context) {}
}

struct EditorView: View {
    @Bindable var model: EditorModel
    @Bindable var session: ProjectSession

    /// One window on a light #F8FAFD ground: the toolbar on top (traffic lights live in it), the stage with the
    /// inspector card on its right, the timeline card across the bottom (its own tool row, then the tracks).
    static let toolbarH: CGFloat = 46
    static let inspectorW: CGFloat = 300
    static let timelineBarH: CGFloat = 40
    static let transportH: CGFloat = 56

    init(model: EditorModel) {
        self.model = model
        self.session = model.session
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            HStack(spacing: 0) {
                stageArea
                Sidebar(model: model)
                    .frame(width: Self.inspectorW)
                    .frame(maxHeight: .infinity)
                    .background(Palette.surface)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Palette.hairline))
                    .padding(.trailing, 12).padding(.bottom, 12)
            }
            VStack(spacing: 0) {
                TimelineBar(model: model)
                    .frame(height: Self.timelineBarH)
                    .hairline(.bottom)
                TimelineRepresentable(model: model)
                    .frame(height: CGFloat(model.timelineHeight))
                    .frame(maxWidth: .infinity)
            }
            .background(Palette.surface)
            .hairline(.top)
            .animation(Motion.spring, value: model.visibleAuxTrackCount)
        }
        .background(Palette.chrome)
        .overlay(alignment: .topLeading) {
            if model.overlay == .history { historyLayer }
        }
        .overlay {
            if let export = model.exportModel { exportLayer(export) }
        }
        .ignoresSafeArea()
        .frame(minWidth: 1100, minHeight: 720)
        .animation(Motion.spring, value: model.overlay)
        .animation(Motion.spring, value: model.exportModel == nil)
        .animation(Motion.spring, value: session.pendingReload != nil)
        .animation(Motion.spring, value: model.banner)
    }

    // MARK: Stage

    private var stageArea: some View {
        VStack(spacing: 0) {
            GeometryReader { g in
                let pad: CGFloat = 32, bottom: CGFloat = 4
                let region = CGSize(width: max(60, g.size.width - 2 * pad), height: max(60, g.size.height - pad - bottom))
                let aspect = (try? AspectRatio.parse(model.stageAspect).ratio(sourceSize: model.committedProject.sources.screen.size)) ?? 16.0 / 9.0
                let w = min(region.width, region.height * aspect), h = w / aspect
                ZStack {
                    preview
                        .frame(width: w, height: h)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.black.opacity(0.06)))
                        .accessibilityLabel("预览")
                    StageOverlay(model: model, size: CGSize(width: w, height: h))
                        .frame(width: w, height: h)
                }
                .frame(width: w, height: h)
                .position(x: g.size.width / 2, y: pad + region.height / 2)
            }
            .overlay(alignment: .top) { notices.padding(.top, 10) }
            transport
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.well)
    }

    @ViewBuilder private var preview: some View {
        if let still = model.stillImage {
            Image(decorative: still, scale: 1).resizable().scaledToFill()
        } else {
            PreviewRepresentable(controller: model.preview)
        }
    }

    // MARK: Transport

    /// Aspect on the left; previous cut, play, next cut in the middle; time / duration and speed on the right.
    private var transport: some View {
        let pb = model.playback
        return HStack(spacing: 0) {
            aspectMenu.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                IconButton(symbol: "backward.end.fill", label: "上一个剪辑点", size: 32, tint: Palette.muted) { model.jumpCut(forward: false) }
                Button { pb.togglePlay() } label: {
                    Image(systemName: pb.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(Palette.ink))
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(PressScale())
                .accessibilityLabel(pb.isPlaying ? "暂停" : "播放")
                IconButton(symbol: "forward.end.fill", label: "下一个剪辑点", size: 32, tint: Palette.muted) { model.jumpCut(forward: true) }
            }
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    // Its own view: only the label follows the playhead, not the whole editor.
                    TimecodeLabel(playback: pb)
                        .frame(width: 60, height: 17)
                    Text("/ " + PlayheadClock.timecode(pb.duration)).font(.system(size: 13)).foregroundStyle(Palette.muted)
                }
                Button { pb.cycleSpeed() } label: {
                    Text(pb.rate == 1 ? "1×" : (pb.rate == 0.5 ? "0.5×" : "2×")).font(.system(size: 12, weight: .medium))
                        .foregroundStyle(pb.rate == 1 ? Palette.muted : Palette.ink)
                        .padding(.horizontal, 9).frame(height: 26)
                        .background(Capsule().fill(Palette.surface))
                        .overlay(Capsule().strokeBorder(Palette.hairline))
                }
                .buttonStyle(PressScale())
                .accessibilityLabel("播放速度")
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .monospacedDigit()
        .padding(.horizontal, 24)
        .frame(height: Self.transportH)
    }

    /// The output aspect, where its effect shows: the stage reshapes, export uses it (one undo step).
    private var aspectMenu: some View {
        let current = AspectRatio(rawValue: model.stageAspect) ?? .widescreen
        return Menu {
            ForEach(AspectRatio.allCases, id: \.rawValue) { (a: AspectRatio) in
                aspectMenuButton(a, isCurrent: a == current)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "aspectratio").font(.system(size: 12, weight: .medium))
                Text(current.displayName).font(.system(size: 12.5, weight: .medium))
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.muted)
            }
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 12).frame(height: 30)
            .background(Capsule().fill(Palette.surface))
            .overlay(Capsule().strokeBorder(Palette.hairline))
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("画面比例 \(current.displayName)")
        .help("画面比例")
    }

    @ViewBuilder
    private func aspectMenuButton(_ a: AspectRatio, isCurrent: Bool) -> some View {
        Button {
            withAnimation(Motion.spring) {
                _ = model.commit("画面比例", [.outputSet(OutputSetOp(aspect: a.rawValue))])
            }
        } label: {
            if isCurrent {
                Label(a.displayName, systemImage: "checkmark")
            } else {
                Text(a.displayName)
            }
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 6) {
            Color.clear.frame(width: 76)   // traffic lights
            Button { StudioController.shared.showLibrary() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                    Text("项目").font(.system(size: 12.5, weight: .medium))
                }
                .foregroundStyle(Palette.ink)
                .padding(.leading, 9).padding(.trailing, 11).frame(height: 30)
                .background(Capsule().fill(Palette.control))
                .contentShape(Capsule())
            }
            .buttonStyle(PressScale(scale: 0.97))
            .accessibilityLabel("返回项目与录制主页")
            .help("返回项目与录制主页")
            ProjectTitle(name: model.projectName) { name in
                StudioController.shared.rename(path: AppModel.key(model.session.package.url), to: name)
            }
            .padding(.trailing, 2)
            EditorGroupMenuButton(path: AppModel.key(model.session.package.url),
                                  currentGroup: model.session.project.group)
            .padding(.trailing, 2)
            IconButton(symbol: "arrow.uturn.backward", label: "撤销", enabled: model.canUndo) { model.undo() }
            IconButton(symbol: "arrow.uturn.forward", label: "重做", enabled: model.canRedo) { model.redo() }
            IconButton(symbol: "clock.arrow.circlepath", label: "历史记录与检查点",
                       background: model.overlay == .history ? Palette.control : nil) {
                model.refreshCheckpoints(); model.overlay = model.overlay == .history ? .none : .history
            }
            IconButton(symbol: "trash", label: "移到废纸篓") {
                StudioController.shared.confirmDeleteCurrentProject()
            }
            Spacer(minLength: 12)
            recordButton
            agentButton
            Button { model.openExport() } label: {
                Label("导出", systemImage: "square.and.arrow.up").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 14).frame(height: 30)
                    .background(Capsule().fill(Palette.primary))
                    .contentShape(Capsule())
            }
            .buttonStyle(PressScale(scale: 0.97))
            .accessibilityLabel("导出")
            .help("导出 (⌘E)")
        }
        .padding(.leading, 8).padding(.trailing, 14)
        .frame(height: Self.toolbarH)
        .frame(maxWidth: .infinity)
        .background(Palette.chrome)
    }

    private var recordButton: some View {
        Button { StudioController.shared.showRecord() } label: {
            HStack(spacing: 6) {
                Circle().fill(Palette.record).frame(width: 8, height: 8)
                Text("录制").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Palette.ink)
            }
            .padding(.leading, 10).padding(.trailing, 12).frame(height: 30)
            .background(Capsule().fill(Palette.control))
            .contentShape(Capsule())
        }
        .buttonStyle(PressScale(scale: 0.97))
        .accessibilityLabel("录制")
        .help("录制 (⌘R)")
    }

    private var agentButton: some View {
        let on = model.tab == .agent
        // The Agent panel lives here only; pressing the button again goes back to the tab that was open.
        return Button { withAnimation(Motion.spring) { model.tab = on ? model.tabBeforeAgent : .agent } } label: {
            HStack(spacing: 7) {
                // A neutral mark: the agent's own logo at toolbar size read as a warning triangle.
                Image(systemName: "sparkles").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.ink)
                Text("助手").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Palette.ink)
            }
            .padding(.leading, 10).padding(.trailing, 12).frame(height: 30)
            .background(Capsule().fill(on ? Palette.accent.opacity(0.16) : Palette.control))
            .contentShape(Capsule())
        }
        .buttonStyle(PressScale(scale: 0.97))
        .accessibilityLabel("助手")
    }

    // MARK: Notices

    private var notices: some View {
        VStack(spacing: 8) {
            if session.pendingReload != nil || session.externalProblem != nil {
                HStack(spacing: 6) {
                    Image(systemName: "doc.badge.clock").font(.system(size: 13)).foregroundStyle(Palette.muted)
                        .padding(.leading, 10)
                    if session.pendingReload != nil {
                        PillButton(title: "重新加载", symbol: "arrow.clockwise", prominent: true) { model.reloadExternal() }
                    }
                    IconButton(symbol: "xmark", label: "保留当前版本", size: 28) { model.keepMine() }
                }
                .padding(4).glass(radius: Radius.card)
                .transition(.opacity.combined(with: .offset(y: -6)))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("磁盘上的项目文件已更改")
            }
            if let banner = model.banner {
                Text(banner).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Palette.record).lineLimit(2)
                    .padding(.horizontal, 14).frame(minHeight: 34).glass(radius: Radius.card)
                    .transition(.opacity.combined(with: .offset(y: -6)))
            }
            if let failure = model.previewFailure {
                Text(failure).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Palette.record).lineLimit(2)
                    .padding(.horizontal, 14).frame(minHeight: 34).glass(radius: Radius.card)
            }
        }
    }

    // MARK: Overlays

    private var historyLayer: some View {
        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.001).onTapGesture { model.overlay = .none }
            HistoryPanel(model: model)
                .offset(x: 160, y: Self.toolbarH + 6)
                .transition(.opacity.combined(with: .offset(y: -6)))
        }
    }

    private func exportLayer(_ export: ExportModel) -> some View {
        ZStack {
            Color.black.opacity(0.18)
                .ignoresSafeArea()
                .onTapGesture { model.closeExport() }
            ExportSheet(export: export, onClose: { model.closeExport() })
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
        }
    }
}

/// The playhead time. An AppKit label on its own display link: a SwiftUI text bound to the time made SwiftUI lay
/// out the whole window on every frame of playback.
private struct TimecodeLabel: NSViewRepresentable {
    var playback: PlaybackEngine

    func makeNSView(context: Context) -> TimecodeField {
        let f = TimecodeField(labelWithString: PlayheadClock.timecode(playback.untrackedTime))
        f.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        f.textColor = NSColor(Palette.ink)
        f.alignment = .right
        f.setAccessibilityLabel("时间")
        f.read = { [weak playback] in playback?.untrackedTime ?? 0 }
        return f
    }

    func updateNSView(_ f: TimecodeField, context: Context) { f.refresh() }
}

final class TimecodeField: NSTextField {
    var read: (() -> Double)?
    private var link: CADisplayLink?
    private var shown = ""

    // A fixed size: new text must not ask SwiftUI for a layout pass.
    override var intrinsicContentSize: NSSize { NSSize(width: 60, height: 17) }
    override func invalidateIntrinsicContentSize() {}

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        let l = displayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func tick(_ l: CADisplayLink) { refresh() }

    func refresh() {
        guard let read else { return }
        let text = PlayheadClock.timecode(read())
        if text != shown { shown = text; stringValue = text }
    }
}

/// The row over the timeline: split at the playhead on the left, the timeline's magnification on the right.
private struct TimelineBar: View {
    @Bindable var model: EditorModel
    @State private var spin = 0.0
    @State private var showTracks = false

    var body: some View {
        HStack(spacing: 8) {
            Button { model.split() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "scissors").font(.system(size: 12, weight: .medium))
                    Text("分割").font(.system(size: 12.5, weight: .medium))
                }
                .foregroundStyle(Palette.ink)
                .padding(.horizontal, 12).frame(height: 28)
                .background(Capsule().fill(Palette.control))
                .contentShape(Capsule())
            }
            .buttonStyle(PressScale(scale: 0.97))
            .accessibilityLabel("在播放头处分割")
            .help("在播放头处分割 (S)")

            Button {
                withAnimation(Motion.spring) { spin += 360 }
                model.regenerateZooms()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 11.5, weight: .medium))
                        .rotationEffect(.degrees(spin))
                    Text("重新生成缩放").font(.system(size: 12.5, weight: .medium))
                }
                .foregroundStyle(Palette.ink)
                .padding(.horizontal, 12).frame(height: 28)
                .background(Capsule().fill(Palette.control))
                .contentShape(Capsule())
            }
            .buttonStyle(PressScale(scale: 0.97))
            .disabled(model.cursorTrack == nil)
            .opacity(model.cursorTrack == nil ? 0.4 : 1)
            .accessibilityLabel("重新生成自动缩放")
            .help("根据光标轨迹重新生成自动缩放")

            Divider().frame(height: 16).padding(.horizontal, 4)

            tracksButton

            Spacer()
            IconButton(symbol: "minus.magnifyingglass", label: "缩小时间轴", size: 28, tint: Palette.muted) {
                model.timelineZoom = max(1, model.timelineZoom / 1.5)
            }
            // A log scale: each step of the slider multiplies the magnification.
            CapsuleSlider(value: log(model.timelineZoom), range: 0...log(TimelineViewport.maxZoom), label: "时间轴缩放",
                          onChange: { model.timelineZoom = exp($0) }, onEnd: { model.timelineZoom = exp($0) })
                .frame(width: 120)
            IconButton(symbol: "plus.magnifyingglass", label: "放大时间轴", size: 28, tint: Palette.muted) {
                model.timelineZoom = min(TimelineViewport.maxZoom, model.timelineZoom * 1.5)
            }
        }
        .padding(.horizontal, 16)
    }

    private var hasHiddenAuxContent: Bool {
        (!model.visibleAuxTracks.contains(.tilt) && !model.scene.tilts.isEmpty)
            || (!model.visibleAuxTracks.contains(.mask) && !model.scene.masks.isEmpty)
            || (model.hasCamera && !model.visibleAuxTracks.contains(.camera) && !model.scene.cameras.isEmpty)
    }

    private var tracksButton: some View {
        let openCount = model.visibleAuxTrackCount
        let availableHint = model.hasCamera ? "3D 倾斜、打码、摄像头" : "3D 倾斜、打码"
        return Button {
            showTracks.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "square.stack.3d.down.right")
                    .font(.system(size: 11.5, weight: .medium))
                Text("轨道")
                    .font(.system(size: 12.5, weight: .medium))
                if openCount > 0 {
                    Text("\(openCount)")
                        .font(.system(size: 10.5, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(.white)
                        .frame(minWidth: 16, minHeight: 16)
                        .padding(.horizontal, 3)
                        .background(Capsule().fill(Palette.accent))
                } else {
                    if hasHiddenAuxContent {
                        Circle()
                            .fill(Palette.accent)
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                    }
                    Text(availableHint)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Palette.muted)
            }
            .foregroundStyle(openCount > 0 ? Palette.accent : Palette.ink)
            .padding(.horizontal, 11).frame(height: 28)
            .background(Capsule().fill(openCount > 0 ? Palette.accent.opacity(0.10) : Palette.control))
            .overlay(Capsule().strokeBorder(openCount > 0 ? Palette.accent.opacity(0.28) : Color.clear, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(PressScale(scale: 0.97))
        .accessibilityLabel("选择显示轨道")
        .accessibilityValue(openCount > 0 ? "已展开 \(openCount) 条" : "全部收起，包含\(availableHint)")
        .help("展开或收起辅助轨道：\(availableHint)（可多选）")
        .popover(isPresented: $showTracks, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("显示轨道")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.muted)
                    .padding(.horizontal, 10)
                    .padding(.top, 2)
                    .padding(.bottom, 4)

                auxTrackRow(.tilt, title: "3D 倾斜", symbol: "cube", count: model.scene.tilts.count, tint: Color(red: 0.05, green: 0.54, blue: 0.54))
                auxTrackRow(.mask, title: "打码", symbol: "eye.slash", count: model.scene.masks.count, tint: Color(red: 0.85, green: 0.47, blue: 0.02))
                if model.hasCamera {
                    auxTrackRow(.camera, title: "摄像头", symbol: "video", count: model.scene.cameras.count, tint: Palette.accent)
                }
            }
            .padding(8)
            .frame(width: 212)
        }
    }

    private func auxTrackRow(_ track: AuxiliaryTrack, title: String, symbol: String, count: Int, tint: Color) -> some View {
        let on = model.visibleAuxTracks.contains(track)
        return Button {
            withAnimation(Motion.spring) { model.toggleAuxTrack(track) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: on ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(on ? tint : Palette.muted.opacity(0.6))
                    .frame(width: 16)
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(on ? tint : Palette.muted)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Palette.ink)
                Spacer(minLength: 8)
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 11, weight: .medium)).monospacedDigit()
                        .foregroundStyle(on ? tint : Palette.muted)
                        .padding(.horizontal, 6)
                        .frame(height: 18)
                        .background(Capsule().fill(on ? tint.opacity(0.14) : Palette.control))
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(on ? tint.opacity(0.08) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(on ? "已勾选" : "未勾选")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
