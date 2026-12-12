import AppKit
import OneZipCore
import SwiftUI
import UniformTypeIdentifiers

struct BrowserChromeHeader: View {
    @ObservedObject var model: AppModel
    @Environment(\.oneZipResizing) private var isWindowResizing
    @State private var showSearch = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.currentDisplayName)
                        .font(.system(size: 19, weight: .semibold))
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        if let archive = model.archive {
                            Text(
                                model.currentPath.isEmpty
                                    ? "\(archive.formatName) · \(archive.entries.count) 个条目"
                                    : "\(archive.url.lastPathComponent) · \(archive.formatName) · \(archive.entries.count) 个条目"
                            )
                            if archive.isEncrypted {
                                Label("已加密", systemImage: "lock.fill")
                                    .foregroundStyle(.orange)
                            }
                        }
                        if !model.canEditCurrentArchive {
                            Text("只读")
                                .foregroundStyle(.orange)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                .layoutPriority(1)

                Spacer(minLength: 8)

                HStack(spacing: 5) {
                    HStack(spacing: 5) {
                        ForEach(BrowserViewMode.allCases) { mode in
                            CircleToolButton(
                                systemImage: mode.systemImage,
                                title: mode.title,
                                active: model.viewMode == mode
                            ) {
                                model.viewMode = mode
                            }
                        }
                    }
                    .padding(4)
                    .background(
                        isWindowResizing
                            ? AnyShapeStyle(
                                Color(nsColor: .controlBackgroundColor)
                            )
                            : AnyShapeStyle(.thinMaterial),
                        in: Capsule()
                    )
                    utilityButtons
                }
                .layoutPriority(1)
            }
            .padding(.leading, 20)
            .padding(.trailing, 20)
            .padding(.top, 24)

            BreadcrumbBar(model: model)
                .padding(.horizontal, 20)
                .padding(.bottom, 10)
        }
        .background {
            ZStack {
                Rectangle()
                    .fill(Color(nsColor: .windowBackgroundColor))
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.primary.opacity(0.075))
                .frame(height: 1)
        }
        .frame(height: 132)
    }

    @ViewBuilder
    private var utilityButtons: some View {
        HStack(spacing: 5) {
            CircleToolButton(
                systemImage: "trash",
                title: "删除所选项目",
                disabled: !model.canEditCurrentArchive
                    || model.selection.isEmpty
                    || model.isBusy
            ) {
                model.deleteSelectedEntries()
            }

            CircleToolButton(
                systemImage: "plus",
                title: "添加文件",
                disabled: !model.canEditCurrentArchive || model.isBusy
            ) {
                model.addFilesToCurrentArchive()
            }

            CircleToolButton(
                systemImage: "magnifyingglass",
                title: "搜索",
                active: showSearch
            ) {
                withAnimation(.easeInOut(duration: 0.18)) {
                    showSearch.toggle()
                }
            }
            .popover(isPresented: $showSearch, arrowEdge: .top) {
                BrowserSearchField(
                    text: $model.searchText,
                    focused: $searchFocused
                )
                .frame(width: 260)
                .padding(12)
                .onAppear {
                    searchFocused = true
                }
            }

            ArchiveMoreMenu(model: model)
        }
    }
}

private struct BreadcrumbBar: View {
    @ObservedObject var model: AppModel
    @State private var dropTargetPath: String?
    @State private var pulsingPath: String?

    var body: some View {
        HStack(spacing: 5) {
            CompactToolButton(
                systemImage: "chevron.backward",
                title: "返回",
                disabled: !model.canGoBackPath && !model.canGoBackArchive
            ) {
                if model.canGoBackPath {
                    model.goBackPath()
                } else {
                    model.goBackArchive()
                }
            }
            CompactToolButton(
                systemImage: "chevron.forward",
                title: "前进",
                disabled: !model.canGoForwardPath
            ) {
                model.goForwardPath()
            }
            parentDropButton

            Rectangle()
                .fill(.separator.opacity(0.45))
                .frame(width: 1, height: 18)
                .padding(.horizontal, 4)

            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(
                        Array(model.breadcrumbSegments.enumerated()),
                        id: \.offset
                    ) { index, item in
                        if index > 0 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        Button {
                            model.navigate(to: item.path)
                        } label: {
                            HStack(spacing: 6) {
                                Image(
                                    systemName: index == 0
                                        ? "archivebox.fill"
                                        : "folder.fill"
                                )
                                .font(.caption)
                                Text(item.title)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                index == model.breadcrumbSegments.count - 1
                                    ? Color.primary.opacity(0.07)
                                    : Color.clear,
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(
                            index == model.breadcrumbSegments.count - 1
                                ? .primary
                                : .secondary
                        )
                        .overlay {
                            if dropTargetPath == item.path {
                                Capsule()
                                    .stroke(
                                        OneZipTheme.accent,
                                        lineWidth: 2
                                    )
                            }
                        }
                        .scaleEffect(pulsingPath == item.path ? 1.08 : 1)
                        .animation(
                            .spring(
                                response: 0.24,
                                dampingFraction: 0.48
                            ),
                            value: pulsingPath
                        )
                        .onDrop(
                            of: [
                                UTType.fileURL.identifier,
                                ArchiveDragPasteboard.type.rawValue
                            ],
                            delegate: BreadcrumbInternalDropDelegate(
                                model: model,
                                destinationPath: item.path,
                                targetedPath: $dropTargetPath,
                                onCompleted: pulse
                            )
                        )
                    }
                }
                .padding(.horizontal, 3)
            }
            .scrollIndicators(.hidden)

            Spacer(minLength: 0)
        }
        .frame(height: 42)
        .padding(.horizontal, 7)
        .background(
            Color(nsColor: .controlBackgroundColor).opacity(0.8),
            in: Capsule()
        )
        .overlay {
            Capsule()
                .stroke(.white.opacity(0.34), lineWidth: 1)
        }
    }

    private var parentPath: String {
        (model.currentPath as NSString).deletingLastPathComponent
    }

    private var parentDropButton: some View {
        CompactToolButton(
            systemImage: "arrow.up",
            title: "上一级",
            disabled: !model.canGoUp
        ) {
            model.goUp()
        }
        .overlay {
            if model.canGoUp, dropTargetPath == parentPath {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(OneZipTheme.accent, lineWidth: 2)
                    .padding(-2)
            }
        }
        .scaleEffect(
            model.canGoUp && pulsingPath == parentPath ? 1.12 : 1
        )
        .animation(
            .spring(response: 0.24, dampingFraction: 0.48),
            value: pulsingPath
        )
        .onDrop(
            of: [
                UTType.fileURL.identifier,
                ArchiveDragPasteboard.type.rawValue
            ],
            delegate: BreadcrumbInternalDropDelegate(
                model: model,
                destinationPath: parentPath,
                targetedPath: $dropTargetPath,
                onCompleted: pulse
            )
        )
    }

    private func pulse(_ path: String) {
        withAnimation {
            pulsingPath = path
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) {
            if pulsingPath == path {
                withAnimation {
                    pulsingPath = nil
                }
            }
        }
    }
}

private struct BreadcrumbInternalDropDelegate: DropDelegate {
    let model: AppModel
    let destinationPath: String
    @Binding var targetedPath: String?
    let onCompleted: (String) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        guard let archive = model.archive,
              model.canEditCurrentArchive,
              !model.isBusy,
              destinationPath != model.currentPath,
              let payload = model.activeInternalDrag,
              payload.archivePath == archive.url.standardizedFileURL.path else {
            return false
        }
        guard payload.entryPaths.allSatisfy({
            destinationPath != $0
                && !destinationPath.hasPrefix($0 + "/")
        }) else {
            return false
        }
        targetedPath = destinationPath
        return true
    }

    func dropEntered(info: DropInfo) {
        if validateDrop(info: info) {
            targetedPath = destinationPath
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard validateDrop(info: info) else { return nil }
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        if targetedPath == destinationPath {
            targetedPath = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        guard validateDrop(info: info),
              let archive = model.archive,
              let payload = model.activeInternalDrag else {
            targetedPath = nil
            return false
        }
        OneZipDiagnostics.log(
            "drag",
            "breadcrumb drop destination=\(destinationPath.isEmpty ? "<root>" : destinationPath)"
        )
        model.transferArchiveEntries(
            payload.entryPaths,
            to: destinationPath,
            copy: NSEvent.modifierFlags.contains(.option),
            archive: archive,
            onSuccess: {
                OneZipDiagnostics.log(
                    "drag",
                    "breadcrumb pulse destination=\(destinationPath.isEmpty ? "<root>" : destinationPath)"
                )
                onCompleted(destinationPath)
            }
        )
        targetedPath = nil
        return true
    }
}

private struct ArchiveMoreMenu: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Menu {
            Section("排序") {
                ForEach(ArchiveSortField.allCases) { field in
                    Button {
                        model.setSort(field: field)
                    } label: {
                        Label(
                            "\(field.title)\(model.sortField == field ? (model.sortAscending ? " ↑" : " ↓") : "")",
                            systemImage: model.sortField == field ? "checkmark" : ""
                        )
                    }
                }
            }
            Divider()
            Button("打开压缩包…") {
                model.chooseArchive()
            }
            Button("创建压缩包…") {
                model.beginPackaging()
            }
            Button("添加文件到当前压缩包…") {
                model.addFilesToCurrentArchive()
            }
            .disabled(!model.canEditCurrentArchive || model.isBusy)
            Button("新建文件夹…") {
                model.createFolder()
            }
            .disabled(!model.canEditCurrentArchive || model.isBusy)
            Button("粘贴") {
                model.pasteIntoArchive()
            }
            .disabled(!model.canPasteIntoArchive)
            Divider()
            Button("剪切所选项目") {
                model.cutSelectedEntries()
            }
            .disabled(!model.canEditCurrentArchive || model.selection.isEmpty)
            Button("复制所选项目") {
                model.copySelectedEntries()
            }
            .disabled(!model.canEditCurrentArchive || model.selection.isEmpty)
            Button("重命名所选项目…") {
                model.renameSelectedEntry()
            }
            .disabled(!model.canRenameSelectedEntry)
            Button("批量重命名…") {
                model.beginBatchRename()
            }
            .disabled(
                !model.canRenameArchiveEntries
                    || model.selection.isEmpty
                    || model.isBusy
            )
            Button("删除所选项目…") {
                model.deleteSelectedEntries()
            }
            .disabled(
                !model.canEditCurrentArchive
                    || model.selection.isEmpty
                    || model.isBusy
            )
            Divider()
            Button("全部解压到…") {
                model.extractToChosenDirectory(selectionOnly: false)
            }
            Button("解压所选项目到…") {
                model.extractToChosenDirectory(selectionOnly: true)
            }
            .disabled(model.selection.isEmpty)
            Button("检查压缩包…") {
                model.checkCurrentArchive()
            }
            .disabled(model.isBusy)
            Button("重新读取") {
                if let archive = model.archive {
                    Task { await model.openArchive(archive.url) }
                }
            }
            Divider()
            Button("关闭压缩包") {
                model.closeArchive()
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 38, height: 38)
                .background(
                    Color(nsColor: .controlBackgroundColor).opacity(0.8),
                    in: Circle()
                )
                .overlay {
                    Circle()
                        .stroke(.white.opacity(0.34), lineWidth: 1)
                }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("更多")
    }
}

private struct CircleToolButton: View {
    let systemImage: String
    let title: String
    var active = false
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(active ? Color.white : Color.primary)
                .frame(width: 38, height: 38)
                .background {
                    Circle()
                        .fill(
                            active
                                ? OneZipTheme.accent
                                : Color(nsColor: .controlBackgroundColor)
                                    .opacity(0.76)
                        )
                        .overlay {
                            Circle()
                                .stroke(.white.opacity(0.3), lineWidth: 1)
                        }
                        .shadow(
                            color: .black.opacity(active ? 0.16 : 0.05),
                            radius: active ? 8 : 3,
                            y: active ? 4 : 1
                        )
                }
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.36 : 1)
        .help(title)
    }
}

private struct CompactToolButton: View {
    let systemImage: String
    let title: String
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.28 : 0.72)
        .help(title)
    }
}

private struct BrowserSearchField: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索压缩包", text: $text)
                .textFieldStyle(.plain)
                .focused(focused)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 27)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
    }
}
