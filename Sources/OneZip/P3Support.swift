import AppKit
import OneZipCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 解压完成后的设置

enum ArchivePostExtractAction: String, CaseIterable, Identifiable {
    case keep
    case trash
    case ask

    var id: String { rawValue }
    var title: String {
        switch self {
        case .keep: return "始终保留原压缩包"
        case .trash: return "始终移入废纸篓"
        case .ask: return "每次询问"
        }
    }
}

enum ExtractionPreferences {
    static let postExtractKey = "postExtractArchiveAction"
    static let autoCloseKey = "autoCloseArchiveAfterExtract"
    static let filterJunkKey = "extractFilterJunkFiles"
    static let parallelZIPKey = "parallelZIPExtraction"
    static let cpuLimitKey = "extractionCPULimit"
    static let commonDirectoriesKey = "commonExtractionDirectories"
    static let serviceTogglesKey = "finderServiceToggles"

    static var postExtractAction: ArchivePostExtractAction {
        ArchivePostExtractAction(rawValue: UserDefaults.standard.string(forKey: postExtractKey) ?? "") ?? .keep
    }

    static var autoClose: Bool {
        UserDefaults.standard.object(forKey: autoCloseKey) as? Bool ?? false
    }

    static var filterJunk: Bool {
        UserDefaults.standard.object(forKey: filterJunkKey) as? Bool ?? true
    }

    static var parallelZIP: Bool {
        UserDefaults.standard.object(forKey: parallelZIPKey) as? Bool ?? true
    }

    static var cpuLimit: Int {
        let value = UserDefaults.standard.integer(forKey: cpuLimitKey)
        return value <= 0 ? ProcessInfo.processInfo.activeProcessorCount : value
    }

    static var commonDirectories: [String] {
        get { UserDefaults.standard.stringArray(forKey: commonDirectoriesKey) ?? [] }
        set {
            UserDefaults.standard.set(newValue, forKey: commonDirectoriesKey)
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("OneZip", isDirectory: true)
            try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            let url = support.appendingPathComponent("common-extraction-dirs.json")
            if let data = try? JSONEncoder().encode(newValue) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    static func serviceEnabled(_ id: String) -> Bool {
        let dict = UserDefaults.standard.dictionary(forKey: serviceTogglesKey) as? [String: Bool]
        return dict?[id] ?? true
    }
}

// MARK: - 压缩包检验结果

struct VerificationItem: Identifiable {
    let id = UUID()
    let url: URL
    let outcome: Outcome
    let detail: String

    enum Outcome: String {
        case passed, failed, incomplete

        var title: String {
            switch self {
            case .passed: return "通过"
            case .failed: return "不通过"
            case .incomplete: return "未完成"
            }
        }
        var color: Color {
            switch self {
            case .passed: return .green
            case .failed: return .red
            case .incomplete: return .orange
            }
        }
        var systemImage: String {
            switch self {
            case .passed: return "checkmark.seal.fill"
            case .failed: return "xmark.octagon.fill"
            case .incomplete: return "exclamationmark.triangle.fill"
            }
        }
    }
}

struct VerificationResult: Identifiable {
    let id = UUID()
    let items: [VerificationItem]
    let startedAt = Date()

    var summary: String {
        let passed = items.filter { $0.outcome == .passed }.count
        let failed = items.filter { $0.outcome == .failed }.count
        let incomplete = items.filter { $0.outcome == .incomplete }.count
        return "通过 \(passed) · 不通过 \(failed) · 未完成 \(incomplete)"
    }
}

struct VerificationResultView: View {
    let result: VerificationResult
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("压缩包检验结果").font(.title2.weight(.semibold))
                    Text(result.summary).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭", action: onClose)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(result.items) { item in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: item.outcome.systemImage)
                                .foregroundStyle(item.outcome.color)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(item.url.lastPathComponent).font(.body.weight(.medium))
                                    Spacer()
                                    Text(item.outcome.title)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(item.outcome.color)
                                }
                                Text(item.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(10)
                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
        }
        .padding(22)
        .frame(width: 560, height: 420)
    }
}

@MainActor
enum P3Panels {
    private static var windows: [NSWindow] = []

    static func showVerification(_ result: VerificationResult) {
        let view = VerificationResultView(result: result) {
            windows.first(where: { $0.isKeyWindow })?.close()
        }
        let controller = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: controller)
        window.title = "压缩包检验结果"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 560, height: 420))
        window.center()
        window.isReleasedWhenClosed = false
        windows.append(window)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

// MARK: - 访达扩展修复 / 移动存储

enum FinderExtensionManager {
    static let bundleID = "local.liu.onezip.FinderSync"

    static func isRegistered() -> Bool {
        run("/usr/bin/pluginkit", ["-m", "-A", "-i", bundleID]).contains(bundleID)
    }

    static func isEnabled() -> Bool {
        let output = run("/usr/bin/pluginkit", ["-m", "-i", bundleID])
        return output.contains("(enabled)") || (!output.isEmpty && !output.contains("(disabled)"))
    }

    static func signatureValid() -> Bool {
        let appex = "/Applications/OneZip.app/Contents/PlugIns/OneZipFinderSync.appex"
        guard FileManager.default.fileExists(atPath: appex) else { return false }
        return run("/usr/bin/codesign", ["--verify", "--deep", "--strict", appex]).isEmpty
    }

    @discardableResult
    static func repair(restartFinder: Bool = true) -> String {
        let appex = "/Applications/OneZip.app/Contents/PlugIns/OneZipFinderSync.appex"
        guard FileManager.default.fileExists(atPath: appex) else {
            return "未找到 Finder 扩展。请先运行 scripts/build-extensions.sh 安装扩展。"
        }
        _ = run("/usr/bin/pluginkit", ["-a", appex])
        _ = run("/usr/bin/pluginkit", ["-e", "use", "-i", bundleID])
        if restartFinder {
            _ = run("/usr/bin/killall", ["Finder"])
        }
        let registered = isRegistered()
        let signed = signatureValid()
        return registered && signed
            ? "已重新注册 Finder 扩展并重启访达。"
            : "已尝试修复，但注册或签名检查未通过，请重新运行 scripts/build-extensions.sh。"
    }

    private static func run(_ path: String, _ args: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        } catch {
            return ""
        }
    }
}

// MARK: - 文件关联管理

enum FileAssociationManager {
    static let managedExtensions = [
        "zip", "zipx", "7z", "rar", "cbr", "tar", "tgz", "tbz", "tbz2",
        "txz", "gz", "gzip", "bz2", "bzip2", "xz", "lzma", "lz", "jar",
        "apk", "cab", "cpio", "arj", "lha", "lzh", "xar", "rpm", "msi", "pkg",
        "001", "002", "z01", "z02", "z03", "z04", "z05", "r00", "r01",
        "dmg", "iso", "war", "itz", "wim", "swm", "esd", "lz4", "zst", "tzst",
        "cbz", "cbt", "cb7", "ear", "epub", "xpi", "nupkg", "whl", "ipa", "vsix", "appx"
    ]

    static func currentAppName(for ext: String) -> String {
        guard let type = UTType(filenameExtension: ext) else { return "无关联" }
        guard let url = NSWorkspace.shared.urlForApplication(toOpen: type) else { return "未关联" }
        return url.deletingPathExtension().lastPathComponent
    }

    static func isOneZipDefault(for ext: String) -> Bool {
        currentAppName(for: ext).lowercased() == "onezip"
    }

    static func setDefault(for extensions: [String], appURL: URL) async -> String {
        var ok = 0
        var failed: [String] = []
        for ext in extensions {
            guard let type = UTType(filenameExtension: ext) else { continue }
            let error: Error? = await withCheckedContinuation { continuation in
                NSWorkspace.shared.setDefaultApplication(at: appURL, toOpen: type) { error in
                    continuation.resume(returning: error)
                }
            }
            if error == nil {
                ok += 1
            } else {
                failed.append(".\(ext)")
            }
        }
        if failed.isEmpty {
            return "已为 \(ok) 个扩展名设置默认打开方式。"
        }
        return LF(
            "已设置 %lld 个，失败：%@。可在系统设置 > 桌面与程序坞中确认。",
            ok,
            failed.joined(separator: "、")
        )
    }

    static func resetToOneZip(for extensions: [String]) async -> String {
        await setDefault(for: extensions, appURL: URL(fileURLWithPath: "/Applications/OneZip.app"))
    }
}

// MARK: - 磁盘映像

struct DiskImageVolume: Identifiable {
    let id = UUID()
    let sourceURL: URL
    let mountURL: URL
    let deviceEntry: String?
    let format: String
}

@MainActor
final class DiskImageManager: ObservableObject {
    static let shared = DiskImageManager()
    @Published var mounted: [DiskImageVolume] = []
    private var licenseApproved: Set<String> = []

    func isDiskImage(_ url: URL) -> Bool {
        ["dmg", "iso"].contains(url.pathExtension.lowercased())
    }

    func mount(_ url: URL, acceptLicense: Bool = false) -> DiskImageVolume? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        var args = ["attach", url.path, "-readonly", "-nobrowse", "-noautoopen", "-noverify", "-plist"]
        if acceptLicense { args.append("-acceptlicense") }
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            guard process.terminationStatus == 0,
                  let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                  let entities = plist["system-entities"] as? [[String: Any]] else {
                let message = String(data: data, encoding: .utf8) ?? ""
                if message.lowercased().contains("license"), !acceptLicense {
                    return mount(url, acceptLicense: true)
                }
                return nil
            }
            guard let mountPath = entities.compactMap({ $0["mount-point"] as? String }).first else { return nil }
            let device = entities.compactMap({ $0["dev-entry"] as? String }).first
            let volume = DiskImageVolume(
                sourceURL: url,
                mountURL: URL(fileURLWithPath: mountPath, isDirectory: true),
                deviceEntry: device,
                format: url.pathExtension.uppercased()
            )
            if !mounted.contains(where: { $0.mountURL == volume.mountURL }) {
                mounted.append(volume)
            }
            return volume
        } catch {
            return nil
        }
    }

    func eject(_ volume: DiskImageVolume) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = ["detach", volume.deviceEntry ?? volume.mountURL.path, "-force"]
        try? process.run()
        process.waitUntilExit()
        mounted.removeAll { $0.id == volume.id }
    }

    func ejectAll() {
        for volume in mounted { eject(volume) }
    }
}

// MARK: - 快速安装

struct DiskImageBrowserModel: Identifiable {
    let id = UUID()
    let volume: DiskImageVolume
    var items: [URL]
    var selected: URL?
}

struct DiskImageBrowserView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject private var themeAccent: ThemeAccentStore
    let browser: DiskImageBrowserModel
    let onClose: () -> Void
    @State private var items: [URL] = []
    @State private var selection: URL?
    @State private var filteredCount = 0
    @State private var dropTargeted = false
    @State private var installStatus: String?
    @State private var installTargetPath: String = "/Applications"

    private static let layoutNames: Set<String> = [
        "applications", "应用", "应用程序", "background", "背景", "volumeicon.icns",
        ".background", ".ds_store", ".fseventsd", ".spotlight-v100", ".trashes",
        "desktop.ini", "autorun.inf", "icon\r"
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(browser.volume.sourceURL.lastPathComponent).font(.title2.weight(.semibold))
                    Text("磁盘映像 · 已只读挂载：\(browser.volume.mountURL.path)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("卸载并关闭") {
                    DiskImageManager.shared.eject(browser.volume)
                    onClose()
                }
            }

            HStack {
                Text("安装位置").font(.caption).foregroundStyle(.secondary)
                Picker("安装位置", selection: $installTargetPath) {
                    Text("应用程序 (/Applications)").tag("/Applications")
                    Text("用户应用程序 (~/Applications)").tag(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path)
                    Text("自定义…").tag("__custom__")
                }
                .labelsHidden()
                .onChange(of: installTargetPath) { _, value in
                    if value == "__custom__" {
                        let panel = NSOpenPanel()
                        panel.title = "选择安装目标文件夹"
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.canCreateDirectories = true
                        if panel.runModal() == .OK, let url = panel.url {
                            installTargetPath = url.path
                        } else {
                            installTargetPath = "/Applications"
                        }
                    }
                }
                Text(installTargetPath).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }

            HStack(spacing: 10) {
                Image(systemName: dropTargeted ? "arrow.down.app.fill" : "arrow.down.app")
                    .font(.system(size: 26))
                    .foregroundStyle(dropTargeted ? OneZipTheme.accent : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("拖放安装区").font(.headline)
                    Text("可一次拖入多个 .app / .pkg，安装到上方所选位置；同名应用会先询问是否替换。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(dropTargeted ? OneZipTheme.accent.opacity(0.12) : Color(nsColor: .controlBackgroundColor).opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(dropTargeted ? OneZipTheme.accent : Color.secondary.opacity(0.3), style: StrokeStyle(lineWidth: 1.5, dash: [6]))
            )
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                handleDrop(providers)
            }

            if filteredCount > 0 {
                Text("已隐藏 \(filteredCount) 个布局/隐藏项目（背景图、.DS_Store、Applications 替身等）。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            List(items, id: \.self, selection: $selection) { url in
                HStack {
                    Image(systemName: Self.iconName(for: url))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(url.lastPathComponent)
                        if let size = Self.sizeText(for: url) {
                            Text(size).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if Self.isInstallable(url) {
                        Button("安装") {
                            install(url)
                        }
                        .controlSize(.small)
                    }
                }
                .tag(url)
                .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
            }
            HStack {
                Text(installStatus ?? "选择应用或安装包后点击“安装”，也可把应用拖到上方安装区。")
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer()
                Button("解压磁盘映像…") {
                    let panel = NSOpenPanel()
                    panel.title = "解压磁盘映像到"
                    panel.prompt = "解压到此处"
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.canCreateDirectories = true
                    if panel.runModal() == .OK, let destination = panel.url {
                        model.quickExtractArchives([browser.volume.sourceURL], destinationParent: destination)
                        onClose()
                    }
                }
                Button("打开挂载位置") {
                    NSWorkspace.shared.open(browser.volume.mountURL)
                }
            }
        }
        .padding(20)
        .frame(width: 640, height: 470)
        .onAppear { reloadItems() }
    }

    private func reloadItems() {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: browser.volume.mountURL,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isHiddenKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        var kept: [URL] = []
        var hidden = 0
        for url in urls {
            let name = url.lastPathComponent.lowercased()
            let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isHiddenKey])
            let isLink = values?.isSymbolicLink ?? false
            let isHidden = values?.isHidden ?? false
            // 过滤布局项目：隐藏文件、背景图、Applications 替身（拖放安装区已提供等效入口）
            if isHidden
                || name.hasPrefix(".")
                || name.hasPrefix("._")
                || Self.layoutNames.contains(name)
                || (isLink && name == "applications") {
                hidden += 1
                continue
            }
            kept.append(url)
        }
        items = kept.sorted {
            let a = $0.lastPathComponent.lowercased()
            let b = $1.lastPathComponent.lowercased()
            return a < b
        }
        filteredCount = hidden
    }

    private static func isInstallable(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "app" || ext == "pkg"
    }

    private static func iconName(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "app": return "app.badge"
        case "pkg": return "shippingbox"
        case "txt", "rtf", "pdf": return "doc.text"
        case "dmg", "iso": return "opticaldisc"
        default:
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            return isDir.boolValue ? "folder" : "doc"
        }
    }

    private static func sizeText(for url: URL) -> String? {
        guard let size = (try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey]))?.totalFileAllocatedSize
            ?? (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
              size > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for provider in providers {
            guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { continue }
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let direct = item as? URL {
                    url = direct
                } else {
                    url = nil
                }
                if let url {
                    lock.lock(); urls.append(url); lock.unlock()
                }
            }
        }
        group.notify(queue: .main) {
            guard !urls.isEmpty else {
                installStatus = "只支持拖入 .app 或 .pkg 文件。"
                return
            }
            installBatch(urls.sorted { $0.path < $1.path })
        }
        return true
    }

    private func installBatch(_ urls: [URL]) {
        DispatchQueue.main.async {
            var installed = 0
            for url in urls {
                if installOne(url) { installed += 1 }
            }
            if installed > 0 {
                installStatus = "已安装 \(installed) 项到 \(installTargetPath)。"
            }
        }
    }

    @discardableResult
    private func installOne(_ url: URL) -> Bool {
        guard Self.isInstallable(url) else {
            installStatus = "“\(url.lastPathComponent)”不是可安装的 .app 或 .pkg。"
            return false
        }
        if url.pathExtension.lowercased() == "pkg" {
            Task { await model.installFromDiskImage(url) }
            return true
        }
        let fm = FileManager.default
        let targetDir = URL(fileURLWithPath: installTargetPath, isDirectory: true)
        do {
            try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
        } catch {
            installStatus = "无法创建目标文件夹：\(error.localizedDescription)"
            return false
        }
        let dest = targetDir.appendingPathComponent(url.lastPathComponent)
        if fm.fileExists(atPath: dest.path) {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "替换“\(url.lastPathComponent)”？"
            alert.informativeText = "目标位置已存在同名应用：\n\(dest.path)\n是否替换？原应用将移到废纸篓。"
            alert.addButton(withTitle: "替换")
            alert.addButton(withTitle: "跳过")
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
            do {
                try fm.trashItem(at: dest, resultingItemURL: nil)
            } catch {
                installStatus = "无法移走旧应用：\(error.localizedDescription)"
                return false
            }
        }
        do {
            try fm.copyItem(at: url, to: dest)
            installStatus = "已安装：\(url.lastPathComponent) → \(dest.path)"
            return true
        } catch {
            installStatus = "安装“\(url.lastPathComponent)”失败：\(error.localizedDescription)"
            return false
        }
    }

    private func install(_ url: URL) {
        _ = installOne(url)
    }
}

// MARK: - 错误详情

@MainActor
enum ErrorDetailsDialog {
    static func show(title: String, message: String, code: String, request: String, affected: [String], detail: String, retry: (() -> Void)? = nil) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        let text = LF(
            "错误代码：%@\n请求：%@\n受影响文件：\n%@\n错误详情：\n%@",
            code,
            request,
            affected.isEmpty ? L("（无）") : affected.joined(separator: "\n"),
            detail.isEmpty ? L("（无）") : detail
        )
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: 170))
        scroll.hasVerticalScroller = true
        let textView = NSTextView(frame: scroll.bounds)
        textView.isEditable = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.string = text
        scroll.documentView = textView
        alert.accessoryView = scroll
        alert.addButton(withTitle: retry == nil ? "好" : "重试")
        alert.addButton(withTitle: "拷贝详情")
        if retry != nil { alert.addButton(withTitle: "关闭") }
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if retry != nil, response == .alertFirstButtonReturn {
            retry?()
        } else if (retry == nil && response == .alertSecondButtonReturn) || (retry != nil && response == .alertSecondButtonReturn) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }
}

final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: URL
    init(_ value: URL) { self.value = value }
    var url: URL {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}

final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int: Double] = [:]
    private let count: Int
    init(count: Int) { self.count = count }
    func update(_ index: Int, _ value: Double) -> Double {
        lock.lock()
        values[index] = value
        let sum = values.values.reduce(0, +)
        lock.unlock()
        return sum / Double(max(1, count))
    }
}

final class ExtractionOutcomeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: (url: URL, filtered: Int)
    init(_ value: (url: URL, filtered: Int)) { self.value = value }
    var outcome: (url: URL, filtered: Int) {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}
