import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MainWindowView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject private var themeAccent: ThemeAccentStore
    @State private var isDropTargeted = false
    @State private var isWindowResizing = false
    @State private var dividerDragStartWidth: CGFloat?
    @State private var dividerClampedAtMinimum = false
    @State private var dividerHitMinimumOnce = false
    @State private var isDraggingDivider = false
    @State private var isHoveringDivider = false
    @State private var pendingRestoreWidth: CGFloat = 0
    @State private var lastWideInspectorWidth: CGFloat = 0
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
            WindowResizeOverlay { resizing in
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
        let maxInspectorWidth = min(480, max(248, availableWidth - 560))
        let inspectorWidth = min(
            max(CGFloat(storedInspectorWidth), 248),
            maxInspectorWidth
        )
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    BrowserChromeHeader(model: model)
                    browserContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if model.isInspectorVisible {
                    ArchiveInspectorView(model: model)
                        .frame(width: inspectorWidth)
                        .overlay(alignment: .leading) {
                            inspectorResizeHandle(
                                currentWidth: inspectorWidth,
                                maxWidth: maxInspectorWidth
                            )
                            .offset(x: -6)
                        }
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle()
                .fill(OneZipTheme.windowDivider)
                .frame(height: 1)

            BrowserChromeFooter(model: model)
                .frame(height: 94)
        }
        .background(OneZipTheme.windowBackground)
        .onChange(of: model.isInspectorVisible) { _, visible in
            dividerDragStartWidth = nil
            dividerClampedAtMinimum = false
            isDraggingDivider = false
            dividerHitMinimumOnce = false
            let maxWidth = min(480, max(248, availableWidth - 560))
            if visible {
                if pendingRestoreWidth > 248 {
                    storedInspectorWidth = Double(min(pendingRestoreWidth, maxWidth))
                } else {
                    storedInspectorWidth = Double(
                        min(max(CGFloat(storedInspectorWidth), 248), maxWidth)
                    )
                }
                pendingRestoreWidth = 0
            }
        }
    }

    private func inspectorResizeHandle(
        currentWidth: CGFloat,
        maxWidth: CGFloat
    ) -> some View {
        ZStack {
            Rectangle()
                .fill(
                    isDraggingDivider
                        ? OneZipTheme.accent
                        : OneZipTheme.accent.opacity(isHoveringDivider ? 0.55 : 0)
                )
                .frame(width: isDraggingDivider ? 2 : (isHoveringDivider ? 1.5 : 0))
                .frame(maxHeight: .infinity)
        }
        .frame(width: 12)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHoveringDivider = hovering
            // 拖动过程中即使光标离开把手，也不能把窗口背景拖动重新打开，否则拖动会变成搬窗口。
            setDividerWindowMovable(!hovering && !isDraggingDivider)
            if hovering {
                NSCursor.resizeLeftRight.set()
            } else {
                NSCursor.arrow.set()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    handleDividerDragChanged(
                        translation: value.translation.width,
                        currentWidth: currentWidth,
                        maxWidth: maxWidth
                    )
                }
                .onEnded { _ in
                    handleDividerDragEnded()
                }
        )
        .help("拖动调整详情面板宽度；再次拖过最小宽度可收起")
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
        currentWidth: CGFloat,
        maxWidth: CGFloat
    ) {
        if dividerDragStartWidth == nil {
            dividerDragStartWidth = currentWidth
            isDraggingDivider = true
            setDividerWindowMovable(false)
            NSCursor.resizeLeftRight.set()
        }
        guard let startWidth = dividerDragStartWidth else { return }
        let rawWidth = startWidth - translation

        if rawWidth < 248 {
            if dividerHitMinimumOnce {
                collapseInspector()
                return
            }
            if !dividerClampedAtMinimum {
                dividerClampedAtMinimum = true
                NSHapticFeedbackManager.defaultPerformer.perform(
                    .alignment,
                    performanceTime: .now
                )
            }
            storedInspectorWidth = 248
        } else {
            dividerClampedAtMinimum = false
            storedInspectorWidth = Double(min(max(rawWidth, 248), maxWidth))
            if rawWidth > 248.5 {
                dividerHitMinimumOnce = false
            }
            if storedInspectorWidth > 248.5 {
                lastWideInspectorWidth = CGFloat(storedInspectorWidth)
            }
        }
    }

    private func handleDividerDragEnded() {
        if dividerClampedAtMinimum {
            dividerHitMinimumOnce = true
        }
        dividerDragStartWidth = nil
        dividerClampedAtMinimum = false
        isDraggingDivider = false
        setDividerWindowMovable(!isHoveringDivider)
        if isHoveringDivider {
            NSCursor.resizeLeftRight.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    private func collapseInspector() {
        if let startWidth = dividerDragStartWidth, startWidth > 248 {
            pendingRestoreWidth = startWidth
        } else if lastWideInspectorWidth > 248 {
            pendingRestoreWidth = lastWideInspectorWidth
        }
        withAnimation(.easeInOut(duration: 0.18)) {
            model.isInspectorVisible = false
        }
        dividerDragStartWidth = nil
        dividerClampedAtMinimum = false
        dividerHitMinimumOnce = false
        isDraggingDivider = false
        isHoveringDivider = false
        setDividerWindowMovable(true)
        NSCursor.arrow.set()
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
                    ArchiveBrowserView(model: model)
                }

                if model.visibleEntries.isEmpty {
                    EmptyArchiveView(searching: model.searchActive)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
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
        window.contentMinSize = NSSize(width: 920, height: 600)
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
