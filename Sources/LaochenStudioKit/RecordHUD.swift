import AppKit
import LaochenCapture
import SwiftUI

/// The floating record capsule: idle (close, source, audio, Record), countdown, and the compact recording pill.
struct RecordHUD: View {
    @Bindable var model: RecordModel
    var onClose: (() -> Void)? = nil

    static let idleWidth: CGFloat = 520
    static let recordingWidth: CGFloat = 228

    private var size: CGSize {
        switch model.phase {
        case .idle: CGSize(width: Self.idleWidth, height: 56)
        case .countdown, .starting: CGSize(width: 64, height: 64)
        case .recording, .paused, .stopping: CGSize(width: Self.recordingWidth, height: 48)
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            if let p = model.problem { problemCapsule(p).transition(.scale(scale: 0.7).combined(with: .opacity)) }
            if model.phase == .idle, model.source == .window {
                selectedWindowPill.transition(.scale(scale: 0.9, anchor: .bottom).combined(with: .opacity))
            }
            if model.phase == .idle, model.cameraDrawerOpen {
                cameraDrawer.transition(.scale(scale: 0.94, anchor: .bottom).combined(with: .opacity))
            }
            ZStack {
                idleLayer.frame(width: Self.idleWidth, height: 56).opacity(model.phase == .idle ? 1 : 0).scaleEffect(model.phase == .idle ? 1 : 0.85)
                    .allowsHitTesting(model.phase == .idle)
                countLayer.frame(width: 64, height: 64).opacity(isCount ? 1 : 0).scaleEffect(isCount ? 1 : 0.85).allowsHitTesting(isCount)
                recLayer.frame(width: Self.recordingWidth, height: 48).opacity(isRec ? 1 : 0).scaleEffect(isRec ? 1 : 0.85).allowsHitTesting(isRec)
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous))
            .glass(radius: Radius.sheet)
        }
        .animation(Motion.spring, value: model.phase)
        .animation(Motion.spring, value: model.source)
        .animation(Motion.spring, value: model.problem)
        .animation(Motion.spring, value: model.camera)
        .animation(Motion.spring, value: model.cameraLive)
        .animation(Motion.spring, value: model.cameraDrawerOpen)
        .animation(Motion.spring, value: model.cameras.count)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 16)
    }

    private var isCount: Bool { if case .countdown = model.phase { true } else { model.phase == .starting } }
    private var isRec: Bool { model.phase == .recording || model.phase == .paused || model.phase == .stopping }

    // MARK: Idle

    private var idleLayer: some View {
        HStack(spacing: 10) {
            IconButton(symbol: "xmark", label: "关闭", size: 28, tint: Palette.muted) {
                onClose?()
            }
            sourceSelector
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                audioToggle(symbol: "mic", label: "麦克风", on: model.mic, level: model.micLevel) { model.mic.toggle() }
                audioToggle(symbol: "speaker.wave.2", label: "系统声音", on: model.systemAudio, level: nil,
                            bars: false, enabled: model.source != .cameraOnly) { model.systemAudio.toggle() }
                cameraToggle
            }
            Button { model.record() } label: {
                HStack(spacing: 8) {
                    Circle().fill(.white).frame(width: 10, height: 10)
                    Text("录制").font(.system(size: 13, weight: .semibold)).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(.white).padding(.leading, 14).padding(.trailing, 16).frame(height: 36)
                .background(RoundedRectangle(cornerRadius: Radius.control + 1, style: .continuous).fill(Palette.record))
            }
            .buttonStyle(PressScale(scale: 0.97))
            .opacity(model.canRecord ? 1 : 0.45)
            .disabled(!model.canRecord)
            .accessibilityLabel("录制")
            .help("开始录制")
        }
        .padding(.leading, 10).padding(.trailing, 12)
    }

    @Namespace private var sourceThumb

    private var sourceSelector: some View {
        let items: [(RecordModel.Source, String, String, String)] = [
            (.display, "屏幕", "display", "录制整个屏幕"),
            (.window, "窗口", "macwindow", "录制指定窗口"),
            (.area, "区域", "rectangle.dashed", "框选录制区域"),
            (.cameraOnly, "仅镜头", "camera.fill", "仅录制摄像头（不录屏）"),
        ]
        return HStack(spacing: 0) {
            ForEach(items, id: \.0) { item in
                let on = model.source == item.0
                Button { withAnimation(Motion.spring) { model.source = item.0 } } label: {
                    HStack(spacing: 5) {
                        Image(systemName: item.2).font(.system(size: 12))
                        if on {
                            Text(item.1).font(.system(size: 12, weight: .semibold))
                                .lineLimit(1).fixedSize()
                        }
                    }
                    .foregroundStyle(on ? Palette.ink : Palette.muted)
                    .frame(width: on ? 88 : 36, height: 34)
                    .background {
                        if on {
                            Capsule().fill(.white)
                                .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
                                .matchedGeometryEffect(id: "source", in: sourceThumb)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScale(scale: 0.97))
                .accessibilityLabel(item.3)
                .accessibilityAddTraits(on ? .isSelected : [])
                .help(item.3)
            }
        }
        .padding(2)
        .background(Capsule().fill(Palette.track))
        .animation(Motion.spring, value: model.source)
    }

    private func audioToggle(symbol: String, label: String, on: Bool, level: Double?, bars: Bool = true, enabled: Bool = true,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: on ? symbol + ".fill" : symbol).font(.system(size: 14))
                // The level bars belong to audio; a camera has nothing to meter, so it shows the icon alone.
                if bars {
                    HStack(spacing: 2) {
                        ForEach(0..<3) { i in
                            Capsule().fill(on ? Palette.ink : Palette.muted).frame(width: 3, height: meterHeight(i, on, level)).opacity(on ? 0.8 : 0.35)
                        }
                    }
                    .frame(height: 16)
                    .animation(Motion.snap, value: level)
                }
            }
            .padding(.horizontal, 9)
            .foregroundStyle(on ? Palette.ink : Palette.muted)
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: Radius.control + 1, style: .continuous).fill(on ? Palette.ink.opacity(0.1) : Palette.ink.opacity(0.04)))
        }
        .buttonStyle(PressScale(scale: 0.97))
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(label)
        .accessibilityValue(on ? "开启" : "关闭")
        .accessibilityAddTraits(.isButton)
        .help(!enabled ? "仅摄像头模式下不可录系统声音" : label + (on ? "：已开启" : "：已关闭"))
    }

    private var activeCameraID: String? {
        model.cameraID ?? model.cameras.first(where: \.isDefault)?.id
    }

    /// Split camera pill: left toggles the camera on/off; right chevron always opens/closes the full-frame preview drawer.
    private var cameraToggle: some View {
        let filled = model.camera || model.cameraDrawerOpen
        return HStack(spacing: 0) {
            Button { model.camera.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: model.camera ? "video.fill" : "video").font(.system(size: 14))
                }
                    .foregroundStyle(model.camera ? Palette.ink : Palette.muted)
                    .frame(width: 32, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScale(scale: 0.96))
            .disabled(model.source == .cameraOnly)
            .accessibilityLabel("摄像头")
            .accessibilityValue(model.camera ? "开启" : "关闭")
            .accessibilityAddTraits(.isButton)
            .help(model.source == .cameraOnly ? "仅摄像头模式已启用" : (model.camera ? "关闭摄像头画中画" : "开启摄像头画中画"))

            Rectangle()
                .fill(Palette.ink.opacity(filled ? 0.14 : 0.08))
                .frame(width: 1, height: 18)

            Button {
                withAnimation(Motion.spring) {
                    model.toggleCameraDrawer()
                }
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(model.cameraDrawerOpen ? Palette.accent : (model.camera ? Palette.ink : Palette.muted))
                    .rotationEffect(.degrees(model.cameraDrawerOpen ? 180 : 0))
                    .frame(width: 20, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScale(scale: 0.94))
            .accessibilityLabel(model.cameraDrawerOpen ? "收起摄像头预览" : "展开摄像头预览")
            .help(model.cameraDrawerOpen ? "收起摄像头预览" : "展开摄像头预览")
        }
        .frame(width: 53, height: 36)
        .background(RoundedRectangle(cornerRadius: Radius.control + 1, style: .continuous).fill(filled ? Palette.ink.opacity(0.1) : Palette.ink.opacity(0.04)))
        .clipShape(RoundedRectangle(cornerRadius: Radius.control + 1, style: .continuous))
    }

    // MARK: Full-frame camera preview drawer

    private var cameraDrawer: some View {
        let showLiveBadge = model.cameraLive || (model.isCameraSnapshot && model.camera)
        let activeCamera = model.cameras.first(where: { $0.id == activeCameraID })
        let listRows = min(max(model.cameras.count, 0), 3)
        let listHeight = CGFloat(listRows) * 30 + CGFloat(max(0, listRows - 1)) * 2

        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                if showLiveBadge {
                    Circle()
                        .fill(Palette.ok)
                        .frame(width: 7, height: 7)
                }
                Text("摄像头预览")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Spacer()
                if model.camera, let fmt = activeCamera?.format, !fmt.isEmpty {
                    Text(verbatim: fmt)
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Palette.muted)
                }
                IconButton(symbol: "xmark", label: "收起摄像头预览", size: 24, tint: Palette.muted) {
                    withAnimation(Motion.spring) {
                        model.cameraDrawerOpen = false
                    }
                }
            }
            .frame(height: 24)

            Spacer().frame(height: 10)

            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(hex: 0x141416))

                if model.isCameraSnapshot && model.camera {
                    CameraPreviewBubble.placeholderView
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                } else if model.camera && model.cameraLive {
                    LiveCameraView(
                        isLive: model.cameraLive,
                        deviceID: activeCameraID,
                        videoGravity: .resizeAspect,
                        backgroundColor: NSColor(white: 0.08, alpha: 1)
                    )
                } else if model.camera {
                    VStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                            .colorScheme(.dark)
                        Text("正在开启摄像头…")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "video.slash")
                            .font(.system(size: 20, weight: .regular))
                            .foregroundStyle(.white.opacity(0.55))
                        Text(model.cameras.isEmpty ? "未检测到摄像头" : "摄像头已关闭")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.75))
                        if !model.cameras.isEmpty {
                            PillButton(title: "开启摄像头", symbol: "video.fill", prominent: true) {
                                model.camera = true
                            }
                        }
                    }
                }

                if showLiveBadge {
                    VStack {
                        Spacer()
                        HStack {
                            Text("完整画面")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .frame(height: 20)
                                .background(Capsule().fill(.black.opacity(0.5)))
                            Spacer()
                        }
                        .padding(8)
                    }
                    .allowsHitTesting(false)
                }
            }
            .frame(width: 316, height: 178)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.ink.opacity(0.08), lineWidth: 1))

            if !model.cameras.isEmpty {
                Spacer().frame(height: 8)
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(model.cameras, id: \.id) { c in
                            let isActive = c.id == activeCameraID
                            Button {
                                model.cameraID = c.id
                                if !model.camera { model.camera = true }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: isActive && model.camera ? "video.fill" : "video")
                                        .font(.system(size: 12))
                                        .foregroundStyle(isActive ? Palette.accent : Palette.muted)
                                        .frame(width: 16)
                                    Text(c.name)
                                        .font(.system(size: 12.5, weight: isActive ? .semibold : .medium))
                                        .foregroundStyle(isActive ? Palette.ink : Palette.muted)
                                        .lineLimit(1)
                                    Spacer(minLength: 6)
                                    if isActive {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(Palette.accent)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .frame(height: 30)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isActive ? Palette.accent.opacity(0.08) : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(c.name)
                            .accessibilityValue(isActive ? "已选择" : "")
                        }
                    }
                }
                .frame(height: listHeight)
                .scrollIndicators(.automatic)
            }
        }
        .padding(12)
        .frame(width: 340)
        .glass(radius: Radius.card)
    }

    private func meterHeight(_ i: Int, _ on: Bool, _ level: Double?) -> CGFloat {
        guard on else { return 5 }
        let l: Double = level ?? (i == 1 ? 0.6 : 0.3)
        let gain: Double = i == 1 ? 10 : 6
        return CGFloat(5 + l * gain)
    }

    // MARK: Countdown and recording

    private var countLayer: some View {
        Button { model.cancelCountdown() } label: {
            Text(countText).font(.system(size: 28, weight: .semibold)).monospacedDigit().id(countText)
                .transition(.scale(scale: 0.2).combined(with: .opacity))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("倒计时 \(countText)")
    }

    private var countText: String { if case .countdown(let n) = model.phase { "\(n)" } else { "" } }

    private var recLayer: some View {
        HStack {
            HStack(spacing: 12) {
                Circle().fill(Palette.record).frame(width: 10, height: 10).opacity(model.phase == .paused ? 0.35 : 1)
                Text(Self.elapsedText(model.elapsed)).font(.system(size: 14, weight: .medium)).monospacedDigit()
            }
            Spacer()
            HStack(spacing: 6) {
                Button { model.togglePause() } label: {
                    Image(systemName: model.phase == .paused ? "play.fill" : "pause.fill")
                        .font(.system(size: 12, weight: .medium)).frame(width: 34, height: 32)
                        .background(Palette.ink.opacity(0.06), in: Capsule())
                }.buttonStyle(.plain).accessibilityLabel(model.phase == .paused ? "继续录制" : "暂停录制").help(model.phase == .paused ? "继续录制" : "暂停录制")
                Button { model.stop() } label: {
                    Image(systemName: "stop.fill").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white).frame(width: 34, height: 32)
                        .background(Palette.record, in: Capsule())
                }.buttonStyle(.plain).accessibilityLabel("停止并保存录制").help("停止并保存录制")
            }
        }
        .padding(.leading, 22).padding(.trailing, 10)
    }

    static func elapsedText(_ t: Double) -> String {
        let s = Int(max(0, t))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    // MARK: Window picker and problems

    private var selectedWindowPill: some View {
        Menu {
            ForEach(model.windows, id: \.id) { target in
                Button {
                    model.selectedWindow = target.id
                } label: {
                    let title = target.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let name = target.app ?? "窗口"
                    Label(title.isEmpty ? name : "\(name) — \(title)",
                          systemImage: target.id == model.selectedWindow ? "checkmark.circle.fill" : "macwindow")
                }
            }
        } label: {
            selectedWindowPillContent
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("选择窗口")
    }

    private var selectedWindowPillContent: some View {
        HStack(spacing: 8) {
            if let w = model.windows.first(where: { $0.id == model.selectedWindow }) {
                if let icon = WindowIconCache.icon(for: w.pid) {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 20, height: 20)
                } else {
                    Image(systemName: "macwindow")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Palette.accent)
                        .frame(width: 20, height: 20)
                }
                Text(w.app ?? "窗口")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                if let title = w.title, !title.isEmpty {
                    Text(title)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                if let r = WindowPickerGeometry.windowRect(w) {
                    Text(verbatim: "\(Int(r.width.rounded())) × \(Int(r.height.rounded()))")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Palette.muted)
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(Capsule().fill(Palette.ink.opacity(0.06)))
                }
            } else {
                Image(systemName: "cursorarrow.click.2")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.accent)
                Text("请将鼠标移到目标窗口并点击选择")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
            }
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Palette.muted)
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .frame(maxWidth: 480)
        .glass(radius: Radius.card)
    }

    private func icon(_ k: RecordModel.Problem.Kind) -> String {
        switch k { case .microphone: "mic.slash"; case .camera: "video.slash"; case .screen: "lock"; case .input: "keyboard"; case .accessibility: "accessibility"; case .other: "exclamationmark.triangle" }
    }

    private func title(_ k: RecordModel.Problem.Kind) -> String {
        switch k { case .microphone: "麦克风"; case .camera: "摄像头"; case .screen: "屏幕录制"; case .input: "输入监控"; case .accessibility: "辅助功能"; case .other: "错误" }
    }

    @ViewBuilder
    private func problemCapsule(_ p: RecordModel.Problem) -> some View {
        if p.supportsAppDrop {
            appDropProblemCard(p)
        } else {
            HStack(spacing: 10) {
                Image(systemName: icon(p.kind)).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(p.kind == .input ? Palette.muted : Palette.record)
                    .padding(.leading, 8)
                Text(title(p.kind)).font(.system(size: 12.5, weight: .medium))
                if p.settingsURL != nil {
                    PillButton(title: "打开", symbol: nil, label: "打开系统设置", prominent: true) { model.fixProblem() }
                }
                IconButton(symbol: "xmark", label: "忽略", size: 26) { model.dismissProblem() }
            }
            .padding(4).frame(height: 38).glass(radius: Radius.card)
            .help(p.message)
        }
    }

    private func appDropProblemCard(_ p: RecordModel.Problem) -> some View {
        let appURL = RecordModel.appBundleURL()
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: icon(p.kind))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(p.kind == .input ? Palette.muted : Palette.record)
                Text(title(p.kind))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Palette.ink)
                Spacer(minLength: 8)
                if p.settingsURL != nil {
                    PillButton(title: "打开系统设置", symbol: nil, label: "打开系统设置", prominent: true) {
                        model.fixProblem()
                    }
                }
                IconButton(symbol: "xmark", label: "忽略", size: 26) { model.dismissProblem() }
            }
            .padding(.horizontal, 10)
            .frame(height: 40)

            Palette.hairline.frame(height: 1)

            HStack(spacing: 6) {
                DraggableAppLogoPill(appURL: appURL)
                IconButton(symbol: "folder", label: "在访达中显示", size: 28, tint: Palette.muted, enabled: appURL != nil) {
                    model.revealAppInFinder()
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .frame(width: 364)
        .glass(radius: Radius.card)
        .help(p.message)
    }
}

private struct DraggableAppLogoPill: View {
    let appURL: URL?
    @State private var isHovered = false

    var body: some View {
        let pill = HStack(spacing: 8) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 22, height: 22)
                .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
            Text(appURL?.lastPathComponent ?? "LaochenStudio.app")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
            Text("拖进系统设置列表")
                .font(.system(size: 11))
                .foregroundStyle(Palette.muted)
                .lineLimit(1)
            Spacer(minLength: 4)
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.faint)
        }
        .padding(.horizontal, 8)
        .frame(height: 32)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isHovered && appURL != nil ? Palette.ink.opacity(0.07) : Palette.control)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Palette.hairline, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("拖动应用图标到系统设置")
        .onHover { inside in
            guard appURL != nil, inside != isHovered else { return }
            isHovered = inside
            if inside { NSCursor.openHand.push() } else { NSCursor.pop() }
        }
        .onDisappear {
            if isHovered {
                isHovered = false
                NSCursor.pop()
            }
        }

        if let appURL {
            pill.onDrag { NSItemProvider(object: appURL as NSURL) }
        } else {
            pill
        }
    }
}

/// Caches real running-app icons on the main actor so hover redraws stay instantaneous.
@MainActor
enum WindowIconCache {
    private static var cache: [Int32: NSImage] = [:]

    static func icon(for pid: Int32?) -> NSImage? {
        guard let pid else { return nil }
        if let hit = cache[pid] { return hit }
        guard let img = NSRunningApplication(processIdentifier: pid)?.icon else { return nil }
        cache[pid] = img
        return img
    }

    static func clear() { cache.removeAll() }
}

/// Shared overlay drawing helpers (glass pills, accent colors) matching `Design.swift`.
private enum OverlayStyle {
    static let accent = NSColor(srgbRed: 0, green: 122.0 / 255.0, blue: 1, alpha: 1)
    static let ink = NSColor(srgbRed: 29.0 / 255.0, green: 29.0 / 255.0, blue: 31.0 / 255.0, alpha: 1)
    static let muted = NSColor(srgbRed: 94.0 / 255.0, green: 94.0 / 255.0, blue: 99.0 / 255.0, alpha: 1)
    static let hairline = NSColor(srgbRed: 225.0 / 255.0, green: 227.0 / 255.0, blue: 225.0 / 255.0, alpha: 1)
    static let dimVeil = NSColor(srgbRed: 20.0 / 255.0, green: 24.0 / 255.0, blue: 34.0 / 255.0, alpha: 0.28)

    static func drawGlassCard(in rect: CGRect, radius: CGFloat) {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.14)
        shadow.shadowBlurRadius = 18
        shadow.shadowOffset = NSSize(width: 0, height: -6)
        shadow.set()
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        NSColor.white.withAlphaComponent(0.96).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()

        let strokePath = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: max(0, radius - 0.5), yRadius: max(0, radius - 0.5))
        hairline.setStroke()
        strokePath.lineWidth = 1
        strokePath.stroke()
    }
}

/// Interactive AppKit view for selecting/moving/resizing a capture region.
/// Uses flipped (top-left origin) display-local coordinates and `acceptsFirstMouse` so the very first drag always works.
@MainActor
final class AreaOverlayNSView: NSView {
    private let model: RecordModel
    private let onCancel: () -> Void

    private enum DragMode {
        case create(start: CGPoint, previousRect: CGRect?)
        case move(start: CGPoint, initialRect: CGRect)
        case resize(handle: AreaGeometry.Handle, initialRect: CGRect)
    }

    private var dragMode: DragMode?
    private var trackingArea: NSTrackingArea?
    private var hoveredCursor: NSCursor = .crosshair

    init(frame: NSRect, model: RecordModel, onCancel: @escaping () -> Void) {
        self.model = model
        self.onCancel = onCancel
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ta = trackingArea { removeTrackingArea(ta) }
        let ta = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(ta)
        trackingArea = ta
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: hoveredCursor)
    }

    override func cursorUpdate(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        hoveredCursor = cursor(at: p)
        hoveredCursor.set()
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let c = cursor(at: p)
        if c !== hoveredCursor {
            hoveredCursor = c
            c.set()
        }
    }

    private func cursor(at p: CGPoint) -> NSCursor {
        guard let r = model.areaRect else { return .crosshair }
        if AreaGeometry.handle(at: p, in: r, radius: 16) != nil { return .crosshair }
        if r.contains(p) { return dragMode == nil ? .openHand : .closedHand }
        return .crosshair
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        if let r = model.areaRect, let h = AreaGeometry.handle(at: p, in: r, radius: 16) {
            dragMode = .resize(handle: h, initialRect: r)
            NSCursor.crosshair.set()
        } else if let r = model.areaRect, r.contains(p) {
            dragMode = .move(start: p, initialRect: r)
            NSCursor.closedHand.set()
        } else {
            dragMode = .create(start: p, previousRect: model.areaRect)
            NSCursor.crosshair.set()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let mode = dragMode else { return }
        let p = convert(event.locationInWindow, from: nil)
        switch mode {
        case .create(let start, _):
            guard hypot(p.x - start.x, p.y - start.y) >= 4 else { return }
            model.areaRect = AreaGeometry.clamp(AreaGeometry.rect(from: start, to: p), in: bounds)
        case .move(let start, let initial):
            let moved = initial.offsetBy(dx: p.x - start.x, dy: p.y - start.y)
            model.areaRect = AreaGeometry.clamp(moved, in: bounds)
        case .resize(let handle, _):
            if let r = model.areaRect {
                model.areaRect = AreaGeometry.resize(r, handle: handle, to: p, in: bounds)
            }
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        dragMode = nil
        let p = convert(event.locationInWindow, from: nil)
        hoveredCursor = cursor(at: p)
        hoveredCursor.set()
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            cancelDragOrDismiss()
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        cancelDragOrDismiss()
    }

    func cancelDragOrDismiss() {
        if let mode = dragMode {
            switch mode {
            case .create(_, let previous): model.areaRect = previous
            case .move(_, let initial): model.areaRect = initial
            case .resize(_, let initial): model.areaRect = initial
            }
            dragMode = nil
            needsDisplay = true
            return
        }
        onCancel()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let r = model.areaRect else {
            OverlayStyle.dimVeil.setFill()
            bounds.fill()
            drawHintPill()
            return
        }

        let cornerRadius: CGFloat = 16
        let veil = NSBezierPath(rect: bounds)
        veil.append(NSBezierPath(roundedRect: r, xRadius: cornerRadius, yRadius: cornerRadius))
        veil.windingRule = .evenOdd
        OverlayStyle.dimVeil.setFill()
        veil.fill()

        // Dashed #007AFF border
        let border = NSBezierPath(roundedRect: r, xRadius: cornerRadius, yRadius: cornerRadius)
        border.lineWidth = 2.5
        border.setLineDash([8, 6], count: 2, phase: 0)
        OverlayStyle.accent.setStroke()
        border.stroke()

        // Four corner resize handles
        for handle in AreaGeometry.Handle.allCases {
            let center = AreaGeometry.point(of: handle, in: r)
            let hr = CGRect(x: center.x - 8, y: center.y - 8, width: 16, height: 16)
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
            shadow.shadowBlurRadius = 4
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            shadow.set()
            let circle = NSBezierPath(ovalIn: hr)
            NSColor.white.setFill()
            circle.fill()
            NSGraphicsContext.restoreGraphicsState()

            let ring = NSBezierPath(ovalIn: hr)
            ring.lineWidth = 2.5
            OverlayStyle.accent.setStroke()
            ring.stroke()
        }

        // Live W × H size pill
        let text = "\(Int(r.width.rounded())) × \(Int(r.height.rounded()))"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: OverlayStyle.ink,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let pillSize = CGSize(width: size.width + 26, height: 30)
        let pillRect = AreaGeometry.sizePillFrame(for: r, in: bounds, pillSize: pillSize)
        OverlayStyle.drawGlassCard(in: pillRect, radius: 15)
        (text as NSString).draw(at: CGPoint(x: pillRect.minX + 13, y: pillRect.midY - size.height / 2), withAttributes: attrs)
    }

    private func drawHintPill() {
        let text = "拖动框选录制区域 · 按 Esc 取消"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium),
            .foregroundColor: OverlayStyle.ink,
        ]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let pillW = textSize.width + 52
        let pillH: CGFloat = 44
        let pillRect = CGRect(x: bounds.midX - pillW / 2, y: bounds.midY - pillH / 2, width: pillW, height: pillH)
        OverlayStyle.drawGlassCard(in: pillRect, radius: 22)

        if let sym = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium)) {
            sym.isTemplate = true
            let iconRect = CGRect(x: pillRect.minX + 16, y: pillRect.midY - 8, width: 16, height: 16)
            OverlayStyle.accent.set()
            sym.draw(in: iconRect)
        }
        (text as NSString).draw(at: CGPoint(x: pillRect.minX + 38, y: pillRect.midY - textSize.height / 2), withAttributes: attrs)
    }
}

/// Interactive AppKit overlay for visually hovering and picking any on-screen window.
/// Converts macOS global top-left window frames into flipped display-local coordinates accurately.
@MainActor
final class WindowPickerNSView: NSView {
    private let model: RecordModel
    let screenCGFrame: CGRect
    private let onHover: (UInt32?) -> Void
    private let onSelect: (UInt32) -> Void
    private let onCancel: () -> Void

    private var trackingArea: NSTrackingArea?

    init(frame: NSRect, screenCGFrame: CGRect, model: RecordModel,
         onHover: @escaping (UInt32?) -> Void,
         onSelect: @escaping (UInt32) -> Void,
         onCancel: @escaping () -> Void) {
        self.screenCGFrame = screenCGFrame
        self.model = model
        self.onHover = onHover
        self.onSelect = onSelect
        self.onCancel = onCancel
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ta = trackingArea { removeTrackingArea(ta) }
        let ta = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(ta)
        trackingArea = ta
    }

    private func window(at event: NSEvent) -> WindowTarget? {
        let local = convert(event.locationInWindow, from: nil)
        let global = WindowPickerGeometry.globalCGPoint(fromLocalFlippedPoint: local, onScreenCGFrame: screenCGFrame)
        return WindowPickerGeometry.hitTest(globalPoint: global, windows: model.windows)
    }

    override func mouseMoved(with event: NSEvent) {
        let hit = window(at: event)
        if hit != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        if model.hoveredWindow != hit?.id {
            onHover(hit?.id)
        }
    }

    override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
        // Only clear hover if the hovered window belongs to this screen, so leaving screen 1 never clears screen 2's hover.
        if let hid = model.hoveredWindow,
           let w = model.windows.first(where: { $0.id == hid }),
           let rect = WindowPickerGeometry.windowRect(w),
           screenCGFrame.contains(CGPoint(x: rect.midX, y: rect.midY)) {
            onHover(nil)
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if let hit = window(at: event) {
            onSelect(hit.id)
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            onCancel()
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel()
    }

    override func draw(_ dirtyRect: NSRect) {
        let hoveredTarget = model.hoveredWindow.flatMap { id in model.windows.first(where: { $0.id == id }) }
        let selectedTarget = model.selectedWindow.flatMap { id in model.windows.first(where: { $0.id == id }) }

        let hoveredLocal = hoveredTarget.flatMap { WindowPickerGeometry.windowRect($0) }
            .map { WindowPickerGeometry.localRect(forGlobalCGRect: $0, onScreenCGFrame: screenCGFrame).intersection(bounds) }
            .flatMap { $0.isNull || $0.isEmpty ? nil : $0 }

        // Subtle veil across the screen; cut out the hovered window so it stays crisp and unmistakable.
        let veil = NSBezierPath(rect: bounds)
        if let hr = hoveredLocal {
            veil.append(NSBezierPath(roundedRect: hr, xRadius: 12, yRadius: 12))
            veil.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(hoveredLocal != nil ? 0.14 : 0.10).setFill()
        veil.fill()

        // Persistent subtle outline on the currently selected window (when not the hovered one).
        if let st = selectedTarget, st.id != hoveredTarget?.id, let sRect = WindowPickerGeometry.windowRect(st) {
            let local = WindowPickerGeometry.localRect(forGlobalCGRect: sRect, onScreenCGFrame: screenCGFrame).intersection(bounds)
            if !local.isNull && !local.isEmpty {
                let path = NSBezierPath(roundedRect: local.insetBy(dx: 1, dy: 1), xRadius: 12, yRadius: 12)
                OverlayStyle.accent.withAlphaComponent(0.05).setFill()
                path.fill()
                OverlayStyle.accent.withAlphaComponent(0.65).setStroke()
                path.lineWidth = 2.0
                path.stroke()
            }
        }

        // Crisp highlight + centered floating glass badge on the hovered window.
        if let ht = hoveredTarget, let hr = hoveredLocal, let fullRect = WindowPickerGeometry.windowRect(ht) {
            let path = NSBezierPath(roundedRect: hr.insetBy(dx: 1.25, dy: 1.25), xRadius: 12, yRadius: 12)
            OverlayStyle.accent.withAlphaComponent(0.14).setFill()
            path.fill()
            OverlayStyle.accent.setStroke()
            path.lineWidth = 2.5
            path.stroke()

            drawWindowBadge(for: ht, windowSize: fullRect.size, isSelected: ht.id == model.selectedWindow, in: hr)
        }
    }

    private func drawWindowBadge(for target: WindowTarget, windowSize: CGSize, isSelected: Bool, in visibleRect: CGRect) {
        let appName = target.app ?? "窗口"
        let winTitle = target.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let dimText = "\(Int(windowSize.width.rounded())) × \(Int(windowSize.height.rounded()))"
        let promptText = isSelected ? "已选择 · 点击录制" : "点击选择此窗口"

        let appAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .semibold),
            .foregroundColor: OverlayStyle.ink,
        ]
        let titleStyle = NSMutableParagraphStyle()
        titleStyle.lineBreakMode = .byTruncatingTail
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .regular),
            .foregroundColor: OverlayStyle.muted,
            .paragraphStyle: titleStyle,
        ]
        let metaAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium),
            .foregroundColor: OverlayStyle.muted,
        ]
        let promptAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
            .foregroundColor: isSelected ? OverlayStyle.accent : OverlayStyle.muted,
        ]

        let maxTextW: CGFloat = 240
        let appSize = (appName as NSString).size(withAttributes: appAttrs)
        let titleSize = winTitle.isEmpty ? .zero : (winTitle as NSString).size(withAttributes: titleAttrs)
        let dimSize = (dimText as NSString).size(withAttributes: metaAttrs)
        let promptSize = (promptText as NSString).size(withAttributes: promptAttrs)
        let metaW = dimSize.width + 12 + promptSize.width
        let contentTextW = min(maxTextW, max(appSize.width, max(titleSize.width, metaW)))

        let hasTitle = !winTitle.isEmpty
        let badgeW = max(210, 16 + 42 + 12 + contentTextW + 18)
        let badgeH: CGFloat = hasTitle ? 78 : 62
        let badgeRect = WindowPickerGeometry.badgeFrame(in: visibleRect, bounds: bounds, preferredSize: CGSize(width: badgeW, height: badgeH))

        OverlayStyle.drawGlassCard(in: badgeRect, radius: 16)

        // Real app icon (or fallback symbol).
        let iconSize: CGFloat = 40
        let iconRect = CGRect(x: badgeRect.minX + 16, y: badgeRect.midY - iconSize / 2, width: iconSize, height: iconSize)
        if let icon = WindowIconCache.icon(for: target.pid) {
            icon.draw(in: iconRect)
        } else {
            let bg = NSBezierPath(roundedRect: iconRect, xRadius: 10, yRadius: 10)
            OverlayStyle.accent.withAlphaComponent(0.12).setFill()
            bg.fill()
            if let sym = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 18, weight: .medium)) {
                sym.isTemplate = true
                OverlayStyle.accent.set()
                sym.draw(in: iconRect.insetBy(dx: 10, dy: 10))
            }
        }

        let textX = iconRect.maxX + 12
        let textW = max(40, badgeRect.maxX - textX - 16)
        let totalTextH: CGFloat = hasTitle ? (18 + 2 + 16 + 4 + 15) : (18 + 4 + 15)
        var y = badgeRect.midY - totalTextH / 2

        (appName as NSString).draw(in: CGRect(x: textX, y: y, width: textW, height: 18), withAttributes: appAttrs)
        y += 20
        if hasTitle {
            (winTitle as NSString).draw(in: CGRect(x: textX, y: y, width: textW, height: 16), withAttributes: titleAttrs)
            y += 20
        } else {
            y += 2
        }
        (dimText as NSString).draw(at: CGPoint(x: textX, y: y), withAttributes: metaAttrs)
        let dotX = textX + dimSize.width + 6
        let dotText = "·"
        (dotText as NSString).draw(at: CGPoint(x: dotX - 2, y: y), withAttributes: metaAttrs)
        (promptText as NSString).draw(at: CGPoint(x: textX + dimSize.width + 12, y: y), withAttributes: promptAttrs)
    }
}

/// Interactive AppKit overlay for visually picking which display to record on multi-display Macs.
/// Selected display stays completely clear with a crisp `#007AFF` border; others are gently dimmed until clicked.
@MainActor
final class DisplayPickerNSView: NSView {
    let displayID: UInt32
    var displayTarget: DisplayTarget?
    private let fallbackName: String
    private let fallbackPixelSize: [Int]
    private let isMainScreen: Bool
    private let model: RecordModel
    private let onSelect: (UInt32) -> Void
    private let onCancel: () -> Void

    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(frame: NSRect,
         displayID: UInt32,
         displayTarget: DisplayTarget?,
         fallbackName: String,
         fallbackPixelSize: [Int],
         isMainScreen: Bool,
         initialHover: Bool = false,
         model: RecordModel,
         onSelect: @escaping (UInt32) -> Void,
         onCancel: @escaping () -> Void) {
        self.displayID = displayID
        self.displayTarget = displayTarget
        self.fallbackName = fallbackName
        self.fallbackPixelSize = fallbackPixelSize
        self.isMainScreen = isMainScreen
        self.isHovered = initialHover
        self.model = model
        self.onSelect = onSelect
        self.onCancel = onCancel
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var isSelected: Bool { model.selectedDisplay == displayID }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ta = trackingArea { removeTrackingArea(ta) }
        let ta = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(ta)
        trackingArea = ta
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        (isSelected ? NSCursor.arrow : NSCursor.pointingHand).set()
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        if !isHovered {
            isHovered = true
            needsDisplay = true
        }
        (isSelected ? NSCursor.arrow : NSCursor.pointingHand).set()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        NSCursor.arrow.set()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onSelect(displayID)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            onCancel()
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel()
    }

    override func draw(_ dirtyRect: NSRect) {
        let selected = isSelected

        // Selected display stays clear; unselected displays are gently dimmed and lighten on hover.
        if !selected {
            let dimAlpha: CGFloat = isHovered ? 0.10 : 0.22
            NSColor.black.withAlphaComponent(dimAlpha).setFill()
            bounds.fill()
        }

        // Crisp 3 pt #007AFF border inset by 3 pt on the active display (and previewed on hover).
        if selected || isHovered {
            let borderRect = bounds.insetBy(dx: 3, dy: 3)
            let border = NSBezierPath(roundedRect: borderRect, xRadius: 10, yRadius: 10)
            border.lineWidth = 3
            OverlayStyle.accent.withAlphaComponent(selected ? 1.0 : 0.85).setStroke()
            border.stroke()
        }

        drawDisplayBadge(selected: selected)
    }

    private func drawDisplayBadge(selected: Bool) {
        let name = displayTarget?.name ?? fallbackName
        let px = displayTarget?.pixelSize ?? fallbackPixelSize
        let w = px.first ?? 0
        let h = px.last ?? 0
        let resText = "\(w) × \(h)"
        let statusText = selected ? "当前录制屏幕" : "点击切换到此屏幕"
        let main = displayTarget?.isMain ?? isMainScreen

        let nameAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: OverlayStyle.ink,
        ]
        let metaAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: OverlayStyle.muted,
        ]
        let statusAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: (selected || isHovered) ? OverlayStyle.accent : OverlayStyle.muted,
        ]

        let nameSize = (name as NSString).size(withAttributes: nameAttrs)
        let resSize = (resText as NSString).size(withAttributes: metaAttrs)
        let statusSize = (statusText as NSString).size(withAttributes: statusAttrs)
        let metaW = resSize.width + 14 + statusSize.width
        let textW = min(320, max(nameSize.width, metaW))

        let badgeW = max(240, 18 + 42 + 14 + textW + 20)
        let badgeH: CGFloat = 76
        let badgeRect = CGRect(
            x: bounds.midX - badgeW / 2,
            y: bounds.midY - badgeH / 2,
            width: badgeW,
            height: badgeH
        )
        OverlayStyle.drawGlassCard(in: badgeRect, radius: 18)

        let iconSize: CGFloat = 42
        let iconRect = CGRect(x: badgeRect.minX + 18, y: badgeRect.midY - iconSize / 2, width: iconSize, height: iconSize)
        let iconBg = NSBezierPath(roundedRect: iconRect, xRadius: 11, yRadius: 11)
        let highlighted = selected || isHovered
        (highlighted ? OverlayStyle.accent : OverlayStyle.ink).withAlphaComponent(highlighted ? 0.12 : 0.06).setFill()
        iconBg.fill()

        let symbolName = main ? "laptopcomputer" : "display"
        if let sym = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 19, weight: .medium)) {
            sym.isTemplate = true
            (highlighted ? OverlayStyle.accent : OverlayStyle.muted).set()
            let symSize = sym.size
            let drawRect = CGRect(
                x: iconRect.midX - symSize.width / 2,
                y: iconRect.midY - symSize.height / 2,
                width: symSize.width,
                height: symSize.height
            )
            sym.draw(in: drawRect)
        }

        let textX = iconRect.maxX + 14
        let availW = max(80, badgeRect.maxX - textX - 20)
        let totalTextH: CGFloat = 20 + 5 + 16
        let topY = badgeRect.midY - totalTextH / 2

        let nameStyle = NSMutableParagraphStyle()
        nameStyle.lineBreakMode = .byTruncatingTail
        var drawNameAttrs = nameAttrs
        drawNameAttrs[.paragraphStyle] = nameStyle
        (name as NSString).draw(in: CGRect(x: textX, y: topY, width: availW, height: 20), withAttributes: drawNameAttrs)

        let metaY = topY + 25
        (resText as NSString).draw(at: CGPoint(x: textX, y: metaY), withAttributes: metaAttrs)
        ("·" as NSString).draw(at: CGPoint(x: textX + resSize.width + 5, y: metaY), withAttributes: metaAttrs)
        (statusText as NSString).draw(at: CGPoint(x: textX + resSize.width + 14, y: metaY), withAttributes: statusAttrs)
    }
}
