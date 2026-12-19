import AppKit
import LaochenCore
import SwiftUI
import UniformTypeIdentifiers

/// The project library: every recording as a card with its styled poster frame, grouped by when it last
/// changed. Click selects, double-click (or Return) opens, the context menu renames, duplicates, reveals or
/// trashes. Dropping a `.laochen` opens it; dropping a video makes a project from it.
struct LibraryView: View {
    @Bindable var model: LibraryModel
    var onRecord: () -> Void
    var onOpenPanel: () -> Void
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            header
            content
        }
        .background(Palette.chrome)
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            Self.loadURLs(providers) { model.drop($0) }
            return true
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous)
                    .strokeBorder(Palette.accent, lineWidth: 2)
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Color.clear.frame(width: 76)   // traffic lights
            Text("项目").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink)
            if model.loaded {
                Text("\(model.entries.count)").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.faint).monospacedDigit()
            }
            Spacer(minLength: 12)
            SearchField(text: $model.query)
            folderMenu
            PillButton(title: "打开…", symbol: nil) { onOpenPanel() }
            Button(action: onRecord) {
                HStack(spacing: 6) {
                    Circle().fill(Color.white).frame(width: 8, height: 8)
                    Text("录制").font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14).frame(height: 28)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.primary))
            }
            .buttonStyle(PressScale(scale: 0.97))
            .accessibilityLabel("录制")
        }
        .padding(.leading, 8).padding(.trailing, 14)
        .frame(height: EditorView.toolbarH)
        .frame(maxWidth: .infinity)
        .background(Palette.chrome)
        .hairline(.bottom)
    }

    private var folderMenu: some View {
        Menu {
            Button("在访达中显示") { model.revealFolder() }
            Divider()
            Button("更改位置…") { model.chooseFolder() }
            if model.folder.standardizedFileURL.path != ProjectsFolder.defaultURL.standardizedFileURL.path {
                Button("使用 ~/Movies/Laochen Studio") { model.useDefaultFolder() }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "folder").font(.system(size: 12, weight: .medium))
                Text(model.folder.lastPathComponent).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 10).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.control))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(model.folder.path)
        .accessibilityLabel("项目文件夹")
    }

    // MARK: Grid

    @ViewBuilder private var content: some View {
        let now = Date()
        let sections = model.sections(now: now)
        if !model.loaded {
            Color.clear
        } else if model.entries.isEmpty {
            emptyState
        } else if sections.isEmpty {
            VStack { Text("无匹配结果").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.muted) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            GeometryReader { g in
            let columns = LibraryLogic.columns(width: g.size.width - 56, minimum: 240, spacing: 18)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26, pinnedViews: []) {
                    ForEach(sections, id: \.title) { section in
                        VStack(alignment: .leading, spacing: 12) {
                            Text(Self.localizedSectionTitle(section.title)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.muted)
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: columns),
                                      alignment: .leading, spacing: 20) {
                                ForEach(section.entries) { e in
                                    ProjectCard(entry: e, model: model, now: now)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 28).padding(.top, 20).padding(.bottom, 40)
            }
            .background(Palette.chrome)
            // A click on empty space drops the selection.
            .onTapGesture { model.selection = nil; model.renaming = nil }
            }
        }
    }

    private static func localizedSectionTitle(_ title: String) -> String {
        switch title {
        case "Today": return "今天"
        case "Yesterday": return "昨天"
        case "This Week": return "本周"
        case "This Month": return "本月"
        default:
            let inFmt = DateFormatter()
            inFmt.locale = Locale(identifier: "en_US_POSIX")
            inFmt.dateFormat = "MMMM yyyy"
            if let date = inFmt.date(from: title) {
                let outFmt = DateFormatter()
                outFmt.locale = Locale(identifier: "zh_CN")
                outFmt.dateFormat = "yyyy年M月"
                return outFmt.string(from: date)
            }
            return title
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "rectangle.stack").font(.system(size: 30, weight: .light)).foregroundStyle(Palette.faint)
            HStack(spacing: 10) {
                Button(action: onRecord) {
                    Label("录制", systemImage: "record.circle").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 18).frame(height: 34)
                        .background(RoundedRectangle(cornerRadius: Radius.control + 1, style: .continuous).fill(Palette.primary))
                }.buttonStyle(PressScale(scale: 0.97))
                Button(action: onOpenPanel) {
                    Label("打开", systemImage: "folder").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.ink)
                        .padding(.horizontal, 18).frame(height: 34)
                        .background(RoundedRectangle(cornerRadius: Radius.control + 1, style: .continuous).fill(Palette.control))
                }.buttonStyle(PressScale(scale: 0.97))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    static func loadURLs(_ providers: [NSItemProvider], _ done: @escaping @MainActor ([URL]) -> Void) {
        for p in providers {
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in done([url]) }
            }
        }
    }
}

// MARK: - Card

private struct ProjectCard: View {
    var entry: LibraryEntry
    var model: LibraryModel
    var now: Date
    @State private var hover = false

    private var selected: Bool { model.selection == entry.path }
    private var openable: Bool { entry.state == .ready }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            poster
            VStack(alignment: .leading, spacing: 3) {
                if model.renaming == entry.path {
                    RenameField(initial: entry.name) { model.commitRename(entry.path, to: $0) } onCancel: { model.renaming = nil }
                } else {
                    Text(entry.name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Palette.ink)
                        .lineLimit(1).truncationMode(.middle)
                        .onTapGesture {
                            // A click on the name of the selected card renames it, as in Finder.
                            if selected { model.beginRename(entry.path) } else { model.selection = entry.path }
                        }
                }
                Text(meta).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.muted).lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.open(entry.path) }
        .simultaneousGesture(TapGesture().onEnded { if model.renaming != entry.path { model.selection = entry.path } })
        .onHover { hover = $0 }
        .contextMenu { menu }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction(named: "打开") { model.open(entry.path) }
    }

    private var meta: String {
        var parts = [Self.localizedDateLabel(entry.modifiedAt, now: now)]
        switch entry.state {
        case .ready:
            if let s = entry.screenSize, s.count == 2 { parts.append("\(s[0])×\(s[1])") }
            if let z = entry.zoomSegments, z > 0 { parts.append("\(z) 处缩放") }
        case .recording: parts.append("正在录制")
        case .incomplete: parts.append("未完成")
        case .unreadable: parts.append("无法读取")
        }
        return parts.joined(separator: " · ")
    }

    private static func localizedDateLabel(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "zh_CN")
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 0 { f.dateFormat = "HH:mm" }
        else if days == 1 { f.dateFormat = "'昨天' HH:mm" }
        else if days < 7 { f.dateFormat = "EEE HH:mm" }
        else if calendar.isDate(date, equalTo: now, toGranularity: .year) { f.dateFormat = "M月d日" }
        else { f.dateFormat = "yyyy年M月d日" }
        return f.string(from: date)
    }

    private var poster: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
        return ZStack {
            Palette.well
            if let img = model.thumbnails[entry.path] {
                Image(decorative: img, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .transition(.opacity)
            } else {
                Image(systemName: placeholderSymbol).font(.system(size: 22, weight: .light)).foregroundStyle(Palette.faint)
            }
        }
        .aspectRatio(16.0 / 10.0, contentMode: .fit)
        .clipShape(shape)
        .overlay(alignment: .bottomTrailing) {
            if let d = entry.duration {
                Text(LibraryLogic.duration(d)).font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(.white)
                    .padding(.horizontal, 6).frame(height: 18)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.black.opacity(0.55)))
                    .padding(7)
            }
        }
        .overlay(alignment: .topLeading) {
            if entry.state == .recording {
                HStack(spacing: 5) {
                    Circle().fill(Palette.record).frame(width: 7, height: 7)
                    Text("录制中").font(.system(size: 10.5, weight: .bold)).foregroundStyle(Palette.ink)
                }
                .padding(.horizontal, 7).frame(height: 20).background(Capsule().fill(Color.white.opacity(0.92))).padding(7)
            }
        }
        .overlay(shape.strokeBorder(selected ? Palette.accent : Palette.hairline.opacity(hover ? 2.2 : 1), lineWidth: selected ? 2 : 1))
        .shadow(color: Color.black.opacity(hover && openable ? 0.10 : 0.04), radius: hover && openable ? 10 : 2, y: hover && openable ? 5 : 1)
        .opacity(openable || entry.state == .recording ? 1 : 0.7)
        .animation(Motion.fade, value: hover)
        .animation(Motion.fade, value: model.thumbnails[entry.path] != nil)
        .help(entry.problem ?? entry.path)
    }

    private var placeholderSymbol: String {
        switch entry.state {
        case .ready: "film"
        case .recording: "record.circle"
        case .incomplete, .unreadable: "exclamationmark.triangle"
        }
    }

    @ViewBuilder private var menu: some View {
        Button("打开") { model.open(entry.path) }.disabled(!openable)
        Divider()
        Button("重命名") { model.beginRename(entry.path) }.disabled(entry.state == .recording)
        Button("复制") { model.duplicate(entry.path) }.disabled(!openable)
        Button("在访达中显示") { model.reveal(entry.path) }
        Divider()
        Button("移到废纸篓") { model.trash(entry.path) }.disabled(entry.state == .recording)
    }
}

/// The in-place name editor: Return commits, Esc or losing focus without a change cancels.
private struct RenameField: View {
    var initial: String
    var onCommit: (String) -> Void
    var onCancel: () -> Void
    @State private var text = ""
    @State private var finished = false
    @FocusState private var focused: Bool

    private func finish(commit: Bool) {
        guard !finished else { return }
        finished = true
        if commit { onCommit(text) } else { onCancel() }
    }

    var body: some View {
        TextField("名称", text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 4).frame(height: 20)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.white))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Palette.accent, lineWidth: 1.5))
            .focused($focused)
            .onAppear { text = initial; focused = true }
            .onSubmit { finish(commit: true) }
            .onExitCommand { finish(commit: false) }
            .onChange(of: focused) { _, now in if !now { finish(commit: true) } }
    }
}

/// A compact search field in the toolbar style.
struct SearchField: View {
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.muted)
            TextField("搜索", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, weight: .medium))
                .focused($focused)
                .onExitCommand { text = ""; focused = false }
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 11.5)).foregroundStyle(Palette.faint)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 9)
        .frame(width: 210, height: 28)
        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.control))
        .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
            .strokeBorder(focused ? Palette.accent.opacity(0.6) : .clear, lineWidth: 1))
    }
}

/// The project name in the editor toolbar. A click turns it into a field; Return renames the project and its
/// package folder (the editor stays open, undo history kept).
struct ProjectTitle: View {
    var name: String
    var onRename: (String) -> Void
    @State private var editing = false
    @State private var hover = false

    var body: some View {
        Group {
            if editing {
                RenameField(initial: name) { new in
                    editing = false
                    if new.trimmingCharacters(in: .whitespacesAndNewlines) != name { onRename(new) }
                } onCancel: { editing = false }
                .frame(width: 240)
            } else {
                Text(name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(1)
                    .padding(.horizontal, 6).frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(hover ? Palette.control : .clear))
                    .onHover { hover = $0 }
                    .onTapGesture { editing = true }
                    .help("重命名")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("项目名称 \(name)")
                    .accessibilityAction(named: "重命名") { editing = true }
            }
        }
        .frame(maxWidth: 320, alignment: .leading)
        .fixedSize()
    }
}
