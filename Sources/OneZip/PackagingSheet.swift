import AppKit
import OneZipCore
import SwiftUI
import UniformTypeIdentifiers

struct PackagingSheet: View {
    @ObservedObject var model: AppModel
    let draft: PackagingDraft
    @Environment(\.dismiss) private var dismiss

    @State private var format: ArchiveFormat
    @State private var password = ""
    @State private var outputURL: URL
    @State private var purpose: PackagingPurpose
    @State private var compressionLevel: CompressionLevel = .normal
    @State private var splitSize: Int64?
    @State private var filterAuxiliaryFiles = true
    @State private var windowsFriendlyNames = true

    init(model: AppModel, draft: PackagingDraft) {
        self.model = model
        self.draft = draft
        let defaultDirectory = draft.sources.first?.deletingLastPathComponent()
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let defaultStem: String
        if draft.sources.count == 1, let source = draft.sources.first {
            defaultStem = source.deletingPathExtension().lastPathComponent
        } else {
            defaultStem = "归档"
        }
        let preferredURL = defaultDirectory.appendingPathComponent(
            "\(defaultStem).\(ArchiveFormat.zip.fileExtension)"
        )
        let defaults = UserDefaults.standard
        let configuredFormat = ArchiveFormat(
            rawValue: defaults.string(forKey: "defaultArchiveFormat") ?? ""
        ) ?? .zip
        let configuredLevel = CompressionLevel(
            rawValue: defaults.integer(forKey: "defaultCompressionLevel")
        ) ?? .normal
        let configuredFilter = defaults.object(
            forKey: "defaultFilterAuxiliaryFiles"
        ) as? Bool ?? true
        let configuredWindowsNames = defaults.object(
            forKey: "defaultWindowsFriendlyNames"
        ) as? Bool ?? true
        _format = State(initialValue: configuredFormat)
        _purpose = State(initialValue: .general)
        _compressionLevel = State(initialValue: configuredLevel)
        _filterAuxiliaryFiles = State(initialValue: configuredFilter)
        _windowsFriendlyNames = State(initialValue: configuredWindowsNames)
        _outputURL = State(
            initialValue: OutputPathResolver.uniqueArchiveURL(
                preferredURL: preferredURL
                    .deletingPathExtension()
                    .appendingPathExtension(configuredFormat.fileExtension)
            )
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("创建压缩包")
                        .font(.title2.weight(.semibold))
                    Text("\(draft.sources.count) 个待压缩文件或文件夹")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") {
                    model.packagingDraft = nil
                    dismiss()
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("内容")
                    .font(.headline)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(draft.sources, id: \.path) { source in
                            Label(source.lastPathComponent, systemImage: "doc")
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 86)
                .padding(8)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }

            Picker("格式", selection: $format) {
                ForEach(ArchiveFormat.allCases, id: \.self) { format in
                    Text(format.title).tag(format)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: format) { _, newFormat in
                let base = outputURL.deletingPathExtension()
                outputURL = base.appendingPathExtension(newFormat.fileExtension)
            }

            Picker("用途", selection: $purpose) {
                ForEach(PackagingPurpose.allCases) { purpose in
                    Label(purpose.title, systemImage: purpose.systemImage)
                        .tag(purpose)
                }
            }
            .onChange(of: purpose) { _, newPurpose in
                applyPreset(newPurpose)
            }

            if purpose != .linux {
                Picker("压缩强度", selection: $compressionLevel) {
                    Text("存储").tag(CompressionLevel.store)
                    Text("快速").tag(CompressionLevel.fast)
                    Text("标准").tag(CompressionLevel.normal)
                    Text("最大").tag(CompressionLevel.maximum)
                }
                .pickerStyle(.segmented)
                .disabled(format == .tar)
            }

            if format == .zip || format == .sevenZip {
                Picker("分卷", selection: $splitSize) {
                    Text("不分卷").tag(Int64?.none)
                    Text("10 MB").tag(Int64?.some(10 * 1024 * 1024))
                    Text("50 MB").tag(Int64?.some(50 * 1024 * 1024))
                    Text("100 MB").tag(Int64?.some(100 * 1024 * 1024))
                    Text("500 MB").tag(Int64?.some(500 * 1024 * 1024))
                    Text("1 GB").tag(Int64?.some(1024 * 1024 * 1024))
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                Toggle("过滤 macOS 和 Windows 辅助文件", isOn: $filterAuxiliaryFiles)
                Toggle("自动修复 Windows 不兼容文件名", isOn: $windowsFriendlyNames)
                    .disabled(format == .tar)
                if windowsFriendlyNames {
                    Text("源文件不会改名；OneZip 会在临时目录中生成兼容名称后再压缩。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("密码")
                    .font(.headline)
                SecureField("可选", text: $password)
                    .textFieldStyle(.roundedBorder)
                    .disabled(format == .tar)
                if format == .tar {
                    Text("TAR 仅打包目录结构，不支持密码或压缩强度。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if format == .zip && password.unicodeScalars.contains(where: { !$0.isASCII }) {
                    Text("ZIP 密码请使用英文字母、数字或英文符号；中文密码请选择 7Z。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("保存到")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(outputURL.path)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button("选择位置…") {
                    chooseDestination()
                }
            }

            if model.operation.isRunning {
                if let progress = model.operation.progress {
                    ProgressView(value: progress)
                } else {
                    ProgressView()
                }
                Text(model.operation.detail ?? model.operation.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("创建压缩包") {
                    model.createArchive(
                        sources: draft.sources,
                        destination: outputURL,
                        format: format,
                        password: password.isEmpty || format == .tar ? nil : password,
                        compressionLevel: compressionLevel,
                        splitVolumeSize: splitSize,
                        filterAuxiliaryFiles: filterAuxiliaryFiles,
                        windowsFriendlyNames: windowsFriendlyNames
                    )
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(
                    model.operation.isRunning
                        || outputURL.path.isEmpty
                        || (format == .zip && password.unicodeScalars.contains(where: { !$0.isASCII }))
                )
            }
        }
        .padding(22)
        .frame(width: 560)
        .overlay {
            if let alert = model.alert {
                OneZipAlertOverlay(alert: alert) {
                    model.alert = nil
                }
            }
        }
    }

    private func chooseDestination() {
        let panel = NSSavePanel()
        panel.title = "保存压缩包"
        panel.nameFieldStringValue = outputURL.lastPathComponent
        panel.allowedContentTypes = [UTType(filenameExtension: format.fileExtension)]
            .compactMap { $0 }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        outputURL = url
    }

    private func applyPreset(_ preset: PackagingPurpose) {
        switch preset {
        case .general:
            let defaults = UserDefaults.standard
            format = ArchiveFormat(
                rawValue: defaults.string(forKey: "defaultArchiveFormat") ?? ""
            ) ?? .zip
            compressionLevel = CompressionLevel(
                rawValue: defaults.integer(forKey: "defaultCompressionLevel")
            ) ?? .normal
            filterAuxiliaryFiles = defaults.object(
                forKey: "defaultFilterAuxiliaryFiles"
            ) as? Bool ?? true
            windowsFriendlyNames = defaults.object(
                forKey: "defaultWindowsFriendlyNames"
            ) as? Bool ?? true
            splitSize = nil
        case .mac:
            format = .zip
            compressionLevel = .normal
            filterAuxiliaryFiles = false
            windowsFriendlyNames = false
        case .smallest:
            format = .sevenZip
            compressionLevel = .maximum
            filterAuxiliaryFiles = false
            windowsFriendlyNames = false
        case .linux:
            format = .tar
            compressionLevel = .store
            filterAuxiliaryFiles = true
            windowsFriendlyNames = false
            splitSize = nil
        case .windows:
            format = .zip
            compressionLevel = .normal
            filterAuxiliaryFiles = true
            windowsFriendlyNames = true
        }
    }
}

private enum PackagingPurpose: String, CaseIterable, Identifiable {
    case general
    case mac
    case smallest
    case linux
    case windows

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "通用分享"
        case .mac: return "Mac 之间"
        case .smallest: return "尽可能小"
        case .linux: return "Linux / 服务器"
        case .windows: return "Windows 用户"
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "square.and.arrow.up"
        case .mac: return "desktopcomputer"
        case .smallest: return "arrow.down.right.and.arrow.up.left"
        case .linux: return "terminal"
        case .windows: return "pc"
        }
    }
}
