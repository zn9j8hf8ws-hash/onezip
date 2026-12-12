import AppKit
import QuickLookUI

final class PreviewViewController: NSViewController, QLPreviewingController {
    private let textView = NSTextView()
    private var requestGeneration = 0

    override func loadView() {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false

        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textContainerInset = NSSize(width: 16, height: 14)
        textView.string = "正在读取压缩包…"

        scrollView.documentView = textView
        view = scrollView
    }

    func preparePreviewOfFile(
        at url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        requestGeneration += 1
        let generation = requestGeneration
        textView.string = "正在读取 \(url.lastPathComponent)…"

        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, requestGeneration == generation else { return }
            requestGeneration += 1
            textView.string = """
            \(url.lastPathComponent)

            正在后台准备完整预览。

            可右键选择“用 OneZip 浏览”查看全部内容。
            """
            completionHandler(nil)
        }

        Task { @MainActor in
            do {
                let previewText: String
                if isZIPBased(url) {
                    previewText = try zipPreviewText(url)
                } else {
                    let contents = try await ArchiveEngine.shared.list(archiveURL: url)
                    previewText = text(for: contents)
                }
                guard requestGeneration == generation else { return }
                requestGeneration += 1
                textView.string = previewText
                completionHandler(nil)
            } catch {
                guard requestGeneration == generation else { return }
                requestGeneration += 1
                let message = """
                \(url.lastPathComponent)

                无法生成 OneZip 预览。

                \(error.localizedDescription)

                可右键选择“用 OneZip 浏览”继续处理。
                """
                textView.string = message
                completionHandler(nil)
            }
        }
    }

    private func isZIPBased(_ url: URL) -> Bool {
        ["zip", "zipx", "jar", "apk"].contains(url.pathExtension.lowercased())
    }

    private func zipPreviewText(_ url: URL) throws -> String {
        let entries = try ZIPDirectoryReader.read(url: url)
        var lines = [
            "OneZip Preview",
            "",
            "文件：\(url.lastPathComponent)",
            "格式：ZIP",
            "项目：\(entries.count)",
            ""
        ]
        for entry in entries.prefix(5_000) {
            let marker = entry.isDirectory ? "DIR " : "    "
            lines.append(
                "\(marker)\(ArchiveNameSanitizer.display(entry.name))    \(entry.uncompressedSize) B"
            )
        }
        if entries.count > 5_000 {
            lines.append("")
            lines.append("… 另有 \(entries.count - 5_000) 个条目")
        }
        return lines.joined(separator: "\n")
    }

    private func text(for contents: ArchiveContents) -> String {
        var lines = [
            "OneZip Preview",
            "",
            "文件：\(contents.url.lastPathComponent)",
            "格式：\(contents.formatName)",
            "项目：\(contents.entries.count)",
            ""
        ]

        let visibleEntries = contents.entries.prefix(5_000)
        for entry in visibleEntries {
            let marker = entry.isDirectory ? "DIR " : "    "
            let size = entry.hasKnownSize
                ? ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file)
                : "—"
            lines.append(
                "\(marker)\(ArchiveNameSanitizer.display(entry.path))    \(size)"
            )
        }
        if contents.entries.count > visibleEntries.count {
            lines.append("")
            lines.append("… 另有 \(contents.entries.count - visibleEntries.count) 个条目")
        }
        return lines.joined(separator: "\n")
    }
}
