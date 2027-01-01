import AppKit
import QuickLookThumbnailing

final class ThumbnailProvider: QLThumbnailProvider {
    private static let previewExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "gif", "bmp", "tif", "tiff", "webp"
    ]

    override func provideThumbnail(
        for request: QLFileThumbnailRequest,
        _ handler: @escaping (QLThumbnailReply?, Error?) -> Void
    ) {
        let fileURL = request.fileURL
        let size = request.maximumSize
        Task.detached(priority: .utility) {
            let preview = await Self.firstImagePreview(for: fileURL)
            DispatchQueue.main.async {
                let reply = QLThumbnailReply(
                    contextSize: size,
                    currentContextDrawing: {
                        if let preview {
                            Self.drawPreview(preview, in: NSRect(origin: .zero, size: size))
                        } else {
                            Self.drawFallbackIcon(for: fileURL, in: NSRect(origin: .zero, size: size))
                        }
                        return true
                    }
                )
                handler(reply, nil)
            }
        }
    }

    /// 读取 ZIP 压缩包内第一张图片作为缩略图；失败时返回 nil，由界面回退到系统格式图标。
    /// Quick Look 缩略图扩展受沙盒限制不能启动外置 7zz，这里直接复用核心的原生 ZIP 解析/解压。
    private static func firstImagePreview(for archiveURL: URL) async -> NSImage? {
        guard let entries = try? ZIPDirectoryReader.read(url: archiveURL) else { return nil }
        let candidates = entries
            .filter { entry in
                !entry.isDirectory
                    && !(entry.isEncrypted ?? false)
                    && previewExtensions.contains((entry.name as NSString).pathExtension.lowercased())
                    && entry.uncompressedSize > 0
                    && entry.uncompressedSize <= 40 * 1024 * 1024
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        for first in candidates {
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent("OneZipThumb-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: destination) }
            do {
                try FileManager.default.createDirectory(
                    at: destination,
                    withIntermediateDirectories: true
                )
                let extracted = try await NativeZIPExtractor.extract(
                    archiveURL: archiveURL,
                    destinationURL: destination,
                    selectedPaths: [first.name],
                    excludedPaths: [],
                    concurrency: 1,
                    progress: nil
                )
                guard extracted else { continue }
                guard let enumerator = FileManager.default.enumerator(
                    at: destination,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }
                for case let url as URL in enumerator {
                    let isRegular = (try? url.resourceValues(forKeys: [.isRegularFileKey]))?
                        .isRegularFile ?? false
                    guard isRegular else { continue }
                    if let data = try? Data(contentsOf: url), let image = NSImage(data: data) {
                        return image
                    }
                }
            } catch {
                continue
            }
        }
        return nil
    }

    private static func drawPreview(_ image: NSImage, in rect: NSRect) {
        NSColor.clear.setFill()
        rect.fill()
        let inset = min(rect.width, rect.height) * 0.06
        let target = rect.insetBy(dx: inset, dy: inset)
        let path = NSBezierPath(
            roundedRect: target,
            xRadius: min(target.width, target.height) * 0.1,
            yRadius: min(target.width, target.height) * 0.1
        )
        NSGraphicsContext.current?.saveGraphicsState()
        path.addClip()
        NSColor.white.setFill()
        target.fill()
        let imageSize = image.size
        guard imageSize.width > 0, imageSize.height > 0 else {
            NSGraphicsContext.current?.restoreGraphicsState()
            return
        }
        let scale = min(target.width / imageSize.width, target.height / imageSize.height)
        let drawSize = NSSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let drawRect = NSRect(
            x: target.midX - drawSize.width / 2,
            y: target.midY - drawSize.height / 2,
            width: drawSize.width,
            height: drawSize.height
        )
        image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.current?.restoreGraphicsState()
        NSColor.black.withAlphaComponent(0.12).setStroke()
        path.lineWidth = max(1, rect.width * 0.012)
        path.stroke()
    }

    private static func drawFallbackIcon(for url: URL, in rect: NSRect) {
        NSColor.clear.setFill()
        rect.fill()
        let iconSize = min(rect.width, rect.height) * 0.82
        let iconRect = NSRect(
            x: rect.midX - iconSize / 2,
            y: rect.midY - iconSize / 2,
            width: iconSize,
            height: iconSize
        )
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = iconRect.size
        icon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1)
    }
}
