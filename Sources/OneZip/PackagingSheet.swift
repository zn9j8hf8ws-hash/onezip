import AppKit
import OneZipCore
import SwiftUI
import UniformTypeIdentifiers

private enum PackagingSaveMode: String, CaseIterable, Identifiable {
    case once
    case overwrite
    case saveAsNew

    var id: String { rawValue }

    var title: String {
        switch self {
        case .once: return "仅本次使用"
        case .overwrite: return "覆盖原有预设"
        case .saveAsNew: return "另存为新预设"
        }
    }
}

struct PackagingSheet: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject private var themeAccent: ThemeAccentStore
    let draft: PackagingDraft
    @ObservedObject private var presetStore = PackagingPresetStore.shared
    @ObservedObject private var passwordBook = PackagingPasswordBookStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var purpose: PackagingPurpose
    @State private var selectedPresetID: UUID?
    @State private var settings: PackagingSettings
    @State private var outputURL: URL
    @State private var manuallyChosenURL: URL?
    @State private var purposeNote: String?
    @State private var presetNotice: String?
    @State private var saveMode: PackagingSaveMode = .once
    @State private var newPresetName = ""
    @State private var fixedPasswordDraft = ""
    @State private var windowsIssues: [WindowsCompatibilityIssue] = []
    @State private var issueActions: [String: WindowsCompatibilityAction] = [:]
    @State private var editingPreset: PackagingPreset?
    @State private var editingPresetIsNew = false
    @State private var didLoadDefaults = false

    init(model: AppModel, draft: PackagingDraft) {
        self.model = model
        self.draft = draft
        let defaults = UserDefaults.standard
        let savedPurpose = PackagingPurpose(
            rawValue: defaults.string(forKey: "defaultPackagingPurpose") ?? ""
        ) ?? .general
        var initialSettings = savedPurpose.settings()
        if draft.preferPerItem {
            initialSettings.packagingMode = .perItem
        }
        _purpose = State(initialValue: draft.preferPerItem ? .general : savedPurpose)
        _settings = State(initialValue: initialSettings)
        _outputURL = State(
            initialValue: PackagingSheet.computeOutputURL(
                sources: draft.sources,
                settings: initialSettings,
                presetName: savedPurpose.title
            )
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let purposeNote {
                InfoBanner(text: purposeNote, systemImage: "info.circle", tint: .orange)
            }
            if let presetNotice {
                InfoBanner(text: presetNotice, systemImage: "pin", tint: .blue)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    purposeSection
                    presetSection
                    saveModeSection
                    settingsSection
                    compatibilitySection
                    outputSection
                }
                .padding(.trailing, 6)
            }
            if model.operation.isRunning {
                VStack(alignment: .leading, spacing: 6) {
                    if let progress = model.operation.progress {
                        ProgressView(value: progress)
                    } else {
                        ProgressView()
                    }
                    Text(model.operation.detail ?? model.operation.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            footer
        }
        .padding(22)
        .frame(width: 760, height: 720)
        .task {
            guard !didLoadDefaults else { return }
            didLoadDefaults = true
            if let presetID = draft.presetID,
               let preset = presetStore.presets.first(where: { $0.id == presetID }) {
                selectPreset(preset)
            } else if !draft.promptPresetSelection,
                      let preset = presetStore.defaultPreset {
                selectPreset(preset)
            }
            refreshIssues()
        }
        .onChange(of: settings) { _, _ in
            refreshOutputURL()
        }
        .onChange(of: settings.windowsFriendlyNames) { _, _ in
            refreshIssues()
        }
        .onChange(of: settings.filenameCheck) { _, _ in
            refreshIssues()
        }
        .sheet(item: $editingPreset) { preset in
            PackagingPresetEditor(preset: preset, isNew: editingPresetIsNew) { saved, password in
                handlePresetEditorSave(saved, password: password)
            }
        }
        .overlay {
            if let alert = model.alert {
                OneZipAlertOverlay(alert: alert) {
                    model.alert = nil
                }
            }
        }
    }

    // MARK: - 顶部

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text("创建压缩包")
                    .font(.title2.weight(.semibold))
                Text("压缩包将用于什么？\(draft.sources.count) 个待压缩文件或文件夹")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("取消") {
                model.packagingDraft = nil
                dismiss()
            }
        }
    }

    // MARK: - 用途卡片

    private var purposeSection: some View {
        sectionCard("压缩包将用于什么？", subtitle: "选择用途会按场景自动套用格式、强度与兼容规则") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(PackagingPurpose.allCases) { item in
                        Button {
                            selectPurpose(item)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Image(systemName: item.systemImage)
                                        .foregroundStyle(purpose == item ? OneZipTheme.accent : .secondary)
                                    Spacer()
                                    if purpose == item && selectedPresetID == nil {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(OneZipTheme.accent)
                                    }
                                }
                                Text(item.title)
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(item.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(2)
                            }
                            .padding(10)
                            .frame(width: 138, height: 88, alignment: .topLeading)
                            .background(
                                (purpose == item && selectedPresetID == nil
                                    ? OneZipTheme.accent.opacity(0.12)
                                    : Color.secondary.opacity(0.08)),
                                in: RoundedRectangle(cornerRadius: 10)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(
                                        purpose == item && selectedPresetID == nil
                                            ? OneZipTheme.accent.opacity(0.7)
                                            : Color.secondary.opacity(0.15),
                                        lineWidth: 1
                                    )
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    // MARK: - 自定义预设

    private var presetSection: some View {
        sectionCard("压缩预设", subtitle: "固定最多 5 个预设（当前 \(presetStore.pinnedCount)/5），右键卡片可固定、复制或删除") {
            if presetStore.presets.isEmpty {
                HStack(spacing: 10) {
                    Text("还没有自定义预设，可从当前设置新建。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("新建预设…") { beginNewPreset() }
                        .controlSize(.small)
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(presetStore.presets) { preset in
                            presetCard(preset)
                        }
                    }
                    .padding(.vertical, 2)
                }
                HStack(spacing: 8) {
                    Button("新建预设…") { beginNewPreset() }
                        .controlSize(.small)
                    if let selected = selectedPreset {
                        Button("编辑预设…") { beginEditPreset(selected) }
                            .controlSize(.small)
                        Button("复制") {
                            let copy = presetStore.duplicate(selected)
                            selectPreset(copy)
                        }
                        .controlSize(.small)
                        Button(selected.isDefault ? "当前默认" : "设为默认") {
                            presetStore.setDefault(id: selected.id)
                        }
                        .controlSize(.small)
                        .disabled(selected.isDefault)
                        Button(selected.isPinned ? "取消固定" : "固定") {
                            if !presetStore.togglePinned(id: selected.id) {
                                presetNotice = "最多固定 5 个预设，请先取消一个。"
                            } else {
                                presetNotice = nil
                            }
                        }
                        .controlSize(.small)
                        Button("删除", role: .destructive) {
                            presetStore.delete(id: selected.id)
                            selectedPresetID = nil
                            saveMode = .once
                            presetNotice = "已删除预设。"
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private var selectedPreset: PackagingPreset? {
        guard let selectedPresetID else { return nil }
        return presetStore.presets.first { $0.id == selectedPresetID }
    }

    private func presetCard(_ preset: PackagingPreset) -> some View {
        let isSelected = selectedPresetID == preset.id
        return Button {
            selectPreset(preset)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: preset.icon)
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(PresetAppearance.color(named: preset.color), in: RoundedRectangle(cornerRadius: 7))
                    Spacer(minLength: 0)
                    if preset.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                    if preset.isDefault {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.caption2)
                            .foregroundStyle(.green)
                    }
                }
                Text(preset.name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text("\(preset.settings.format.title) · \(preset.settings.packagingMode == .perItem ? "逐项" : "合并")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(8)
            .frame(width: 118, height: 78, alignment: .topLeading)
            .background(
                isSelected ? OneZipTheme.accent.opacity(0.12) : Color.secondary.opacity(0.08),
                in: RoundedRectangle(cornerRadius: 9)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .stroke(isSelected ? OneZipTheme.accent.opacity(0.7) : Color.secondary.opacity(0.15), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("编辑") { beginEditPreset(preset) }
            Button("复制") { _ = presetStore.duplicate(preset) }
            Button("设为默认") { presetStore.setDefault(id: preset.id) }
            Button(preset.isPinned ? "取消固定" : "固定") {
                if !presetStore.togglePinned(id: preset.id) {
                    presetNotice = "最多固定 5 个预设，请先取消一个。"
                }
            }
            Divider()
            Button("删除", role: .destructive) {
                presetStore.delete(id: preset.id)
                if selectedPresetID == preset.id {
                    selectedPresetID = nil
                    saveMode = .once
                }
            }
        }
    }

    private var saveModeSection: some View {
        sectionCard("修改保存方式", subtitle: selectedPreset == nil ? "当前基于用途预设，可另存为自定义预设" : "基于“\(selectedPreset?.name ?? "")”修改") {
            HStack(spacing: 10) {
                Picker("保存方式", selection: $saveMode) {
                    ForEach(PackagingSaveMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)
                if saveMode == .saveAsNew {
                    TextField("新预设名称", text: $newPresetName)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 160)
                }
                Spacer()
                Button("恢复默认压缩设置") {
                    restoreDefaults()
                }
                .controlSize(.small)
            }
            if saveMode == .overwrite && selectedPreset == nil {
                Text("覆盖原有预设需要先选择一个自定义预设。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    // MARK: - 设置

    private var settingsSection: some View {
        sectionCard("压缩参数", subtitle: "修改会实时预览文件名；未选择保存方式时仅本次生效") {
            PackagingSettingsEditor(
                settings: $settings,
                sources: draft.sources,
                purpose: purpose,
                presetName: selectedPreset?.name ?? purpose.title,
                fixedPasswordDraft: $fixedPasswordDraft
            )
        }
    }

    // MARK: - Windows 兼容性

    private var compatibilitySection: some View {
        Group {
            if settings.windowsFriendlyNames || settings.filenameCheck == .fix {
                sectionCard("Windows 兼容性检查", subtitle: "非法字符、保留名、大小写重名、路径过长逐项处理") {
                    if windowsIssues.isEmpty {
                        Label("未发现 Windows 兼容性问题。", systemImage: "checkmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(.green)
                    } else {
                        ForEach(windowsIssues) { issue in
                            HStack(alignment: .top, spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(issue.path)
                                        .font(.callout.weight(.medium))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text(issue.reasons.joined(separator: "、"))
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                    Text("建议名称：\(issue.suggestedName)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                Picker("处理", selection: Binding(
                                    get: { issueActions[issue.id] ?? .fix },
                                    set: { issueActions[issue.id] = $0 }
                                )) {
                                    ForEach(WindowsCompatibilityAction.allCases) { action in
                                        Text(action.title).tag(action)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 86)
                            }
                            .padding(.vertical, 3)
                            if issue.id != windowsIssues.last?.id { Divider() }
                        }
                    }
                }
            }
        }
    }

    // MARK: - 输出

    private var outputSection: some View {
        sectionCard("保存位置与预览", subtitle: "创建前确认文件名和保存路径") {
            if settings.packagingMode == .perItem {
                Text("将为每个源项目分别创建一个压缩包，按各自原名称命名，重名自动编号。")
                    .font(.callout)
                Text(perItemDestinationTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("文件名预览")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(outputURL.lastPathComponent)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button("选择位置…") { chooseDestination() }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("保存到")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(outputURL.deletingLastPathComponent().path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            if settings.sourceHandling == .trash {
                Text("压缩成功后会尝试把源项目移到废纸篓，未处理项目及原因会在完成后列出。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !settings.comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && settings.format == .zip {
                Text("注释：\(settings.comment)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    private var footer: some View {
        HStack {
            let invalidZipPassword = settings.format == .zip
                && !fixedPasswordDraft.isEmpty
                && fixedPasswordDraft.unicodeScalars.contains(where: { !$0.isASCII })
            if invalidZipPassword {
                Text("ZIP 密码仅支持 ASCII 字符。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Spacer()
            Button(settings.packagingMode == .perItem ? "逐项创建压缩包" : "创建压缩包") {
                performCreate()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(
                model.operation.isRunning
                || invalidZipPassword
                || (settings.packagingMode == .merged && outputURL.path.isEmpty)
                || (saveMode == .overwrite && selectedPreset == nil)
            )
        }
    }

    // MARK: - 选择与刷新

    private func selectPurpose(_ item: PackagingPurpose) {
        purpose = item
        selectedPresetID = nil
        saveMode = .once
        manuallyChosenURL = nil
        let constrained = item.constrained(item.settings())
        settings = constrained.settings
        purposeNote = constrained.note
        fixedPasswordDraft = ""
        refreshOutputURL()
        refreshIssues()
    }

    private func selectPreset(_ preset: PackagingPreset) {
        purpose = .general
        selectedPresetID = preset.id
        settings = preset.settings
        saveMode = .once
        manuallyChosenURL = nil
        purposeNote = nil
        presetNotice = nil
        fixedPasswordDraft = PresetSecretStore.password(for: preset.id)
        refreshOutputURL()
        refreshIssues()
    }

    private func restoreDefaults() {
        purpose = .general
        selectedPresetID = nil
        saveMode = .once
        manuallyChosenURL = nil
        settings = PackagingPurpose.general.settings()
        purposeNote = "已恢复默认压缩设置。"
        presetNotice = nil
        fixedPasswordDraft = ""
        refreshOutputURL()
        refreshIssues()
    }

    private func beginNewPreset() {
        editingPresetIsNew = true
        editingPreset = PackagingPreset(
            name: "新预设",
            icon: "archivebox.fill",
            color: "blue",
            settings: settings
        )
    }

    private func beginEditPreset(_ preset: PackagingPreset) {
        editingPresetIsNew = false
        editingPreset = preset
    }

    private func handlePresetEditorSave(_ saved: PackagingPreset, password: String) {
        if editingPresetIsNew {
            presetStore.addPreset(saved)
        } else {
            presetStore.update(saved)
        }
        PresetSecretStore.save(password, for: saved.id)
        selectPreset(saved)
        presetNotice = editingPresetIsNew ? "已保存新预设。" : "已更新预设。"
    }

    private func refreshOutputURL() {
        if let manual = manuallyChosenURL {
            outputURL = manual
            return
        }
        outputURL = PackagingSheet.computeOutputURL(
            sources: draft.sources,
            settings: settings,
            presetName: selectedPreset?.name ?? purpose.title
        )
    }

    private func refreshIssues() {
        guard settings.windowsFriendlyNames || settings.filenameCheck == .fix else {
            windowsIssues = []
            return
        }
        let found = WindowsCompatibilityChecker.checkTree(sources: draft.sources)
        windowsIssues = found
        var validIDs = Set(found.map(\.id))
        issueActions = issueActions.filter { validIDs.contains($0.key) }
        for issue in found where issueActions[issue.id] == nil {
            issueActions[issue.id] = .fix
        }
        validIDs.removeAll()
    }

    private var perItemDestinationTitle: String {
        if settings.destinationMode == .custom, !settings.customDestinationPath.isEmpty {
            return "保存到：\(settings.customDestinationPath)"
        }
        return "保存到：各源项目所在文件夹"
    }

    private func chooseDestination() {
        let panel = NSSavePanel()
        panel.title = "保存压缩包"
        panel.nameFieldStringValue = outputURL.lastPathComponent
        panel.allowedContentTypes = [UTType(filenameExtension: settings.format.fileExtension)]
            .compactMap { $0 }
        if panel.runModal() == .OK, let url = panel.url {
            manuallyChosenURL = url
            outputURL = url
        }
    }

    // MARK: - 创建

    private func performCreate() {
        var finalSettings = settings
        finalSettings.normalize()

        let chosenPresetName = selectedPreset?.name
        let chosenPresetIcon = selectedPreset?.icon ?? "archivebox.fill"
        let chosenPresetColor = selectedPreset?.color ?? "blue"

        let password: String?
        if finalSettings.passwordSource == .none {
            password = nil
        } else {
            guard let resolved = resolvePassword(for: finalSettings) else {
                return
            }
            password = resolved
        }
        if finalSettings.format == .zip,
           (password ?? "").unicodeScalars.contains(where: { !$0.isASCII }) {
            model.alert = AppAlert(
                title: "ZIP 密码不支持中文或非 ASCII 字符",
                message: "请改用英文、数字或英文符号，或把格式切换为 7Z。"
            )
            return
        }

        // 密码确认通过后再保存预设，避免在密码弹窗点取消或输入不合法时已经把预设写入。
        switch saveMode {
        case .overwrite:
            if let preset = selectedPreset {
                var updated = preset
                updated.settings = finalSettings
                presetStore.update(updated)
                PresetSecretStore.save(fixedPasswordDraft, for: updated.id)
            }
        case .saveAsNew:
            let trimmed = newPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = trimmed.isEmpty ? "\(chosenPresetName ?? purpose.title) 副本" : trimmed
            let newPreset = PackagingPreset(
                name: name,
                icon: chosenPresetIcon,
                color: chosenPresetColor,
                settings: finalSettings
            )
            presetStore.addPreset(newPreset)
            PresetSecretStore.save(fixedPasswordDraft, for: newPreset.id)
        case .once:
            break
        }

        var actions: [String: String] = [:]
        for issue in windowsIssues {
            let action = issueActions[issue.id] ?? .fix
            if action != .fix {
                actions[issue.id] = action.rawValue
            }
        }
        let excludePatterns = presetStore.wildcardPatterns() + finalSettings.excludePatterns
        let resolvedPresetName = selectedPreset?.name ?? purpose.title

        if finalSettings.packagingMode == .perItem {
            model.createArchivesPerItem(
                sources: draft.sources,
                settings: finalSettings,
                password: password,
                excludePatterns: excludePatterns,
                windowsNameActions: actions,
                presetName: resolvedPresetName
            )
            return
        }

        let splitSize = finalSettings.resolvedSplitVolumeSize(sources: draft.sources)
        model.createArchive(
            sources: draft.sources,
            destination: outputURL,
            settings: finalSettings,
            password: password,
            splitVolumeSize: splitSize,
            excludePatterns: excludePatterns,
            windowsNameActions: actions,
            comment: finalSettings.comment.trimmingCharacters(in: .whitespacesAndNewlines),
            presetName: resolvedPresetName,
            sourceHandling: finalSettings.sourceHandling
        )
    }

    private func resolvePassword(for settings: PackagingSettings) -> String? {
        switch settings.passwordSource {
        case .none:
            return nil
        case .fixed:
            if !fixedPasswordDraft.isEmpty { return fixedPasswordDraft }
            if let selectedPresetID {
                let stored = PresetSecretStore.password(for: selectedPresetID)
                if !stored.isEmpty { return stored }
            }
            return promptPassword("请输入固定密码")
        case .passwordBook:
            if let password = passwordBook.password(named: settings.passwordBookName) {
                return password
            }
            return promptPassword("请输入压缩包密码")
        case .ask:
            return promptPassword("请输入压缩包密码")
        }
    }

    private func promptPassword(_ title: String) -> String? {
        let name = draft.sources.count == 1
            ? draft.sources[0].lastPathComponent
            : "新建压缩包"
        return PasswordPrompt.request(
            title: title,
            message: "密码仅用于本次创建的压缩包；可勾选保存到密码本。",
            preferredName: name,
            requireConfirmation: true
        )
    }

    // MARK: - 静态输出计算

    static func renderBaseName(
        sources: [URL],
        settings: PackagingSettings,
        presetName: String,
        smartNamingEnabled: Bool? = nil
    ) -> String {
        let smart = smartNamingEnabled
            ?? (UserDefaults.standard.object(forKey: "smartNamingEnabled") as? Bool ?? true)
        let originalName: String
        if sources.count == 1, let source = sources.first {
            originalName = source.deletingPathExtension().lastPathComponent
        } else {
            originalName = "归档"
        }
        let smartAllowed = smart && settings.passwordSource == .none
        let autoSuggestion = smartAllowed
            ? PackagingSmartNaming.suggestion(sources: sources)
            : originalName
        let context = PackagingNamingContext(
            originalName: originalName,
            autoSuggestion: autoSuggestion,
            presetName: presetName.isEmpty ? "压缩预设" : presetName
        )
        return PackagingNamingTemplate.render(template: settings.namingTemplate, context: context)
    }

    static func destinationDirectory(sources: [URL], settings: PackagingSettings) -> URL {
        if settings.destinationMode == .custom, !settings.customDestinationPath.isEmpty {
            return URL(fileURLWithPath: settings.customDestinationPath, isDirectory: true)
        }
        if let first = sources.first {
            return first.deletingLastPathComponent()
        }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    }

    static func computeOutputURL(
        sources: [URL],
        settings: PackagingSettings,
        presetName: String
    ) -> URL {
        let directory = destinationDirectory(sources: sources, settings: settings)
        let base = renderBaseName(sources: sources, settings: settings, presetName: presetName)
        let preferred = directory.appendingPathComponent("\(base).\(settings.format.fileExtension)")
        return OutputPathResolver.uniqueArchiveURL(preferredURL: preferred)
    }

    // MARK: - 卡片容器

    @ViewBuilder
    private func sectionCard<Content: View>(
        _ title: String,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.secondary.opacity(0.14), lineWidth: 1)
        }
    }
}

private struct InfoBanner: View {
    let text: String
    let systemImage: String
    let tint: Color

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
            Text(text)
                .font(.caption)
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
    }
}
