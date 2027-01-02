import AppKit
import OneZipCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 呈现状态与窗口控制器

@MainActor
final class MiniPresentationState: ObservableObject {
    @Published var isPinned = true
}

private final class MiniPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class MiniWindowController: NSObject, NSWindowDelegate {
    static let shared = MiniWindowController()

    private final class Entry {
        let model: AppModel
        let panel: MiniPanel
        let state: MiniPresentationState
        init(model: AppModel, panel: MiniPanel, state: MiniPresentationState) {
            self.model = model
            self.panel = panel
            self.state = state
        }
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    private var order: [ObjectIdentifier] = []
    private var escapeMonitor: Any?

    override init() {
        super.init()
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.interceptEscape(event)
        }
    }

    private func interceptEscape(_ event: NSEvent) -> NSEvent? {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard event.keyCode == 53, mods.isEmpty else { return event }
        let targetPanel = (event.window as? MiniPanel) ?? (NSApp.keyWindow as? MiniPanel)
        guard let panel = targetPanel,
              panel.attachedSheet == nil,
              !(panel.firstResponder is NSTextView),
              let entry = entries.values.first(where: { $0.panel === panel }),
              entry.model.alert == nil,
              let browser = Self.collectionView(in: panel.contentView) else {
            return event
        }
        browser.handleEscape()
        return nil
    }

    private static func collectionView(in view: NSView?) -> MiniCollectionNSView? {
        guard let view else { return nil }
        if let browser = view as? MiniCollectionNSView { return browser }
        for subview in view.subviews {
            if let found = collectionView(in: subview) { return found }
        }
        return nil
    }

    var allModels: [AppModel] {
        order.compactMap { entries[$0]?.model }
    }

    func modelShowing(archivePath: String) -> AppModel? {
        let normalized = URL(fileURLWithPath: archivePath).standardizedFileURL.path
        return allModels.first {
            $0.archive?.url.standardizedFileURL.path == normalized
        }
    }

    @discardableResult
    func show(
        for model: AppModel,
        near point: NSPoint? = nil,
        activate: Bool = true
    ) -> MiniPresentationState {
        let key = ObjectIdentifier(model)
        if let existing = entries[key] {
            if let point {
                position(panel: existing.panel, near: point)
            }
            existing.panel.makeKeyAndOrderFront(nil)
            if activate {
                NSApp.activate(ignoringOtherApps: true)
            }
            return existing.state
        }
        let state = MiniPresentationState()
        state.isPinned = UserDefaults.standard.object(forKey: "miniPinned") as? Bool ?? true
        let panel = MiniPanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 430),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.level = state.isPinned ? .floating : .normal
        panel.identifier = NSUserInterfaceItemIdentifier("OneZip.MiniWindow")
        panel.animationBehavior = .utilityWindow
        let hosting = NSHostingView(
            rootView: MiniRootView(
                model: model,
                presentation: state,
                controller: self
            )
            .environmentObject(ThemeAccentStore.shared)
        )
        hosting.frame = NSRect(x: 0, y: 0, width: 440, height: 430)
        hosting.wantsLayer = true
        hosting.layer?.cornerCurve = .continuous
        hosting.layer?.cornerRadius = 18
        hosting.layer?.masksToBounds = true
        panel.contentView = hosting
        panel.delegate = self
        entries[key] = Entry(model: model, panel: panel, state: state)
        order.append(key)
        position(panel: panel, near: point)
        panel.acceptsMouseMovedEvents = true
        panel.makeKeyAndOrderFront(nil)
        if activate {
            NSApp.activate(ignoringOtherApps: true)
        }
        return state
    }

    @discardableResult
    func open(url: URL, near point: NSPoint? = nil) -> AppModel {
        if let full = WindowRegistry.shared.modelShowing(
            archivePath: url.standardizedFileURL.path
        ) {
            ArchiveWindowManager.shared.focus(full)
            full.alert = AppAlert(
                title: "已在另一个窗口打开",
                message: "“\(url.lastPathComponent)”已在另一个窗口中打开。"
            )
            return full
        }
        if let existing = modelShowing(archivePath: url.standardizedFileURL.path) {
            focus(
                model: existing,
                alert: AppAlert(
                    title: "已在 Mini 窗口打开",
                    message: "“\(url.lastPathComponent)”已在另一个 Mini 窗口中打开。"
                )
            )
            return existing
        }
        let model = AppModel()
        show(for: model, near: point)
        Task { @MainActor in
            await model.openArchive(url)
            guard model.archive == nil else { return }
            // 新开的 Mini 窗口还没展示任何内容就打开失败时，不在空白窗口上叠错误框。
            let pendingAlert = model.alert
            close(model: model)
            if let pendingAlert {
                let target = WindowRegistry.shared.currentModel
                target.alert = pendingAlert
                target.hostWindow?.makeKeyAndOrderFront(nil)
            }
        }
        return model
    }

    func focus(model: AppModel, alert: AppAlert? = nil) {
        guard let entry = entries[ObjectIdentifier(model)] else { return }
        if let alert {
            model.alert = alert
        }
        NSApp.activate(ignoringOtherApps: true)
        entry.panel.makeKeyAndOrderFront(nil)
    }

    func setPinned(_ pinned: Bool, for model: AppModel) {
        guard let entry = entries[ObjectIdentifier(model)] else { return }
        entry.state.isPinned = pinned
        entry.panel.level = pinned ? .floating : .normal
        UserDefaults.standard.set(pinned, forKey: "miniPinned")
    }

    func togglePin(for model: AppModel) {
        guard let entry = entries[ObjectIdentifier(model)] else { return }
        setPinned(!entry.state.isPinned, for: model)
    }

    func close(model: AppModel) {
        guard let entry = entries[ObjectIdentifier(model)] else { return }
        let key = ObjectIdentifier(model)
        entries.removeValue(forKey: key)
        order.removeAll { $0 == key }
        entry.panel.delegate = nil
        entry.panel.orderOut(nil)
        if model.hostWindow == nil {
            model.prepareForWindowClose()
            model.cleanupTemporaryFiles()
        }
    }

    func closeAll() {
        for model in allModels {
            close(model: model)
        }
    }

    /// B4：切到完整工作区并保留浏览位置/选择/前进后退；有任务时阻止。
    func switchToFullWorkspace(for model: AppModel) {
        guard let entry = entries[ObjectIdentifier(model)] else { return }
        if model.isBusy {
            model.alert = AppAlert(
                title: "有任务正在进行",
                message: "请等待当前任务完成后再切换到完整工作区。"
            )
            return
        }
        if model.packagingDraft != nil || model.batchRenameDraft != nil {
            let alert = NSAlert()
            alert.messageText = "有尚未保存的内容"
            alert.informativeText = "切换前可以保存并继续，或放弃未保存内容。"
            alert.addButton(withTitle: "保存并切换")
            alert.addButton(withTitle: "放弃并切换")
            alert.addButton(withTitle: "取消")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                break
            case .alertSecondButtonReturn:
                model.packagingDraft = nil
                model.batchRenameDraft = nil
            default:
                return
            }
        }
        let panelFrame = entry.panel.frame
        let key = ObjectIdentifier(model)
        if let host = model.hostWindow, host.isVisible {
            entries.removeValue(forKey: key)
            order.removeAll { $0 == key }
            entry.panel.delegate = nil
            entry.panel.orderOut(nil)
            NSApp.activate(ignoringOtherApps: true)
            WindowRegistry.shared.activate(model)
            host.makeKeyAndOrderFront(nil)
            return
        }
        // 先把模型挂到新的完整窗口，再关闭 Mini，避免模型与临时文件被提前清理。
        ArchiveWindowManager.shared.openFullWindow(for: model, near: panelFrame)
        entries.removeValue(forKey: key)
        order.removeAll { $0 == key }
        entry.panel.delegate = nil
        entry.panel.orderOut(nil)
    }

    private func position(panel: NSPanel, near point: NSPoint?) {
        let size = panel.frame.size == .zero
            ? NSSize(width: 440, height: 430)
            : panel.frame.size
        let screen: NSScreen?
        if let point {
            screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        } else {
            screen = NSScreen.main
        }
        guard let visible = screen?.visibleFrame else { return }
        var origin: NSPoint
        if let point {
            origin = NSPoint(
                x: point.x + 14,
                y: point.y - size.height - 14
            )
        } else {
            // B15：首次在屏幕底部打开并居中，不越出可见区域。
            origin = NSPoint(
                x: visible.midX - size.width / 2,
                y: visible.minY + 24
            )
        }
        origin.x = min(
            max(origin.x, visible.minX + 8),
            visible.maxX - size.width - 8
        )
        origin.y = min(
            max(origin.y, visible.minY + 8),
            visible.maxY - size.height - 8
        )
        panel.setFrameOrigin(origin)
    }
}

// MARK: - Mini 根视图

struct MiniRootView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var presentation: MiniPresentationState
    let controller: MiniWindowController
    @EnvironmentObject private var themeAccent: ThemeAccentStore

    @AppStorage("miniColoredControls") private var coloredControls = false
    @AppStorage("miniMaterial") private var miniMaterial = "classic"
    @AppStorage("miniChromeLayout") private var layoutRaw = "title,brand"
    @AppStorage("appearanceMode") private var appearanceMode = AppAppearance.system.rawValue

    @State private var viewMode: BrowserViewMode
    @State private var hoveredName: String?
    @State private var showAlternates = false

    init(
        model: AppModel,
        presentation: MiniPresentationState,
        controller: MiniWindowController
    ) {
        self.model = model
        self.presentation = presentation
        self.controller = controller
        let raw = UserDefaults.standard.string(forKey: "miniDefaultView") ?? ""
        let initial = BrowserViewMode(rawValue: raw) ?? .list
        _viewMode = State(initialValue: initial == .icons ? .icons : .list)
    }

    private var orderedSlots: [String] {
        if layoutRaw == "brand,title,controls" {
            return ["title", "brand"]
        }
        let valid = layoutRaw.split(separator: ",").map(String.init)
            .filter { ["brand", "title"].contains($0) }
        var result: [String] = []
        for slot in valid where !result.contains(slot) {
            result.append(slot)
        }
        for slot in ["title", "brand"] where !result.contains(slot) {
            result.append(slot)
        }
        return result
    }

    var body: some View {
        ZStack {
            OneZipTheme.cardBackground
                .opacity(miniMaterial == "classic" ? 0.88 : 0.0)
            MiniMaterialBackground(material: miniMaterial)
            VStack(spacing: 0) {
                header
                miniPathBar
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 1)
                if model.archive == nil {
                    VStack(spacing: 10) {
                        if model.isLoading {
                            ProgressView()
                                .controlSize(.large)
                            Text("正在读取压缩包…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ContentUnavailableView(
                                "未打开压缩包",
                                systemImage: "archivebox",
                                description: Text("把压缩包拖到窗口里，或从完整工作区打开。")
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.visibleEntries.isEmpty && !model.isLoading {
                    ContentUnavailableView(
                        model.searchActive ? "没有搜索结果" : "此文件夹为空",
                        systemImage: model.searchActive ? "magnifyingglass" : "folder"
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ZStack(alignment: .bottom) {
                        MiniBrowserRepresentable(
                            model: model,
                            viewMode: viewMode
                        ) { name in
                            hoveredName = name
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        if let hoveredName {
                            HStack(spacing: 6) {
                                Text(hoveredName)
                                    .font(.system(size: 10, weight: .medium))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Label("空格 预览", systemImage: "eye")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.regularMaterial, in: Capsule())
                            .padding(.bottom, 8)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                miniFlowBar
            }
        }
        .frame(width: 440, height: 430)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(OneZipTheme.cardBorder, lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.12), radius: 16, y: 8)
        .preferredColorScheme(
            AppAppearance(rawValue: appearanceMode)?.colorScheme
        )
        .onChange(of: presentation.isPinned) { _, pinned in
            controller.setPinned(pinned, for: model)
        }
        .overlay {
            if let alert = model.alert {
                OneZipAlertOverlay(alert: alert) {
                    model.alert = nil
                }
            }
        }
        .sheet(item: $model.packagingDraft) { draft in
            PackagingSheet(model: model, draft: draft)
                .tint(OneZipTheme.accent)
        }
        .sheet(item: $model.batchRenameDraft) { _ in
            BatchRenameSheet(model: model)
                .tint(OneZipTheme.accent)
        }
    }

    // MARK: 顶部标题栏（B9/B10/B11）

    private var header: some View {
        HStack(spacing: 10) {
            ForEach(orderedSlots, id: \.self) { slot in
                headerSlot(slot)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .contextMenu {
            Button("恢复默认布局") {
                layoutRaw = "title,brand"
            }
            Button("交换标题与品牌标识") {
                swapTitleAndBrand()
            }
        }
    }

    @ViewBuilder
    private func headerSlot(_ slot: String) -> some View {
        switch slot {
        case "brand":
            HStack(spacing: 6) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 20, height: 20)
                VStack(alignment: .leading, spacing: 0) {
                    Text("OneZip")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("Mini")
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(OneZipTheme.chipBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        case "title":
            HStack(spacing: 8) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: model.archive?.url.path ?? ""))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 26, height: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(
                        model.archive?.url.lastPathComponent
                            ?? model.currentDisplayName
                    )
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    Text(miniSubtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .overlay {
                if let url = model.commandDraggableArchiveURL {
                    CommandArchiveDragOverlay(fileURL: url)
                }
            }
        default:
            EmptyView()
        }
    }

    private var miniSubtitle: String {
        if model.isDraftArchive {
            return "待创建压缩包"
        }
        guard let archive = model.archive else {
            return "未打开压缩包"
        }
        return "\(archive.formatName) 压缩包 · \(archive.entries.count) 个项目"
    }

    private func miniControlButton(
        color: NSColor,
        icon: String,
        title: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(
                        coloredControls
                            ? Color(nsColor: color)
                            : OneZipTheme.chipBackground
                    )
                    .overlay {
                        Circle()
                            .stroke(
                                coloredControls ? Color.clear : OneZipTheme.hairline,
                                lineWidth: 1
                            )
                    }
                    .frame(width: 26, height: 26)
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(
                        coloredControls
                            ? Color.black.opacity(0.58)
                            : Color.primary.opacity(0.72)
                    )
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(title)
    }

    private func swapTitleAndBrand() {
        var slots = orderedSlots
        guard let ti = slots.firstIndex(of: "title"),
              let bi = slots.firstIndex(of: "brand") else { return }
        slots.swapAt(ti, bi)
        layoutRaw = slots.joined(separator: ",")
    }

    // MARK: 路径栏（B5）

    private var miniPathBar: some View {
        HStack(spacing: 4) {
            miniPathButton(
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
            miniPathButton(
                systemImage: "arrow.up",
                title: "上一级",
                disabled: !model.canGoUp
            ) {
                model.goUp()
            }
            if model.canGoForwardPath {
                miniPathButton(
                    systemImage: "chevron.forward",
                    title: "前进",
                    disabled: false
                ) {
                    model.goForwardPath()
                }
            }

            ScrollView(.horizontal) {
                HStack(spacing: 3) {
                    ForEach(
                        Array(model.breadcrumbSegments.enumerated()),
                        id: \.offset
                    ) { index, item in
                        if index > 0 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        Button {
                            model.navigate(to: item.path)
                        } label: {
                            HStack(spacing: 4) {
                                Image(
                                    systemName: index == 0
                                        ? "archivebox.fill"
                                        : "folder.fill"
                                )
                                .font(.system(size: 10))
                                .foregroundStyle(
                                    index == 0
                                        ? Color.secondary
                                        : OneZipTheme.folderTint
                                )
                                Text(item.title)
                                    .font(.system(size: 11))
                                    .lineLimit(1)
                                    .foregroundStyle(
                                        index == model.breadcrumbSegments.count - 1
                                            ? Color.primary
                                            : Color.secondary
                                    )
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(
                                index == model.breadcrumbSegments.count - 1
                                    ? OneZipTheme.chipBackground
                                    : Color.clear,
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 2)
            }
            .scrollIndicators(.hidden)

            HStack(spacing: 2) {
                miniPathButton(
                    systemImage: "list.bullet",
                    title: "列表视图",
                    active: viewMode == .list,
                    disabled: false
                ) {
                    viewMode = .list
                }
                miniPathButton(
                    systemImage: "square.grid.2x2",
                    title: "图标视图",
                    active: viewMode == .icons,
                    disabled: false
                ) {
                    viewMode = .icons
                }
            }
            .padding(2)
            .background(OneZipTheme.chipBackground, in: Capsule())
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 4)
        .background(OneZipTheme.fieldBackground, in: Capsule())
        .overlay {
            Capsule().stroke(OneZipTheme.hairline, lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.04), radius: 5, y: 1)
    }

    private func miniPathButton(
        systemImage: String,
        title: String,
        active: Bool = false,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(active ? Color.white : Color.primary.opacity(0.75))
                .frame(width: 24, height: 24)
                .background(
                    active ? OneZipTheme.accent : Color.clear,
                    in: Circle()
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.38 : 1)
        .help(title)
    }

    // MARK: 底部 Flow 栏（B6/F9）

    private var miniFlowBar: some View {
        HStack(spacing: 7) {
            let descriptor = model.primaryFlowAction
            miniFooterControls
            Spacer(minLength: 4)

            Button {
                if let entry = previewTarget {
                    model.preview(entry)
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "eye")
                        .font(.system(size: 10.5, weight: .medium))
                    Text("预览")
                        .font(.system(size: 11.5, weight: .medium))
                    Text("空格")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(OneZipTheme.chipBackground, in: Capsule())
                }
                .foregroundStyle(Color.primary.opacity(previewTarget == nil ? 0.35 : 0.8))
                .padding(.horizontal, 11)
                .frame(height: 30)
                .background(OneZipTheme.fieldBackground, in: Capsule())
                .overlay {
                    Capsule().stroke(OneZipTheme.hairline, lineWidth: 1)
                }
            }
            .buttonStyle(.plain)
            .disabled(previewTarget == nil || model.isBusy)
            .help("预览所选项目（空格）")

            HStack(spacing: 0) {
                Button {
                    if descriptor != nil {
                        model.performPrimaryFlowAction()
                    } else {
                        model.extractAll()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: descriptor?.systemImage ?? "arrow.down.to.line.compact")
                            .font(.system(size: 11, weight: .semibold))
                        Text(descriptor?.title ?? "全部解压")
                            .font(.system(size: 11.5, weight: .semibold))
                        if descriptor == nil {
                            Text("↩")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(Color.primary.opacity(0.88))
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(OneZipTheme.chipBackground, in: Capsule())
                    .overlay {
                        Capsule().stroke(OneZipTheme.hairline, lineWidth: 1)
                    }
                }
                .buttonStyle(.plain)
                .disabled(
                    model.archive == nil
                        || model.archive?.entries.isEmpty == true
                        || model.isBusy
                )
                .help(descriptor?.title ?? "全部解压")

                if !model.alternateFlowActions.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            showAlternates.toggle()
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(
                        model.archive == nil
                            || model.archive?.entries.isEmpty == true
                            || model.isBusy
                    )
                    .help("更多解压操作")
                    .popover(isPresented: $showAlternates, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(model.alternateFlowActions, id: \.title) { action in
                                Button {
                                    showAlternates = false
                                    model.performFlowAction(action.kind)
                                } label: {
                                    Label(
                                        action.kind == .preview
                                            ? "\(action.title) 空格"
                                            : action.title,
                                        systemImage: action.systemImage
                                    )
                                    .font(.system(size: 12))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(8)
                        .frame(minWidth: 200)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(OneZipTheme.cardBackground.opacity(0.86))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(OneZipTheme.hairline)
                .frame(height: 1)
        }
    }

    private var previewTarget: ArchiveEntry? {
        guard model.selectedEntries.count == 1,
              let entry = model.selectedEntries.first,
              !entry.isDirectory else {
            return nil
        }
        return entry
    }

    private var miniFooterControls: some View {
        HStack(spacing: 5) {
            miniControlButton(
                color: .systemRed,
                icon: "xmark",
                title: "关闭 Mini 窗口"
            ) {
                controller.close(model: model)
            }
            miniControlButton(
                color: .systemYellow,
                icon: presentation.isPinned ? "pin.fill" : "pin",
                title: presentation.isPinned ? "取消置顶" : "置顶"
            ) {
                presentation.isPinned.toggle()
            }
            miniControlButton(
                color: .systemGreen,
                icon: "arrow.up.left.and.arrow.down.right",
                title: "切换到完整工作区"
            ) {
                controller.switchToFullWorkspace(for: model)
            }
        }
    }

    private var selectionSummary: String {
        if model.selection.count > 1 {
            return "已选 \(model.selection.count) 项"
        }
        if let entry = model.selectedEntries.first {
            if entry.isDirectory {
                return entry.displayName
            }
            if entry.hasKnownSize {
                return "\(entry.displayName) · \(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))"
            }
            return entry.displayName
        }
        return "\(model.visibleEntries.count) 项"
    }
}


// MARK: - 材质背景（B12）

/// B12：macOS 26 起若运行时存在 NSGlassEffectView（原生 Liquid Glass），使用原生玻璃视图；
/// 当前 SDK 15.0 无该类型，通过 ObjC 运行时按类名探测，旧系统回退 NSVisualEffectView。
final class LiquidGlassBackgroundView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        if let glassClass = NSClassFromString("NSGlassEffectView") as? NSView.Type,
           class_getInstanceMethod(glassClass, NSSelectorFromString("initWithFrame:")) != nil {
            let glass = glassClass.init(frame: bounds)
            glass.autoresizingMask = [.width, .height]
            if glass.responds(to: NSSelectorFromString("setCornerRadius:")) {
                glass.setValue(18.0, forKey: "cornerRadius")
            }
            addSubview(glass)
        } else {
            let effect = NSVisualEffectView(frame: bounds)
            effect.autoresizingMask = [.width, .height]
            effect.material = .hudWindow
            effect.blendingMode = .behindWindow
            effect.state = .active
            addSubview(effect)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private struct MiniMaterialBackground: View {
    let material: String
    var body: some View {
        if material == "liquid" {
            LiquidGlassRepresentable()
        } else {
            MiniVisualEffectRepresentable(material: material)
        }
    }
}

private struct LiquidGlassRepresentable: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { LiquidGlassBackgroundView(frame: .zero) }
    func updateNSView(_ view: NSView, context: Context) {}
}

private struct MiniVisualEffectRepresentable: NSViewRepresentable {
    let material: String

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.state = .active
        view.material = material == "liquid" ? .hudWindow : .underWindowBackground
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material == "liquid" ? .hudWindow : .underWindowBackground
    }
}

// MARK: - 内容区（B7/B8/B16）

struct MiniBrowserRepresentable: NSViewRepresentable {
    @ObservedObject var model: AppModel
    let viewMode: BrowserViewMode
    let onHoverChange: (String?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = MiniBrowserScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.scrollerStyle = .overlay
        let view = MiniCollectionNSView(model: model, coordinator: context.coordinator)
        view.onHoverChange = onHoverChange
        scroll.documentView = view
        context.coordinator.view = view
        context.coordinator.scrollView = scroll
        view.update(model: model, viewMode: viewMode)
        model.registerInlineAnchorProvider(context.coordinator.inlineAnchorToken) { [weak view] kind in
            view?.inlineAnchor(for: kind)
        }
        DispatchQueue.main.async {
            view.recalcFrame()
            view.window?.makeFirstResponder(view)
        }
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = context.coordinator.view else { return }
        view.onHoverChange = onHoverChange
        view.update(model: model, viewMode: viewMode)
        model.registerInlineAnchorProvider(context.coordinator.inlineAnchorToken) { [weak view] kind in
            view?.inlineAnchor(for: kind)
        }
        DispatchQueue.main.async {
            view.recalcFrame()
        }
    }

    @MainActor
    final class Coordinator {
        var parent: MiniBrowserRepresentable
        let inlineAnchorToken = UUID()
        weak var view: MiniCollectionNSView?
        weak var scrollView: NSScrollView?

        init(_ parent: MiniBrowserRepresentable) {
            self.parent = parent
        }
    }
}

private final class MiniBrowserScrollView: NSScrollView {
    override var mouseDownCanMoveWindow: Bool { false }
}

@MainActor
final class MiniCollectionNSView: NSView, NSDraggingSource {
    private weak var model: AppModel?
    private let coordinator: MiniBrowserRepresentable.Coordinator
    private var entries: [ArchiveEntry] = []
    private var inlineHiddenEntryID: String?
    private var viewMode: BrowserViewMode = .list
    private var selection: Set<String> = []
    private var anchorIndex: Int?
    private var hoverIndex: Int?
    private var hoverController: ArchiveHoverPreviewController?
    private var trackingArea: NSTrackingArea?
    private let promiseStore = ArchivePromiseStore()
    private var marqueeStart: NSPoint?
    private var marqueeCurrent: NSPoint?
    private var isMarquee = false
    private var marqueeBaseSelection: Set<String> = []
    private var dragOrigin: NSPoint?
    private var dragEntryIndex: Int?
    private var didStartDrag = false
    private var lastLocationKey: String = ""
    var onHoverChange: ((String?) -> Void)?

    private let padding: CGFloat = 10
    private let rowHeight: CGFloat = 30
    private let iconCellHeight: CGFloat = 88
    private let iconCellWidth: CGFloat = 92

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    init(model: AppModel, coordinator: MiniBrowserRepresentable.Coordinator) {
        self.model = model
        self.coordinator = coordinator
        super.init(frame: NSRect(x: 0, y: 0, width: 420, height: 200))
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        registerForDraggedTypes([.fileURL, ArchiveDragPasteboard.type])
    }

    func update(model: AppModel, viewMode: BrowserViewMode) {
        self.model = model
        let mode: BrowserViewMode = viewMode == .icons ? .icons : .list
        let newEntries = model.visibleEntries
        let changed = newEntries.map(\.id) != entries.map(\.id) || self.viewMode != mode
        let locationKey = (model.archive?.url.path ?? "") + "::" + model.currentPath
        let locationChanged = locationKey != lastLocationKey
        lastLocationKey = locationKey
        entries = newEntries
        self.viewMode = mode
        if selection != model.selection {
            selection = model.selection
            if let index = entries.firstIndex(where: { model.selection.contains($0.id) }) {
                anchorIndex = index
            }
        }
        if changed {
            hoverController?.endHover()
            hoverController = nil
            hoverIndex = nil
            recalcFrame()
            if locationChanged {
                anchorIndex = nil
                scrollToTop()
            }
        }
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in
            self?.recalcFrame()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    private var contentWidth: CGFloat {
        max(enclosingScrollView?.contentSize.width ?? 432, 300)
    }

    private var iconColumns: Int {
        max(1, Int((contentWidth - padding * 2) / iconCellWidth))
    }

    func recalcFrame() {
        let width = contentWidth
        let height: CGFloat
        if viewMode == .list {
            height = padding + CGFloat(entries.count) * rowHeight + padding
        } else {
            let rows = Int(ceil(Double(entries.count) / Double(iconColumns)))
            height = padding + CGFloat(rows) * iconCellHeight + padding
        }
        let visibleHeight = enclosingScrollView?.contentSize.height ?? 260
        let size = NSSize(width: width, height: max(height, visibleHeight))
        if frame.size != size {
            frame = NSRect(origin: .zero, size: size)
        }
        needsDisplay = true
    }

    private func scrollToTop() {
        guard let scroll = enclosingScrollView else { return }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func setInlineEditingHidden(_ entryID: String?) {
        inlineHiddenEntryID = entryID
        needsDisplay = true
    }

    func inlineAnchor(for kind: InlineEditKind) -> InlineEditAnchor? {
        guard let window,
              window === NSApp.keyWindow || (NSApp.keyWindow == nil && window.isMainWindow),
              let clipView = enclosingScrollView?.contentView else { return nil }
        switch kind {
        case .rename:
            guard let model,
                  model.selectedEntries.count == 1,
                  let entry = model.selectedEntries.first,
                  let index = entries.firstIndex(where: { $0.id == entry.id }) else { return nil }
            let rect = rectForItem(index)
            let local: NSRect
            let alignment: NSTextAlignment
            let fontSize: CGFloat
            if viewMode == .list {
                local = NSRect(x: rect.minX + 33, y: rect.midY - 11, width: max(80, rect.width - 150), height: 22)
                alignment = .left
                fontSize = 12
            } else {
                local = NSRect(x: rect.minX + 3, y: rect.minY + 57, width: rect.width - 6, height: 22)
                alignment = .center
                fontSize = 11
            }
            let prepare: () -> (() -> Void) = { [weak self] in
                self?.setInlineEditingHidden(entry.id)
                return { [weak self] in self?.setInlineEditingHidden(nil) }
            }
            return InlineEditAnchor(
                hostView: clipView,
                fieldRect: clipView.convert(local, from: self),
                iconRect: nil,
                alignment: alignment,
                fontSize: fontSize,
                textColor: .labelColor,
                prepare: prepare
            )
        case .newFolder:
            var cell = rectForItem(entries.count)
            let candidateVisible = {
                let fieldLocal: NSRect
                if self.viewMode == .list {
                    fieldLocal = NSRect(x: cell.minX + 33, y: cell.midY - 11, width: max(120, cell.width - 150), height: 22)
                } else {
                    fieldLocal = NSRect(x: cell.minX + 3, y: cell.minY + 57, width: cell.width - 6, height: 22)
                }
                return clipView.bounds.contains(clipView.convert(fieldLocal, from: self))
            }()
            if !candidateVisible {
                let bounds = clipView.bounds
                let y = clipView.isFlipped ? bounds.minY + 8 : bounds.maxY - 32
                cell = viewMode == .list
                    ? NSRect(x: bounds.minX + 6, y: y, width: max(180, bounds.width - 12), height: rowHeight)
                    : NSRect(x: bounds.minX + padding, y: y, width: 92, height: iconCellHeight)
            }
            var iconLocal: NSRect
            var fieldLocal: NSRect
            let alignment: NSTextAlignment
            let fontSize: CGFloat
            if viewMode == .list {
                iconLocal = NSRect(x: cell.minX + 8, y: cell.midY - 9, width: 18, height: 18)
                fieldLocal = NSRect(x: cell.minX + 33, y: cell.midY - 11, width: max(120, cell.width - 150), height: 22)
                alignment = .left
                fontSize = 12
            } else {
                iconLocal = NSRect(x: cell.midX - 22, y: cell.minY + 8, width: 44, height: 44)
                fieldLocal = NSRect(x: cell.minX + 3, y: cell.minY + 57, width: cell.width - 6, height: 22)
                alignment = .center
                fontSize = 11
            }
            return InlineEditAnchor(
                hostView: clipView,
                fieldRect: clipView.convert(fieldLocal, from: self),
                iconRect: clipView.convert(iconLocal, from: self),
                alignment: alignment,
                fontSize: fontSize,
                textColor: .labelColor,
                prepare: nil
            )
        }
    }

    private func rectForItem(_ index: Int) -> NSRect {
        let width = contentWidth
        if viewMode == .list {
            return NSRect(
                x: 6,
                y: padding + CGFloat(index) * rowHeight,
                width: width - 12,
                height: rowHeight - 2
            )
        }
        let columns = iconColumns
        let cellWidth = (width - padding * 2) / CGFloat(columns)
        let row = index / columns
        let column = index % columns
        return NSRect(
            x: padding + CGFloat(column) * cellWidth + 2,
            y: padding + CGFloat(row) * iconCellHeight + 2,
            width: cellWidth - 4,
            height: iconCellHeight - 4
        )
    }

    private func indexForItem(at point: NSPoint) -> Int? {
        for (index, _) in entries.enumerated() {
            if rectForItem(index).contains(point) {
                return index
            }
        }
        return nil
    }

    private func marqueeRect() -> NSRect? {
        guard let start = marqueeStart, let current = marqueeCurrent else {
            return nil
        }
        return NSRect(
            x: min(start.x, current.x),
            y: min(start.y, current.y),
            width: abs(start.x - current.x),
            height: abs(start.y - current.y)
        )
    }

    // MARK: 绘制

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        for (index, entry) in entries.enumerated() {
            let rect = rectForItem(index)
            guard rect.intersects(dirtyRect) else { continue }
            let selected = selection.contains(entry.id)
            if selected {
                let path = NSBezierPath(
                    roundedRect: rect.insetBy(dx: 2, dy: 1),
                    xRadius: 8,
                    yRadius: 8
                )
                NSColor(
                    calibratedRed: 0.45,
                    green: 0.18,
                    blue: 0.96,
                    alpha: 0.13
                ).setFill()
                path.fill()
            } else if hoverIndex == index {
                let path = NSBezierPath(
                    roundedRect: rect.insetBy(dx: 2, dy: 1),
                    xRadius: 8,
                    yRadius: 8
                )
                NSColor.labelColor.withAlphaComponent(0.055).setFill()
                path.fill()
            }
            if viewMode == .list {
                drawListRow(entry: entry, in: rect)
            } else {
                drawIconCell(entry: entry, in: rect)
            }
        }
        if isMarquee, let rect = marqueeRect() {
            let path = NSBezierPath(rect: rect)
            OneZipTheme.nsAccent.withAlphaComponent(0.14).setFill()
            path.fill()
            OneZipTheme.nsAccent.withAlphaComponent(0.7).setStroke()
            path.lineWidth = 1
            path.stroke()
        }
    }

    private func drawListRow(entry: ArchiveEntry, in rect: NSRect) {
        let iconSize: CGFloat = 18
        let iconRect = NSRect(
            x: rect.minX + 8,
            y: rect.midY - iconSize / 2,
            width: iconSize,
            height: iconSize
        )
        drawEntryIcon(entry, in: iconRect, size: iconSize)

        let sizeText: String
        if entry.isDirectory {
            sizeText = "—"
        } else if entry.hasKnownSize {
            sizeText = ByteCountFormatter.string(
                fromByteCount: entry.size,
                countStyle: .file
            )
        } else {
            sizeText = "—"
        }
        let sizeAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let sizeNS = sizeText as NSString
        let sizeBounds = sizeNS.size(withAttributes: sizeAttrs)
        let sizeRect = NSRect(
            x: rect.maxX - sizeBounds.width - 8,
            y: rect.midY - sizeBounds.height / 2,
            width: sizeBounds.width,
            height: sizeBounds.height
        )
        sizeNS.draw(in: sizeRect, withAttributes: sizeAttrs)

        let nameX = iconRect.maxX + 7
        var nameMaxX = sizeRect.minX - 8
        if entry.isEncrypted {
            let lock = "🔒" as NSString
            let lockAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 9)
            ]
            let lockSize = lock.size(withAttributes: lockAttrs)
            lock.draw(
                at: NSPoint(x: nameMaxX - lockSize.width, y: rect.midY - lockSize.height / 2),
                withAttributes: lockAttrs
            )
            nameMaxX -= lockSize.width + 5
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        let nameAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: style
        ]
        let nameRect = NSRect(
            x: nameX,
            y: rect.midY - 8,
            width: max(20, nameMaxX - nameX),
            height: 16
        )
        if inlineHiddenEntryID != entry.id {
            (entry.name as NSString).draw(in: nameRect, withAttributes: nameAttrs)
        }
    }

    private func drawIconCell(entry: ArchiveEntry, in rect: NSRect) {
        let iconSize: CGFloat = 44
        let iconRect = NSRect(
            x: rect.midX - iconSize / 2,
            y: rect.minY + 8,
            width: iconSize,
            height: iconSize
        )
        drawEntryIcon(entry, in: iconRect, size: iconSize)

        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: style
        ]
        let textRect = NSRect(
            x: rect.minX + 3,
            y: iconRect.maxY + 5,
            width: rect.width - 6,
            height: 28
        )
        if inlineHiddenEntryID != entry.id {
            (entry.name as NSString).draw(
                with: textRect,
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: attrs
            )
        }
    }

    private func drawEntryIcon(_ entry: ArchiveEntry, in rect: NSRect, size: CGFloat) {
        if entry.isDirectory {
            let config = NSImage.SymbolConfiguration(
                pointSize: size * 0.86,
                weight: .regular
            ).applying(
                NSImage.SymbolConfiguration(
                    paletteColors: [NSColor(
                        calibratedRed: 0.27,
                        green: 0.61,
                        blue: 0.98,
                        alpha: 1
                    )]
                )
            )
            let symbol = NSImage(
                systemSymbolName: "folder.fill",
                accessibilityDescription: "文件夹"
            )?.withSymbolConfiguration(config)
            symbol?.draw(
                in: rect,
                from: .zero,
                operation: .sourceOver,
                fraction: 1,
                respectFlipped: true,
                hints: nil
            )
            return
        }
        let image = FileIconCache.constrainedIcon(
            for: entry.fileExtension,
            maxDimension: size
        )
        image.draw(
            in: rect,
            from: .zero,
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: nil
        )
    }

    // MARK: 鼠标与框选（B7）

    private func setSelection(_ newSelection: Set<String>) {
        selection = newSelection
        model?.selection = newSelection
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        hoverController?.endHover()
        hoverController = nil
        onHoverChange?(nil)
        if event.clickCount == 2 {
            let point = convert(event.locationInWindow, from: nil)
            if let index = indexForItem(at: point), entries.indices.contains(index) {
                let entry = entries[index]
                setSelection([entry.id])
                model?.enter(entry)
                return
            }
        }
        let point = convert(event.locationInWindow, from: nil)
        let mods = event.modifierFlags
        if let index = indexForItem(at: point), entries.indices.contains(index) {
            let entry = entries[index]
            var newSelection = model?.selection ?? selection
            if mods.contains(.command) {
                if newSelection.contains(entry.id) {
                    newSelection.remove(entry.id)
                } else {
                    newSelection.insert(entry.id)
                }
                anchorIndex = index
            } else if mods.contains(.shift), let anchor = anchorIndex {
                let lower = min(anchor, index)
                let upper = max(anchor, index)
                let rangeIDs = Set(entries[lower...upper].map(\.id))
                if mods.contains(.command) {
                    newSelection.formUnion(rangeIDs)
                } else {
                    newSelection = rangeIDs
                }
            } else {
                newSelection = [entry.id]
                anchorIndex = index
            }
            setSelection(newSelection)
            dragOrigin = point
            dragEntryIndex = index
            didStartDrag = false
            isMarquee = false
            marqueeStart = nil
            marqueeCurrent = nil
        } else {
            marqueeBaseSelection = mods.contains(.command)
                ? (model?.selection ?? selection)
                : []
            if !mods.contains(.command) {
                setSelection([])
                anchorIndex = nil
            }
            marqueeStart = point
            marqueeCurrent = point
            isMarquee = true
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if isMarquee {
            marqueeCurrent = point
            autoScrollIfNeeded(to: point)
            if let rect = marqueeRect() {
                var ids: Set<String> = []
                for (index, entry) in entries.enumerated() {
                    if rect.intersects(rectForItem(index)) {
                        ids.insert(entry.id)
                    }
                }
                let combined = marqueeBaseSelection.union(ids)
                if combined != selection {
                    selection = combined
                    model?.selection = combined
                }
            }
            needsDisplay = true
            return
        }
        guard !didStartDrag,
              let origin = dragOrigin,
              let index = dragEntryIndex, entries.indices.contains(index) else {
            return
        }
        if abs(point.x - origin.x) > 4 || abs(point.y - origin.y) > 4 {
            didStartDrag = true
            beginDrag(for: index, event: event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if isMarquee {
            isMarquee = false
            marqueeStart = nil
            marqueeCurrent = nil
            marqueeBaseSelection = []
            needsDisplay = true
        }
        dragOrigin = nil
        dragEntryIndex = nil
        didStartDrag = false
    }

    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        if let index = indexForItem(at: point), entries.indices.contains(index) {
            let entry = entries[index]
            if !(model?.selection.contains(entry.id) ?? false) {
                setSelection([entry.id])
                anchorIndex = index
            }
            let controller = ArchiveContextMenuController(model: model!)
            controller.present(for: entry, at: event, in: self)
            return
        } else {
            setSelection([])
            let controller = ArchiveContextMenuController(model: model!)
            controller.present(for: nil, at: event, in: self)
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        super.otherMouseDown(with: event)
    }

    // MARK: 键盘（B7）

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods.contains(.command),
           let chars = event.charactersIgnoringModifiers?.lowercased() {
            if chars == "a" {
                model?.selectAllVisible()
                selection = model?.selection ?? []
                needsDisplay = true
                return
            }
            if chars == "w" {
                if let model {
                    MiniWindowController.shared.close(model: model)
                }
                return
            }
        }
        switch event.keyCode {
        case 53: // esc
            handleEscape()
        case 49: // space
            if let entry = model?.selectedEntries.first, !entry.isDirectory {
                model?.preview(entry)
            }
        case 36, 76: // return / enter
            if let entry = model?.selectedEntries.first {
                model?.enter(entry)
            }
        case 123:
            moveSelection(dx: -1, dy: 0)
        case 124:
            moveSelection(dx: 1, dy: 0)
        case 125:
            moveSelection(dx: 0, dy: 1)
        case 126:
            moveSelection(dx: 0, dy: -1)
        default:
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        handleEscape()
    }

    func handleEscape() {
        if isMarquee {
            isMarquee = false
            marqueeStart = nil
            marqueeCurrent = nil
            needsDisplay = true
        } else if let model {
            MiniWindowController.shared.close(model: model)
        }
    }

    private func moveSelection(dx: Int, dy: Int) {
        guard !entries.isEmpty else { return }
        let current = anchorIndex
            ?? entries.firstIndex(where: { selection.contains($0.id) })
            ?? 0
        var next = current
        if viewMode == .icons {
            next = current + dx + dy * iconColumns
        } else {
            next = current + dx + dy
        }
        next = min(max(next, 0), entries.count - 1)
        anchorIndex = next
        setSelection([entries[next].id])
        scrollToVisible(rectForItem(next))
    }

    private func autoScrollIfNeeded(to point: NSPoint) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        let visible = clip.bounds
        var delta: CGFloat = 0
        let threshold: CGFloat = 24
        if point.y < visible.minY + threshold {
            delta = -max(4, (visible.minY + threshold - point.y) * 0.6)
        } else if point.y > visible.maxY - threshold {
            delta = max(4, (point.y - (visible.maxY - threshold)) * 0.6)
        }
        delta = min(max(delta, -24), 24)
        guard delta != 0 else { return }
        let maxY = max(0, frame.height - visible.height)
        let newY = min(max(visible.origin.y + delta, 0), maxY)
        if newY != visible.origin.y {
            clip.scroll(to: NSPoint(x: 0, y: newY))
            scroll.reflectScrolledClipView(clip)
        }
    }

    // MARK: 悬停预览（B16）

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = indexForItem(at: point)
        guard index != hoverIndex else { return }
        hoverIndex = index
        hoverController?.endHover()
        hoverController = nil
        if let index, entries.indices.contains(index), let model {
            let entry = entries[index]
            onHoverChange?(entry.displayName)
            let controller = ArchiveHoverPreviewController(
                model: model,
                entry: entry,
                anchorView: self
            )
            controller.anchorRect = rectForItem(index)
            controller.beginHover()
            hoverController = controller
        } else {
            onHoverChange?(nil)
        }
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hoverIndex = nil
        hoverController?.endHover()
        hoverController = nil
        onHoverChange?(nil)
        needsDisplay = true
    }

    // MARK: 拖出 / 拖入（B8）

    private func beginDrag(for index: Int, event: NSEvent) {
        hoverController?.endHover()
        hoverController = nil
        onHoverChange?(nil)
        guard let model, let archive = model.archive,
              entries.indices.contains(index) else { return }
        let clicked = entries[index]
        let targets: [ArchiveEntry]
        if selection.contains(clicked.id), selection.count > 1 {
            targets = entries.filter { selection.contains($0.id) }
        } else {
            setSelection([clicked.id])
            targets = [clicked]
        }
        guard !targets.isEmpty else { return }
        model.beginInternalDrag(
            archive: archive,
            paths: targets.map(\.path)
        )
        var items: [NSDraggingItem] = []
        for entry in targets {
            guard let writer = archiveDragWriter(
                for: entry,
                archive: archive,
                model: model,
                promiseStore: promiseStore
            ) else { continue }
            let item = NSDraggingItem(pasteboardWriter: writer)
            let itemIndex = entries.firstIndex(where: { $0.id == entry.id }) ?? index
            let rect = NSRect(
                x: rectForItem(itemIndex).midX - 22,
                y: rectForItem(itemIndex).midY - 22,
                width: 44,
                height: 44
            )
            let image = FileIconCache.constrainedIcon(
                for: entry.fileExtension,
                maxDimension: 44
            )
            item.setDraggingFrame(rect, contents: image)
            items.append(item)
        }
        guard !items.isEmpty else {
            model.endInternalDrag()
            return
        }
        let session = beginDraggingSession(
            with: items,
            event: event,
            source: self
        )
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .pile
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        .copy
    }

    func draggingSession(
        _ session: NSDraggingSession,
        willBeginAt screenPoint: NSPoint
    ) {
        ArchiveDragPasteboard.mark(
            session.draggingPasteboard,
            payload: model?.activeInternalDrag
        )
        OneZipDiagnostics.log(
            "drag",
            "mini willBegin types=\(session.draggingPasteboard.types?.count ?? 0)"
        )
    }

    func draggingSession(
        _ session: NSDraggingSession,
        movedTo screenPoint: NSPoint
    ) {
        OneZipDiagnostics.log(
            "drag",
            "mini moved point=\(Int(screenPoint.x)),\(Int(screenPoint.y))"
        )
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        OneZipDiagnostics.log(
            "drag",
            "mini ended op=\(operation.rawValue) point=\(Int(screenPoint.x)),\(Int(screenPoint.y))"
        )
        guard let model else { return }
        if operation.isEmpty {
            model.cancelPendingDragPreparations()
        }
        model.endInternalDrag()
    }

    private func dropDestinationPath(for sender: NSDraggingInfo) -> String? {
        guard let model else { return nil }
        let point = convert(sender.draggingLocation, from: nil)
        if let index = indexForItem(at: point),
           entries.indices.contains(index),
           entries[index].isDirectory {
            return entries[index].path
        }
        return model.currentPath
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if let payload = ArchiveDragPasteboard.payload(
            from: sender.draggingPasteboard
        ) ?? model?.activeInternalDrag {
            guard let model, let archive = model.archive,
                  model.canEditCurrentArchive else { return [] }
            let sameArchive = payload.archivePath
                == archive.url.standardizedFileURL.path
            if sameArchive {
                return []
            }
            guard !ArchiveDragPasteboard.fileURLs(
                from: sender.draggingPasteboard
            ).isEmpty else { return [] }
            OneZipDiagnostics.log("drag", "mini validateDrop cross-archive")
            return .copy
        }
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingEntered(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let payload = ArchiveDragPasteboard.payload(
            from: sender.draggingPasteboard
        ) ?? model?.activeInternalDrag {
            guard let model, let archive = model.archive,
                  model.canEditCurrentArchive,
                  payload.archivePath != archive.url.standardizedFileURL.path,
                  let destinationPath = dropDestinationPath(for: sender) else {
                return false
            }
            let urls = ArchiveDragPasteboard.fileURLs(
                from: sender.draggingPasteboard
            )
            guard !urls.isEmpty else { return false }
            OneZipDiagnostics.log(
                "drag",
                "mini cross-archive acceptDrop count=\(urls.count)"
            )
            model.handleExternalDrop(urls, to: destinationPath)
            return true
        }
        let urls = ArchiveDragPasteboard.fileURLs(
            from: sender.draggingPasteboard
        )
        guard !urls.isEmpty else { return false }
        model?.handleExternalDrop(urls)
        return true
    }
}