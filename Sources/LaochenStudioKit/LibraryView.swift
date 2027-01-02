import AppKit
import LaochenCore
import SwiftUI
import UniformTypeIdentifiers

/// The project library: every recording as a card with its styled poster frame, grouped by project or by when
/// it last changed. Click selects, double-click (or Return) opens, the context menu groups, renames, duplicates,
/// reveals or trashes. Dropping a `.laochen` opens it; dropping a video makes a project from it.
struct LibraryView: View {
    @Bindable var model: LibraryModel
    var onRecord: () -> Void
    var onOpenPanel: () -> Void
    @State private var dropTargeted = false
    @State private var showOrganizePopover = false
    @State private var groupPrompt: GroupPromptState?
    @State private var folderToDelete: String?
    @State private var backDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            header
            content
        }
        .background(Palette.chrome)
        .sheet(item: $groupPrompt) { prompt in
            GroupPromptSheet(prompt: prompt, model: model) {
                groupPrompt = nil
            }
        }
        .alert("删除文件夹「\(folderToDelete ?? "")」？", isPresented: Binding(
            get: { folderToDelete != nil },
            set: { if !$0 { folderToDelete = nil } }
        )) {
            Button("取消", role: .cancel) { folderToDelete = nil }
            Button("仅移除文件夹", role: .destructive) {
                if let name = folderToDelete { try? model.deleteFolder(name) }
                folderToDelete = nil
            }
        } message: {
            let count = model.folderSummaries.first { $0.name == folderToDelete }?.count ?? 0
            Text("仅移除文件夹分类，里面的 \(count) 个录像会保留并放回根目录，不会删除任何视频文件。磁盘上的文件位置保持不变。")
        }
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

    private func startRecording() {
        // Starting 录制 inside a folder puts the finished recording straight into that logical folder.
        model.host.recording.defaultGUIGroup = model.activeFolder
        onRecord()
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Color.clear.frame(width: 76)   // traffic lights
            if let name = model.activeFolder {
                Button { model.activeFolder = nil } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                        Text("全部项目").font(.system(size: 12.5, weight: .medium))
                    }
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 10).frame(height: 28)
                    .background(Capsule().fill(backDropTargeted ? Palette.accent.opacity(0.16) : Palette.control))
                    .overlay {
                        Capsule().strokeBorder(backDropTargeted ? Palette.accent : .clear, lineWidth: 1.5)
                    }
                    .scaleEffect(backDropTargeted ? 1.05 : 1)
                    .contentShape(Capsule())
                }
                .buttonStyle(PressScale(scale: 0.97))
                .fixedSize()
                .onDrop(of: ProjectMoveDropDelegate.typeIdentifiers,
                        delegate: ProjectMoveDropDelegate(targetFolder: nil, model: model,
                                                          isTargeted: $backDropTargeted))
                .help("把项目拖到这里移出文件夹")
                .accessibilityLabel("返回全部项目")
                Text("/").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.faint)
                Text(name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink)
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: 180, alignment: .leading)
                Text("\(model.activeFolderEntries.count) 个项目")
                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.faint).fixedSize()
                Menu {
                    Button("重命名文件夹…") { groupPrompt = .rename(oldName: name) }
                    Divider()
                    Button("删除文件夹…", role: .destructive) { folderToDelete = name }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.muted)
                        .frame(width: 24, height: 24)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Palette.control.opacity(0.8)))
                        .contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("文件夹操作")
            } else {
                Text("项目").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink).fixedSize()
                if model.loaded {
                    Text("\(model.entries.count)").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.faint)
                        .monospacedDigit().fixedSize()
                }
                if model.isSearching {
                    Text("跨文件夹搜索").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.muted).fixedSize()
                }
            }

            Spacer(minLength: 8)
            SearchField(text: $model.query).frame(maxWidth: 200)
            Button { groupPrompt = .newFolder } label: {
                HStack(spacing: 5) {
                    Image(systemName: "folder.badge.plus").font(.system(size: 12, weight: .medium))
                    Text("新建文件夹").font(.system(size: 12.5, weight: .medium))
                }
                .foregroundStyle(Palette.ink).fixedSize()
                .padding(.horizontal, 10).frame(height: 28)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.control))
                .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            }
            .buttonStyle(PressScale(scale: 0.97))
            .fixedSize()
            .accessibilityLabel("新建文件夹")
            aiOrganizeButton
            folderMenu
            PillButton(title: "打开…", symbol: nil) { onOpenPanel() }
            Button(action: startRecording) {
                HStack(spacing: 6) {
                    Circle().fill(Color.white).frame(width: 8, height: 8)
                    Text("录制").font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(.white).fixedSize()
                .padding(.horizontal, 14).frame(height: 28)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.primary))
            }
            .buttonStyle(PressScale(scale: 0.97))
            .fixedSize()
            .accessibilityLabel("录制")
        }
        .padding(.leading, 8).padding(.trailing, 14)
        .frame(height: EditorView.toolbarH)
        .frame(maxWidth: .infinity)
        .background(Palette.chrome)
        .hairline(.bottom)
    }

    private var aiOrganizeButton: some View {
        Button {
            showOrganizePopover.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "sparkles").font(.system(size: 11.5, weight: .medium))
                Text("AI 整理").font(.system(size: 12.5, weight: .medium))
            }
            .foregroundStyle(showOrganizePopover ? Palette.accent : Palette.ink)
            .fixedSize()
            .padding(.horizontal, 11).frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(showOrganizePopover ? Palette.accent.opacity(0.14) : Palette.control)
            )
            .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        }
        .buttonStyle(PressScale(scale: 0.97))
        .fixedSize()
        .accessibilityLabel("AI 整理")
        .popover(isPresented: $showOrganizePopover, arrowEdge: .bottom) {
            LibraryOrganizePopover(model: model)
        }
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
                Image(systemName: "externaldrive").font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.muted)
                Text(model.folder.lastPathComponent).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.faint)
            }
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 10).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.control.opacity(0.75)))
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
        if !model.loaded {
            Color.clear
        } else if model.isSearching {
            if model.rootProjects.isEmpty {
                noResultsView(text: "无匹配结果")
            } else {
                GeometryReader { g in
                    let columns = LibraryLogic.columns(width: g.size.width - 56, minimum: 240, spacing: 18)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 6) {
                                Text("搜索结果").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Palette.muted)
                                Text("\(model.rootProjects.count)").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.faint)
                            }
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: columns),
                                      alignment: .leading, spacing: 20) {
                                ForEach(model.rootProjects) { e in
                                    ProjectCard(entry: e, model: model, now: now,
                                                onNewGroup: { groupPrompt = .create(path: e.path, projectName: e.name) })
                                }
                            }
                        }
                        .padding(.horizontal, 28).padding(.top, 20).padding(.bottom, 40)
                    }
                    .background(Palette.chrome)
                    .onTapGesture { model.selection = nil; model.renaming = nil }
                }
            }
        } else if let folderName = model.activeFolder {
            let items = model.activeFolderEntries
            if items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "folder").font(.system(size: 32, weight: .light)).foregroundStyle(Palette.faint)
                    Text("「\(folderName)」里还没有项目").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink)
                    Text("把根目录或其他项目拖进来，或右键项目选择「移动到文件夹」")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.muted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { g in
                    let columns = LibraryLogic.columns(width: g.size.width - 56, minimum: 240, spacing: 18)
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: columns),
                                  alignment: .leading, spacing: 20) {
                            ForEach(items) { e in
                                ProjectCard(entry: e, model: model, now: now,
                                            onNewGroup: { groupPrompt = .create(path: e.path, projectName: e.name) })
                            }
                        }
                        .padding(.horizontal, 28).padding(.top, 20).padding(.bottom, 40)
                    }
                    .background(Palette.chrome)
                    .onTapGesture { model.selection = nil; model.renaming = nil }
                }
            }
        } else if model.entries.isEmpty && model.folderSummaries.isEmpty {
            emptyState
        } else {
            GeometryReader { g in
                let cardCols = LibraryLogic.columns(width: g.size.width - 56, minimum: 240, spacing: 18)
                ScrollView {
                    VStack(alignment: .leading, spacing: 34) {
                        if !model.folderSummaries.isEmpty {
                            VStack(alignment: .leading, spacing: 14) {
                                sectionLabel("文件夹", count: model.folderSummaries.count)
                                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: cardCols),
                                          alignment: .leading, spacing: 24) {
                                    ForEach(model.folderSummaries) { folder in
                                        FolderCard(
                                            folder: folder,
                                            model: model,
                                            onRename: { groupPrompt = .rename(oldName: folder.name) },
                                            onDelete: { folderToDelete = folder.name }
                                        )
                                    }
                                }
                            }
                        }
                        if !model.rootProjects.isEmpty {
                            VStack(alignment: .leading, spacing: 14) {
                                sectionLabel("未归类项目", count: model.rootProjects.count)
                                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: cardCols),
                                          alignment: .leading, spacing: 20) {
                                    ForEach(model.rootProjects) { e in
                                        ProjectCard(entry: e, model: model, now: now,
                                                    onNewGroup: { groupPrompt = .create(path: e.path, projectName: e.name) })
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 28).padding(.top, 20).padding(.bottom, 40)
                }
                .background(Palette.chrome)
                .onTapGesture { model.selection = nil; model.renaming = nil }
            }
        }
    }

    private func sectionLabel(_ title: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.muted)
            Text("\(count)").font(.system(size: 11.5, weight: .medium)).monospacedDigit().foregroundStyle(Palette.faint)
            Spacer(minLength: 0)
        }
    }

    private func noResultsView(text: String) -> some View {
        VStack { Text(text).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.muted) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "rectangle.stack").font(.system(size: 30, weight: .light)).foregroundStyle(Palette.faint)
            HStack(spacing: 10) {
                Button(action: startRecording) {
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

private struct ProjectMoveDropDelegate: DropDelegate {
    static let typeIdentifiers = [UTType.plainText.identifier, UTType.utf8PlainText.identifier]

    let targetFolder: String?
    let model: LibraryModel
    @Binding var isTargeted: Bool

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: Self.typeIdentifiers)
    }

    func dropEntered(info: DropInfo) {
        withAnimation(Motion.spring) { isTargeted = true }
    }

    func dropExited(info: DropInfo) {
        withAnimation(Motion.spring) { isTargeted = false }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        let providers = info.itemProviders(for: Self.typeIdentifiers)
        guard !providers.isEmpty else { return false }
        isTargeted = false
        Task { @MainActor in
            for provider in providers {
                guard let raw = await Self.loadString(provider) else { continue }
                if model.handleProjectDrop([raw], toFolder: targetFolder) { break }
            }
        }
        return true
    }

    private static func loadString(_ provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadObject(ofClass: NSString.self) { object, _ in
                let value = object.map { String(describing: $0) }
                continuation.resume(returning: value)
            }
        }
    }
}

// MARK: - Group Prompt Sheet

private enum GroupPromptState: Identifiable {
    case create(path: String, projectName: String)
    case rename(oldName: String)
    case newFolder

    var id: String {
        switch self {
        case .create(let path, _): return "create:\(path)"
        case .rename(let old): return "rename:\(old)"
        case .newFolder: return "newFolder"
        }
    }
}

private struct GroupPromptSheet: View {
    var prompt: GroupPromptState
    var model: LibraryModel
    var onDismiss: () -> Void
    @State private var text = ""
    @State private var error: String?
    @FocusState private var focused: Bool

    private var title: String {
        switch prompt {
        case .create: "新建文件夹并移入"
        case .rename: "重命名文件夹"
        case .newFolder: "新建文件夹"
        }
    }

    private var subtitle: String {
        switch prompt {
        case .create(_, let projectName): "为「\(projectName)」新建一个文件夹并放入其中"
        case .rename(let oldName): "将「\(oldName)」下的所有项目归入新名称，文件仍保存在原目录"
        case .newFolder: "仅用于项目库视图整理，不会在磁盘上新建文件夹"
        }
    }

    private var confirmTitle: String {
        switch prompt {
        case .create: "移入"
        case .rename: "保存"
        case .newFolder: "创建"
        }
    }

    private var placeholder: String {
        switch prompt {
        case .create, .rename, .newFolder: "输入文件夹名称"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.ink)
                Text(subtitle).font(.system(size: 12)).foregroundStyle(Palette.muted).lineLimit(2)
            }

            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.ink)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.surface))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
                .focused($focused)
                .onSubmit { submit() }
                .onExitCommand { onDismiss() }

            if let error {
                Text(error)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.record)
            }

            HStack(spacing: 8) {
                Spacer()
                PillButton(title: "取消", symbol: nil) { onDismiss() }
                PillButton(title: confirmTitle, symbol: nil, prominent: true, enabled: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                    submit()
                }
            }
        }
        .padding(20)
        .frame(width: 340)
        .background(Palette.chrome)
        .onAppear {
            if case .rename(let oldName) = prompt { text = oldName }
            focused = true
        }
    }

    private func submit() {
        do {
            switch prompt {
            case .create(let path, _):
                try model.createFolderAndMove(path: path, named: text)
            case .rename(let oldName):
                try model.renameFolder(from: oldName, to: text)
            case .newFolder:
                _ = try model.createFolder(named: text)
            }
            onDismiss()
        } catch let e as LaochenError {
            error = e.message
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Folder Card

private struct FolderCard: View {
    var folder: LibraryLogic.FolderSummary
    var model: LibraryModel
    var onRename: () -> Void
    var onDelete: () -> Void
    @State private var hover = false
    @State private var dropTargeted = false

    private let shape = RoundedRectangle(cornerRadius: Radius.card, style: .continuous)

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            coverStack
            VStack(alignment: .leading, spacing: 3) {
                Text(folder.name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Palette.ink)
                    .lineLimit(1).truncationMode(.middle)
                Text(subtitle).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.muted).lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .contentShape(Rectangle())
        .onTapGesture { model.activeFolder = folder.name }
        .onHover { hovered in withAnimation(Motion.fade) { hover = hovered } }
        .contextMenu { folderMenuItems }
        .onDrop(of: ProjectMoveDropDelegate.typeIdentifiers,
                delegate: ProjectMoveDropDelegate(targetFolder: folder.name, model: model,
                                                  isTargeted: $dropTargeted))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("文件夹 \(folder.name)，\(folder.count) 个项目")
        .accessibilityAction(named: "打开") { model.activeFolder = folder.name }
    }

    private var subtitle: String {
        let base = "\(folder.count) 个项目"
        guard let latest = folder.entries.map(\.modifiedAt).max() else { return base }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日"
        return "\(base) · \(f.string(from: latest))"
    }

    // MARK: Cover

    private var coverStack: some View {
        VStack {
            ZStack {
                cover
                    .background(alignment: .bottom) {
                        if !folder.entries.isEmpty {
                            ZStack(alignment: .bottom) {
                                shape.fill(Color(white: 0.93))
                                    .overlay(shape.strokeBorder(Color.black.opacity(0.05), lineWidth: 0.5))
                                    .padding(.horizontal, 12)
                                    .offset(y: -8)
                                shape.fill(Color(white: 0.965))
                                    .overlay(shape.strokeBorder(Color.black.opacity(0.05), lineWidth: 0.5))
                                    .padding(.horizontal, 6)
                                    .offset(y: -4)
                            }
                        }
                    }
                    .scaleEffect(dropTargeted ? 1.02 : 1, anchor: .center)
            }
        }
        .padding(.top, 10)
        .shadow(color: Color.black.opacity(dropTargeted ? 0.14 : (hover ? 0.10 : 0.035)),
                radius: dropTargeted || hover ? 10 : 2, y: dropTargeted || hover ? 5 : 1)
        .animation(Motion.spring, value: dropTargeted)
    }

    private var cover: some View {
        ZStack {
            coverContent
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .clipShape(shape)
        .overlay(shape.strokeBorder(dropTargeted ? Palette.accent : Color.black.opacity(hover ? 0.08 : 0.045),
                                    lineWidth: dropTargeted ? 2 : 1))
        .overlay(alignment: .bottomTrailing) { countCapsule }
        .overlay(alignment: .topTrailing) {
            Menu { folderMenuItems } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background {
                        ZStack {
                            Circle().fill(.ultraThinMaterial)
                            Circle().fill(Color.black.opacity(0.46))
                        }
                    }
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .padding(8)
            .opacity(hover || dropTargeted ? 1 : 0)
            .allowsHitTesting(hover)
            .accessibilityLabel("管理文件夹 \(folder.name)")
        }
        .overlay {
            if dropTargeted {
                ZStack {
                    shape.fill(Palette.accent.opacity(0.10))
                    Text("松开移入")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10).frame(height: 22)
                        .background(Capsule().fill(Palette.accent.opacity(0.9)))
                }
            }
        }
    }

    @ViewBuilder private var coverContent: some View {
        let items = Array(folder.entries.prefix(4))
        GeometryReader { g in
            let w = g.size.width
            let h = g.size.height
            switch items.count {
            case 0:
                ZStack {
                    Color(white: 0.94)
                    VStack(spacing: 6) {
                        Image(systemName: "folder")
                            .font(.system(size: 27, weight: .light))
                            .foregroundStyle(Color.blue.opacity(0.42))
                        Text("空文件夹").font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.faint)
                    }
                }
                .frame(width: w, height: h)
            case 1:
                tile(items[0], width: w, height: h)
            case 2:
                HStack(spacing: 2) {
                    tile(items[0], width: (w - 2) / 2, height: h)
                    tile(items[1], width: (w - 2) / 2, height: h)
                }
                .frame(width: w, height: h, alignment: .leading)
            case 3:
                HStack(spacing: 2) {
                    tile(items[0], width: (w - 2) * 0.6, height: h)
                    VStack(spacing: 2) {
                        tile(items[1], width: (w - 2) * 0.4, height: (h - 2) / 2)
                        tile(items[2], width: (w - 2) * 0.4, height: (h - 2) / 2)
                    }
                }
                .frame(width: w, height: h, alignment: .leading)
            default:
                VStack(spacing: 2) {
                    HStack(spacing: 2) {
                        tile(items[0], width: (w - 2) / 2, height: (h - 2) / 2)
                        tile(items[1], width: (w - 2) / 2, height: (h - 2) / 2)
                    }
                    HStack(spacing: 2) {
                        tile(items[2], width: (w - 2) / 2, height: (h - 2) / 2)
                        tile(items[3], width: (w - 2) / 2, height: (h - 2) / 2)
                    }
                }
                .frame(width: w, height: h)
            }
        }
    }

    @ViewBuilder private func tile(_ entry: LibraryEntry, width: CGFloat, height: CGFloat) -> some View {
        if let img = model.thumbnails[entry.path] {
            Image(decorative: img, scale: 1).resizable().interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .frame(width: width, height: height)
                .clipped()
        } else {
            ZStack {
                Color(white: 0.94)
                Image(systemName: entry.state == .incomplete || entry.state == .unreadable ? "exclamationmark.triangle" : "film")
                    .font(.system(size: 18, weight: .light)).foregroundStyle(Palette.faint.opacity(0.8))
            }
            .frame(width: width, height: height)
            .clipped()
        }
    }

    private var countCapsule: some View {
        HStack(spacing: 4) {
            Image(systemName: "folder.fill").font(.system(size: 9, weight: .semibold))
            Text("\(folder.count)").font(.system(size: 11, weight: .semibold)).monospacedDigit()
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 7).frame(height: 20)
        .background {
            ZStack {
                Capsule().fill(.ultraThinMaterial)
                Capsule().fill(Color.black.opacity(0.62))
            }
        }
        .padding(8)
    }

    @ViewBuilder private var folderMenuItems: some View {
        Button("打开文件夹") { model.activeFolder = folder.name }
        Divider()
        Button("重命名文件夹…") { onRename() }
        Button("删除文件夹…") { onDelete() }
    }
}

// MARK: - AI Organize Popover

private struct LibraryOrganizePopover: View {
    var model: LibraryModel
    @State private var requestText = ""
    @State private var copiedFeedback = false
    @State private var skillStatus = SkillInstaller.status()
    @State private var skillError: String?
    @State private var copyTask: Task<Void, Never>?

    private static let presets: [(title: String, prompt: String)] = [
        ("按主题归类", "请查看所有项目名称和信息，按主题或系列合理归类（project group set）。"),
        ("规范命名", "请帮我把项目名称整理成统一、清晰、易读的命名格式。"),
        ("清理废片", "请找出 5 秒以内或无内容的废片并列出清单，先确认后再清理。"),
    ]

    private static let amber = Color(hex: 0xC87A00)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("AI 整理项目库")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Spacer()
                skillBadge
            }

            Text("复制提示词发给 Claude / Codex / OpenCode 等 AI，通过 laochen CLI 帮你按项目归类、规范命名或清理废片。")
                .font(.system(size: 11.5))
                .foregroundStyle(Palette.muted)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            if let skillError {
                Text(skillError)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.record)
                    .fixedSize(horizontal: false, vertical: true)
            }

            FlowLayout(spacing: 6) {
                ForEach(Self.presets, id: \.title) { item in
                    let selected = requestText == item.prompt
                    Button {
                        withAnimation(Motion.snap) { requestText = item.prompt }
                    } label: {
                        Text(item.title)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(selected ? Palette.accent : Palette.ink)
                            .padding(.horizontal, 10)
                            .frame(height: 24)
                            .background(Capsule().fill(selected ? Palette.accent.opacity(0.14) : Palette.control))
                            .overlay(Capsule().strokeBorder(selected ? Palette.accent.opacity(0.35) : .clear, lineWidth: 1))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(PressScale(scale: 0.96))
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                contextRow(label: "目录", value: model.folder.path)
                contextRow(label: "统计", value: "\(model.entries.count) 个项目 · \(model.groups.count) 个归类 · \(model.ungroupedCount) 未归类")
                contextRow(label: "CLI", value: AgentPanelModel.resolveCLI())
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.lane))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))

            ZStack(alignment: .topLeading) {
                TextEditor(text: $requestText)
                    .scrollContentBackground(.hidden)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                    .frame(height: 76)
                    .accessibilityLabel("整理需求")

                if requestText.isEmpty {
                    Text("可选：输入整理目标，例如“把教程按主题归类并规范命名，清理 5 秒以内的废片”…")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.muted.opacity(0.65))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.control))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))

            Button {
                let prompt = model.libraryOrganizePrompt(request: requestText)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(prompt, forType: .string)
                withAnimation(Motion.snap) { copiedFeedback = true }
                copyTask?.cancel()
                copyTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled else { return }
                    copiedFeedback = false
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: copiedFeedback ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 12, weight: .semibold))
                    Text(copiedFeedback ? "已复制，去粘贴给 AI" : "复制整理提示词")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background(Capsule().fill(copiedFeedback ? Palette.ok : Palette.primary))
                .contentShape(Capsule())
            }
            .buttonStyle(PressScale(scale: 0.97))
            .accessibilityLabel(copiedFeedback ? "已复制，去粘贴给 AI" : "复制整理提示词")
        }
        .padding(16)
        .frame(width: 340)
        .background(Palette.chrome)
        .onAppear {
            skillStatus = SkillInstaller.status()
        }
    }

    @ViewBuilder
    private var skillBadge: some View {
        switch skillStatus {
        case .installed:
            HStack(spacing: 4) {
                Circle().fill(Palette.ok).frame(width: 6, height: 6)
                Text("Skill 已就绪").font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.muted)
            }
        case .outdated:
            Button("更新 Skill") { installSkill() }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Self.amber)
        case .notInstalled:
            Button("安装 Skill") { installSkill() }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.accent)
        }
    }

    private func installSkill() {
        skillError = nil
        do {
            _ = try SkillInstaller.install()
            skillStatus = SkillInstaller.status()
        } catch {
            skillError = (error as? LaochenError)?.message ?? error.localizedDescription
            skillStatus = SkillInstaller.status()
        }
    }

    private func contextRow(label: String, value: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(Palette.muted)
                .frame(width: 34, alignment: .leading)
            Text(value)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Card

private struct ProjectCard: View {
    var entry: LibraryEntry
    var model: LibraryModel
    var now: Date
    var onNewGroup: () -> Void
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
        // Legacy NSItemProvider drag + matching DropDelegate is far more reliable on macOS than mixing
        // `.draggable` with double-tap gestures and nested Transferable destinations.
        .onDrag {
            NSItemProvider(item: ProjectDragPayload.encode(path: entry.path) as NSString,
                           typeIdentifier: UTType.plainText.identifier)
        } preview: {
            Label("移动「\(entry.name)」", systemImage: "folder")
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(Capsule().fill(.regularMaterial))
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction(named: "打开") { model.open(entry.path) }
    }

    private var meta: String {
        var parts = [Self.localizedDateLabel(entry.modifiedAt, now: now)]
        if (model.groupMode == .date || model.isSearching), let g = entry.group {
            parts.append(g)
        }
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
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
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
        .overlay(alignment: .topTrailing) {
            Menu { hoverMenuItems } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background {
                        ZStack {
                            Circle().fill(.ultraThinMaterial)
                            Circle().fill(Color.black.opacity(0.46))
                        }
                    }
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .padding(8)
            .opacity(hover ? 1 : 0)
            .allowsHitTesting(hover)
            .accessibilityLabel("项目操作 \(entry.name)")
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
        moveMenuItems
        menuActions
    }

    @ViewBuilder private var hoverMenuItems: some View {
        moveMenuItems
        menuActions
    }

    @ViewBuilder private var moveMenuItems: some View {
        Menu("移动到文件夹") {
            ForEach(model.allFolderNames, id: \.self) { name in
                Button {
                    model.moveProject(path: entry.path, toFolder: name)
                } label: {
                    if ProjectGroupNaming.normalize(entry.group) == name {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(name)
                    }
                }
            }
            if !model.allFolderNames.isEmpty { Divider() }
            Button("新建文件夹并移入…") { onNewGroup() }
            if ProjectGroupNaming.normalize(entry.group) != nil {
                Divider()
                Button("移出文件夹（回到根目录）") { model.moveProject(path: entry.path, toFolder: nil) }
            }
        }
        Divider()
    }

    @ViewBuilder private var menuActions: some View {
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
        .frame(width: 200, height: 28)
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
