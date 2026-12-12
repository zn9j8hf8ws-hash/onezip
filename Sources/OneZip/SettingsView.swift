import AppKit
import OneZipCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @StateObject private var permissions = PermissionStatusStore.shared
    @AppStorage("revealAfterExtract") private var revealAfterExtract = true
    @AppStorage("directExtractOnOpen") private var directExtractOnOpen = false
    @AppStorage("defaultExtractionLocation")
    private var defaultExtractionLocation = ExtractionLocation.archiveFolder.rawValue
    @AppStorage("customExtractionDirectory")
    private var customExtractionDirectory = ""
    @AppStorage("defaultConflictPolicy")
    private var defaultConflictPolicy = ArchiveConflictPolicy.ask.rawValue
    @AppStorage("defaultArchiveFormat")
    private var defaultArchiveFormat = ArchiveFormat.zip.rawValue
    @AppStorage("defaultCompressionLevel")
    private var defaultCompressionLevel = CompressionLevel.normal.rawValue
    @AppStorage("defaultFilterAuxiliaryFiles")
    private var defaultFilterAuxiliaryFiles = true
    @AppStorage("defaultWindowsFriendlyNames")
    private var defaultWindowsFriendlyNames = true
    @AppStorage("defaultMainView")
    private var defaultMainView = BrowserViewMode.icons.rawValue
    @AppStorage("iconColumns") private var iconColumns = 4
    @AppStorage("windowAlwaysOnTop") private var windowAlwaysOnTop = false
    @AppStorage("hoverPreviewEnabled") private var hoverPreviewEnabled = false
    @AppStorage("hoverPreviewDelay") private var hoverPreviewDelay = 1.0
    @AppStorage("saveArchivePasswords") private var saveArchivePasswords = false
    @AppStorage("touchIDPasswords") private var touchIDPasswords = false
    @AppStorage("appearanceMode") private var appearanceMode = AppAppearance.system.rawValue
    @AppStorage("removeQuarantineAfterExtract") private var removeQuarantineAfterExtract = false
    @State private var associationStatus: String?
    @State private var cacheStatus: String?

    var body: some View {
        Form {
            Section("打开方式") {
                Toggle("双击压缩包直接解压", isOn: $directExtractOnOpen)
                Picker("默认视图", selection: $defaultMainView) {
                    ForEach(BrowserViewMode.allCases) { mode in
                        Label(mode.title, systemImage: mode.systemImage)
                            .tag(mode.rawValue)
                    }
                }
            }

            Section("外观") {
                Picker("主题", selection: $appearanceMode) {
                    ForEach(AppAppearance.allCases) { appearance in
                        Text(appearance.title).tag(appearance.rawValue)
                    }
                }
                HStack {
                    Text("图标每行数量")
                    Slider(
                        value: Binding(
                            get: { Double(iconColumns) },
                            set: { iconColumns = Int($0.rounded()) }
                        ),
                        in: 3...8,
                        step: 1
                    )
                    Text("\(iconColumns)")
                        .monospacedDigit()
                        .frame(width: 20, alignment: .trailing)
                }
            }

            Section("解压") {
                Picker("默认解压位置", selection: $defaultExtractionLocation) {
                    ForEach(ExtractionLocation.allCases) { location in
                        Text(location.title).tag(location.rawValue)
                    }
                }
                if defaultExtractionLocation == ExtractionLocation.custom.rawValue {
                    HStack {
                        Text(customExtractionDirectory.isEmpty
                            ? "尚未选择"
                            : customExtractionDirectory)
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("选择…") {
                            chooseExtractionDirectory()
                        }
                        .controlSize(.small)
                    }
                }
                Toggle("在访达中显示解压结果", isOn: $revealAfterExtract)
                Picker("添加文件时同名项目", selection: $defaultConflictPolicy) {
                    ForEach(ArchiveConflictPolicy.allCases) { policy in
                        Text(policy.title).tag(policy.rawValue)
                    }
                }
            }

            Section("压缩") {
                Picker("默认格式", selection: $defaultArchiveFormat) {
                    ForEach(ArchiveFormat.allCases, id: \.self) { format in
                        Text(format.title).tag(format.rawValue)
                    }
                }
                Picker("默认压缩强度", selection: $defaultCompressionLevel) {
                    ForEach(CompressionLevel.allCases, id: \.self) { level in
                        Text(compressionLevelTitle(level)).tag(level.rawValue)
                    }
                }
                Toggle("默认过滤辅助文件", isOn: $defaultFilterAuxiliaryFiles)
                Toggle("默认修复 Windows 文件名", isOn: $defaultWindowsFriendlyNames)
            }

            Section("预览与缓存") {
                Toggle("保持窗口置顶", isOn: $windowAlwaysOnTop)
                Toggle("鼠标停留时显示预览", isOn: $hoverPreviewEnabled)
                HStack {
                    Text("预览延迟")
                    Slider(value: $hoverPreviewDelay, in: 1...3, step: 0.1)
                    Text(String(format: "%.1f 秒", hoverPreviewDelay))
                        .monospacedDigit()
                        .frame(width: 54, alignment: .trailing)
                }
                .disabled(!hoverPreviewEnabled)
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("清理普通预览缓存")
                        Text("缩略图和诊断日志会保留。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("清理") {
                        AppModel.shared.clearPreviewCache()
                        cacheStatus = "预览缓存已清理。"
                    }
                }
                if let cacheStatus {
                    Text(cacheStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("安全") {
                Text("OneZip 默认不会移除下载文件的隔离属性。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("解压后移除隔离属性（仅用于可信来源）", isOn: $removeQuarantineAfterExtract)
            }

            Section("密码") {
                Toggle("将成功使用的压缩包密码保存到钥匙串", isOn: $saveArchivePasswords)
                Toggle("读取密码时使用 Touch ID", isOn: $touchIDPasswords)
                    .disabled(!saveArchivePasswords)
                Button("清除已保存的压缩包密码") {
                    PasswordVault.removeAll()
                    associationStatus = "已清除保存的压缩包密码。"
                }
            }

            Section("格式关联") {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("将 OneZip 设为默认压缩软件")
                        Text("覆盖 ZIP、7Z、RAR、TAR、GZ、BZ2 和 XZ。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("设为默认") {
                        setDefaultAssociations()
                    }
                }
                if let associationStatus {
                    Text(associationStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("权限与扩展") {
                PermissionSettingRow(
                    title: "Finder 右键扩展",
                    status: permissions.status.finderSync == .enabled
                        ? "已启用"
                        : permissions.status.finderSync == .unknown
                            ? "检查中"
                            : "未启用"
                ) {
                    permissions.openFinderSettings()
                }

                PermissionSettingRow(
                    title: "QuickLook 压缩包预览",
                    status: permissions.status.quickLook == .enabled
                        ? "已启用"
                        : permissions.status.quickLook == .unknown
                            ? "检查中"
                            : "未启用"
                ) {
                    permissions.openQuickLookSettings()
                }

                PermissionSettingRow(
                    title: "QuickLook 压缩包缩略图",
                    status: permissions.status.thumbnail == .enabled
                        ? "已启用"
                        : permissions.status.thumbnail == .unknown
                            ? "检查中"
                            : "未启用"
                ) {
                    permissions.openQuickLookSettings()
                }

                PermissionSettingRow(
                    title: "系统通知",
                    status: notificationStatusText
                ) {
                    if permissions.status.notification == .notDetermined {
                        permissions.allowNotifications()
                    } else {
                        permissions.openNotificationSettings()
                    }
                }

                HStack {
                    Button("重新检查权限") {
                        Task {
                            await permissions.refresh()
                        }
                    }
                    Spacer()
                    if permissions.status.notification == .notDetermined {
                        Button("暂不开启通知") {
                            permissions.optOutOfNotifications()
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                }
            }

            Section("诊断") {
                HStack {
                    Text("本地日志只记录操作状态，不保存密码或文件内容。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("显示日志") {
                        let url = OneZipDiagnostics.logFileURL
                        if FileManager.default.fileExists(atPath: url.path) {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        } else {
                            NSWorkspace.shared.open(url.deletingLastPathComponent())
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding()
        .task {
            await permissions.refresh()
        }
        .onChange(of: windowAlwaysOnTop) { _, pinned in
            WindowActions.setPinned(pinned)
        }
    }

    private var notificationStatusText: String {
        if permissions.status.notificationOptedOut {
            return "暂不开启"
        }
        switch permissions.status.notification {
        case .authorized, .provisional: return "已允许"
        case .denied: return "已拒绝"
        case .notDetermined: return "未决定"
        case .ephemeral: return "临时允许"
        @unknown default: return "未知"
        }
    }

    private func compressionLevelTitle(_ level: CompressionLevel) -> String {
        switch level {
        case .store: return "存储"
        case .fast: return "快速"
        case .normal: return "标准"
        case .maximum: return "最大"
        }
    }

    private func chooseExtractionDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择默认解压位置"
        panel.prompt = "选择"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        customExtractionDirectory = url.path
        defaultExtractionLocation = ExtractionLocation.custom.rawValue
    }

    private func setDefaultAssociations() {
        let identifiers = [
            "public.zip-archive",
            "org.7-zip.7-zip-archive",
            "com.rarlab.rar-archive",
            "public.tar-archive",
            "org.gnu.gnu-zip-archive",
            "public.bzip2-archive",
            "org.tukaani.xz-archive"
        ]
        let types = identifiers.compactMap(UTType.init)
        let group = DispatchGroup()
        var errors: [Error] = []

        for type in types {
            group.enter()
            NSWorkspace.shared.setDefaultApplication(
                at: Bundle.main.bundleURL,
                toOpen: type
            ) { error in
                if let error {
                    errors.append(error)
                }
                group.leave()
            }
        }

        group.notify(queue: .main) {
            associationStatus = errors.isEmpty
                ? "已设为默认压缩软件。"
                : "部分格式关联失败：\(errors[0].localizedDescription)"
        }
    }
}

private struct PermissionSettingRow: View {
    let title: String
    let status: String
    let action: () -> Void

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text(status)
                .foregroundStyle(.secondary)
            Button("打开设置", action: action)
                .controlSize(.small)
        }
    }
}
