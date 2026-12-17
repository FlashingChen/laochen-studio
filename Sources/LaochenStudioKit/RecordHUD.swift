import AppKit
import LaochenCapture
import SwiftUI

/// The floating record capsule: idle (source, audio, Record), countdown, and the compact recording pill.
struct RecordHUD: View {
    @Bindable var model: RecordModel

    static let idleWidth: CGFloat = 520

    private var size: CGSize {
        switch model.phase {
        case .idle: CGSize(width: Self.idleWidth, height: 56)
        case .countdown, .starting: CGSize(width: 64, height: 64)
        case .recording, .paused, .stopping: CGSize(width: 240, height: 48)
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            if let p = model.problem { problemCapsule(p).transition(.scale(scale: 0.7).combined(with: .opacity)) }
            if model.phase == .idle, model.source == .window { windowList.transition(.scale(scale: 0.85, anchor: .bottom).combined(with: .opacity)) }
            if model.phase == .idle, model.camera, model.cameras.count > 1 {
                cameraList.transition(.opacity.combined(with: .offset(y: 6)))
            }
            if model.phase == .idle, model.source == .display, model.displays.count > 1 {
                displayList.transition(.opacity.combined(with: .offset(y: 6)))
            }
            ZStack {
                idleLayer.frame(width: Self.idleWidth, height: 56).opacity(model.phase == .idle ? 1 : 0).scaleEffect(model.phase == .idle ? 1 : 0.85)
                    .allowsHitTesting(model.phase == .idle)
                countLayer.frame(width: 64, height: 64).opacity(isCount ? 1 : 0).scaleEffect(isCount ? 1 : 0.85).allowsHitTesting(isCount)
                recLayer.frame(width: 240, height: 48).opacity(isRec ? 1 : 0).scaleEffect(isRec ? 1 : 0.85).allowsHitTesting(isRec)
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous))
            .glass(radius: Radius.sheet)
        }
        .animation(Motion.spring, value: model.phase)
        .animation(Motion.spring, value: model.source)
        .animation(Motion.spring, value: model.problem)
        .animation(Motion.spring, value: model.camera)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 30)
    }

    private var isCount: Bool { if case .countdown = model.phase { true } else { model.phase == .starting } }
    private var isRec: Bool { model.phase == .recording || model.phase == .paused || model.phase == .stopping }

    // MARK: Idle

    private var idleLayer: some View {
        HStack(spacing: 12) {
            CapsuleSegmented(items: [
                SegItem(id: RecordModel.Source.display, title: nil, symbol: "display", accessibility: "Display"),
                SegItem(id: RecordModel.Source.window, title: nil, symbol: "macwindow", accessibility: "Window"),
                SegItem(id: RecordModel.Source.area, title: nil, symbol: "viewfinder", accessibility: "Area"),
            ], selection: model.source, height: 32) { model.source = $0 }
                .frame(width: 3 * 44 + 4)
            HStack(spacing: 8) {
                audioToggle(symbol: "mic", label: "Microphone", on: model.mic, level: model.micLevel) { model.mic.toggle() }
                audioToggle(symbol: "speaker.wave.2", label: "System audio", on: model.systemAudio, level: nil) { model.systemAudio.toggle() }
                audioToggle(symbol: model.camera ? "video.fill" : "video", label: "Camera", on: model.camera, level: nil, bars: false) { model.camera.toggle() }
            }
            Button { model.record() } label: {
                HStack(spacing: 8) {
                    Circle().fill(.white).frame(width: 10, height: 10)
                    Text("Record").font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(.white).padding(.leading, 14).padding(.trailing, 16).frame(height: 36)
                .background(RoundedRectangle(cornerRadius: Radius.control + 1, style: .continuous).fill(Palette.record))
            }
            .buttonStyle(PressScale(scale: 0.97))
            .opacity(model.canRecord ? 1 : 0.45)
            .disabled(!model.canRecord)
            .accessibilityLabel("Record")
        }
        .padding(.horizontal, 14)
    }

    private func audioToggle(symbol: String, label: String, on: Bool, level: Double?, bars: Bool = true,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 14))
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
            .foregroundStyle(on ? Palette.ink : Palette.muted)
            .frame(width: bars ? 64 : 44, height: 36)
            .background(RoundedRectangle(cornerRadius: Radius.control + 1, style: .continuous).fill(on ? Palette.ink.opacity(0.1) : Palette.ink.opacity(0.04)))
        }
        .buttonStyle(PressScale(scale: 0.97))
        .accessibilityLabel(label)
        .accessibilityValue(on ? "on" : "off")
        .accessibilityAddTraits(.isButton)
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
        .accessibilityLabel("Countdown \(countText)")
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
                IconButton(symbol: model.phase == .paused ? "play.fill" : "pause.fill", label: model.phase == .paused ? "Resume" : "Pause",
                           background: Palette.ink.opacity(0.06)) { model.togglePause() }
                IconButton(symbol: "stop.fill", label: "Stop", tint: .white, background: Palette.record) { model.stop() }
            }
        }
        .padding(.leading, 22).padding(.trailing, 10)
    }

    static func elapsedText(_ t: Double) -> String {
        let s = Int(max(0, t))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    // MARK: Display picker, window picker and problems

    /// One chip per display; the recorded one is filled. Choosing one moves the HUD there and outlines it.
    private var displayList: some View {
        HStack(spacing: 4) {
            ForEach(model.displays, id: \.id) { d in
                let on = d.id == model.selectedDisplay
                Button { model.selectedDisplay = d.id } label: {
                    HStack(spacing: 6) {
                        Image(systemName: d.isMain ? "laptopcomputer" : "display").font(.system(size: 12))
                        Text(d.name ?? "Display \(d.id)").font(.system(size: 12, weight: on ? .semibold : .medium)).lineLimit(1)
                        Text(verbatim: "\(d.pixelSize.first ?? 0)×\(d.pixelSize.last ?? 0)").font(.system(size: 11)).monospacedDigit()
                            .foregroundStyle(Palette.muted)
                    }
                    .foregroundStyle(on ? Palette.ink : Palette.muted)
                    .padding(.horizontal, 10).frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(on ? Palette.ink.opacity(0.08) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScale(scale: 0.97))
                .accessibilityLabel(d.name ?? "Display \(d.id)")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(5)
        .glass(radius: Radius.card)
    }

    /// One chip per camera; shown only when the Mac has more than one.
    private var cameraList: some View {
        HStack(spacing: 4) {
            ForEach(model.cameras, id: \.id) { c in
                let on = c.id == (model.cameraID ?? model.cameras.first(where: \.isDefault)?.id)
                Button { model.cameraID = c.id } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "video").font(.system(size: 12))
                        Text(c.name).font(.system(size: 12, weight: on ? .semibold : .medium)).lineLimit(1)
                    }
                    .foregroundStyle(on ? Palette.ink : Palette.muted)
                    .padding(.horizontal, 10).frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(on ? Palette.ink.opacity(0.08) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScale(scale: 0.97))
                .accessibilityLabel(c.name)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(5)
        .glass(radius: Radius.card)
    }

    private var windowList: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 4) {
                ForEach(model.windows, id: \.id) { w in
                    let on = w.id == model.selectedWindow
                    Button { model.selectedWindow = w.id } label: {
                        HStack(spacing: 8) {
                            Text(w.app ?? "").font(.system(size: 13, weight: .semibold))
                            Text(w.title ?? "").font(.system(size: 13)).foregroundStyle(Palette.muted).lineLimit(1)
                            Spacer()
                        }
                        .foregroundStyle(on ? Palette.accent : Palette.ink)
                        .padding(.horizontal, 16).frame(height: 36)
                        .background(Capsule().fill(on ? Palette.control : .clear))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(w.app ?? "") \(w.title ?? "")")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(8)
        }
        .frame(width: 420, height: min(280, CGFloat(max(model.windows.count, 1)) * 40 + 16))
        .glass(radius: 28)
    }

    private func icon(_ k: RecordModel.Problem.Kind) -> String {
        switch k { case .microphone: "mic.slash"; case .camera: "video.slash"; case .screen: "lock"; case .input: "keyboard"; case .other: "exclamationmark.triangle" }
    }

    private func title(_ k: RecordModel.Problem.Kind) -> String {
        switch k { case .microphone: "Microphone"; case .camera: "Camera"; case .screen: "Screen recording"; case .input: "Input Monitoring"; case .other: "Error" }
    }

    private func problemCapsule(_ p: RecordModel.Problem) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon(p.kind)).font(.system(size: 12, weight: .medium))
                .foregroundStyle(p.kind == .input ? Palette.muted : Palette.record)
                .padding(.leading, 8)
            Text(title(p.kind)).font(.system(size: 12.5, weight: .medium))
            if p.settingsURL != nil {
                PillButton(title: "Open", symbol: nil, label: "Open System Settings", prominent: true) { model.fixProblem() }
            }
            IconButton(symbol: "xmark", label: "Dismiss", size: 26) { model.dismissProblem() }
        }
        .padding(4).frame(height: 38).glass(radius: Radius.card)
        .help(p.message)
    }
}

/// The dim overlay with the dashed rounded capture rectangle, covering one screen.
struct AreaOverlayView: View {
    @Bindable var model: RecordModel
    var onDone: () -> Void

    @State private var dragStart: CGPoint?
    @State private var dragMode: DragMode?
    private enum DragMode { case create, move(CGPoint, CGRect), resize(AreaGeometry.Handle) }

    var body: some View {
        GeometryReader { g in
            let bounds = CGRect(origin: .zero, size: g.size)
            ZStack(alignment: .topLeading) {
                if let r = model.areaRect {
                    Path { p in p.addRect(bounds); p.addRoundedRect(in: r, cornerSize: CGSize(width: 24, height: 24)) }
                        .fill(Color(red: 235 / 255, green: 237 / 255, blue: 248 / 255, opacity: 0.55), style: FillStyle(eoFill: true))
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(Palette.accent, style: StrokeStyle(lineWidth: 2.5, dash: [10, 7]))
                        .frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
                    ForEach(AreaGeometry.Handle.allCases, id: \.self) { h in
                        Circle().fill(.white).overlay(Circle().stroke(Palette.accent, lineWidth: 3)).frame(width: 18, height: 18)
                            .position(point(of: h, in: r))
                    }
                    Text("\(Int(r.width)) × \(Int(r.height))").font(.system(size: 13, weight: .semibold)).monospacedDigit()
                        .padding(.horizontal, 14).frame(height: 32).glass(radius: 16)
                        .position(x: r.midX, y: max(24, r.minY - 18))
                } else {
                    Color(red: 235 / 255, green: 237 / 255, blue: 248 / 255, opacity: 0.4)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if dragMode == nil {
                        if let r = model.areaRect, let h = AreaGeometry.handle(at: v.startLocation, in: r) { dragMode = .resize(h) }
                        else if let r = model.areaRect, r.contains(v.startLocation) { dragMode = .move(v.startLocation, r) }
                        else { dragMode = .create; dragStart = v.startLocation }
                    }
                    switch dragMode {
                    case .create?:
                        model.areaRect = AreaGeometry.clamp(AreaGeometry.rect(from: dragStart ?? v.startLocation, to: v.location), in: bounds)
                    case .move(let origin, let rect)?:
                        let moved = rect.offsetBy(dx: v.location.x - origin.x, dy: v.location.y - origin.y)
                        model.areaRect = AreaGeometry.clamp(moved, in: bounds)
                    case .resize(let h)?:
                        if let r = model.areaRect { model.areaRect = AreaGeometry.resize(r, handle: h, to: v.location, in: bounds) }
                    case nil: break
                    }
                }
                .onEnded { _ in dragMode = nil; dragStart = nil })
            .animation(Motion.spring, value: model.areaRect == nil)
        }
        .ignoresSafeArea()
        .accessibilityLabel("Capture area")
    }

    private func point(of h: AreaGeometry.Handle, in r: CGRect) -> CGPoint {
        switch h {
        case .topLeft: CGPoint(x: r.minX, y: r.minY)
        case .topRight: CGPoint(x: r.maxX, y: r.minY)
        case .bottomLeft: CGPoint(x: r.minX, y: r.maxY)
        case .bottomRight: CGPoint(x: r.maxX, y: r.maxY)
        }
    }
}
