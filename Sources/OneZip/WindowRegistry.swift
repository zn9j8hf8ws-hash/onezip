import AppKit
import Combine
import SwiftUI
import OneZipCore

/// 记录当前打开的窗口与各自绑定的 AppModel，供菜单、快捷键、多窗口路由使用。
@MainActor
final class WindowRegistry: ObservableObject {
    static let shared = WindowRegistry()

    /// 当前获得焦点的窗口对应的数据模型（菜单/快捷键作用对象）。
    @Published private(set) var activeModel: AppModel?
    private var modelsByWindowNumber: [Int: AppModel] = [:]
    private var observers: [NSObjectProtocol] = []
    private var activeModelCancellable: AnyCancellable?

    private init() {}

    var currentModel: AppModel {
        activeModel ?? AppModel.shared
    }

    func register(window: NSWindow, model: AppModel) {
        modelsByWindowNumber[window.windowNumber] = model
        model.hostWindow = window
        if activeModel == nil {
            activate(model)
        }
        installObserversIfNeeded()
    }

    func unregister(window: NSWindow, model: AppModel) {
        modelsByWindowNumber.removeValue(forKey: window.windowNumber)
        if activeModel === model {
            activate(modelsByWindowNumber.values.first ?? AppModel.shared)
        }
    }

    func activate(_ model: AppModel) {
        guard activeModel !== model else { return }
        activeModel = model
        activeModelCancellable = model.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in
                self?.objectWillChange.send()
            }
        }
    }

    func model(for window: NSWindow?) -> AppModel? {
        guard let window else { return nil }
        return modelsByWindowNumber[window.windowNumber]
    }

    func allModels() -> [AppModel] {
        var seen: Set<ObjectIdentifier> = []
        var result: [AppModel] = []
        for model in modelsByWindowNumber.values where seen.insert(ObjectIdentifier(model)).inserted {
            result.append(model)
        }
        return result
    }

    func modelShowing(archivePath: String) -> AppModel? {
        let normalized = URL(fileURLWithPath: archivePath).standardizedFileURL.path
        return allModels().first {
            $0.archive?.url.standardizedFileURL.path == normalized
        }
    }

    func refreshActiveModel() {
        guard let keyWindow = NSApp.keyWindow,
              let model = model(for: keyWindow) else {
            return
        }
        activate(model)
    }

    private func installObserversIfNeeded() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(
            center.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.refreshActiveModel()
                }
            }
        )
        observers.append(
            center.addObserver(
                forName: NSWindow.willCloseNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.refreshActiveModel()
                }
            }
        )
    }
}

/// 多窗口浏览：每个压缩包一个窗口，新窗口自动错位，同一压缩包不会重复打开。
@MainActor
final class ArchiveWindowManager: NSObject, NSWindowDelegate {
    static let shared = ArchiveWindowManager()

    private var openWindows: [ObjectIdentifier: (window: NSWindow, model: AppModel)] = [:]
    private var sharedMainWindow: NSWindow?

    func existingModel(for url: URL) -> AppModel? {
        let path = url.standardizedFileURL.path
        if let full = WindowRegistry.shared.modelShowing(archivePath: path) {
            return full
        }
        return MiniWindowController.shared.modelShowing(archivePath: path)
    }

    func handleOpenURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if urls.count == 1, DiskImageManager.shared.isDiskImage(urls[0]) {
            WindowRegistry.shared.currentModel.openDiskImage(urls[0])
            return
        }
        let archives = urls.filter {
            ArchiveFormat.archiveExtensions.contains($0.pathExtension.lowercased())
        }
        guard let first = archives.first else {
            WindowRegistry.shared.currentModel.beginPackaging(with: urls)
            return
        }
        let shiftHeld = NSEvent.modifierFlags.contains(.shift)
        let directExtract = UserDefaults.standard.bool(forKey: "directExtractOnOpen") != shiftHeld
        if directExtract {
            WindowRegistry.shared.currentModel.handleOpenURLs([first])
            return
        }
        if UserDefaults.standard.bool(forKey: "useMiniByDefault"),
           !NSEvent.modifierFlags.contains(.shift) {
            MiniWindowController.shared.open(url: first, near: NSEvent.mouseLocation)
            return
        }
        if let existing = existingModel(for: first) {
            focus(existing)
            existing.alert = AppAlert(
                title: "已在另一个窗口打开",
                message: "“\(first.lastPathComponent)”已在另一个窗口中打开。"
            )
            return
        }
        let active = WindowRegistry.shared.activeModel
        if let active,
           active.archive == nil,
           active.packagingDraft == nil,
           !active.isBusy,
           active.hostWindow?.isVisible == true {
            Task { await active.openArchive(first) }
        } else {
            openInNewWindow(url: first)
        }
    }

    /// macOS 15+ 由 AppKit 管理共享主窗口；SwiftUI Window 场景只提供菜单命令，不参与默认显示。
    func showSharedMainWindow() {
        let model = AppModel.shared
        let existing = sharedMainWindow ?? NSApp.windows.first {
            $0.identifier?.rawValue == "OneZip.MainWindow"
        } ?? model.hostWindow.flatMap { $0.isVisible || $0.isMiniaturized ? $0 : nil }
        if let window = existing {
            sharedMainWindow = window
            WindowRegistry.shared.register(window: window, model: model)
            WindowRegistry.shared.activate(model)
            if !window.isVisible { window.makeKeyAndOrderFront(nil) }
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = makeWindow(for: model, title: "OneZip", identifier: "OneZip.MainWindow")
        positionNewWindow(window)
        window.delegate = self
        sharedMainWindow = window
        WindowRegistry.shared.register(window: window, model: model)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @discardableResult
    func openInNewWindow(url: URL) -> AppModel? {
        if let existing = existingModel(for: url) {
            focus(existing)
            existing.alert = AppAlert(
                title: "已在另一个窗口打开",
                message: "“\(url.lastPathComponent)”已在另一个窗口中打开。"
            )
            return existing
        }
        let model = AppModel()
        let window = makeWindow(for: model, title: url.lastPathComponent)
        positionNewWindow(window)
        window.delegate = self
        openWindows[ObjectIdentifier(window)] = (window, model)
        WindowRegistry.shared.register(window: window, model: model)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        Task { await model.openArchive(url) }
        return model
    }

    /// I7：新建一个内存中的待创建压缩包窗口（不落盘，保存时才写出文件）。
    @discardableResult
    func openDraftWindow() -> AppModel {
        let model = AppModel()
        let window = makeWindow(for: model, title: "待创建压缩包")
        positionNewWindow(window)
        window.delegate = self
        openWindows[ObjectIdentifier(window)] = (window, model)
        WindowRegistry.shared.register(window: window, model: model)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        model.beginDraftArchive()
        return model
    }

    /// 用已有 AppModel 打开完整工作区（Mini 切换过来时保留浏览位置、选择与前进后退）。
    @discardableResult
    func openFullWindow(for model: AppModel, near frame: NSRect? = nil) -> NSWindow {
        let window = makeWindow(
            for: model,
            title: model.archive?.url.lastPathComponent ?? model.currentDisplayName
        )
        if let frame {
            var origin = NSPoint(x: frame.origin.x - 40, y: frame.origin.y - 40)
            let size = window.frame.size
            let screen = NSScreen.screens.first { $0.frame.intersects(frame) }
                ?? NSScreen.main
            if let visible = screen?.visibleFrame {
                origin.x = min(
                    max(origin.x, visible.minX),
                    visible.maxX - size.width
                )
                origin.y = min(
                    max(origin.y, visible.minY),
                    visible.maxY - size.height
                )
            }
            window.setFrameOrigin(origin)
        } else {
            positionNewWindow(window)
        }
        window.delegate = self
        openWindows[ObjectIdentifier(window)] = (window, model)
        WindowRegistry.shared.register(window: window, model: model)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return window
    }

    private func makeWindow(
        for model: AppModel,
        title: String,
        identifier: String = "OneZip.ArchiveWindow"
    ) -> NSWindow {
        let hosting = NSHostingView(
            rootView: MainWindowView(model: model)
                .environmentObject(ThemeAccentStore.shared)
        )
        hosting.sizingOptions = []
        let size = NSSize(width: 1280, height: 720)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.identifier = NSUserInterfaceItemIdentifier(identifier)
        window.title = title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isMovableByWindowBackground = true
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        let minWidth = OneZipWindowMetrics.minimumWidth
        let minHeight = OneZipWindowMetrics.minimumHeight
        window.minSize = NSSize(width: minWidth, height: minHeight)
        window.contentMinSize = NSSize(width: minWidth, height: minHeight)
        window.contentView = hosting
        window.isRestorable = false
        return window
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        NSSize(
            width: max(frameSize.width, OneZipWindowMetrics.minimumWidth),
            height: max(frameSize.height, OneZipWindowMetrics.minimumHeight)
        )
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === sharedMainWindow {
            sharedMainWindow = nil
            let shared = AppModel.shared
            WindowRegistry.shared.unregister(window: window, model: shared)
            if shared.hostWindow === window {
                shared.hostWindow = nil
            }
            shared.prepareForWindowClose()
            return
        }
        guard let entry = openWindows.removeValue(forKey: ObjectIdentifier(window)) else {
            return
        }
        WindowRegistry.shared.unregister(window: window, model: entry.model)
        entry.model.prepareForWindowClose()
    }

    func focus(_ model: AppModel) {
        NSApp.activate(ignoringOtherApps: true)
        guard let window = model.hostWindow else {
            MiniWindowController.shared.focus(model: model)
            return
        }
        window.makeKeyAndOrderFront(nil)
        WindowRegistry.shared.register(window: window, model: model)
    }

    private func positionNewWindow(_ window: NSWindow) {
        let existingFrames = NSApp.windows
            .filter { $0.isVisible && $0 !== window }
            .map(\.frame)
        guard let reference = NSApp.keyWindow ?? NSApp.mainWindow
                ?? NSApp.windows.first(where: { $0.isVisible }) else {
            window.center()
            return
        }
        var offset = CGFloat(24 * (openWindows.count + 1))
        var origin = NSPoint(
            x: reference.frame.origin.x + offset,
            y: reference.frame.origin.y - offset
        )
        let screen = reference.screen ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            let size = window.frame.size
            if origin.x + size.width > visible.maxX {
                origin.x = max(visible.minX, visible.maxX - size.width)
            }
            if origin.y < visible.minY {
                origin.y = visible.minY
            }
            if origin.x < visible.minX {
                origin.x = visible.minX
            }
        }
        if existingFrames.contains(where: {
            abs($0.origin.x - origin.x) < 8 && abs($0.origin.y - origin.y) < 8
        }) {
            offset += 24
            origin.x += 24
            origin.y -= 24
        }
        window.setFrameOrigin(origin)
    }
}