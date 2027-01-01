import AppKit
import OneZipCore
import SwiftUI
import UniformTypeIdentifiers

enum SettingsPage: String, CaseIterable, Identifiable {
    case general
    case compression
    case extraction
    case passwords
    case flow
    case mini
    case finder
    case associations
    case advanced
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "通用"
        case .compression: return "压缩"
        case .extraction: return "解压"
        case .passwords: return "密码本"
        case .flow: return "Flow"
        case .mini: return "Mini"
        case .finder: return "访达"
        case .associations: return "格式关联"
        case .advanced: return "高级"
        case .about: return "关于"
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "gearshape"
        case .compression: return "archivebox"
        case .extraction: return "arrow.up.bin"
        case .passwords: return "key"
        case .flow: return "bolt"
        case .mini: return "rectangle.on.rectangle"
        case .finder: return "menubar.rectangle"
        case .associations: return "link"
        case .advanced: return "wrench.and.screwdriver"
        case .about: return "info.circle"
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var themeAccent: ThemeAccentStore
    @StateObject private var permissions = PermissionStatusStore.shared
    @State private var selectedPage: SettingsPage = .general
    @State private var systemNotice: String?
    @State private var appLanguage = UserDefaults.standard.string(forKey: "appLanguage") ?? "system"
    @State private var launchAtLogin = SystemFeatures.launchAtLoginEnabled
    @State private var idleExitEnabled = UserDefaults.standard.bool(forKey: "idleExitEnabled")
    @State private var idleExitMinutes = max(1, UserDefaults.standard.integer(forKey: "idleExitMinutes"))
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
    @AppStorage("iconColumns") private var iconColumns = 5
    @AppStorage("windowAlwaysOnTop") private var windowAlwaysOnTop = false
    @AppStorage("hoverPreviewEnabled") private var hoverPreviewEnabled = false
    @AppStorage("hoverPreviewDelay") private var hoverPreviewDelay = 1.0
    @AppStorage(PreviewSettings.videoLimitKey) private var hoverVideoLimitMB = 500
    @AppStorage(PreviewSettings.audioLimitKey) private var hoverAudioLimitMB = 100
    @AppStorage(PreviewSettings.imageLimitKey) private var hoverImageLimitMB = 100
    @AppStorage(PreviewSettings.audioAutoplayKey) private var hoverAudioAutoplay = true
    @AppStorage("saveArchivePasswords") private var saveArchivePasswords = false
    @AppStorage("touchIDPasswords") private var touchIDPasswords = false
    @AppStorage("appearanceMode") private var appearanceMode = AppAppearance.system.rawValue
    @AppStorage("removeQuarantineAfterExtract") private var removeQuarantineAfterExtract = false
    @AppStorage("installArchiveAction") private var installArchiveAction = "keep"
    @AppStorage("installAutoClose") private var installAutoClose = false
    @AppStorage("showAuxiliaryFiles") private var showAuxiliaryFiles = false
    @AppStorage("useMiniByDefault") private var useMiniByDefault = false
    @AppStorage("miniDefaultView") private var miniDefaultView = BrowserViewMode.list.rawValue
    @AppStorage("miniColoredControls") private var miniColoredControls = false
    @AppStorage("miniMaterial") private var miniMaterial = "classic"
    @AppStorage("defaultPackagingPurpose")
    private var defaultPackagingPurpose = PackagingPurpose.general.rawValue
    @AppStorage("smartNamingEnabled") private var smartNamingEnabled = true
    @ObservedObject private var presetStore = PackagingPresetStore.shared
    @ObservedObject private var passwordBook = PackagingPasswordBookStore.shared
    @ObservedObject private var finderMenuStore = FinderMenuConfigStore.shared
    @ObservedObject private var updateChecker = UpdateChecker.shared
    @AppStorage("updateCheckIntervalDays") private var updateCheckIntervalDays = 7
    @State private var editingPreset: PackagingPreset?
    @State private var editingPresetIsNew = false
    @State private var presetNotice: String?
    @State private var newExcludePattern = ""
    @State private var newExcludeKind: ExcludeRuleKind = .glob
    @State private var excludeDropPresented = false
    @State private var excludeDropURLs: [URL] = []
    @State private var isExcludeDropTargeted = false
    @State private var newPasswordBookName = ""
    @State private var newPasswordBookPassword = ""
    @State private var associationStatus: String?
    @State private var cacheStatus: String?
    @State private var cacheUsageText: String?
    @AppStorage(ExtractionPreferences.postExtractKey)
    private var postExtractAction = ArchivePostExtractAction.keep.rawValue
    @AppStorage(ExtractionPreferences.autoCloseKey)
    private var autoCloseAfterExtract = false
    @AppStorage(ExtractionPreferences.filterJunkKey)
    private var extractFilterJunkFiles = true
    @AppStorage(ExtractionPreferences.parallelZIPKey)
    private var parallelZIPExtraction = true
    @AppStorage(ExtractionPreferences.cpuLimitKey)
    private var extractionCPULimit = 0
    @AppStorage("finderShowOnRemovableVolumes")
    private var finderShowOnRemovableVolumes = true
    @State private var commonDirs: [String] = ExtractionPreferences.commonDirectories
    @State private var serviceToggles: [String: Bool] = UserDefaults.standard.dictionary(
        forKey: ExtractionPreferences.serviceTogglesKey
    ) as? [String: Bool] ?? [:]
    @State private var finderRepairStatus: String?
    @State private var resetStatus: String?
    @AppStorage("showInDock") private var showInDock = true
    @AppStorage("showMenuBarIcon") private var showMenuBarIcon = false

    var body: some View {
        HStack(spacing: 0) {
            List(selection: pageSelectionBinding) {
                ForEach(SettingsPage.allCases) { page in
                    Label(page.title, systemImage: page.systemImage)
                        .tag(page)
                }
            }
            .listStyle(.sidebar)
            .frame(width: 188)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(selectedPage.title)
                        .font(.system(size: 20, weight: .semibold))
                        .padding(.bottom, 2)
                    pageContent
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .tint(OneZipTheme.accent)
        .preferredColorScheme(AppAppearance(rawValue: appearanceMode)?.colorScheme)
        .background(
            SettingsWindowAppearance(
                appearance: (AppAppearance(rawValue: appearanceMode) ?? .system).nsAppearance
            )
            .frame(width: 0, height: 0)
        )
        .task {
            await permissions.refresh()
        }
        .onAppear {
            if updateChecker.consumePendingAboutRequest() {
                selectedPage = .about
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .oneZipShowAboutSettings)) { _ in
            _ = updateChecker.consumePendingAboutRequest()
            selectedPage = .about
        }
        .onChange(of: windowAlwaysOnTop) { _, pinned in
            WindowActions.setPinned(pinned)
        }
        .sheet(item: $editingPreset) { preset in
            PackagingPresetEditor(preset: preset, isNew: editingPresetIsNew) { saved, password in
                if editingPresetIsNew {
                    presetStore.addPreset(saved)
                } else {
                    presetStore.update(saved)
                }
                PresetSecretStore.save(password, for: saved.id)
                presetNotice = editingPresetIsNew ? "已保存新预设。" : "已更新预设。"
            }
        }
        .sheet(isPresented: $excludeDropPresented) {
            ExcludeDropReviewSheet(urls: excludeDropURLs) { suffixes, names in
                for suffix in suffixes {
                    presetStore.addExcludeRule(ExcludeRule(pattern: suffix, kind: .suffix))
                }
                for name in names {
                    presetStore.addExcludeRule(ExcludeRule(pattern: name, kind: .exact))
                }
                presetNotice = "已添加排除规则。"
            }
        }
    }

    private var pageSelectionBinding: Binding<SettingsPage?> {
        Binding(
            get: { selectedPage },
            set: { newValue in
                guard let newValue else { return }
                if selectedPage == .finder, newValue != .finder, finderMenuStore.hasUnsavedChanges {
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = "访达右键菜单有未保存的更改"
                    alert.informativeText = "离开“访达”设置页前要保存菜单更改吗？"
                    alert.addButton(withTitle: "保存并离开")
                    alert.addButton(withTitle: "放弃更改")
                    alert.addButton(withTitle: "取消")
                    switch alert.runModal() {
                    case .alertFirstButtonReturn:
                        finderMenuStore.save()
                        selectedPage = newValue
                    case .alertSecondButtonReturn:
                        finderMenuStore.discardUnsavedChanges()
                        selectedPage = newValue
                    default:
                        selectedPage = .finder
                    }
                    return
                }
                selectedPage = newValue
            }
        )
    }

    @ViewBuilder
    private var pageContent: some View {
        switch selectedPage {
        case .general: generalPage
        case .compression: compressionPage
        case .extraction: extractionPage
        case .passwords: passwordsPage
        case .flow: flowPage
        case .mini: miniPage
        case .finder: finderPage
        case .associations: associationsPage
        case .advanced: advancedPage
        case .about: aboutPage
        }
    }

    // MARK: - 通用

    private var generalPage: some View {
        Group {
            SettingsSection("浏览") {
                Picker("主界面默认视图", selection: $defaultMainView) {
                    ForEach(BrowserViewMode.allCases) { mode in
                        Label(mode.title, systemImage: mode.systemImage)
                            .tag(mode.rawValue)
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
                Toggle("显示辅助文件", isOn: $showAuxiliaryFiles)
                Text("关闭后会隐藏 __MACOSX、._*、.DS_Store 等系统辅助项目，并在状态栏提示已隐藏数量。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            SettingsSection("外观") {
                Picker("主题", selection: $appearanceMode) {
                    ForEach(AppAppearance.allCases) { appearance in
                        Text(appearance.title).tag(appearance.rawValue)
                    }
                }
                HStack(spacing: 10) {
                    Text("主题色")
                    ForEach(ThemeAccent.allCases) { accent in
                        Button {
                            themeAccent.select(accent)
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(accent.swatchColor)
                                    .frame(width: 24, height: 24)
                                if accent == themeAccent.choice {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(.white)
                                }
                            }
                            .frame(width: 30, height: 30)
                            .background(
                                Circle().fill(
                                    accent == themeAccent.choice
                                        ? accent.swatchColor.opacity(0.14)
                                        : Color.clear
                                )
                            )
                            .overlay {
                                Circle()
                                    .stroke(
                                        accent == themeAccent.choice
                                            ? accent.swatchColor
                                            : Color.clear,
                                        lineWidth: 2
                                    )
                                    .padding(1)
                            }
                        }
                        .buttonStyle(.plain)
                        .help("\(accent.title) \(accent.hexString)")
                        .accessibilityLabel("主题色 \(accent.title)")
                    }
                    Spacer(minLength: 8)
                    Text("\(themeAccent.choice.title) \(themeAccent.choice.hexString)")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(OneZipTheme.textSecondary)
                }
                Text("用于主按钮、选中项、强调文字和应用图标。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            SettingsSection("打开方式") {
                Toggle("双击压缩包直接解压", isOn: $directExtractOnOpen)
                Text("关闭时双击压缩包会打开浏览窗口。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            SettingsSection("悬浮预览") {
                Toggle("鼠标停留时显示预览", isOn: $hoverPreviewEnabled)
                HStack {
                    Text("预览延迟")
                    Slider(value: $hoverPreviewDelay, in: 1...3, step: 0.1)
                    Text(String(format: "%.1f 秒", hoverPreviewDelay))
                        .monospacedDigit()
                        .frame(width: 54, alignment: .trailing)
                }
                .disabled(!hoverPreviewEnabled)
                Divider()
                Text("预览大小上限（按文件类型，超限时显示提示而不加载）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("视频预览上限", selection: $hoverVideoLimitMB) {
                    ForEach(PreviewSizeLimit.allCases) { limit in
                        Text(limit.title).tag(limit.rawValue)
                    }
                }
                .disabled(!hoverPreviewEnabled)
                Picker("音频预览上限", selection: $hoverAudioLimitMB) {
                    ForEach(PreviewSizeLimit.allCases) { limit in
                        Text(limit.title).tag(limit.rawValue)
                    }
                }
                .disabled(!hoverPreviewEnabled)
                Picker("图片/文档预览上限", selection: $hoverImageLimitMB) {
                    ForEach(PreviewSizeLimit.allCases) { limit in
                        Text(limit.title).tag(limit.rawValue)
                    }
                }
                .disabled(!hoverPreviewEnabled)
                Toggle("音频悬浮预览自动播放", isOn: $hoverAudioAutoplay)
                    .disabled(!hoverPreviewEnabled)
            }

            SettingsSection("进度窗口") {
                Toggle(
                    "默认保持置顶",
                    isOn: Binding(
                        get: { ProgressCenter.shared.alwaysOnTop },
                        set: { ProgressCenter.shared.alwaysOnTop = $0 }
                    )
                )
                Text("任务进行中时也可在进度窗口右上角临时切换置顶。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 压缩

    private var compressionPage: some View {
        Group {
            SettingsSection("默认压缩设置") {
                Picker("默认用途", selection: $defaultPackagingPurpose) {
                    ForEach(PackagingPurpose.allCases) { purpose in
                        Text(purpose.title).tag(purpose.rawValue)
                    }
                }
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
                Text("默认用途、默认格式、默认强度分别保存；选择“通用分享”时使用这里保存的默认格式与强度。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            SettingsSection("自定义压缩预设") {
                if presetStore.presets.isEmpty {
                    Text("还没有自定义预设。可在创建压缩包时另存，或点击下方新建。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(presetStore.presets) { preset in
                        presetRow(preset)
                        if preset.id != presetStore.presets.last?.id { Divider() }
                    }
                }
                HStack(spacing: 8) {
                    Button("新建预设…") {
                        editingPresetIsNew = true
                        editingPreset = PackagingPreset(
                            name: "新预设",
                            settings: PackagingPurpose.general.settings()
                        )
                    }
                    Button("从内置用途复制…") {
                        editingPresetIsNew = true
                        editingPreset = PackagingPreset(
                            name: "自定义预设",
                            settings: PackagingPurpose.general.settings()
                        )
                    }
                    Spacer()
                    Text("已固定 \(presetStore.pinnedCount)/5")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let presetNotice {
                    Text(presetNotice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            SettingsSection("全局排除规则") {
                Text("支持完整名称（如 README.txt）、后缀（如 .md、.tar.gz）和通配符（如 *.log、?.tmp）。内置排除项始终生效：.DS_Store、__MACOSX、AppleDouble、Icon、.git、.svn、node_modules、Thumbs.db、desktop.ini、套接字与 FIFO。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(Array(presetStore.excludeRules.enumerated()), id: \.element.id) { index, rule in
                    excludeRuleRow(index: index, rule: rule)
                }
                HStack(spacing: 8) {
                    TextField("规则，如 *.md、?.log、.tar.gz", text: $newExcludePattern)
                        .textFieldStyle(.roundedBorder)
                    Picker("类型", selection: $newExcludeKind) {
                        ForEach(ExcludeRuleKind.allCases) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 110)
                    Button("添加") {
                        presetStore.addExcludeRule(ExcludeRule(pattern: newExcludePattern, kind: newExcludeKind))
                        newExcludePattern = ""
                    }
                    .disabled(newExcludePattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(
                        isExcludeDropTargeted ? OneZipTheme.accent : Color.secondary.opacity(0.45),
                        style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                    )
                    .frame(height: 42)
                    .overlay {
                        Text("把文件或文件夹拖到这里添加排除规则")
                            .font(.caption)
                            .foregroundStyle(isExcludeDropTargeted ? OneZipTheme.accent : .secondary)
                    }
                    .onDrop(of: [.fileURL], isTargeted: $isExcludeDropTargeted) { providers in
                        handleExcludeDrop(providers: providers)
                        return true
                    }
            }

            SettingsSection("智能命名") {
                Toggle("启用智能命名推荐（本机生成，不联网）", isOn: $smartNamingEnabled)
                Text("根据文件名称、类型、共同特征和日期推荐压缩包名（照片、发票、合同、设计素材、截图、视频、字幕、学习资料等）。单个项目沿用原名；启用加密或逐项压缩时不提示；可随时关闭。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func presetRow(_ preset: PackagingPreset) -> some View {
        HStack(spacing: 10) {
            Image(systemName: preset.icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(PresetAppearance.color(named: preset.color), in: RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(preset.name)
                        .font(.callout.weight(.medium))
                    if preset.isDefault {
                        Text("默认")
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.green.opacity(0.18), in: Capsule())
                    }
                    if preset.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
                Text("\(preset.settings.format.title) · \(packagingLevelTitle(preset.settings.compressionLevel)) · \(preset.settings.packagingMode.title)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button("编辑") {
                editingPresetIsNew = false
                editingPreset = preset
            }
            .controlSize(.small)
            Button("复制") {
                let copy = presetStore.duplicate(preset)
                presetNotice = "已复制为“\(copy.name)”。"
            }
            .controlSize(.small)
            Button(preset.isDefault ? "默认" : "设为默认") {
                presetStore.setDefault(id: preset.id)
            }
            .controlSize(.small)
            .disabled(preset.isDefault)
            Button(preset.isPinned ? "取消固定" : "固定") {
                if !presetStore.togglePinned(id: preset.id) {
                    presetNotice = "最多固定 5 个预设，请先取消一个。"
                }
            }
            .controlSize(.small)
            Button(role: .destructive) {
                presetStore.delete(id: preset.id)
                presetNotice = "已删除预设。"
            } label: {
                Image(systemName: "trash")
            }
            .controlSize(.small)
        }
    }

    private func packagingLevelTitle(_ level: CompressionLevel) -> String {
        switch level {
        case .store: return "存储"
        case .fast: return "快速"
        case .normal: return "标准"
        case .maximum: return "最大"
        }
    }

    private func excludeRuleRow(index: Int, rule: ExcludeRule) -> some View {
        HStack(spacing: 8) {
            Image(systemName: rule.kind == .glob ? "asterisk" : (rule.kind == .suffix ? "doc" : "doc.text"))
                .foregroundStyle(.secondary)
                .frame(width: 18)
            TextField("规则", text: Binding(
                get: { rule.pattern },
                set: { newValue in
                    guard presetStore.excludeRules.indices.contains(index) else { return }
                    presetStore.excludeRules[index].pattern = newValue
                    presetStore.save()
                }
            ))
            .textFieldStyle(.roundedBorder)
            Picker("类型", selection: Binding(
                get: { rule.kind },
                set: { newValue in
                    guard presetStore.excludeRules.indices.contains(index) else { return }
                    presetStore.excludeRules[index].kind = newValue
                    presetStore.save()
                }
            )) {
                ForEach(ExcludeRuleKind.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            .labelsHidden()
            .frame(width: 110)
            Button {
                presetStore.removeExcludeRule(id: rule.id)
            } label: {
                Image(systemName: "minus.circle")
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .help("移除规则")
        }
    }

    private func handleExcludeDrop(providers: [NSItemProvider]) {
        let group = DispatchGroup()
        var urls: [URL] = []
        let lock = NSLock()
        for provider in providers {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                var url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let itemURL = item as? URL {
                    url = itemURL
                }
                if let url {
                    lock.lock()
                    urls.append(url)
                    lock.unlock()
                }
            }
        }
        group.notify(queue: .main) {
            let unique = urls.filter { $0.isFileURL }
            guard !unique.isEmpty else { return }
            if unique.count == 1, let url = unique.first {
                askExcludeKind(for: url)
            } else {
                excludeDropURLs = unique
                excludeDropPresented = true
            }
        }
    }

    private func askExcludeKind(for url: URL) {
        let name = url.lastPathComponent
        let ext = url.pathExtension
        let alert = NSAlert()
        alert.messageText = "添加排除规则"
        alert.informativeText = "“\(name)”要按同名排除，还是按同后缀排除？"
        alert.addButton(withTitle: "同名")
        alert.addButton(withTitle: "同后缀" + (ext.isEmpty ? "（无后缀）" : " .\(ext)"))
        alert.addButton(withTitle: "取消")
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            presetStore.addExcludeRule(ExcludeRule(pattern: name, kind: .exact))
            presetNotice = "已添加同名规则：\(name)。"
        } else if response == .alertSecondButtonReturn {
            guard !ext.isEmpty else {
                presetNotice = "该文件没有后缀，未添加同后缀规则。"
                return
            }
            presetStore.addExcludeRule(ExcludeRule(pattern: "." + ext, kind: .suffix))
            presetNotice = "已添加后缀规则：.\(ext)。"
        }
    }

    // MARK: - 解压

    private var extractionPage: some View {
        Group {
            SettingsSection("解压位置") {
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
                Toggle("双击压缩包直接解压（按住 Shift 临时反向）", isOn: $directExtractOnOpen)
            }

            SettingsSection("解压完成后") {
                Picker("原压缩包处理", selection: $postExtractAction) {
                    ForEach(ArchivePostExtractAction.allCases) { action in
                        Text(action.title).tag(action.rawValue)
                    }
                }
                Text("仅在全部解压成功后处理原压缩包；访达快速解压与批量解压同样遵循。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("完成后在访达中显示并选中结果", isOn: $revealAfterExtract)
                Toggle("完成后自动关闭压缩包窗口", isOn: $autoCloseAfterExtract)
                Toggle("解压后移除隔离属性（仅用于可信来源）", isOn: $removeQuarantineAfterExtract)
                Text("OneZip 默认不会移除下载文件的隔离属性。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            SettingsSection("解压筛选与性能") {
                Toggle("过滤系统辅助文件（__MACOSX、._*、.DS_Store、Thumbs.db、卷索引）", isOn: $extractFilterJunkFiles)
                Text("明确选中的项目、用户隐藏文件与 .app 包内容会保留。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("ZIP 启用并行解压路线（失败自动回退）", isOn: $parallelZIPExtraction)
                Picker("CPU 核心数限制", selection: $extractionCPULimit) {
                    Text("自动（全部核心）").tag(0)
                    Text("1 核").tag(1)
                    Text("2 核").tag(2)
                    Text("4 核").tag(4)
                    Text("8 核").tag(8)
                }
                .disabled(!parallelZIPExtraction)
            }

            SettingsSection("常用解压目录") {
                Text("访达右键“解压到常用目录”和主界面会使用这些目录。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if commonDirs.isEmpty {
                    Text("尚未添加常用目录。").font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(commonDirs, id: \.self) { path in
                        HStack {
                            Image(systemName: "folder")
                            Text(path).font(.caption).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button {
                                commonDirs.removeAll { $0 == path }
                                ExtractionPreferences.commonDirectories = commonDirs
                            } label: {
                                Image(systemName: "minus.circle").foregroundStyle(.red)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                HStack {
                    Button("添加常用目录…") {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        panel.canCreateDirectories = true
                        panel.allowsMultipleSelection = false
                        panel.prompt = "添加"
                        if panel.runModal() == .OK, let url = panel.url,
                           !commonDirs.contains(url.path) {
                            commonDirs.append(url.path)
                            ExtractionPreferences.commonDirectories = commonDirs
                        }
                    }
                    Button("恢复默认目录") {
                        commonDirs = []
                        ExtractionPreferences.commonDirectories = []
                    }
                }
                .controlSize(.small)
            }

            SettingsSection("同名项目") {
                Picker("添加文件时同名项目", selection: $defaultConflictPolicy) {
                    ForEach(ArchiveConflictPolicy.allCases) { policy in
                        Text(policy.title).tag(policy.rawValue)
                    }
                }
            }
        }
    }

    // MARK: - 访达

    private var finderPage: some View {
        Group {
            SettingsSection("访达右键菜单") {
                Toggle(
                    "在访达右键菜单中显示 OneZip",
                    isOn: $finderMenuStore.isFinderMenuEnabled
                )
                Text("这是访达右键菜单的总开关，关闭后立即隐藏全部 OneZip 右键项；下方自定义菜单仍会保留。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            FinderMenuEditorView()

            SettingsSection("系统服务菜单（仅“服务”子菜单）") {
                Text("只控制系统右键菜单里的“服务”子菜单，不影响访达右键菜单。关闭后对应的系统服务项会被忽略。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(Self.serviceDefinitions, id: \.id) { item in
                    Toggle(item.title, isOn: serviceBinding(id: item.id))
                }
                HStack {
                    Button("全部关闭") {
                        for item in Self.serviceDefinitions {
                            serviceToggles[item.id] = false
                        }
                        UserDefaults.standard.set(serviceToggles, forKey: ExtractionPreferences.serviceTogglesKey)
                        finderRepairStatus = "已关闭全部系统服务项。"
                    }
                    Button("全部启用") {
                        for item in Self.serviceDefinitions {
                            serviceToggles[item.id] = true
                        }
                        UserDefaults.standard.set(serviceToggles, forKey: ExtractionPreferences.serviceTogglesKey)
                        finderRepairStatus = "已启用全部系统服务项。"
                    }
                    Spacer()
                }
                .controlSize(.small)
            }

            SettingsSection("访达扩展与移动存储") {
                Text("扩展状态：\(permissions.status.finderSync == .enabled ? "已启用" : "未启用或检查中")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("在移动存储设备上显示访达右键菜单", isOn: $finderShowOnRemovableVolumes)
                Text("移动存储（U 盘、移动硬盘）上的右键菜单受此开关控制；系统可能还会单独请求访问权限。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("修复访达菜单项…") { confirmRepairFinderExtension() }
                    Button("检查注册与签名") {
                        let ok = FinderExtensionManager.isRegistered() && FinderExtensionManager.signatureValid()
                        finderRepairStatus = ok ? "访达扩展已注册且签名有效。" : "未注册或签名校验失败，建议执行修复。"
                    }
                }
                .controlSize(.small)
                if let finderRepairStatus {
                    Text(finderRepairStatus).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    static let serviceDefinitions: [(id: String, title: String)] = [
        ("browseWithOneZip", "用 OneZip 浏览"),
        ("quickExtractWithOneZip", "快速解压到当前目录"),
        ("quickExtractToWithOneZip", "快速解压到指定目录…"),
        ("compressWithOneZip", "发送到 OneZip 压缩"),
        ("compressEachWithOneZip", "为每个项目分别创建压缩包"),
        ("verifyWithOneZip", "检验压缩包"),
        ("compressPresetWithOneZip", "用预设压缩…")
    ]

    private func serviceBinding(id: String) -> Binding<Bool> {
        Binding(
            get: { serviceToggles[id] ?? true },
            set: { newValue in
                serviceToggles[id] = newValue
                UserDefaults.standard.set(serviceToggles, forKey: ExtractionPreferences.serviceTogglesKey)
            }
        )
    }

    private func confirmRepairFinderExtension() {
        let alert = NSAlert()
        alert.messageText = "修复访达菜单项？"
        alert.informativeText = "OneZip 会重新注册访达扩展、检查签名，并重启访达（访达窗口会短暂关闭）。"
        alert.addButton(withTitle: "修复并重启访达")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        finderRepairStatus = FinderExtensionManager.repair(restartFinder: true)
    }

    // MARK: - 密码本

    private var passwordsPage: some View {
        Group {
            SettingsSection("压缩包密码保存") {
                Toggle("将成功使用的压缩包密码保存到钥匙串", isOn: $saveArchivePasswords)
                Toggle("读取密码时使用 Touch ID", isOn: $touchIDPasswords)
                    .disabled(!saveArchivePasswords)
                Text("密码保存在系统钥匙串中，不会写入日志或压缩包。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            PasswordBookSettingsView()

            SettingsSection("已保存的压缩包密码") {
                HStack {
                    Text("清除钥匙串中保存的压缩包密码")
                    Spacer()
                    Button("清除") {
                        PasswordVault.removeAll()
                        associationStatus = "已清除保存的压缩包密码。"
                    }
                }
                if let associationStatus {
                    Text(associationStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Flow

    private var flowPage: some View {
        Group {
            SettingsSection("快速安装") {
                Toggle("解压后移除隔离属性（仅用于可信来源）", isOn: $removeQuarantineAfterExtract)
                Text("移除从网络下载文件的隔离标记，让应用可直接打开。仅建议对可信来源开启。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("安装完成后处理安装包", selection: $installArchiveAction) {
                    Text("保留原安装包").tag("keep")
                    Text("移入废纸篓").tag("trash")
                    Text("每次询问").tag("ask")
                }
                Toggle("安装完成后自动关闭压缩包窗口", isOn: $installAutoClose)
                Text("仅在使用 OneZip 安装压缩包内的 App 或 PKG 成功后生效；失败时不会处理原安装包。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            SettingsSection("解压完成") {
                Toggle("完成后在访达中显示解压结果", isOn: $revealAfterExtract)
            }
        }
    }

    // MARK: - Mini

    private var miniPage: some View {
        Group {
            SettingsSection("打开方式") {
                Toggle("默认用 Mini 打开压缩包", isOn: $useMiniByDefault)
                Text("开启后，从访达打开压缩包会在指针附近弹出 Mini；按住 Shift 可临时改用完整窗口。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            SettingsSection("视图") {
                Picker("Mini 默认视图", selection: $miniDefaultView) {
                    Text("列表").tag(BrowserViewMode.list.rawValue)
                    Text("图标").tag(BrowserViewMode.icons.rawValue)
                }
                .pickerStyle(.segmented)
            }

            SettingsSection("外观") {
                Toggle("彩色窗口控制按钮", isOn: $miniColoredControls)
                Picker("窗口材质", selection: $miniMaterial) {
                    Text("经典毛玻璃").tag("classic")
                    Text("Liquid 质感").tag("liquid")
                }
                Text("macOS 26 及以上使用系统 Liquid Glass；当前系统使用近似毛玻璃材质。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 格式关联

    private var associationsPage: some View {
        Group {
            SettingsSection("默认压缩软件") {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("批量设置默认打开方式")
                        Text("逐扩展名管理；分卷扩展名 .001–.999、.z01–.z99、.r00–.r99 也会尝试关联。PKG 保留系统安装器，EXE/SWF 不注册。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("全部设为 OneZip") {
                        let exts = FileAssociationManager.managedExtensions.filter { $0 != "pkg" }
                        Task { @MainActor in
                            associationStatus = await FileAssociationManager.resetToOneZip(for: exts)
                        }
                    }
                }
                if let associationStatus {
                    Text(associationStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            SettingsSection("逐扩展名关联") {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(FileAssociationManager.managedExtensions, id: \.self) { ext in
                            associationRow(ext)
                        }
                    }
                }
                .frame(maxHeight: 300)
            }
        }
    }

    private func refreshCacheUsage() {
        let bytes = AppModel.shared.temporaryCacheUsage()
        cacheUsageText = "当前占用：" + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func associationRow(_ ext: String) -> some View {
        let current = FileAssociationManager.currentAppName(for: ext)
        let isOneZip = current.lowercased() == "onezip"
        return HStack(spacing: 8) {
            Text(".\(ext)")
                .font(.system(.caption, design: .monospaced))
                .frame(width: 56, alignment: .leading)
            if ext == "pkg" {
                Text("系统安装器（保留）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(current)
                    .font(.caption)
                    .foregroundStyle(isOneZip ? .green : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            if ext != "pkg" {
                Button("设为 OneZip") {
                    Task { @MainActor in
                        associationStatus = await FileAssociationManager.resetToOneZip(for: [ext])
                    }
                }
                .controlSize(.mini)
                Button("改用其他 App…") {
                    let panel = NSOpenPanel()
                    panel.title = "为 .\(ext) 选择打开方式"
                    panel.allowedContentTypes = [.application]
                    panel.directoryURL = URL(fileURLWithPath: "/Applications")
                    panel.allowsMultipleSelection = false
                    panel.canChooseDirectories = false
                    if panel.runModal() == .OK, let app = panel.url {
                        Task { @MainActor in
                            associationStatus = await FileAssociationManager.setDefault(for: [ext], appURL: app)
                        }
                    }
                }
                .controlSize(.mini)
            }
        }
    }

    // MARK: - 高级

    private var advancedPage: some View {
        Group {
            SettingsSection("新手引导") {
                HStack {
                    Text("首次启动自动显示；也可以在这里重新打开欢迎向导。")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("重新显示新手引导") { SystemFeatures.showOnboarding() }
                }
            }

            SettingsSection("语言") {
                Picker("界面语言", selection: $appLanguage) {
                    Text("跟随系统").tag("system")
                    Text("简体中文").tag("zh-Hans")
                    Text("English").tag("en")
                }
                .onChange(of: appLanguage) { _, code in
                    SystemFeatures.applyLanguagePreference(code)
                    systemNotice = LanguageManager.shared.title("切换语言后需重启 OneZip 生效。", "切換語言後需重新啟動 OneZip 生效。", "Restart OneZip to apply the language change.")
                    DispatchQueue.main.async {
                        SystemFeatures.promptRestartForLanguage(code)
                    }
                }
                Text(systemNotice ?? "语言切换在下次启动后生效；选择后会提示重启 OneZip。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            SettingsSection("启动与退出") {
                Toggle("登录时自动启动 OneZip", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        if let error = SystemFeatures.setLaunchAtLogin(enabled) {
                            systemNotice = error
                            launchAtLogin = SystemFeatures.launchAtLoginEnabled
                        } else {
                            systemNotice = enabled ? "已开启登录启动。" : "已关闭登录启动。"
                        }
                    }
                Toggle("没有任务且空闲时自动退出", isOn: $idleExitEnabled)
                    .onChange(of: idleExitEnabled) { _, value in
                        UserDefaults.standard.set(value, forKey: "idleExitEnabled")
                        SystemFeatures.scheduleIdleTimer()
                    }
                if idleExitEnabled {
                    Stepper("空闲 \(idleExitMinutes) 分钟后退出", value: $idleExitMinutes, in: 1...1440)
                        .onChange(of: idleExitMinutes) { _, value in
                            UserDefaults.standard.set(value, forKey: "idleExitMinutes")
                            SystemFeatures.scheduleIdleTimer()
                        }
                }
                if let systemNotice {
                    Text(systemNotice).font(.caption).foregroundStyle(.secondary)
                }
            }

            SettingsSection("缓存与临时文件") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("预览缓存和临时文件")
                        Text(cacheUsageText ?? "正在统计…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("刷新") {
                        refreshCacheUsage()
                    }
                    .controlSize(.small)
                    Button("清理") {
                        AppModel.shared.clearPreviewCache()
                        cacheStatus = "预览缓存与临时文件已清理。"
                        refreshCacheUsage()
                    }
                    .controlSize(.small)
                }
                Text("只清理可重新生成的预览和临时文件；缩略图和诊断日志会保留。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let cacheStatus {
                    Text(cacheStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .task {
                refreshCacheUsage()
            }

            SettingsSection("诊断日志") {
                HStack {
                    Text("本地日志只记录操作状态，不保存密码或文件内容；单文件上限 100MB，自动清理 72 小时前的日志。")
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
                    Button("报告问题（复制诊断摘要）") { SystemFeatures.reportProblem() }
                }
            }

            SettingsSection("窗口") {
                Toggle("主窗口保持置顶", isOn: $windowAlwaysOnTop)
                Toggle("在程序坞显示 OneZip 图标", isOn: $showInDock)
                Toggle("在菜单栏显示 OneZip 图标", isOn: $showMenuBarIcon)
                Text("程序坞开关重启后完全生效；菜单栏图标立即生效。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            SettingsSection("恢复默认设置") {
                HStack {
                    Button("恢复默认压缩设置") {
                        UserDefaults.standard.set(PackagingPurpose.general.rawValue, forKey: "defaultPackagingPurpose")
                        UserDefaults.standard.set(ArchiveFormat.zip.rawValue, forKey: "defaultArchiveFormat")
                        UserDefaults.standard.set(CompressionLevel.normal.rawValue, forKey: "defaultCompressionLevel")
                        resetStatus = "已恢复默认压缩设置。"
                    }
                    Button("恢复默认扩展名关联") {
                        Task { @MainActor in
                            let status = await FileAssociationManager.resetToOneZip(
                                for: FileAssociationManager.managedExtensions.filter { $0 != "pkg" }
                            )
                            associationStatus = status
                            resetStatus = status
                        }
                    }
                    Button("恢复全部建议与偏好设置…") {
                        confirmResetAllPreferences()
                    }
                }
                .controlSize(.small)
                if let resetStatus {
                    Text(resetStatus).font(.caption).foregroundStyle(.secondary)
                }
            }

            SettingsSection("权限与扩展") {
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
        }
    }

    // MARK: - 关于

    private var aboutPage: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                if let icon = NSApp.applicationIconImage {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 64, height: 64)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("OneZip")
                        .font(.system(size: 20, weight: .semibold))
                    Text("版本 \(appVersion)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            softwareUpdateSection
            SettingsSection("关于") {
                Text("个人免费压缩包管理工具，支持 ZIP、7Z、RAR、TAR、GZ、BZ2、XZ 等常见格式。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 12) {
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


    // MARK: - 软件更新

    private var softwareUpdateSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("软件更新"))
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Text(LF("当前版本 V%@", updateChecker.currentVersion))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.green.opacity(0.12), in: Capsule())
            }
            Divider()
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("检查更新"))
                        .font(.system(size: 14, weight: .semibold))
                    Text(L("检查 GitHub 是否有新版本"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    updateChecker.checkManually()
                } label: {
                    if updateChecker.phase == .checking {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(L("检查更新"))
                    }
                }
                .disabled(updateChecker.isBusy || updateChecker.isReadyToInstall)
            }
            Divider()
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("自动检查更新"))
                        .font(.system(size: 14, weight: .semibold))
                    Text(L("只检查新版本；下载和安装仍由你手动确认"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("", selection: $updateCheckIntervalDays) {
                    Text(L("仅手动")).tag(0)
                    Text(L("每天")).tag(1)
                    Text(L("每 3 天")).tag(3)
                    Text(L("每 7 天")).tag(7)
                    Text(L("每 15 天")).tag(15)
                }
                .labelsHidden()
                .frame(width: 120)
                .onChange(of: updateCheckIntervalDays) { _, _ in
                    updateChecker.rescheduleAutomaticChecks()
                }
            }
            Divider()
            HStack {
                Text(lastCheckLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(connectionLabel)
                    .font(.caption)
                    .foregroundStyle(connectionColor)
            }
            updateResultCard
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(nsColor: .controlBackgroundColor).opacity(0.6),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    private var lastCheckLabel: String {
        if let date = updateChecker.lastCheckDateText {
            return LF("上次检查：%@", date)
        }
        return L("尚未检查")
    }

    private var connectionLabel: String {
        if updateChecker.phase == .checking { return L("检查中") }
        switch updateChecker.lastCheckSucceeded {
        case .some(true): return L("已连接")
        case .some(false): return L("连接失败")
        case .none: return L("未检查")
        }
    }

    private var connectionColor: Color {
        switch updateChecker.lastCheckSucceeded {
        case .some(true): return .green
        case .some(false): return .red
        case .none: return .gray
        }
    }

    private func updateBadge(_ title: String, color: Color) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.12), in: Capsule())
    }

    private func updateCardContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(nsColor: .controlBackgroundColor).opacity(0.6),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    @ViewBuilder
    private var updateResultCard: some View {
        switch updateChecker.phase {
        case .idle:
            EmptyView()
        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L("正在检查 GitHub 更新…"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .upToDate:
            updateCardContainer {
                updateBadge(L("没有更新"), color: .green)
                Text(L("当前已是最新版"))
                    .font(.system(size: 15, weight: .semibold))
                Text(LF("当前版本 V%@，暂时不需要更新。", updateChecker.currentVersion))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .available(let release):
            updateCardContainer {
                updateBadge(L("发现新版本"), color: .blue)
                Text(LF("发现 V%@", release.version))
                    .font(.system(size: 16, weight: .semibold))
                let notes = UpdateChecker.plainReleaseNotes(release.notes)
                if notes.isEmpty {
                    Text(L("发现新版本，可下载并更新。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(notes)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(8)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if release.downloadURL == nil {
                    Button {
                        updateChecker.openReleasePage()
                    } label: {
                        Text(L("打开发布页")).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                } else {
                    Button {
                        updateChecker.downloadUpdate()
                    } label: {
                        Text(L("立即下载更新")).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            }
        case .downloading(let release, let progress):
            updateCardContainer {
                updateBadge(L("正在下载"), color: .accentColor)
                Text(LF("正在下载更新 V%@", release.version))
                    .font(.system(size: 15, weight: .semibold))
                let clamped = min(max(progress, 0), 1)
                ProgressView(value: clamped)
                    .progressViewStyle(.linear)
                HStack {
                    Text("\(Int(clamped * 100))%")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                    Spacer()
                    Text(updateChecker.downloadSizeText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        case .preparing:
            updateCardContainer {
                updateBadge(L("下载完成"), color: .green)
                Text(L("正在准备更新…"))
                    .font(.system(size: 15, weight: .semibold))
                ProgressView(value: 1)
                    .progressViewStyle(.linear)
                HStack {
                    Text("100%")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                    Spacer()
                    Text(L("正在校验并解压安装包…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        case .ready(let release):
            updateCardContainer {
                updateBadge(L("下载完成"), color: .green)
                Text(LF("可以更新到 V%@", release.version))
                    .font(.system(size: 15, weight: .semibold))
                ProgressView(value: 1)
                    .progressViewStyle(.linear)
                HStack {
                    Text("100%")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                    Spacer()
                    Text(updateChecker.downloadSizeText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button {
                    updateChecker.installAndRestart()
                } label: {
                    Text(L("更新并重启")).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        case .installing:
            updateCardContainer {
                updateBadge(L("正在更新"), color: .accentColor)
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L("正在安装更新并重启…"))
                        .font(.system(size: 14, weight: .medium))
                }
            }
        case .failed(let message):
            updateCardContainer {
                updateBadge(L("更新失败"), color: .red)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    if updateChecker.latestRelease?.downloadURL != nil {
                        Button(L("重新下载")) { updateChecker.downloadUpdate() }
                    }
                    Button(L("选择已下载的安装包…")) { updateChecker.chooseLocalUpdateArchive() }
                    Spacer()
                    Button(L("打开 GitHub 发布页")) { updateChecker.openReleasePage() }
                        .buttonStyle(.link)
                }
                .controlSize(.small)
            }
        }
    }

    private func confirmResetAllPreferences() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "恢复全部建议与偏好设置？"
        alert.informativeText = "会恢复默认压缩/解压设置、浏览布局、访达菜单与扩展设置。不会删除密码本和自定义预设。"
        alert.addButton(withTitle: "恢复默认")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let defaults = UserDefaults.standard
        let keys = [
            "revealAfterExtract", "autoCloseArchiveAfterExtract", "postExtractArchiveAction",
            "extractFilterJunkFiles", "parallelZIPExtraction", "extractionCPULimit",
            "removeQuarantineAfterExtract", "directExtractOnOpen", "defaultMainView",
            "showInspector", "iconColumns", "windowAlwaysOnTop", "appearanceMode",
            "inspectorWidth", ThemeAccentStore.defaultsKey,
            "miniDefaultView", "miniColoredControls", "miniMaterial", "useMiniByDefault",
            "defaultPackagingPurpose", "defaultArchiveFormat", "defaultCompressionLevel",
            "defaultExtractionLocation", "customExtractionDirectory",
            "finderServiceToggles", "finderMenuEnabled",
            ExtractionPreferences.commonDirectoriesKey,
            "finderShowOnRemovableVolumes"
        ]
        for key in keys { defaults.removeObject(forKey: key) }
        FinderMenuConfigStore.shared.resetToDefaults()
        defaults.removeObject(forKey: "finderMenuConfig.v1")
        FinderMenuConfigStore.shared.load()
        themeAccent.resetToDefault()
        commonDirs = []
        serviceToggles = [:]
        resetStatus = "已恢复默认偏好设置。"
    }

    private var appVersion: String {
        let version = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? "0.0.0"
        let build = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleVersion"
        ) as? String ?? "0"
        return "\(version) (Build \(build))"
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
                : "部分格式关联失败：\(errors.first?.localizedDescription ?? "")"
        }
    }
}

struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 10) {
                content
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color(nsColor: .controlBackgroundColor).opacity(0.6),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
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

private struct ExcludeDropReviewSheet: View {
    let urls: [URL]
    let onAdd: ([String], [String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selectedSuffixes: Set<String> = []
    @State private var selectedNames: Set<String> = []

    private var suffixes: [(String, Int)] {
        var counts: [String: Int] = [:]
        for url in urls {
            let ext = url.pathExtension.lowercased()
            guard !ext.isEmpty else { continue }
            counts[ext, default: 0] += 1
        }
        return counts.keys.sorted().map { ("." + $0, counts[$0] ?? 0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("添加排除规则（\(urls.count) 个项目）")
                .font(.title3.weight(.semibold))
            Text("批量勾选要排除的后缀，并逐项核对需要按完整名称排除的项目。")
                .font(.caption)
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !suffixes.isEmpty {
                        Text("按后缀批量排除")
                            .font(.headline)
                        ForEach(suffixes, id: \.0) { item in
                            Toggle("\(item.0)（\(item.1) 个文件）", isOn: bindingForSuffix(item.0))
                        }
                    }
                    Divider()
                    Text("逐项核对完整名称")
                        .font(.headline)
                    ForEach(urls, id: \.path) { url in
                        Toggle(url.lastPathComponent, isOn: bindingForName(url.lastPathComponent))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 340)
            HStack {
                Text("将添加 \(selectedSuffixes.count) 条后缀规则、\(selectedNames.count) 条完整名称规则")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }
                Button("添加规则") {
                    onAdd(Array(selectedSuffixes).sorted(), Array(selectedNames).sorted())
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedSuffixes.isEmpty && selectedNames.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480, height: 480)
        .onAppear {
            selectedSuffixes = Set(suffixes.map(\.0))
        }
    }

    private func bindingForSuffix(_ suffix: String) -> Binding<Bool> {
        Binding(
            get: { selectedSuffixes.contains(suffix) },
            set: { isOn in
                if isOn { selectedSuffixes.insert(suffix) } else { selectedSuffixes.remove(suffix) }
            }
        )
    }

    private func bindingForName(_ name: String) -> Binding<Bool> {
        Binding(
            get: { selectedNames.contains(name) },
            set: { isOn in
                if isOn { selectedNames.insert(name) } else { selectedNames.remove(name) }
            }
        )
    }
}

/// 把“外观”设置同步到设置窗口自身的 NSWindow，使弹窗按钮等原生控件一起变深浅；
/// 并持续保持设置窗口可拖动边角调整大小（SwiftUI 的 Settings 场景会固定 styleMask）。
private struct SettingsWindowAppearance: NSViewRepresentable {
    let appearance: NSAppearance?

    func makeNSView(context: Context) -> NSView {
        SettingsWindowHostView(appearance: appearance)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? SettingsWindowHostView else { return }
        view.appearanceOverride = appearance
        view.apply()
    }
}

private final class SettingsWindowHostView: NSView {
    var appearanceOverride: NSAppearance?
    private var windowObserver: NSObjectProtocol?

    init(appearance: NSAppearance?) {
        appearanceOverride = appearance
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let windowObserver {
            NotificationCenter.default.removeObserver(windowObserver)
            self.windowObserver = nil
        }
        guard let window else { return }
        apply()
        windowObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didUpdateNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            self?.apply()
        }
    }

    func apply() {
        guard let window else { return }
        if window.appearance != appearanceOverride {
            window.appearance = appearanceOverride
        }
        if !window.styleMask.contains(.resizable) {
            window.styleMask.insert(.resizable)
        }
    }

    deinit {
        if let windowObserver {
            NotificationCenter.default.removeObserver(windowObserver)
        }
    }
}
