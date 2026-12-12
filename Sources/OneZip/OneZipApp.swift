@preconcurrency import AppKit
import SwiftUI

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
        mainWindow?.level = pinned ? .floating : .normal
    }

    static func quit() {
        NSApp.terminate(nil)
    }
}

@main
struct OneZipApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        Window("OneZip", id: "main") {
            MainWindowView(model: model)
        }
        .defaultSize(width: 1000, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开压缩包…") {
                    model.chooseArchive()
                }
                .keyboardShortcut("o")

                Button("批量解压…") {
                    model.chooseArchivesForBatchExtraction()
                }

                Button("创建压缩包…") {
                    model.beginPackaging()
                }
                .keyboardShortcut("n")

                if !model.recentArchives.isEmpty {
                    Menu("最近打开") {
                        ForEach(model.recentArchives, id: \.self) { url in
                            Button(url.lastPathComponent) {
                                Task { await model.openArchive(url) }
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

            CommandGroup(replacing: .pasteboard) {
                Button("剪切") {
                    model.cutSelectedEntries()
                }
                .disabled(
                    !model.canEditCurrentArchive
                        || model.selection.isEmpty
                        || model.isBusy
                )

                Button("复制") {
                    model.copySelectedEntries()
                }
                .disabled(
                    !model.canEditCurrentArchive
                        || model.selection.isEmpty
                        || model.isBusy
                )

                Button("粘贴") {
                    model.pasteIntoArchive()
                }
                .disabled(!model.canPasteIntoArchive)

                Divider()

                Button("删除") {
                    model.deleteSelectedEntries()
                }
                .disabled(
                    !model.canEditCurrentArchive
                        || model.selection.isEmpty
                        || model.isBusy
                )

                Button("全选") {
                    model.selectAllVisible()
                }
                .disabled(model.visibleEntries.isEmpty)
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
                .disabled(model.archive == nil || model.isBusy)

                Button("解压所选项目到…") {
                    model.extractToChosenDirectory(selectionOnly: true)
                }
                .disabled(model.selection.isEmpty || model.isBusy)

                Divider()

                Button("新建文件夹…") {
                    model.createFolder()
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(!model.canEditCurrentArchive || model.isBusy)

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

                Divider()

                Button("上一级") {
                    model.goUp()
                }
                .keyboardShortcut(.upArrow, modifiers: [.command])
                .disabled(!model.canGoUp)
            }

            CommandGroup(after: .toolbar) {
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
        }

        Settings {
            SettingsView()
                .frame(width: 540, height: 500)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var keyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.setActivationPolicy(.regular)
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        Task {
            await PermissionStatusStore.shared.refresh()
        }
        installKeyboardMonitor()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let schemeURLs = urls.filter { $0.scheme == "onezip" }
        if !schemeURLs.isEmpty {
            for url in schemeURLs {
                handleURLScheme(url)
            }
            return
        }
        Task { @MainActor in
            AppModel.shared.handleOpenURLs(urls)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard AppModel.shared.operation.isRunning else {
            return .terminateNow
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "OneZip 正在执行操作"
        alert.informativeText = "退出会取消当前操作。确定要退出吗？"
        alert.addButton(withTitle: "退出")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else {
            return .terminateCancel
        }
        AppModel.shared.cancelOperation()
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        AppModel.shared.cleanupTemporaryFiles()
        QuickLookCoordinator.shared.close()
    }

    @objc func browseWithOneZip(
        _ pasteboard: NSPasteboard,
        userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        let urls = fileURLs(from: pasteboard)
        guard !urls.isEmpty else {
            error.pointee = "没有可用的文件。" as NSString
            return
        }
        Task { @MainActor in
            AppModel.shared.handleOpenURLs(urls)
        }
    }

    @objc func quickExtractWithOneZip(
        _ pasteboard: NSPasteboard,
        userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        let urls = fileURLs(from: pasteboard)
        guard !urls.isEmpty else {
            error.pointee = "没有可用的压缩包。" as NSString
            return
        }
        Task { @MainActor in
            AppModel.shared.quickExtractArchives(urls)
        }
    }

    @objc func compressWithOneZip(
        _ pasteboard: NSPasteboard,
        userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        let urls = fileURLs(from: pasteboard)
        guard !urls.isEmpty else {
            error.pointee = "没有可用的文件。" as NSString
            return
        }
        Task { @MainActor in
            AppModel.shared.beginPackaging(with: urls)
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
        let fileURLs = paths.map(URL.init(fileURLWithPath:))
        guard !fileURLs.isEmpty else { return }

        Task { @MainActor in
            switch components.host {
            case "browse":
                AppModel.shared.handleOpenURLs(fileURLs)
            case "quick-extract":
                AppModel.shared.quickExtractArchives(fileURLs)
            case "compress":
                AppModel.shared.beginPackaging(with: fileURLs)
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

                let model = AppModel.shared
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

                if hasCommand, hasShift, !hasOption, !hasControl,
                   characters == "n" {
                    model.createFolder()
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
                if isEditingText {
                    return false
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
                   keyCode == 123 {
                    model.goUp()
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
