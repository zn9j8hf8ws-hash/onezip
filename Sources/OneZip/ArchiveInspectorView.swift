import AppKit
import OneZipCore
import SwiftUI
import UniformTypeIdentifiers

/// 右侧详情面板：未选中显示压缩包详情，选中单项显示文件详情，多选显示所选内容。
struct ArchiveInspectorView: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject private var themeAccent: ThemeAccentStore

    private var panelTitle: String {
        switch model.selection.count {
        case 0: return "压缩包详情"
        case 1: return model.selectedEntries.first?.isDirectory == true ? "文件夹详情" : "文件详情"
        default: return "所选内容"
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(OneZipTheme.pathBorder)
                .frame(width: 1)

            VStack(spacing: 0) {
                Text(panelTitle)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(OneZipTheme.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .padding(.bottom, 12)

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if model.selection.count > 1 {
                            multiSelectionSection
                        } else if let entry = model.selectedEntries.first {
                            ItemDetailSection(model: model, entry: entry)
                                .id(entry.id)
                        } else if let archive = model.archive {
                            archiveSection(archive)
                        } else {
                            Text("未打开压缩包")
                                .font(.system(size: 14))
                                .foregroundStyle(OneZipTheme.textSecondary)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(OneZipTheme.windowBackground)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .padding(6)
            .background(
                OneZipTheme.inspectorTint,
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            .padding(10)
        }
        .frame(maxHeight: .infinity)
        .background(OneZipTheme.windowBackground)
    }

    // MARK: - 压缩包详情

    @ViewBuilder
    private func archiveSection(_ archive: ArchiveContents) -> some View {
        previewBox {
            Image(nsImage: NSWorkspace.shared.icon(forFile: archive.url.path))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 104, height: 112)
        }
        .onDrag {
            NSItemProvider(contentsOf: archive.url) ?? NSItemProvider()
        }
        .help("拖出压缩包")

        Text(archive.url.lastPathComponent)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(OneZipTheme.textPrimary)
            .textSelection(.enabled)
            .lineLimit(2)
            .truncationMode(.middle)
            .padding(.top, 16)

        Text(archive.formatName.hasSuffix("压缩包") ? archive.formatName : "\(archive.formatName) 压缩包")
            .font(.system(size: 14))
            .foregroundStyle(OneZipTheme.textSecondary)
            .padding(.top, 4)

        statusBadge

        VStack(spacing: 0) {
            InspectorInfoRow(
                title: "大小",
                value: ByteCountFormatter.string(
                    fromByteCount: fileSize(of: archive.url),
                    countStyle: .file
                )
            )
            rowDivider
            InspectorInfoRow(title: "项目", value: "共 \(archive.entries.count) 项")
            rowDivider
            InspectorInfoRow(
                title: "加密",
                value: archive.isEncrypted ? "是（\(archive.encryptedCount) 项）" : "否"
            )
            rowDivider
            InspectorInfoRow(title: "修改日期", value: fileModifiedText(of: archive.url), wraps: true)
            rowDivider
            InspectorInfoRow(
                title: "位置",
                value: (archive.url.deletingLastPathComponent().path as NSString)
                    .abbreviatingWithTildeInPath,
                wraps: true
            )
        }
        .padding(.top, 16)

        if model.hiddenAuxiliaryCount > 0 {
            Text("已隐藏 \(model.hiddenAuxiliaryCount) 个辅助项目")
                .font(.system(size: 12))
                .foregroundStyle(OneZipTheme.textSecondary)
                .padding(.top, 10)
        }

        if let comment = archive.comment, !comment.isEmpty {
            commentSection(comment)
                .padding(.top, 14)
        }
    }

    private var statusBadge: some View {
        let status = model.archiveEditStatus
        let foreground: Color
        let background: Color
        let symbol: String
        switch status {
        case .editable:
            foreground = OneZipTheme.editableText
            background = OneZipTheme.editableBackground
            symbol = "✓ "
        case .autoWriteBack:
            foreground = OneZipTheme.previewSelectedText
            background = OneZipTheme.previewSelectedBackground
            symbol = "↻ "
        case .readOnly:
            foreground = OneZipTheme.readOnlyText
            background = OneZipTheme.readOnlyBackground
            symbol = "🔒 "
        case .pendingCreation:
            foreground = OneZipTheme.textSecondary
            background = OneZipTheme.breadcrumbPill
            symbol = "＋ "
        }
        return HStack(spacing: 0) {
            Text("\(symbol)\(status.title)")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(foreground)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(background, in: Capsule())
            Spacer(minLength: 0)
        }
        .padding(.top, 10)
        .help(model.archiveEditStatusDetail)
    }

    private func commentSection(_ comment: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("压缩包注释")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(OneZipTheme.textPrimary)
                Spacer(minLength: 8)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(comment, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 12))
                        .foregroundStyle(OneZipTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .help("复制注释")
            }
            Text(comment)
                .font(.system(size: 13))
                .foregroundStyle(OneZipTheme.textSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(OneZipTheme.breadcrumbPill, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    // MARK: - 多选

    private var multiSelectionSection: some View {
        Group {
            previewBox {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 76))
                    .foregroundStyle(OneZipTheme.accent)
                    .frame(width: 104, height: 112)
            }

            Text("已选 \(model.selection.count) 项")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(OneZipTheme.textPrimary)
                .padding(.top, 16)

            Text("当前文件夹")
                .font(.system(size: 14))
                .foregroundStyle(OneZipTheme.textSecondary)
                .padding(.top, 4)
        }
    }

    // MARK: - 通用

    @ViewBuilder
    private func previewBox<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(OneZipTheme.previewTint)
            content()
        }
        .frame(width: 136, height: 136)
        .frame(maxWidth: .infinity)
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(OneZipTheme.infoDivider)
            .frame(height: 1)
    }

    private func fileSize(of url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }

    private func fileModifiedText(of url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        guard let date = values?.contentModificationDate else { return "未知" }
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.dateFormat = "HH:mm"
            return "今天 \(formatter.string(from: date))"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy/M/d HH:mm"
        return formatter.string(from: date)
    }
}

private struct ItemDetailSection: View {
    @ObservedObject var model: AppModel
    @EnvironmentObject private var themeAccent: ThemeAccentStore
    let entry: ArchiveEntry
    @State private var thumbnail: NSImage?
    @State private var metadata = EntryInspectorMetadata()
    @State private var didFinishMetadata = false

    private struct DetailRow {
        let title: String
        let value: String
        var wraps = false
    }

    var body: some View {
        Group {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(OneZipTheme.previewTint)
                iconPreview
            }
            .frame(width: 136, height: 136)
            .frame(maxWidth: .infinity)

            Text(entry.displayName)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(OneZipTheme.textPrimary)
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
                .padding(.top, 16)

            Text(entry.isDirectory ? "文件夹" : typeDescription)
                .font(.system(size: 14))
                .foregroundStyle(OneZipTheme.textSecondary)
                .padding(.top, 4)

            VStack(spacing: 0) {
                ForEach(Array(infoRows.enumerated()), id: \.offset) { index, row in
                    if index > 0 {
                        Rectangle()
                            .fill(OneZipTheme.infoDivider)
                            .frame(height: 1)
                    }
                    InspectorInfoRow(
                        title: row.title,
                        value: row.value,
                        wraps: row.wraps
                    )
                }
            }
            .padding(.top, 16)

            if entry.isSymbolicLink {
                VStack(spacing: 0) {
                    InspectorInfoRow(
                        title: "符号链接",
                        value: entry.linkTarget ?? "未知",
                        wraps: true
                    )
                }
                .padding(.top, 6)
            }
        }
        .task(id: entry.id) {
            thumbnail = nil
            metadata = EntryInspectorMetadata()
            didFinishMetadata = false
            let loaded = await model.inspectorMetadata(for: entry)
            guard !Task.isCancelled else { return }
            metadata = loaded
            didFinishMetadata = true
            if entry.isImage {
                let image = await model.imageThumbnail(for: entry)
                guard !Task.isCancelled else { return }
                thumbnail = image
            }
        }
    }

    private var metadataKind: DocumentMetadataKind? {
        DocumentMetadataKind.kind(for: entry)
    }

    private var isLoadingMetadata: Bool {
        guard !didFinishMetadata else { return false }
        return entry.isDirectory || metadataKind != nil
    }

    private var infoRows: [DetailRow] {
        var rows: [DetailRow] = []

        if entry.isDirectory {
            rows.append(DetailRow(title: "文件数", value: folderCountText))
            rows.append(DetailRow(title: "大小", value: folderSizeText))
        } else {
            switch metadataKind {
            case .image:
                rows.append(DetailRow(title: "像素尺寸", value: pixelSizeText))
            case .pdf:
                rows.append(DetailRow(title: "页数", value: countText(metadata.pdfPageCount, unit: "页")))
            case .word:
                rows.append(DetailRow(title: "页数", value: countText(metadata.wordPageCount, unit: "页")))
                rows.append(DetailRow(title: "字数", value: countText(metadata.wordCount, unit: "字", grouped: true)))
            case .spreadsheet:
                rows.append(DetailRow(title: "工作表", value: countText(metadata.sheetCount, unit: "个")))
            case .presentation:
                rows.append(DetailRow(title: "幻灯片", value: countText(metadata.slideCount, unit: "张")))
            case .text:
                rows.append(DetailRow(title: "行数", value: countText(metadata.lineCount, unit: "行", grouped: true)))
                rows.append(DetailRow(title: "字符数", value: countText(metadata.characterCount, unit: "个", grouped: true)))
            case nil:
                break
            }
            rows.append(DetailRow(title: "大小", value: sizeText))
        }

        rows.append(DetailRow(title: "修改日期", value: modifiedDateText, wraps: true))
        rows.append(DetailRow(title: "所在位置", value: locationText, wraps: true))
        return rows
    }

    private var locationText: String {
        guard !entry.parentPath.isEmpty else { return "根目录" }
        return entry.parentPath
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { ArchiveNameSanitizer.display(String($0)) }
            .joined(separator: "/")
    }

    private var sizeText: String {
        guard entry.hasKnownSize else { return "未知" }
        return byteCountText(entry.size)
    }

    private var folderCountText: String {
        if isLoadingMetadata { return "统计中…" }
        guard let count = metadata.folderFileCount else { return "未知" }
        return "共 \(count) 项"
    }

    private var folderSizeText: String {
        if isLoadingMetadata { return "统计中…" }
        if metadata.folderHasUnknownSize { return "未知" }
        guard let total = metadata.folderTotalSize else { return "未知" }
        return byteCountText(total)
    }

    private var pixelSizeText: String {
        if isLoadingMetadata { return "读取中…" }
        guard let width = metadata.pixelWidth, let height = metadata.pixelHeight else {
            return "未知"
        }
        return "\(width) × \(height) 像素"
    }

    private func countText(_ value: Int?, unit: String, grouped: Bool = false) -> String {
        if isLoadingMetadata { return "读取中…" }
        guard let value else { return "未知" }
        let number = grouped ? value.formatted() : "\(value)"
        return "\(number) \(unit)"
    }

    private func byteCountText(_ bytes: Int64) -> String {
        if bytes == 0 { return "0 KB" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private var modifiedDateText: String {
        guard let date = entry.modified else { return "未知" }
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        if calendar.isDateInToday(date) {
            formatter.dateFormat = "HH:mm"
            return "今天 \(formatter.string(from: date))"
        }
        formatter.dateFormat = "yyyy/M/d HH:mm"
        return formatter.string(from: date)
    }

    private var typeDescription: String {
        let ext = entry.fileExtension
        guard !ext.isEmpty else { return "文件" }
        if let type = UTType(filenameExtension: ext),
           let description = type.localizedDescription {
            return description
        }
        return "\(ext.uppercased()) 文件"
    }

    @ViewBuilder
    private var iconPreview: some View {
        if let thumbnail {
            Image(nsImage: thumbnail)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 100, height: 100)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else if entry.isDirectory {
            Image(nsImage: FolderIconRenderer.folderImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 100, height: 100)
        } else {
            Image(nsImage: FileIconCache.constrainedIcon(
                for: entry.fileExtension,
                maxDimension: 100
            ))
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: 100, height: 100)
        }
    }
}

private struct InspectorInfoRow: View {
    let title: String
    let value: String
    var wraps = false

    var body: some View {
        HStack(alignment: wraps ? .top : .firstTextBaseline, spacing: 12) {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(OneZipTheme.textSecondary)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 13))
                .foregroundStyle(OneZipTheme.textPrimary)
                .multilineTextAlignment(.trailing)
                .lineLimit(wraps ? 3 : 1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .padding(.vertical, 9)
    }
}
