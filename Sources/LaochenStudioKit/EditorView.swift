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

    /// One docked window: toolbar on top (traffic lights live in it), the stage well with the inspector on its
    /// right, the timeline across the bottom. Flat panes split by hairlines; only popovers and sheets float.
    static let toolbarH: CGFloat = 52
    static let inspectorW: CGFloat = 300
    static let timelineH: CGFloat = 232
    static let transportH: CGFloat = 48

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
                    .hairline(.leading)
            }
            TimelineRepresentable(model: model)
                .frame(height: Self.timelineH + (model.hasCamera ? CGFloat(TimelineMetrics.cameraRowExtra) : 0))
                .frame(maxWidth: .infinity)
                .background(Palette.surface)
                .hairline(.top)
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
                let aspect = (try? AspectRatio.parse(model.project.export.aspect).ratio) ?? 16.0 / 9.0
                let w = min(region.width, region.height * aspect), h = w / aspect
                ZStack {
                    preview
                        .frame(width: w, height: h)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.black.opacity(0.08)))
                        .shadow(color: Color.black.opacity(0.10), radius: 10, y: 4)
                        .accessibilityLabel("Preview")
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

    private var transport: some View {
        let pb = model.playback
        return HStack(spacing: 12) {
            Text(PlayheadClock.timecode(pb.time)).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Palette.ink)
                .frame(width: 92, alignment: .trailing)
                .accessibilityLabel("Time")
            Button { pb.togglePlay() } label: {
                Image(systemName: pb.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.ink)
                    .frame(width: 32, height: 28)
                    .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.ink.opacity(0.07)))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(PressScale())
            .accessibilityLabel(pb.isPlaying ? "Pause" : "Play")
            HStack(spacing: 8) {
                Text(PlayheadClock.timecode(pb.duration)).font(.system(size: 12.5)).foregroundStyle(Palette.muted)
                Button { pb.cycleSpeed() } label: {
                    Text(pb.rate == 1 ? "1×" : (pb.rate == 0.5 ? "0.5×" : "2×")).font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(pb.rate == 1 ? Palette.muted : Palette.ink)
                        .padding(.horizontal, 6).frame(height: 20)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Palette.hairline))
                }
                .buttonStyle(PressScale())
                .accessibilityLabel("Playback speed")
            }
            .frame(width: 92, alignment: .leading)
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity)
        .frame(height: Self.transportH)
        .overlay(alignment: .trailing) { aspectSwitch.padding(.trailing, 14) }
    }

    /// The output aspect, where its effect shows: the stage reshapes, export uses it (one undo step).
    private var aspectSwitch: some View {
        let current = AspectRatio(rawValue: model.project.export.aspect) ?? .widescreen
        return CapsuleSegmented(items: AspectRatio.allCases.map { a in
            SegItem(id: a, title: a.rawValue, symbol: nil,
                    accessibility: "Aspect \(a.rawValue)")
        }, selection: current, height: 26) { a in
            withAnimation(Motion.spring) { model.commit("Aspect", [.outputSet(OutputSetOp(aspect: a.rawValue))]) }
        }
        .frame(width: 5 * 42 + 4)
        .help("Aspect")
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 6) {
            Color.clear.frame(width: 76)   // traffic lights
            Text(model.project.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(1)
                .padding(.trailing, 10)
            IconButton(symbol: "arrow.uturn.backward", label: "Undo", enabled: model.canUndo) { model.undo() }
            IconButton(symbol: "arrow.uturn.forward", label: "Redo", enabled: model.canRedo) { model.redo() }
            IconButton(symbol: "clock.arrow.circlepath", label: "History and checkpoints",
                       background: model.overlay == .history ? Palette.control : nil) {
                model.refreshCheckpoints(); model.overlay = model.overlay == .history ? .none : .history
            }
            Spacer(minLength: 12)
            agentButton
            Button { model.openExport() } label: {
                Text("Export").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 14).frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.ink))
            }
            .buttonStyle(PressScale(scale: 0.97))
            .keyboardShortcut("e", modifiers: .command)
            .accessibilityLabel("Export")
        }
        .padding(.leading, 8).padding(.trailing, 14)
        .frame(height: Self.toolbarH)
        .frame(maxWidth: .infinity)
        .background(Palette.chrome)
        .hairline(.bottom)
    }

    private var agentButton: some View {
        let on = model.tab == .agent
        // The Agent panel lives here only; pressing the button again goes back to the tab that was open.
        return Button { withAnimation(Motion.spring) { model.tab = on ? model.tabBeforeAgent : .agent } } label: {
            HStack(spacing: 7) {
                // A neutral mark: the agent's own logo at toolbar size read as a warning triangle.
                Image(systemName: "sparkles").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.ink)
                Text("Agent").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Palette.ink)
                if model.agent.isRunning {
                    HStack(spacing: 3) { ForEach(0..<3) { i in BobDot(running: true, delay: Double(i) * 0.12) } }
                }
            }
            .padding(.leading, 6).padding(.trailing, 10).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(on ? Palette.ink.opacity(0.1) : Palette.control))
        }
        .buttonStyle(PressScale(scale: 0.97))
        .accessibilityLabel("Agent")
    }

    // MARK: Notices

    private var notices: some View {
        VStack(spacing: 8) {
            if session.pendingReload != nil || session.externalProblem != nil {
                HStack(spacing: 6) {
                    Image(systemName: "doc.badge.clock").font(.system(size: 13)).foregroundStyle(Palette.muted)
                        .padding(.leading, 10)
                    if session.pendingReload != nil {
                        PillButton(title: "Reload", symbol: "arrow.clockwise", prominent: true) { model.reloadExternal() }
                    }
                    IconButton(symbol: "xmark", label: "Keep my version", size: 28) { model.keepMine() }
                }
                .padding(4).glass(radius: Radius.card)
                .transition(.opacity.combined(with: .offset(y: -6)))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Project file changed on disk")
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
                .onTapGesture { if !export.isBusy { model.exportModel = nil } }
            ExportSheet(export: export, onClose: { model.exportModel = nil })
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
        }
    }
}

private struct BobDot: View {
    var running: Bool
    var delay: Double
    @State private var up = false
    var body: some View {
        Circle().fill(running ? Palette.accent : Palette.faint).frame(width: 4, height: 4)
            .offset(y: up ? -2.5 : 0)
            .onChange(of: running) { _, now in animate(now) }
            .onAppear { animate(running) }
    }
    private func animate(_ on: Bool) {
        if on, !Motion.reduced {
            withAnimation(.easeInOut(duration: 0.45).repeatForever(autoreverses: true).delay(delay)) { up = true }
        } else {
            withAnimation(nil) { up = false }
        }
    }
}
