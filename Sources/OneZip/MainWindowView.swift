import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MainWindowView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject private var themeAccent: ThemeAccentStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDropTargeted = false
    @State private var isWindowResizing = false
    @State private var dividerDragStartWidth: CGFloat?
    @State private var isDraggingDivider = false
    @State private var isHoveringDivider = false
    @State private var lastDividerClickTime = Date.distantPast
    @State private var inspectorWidth: CGFloat = 0
    @State private var inspectorContentWidth: CGFloat = InspectorMetrics.defaultWidth
    @State private var inspectorContentVisible = false
    @State private var inspectorMounted = false
    @State private var showInspectorCapsule = false
    @State private var isHoveringCapsule = false
    @State private var pendingAutoRestoreInspector = false
    @State private var capsuleRevealTask: Task<Void, Never>?
    @State private var collapseFinishTask: Task<Void, Never>?
    @AppStorage("appearanceMode") private var appearanceMode = AppAppearance.system.rawValue
    @AppStorage("windowAlwaysOnTop") private var windowAlwaysOnTop = false
    @AppStorage("showAuxiliaryFiles") private var showAuxiliaryFiles = false
    @AppStorage("inspectorWidth") private var storedInspectorWidth = 312.0

    var body: some View {
        let _ = showAuxiliaryFiles
        ZStack(alignment: .topLeading) {
            if model.archive == nil {
                OneZipTheme.windowBackground
                    .ignoresSafeArea()
                WelcomeView(model: model, isDropTargeted: isDropTargeted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                OneZipTheme.windowBackground
                    .ignoresSafeArea()
                GeometryReader { proxy in
                    archiveWorkspace(availableWidth: proxy.size.width)
                }
            }

            TrafficLightsView()
                .frame(width: 60, height: 14)
                .padding(.leading, 20)
                .padding(.top, 22)
        }
        .ignoresSafeArea(.container, edges: .top)
        .tint(OneZipTheme.accent)
        .environment(\.oneZipResizing, isWindowResizing)
        .background(WindowChromeConfigurator(model: model, allowsBackgroundDrag: !isHoveringDivider && !isDraggingDivider))
        .onAppear {
            WindowActions.setPinned(windowAlwaysOnTop)
        }
        .onChange(of: windowAlwaysOnTop) { _, pinned in
            WindowActions.setPinned(pinned)
        }
        .overlay {
            WindowResizeOverlay(minimumWidth: OneZipWindowMetrics.minimumWidth) { resizing in
                isWindowResizing = resizing
            }
            .ignoresSafeArea()
        }
        .overlay {
            if isDropTargeted, model.archive != nil {
                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(
                            OneZipTheme.accent,
                            style: StrokeStyle(lineWidth: 2, dash: [7, 5])
                        )
                    Label(
                        model.archive == nil
                            ? "松开以打开或创建压缩包"
                            : "松开以添加到当前压缩包",
                        systemImage: "arrow.down.doc"
                    )
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 86)
                }
                .padding(14)
                .allowsHitTesting(false)
            }
        }
        .overlay {
            if model.isPreparingPreview || model.activeDragPreparations > 0 {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(
                        model.activeDragPreparations > 0
                            ? "正在准备拖拽文件…"
                            : "正在准备预览…"
                    )
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
            }
        }
        .onDrop(
            of: [UTType.fileURL.identifier],
            delegate: ExternalFileDropDelegate(
                isTargeted: $isDropTargeted,
                isInternalDrag: { model.activeInternalDrag != nil }
            ) { providers in
                FileURLDropLoader.load(providers: providers) { urls in
                    model.handleExternalDrop(urls)
                }
            }
        )
        .sheet(item: $model.packagingDraft) { draft in
            PackagingSheet(model: model, draft: draft)
                .tint(OneZipTheme.accent)
        }
        .sheet(item: $model.batchRenameDraft) { _ in
            BatchRenameSheet(model: model)
                .tint(OneZipTheme.accent)
        }
        .sheet(item: $model.diskImageBrowser) { browser in
            DiskImageBrowserView(model: model, browser: browser) {
                model.diskImageBrowser = nil
            }
            .tint(OneZipTheme.accent)
        }
        .overlay {
            if let alert = model.alert {
                OneZipAlertOverlay(alert: alert) {
                    model.alert = nil
                }
            }
        }
        .preferredColorScheme(
            AppAppearance(rawValue: appearanceMode)?.colorScheme
        )
    }

    private func archiveWorkspace(availableWidth: CGFloat) -> some View {
        let maxInspectorWidth = min(
            InspectorMetrics.maxWidth,
            max(InspectorMetrics.minWidth, availableWidth - 560)
        )
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    BrowserChromeHeader(model: model)
                    if !model.isLoading {
                        BrowserContentHeader(model: model)
                    }
                    browserContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                inspectorArea(maxWidth: maxInspectorWidth)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .trailing) {
                if showInspectorCapsule {
                    inspectorCapsule
                        .padding(.trailing, InspectorMetrics.capsuleRightInset)
                        .transition(.offset(x: 26).combined(with: .opacity))
                }
            }

            Rectangle()
                .fill(OneZipTheme.windowDivider)
                .frame(height: 1)

            BrowserChromeFooter(model: model)
                .frame(height: 58)
        }
        .background(OneZipTheme.windowBackground)
        .onAppear {
            applyInspectorWidthRule(availableWidth)
            syncInspectorState(maxWidth: maxInspectorWidth)
        }
        .onChange(of: availableWidth) { _, newWidth in
            applyInspectorWidthRule(newWidth)
        }
        .onChange(of: model.isInspectorVisible) { _, visible in
            guard !isDraggingDivider else { return }
            if visible {
                let preserveStoredWidth = pendingAutoRestoreInspector
                pendingAutoRestoreInspector = false
                expandInspector(maxWidth: maxInspectorWidth, preserveStoredWidth: preserveStoredWidth)
            } else {
                pendingAutoRestoreInspector = false
                collapseInspector()
            }
        }
        .onChange(of: maxInspectorWidth) { _, newMax in
            clampInspectorWidth(to: newMax)
        }
        .onDisappear {
            cancelInspectorTasks()
        }
    }

    private func inspectorArea(maxWidth: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            if inspectorMounted {
                ArchiveInspectorView(model: model)
                    .frame(width: inspectorContentWidth)
                    .opacity(inspectorContentVisible ? 1 : 0)
                    .offset(x: inspectorContentVisible ? 0 : 24)
            }
        }
        .frame(width: inspectorWidth, alignment: .leading)
        .frame(maxHeight: .infinity)
        .clipped()
        .overlay(alignment: .leading) {
            if inspectorMounted || isDraggingDivider {
                inspectorResizeHandle(maxWidth: maxWidth)
                    .offset(x: -InspectorMetrics.dividerHandleLeadingInset)
            }
        }
    }

    private var inspectorCapsule: some View {
        let width = isHoveringCapsule
            ? InspectorMetrics.capsuleHoverWidth
            : InspectorMetrics.capsuleSize.width
        return Button {
            model.requestInspectorVisibility(true)
        } label: {
            Image(systemName: "chevron.left")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(OneZipTheme.accent)
                .offset(x: isHoveringCapsule ? -2 : 0)
                .frame(
                    width: width,
                    height: InspectorMetrics.capsuleSize.height
                )
                .background {
                    Capsule(style: .continuous)
                        .fill(
                            OneZipTheme.accent.opacity(
                                isHoveringCapsule ? 0.24 : 0.13
                            )
                        )
                }
                .overlay {
                    Capsule(style: .continuous)
                        .stroke(OneZipTheme.accent.opacity(0.30), lineWidth: 1)
                }
                .shadow(color: Color.black.opacity(0.10), radius: 3, x: 0, y: 1)
                .contentShape(Capsule(style: .continuous))
                .animation(.easeOut(duration: 0.2), value: isHoveringCapsule)
        }
        .buttonStyle(InspectorCapsuleButtonStyle())
        .onHover { hovering in
            isHoveringCapsule = hovering
        }
        .help("显示详情")
        .accessibilityLabel(Text("显示详情"))
    }

    private func inspectorResizeHandle(maxWidth: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            Rectangle()
                .fill(OneZipTheme.accent)
                .frame(width: 2)
                .padding(.leading, InspectorMetrics.dividerLineInset)
                .opacity(isDraggingDivider ? 1 : (isHoveringDivider ? 0.55 : 0))
                .animation(.easeOut(duration: 0.15), value: isHoveringDivider)
                .frame(maxHeight: .infinity)
        }
        .frame(width: InspectorMetrics.dividerHandleWidth, alignment: .leading)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHoveringDivider = hovering
            // 拖动过程中即使光标离开把手，也不能把窗口背景拖动重新打开，否则拖动会变成搬窗口。
            setDividerWindowMovable(!hovering && !isDraggingDivider)
            if hovering {
                NSCursor.resizeLeftRight.set()
            } else if !isDraggingDivider {
                NSCursor.arrow.set()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    handleDividerDragChanged(
                        translation: value.translation.width,
                        maxWidth: maxWidth
                    )
                }
                .onEnded { value in
                    handleDividerDragEnded(
                        translation: value.translation.width,
                        maxWidth: maxWidth
                    )
                }
        )
        .help("拖动调整详情面板宽度；松手低于 120 可收起；双击恢复 312")
        .onDisappear {
            setDividerWindowMovable(true)
            if isHoveringDivider {
                isHoveringDivider = false
                NSCursor.arrow.set()
            }
        }
    }

    private func handleDividerDragChanged(
        translation: CGFloat,
        maxWidth: CGFloat
    ) {
        if dividerDragStartWidth == nil {
            cancelInspectorTasks()
            dividerDragStartWidth = inspectorWidth
            isDraggingDivider = true
            setDividerWindowMovable(false)
            NSCursor.resizeLeftRight.set()
            if !model.isInspectorVisible {
                model.isInspectorVisible = true
            }
        }
        guard let startWidth = dividerDragStartWidth else { return }
        let rawWidth = startWidth - translation
        let clamped = min(max(rawWidth, 0), maxWidth)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            inspectorMounted = true
            inspectorWidth = clamped
            inspectorContentWidth = max(clamped, InspectorMetrics.minWidth)
            inspectorContentVisible = true
            showInspectorCapsule = false
        }
    }

    private func handleDividerDragEnded(
        translation: CGFloat,
        maxWidth: CGFloat
    ) {
        guard let startWidth = dividerDragStartWidth else {
            isDraggingDivider = false
            return
        }
        dividerDragStartWidth = nil
        isDraggingDivider = false
        setDividerWindowMovable(!isHoveringDivider)
        if isHoveringDivider {
            NSCursor.resizeLeftRight.set()
        } else {
            NSCursor.arrow.set()
        }

        let width = inspectorWidth

        if abs(translation) < 3 {
            let now = Date()
            if now.timeIntervalSince(lastDividerClickTime)
                <= NSEvent.doubleClickInterval {
                lastDividerClickTime = .distantPast
                resetInspectorWidth(maxWidth: maxWidth)
                return
            }
            lastDividerClickTime = now
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                inspectorWidth = startWidth
                inspectorContentWidth = max(
                    startWidth,
                    InspectorMetrics.minWidth
                )
            }
            return
        }
        lastDividerClickTime = .distantPast

        if width < InspectorMetrics.collapseThreshold {
            model.isInspectorVisible = false
        } else if width < InspectorMetrics.minWidth {
            let target = min(InspectorMetrics.minWidth, maxWidth)
            storedInspectorWidth = Double(target)
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                inspectorContentWidth = target
            }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                inspectorWidth = target
            }
        } else {
            storedInspectorWidth = Double(
                min(max(width, InspectorMetrics.minWidth), maxWidth)
            )
        }
    }

    private func resetInspectorWidth(maxWidth: CGFloat) {
        guard model.isInspectorVisible else { return }
        let target = min(InspectorMetrics.defaultWidth, maxWidth)
        storedInspectorWidth = Double(target)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            inspectorContentWidth = target
        }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
            inspectorWidth = target
        }
    }

    private func syncInspectorState(maxWidth: CGFloat) {
        cancelInspectorTasks()
        let clampedStored = min(
            max(CGFloat(storedInspectorWidth), InspectorMetrics.minWidth),
            maxWidth
        )
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if model.isInspectorVisible {
                inspectorMounted = true
                inspectorContentWidth = clampedStored
                inspectorContentVisible = true
                inspectorWidth = clampedStored
                showInspectorCapsule = false
            } else {
                inspectorMounted = false
                inspectorContentWidth = clampedStored
                inspectorContentVisible = false
                inspectorWidth = 0
                showInspectorCapsule = true
            }
        }
    }

    private func clampInspectorWidth(to maxWidth: CGFloat) {
        guard inspectorMounted, !isDraggingDivider,
              model.isInspectorVisible else { return }
        let clamped = min(inspectorWidth, maxWidth)
        guard abs(clamped - inspectorWidth) > 0.5 else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            inspectorWidth = clamped
            inspectorContentWidth = clamped
        }
    }

    private func collapseInspector() {
        cancelInspectorTasks()
        isHoveringDivider = false
        setDividerWindowMovable(true)
        NSCursor.arrow.set()
        guard inspectorMounted else {
            revealInspectorCapsule()
            return
        }
        let layoutWidth = max(inspectorWidth, InspectorMetrics.minWidth)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            inspectorContentWidth = layoutWidth
        }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            inspectorContentVisible = false
        }
        withAnimation(
            reduceMotion
                ? nil
                : .timingCurve(0.32, 0.72, 0, 1, duration: 0.36)
        ) {
            inspectorWidth = 0
        }
        if reduceMotion {
            inspectorMounted = false
            revealInspectorCapsule()
            return
        }
        collapseFinishTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, !model.isInspectorVisible else { return }
            inspectorMounted = false
        }
        revealInspectorCapsule()
    }

    private func revealInspectorCapsule() {
        capsuleRevealTask?.cancel()
        capsuleRevealTask = nil
        guard !reduceMotion else {
            showInspectorCapsule = true
            return
        }
        capsuleRevealTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard !Task.isCancelled, !model.isInspectorVisible else { return }
            withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) {
                showInspectorCapsule = true
            }
        }
    }

    /// 窗口宽度 ≤720 自动收起详情，≥740 时按用户原偏好自动恢复（不改写偏好与用户保存的宽度）。
    private func applyInspectorWidthRule(_ width: CGFloat) {
        if width <= OneZipWindowMetrics.inspectorAutoHideWidth {
            if model.isInspectorVisible {
                model.setInspectorAutoVisible(false)
            }
        } else if width >= OneZipWindowMetrics.inspectorAutoRestoreWidth,
                  !model.isInspectorVisible,
                  model.inspectorPreferredVisible {
            pendingAutoRestoreInspector = true
            model.setInspectorAutoVisible(true)
        }
    }

    private func expandInspector(maxWidth: CGFloat, preserveStoredWidth: Bool = false) {
        cancelInspectorTasks()
        isHoveringDivider = false
        setDividerWindowMovable(true)
        NSCursor.arrow.set()
        let target: CGFloat
        if preserveStoredWidth {
            target = min(
                max(CGFloat(storedInspectorWidth), InspectorMetrics.minWidth),
                maxWidth
            )
        } else {
            target = min(InspectorMetrics.defaultWidth, maxWidth)
            storedInspectorWidth = Double(target)
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            inspectorMounted = true
            inspectorContentWidth = target
        }
        guard !reduceMotion else {
            inspectorContentVisible = true
            inspectorWidth = target
            showInspectorCapsule = false
            return
        }
        inspectorContentVisible = false
        withAnimation(.easeOut(duration: 0.14)) {
            showInspectorCapsule = false
        }
        withAnimation(.timingCurve(0.32, 0.72, 0, 1, duration: 0.36)) {
            inspectorWidth = target
        }
        withAnimation(.easeOut(duration: 0.26).delay(0.08)) {
            inspectorContentVisible = true
        }
    }

    private func cancelInspectorTasks() {
        capsuleRevealTask?.cancel()
        capsuleRevealTask = nil
        collapseFinishTask?.cancel()
        collapseFinishTask = nil
    }

    private func setDividerWindowMovable(_ movable: Bool) {
        WindowBackgroundDragLock.isLocked = !movable
        let window = model.hostWindow ?? NSApp.keyWindow
        guard window?.isMovableByWindowBackground != movable else { return }
        window?.isMovableByWindowBackground = movable
    }

    @ViewBuilder
    private var browserContent: some View {
        if model.isLoading {
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                Text("正在读取压缩包…")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ZStack(alignment: .topLeading) {
                switch model.viewMode {
                case .list:
                    ArchiveTableView(model: model)
                case .icons:
                    ArchiveCollectionBrowser(model: model)
                case .columns:
                    ArchiveColumnsView(model: model)
                        .padding(.top, 10)
                }

                if model.visibleEntries.isEmpty, model.viewMode != .columns {
                    EmptyArchiveView(searching: model.searchActive)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct BrowserContentHeader: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let summary: ArchiveItemSummary = model.viewMode == .columns
            ? model.columnViewSummary
            : model.currentDirectorySummary
        let canExpand = model.hasExpandableListFolders
        let allExpanded = model.areAllListFoldersExpanded
        HStack(spacing: 10) {
            Text(summary.localizedText)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(OneZipTheme.textPrimary)
                .lineLimit(1)

            Spacer(minLength: 12)

            if model.viewMode == .list {
                Button {
                    model.toggleAllListFolders()
                } label: {
                    headerButtonLabel(allExpanded ? "全部收起" : "全部展开")
                }
                .buttonStyle(.plain)
                .disabled(!canExpand)
                .opacity(canExpand ? 1 : 0.45)
                .help(allExpanded ? "全部收起" : "全部展开")
                .accessibilityLabel(Text(allExpanded ? "全部收起" : "全部展开"))
            }

            if model.viewMode != .columns {
                BrowserSortMenuButton(model: model)
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 42)
    }

    private func headerButtonLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(OneZipTheme.textPrimary)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(
                OneZipTheme.secondaryButtonBackground,
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(OneZipTheme.controlBorder, lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

private struct BrowserSortMenuButton: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Menu {
            ForEach(ArchiveSortField.allCases) { field in
                Button {
                    model.setSort(field: field)
                } label: {
                    Text(
                        "\(field.title)\(model.sortField == field ? (model.sortAscending ? " ↑" : " ↓") : "")"
                    )
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text("\(model.sortField.title) \(model.sortAscending ? "↑" : "↓")")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(OneZipTheme.textPrimary)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(OneZipTheme.textSecondary)
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(
                OneZipTheme.secondaryButtonBackground,
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(OneZipTheme.controlBorder, lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("排序")
        .accessibilityLabel(Text("排序"))
    }
}

private struct ExternalFileDropDelegate: DropDelegate {
    @Binding var isTargeted: Bool
    let isInternalDrag: () -> Bool
    let handle: ([NSItemProvider]) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        guard !isInternalDrag() else { return false }
        let providers = info.itemProviders(for: [UTType.fileURL])
        return !providers.isEmpty
    }

    func dropEntered(info: DropInfo) {
        isTargeted = validateDrop(info: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard validateDrop(info: info) else { return nil }
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func performDrop(info: DropInfo) -> Bool {
        guard validateDrop(info: info) else { return false }
        isTargeted = false
        handle(info.itemProviders(for: [UTType.fileURL.identifier]))
        return true
    }
}

private enum InspectorMetrics {
    static let defaultWidth: CGFloat = 312
    static let minWidth: CGFloat = 240
    static let maxWidth: CGFloat = 420
    static let collapseThreshold: CGFloat = 120
    /// 拖动热区 16pt：分隔线往左 4pt、往右 12pt（面板自身有 12pt 左内边距，右侧热区落在留白里）。
    static let dividerHandleWidth: CGFloat = 16
    static let dividerHandleLeadingInset: CGFloat = 4
    /// 热区左缘到 2px 悬停/拖动线的距离（线以分隔线为中心：4 - 1 = 3）。
    static let dividerLineInset: CGFloat = 3
    static let capsuleSize = CGSize(width: 16, height: 64)
    static let capsuleHoverWidth: CGFloat = 22
    static let capsuleRightInset: CGFloat = 4
}

private struct InspectorCapsuleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay {
                if configuration.isPressed {
                    Capsule(style: .continuous)
                        .fill(Color.black.opacity(0.08))
                        .allowsHitTesting(false)
                }
            }
    }
}

/// 拖动分隔线期间锁住“窗口背景可拖动”，避免界面刷新又把窗口拖拽打开。
@MainActor
enum WindowBackgroundDragLock {
    static var isLocked = false
}

private struct WindowChromeConfigurator: NSViewRepresentable {
    @ObservedObject var model: AppModel
    var allowsBackgroundDrag: Bool = true

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            configure(view.window, allowsBackgroundDrag: allowsBackgroundDrag)
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            configure(view.window, allowsBackgroundDrag: allowsBackgroundDrag)
        }
    }

    private func configure(_ window: NSWindow?, allowsBackgroundDrag: Bool) {
        guard let window else { return }
        if window.identifier?.rawValue != "OneZip.ArchiveWindow" {
            window.identifier = NSUserInterfaceItemIdentifier("OneZip.MainWindow")
        }
        if let contentView = window.contentView,
           contentView.nextResponder !== QuickLookCoordinator.shared {
            QuickLookCoordinator.shared.nextResponder = contentView.nextResponder
            contentView.nextResponder = QuickLookCoordinator.shared
        }
        window.isOpaque = false
        window.backgroundColor = .clear
        if let contentView = window.contentView {
            contentView.wantsLayer = true
            contentView.layer?.cornerCurve = .continuous
            contentView.layer?.cornerRadius = 24
            contentView.layer?.masksToBounds = true
            // 系统标题栏/窗口底板也要一起裁切，避免内容圆角外露出直角底板。
            if let frameView = contentView.superview {
                frameView.wantsLayer = true
                frameView.layer?.cornerCurve = .continuous
                frameView.layer?.cornerRadius = 24
                frameView.layer?.masksToBounds = true
            }
        }
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.styleMask.insert([
            .titled,
            .closable,
            .miniaturizable,
            .resizable,
            .fullSizeContentView
        ])
        window.standardWindowButton(.closeButton)?.isHidden = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        if !WindowBackgroundDragLock.isLocked {
            window.isMovableByWindowBackground = allowsBackgroundDrag
        }
        window.collectionBehavior.insert(.fullScreenPrimary)
        let minWidth = OneZipWindowMetrics.minimumWidth
        let minHeight = OneZipWindowMetrics.minimumHeight
        window.contentMinSize = NSSize(width: minWidth, height: minHeight)
        window.minSize = NSSize(
            width: minWidth,
            height: max(window.minSize.height, minHeight)
        )
        window.preservesContentDuringLiveResize = true
        window.tabbingMode = .disallowed
        window.isRestorable = false
        switch AppAppearance(rawValue: UserDefaults.standard.string(forKey: "appearanceMode") ?? "") ?? .system {
        case .light:
            window.appearance = NSAppearance(named: .aqua)
        case .dark:
            window.appearance = NSAppearance(named: .darkAqua)
        case .system:
            window.appearance = nil
        }
        window.hasShadow = true
        window.invalidateShadow()
        WindowRegistry.shared.register(window: window, model: model)
    }
}

enum FileURLDropLoader {
    static func load(
        providers: [NSItemProvider],
        completion: @escaping ([URL]) -> Void
    ) {
        let lock = NSLock()
        var urls: [URL] = []
        let group = DispatchGroup()

        for provider in providers
            where provider.hasItemConformingToTypeIdentifier(
                UTType.fileURL.identifier
            ) {
            group.enter()
            provider.loadItem(
                forTypeIdentifier: UTType.fileURL.identifier
            ) { item, _ in
                defer { group.leave() }
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let value = item as? URL {
                    url = value
                } else {
                    url = nil
                }
                if let url {
                    lock.lock()
                    urls.append(url)
                    lock.unlock()
                }
            }
        }

        group.notify(queue: .main) {
            lock.lock()
            let result = urls
            lock.unlock()
            completion(result)
        }
    }
}
