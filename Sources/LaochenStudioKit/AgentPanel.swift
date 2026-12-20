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

struct AgentPanel: View {
    var model: EditorModel
    @Bindable var agent: AgentPanelModel

    private static let amber = Color(hex: 0xC87A00)

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    headerSection
                    skillSection
                    presetSection
                    promptSection
                }
            }
            .frame(maxHeight: .infinity)

            actionBar
        }
        .onAppear {
            agent.refreshSkillStatus()
        }
    }

    // MARK: - Sections

    private var headerSection: some View {
        ControlGroup {
            VStack(alignment: .leading, spacing: 5) {
                Text("AI 剪辑协作")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Text("复制提示词发给 Claude / Codex / OpenCode 等任意 AI，编辑实时同步到当前画布。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.muted)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var skillSection: some View {
        ControlGroup {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 1) {
                    Text(statusTitle)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Palette.ink)
                    Text(SkillInstaller.skillName)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Palette.muted)
                }
                Spacer(minLength: 6)
                skillActionButton
            }
            .accessibilityElement(children: .contain)

            if let error = agent.errorMessage {
                Text(error)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.record)
                    .lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Palette.record.opacity(0.08))
                    )
            }
        }
    }

    @ViewBuilder
    private var skillActionButton: some View {
        switch agent.skillStatus {
        case .installed:
            PillButton(title: "重装") { agent.installSkill() }
        case .outdated:
            PillButton(title: "更新 Skill", prominent: true, tint: Self.amber) { agent.installSkill() }
        case .notInstalled:
            PillButton(title: "一键安装", prominent: true) { agent.installSkill() }
        }
    }

    private var presetSection: some View {
        ControlGroup {
            FieldHeader(title: "快捷需求", value: nil)
            FlowLayout(spacing: 6) {
                ForEach(AgentPromptBuilder.Preset.all) { preset in
                    let selected = agent.requestText == preset.prompt
                    Button {
                        withAnimation(Motion.snap) {
                            agent.applyPreset(preset)
                        }
                    } label: {
                        Text(preset.title)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(selected ? Palette.accent : Palette.ink)
                            .padding(.horizontal, 11)
                            .frame(height: 28)
                            .background(
                                Capsule().fill(selected ? Palette.accent.opacity(0.14) : Palette.control)
                            )
                            .overlay(
                                Capsule().strokeBorder(selected ? Palette.accent.opacity(0.35) : .clear, lineWidth: 1)
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(PressScale(scale: 0.96))
                    .accessibilityLabel(preset.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private var promptSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                contextRow(label: "Skill", value: SkillInstaller.skillName, help: "外部 AI 自动读取的剪辑技能")
                contextRow(label: "项目", value: agent.projectDisplayName, help: agent.projectPath)
                contextRow(label: "CLI", value: agent.cliDisplayName, help: agent.cliPath)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Palette.lane)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Palette.hairline, lineWidth: 1)
            )

            HStack(alignment: .firstTextBaseline) {
                Text("我的需求：")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.ink)
                Spacer()
                if !agent.requestText.isEmpty {
                    Button {
                        withAnimation(Motion.snap) {
                            agent.requestText = ""
                        }
                    } label: {
                        Text("清空")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Palette.muted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空需求")
                }
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: $agent.requestText)
                    .scrollContentBackground(.hidden)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                    .frame(minHeight: 84, maxHeight: 140)
                    .accessibilityLabel("我的需求")

                if agent.requestText.isEmpty {
                    Text("输入你想让 AI 做的剪辑操作，或直接复制出去再写…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Palette.muted.opacity(0.65))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Palette.control)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Palette.hairline, lineWidth: 1)
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func contextRow(label: String, value: String, help: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(Palette.muted)
                .frame(width: 38, alignment: .leading)
            Text(value)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .help(help)
    }

    private var actionBar: some View {
        VStack(spacing: 8) {
            Button {
                withAnimation(Motion.snap) {
                    agent.copyPrompt()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: agent.copiedFeedback ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 12, weight: .semibold))
                    Text(agent.copiedFeedback ? "已复制，去粘贴给 AI" : "复制提示词")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background(Capsule().fill(agent.copiedFeedback ? Palette.ok : Palette.primary))
                .contentShape(Capsule())
            }
            .buttonStyle(PressScale(scale: 0.97))
            .accessibilityLabel(agent.copiedFeedback ? "已复制，去粘贴给 AI" : "复制提示词")

            Button {
                withAnimation(Motion.snap) {
                    agent.createSafetyCheckpoint()
                }
            } label: {
                let saved = agent.checkpointFeedback != nil
                HStack(spacing: 5) {
                    Image(systemName: saved ? "checkmark.circle.fill" : "clock.arrow.circlepath")
                        .font(.system(size: 11.5, weight: .medium))
                    Text(agent.checkpointFeedback ?? "保存安全检查点")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(saved ? Palette.ok : Palette.muted)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background(Capsule().fill(saved ? Palette.ok.opacity(0.1) : Palette.control))
                .contentShape(Capsule())
            }
            .buttonStyle(PressScale(scale: 0.97))
            .accessibilityLabel(agent.checkpointFeedback ?? "保存安全检查点")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .hairline(.top)
    }

    // MARK: - Helpers

    private var statusColor: Color {
        switch agent.skillStatus {
        case .installed: Palette.ok
        case .outdated: Self.amber
        case .notInstalled: Palette.faint
        }
    }

    private var statusTitle: String {
        switch agent.skillStatus {
        case .installed: "Skill 已安装"
        case .outdated: "Skill 有更新"
        case .notInstalled: "未安装 Skill"
        }
    }
}
