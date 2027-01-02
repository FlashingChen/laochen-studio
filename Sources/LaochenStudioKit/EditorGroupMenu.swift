import AppKit
import LaochenCore
import SwiftUI

/// Compact toolbar capsule for filing the currently open project into a logical folder.
/// Uses the same `LibraryModel` / `ProjectLibraryHost` path as the library, so `project.json`, open
/// sessions and the next library visit all see the new group (packages never move on disk).
struct EditorGroupMenuButton: View {
    let path: String
    let currentGroup: String?

    private var library: LibraryModel { StudioController.shared.library }
    private var normalizedGroup: String? { ProjectGroupNaming.normalize(currentGroup) }

    private var folderNames: [String] {
        var names = library.allFolderNames
        if let group = normalizedGroup, !names.contains(group) { names.append(group) }
        return names
    }

    var body: some View {
        Menu {
            ForEach(folderNames, id: \.self) { name in
                Button {
                    library.moveProject(path: path, toFolder: name)
                } label: {
                    if normalizedGroup == name {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(name)
                    }
                }
            }
            if !folderNames.isEmpty { Divider() }
            Button("新建文件夹并移入…") { promptNewFolder() }
            if normalizedGroup != nil {
                Divider()
                Button("移出文件夹（回到未归类）") {
                    library.moveProject(path: path, toFolder: nil)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "folder")
                    .font(.system(size: 11, weight: .medium))
                if let group = normalizedGroup {
                    Text(group)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 104)
                }
            }
            .foregroundStyle(Palette.muted)
            .padding(.horizontal, normalizedGroup == nil ? 7 : 9)
            .frame(height: 26)
            .background(Capsule().fill(Palette.control))
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(normalizedGroup.map { "当前文件夹：\($0)，点击移动" } ?? "移动到文件夹")
        .accessibilityLabel(normalizedGroup.map { "移动到文件夹，当前在 \($0)" } ?? "移动到文件夹")
        .onAppear { library.refresh() }
    }

    private func promptNewFolder() {
        let alert = NSAlert()
        alert.messageText = "新建文件夹并移入"
        alert.informativeText = "将当前项目归入一个新文件夹，磁盘上的文件位置不变。"
        alert.addButton(withTitle: "移入")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "文件夹名称"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try library.createFolderAndMove(path: path, named: field.stringValue)
        } catch {
            StudioController.shared.alert(error)
        }
    }
}
