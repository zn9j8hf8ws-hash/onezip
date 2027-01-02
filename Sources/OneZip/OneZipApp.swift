@preconcurrency import AppKit
import SwiftUI
import OneZipCore

@MainActor
enum WindowActions {
    static var mainWindow: NSWindow? {
        NSApp.windows.first {
            $0.identifier?.rawValue == "OneZip.MainWindow"
        } ?? NSApp.windows.first {
            $0.isVisible && $0.canBecomeKey && $0.title == "OneZip"
        }
    }

    static var targetWindow: NSWindow? {
        if let keyWindow = NSApp.keyWindow, keyWindow.sheetParent == nil {
            return keyWindow
        }
        return mainWindow ?? NSApp.keyWindow
    }

    static func close() {
        guard let window = targetWindow else {
            NSApp.terminate(nil)
            return
        }
        window.performClose(nil)
        DispatchQueue.main.async {
            if window.isVisible {
                window.close()
            }
        }
    }

    static func minimize() {
        targetWindow?.miniaturize(nil)
    }

    static func zoom() {
        targetWindow?.zoom(nil)
    }

    static func hide() {
        NSApp.hide(nil)
    }

    static func hideOthers() {
        NSApp.hideOtherApplications(nil)
    }

    static func setPinned(_ pinned: Bool) {
        let window = WindowRegistry.shared.currentModel.hostWindow
            ?? mainWindow
            ?? targetWindow
        window?.level = pinned ? .floating : .normal
    }

    static func quit() {
        NSApp.terminate(nil)
    }
}

@main
struct OneZipApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var registry = WindowRegistry.shared
    private var model: AppModel { registry.currentModel }

    var body: some Scene {
        Settings {
            SettingsView()
                .environmentObject(ThemeAccentStore.shared)
                .frame(
                    minWidth: 680,
                    idealWidth: 760,
                    minHeight: 480,
                    idealHeight: 560
                )
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("检查更新…") {
                    UpdateChecker.shared.openAboutAndCheck()
                }
            }

            CommandGroup(replacing: .newItem) {
                Button("打开压缩包…") {
                    model.chooseArchive()
                }
                .keyboardShortcut("o")

                Button("在新窗口中打开压缩包…") {
                    model.chooseArchiveInNewWindow()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Button("用 Mini 窗口打开当前压缩包") {
                    MiniWindowController.shared.show(
                        for: model,
                        near: NSEvent.mouseLocation
                    )
                }
                .disabled(model.archive == nil)

                Button("批量解压…") {
                    model.chooseArchivesForBatchExtraction()
                }

                Button("创建压缩包…") {
                    model.beginPackaging()
                }
                .keyboardShortcut("n")

                Button("新建待创建压缩包…") {
                    model.beginNewDraftArchive()
                }
                .keyboardShortcut("n", modifiers: [.command, .option])

                Button("为每个项目分别创建压缩包…") {
                    model.beginPackaging(preferPerItem: true)
                }

                if !model.recentArchives.isEmpty {
                    Menu("最近打开") {
                        ForEach(model.recentArchives, id: \.self) { url in
                            Menu(url.lastPathComponent) {
                                Button("打开") {
                                    Task { await model.openArchive(url) }
                                }
                                Button("从最近打开中移除") {
                                    model.removeRecentArchive(url)
                                }
                            }
                        }
                        Divider()
                        Button("清除最近打开") {
                            model.clearRecentArchives()
                        }
                    }
                }
            }

            CommandGroup(replacing: .saveItem) {
                Button("关闭压缩包") {
                    model.closeArchive()
                }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(model.archive == nil)
            }

            // 使用系统标准“编辑”菜单（剪切/复制/粘贴/全选/撤销/重做）并由第一响应者处理：
            // 文本框获得焦点时自动编辑文字，其他时候回退到 AppDelegate 的压缩包操作。
            CommandGroup(after: .pasteboard) {
                Button("移动到此处") {
                    model.moveClipboardIntoArchive()
                }
                .keyboardShortcut("v", modifiers: [.command, .option])
                .disabled(!model.canPasteIntoArchive)

                Divider()

                Button("删除") {
                    model.deleteSelectedEntries()
                }
                .keyboardShortcut(.delete, modifiers: [.command])
                .disabled(
                    !model.canEditCurrentArchive
                        || model.selection.isEmpty
                        || model.isBusy
                )
            }

            CommandMenu("压缩包") {
                Button("全部解压") {
                    model.extractAll()
                }
                .keyboardShortcut("e")
                .disabled(model.archive == nil || model.isBusy)

                Button("解压所选项目…") {
                    model.extractSelection()
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(model.selection.isEmpty || model.isBusy)

                Button("全部解压到…") {
                    model.extractToChosenDirectory(selectionOnly: false)
                }
                .keyboardShortcut("e", modifiers: [.command, .option])
                .disabled(model.archive == nil || model.isBusy)

                Button("解压所选项目到…") {
                    model.extractToChosenDirectory(selectionOnly: true)
                }
                .keyboardShortcut("e", modifiers: [.command, .option, .shift])
                .disabled(model.selection.isEmpty || model.isBusy)

                Divider()

                Button("新建文件夹…") {
                    model.createFolder()
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(!model.canEditCurrentArchive || model.isBusy)

                Button("用所选项目新建文件夹…") {
                    model.createFolderFromSelection()
                }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(!model.canEditCurrentArchive || model.isBusy || model.selection.isEmpty)

                Button("重命名压缩包…") {
                    model.renameCurrentArchive()
                }
                .disabled(model.archive == nil || model.isBusy || model.isDraftArchive)

                Button("批量重命名…") {
                    model.beginBatchRename()
                }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(
                    !model.canRenameArchiveEntries
                        || model.selection.isEmpty
                        || model.isBusy
                )

                Button("检查压缩包…") {
                    model.checkCurrentArchive()
                }
                .disabled(model.archive == nil || model.isBusy)

                Button("移除压缩包密码…") {
                    model.removeArchivePassword()
                }
                .disabled(model.archive == nil || model.isBusy || !(model.archive?.isEncrypted ?? false))

                Divider()

                Button("上一级") {
                    model.goUp()
                }
                .keyboardShortcut(.upArrow, modifiers: [.command])
                .disabled(!model.canGoUp)
            }

            CommandGroup(after: .toolbar) {
                Button("后退") {
                    model.goBackPath()
                }
                .keyboardShortcut("[", modifiers: [.command])
                .disabled(!model.canGoBackPath)

                Button("前进") {
                    model.goForwardPath()
                }
                .keyboardShortcut("]", modifiers: [.command])
                .disabled(!model.canGoForwardPath)

                Button("搜索…") {
                    NotificationCenter.default.post(name: .oneZipFocusSearch, object: nil)
                }
                .keyboardShortcut("f", modifiers: [.command])
                .disabled(model.archive == nil)

                Button("原地重命名") {
                    model.renameSelectedEntry()
                }
                .keyboardShortcut(.return, modifiers: [.command])
                .disabled(model.selection.count != 1 || model.archive == nil)

                Divider()

                ForEach(BrowserViewMode.allCases) { mode in
                    Button {
                        model.viewMode = mode
                    } label: {
                        Text(
                            model.viewMode == mode
                                ? "✓ \(mode.title)"
                                : mode.title
                        )
                    }
                    .disabled(model.archive == nil)
                }

                Divider()

                Button(
                    model.isInspectorVisible ? "隐藏详情" : "显示详情"
                ) {
                    model.requestInspectorVisibility(!model.isInspectorVisible)
                }
                .keyboardShortcut("i", modifiers: [.command, .option])

                Button(
                    model.showsAuxiliaryFiles ? "隐藏辅助项目" : "显示辅助项目"
                ) {
                    model.toggleAuxiliaryFilesVisibility()
                }
                .keyboardShortcut(".", modifiers: [.command, .shift])

                Divider()

                Menu("排序") {
                    ForEach(ArchiveSortField.allCases) { field in
                        Button {
                            model.setSort(field: field)
                        } label: {
                            Text(
                                "\(field.title)\(model.sortField == field ? (model.sortAscending ? " ↑" : " ↓") : "")"
                            )
                        }
                    }
                }
                .disabled(model.archive == nil)
            }

            CommandGroup(replacing: .help) {
                Button("快捷键一览") {
                    AppInfoPanels.showShortcuts()
                }
                Button("查看开源许可") {
                    AppInfoPanels.showLicenses()
                }
                Button("发送反馈…") {
                    AppInfoPanels.openFeedback()
                }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var keyMonitor: Any?
    private var statusItem: NSStatusItem?
    private var defaultsObserver: NSObjectProtocol?
    private var launchedWithOpenRequest = false
    private var recentURLSchemeRequests: [String: Date] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        let showInDock = UserDefaults.standard.object(forKey: "showInDock") as? Bool ?? true
        NSApp.setActivationPolicy(showInDock ? .regular : .accessory)
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        // 上次异常退出（崩溃/强杀）可能残留解压临时目录，启动时清掉。
        Task.detached(priority: .utility) {
            ArchiveEngine.cleanupStaleTemporaryDirectories()
        }
        Task {
            await PermissionStatusStore.shared.refresh()
        }
        installKeyboardMonitor()
        installStatusItemIfNeeded()
        SystemFeatures.start()
        NotificationCenter.default.addObserver(forName: .oneZipShowOnboarding, object: nil, queue: .main) { _ in
            Task { @MainActor in SystemFeatures.showOnboarding() }
        }
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.installStatusItemIfNeeded() }
        }
        if !launchedWithOpenRequest {
            Task { @MainActor in
                ArchiveWindowManager.shared.showSharedMainWindow()
            }
        }
    }

    @MainActor
    private func installStatusItemIfNeeded() {
        let shouldShow = UserDefaults.standard.bool(forKey: "showMenuBarIcon")
        if !shouldShow {
            if let statusItem {
                NSStatusBar.system.removeStatusItem(statusItem)
                self.statusItem = nil
            }
            return
        }
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "archivebox", accessibilityDescription: "OneZip")
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "打开 OneZip", action: #selector(statusOpen(_:)), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "创建压缩包…", action: #selector(statusCompress(_:)), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for item in menu.items { item.target = item.action == #selector(NSApplication.terminate(_:)) ? NSApp : self }
        item.menu = menu
        statusItem = item
    }

    @objc private func statusOpen(_ sender: Any?) {
        Task { @MainActor in
            WindowRegistry.shared.currentModel.showMainWindow()
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    @objc private func statusCompress(_ sender: Any?) {
        Task { @MainActor in
            WindowRegistry.shared.currentModel.beginPackaging()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        launchedWithOpenRequest = true
        let schemeURLs = urls.filter { $0.scheme == "onezip" }
        if !schemeURLs.isEmpty {
            for url in schemeURLs {
                handleURLScheme(url)
            }
            return
        }
        Task { @MainActor in
            ArchiveWindowManager.shared.handleOpenURLs(urls)
        }
    }

    // MARK: - 系统“编辑”菜单的响应链兜底（文本框自身优先处理）
    @objc func cut(_ sender: Any?) {
        Task { @MainActor in WindowRegistry.shared.currentModel.cutSelectedEntries() }
    }
    @objc func copy(_ sender: Any?) {
        Task { @MainActor in WindowRegistry.shared.currentModel.copySelectedEntries() }
    }
    @objc func paste(_ sender: Any?) {
        Task { @MainActor in WindowRegistry.shared.currentModel.pasteIntoArchive() }
    }
    @objc func selectAll(_ sender: Any?) {
        Task { @MainActor in WindowRegistry.shared.currentModel.selectAllVisible() }
    }
    @objc func undo(_ sender: Any?) {
        Task { @MainActor in WindowRegistry.shared.currentModel.undoArchiveEdit() }
    }
    @objc func redo(_ sender: Any?) {
        Task { @MainActor in WindowRegistry.shared.currentModel.redoArchiveEdit() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        MiniWindowController.shared.allModels.isEmpty
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            WindowRegistry.shared.currentModel.showMainWindow()
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        var seen: Set<ObjectIdentifier> = []
        let allModels = ([AppModel.shared] + WindowRegistry.shared.allModels() + MiniWindowController.shared.allModels)
            .filter { seen.insert(ObjectIdentifier($0)).inserted }
        let runningCount = ProgressCenter.shared.activeCount
        let runningModels = allModels.filter { $0.operation.isRunning }
        guard runningCount > 0 || !runningModels.isEmpty else {
            return .terminateNow
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "OneZip 正在执行 \(max(runningCount, 1)) 项任务"
        alert.informativeText = "可以等任务完成后自动退出，或立即退出（会取消未完成的任务）。"
        alert.addButton(withTitle: "等待完成并退出")
        alert.addButton(withTitle: "立即退出")
        alert.addButton(withTitle: "取消")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            ProgressCenter.shared.quitWhenFinished = true
            return .terminateLater
        case .alertSecondButtonReturn:
            for model in allModels {
                model.cancelOperation()
            }
            return .terminateNow
        default:
            return .terminateCancel
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        AppModel.shared.cleanupTemporaryFiles()
        for model in (WindowRegistry.shared.allModels() + MiniWindowController.shared.allModels)
            where model !== AppModel.shared {
            model.cleanupTemporaryFiles()
        }
        MiniWindowController.shared.closeAll()
        QuickLookCoordinator.shared.close()
    }

    @objc func browseWithOneZip(
        _ pasteboard: NSPasteboard,
        userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        guard ExtractionPreferences.serviceEnabled("browseWithOneZip") else { return }
        let urls = fileURLs(from: pasteboard)
        guard !urls.isEmpty else {
            error.pointee = "没有可用的文件。" as NSString
            return
        }
        Task { @MainActor in
            WindowRegistry.shared.currentModel.handleOpenURLs(urls)
        }
    }

    @objc func quickExtractWithOneZip(
        _ pasteboard: NSPasteboard,
        userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        guard ExtractionPreferences.serviceEnabled("quickExtractWithOneZip") else { return }
        let urls = fileURLs(from: pasteboard)
        guard !urls.isEmpty else {
            error.pointee = "没有可用的压缩包。" as NSString
            return
        }
        Task { @MainActor in
            WindowRegistry.shared.currentModel.quickExtractArchives(urls)
        }
    }

    @objc func compressWithOneZip(
        _ pasteboard: NSPasteboard,
        userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        guard ExtractionPreferences.serviceEnabled("compressWithOneZip") else { return }
        let urls = fileURLs(from: pasteboard)
        guard !urls.isEmpty else {
            error.pointee = "没有可用的文件。" as NSString
            return
        }
        Task { @MainActor in
            WindowRegistry.shared.currentModel.beginPackaging(with: urls)
        }
    }

    @objc func compressEachWithOneZip(
        _ pasteboard: NSPasteboard,
        userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        guard ExtractionPreferences.serviceEnabled("compressEachWithOneZip") else { return }
        let urls = fileURLs(from: pasteboard)
        guard !urls.isEmpty else {
            error.pointee = "没有可用的文件。" as NSString
            return
        }
        Task { @MainActor in
            WindowRegistry.shared.currentModel.beginPackaging(with: urls, preferPerItem: true)
        }
    }

    @objc func quickExtractToWithOneZip(
        _ pasteboard: NSPasteboard,
        userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        guard ExtractionPreferences.serviceEnabled("quickExtractToWithOneZip") else { return }
        let urls = fileURLs(from: pasteboard)
        guard !urls.isEmpty else {
            error.pointee = "没有可用的压缩包。" as NSString
            return
        }
        Task { @MainActor in
            WindowRegistry.shared.currentModel.quickExtractToChosenDirectory(urls)
        }
    }

    @objc func verifyWithOneZip(
        _ pasteboard: NSPasteboard,
        userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        guard ExtractionPreferences.serviceEnabled("verifyWithOneZip") else { return }
        let urls = fileURLs(from: pasteboard)
        guard !urls.isEmpty else {
            error.pointee = "没有可用的压缩包。" as NSString
            return
        }
        Task { @MainActor in
            WindowRegistry.shared.currentModel.verifyArchives(urls)
        }
    }

    @objc func compressPresetWithOneZip(
        _ pasteboard: NSPasteboard,
        userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        guard ExtractionPreferences.serviceEnabled("compressPresetWithOneZip") else { return }
        let urls = fileURLs(from: pasteboard)
        guard !urls.isEmpty else {
            error.pointee = "没有可用的文件。" as NSString
            return
        }
        Task { @MainActor in
            WindowRegistry.shared.currentModel.beginPackaging(
                with: urls,
                promptPresetSelection: true
            )
        }
    }

    private func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
    }

    private func handleURLScheme(_ url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return
        }
        let paths = (components.queryItems ?? [])
            .filter { $0.name == "path" }
            .compactMap(\.value)
        let indexValue = (components.queryItems ?? [])
            .first(where: { $0.name == "index" })?.value
        let presetValue = (components.queryItems ?? [])
            .first(where: { $0.name == "preset" })?.value
        let fileURLs = paths.map(URL.init(fileURLWithPath:))
        guard !fileURLs.isEmpty else { return }
        let requestKey = url.absoluteString

        Task { @MainActor in
            // 冷启动时 LaunchServices 可能重复投递同一条 URL Scheme 请求，1 秒内相同请求只处理一次。
            let now = Date()
            recentURLSchemeRequests = recentURLSchemeRequests.filter {
                now.timeIntervalSince($0.value) < 1.0
            }
            if recentURLSchemeRequests[requestKey] != nil { return }
            recentURLSchemeRequests[requestKey] = now
            switch components.host {
            case "browse":
                let archives = fileURLs.filter {
                    FileManager.default.fileExists(atPath: $0.path)
                        && (ArchiveFormat.archiveExtensions.contains($0.pathExtension.lowercased())
                            || DiskImageManager.shared.isDiskImage($0))
                }
                guard let first = archives.first else {
                    WindowRegistry.shared.currentModel.alert = AppAlert(
                        title: "无法打开",
                        message: "没有找到可打开的压缩包，或文件格式不受支持。"
                    )
                    return
                }
                ArchiveWindowManager.shared.handleOpenURLs([first])
            case "quick-extract":
                WindowRegistry.shared.currentModel.quickExtractArchives(fileURLs)
            case "quick-extract-to":
                WindowRegistry.shared.currentModel.quickExtractToChosenDirectory(fileURLs)
            case "verify":
                WindowRegistry.shared.currentModel.verifyArchives(fileURLs)
            case "extract-common":
                let dirs = ExtractionPreferences.commonDirectories
                if let indexValue, let index = Int(indexValue), dirs.indices.contains(index) {
                    WindowRegistry.shared.currentModel.quickExtractArchives(
                        fileURLs,
                        destinationParent: URL(fileURLWithPath: dirs[index], isDirectory: true)
                    )
                }
            case "compress":
                WindowRegistry.shared.currentModel.beginPackaging(with: fileURLs)
            case "compress-each":
                WindowRegistry.shared.currentModel.beginPackaging(with: fileURLs, preferPerItem: true)
            case "per-item":
                WindowRegistry.shared.currentModel.beginPackaging(with: fileURLs, preferPerItem: true)
            case "compress-default":
                if let preset = PackagingPresetStore.shared.defaultPreset {
                    WindowRegistry.shared.currentModel.createArchiveFromPreset(
                        sources: fileURLs,
                        preset: preset
                    )
                } else {
                    let builtIn = PackagingPreset(
                        name: PackagingPurpose.general.title,
                        settings: PackagingPurpose.general.settings()
                    )
                    WindowRegistry.shared.currentModel.createArchiveFromPreset(
                        sources: fileURLs,
                        preset: builtIn
                    )
                }
            case "compress-pinned":
                if let preset = PackagingPresetStore.shared.presets.first(where: \.isPinned) {
                    WindowRegistry.shared.currentModel.createArchiveFromPreset(
                        sources: fileURLs,
                        preset: preset
                    )
                } else {
                    WindowRegistry.shared.currentModel.alert = AppAlert(
                        title: "没有固定预设",
                        message: "请先在“设置 → 压缩 → 压缩预设”中固定一个预设，再使用“用固定预设压缩”。"
                    )
                }
            case "compress-preset":
                if let presetValue,
                   let preset = PackagingPresetStore.shared.presets.first(where: {
                       $0.id.uuidString.caseInsensitiveCompare(presetValue) == .orderedSame
                           || $0.name == presetValue
                   }) {
                    WindowRegistry.shared.currentModel.createArchiveFromPreset(
                        sources: fileURLs,
                        preset: preset
                    )
                } else {
                    WindowRegistry.shared.currentModel.beginPackaging(
                        with: fileURLs,
                        promptPresetSelection: true
                    )
                }
            default:
                break
            }
        }
    }

    private func installKeyboardMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let keyCode = event.keyCode
            let modifiers = event.modifierFlags
                .intersection(.deviceIndependentFlagsMask)
            let characters = event.charactersIgnoringModifiers?.lowercased()
            let handled = MainActor.assumeIsolated {
                guard NSApp.keyWindow?.sheetParent == nil,
                      !QuickLookCoordinator.shared.isVisible else {
                    return false
                }
                let responder = NSApp.keyWindow?.firstResponder
                let isEditingText = responder is NSTextView || responder is NSTextField
                let hasCommand = modifiers.contains(.command)
                let hasShift = modifiers.contains(.shift)
                let hasOption = modifiers.contains(.option)
                let hasControl = modifiers.contains(.control)

                let model = WindowRegistry.shared.currentModel
                let standardCommand = hasCommand
                    && !hasShift
                    && !hasOption
                    && !hasControl

                if standardCommand, characters == "w" {
                    WindowActions.close()
                    return true
                }
                if standardCommand, characters == "m" {
                    WindowActions.minimize()
                    return true
                }
                if standardCommand, characters == "h" {
                    WindowActions.hide()
                    return true
                }
                if standardCommand, characters == "q" {
                    WindowActions.quit()
                    return true
                }

                if isEditingText {
                    // 输入框聚焦时，应用自定义组合键不能抢键；标准文本编辑键交给文本框。
                    if hasCommand, hasShift, !hasOption, !hasControl, characters == "n" {
                        return true
                    }
                    if hasCommand, !hasShift, !hasOption, !hasControl,
                       characters == "r" {
                        return true
                    }
                    if hasCommand, hasOption, !hasShift, !hasControl, characters == "r" {
                        return true
                    }
                    if hasCommand, !hasShift, !hasOption, !hasControl,
                       keyCode == 36 || keyCode == 76 {
                        return true
                    }
                    if hasCommand, !hasShift, !hasOption, !hasControl,
                       keyCode == 51 || keyCode == 117 {
                        _ = responder?.tryToPerform(NSSelectorFromString("deleteToBeginningOfLine:"), with: nil)
                        return true
                    }
                    return false
                }
                if hasCommand, hasShift, !hasOption, !hasControl,
                   characters == "n" {
                    model.createFolder()
                    return true
                }
                if hasCommand, !hasShift, !hasOption, !hasControl,
                   characters == "f" {
                    NotificationCenter.default.post(name: .oneZipFocusSearch, object: nil)
                    return true
                }
                if hasCommand, hasOption, !hasShift, !hasControl,
                   characters == "r" {
                    model.beginBatchRename()
                    return true
                }
                if hasCommand, !hasShift, !hasOption, !hasControl,
                   characters == "r" {
                    if let archive = model.archive {
                        Task { await model.openArchive(archive.url) }
                    }
                    return true
                }
                let normalizedKeyModifiers = modifiers.subtracting([.numericPad, .function])
                if model.viewMode == .columns,
                   !HoverPreviewSession.shared.isActive,
                   normalizedKeyModifiers.isEmpty || normalizedKeyModifiers == .shift {
                    if keyCode == 125 || keyCode == 126 {
                        model.keyboardMoveSelection(
                            delta: keyCode == 125 ? 1 : -1,
                            extend: normalizedKeyModifiers == .shift
                        )
                        return true
                    }
                    if normalizedKeyModifiers.isEmpty, keyCode == 123 || keyCode == 124 {
                        NotificationCenter.default.post(
                            name: .oneZipColumnsArrowKey,
                            object: nil,
                            userInfo: ["keyCode": keyCode]
                        )
                        return true
                    }
                }
                if modifiers.isEmpty, keyCode == 125 || keyCode == 126 {
                    model.keyboardMoveSelection(delta: keyCode == 125 ? 1 : -1, extend: false)
                    return true
                }
                if modifiers == .shift, keyCode == 125 || keyCode == 126 {
                    model.keyboardMoveSelection(delta: keyCode == 125 ? 1 : -1, extend: true)
                    return true
                }
                if modifiers.isEmpty || modifiers == .shift,
                   [115, 116, 119, 121].contains(keyCode) {
                    let extend = modifiers == .shift
                    switch keyCode {
                    case 115: model.keyboardJumpSelection(delta: nil, to: 0, extend: extend)
                    case 119: model.keyboardJumpSelection(delta: nil, to: max(0, model.visibleEntries.count - 1), extend: extend)
                    case 116: model.keyboardJumpSelection(delta: -20, to: nil, extend: extend)
                    default: model.keyboardJumpSelection(delta: 20, to: nil, extend: extend)
                    }
                    return true
                }
                if modifiers.isEmpty,
                   [123, 124, 125, 126].contains(keyCode),
                   HoverPreviewSession.shared.isActive {
                    let step = (keyCode == 123 || keyCode == 126) ? -1 : 1
                    model.movePreviewTarget(step: step)
                    return true
                }
                if hasCommand, hasOption, !hasShift, !hasControl,
                   characters == "v" {
                    model.moveClipboardIntoArchive()
                    return true
                }
                if hasCommand, !hasShift, !hasOption, !hasControl,
                   characters == "z" {
                    model.undoArchiveEdit()
                    return true
                }
                if hasCommand, hasShift, !hasOption, !hasControl,
                   characters == "z" {
                    model.redoArchiveEdit()
                    return true
                }
                if hasCommand, !hasShift, !hasOption, !hasControl,
                   characters == "a" {
                    model.selectAllVisible()
                    return true
                }
                if hasCommand, !hasShift, !hasOption, !hasControl,
                   characters == "x" {
                    model.cutSelectedEntries()
                    return true
                }
                if hasCommand, !hasShift, !hasOption, !hasControl,
                   characters == "c" {
                    model.copySelectedEntries()
                    return true
                }
                if hasCommand, !hasShift, !hasOption, !hasControl,
                   characters == "v" {
                    model.pasteIntoArchive()
                    return true
                }
                if hasCommand, !hasShift, !hasOption, !hasControl,
                   characters == "i",
                   let entry = model.selectedEntries.first {
                    model.showInfo(for: entry)
                    return true
                }
                if hasCommand, !hasShift, !hasOption, !hasControl,
                   keyCode == 51 || keyCode == 117 {
                    model.deleteSelectedEntries()
                    return true
                }
                if hasCommand, !hasShift, !hasOption, !hasControl,
                   keyCode == 126 {
                    model.goUp()
                    return true
                }
                if hasCommand, !hasShift, !hasOption, !hasControl,
                   keyCode == 36 || keyCode == 76 {
                    model.renameSelectedEntry()
                    return true
                }
                if modifiers.isEmpty, keyCode == 36 || keyCode == 76 {
                    model.renameSelectedEntry()
                    return true
                }
                if hasCommand, !hasShift, !hasOption, !hasControl,
                   keyCode == 125 {
                    model.performPrimaryFlowAction()
                    return true
                }
                if modifiers.isEmpty, keyCode == 53 {
                    model.selection = []
                    model.clearArchiveClipboard()
                    return true
                }
                if modifiers.isEmpty, keyCode == 49,
                   let entry = model.selectedEntries.first,
                   !entry.isDirectory {
                    model.preview(entry)
                    return true
                }
                return false
            }
            return handled ? nil : event
        }
    }
}


extension Notification.Name {
    static let oneZipFocusSearch = Notification.Name("oneZipFocusSearch")
}
