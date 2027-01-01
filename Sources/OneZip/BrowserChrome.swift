import AppKit
import OneZipCore
import SwiftUI
import UniformTypeIdentifiers

struct BrowserChromeHeader: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject private var themeAccent: ThemeAccentStore
    @Environment(\.openSettings) private var openSettings
    @State private var showSearch = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            toolbarRow
                .frame(height: 58)
                .padding(.leading, 92)
                .padding(.trailing, 12)

            BreadcrumbBar(
                model: model,
                showSearch: $showSearch,
                searchFocused: $searchFocused
            )
            .frame(height: 44)
            .padding(.horizontal, 16)
        }
        .background(OneZipTheme.windowBackground)
        .onChange(of: showSearch) { _, showing in
            if !showing, !model.searchText.isEmpty {
                model.searchText = ""
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .oneZipFocusSearch)) { _ in
            showSearch = true
            DispatchQueue.main.async { searchFocused = true }
        }
    }

    private var archiveTitle: String {
        if model.isDraftArchive { return "待创建压缩包" }
        return model.archive?.url.lastPathComponent ?? model.currentDisplayName
    }

    private var toolbarRow: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Text(archiveTitle)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(OneZipTheme.accentText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .overlay {
                        if let url = model.commandDraggableArchiveURL {
                            CommandArchiveDragOverlay(fileURL: url)
                        }
                    }

                if model.archive?.isEncrypted == true {
                    Button {
                        model.unlockCurrentArchive()
                    } label: {
                        Image(systemName: model.isCurrentArchiveLocked ? "lock.fill" : "lock.open.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(model.isCurrentArchiveLocked ? .orange : .green)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(model.isCurrentArchiveLocked ? "点击输入密码解锁" : "已解锁")
                }
                if model.isDraftArchive {
                    Text("待创建")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(OneZipTheme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(OneZipTheme.accent.opacity(0.12), in: Capsule())
                        .help(model.archiveEditStatusDetail)
                }

                Button {
                    model.renameCurrentArchive()
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(OneZipTheme.disabledText)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.archive == nil || model.isDraftArchive || model.isBusy)
                .opacity((model.archive == nil || model.isDraftArchive || model.isBusy) ? 0.35 : 1)
                .help("重命名压缩包")
            }
            .layoutPriority(1)

            Spacer(minLength: 12)

            HStack(spacing: 2) {
                ForEach(BrowserViewMode.allCases) { mode in
                    Button {
                        model.viewMode = mode
                    } label: {
                        Image(systemName: mode.systemImage)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(
                                model.viewMode == mode ? Color.white : OneZipTheme.textMuted
                            )
                            .frame(width: 32, height: 30)
                            .background {
                                if model.viewMode == mode {
                                    Circle().fill(OneZipTheme.accent)
                                }
                            }
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(mode.title)
                    .accessibilityLabel(mode.title)
                }
            }
            .padding(2)
            .background(OneZipTheme.windowBackground, in: Capsule())
            .overlay {
                Capsule().stroke(OneZipTheme.controlBorder, lineWidth: 1)
            }
            .layoutPriority(1)

            HStack(spacing: 10) {
                if !model.selection.isEmpty {
                    CircleToolButton(
                        systemImage: "trash",
                        title: "删除所选项目",
                        disabled: !model.canEditCurrentArchive || model.isBusy
                    ) {
                        model.deleteSelectedEntries()
                    }

                    CircleToolButton(
                        systemImage: "arrow.down.to.line",
                        title: "解压所选到指定位置…",
                        disabled: model.isBusy
                    ) {
                        model.extractToChosenDirectory(selectionOnly: true)
                    }
                }

                CircleToolButton(
                    systemImage: "magnifyingglass",
                    title: "搜索",
                    active: showSearch
                ) {
                    toggleSearch()
                }

                CircleToolButton(
                    systemImage: "gearshape",
                    title: "设置"
                ) {
                    openSettings()
                }
            }
            .layoutPriority(1)
        }
    }

    private func toggleSearch() {
        if showSearch {
            showSearch = false
        } else {
            showSearch = true
            DispatchQueue.main.async { searchFocused = true }
        }
    }
}

private struct BreadcrumbBar: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject private var themeAccent: ThemeAccentStore
    @Binding var showSearch: Bool
    var searchFocused: FocusState<Bool>.Binding
    @State private var dropTargetPath: String?
    @State private var pulsingPath: String?

    var body: some View {
        Group {
            if showSearch {
                searchBar
            } else {
                navigationBar
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 44)
        .background(OneZipTheme.windowBackground, in: Capsule())
        .overlay {
            Capsule()
                .stroke(OneZipTheme.pathBorder, lineWidth: 1)
        }
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(OneZipTheme.textSecondary)
            BrowserSearchField(text: $model.searchText, focused: searchFocused)
                .disabled(model.isIndexing)
            if model.isIndexing {
                ProgressView()
                    .controlSize(.small)
            }
            if !model.searchText.isEmpty {
                Button {
                    model.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(OneZipTheme.disabledNavigation)
                }
                .buttonStyle(.plain)
                .help("清除搜索")
            }
            Button("取消") {
                showSearch = false
            }
            .buttonStyle(.plain)
            .font(.system(size: 14))
            .foregroundStyle(OneZipTheme.textSecondary)
        }
        .onAppear {
            DispatchQueue.main.async { searchFocused.wrappedValue = true }
        }
    }

    private var navigationBar: some View {
        HStack(spacing: 8) {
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

            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(
                        Array(model.breadcrumbSegments.enumerated()),
                        id: \.offset
                    ) { index, item in
                        if index > 0 {
                            Text("›")
                                .font(.system(size: 14))
                                .foregroundStyle(Color(hex: 0xA1A1A6))
                                .padding(.horizontal, 4)
                        }
                        let isCurrent = index == model.breadcrumbSegments.count - 1
                        Button {
                            model.navigate(to: item.path)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: index == 0 ? "archivebox" : "folder")
                                    .font(.system(size: 13, weight: .regular))
                                Text(item.title)
                                    .font(.system(size: 14, weight: isCurrent ? .medium : .regular))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(
                                isCurrent ? OneZipTheme.textPrimary : OneZipTheme.textMuted
                            )
                            .padding(.horizontal, isCurrent ? 12 : 6)
                            .padding(.vertical, 5)
                            .background(
                                isCurrent ? OneZipTheme.breadcrumbPill : Color.clear,
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                        .overlay {
                            if dropTargetPath == item.path {
                                Capsule()
                                    .stroke(OneZipTheme.accent, lineWidth: 2)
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
                .padding(.horizontal, 2)
            }
            .scrollIndicators(.hidden)

            Spacer(minLength: 0)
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
            Button("新建待创建压缩包…") {
                model.beginNewDraftArchive()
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
    @EnvironmentObject private var themeAccent: ThemeAccentStore
    let systemImage: String
    let title: String
    var active = false
    var tint: Color?
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(active ? Color.white : (tint ?? OneZipTheme.textMuted))
                .frame(width: 36, height: 36)
                .background {
                    Circle()
                        .fill(active ? OneZipTheme.accent : OneZipTheme.windowBackground)
                        .overlay {
                            Circle()
                                .stroke(
                                    active ? Color.clear : OneZipTheme.controlBorder,
                                    lineWidth: 1
                                )
                        }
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
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(
                    disabled ? OneZipTheme.disabledNavigation : OneZipTheme.textMuted
                )
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .disabled(disabled)
        .help(title)
    }
}

private struct BrowserSearchField: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding

    var body: some View {
        TextField("搜索压缩包", text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 14))
            .foregroundStyle(OneZipTheme.textPrimary)
            .focused(focused)
    }
}
