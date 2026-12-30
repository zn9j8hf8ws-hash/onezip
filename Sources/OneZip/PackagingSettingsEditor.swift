import AppKit
import OneZipCore
import SwiftUI

struct PackagingSettingsEditor: View {
    @Binding var settings: PackagingSettings
    let sources: [URL]
    let purpose: PackagingPurpose
    let presetName: String
    @Binding var fixedPasswordDraft: String
    @AppStorage("smartNamingEnabled") private var smartNamingEnabled = true
    @ObservedObject private var passwordBook = PackagingPasswordBookStore.shared

    private var allowedFormats: [ArchiveFormat] {
        switch purpose {
        case .smallest:
            return [.zip, .sevenZip]
        case .linux:
            return [.tar, .tarGz, .tarBz2, .tarXz]
        default:
            return ArchiveFormat.allCases
        }
    }

    private var renderPreview: String {
        PackagingSheet.renderBaseName(
            sources: sources,
            settings: settings,
            presetName: presetName,
            smartNamingEnabled: smartNamingEnabled
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            formatAndLevel
            Divider()
            packagingModeAndSplit
            Divider()
            passwordSection
            Divider()
            namingSection
            Divider()
            exclusionsAndDestination
            Divider()
            rulesAndHandling
        }
    }

    private var formatAndLevel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("格式与强度")
                .font(.subheadline.weight(.semibold))
            Picker("格式", selection: Binding(
                get: { settings.format },
                set: { newValue in
                    settings.format = newValue
                    settings.normalize()
                    if purpose == .smallest && newValue != .zip && newValue != .sevenZip {
                        settings.format = .sevenZip
                    }
                }
            )) {
                ForEach(allowedFormats, id: \.self) { format in
                    Text(format.title).tag(format)
                }
            }
            .pickerStyle(.segmented)

            Picker("压缩强度", selection: Binding(
                get: { settings.compressionLevel },
                set: { settings.compressionLevel = $0 }
            )) {
                Text("更快").tag(CompressionLevel.fast)
                Text("均衡").tag(CompressionLevel.normal)
                Text("更小").tag(CompressionLevel.maximum)
            }
            .pickerStyle(.segmented)
            .disabled(settings.format == .tar || purpose == .smallest)

            if purpose == .smallest {
                Text("“尽可能小”仅支持 ZIP / 7Z，强度锁定为极限。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if settings.format == .tar {
                Text("TAR 仅打包，不支持压缩强度、密码和分卷。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if settings.format.isTarFamily {
                Text("TAR.GZ / BZ2 / XZ 支持选择压缩强度，不支持密码和分卷。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var packagingModeAndSplit: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("打包与分卷")
                .font(.subheadline.weight(.semibold))
            packagingModePicker
            splitControls
        }
    }

    private var packagingModePicker: some View {
        Picker("打包方式", selection: $settings.packagingMode) {
            ForEach(PackagingMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .pickerStyle(.segmented)
    }

    private var splitControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            splitModePicker
            splitDetail
        }
    }

    private var splitModePicker: some View {
        Picker("分卷", selection: splitModeBinding) {
            ForEach(PackagingSplitMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .disabled(!settings.format.supportsSplitVolumes)
    }

    private var splitModeBinding: Binding<PackagingSplitMode> {
        Binding(
            get: { settings.splitMode },
            set: { newValue in
                settings.splitMode = newValue
                settings.normalize()
            }
        )
    }

    @ViewBuilder
    private var splitDetail: some View {
        if !settings.format.supportsSplitVolumes {
            Text("此格式不支持分卷。")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if settings.splitMode == .bySize {
            splitSizeControls
        } else if settings.splitMode == .byCount {
            splitCountControls
        }
    }

    private var splitSizeBinding: Binding<Int64> {
        Binding(
            get: { settings.splitSizeBytes ?? PackagingSettings.splitSizePresets[1] },
            set: { settings.splitSizeBytes = $0 }
        )
    }

    private var splitSizeControls: some View {
        HStack(spacing: 8) {
            Text("单卷大小")
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker("预设大小", selection: splitSizeBinding) {
                ForEach(PackagingSettings.splitSizePresets, id: \.self) { size in
                    Text(byteTitle(size)).tag(size)
                }
            }
            .labelsHidden()
            .frame(width: 140)
            splitCustomSizeField
            Text("MB")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var splitCustomSizeField: some View {
        TextField("自定义 MB", value: splitCustomSizeBinding, format: .number)
            .frame(width: 90)
    }

    private var splitCustomSizeBinding: Binding<Int> {
        Binding<Int>(
            get: {
                let bytes: Int64 = settings.splitSizeBytes ?? PackagingSettings.splitSizePresets[1]
                let megabyte: Int64 = 1_048_576
                return Int(bytes / megabyte)
            },
            set: { newValue in
                let megabyte: Int64 = 1_048_576
                let safe = max(1, min(1_000_000, newValue))
                settings.splitSizeBytes = Int64(safe) * megabyte
            }
        )
    }

    private var splitCountControls: some View {
        HStack(spacing: 8) {
            Text("分卷数量")
                .font(.caption)
                .foregroundStyle(.secondary)
            splitCountField
            splitCountStepper
            Text("卷（2–999，均分体积）")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var splitCountField: some View {
        TextField("2–999", value: splitCountBinding, format: .number)
            .frame(width: 72)
    }

    private var splitCountStepper: some View {
        Stepper("", value: splitCountBinding, in: 2...999)
            .labelsHidden()
    }

    private var splitCountBinding: Binding<Int> {
        Binding(
            get: { settings.splitCount },
            set: { settings.splitCount = max(2, min(999, $0)) }
        )
    }

    private var passwordSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("密码保护")
                .font(.subheadline.weight(.semibold))
            Picker("密码来源", selection: Binding(
                get: { settings.passwordSource },
                set: { newValue in
                    settings.passwordSource = newValue
                    settings.normalize()
                }
            )) {
                ForEach(PackagingPasswordSource.allCases) { source in
                    Text(source.title).tag(source)
                }
            }
            .disabled(!settings.format.supportsEncryption)

            switch settings.passwordSource {
            case .fixed:
                SecureField("固定密码", text: $fixedPasswordDraft)
                    .textFieldStyle(.roundedBorder)
                Text("固定密码保存在系统钥匙串中，不会写入预设文件。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .passwordBook:
                if passwordBook.hasMasterPassword && passwordBook.isLocked {
                    Text("密码本当前已锁定。请先到 设置 > 密码本 解锁；或创建时在密码窗口手动输入/选择密码。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if passwordBook.entries.isEmpty {
                    Text("密码本还是空的，请到 设置 > 密码本 添加。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Picker("密码本条目", selection: $settings.passwordBookName) {
                        Text("请选择").tag("")
                        ForEach(passwordBook.entries) { entry in
                            Text(entry.name).tag(entry.name)
                        }
                    }
                }
            case .ask:
                Text("创建压缩包时再询问密码。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .none:
                EmptyView()
            }

            if !settings.format.supportsEncryption {
                Text("TAR 家族不支持密码保护。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if settings.format == .zip && !fixedPasswordDraft.isEmpty
                        && fixedPasswordDraft.unicodeScalars.contains(where: { !$0.isASCII }) {
                Text("ZIP 密码请使用英文字母、数字或英文符号；中文密码请选择 7Z。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if settings.format == .zip {
                TextField("压缩包注释（可选）", text: $settings.comment, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(2...4)
            } else {
                Text("压缩包注释仅 ZIP 创建时写入。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var namingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("命名")
                .font(.subheadline.weight(.semibold))
            Picker("命名规则", selection: Binding(
                get: { settings.namingTemplate },
                set: { settings.namingTemplate = $0 }
            )) {
                ForEach(PackagingNamingTemplate.presets, id: \.template) { item in
                    Text(item.title).tag(item.template)
                }
            }
            TextField("命名模板", text: $settings.namingTemplate)
                .textFieldStyle(.roundedBorder)
            HStack(spacing: 6) {
                ForEach([
                    ("原名称", PackagingNamingTemplate.originalToken),
                    ("自动名称", PackagingNamingTemplate.autoToken),
                    ("日期", PackagingNamingTemplate.dateToken),
                    ("时间", PackagingNamingTemplate.timeToken),
                    ("预设名称", PackagingNamingTemplate.presetToken)
                ], id: \.1) { item in
                    Button(item.0) {
                        settings.namingTemplate += item.1
                    }
                    .controlSize(.small)
                }
            }
            Toggle("智能命名推荐（本机生成，不联网）", isOn: $smartNamingEnabled)
            HStack(spacing: 6) {
                Image(systemName: "eye")
                    .foregroundStyle(.secondary)
                Text("预览：\(renderPreview).\(settings.format.fileExtension)")
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    private var exclusionsAndDestination: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("排除项目与保存位置")
                .font(.subheadline.weight(.semibold))
            Text("预设排除项（逗号或换行分隔，支持 *.md、?.log、.tar.gz）")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: Binding(
                get: { settings.excludePatterns.joined(separator: ", ") },
                set: { text in
                    settings.excludePatterns = text
                        .split(whereSeparator: { $0 == "," || $0 == "\n" })
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                }
            ))
            .frame(height: 46)
            .font(.callout)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))

            Picker("保存位置", selection: Binding(
                get: { settings.destinationMode },
                set: { settings.destinationMode = $0 }
            )) {
                ForEach(PackagingDestinationMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            if settings.destinationMode == .custom || !settings.customDestinationPath.isEmpty {
                HStack {
                    Text(settings.customDestinationPath.isEmpty ? "尚未选择文件夹" : settings.customDestinationPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("选择…") { chooseDirectory() }
                        .controlSize(.small)
                }
            }
        }
    }

    private var rulesAndHandling: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("兼容性与源文件")
                .font(.subheadline.weight(.semibold))
            Picker("文件名检查", selection: Binding(
                get: { settings.filenameCheck },
                set: { newValue in
                    settings.filenameCheck = newValue
                    settings.windowsFriendlyNames = (newValue == .fix)
                    settings.normalize()
                }
            )) {
                ForEach(PackagingFileCheckMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            Toggle("过滤 macOS 和 Windows 辅助文件", isOn: $settings.filterAuxiliaryFiles)
            Text("过滤 .DS_Store、__MACOSX、AppleDouble、Icon\\r、.git、.svn、node_modules 以及 Unix 套接字/FIFO。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker("原文件处理", selection: $settings.sourceHandling) {
                ForEach(PackagingSourceHandling.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            Text("仅全部压缩成功后处理源文件；被移走、变化、无权限或被替换的项目会逐项列出原因。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = settings.customDestinationPath.isEmpty
            ? nil
            : URL(fileURLWithPath: settings.customDestinationPath)
        if panel.runModal() == .OK, let url = panel.url {
            settings.customDestinationPath = url.path
        }
    }

    private func byteTitle(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
