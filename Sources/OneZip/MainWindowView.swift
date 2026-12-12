import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MainWindowView: View {
    @ObservedObject var model: AppModel
    @State private var isDropTargeted = false
    @State private var isWindowResizing = false
    @AppStorage("appearanceMode") private var appearanceMode = AppAppearance.system.rawValue
    @AppStorage("windowAlwaysOnTop") private var windowAlwaysOnTop = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()

            if model.archive == nil {
                WelcomeView(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    BrowserChromeHeader(model: model)
                    browserContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.bottom, 72)
                        .overlay(alignment: .bottom) {
                            BrowserChromeFooter(model: model)
                                .padding(.horizontal, 20)
                                .padding(.bottom, 16)
                        }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .tint(OneZipTheme.accent)
        .environment(\.oneZipResizing, isWindowResizing)
        .background(WindowChromeConfigurator())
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
        }
        .overlay {
            if isDropTargeted {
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

private struct WindowChromeConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            configure(view.window)
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
    }

    private func configure(_ window: NSWindow?) {
        guard let window else { return }
        window.identifier = NSUserInterfaceItemIdentifier("OneZip.MainWindow")
        if let contentView = window.contentView,
           contentView.nextResponder !== QuickLookCoordinator.shared {
            QuickLookCoordinator.shared.nextResponder = contentView.nextResponder
            contentView.nextResponder = QuickLookCoordinator.shared
        }
        window.isOpaque = true
        window.backgroundColor = .windowBackgroundColor
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = false
        window.titlebarSeparatorStyle = .line
        window.styleMask.insert([
            .titled,
            .closable,
            .miniaturizable,
            .resizable
        ])
        window.standardWindowButton(.closeButton)?.isHidden = false
        window.standardWindowButton(.miniaturizeButton)?.isHidden = false
        window.standardWindowButton(.zoomButton)?.isHidden = false
        window.isMovableByWindowBackground = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.contentMinSize = NSSize(width: 560, height: 400)
        window.preservesContentDuringLiveResize = true
        window.tabbingMode = .disallowed
        window.isRestorable = false
        window.hasShadow = true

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
