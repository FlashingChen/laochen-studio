import AppKit
import LaochenCapture
import LaochenCore
import Observation
import SwiftUI

/// Outcome of requesting user permission before `laochen act` takes over mouse and keyboard.
enum ActionApprovalResult: Equatable, Sendable {
    case approved
    case denied
    case timedOut
}

/// Injectable approval and live-status presenter for `act.run`.
/// Production always uses `ActApprovalHUDController.shared`; unit tests inject fakes.
@MainActor
protocol ActionApproving: AnyObject {
    func requestApproval(estimate: ActionEstimate, timeout: TimeInterval) async -> ActionApprovalResult
    func beginExecution(estimate: ActionEstimate, cancellation: ActionCancellationToken)
    func endExecution()
}

/// Observable state machine backing the top-right `laochen act` approval and execution HUD.
@MainActor
@Observable
final class ActApprovalModel {
    enum Phase: Equatable {
        case approval
        case executing
    }

    static let approvalWidth: CGFloat = 336
    static let approvalHeight: CGFloat = 152
    static let executingWidth: CGFloat = 276
    static let executingHeight: CGFloat = 48

    private(set) var phase: Phase = .approval
    private(set) var estimate: ActionEstimate
    private(set) var approvalRemaining: Int
    private(set) var executionRemaining: Double

    @ObservationIgnored var onApprove: (() -> Void)?
    @ObservationIgnored var onDeny: (() -> Void)?
    @ObservationIgnored var onStop: (() -> Void)?

    init(estimate: ActionEstimate, approvalTimeout: TimeInterval = ActApprovalHUDController.defaultApprovalTimeout) {
        self.estimate = estimate
        self.approvalRemaining = max(1, Int(ceil(approvalTimeout)))
        self.executionRemaining = max(0, estimate.estimatedDuration)
    }

    func updateApprovalRemaining(_ seconds: Double) {
        approvalRemaining = max(0, Int(ceil(seconds)))
    }

    func enterExecution(estimate: ActionEstimate) {
        self.estimate = estimate
        self.phase = .executing
        self.executionRemaining = max(0, estimate.estimatedDuration)
    }

    func updateExecutionRemaining(_ seconds: Double) {
        executionRemaining = max(0, seconds)
    }

    func approve() { onApprove?() }
    func deny() { onDeny?() }
    func stop() { onStop?() }

    var executionRemainingLabel: String {
        let secs = Int(ceil(max(0, executionRemaining)))
        return "AI 演示中 · 剩余 \(secs)s"
    }

    var preferredSize: CGSize {
        switch phase {
        case .approval: CGSize(width: Self.approvalWidth, height: Self.approvalHeight)
        case .executing: CGSize(width: Self.executingWidth, height: Self.executingHeight)
        }
    }
}

/// Pure SwiftUI surface for the top-right approval card and compact execution countdown capsule.
struct ActApprovalHUDView: View {
    @Bindable var model: ActApprovalModel

    var body: some View {
        Group {
            if model.phase == .approval {
                approvalCard
                    .frame(width: ActApprovalModel.approvalWidth, height: ActApprovalModel.approvalHeight)
                    .glass(radius: Radius.sheet)
            } else {
                executingCapsule
                    .frame(width: ActApprovalModel.executingWidth, height: ActApprovalModel.executingHeight)
                    .glass(radius: Radius.sheet)
            }
        }
        .animation(Motion.spring, value: model.phase)
    }

    private var approvalCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "cursorarrow.click.2")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.accent)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Palette.accent.opacity(0.12)))

                Text("AI 准备操控鼠标与键盘")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)

                Spacer()

                Text("\(model.approvalRemaining)s")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Palette.muted)
                    .padding(.horizontal, 7)
                    .frame(height: 20)
                    .background(Capsule().fill(Palette.control))
                    .accessibilityLabel("审批剩余 \(model.approvalRemaining) 秒")
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("预计耗时 \(model.estimate.formattedDuration)")
                    .font(.system(size: 15, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Palette.ink)
                Text(model.estimate.summaryText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
            }

            HStack(spacing: 8) {
                Button { model.deny() } label: {
                    Text("拒绝 (Esc)")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Palette.ink)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.control))
                }
                .buttonStyle(PressScale(scale: 0.97))
                .accessibilityLabel("拒绝")

                Button { model.approve() } label: {
                    Text("允许接管")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.primary))
                }
                .buttonStyle(PressScale(scale: 0.97))
                .accessibilityLabel("允许接管")
            }
        }
        .padding(14)
    }

    private var executingCapsule: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(Palette.accent)
                .frame(width: 8, height: 8)

            Text(model.executionRemainingLabel)
                .font(.system(size: 12.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Palette.ink)
                .lineLimit(1)

            Spacer()

            Button { model.stop() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 9, weight: .bold))
                    Text("停止")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.record))
            }
            .buttonStyle(PressScale(scale: 0.96))
            .accessibilityLabel("停止 AI 演示")
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
    }
}

/// Borderless non-activating panel used for the top-right approval HUD.
final class ActApprovalPanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

/// Production top-right floating approval and countdown HUD controller.
@MainActor
final class ActApprovalHUDController: ActionApproving {
    static let shared = ActApprovalHUDController()
    static let defaultApprovalTimeout: TimeInterval = 60
    static let screenMargin: CGFloat = 16
    static let windowTitle = "LaochenActApprovalHUD"

    private var panel: ActApprovalPanel?
    private var hudModel: ActApprovalModel?
    private var approvalContinuation: CheckedContinuation<ActionApprovalResult, Never>?
    private var countdownTask: Task<Void, Never>?
    private var localKeyMonitor: Any?
    private var globalKeyMonitor: Any?
    private var activeCancellation: ActionCancellationToken?

    private init() {}

    /// Computes top-right panel origin inside the screen's visible frame with a clean margin.
    static func topRightFrame(for size: CGSize, in visibleFrame: NSRect, margin: CGFloat = screenMargin) -> NSRect {
        NSRect(
            x: visibleFrame.maxX - size.width - margin,
            y: visibleFrame.maxY - size.height - margin,
            width: size.width,
            height: size.height
        )
    }

    func requestApproval(estimate: ActionEstimate, timeout: TimeInterval = defaultApprovalTimeout) async -> ActionApprovalResult {
        // Prevent overlapping approval prompts from clobbering an active request.
        if approvalContinuation != nil || activeCancellation != nil {
            return .denied
        }

        let effectiveTimeout = max(1, timeout)
        let model = ActApprovalModel(estimate: estimate, approvalTimeout: effectiveTimeout)
        model.onApprove = { [weak self] in self?.resolveApproval(.approved) }
        model.onDeny = { [weak self] in self?.resolveApproval(.denied) }
        hudModel = model

        let panel = ensurePanel(with: model)
        panel.onEscape = { [weak self] in self?.resolveApproval(.denied) }
        placePanel(panel, size: model.preferredSize)
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        installLocalKeyMonitor(forApproval: true)

        return await withCheckedContinuation { continuation in
            approvalContinuation = continuation
            countdownTask?.cancel()
            let deadline = ProcessInfo.processInfo.systemUptime + effectiveTimeout
            countdownTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    let remaining = deadline - ProcessInfo.processInfo.systemUptime
                    if remaining <= 0 {
                        self?.resolveApproval(.timedOut)
                        return
                    }
                    self?.hudModel?.updateApprovalRemaining(remaining)
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
        }
    }

    func beginExecution(estimate: ActionEstimate, cancellation: ActionCancellationToken) {
        activeCancellation = cancellation
        countdownTask?.cancel()
        removeKeyMonitors()

        let model = hudModel ?? ActApprovalModel(estimate: estimate)
        model.onStop = { [weak self] in
            self?.activeCancellation?.cancel()
            self?.endExecution()
        }
        model.enterExecution(estimate: estimate)
        hudModel = model

        let panel = ensurePanel(with: model)
        panel.onEscape = { [weak self] in
            self?.activeCancellation?.cancel()
            self?.endExecution()
        }
        placePanel(panel, size: model.preferredSize)
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        installLocalKeyMonitor(forApproval: false)
        // Global Escape monitor is installed only while an approved script is actively running.
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return }
            MainActor.assumeIsolated {
                self?.activeCancellation?.cancel()
                self?.endExecution()
            }
        }

        let endTime = ProcessInfo.processInfo.systemUptime + max(0, estimate.estimatedDuration)
        countdownTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let remaining = max(0, endTime - ProcessInfo.processInfo.systemUptime)
                self?.hudModel?.updateExecutionRemaining(remaining)
                if remaining <= 0 { return }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    func endExecution() {
        countdownTask?.cancel()
        countdownTask = nil
        removeKeyMonitors()
        activeCancellation = nil
        panel?.orderOut(nil)
        panel = nil
        hudModel = nil
    }

    private func resolveApproval(_ result: ActionApprovalResult) {
        countdownTask?.cancel()
        countdownTask = nil
        removeKeyMonitors()
        guard let continuation = approvalContinuation else { return }
        approvalContinuation = nil
        if result != .approved {
            panel?.orderOut(nil)
            panel = nil
            hudModel = nil
        }
        continuation.resume(returning: result)
    }

    /// Builds a configured approval panel. System-level `sharingType = .none` prevents
    /// ScreenCaptureKit from capturing this HUD even when created lazily after recording starts.
    static func makePanel(with model: ActApprovalModel) -> ActApprovalPanel {
        let size = model.preferredSize
        let p = ActApprovalPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.appearance = NSAppearance(named: .aqua)
        p.title = windowTitle
        p.sharingType = .none
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = NSHostingView(rootView: ActApprovalHUDView(model: model).preferredColorScheme(.light))
        return p
    }

    private func ensurePanel(with model: ActApprovalModel) -> ActApprovalPanel {
        if let existing = panel {
            existing.sharingType = .none
            existing.contentView = NSHostingView(rootView: ActApprovalHUDView(model: model).preferredColorScheme(.light))
            return existing
        }
        let p = Self.makePanel(with: model)
        panel = p
        return p
    }

    private func placePanel(_ panel: ActApprovalPanel, size: CGSize) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let screen {
            let target = Self.topRightFrame(for: size, in: screen.visibleFrame)
            panel.setFrame(target, display: true)
        } else {
            panel.setContentSize(size)
        }
    }

    /// Key event policy for the approval/execution HUD.
    /// Approval only accepts Escape (deny); Return/Enter never auto-approves.
    /// Execution accepts Escape (abort).
    func handleKeyDown(keyCode: UInt16, forApproval: Bool) -> Bool {
        if keyCode == 53 {
            if forApproval {
                resolveApproval(.denied)
            } else {
                activeCancellation?.cancel()
                endExecution()
            }
            return true
        }
        return false
    }

    private func installLocalKeyMonitor(forApproval: Bool) {
        removeLocalKeyMonitor()
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyDown(keyCode: event.keyCode, forApproval: forApproval) ? nil : event
        }
    }

    private func removeLocalKeyMonitor() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
    }

    private func removeKeyMonitors() {
        removeLocalKeyMonitor()
        if let globalKeyMonitor {
            NSEvent.removeMonitor(globalKeyMonitor)
            self.globalKeyMonitor = nil
        }
    }
}
