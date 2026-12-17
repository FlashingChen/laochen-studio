import SwiftUI

/// Wraps chips onto new lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? 300, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(width: bounds.width, subviews: subviews)
        for (i, p) in result.positions.enumerated() {
            subviews[i].place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, positions: [CGPoint]) {
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        var out: [CGPoint] = []
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0, x + sz.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            out.append(CGPoint(x: x, y: y))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
            maxX = max(maxX, x - spacing)
        }
        return (CGSize(width: maxX, height: y + rowH), out)
    }
}

/// A command the agent ran: monospace label, a spinner while running, a check when done.
struct CommandChip: View {
    var chip: AgentTranscript.Chip
    @State private var appeared = false

    var body: some View {
        HStack(spacing: 7) {
            switch chip.state {
            case .running: Spinner()
            case .done: Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.ok)
            case .failed: Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Palette.record)
            }
            Text(chip.label).font(.system(size: 12.5, weight: .medium, design: .monospaced)).foregroundStyle(Palette.ink)
        }
        .padding(.leading, 10).padding(.trailing, 12)
        .frame(height: 32)
        .background(Capsule().fill(chip.state == .failed ? Palette.record.opacity(0.1) : Palette.track))
        .scaleEffect(appeared ? 1 : 0.7)
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared ? 0 : 8)
        .onAppear { withAnimation(Motion.spring) { appeared = true } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(chip.label), \(chip.state == .running ? "running" : chip.state == .done ? "done" : "failed")")
    }
}

struct Spinner: View {
    @State private var spin = false
    var body: some View {
        Circle().trim(from: 0, to: 0.75)
            .stroke(Palette.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .frame(width: 12, height: 12)
            .rotationEffect(.degrees(spin ? 360 : 0))
            .onAppear { if !Motion.reduced { withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) { spin = true } } }
    }
}

struct AgentPanel: View {
    var model: EditorModel
    @Bindable var agent: AgentPanelModel

    var body: some View {
        VStack(spacing: 14) {
            ControlGroup {
                FieldHeader(title: "Agent", value: agent.available[agent.kind] != nil ? agent.kind.displayName : nil)
                if agent.hasAnyAgent {
                    CapsuleSegmented(items: AgentKind.allCases.map {
                        SegItem(id: $0, title: nil, symbol: $0.symbol, accessibility: $0.displayName, enabled: agent.available[$0] != nil)
                    }, selection: agent.kind) { agent.kind = $0 }
                } else {
                    VStack(spacing: 6) {
                        ForEach(AgentKind.allCases) { k in
                            HStack(spacing: 10) {
                                Image(systemName: k.symbol).font(.system(size: 11)).frame(width: 22, height: 22)
                                    .background(Circle().fill(Palette.ink.opacity(0.06)))
                                Text(k.displayName).font(.system(size: 12.5, weight: .medium))
                                Spacer()
                                Text("Not found").font(.system(size: 11.5))
                            }
                            .foregroundStyle(Palette.muted)
                            .padding(.horizontal, 6).frame(height: 32)
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("\(k.displayName), not found")
                        }
                        IconButton(symbol: "arrow.clockwise", label: "Look again", size: 28, background: Palette.control) { agent.refreshAvailability() }
                    }
                }
            }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    if let req = agent.lastRequest {
                        Text(req)
                            .font(.system(size: 12.5)).foregroundStyle(Palette.ink)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Palette.ink.opacity(0.07)))
                            .frame(maxWidth: 240, alignment: .trailing)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    FlowLayout(spacing: 8) {
                        ForEach(agent.transcript.chips) { CommandChip(chip: $0) }
                    }
                    if let answer = agent.transcript.answer, !agent.transcript.finalIsError {
                        Text(answer)
                            .font(.system(size: 12.5)).foregroundStyle(Palette.ink).lineSpacing(2)
                            .padding(.vertical, 2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if case .failed(let why) = agent.state {
                        Text(why.split(separator: "\n").first.map(String.init) ?? why)
                            .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Palette.record)
                            .lineLimit(3)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.record.opacity(0.08)))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
            .padding(.horizontal, 16).padding(.top, 12)
            controls.padding(.horizontal, 16)
        }
        .padding(.bottom, 14)
    }

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                if agent.isRunning {
                    PillButton(title: "Stop", symbol: "stop.fill", tint: Palette.record) { agent.stop() }
                    Spinner()
                }
                if agent.canUndoAll {
                    if let d = agent.durationDelta, abs(d) >= 0.5 {
                        Text(deltaText(d)).font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(Palette.ink)
                            .padding(.horizontal, 8).frame(height: 24)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Palette.track))
                    }
                    IconButton(symbol: "arrow.uturn.backward", label: "Undo all agent edits", size: 28, background: Palette.control) { agent.undoAll() }
                }
                Spacer()
            }
            .frame(height: 28)
            HStack(spacing: 8) {
                TextField("", text: $agent.draft, prompt: Text("Ask").foregroundStyle(Palette.muted.opacity(0.7)))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .padding(.horizontal, 10).frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: Radius.control + 1, style: .continuous).fill(Palette.track))
                    .disabled(!agent.hasAnyAgent || agent.isRunning)
                    .onSubmit { agent.send() }
                    .accessibilityLabel("Message")
                Button { agent.send() } label: {
                    Image(systemName: "arrow.up").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 32, height: 32).background(RoundedRectangle(cornerRadius: Radius.control + 1, style: .continuous).fill(Palette.ink))
                }
                .buttonStyle(PressScale())
                .opacity(agent.canSend ? 1 : 0.4)
                .disabled(!agent.canSend)
                .accessibilityLabel("Send")
            }
        }
    }

    private func deltaText(_ d: Double) -> String {
        let sign = d < 0 ? "−" : "+"
        let a = abs(d)
        return a >= 60 ? "\(sign)\(Int(a) / 60)m \(Int(a) % 60)s" : "\(sign)\(Int(a.rounded()))s"
    }
}
