import AppKit
import QuickLookThumbnailing

final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(
        for request: QLFileThumbnailRequest,
        _ handler: @escaping (QLThumbnailReply?, Error?) -> Void
    ) {
        let size = request.maximumSize
        let reply = QLThumbnailReply(
            contextSize: size,
            currentContextDrawing: {
                let rect = NSRect(origin: .zero, size: size)
                NSColor.clear.setFill()
                rect.fill()

                let iconSize = min(size.width, size.height) * 0.72
                let iconRect = NSRect(
                    x: (size.width - iconSize) / 2,
                    y: (size.height - iconSize) / 2,
                    width: iconSize,
                    height: iconSize
                )
                let image = NSImage(
                    systemSymbolName: "archivebox.fill",
                    accessibilityDescription: "Archive"
                )
                image?.draw(in: iconRect)
                return true
            }
        )
        handler(reply, nil)
    }
}
