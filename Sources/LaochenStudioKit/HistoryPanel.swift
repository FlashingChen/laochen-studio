import LaochenCore
import SwiftUI

private let timeFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm"
    return f
}()

/// The shared undo history, newest first, with author badges and checkpoint flags.
struct HistoryPanel: View {
    var model: EditorModel
    @State private var selectedCheckpoint: String?
    @State private var newName = ""

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    TextField("", text: $newName, prompt: Text("检查点名称").foregroundStyle(Palette.faint))
                        .textFieldStyle(.plain).font(.system(size: 12.5))
                        .padding(.horizontal, 10).frame(height: 28)
                        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.track))
                        .onSubmit(add)
                        .accessibilityLabel("检查点名称")
                    PillButton(title: "添加", symbol: "flag", label: "添加检查点", prominent: true) { add() }
                }
                .padding(10)
                .hairline(.bottom)
                ScrollView(.vertical, showsIndicators: false) {
                    ZStack(alignment: .topLeading) {
                        VStack(spacing: 0) {
                            ForEach(model.historyItems) { item in
                                HistoryRow(item: item, selected: isSelected(item)) {
                                    if case .checkpoint(let name) = item.kind { withAnimation(Motion.spring) { selectedCheckpoint = name } }
                                } restore: {
                                    if case .checkpoint(let name) = item.kind { model.restore(checkpoint: name); selectedCheckpoint = nil }
                                }
                            }
                            if model.historyItems.isEmpty {
                                Text("暂无历史记录").font(.system(size: 12.5)).foregroundStyle(Palette.muted)
                                    .frame(maxWidth: .infinity, minHeight: 40)
                            }
                        }
                    }
                    .padding(6)
                }
                .frame(height: min(460, CGFloat(max(1, model.historyItems.count)) * 36 + 12))
            }
            .frame(width: 400)
            .glass(radius: Radius.card)
            if let name = selectedCheckpoint, let saved = try? model.session.package.loadCheckpoint(name: name) {
                CheckpointCompare(now: model.committedProject, saved: saved, name: name)
                    .transition(.scale(scale: 0.8, anchor: .leading).combined(with: .opacity))
            }
        }
        .animation(Motion.spring, value: selectedCheckpoint)
    }

    private func isSelected(_ item: HistoryItem) -> Bool {
        if case .checkpoint(let n) = item.kind { return n == selectedCheckpoint }
        return false
    }

    private func add() {
        model.addCheckpoint(name: newName)
        newName = ""
    }
}

private struct HistoryRow: View {
    var item: HistoryItem
    var selected: Bool
    var select: () -> Void
    var restore: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            switch item.kind {
            case .edit(let author): editBody(author)
            case .checkpoint: checkpointBody
            }
        }
        .padding(.leading, 8).padding(.trailing, isCheckpoint ? 4 : 10)
        .frame(height: 36)
        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(selected ? Palette.accent.opacity(0.08) : .clear))
        .opacity(item.isRedo ? 0.45 : 1)
        .accessibilityElement(children: .combine)
    }

    private var isCheckpoint: Bool { if case .checkpoint = item.kind { true } else { false } }

    private func editBody(_ author: EditAuthor) -> some View {
        HStack(spacing: 10) {
            Image(systemName: author.symbol).font(.system(size: 10.5, weight: .medium)).foregroundStyle(author.badgeForeground)
                .frame(width: 22, height: 22).background(Circle().fill(author.badgeBackground))
                .accessibilityLabel(Self.authorLabel(author))
            Text(Self.localizedTitle(item.title)).font(.system(size: 12.5)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Text(timeFormatter.string(from: item.date)).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Palette.muted)
        }
    }

    private static func authorLabel(_ author: EditAuthor) -> String {
        switch author {
        case .user: "我"
        case .agent: "助手"
        case .cli: "CLI"
        }
    }

    private static func localizedTitle(_ title: String) -> String {
        switch title {
        case "Restore": "恢复"
        case "Batch": "批量操作"
        case "Idle": "静止片段"
        case "Auto zoom": "自动缩放"
        case "Split": "分割"
        case "Cut": "剪辑"
        case "Trim": "裁剪"
        case "Speed": "速度"
        case "Cursor": "光标"
        case "Style": "样式"
        case "Audio": "音频"
        case "Zoom": "缩放"
        case "Tilt": "倾斜"
        case "Aspect": "画面比例"
        case "Output": "输出设置"
        case "Camera": "摄像头"
        case "Card": "画面卡片"
        case "Speed up idle": "加速静止片段"
        case "Normal speed": "恢复原速"
        default: title
        }
    }

    private var checkpointBody: some View {
        HStack(spacing: 8) {
            Button(action: select) {
                HStack(spacing: 10) {
                    Image(systemName: "flag.fill").font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.ink)
                        .frame(width: 22, height: 22).background(Circle().fill(Palette.track))
                    Text(item.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    Text(timeFormatter.string(from: item.date)).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Palette.muted)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("检查点 \(item.title)")
            Button(action: restore) {
                Text("恢复").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white).padding(.horizontal, 10).frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Palette.primary))
            }
            .buttonStyle(PressScale(scale: 0.97))
            .frame(width: selected ? 70 : 0).opacity(selected ? 1 : 0).clipped()
            .accessibilityLabel("恢复")
        }
    }
}

/// The current project and a checkpoint, side by side, as strips (clips, cuts, zooms).
private struct CheckpointCompare: View {
    var now: Project
    var saved: Project
    var name: String

    var body: some View {
        VStack(spacing: 10) {
            card(title: nil, project: now, highlight: false)
            Image(systemName: "arrow.down").font(.system(size: 12)).foregroundStyle(Palette.muted)
            card(title: name, project: saved, highlight: true)
        }
        .frame(width: 300)
    }

    private func card(title: String?, project: Project, highlight: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title ?? "当前").font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                Spacer()
                Text(PlayheadClock.timecode(project.timelineDuration)).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Palette.muted)
            }
            ProjectStrip(project: project).frame(height: 30)
        }
        .padding(12).glass(radius: Radius.card)
        .overlay { if highlight { RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Palette.accent, lineWidth: 1.5) } }
    }
}

/// Clips and zoom segments of a project as small capsules over a shared 0...duration axis.
struct ProjectStrip: View {
    var project: Project

    var body: some View {
        let scene = TimelineScene.build(project: project, track: nil)
        let total = max(scene.duration, 0.001)
        GeometryReader { g in
            ZStack(alignment: .topLeading) {
                ForEach(scene.clips, id: \.id) { c in
                    RoundedRectangle(cornerRadius: 3).fill(Palette.ink.opacity(c.isSpedUp ? 0.07 : 0.14))
                        .frame(width: max(2, g.size.width * (c.end - c.start) / total - 1), height: 10)
                        .offset(x: g.size.width * c.start / total, y: 4)
                }
                ForEach(scene.zooms, id: \.id) { z in
                    RoundedRectangle(cornerRadius: 3).fill(Palette.accent.opacity(0.7))
                        .frame(width: max(2, g.size.width * (z.end - z.start) / total), height: 6)
                        .offset(x: g.size.width * z.start / total, y: 20)
                }
            }
        }
    }
}
