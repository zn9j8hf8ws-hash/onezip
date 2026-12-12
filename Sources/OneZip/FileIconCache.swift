import AppKit
import UniformTypeIdentifiers

enum FileIconCache {
    private static let cache = NSCache<NSString, NSImage>()

    static func icon(for fileExtension: String) -> NSImage {
        let key = (fileExtension.isEmpty ? "data" : fileExtension) as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        let type = UTType(filenameExtension: fileExtension) ?? .data
        let icon = NSWorkspace.shared.icon(for: type)
        cache.setObject(icon, forKey: key)
        return icon
    }

    static func constrainedIcon(
        for fileExtension: String,
        maxDimension: CGFloat
    ) -> NSImage {
        let source = icon(for: fileExtension)
        let size = source.size
        guard size.width > maxDimension || size.height > maxDimension else {
            return source
        }
        let scale = min(
            maxDimension / max(size.width, 1),
            maxDimension / max(size.height, 1)
        )
        let target = NSSize(
            width: max(1, size.width * scale),
            height: max(1, size.height * scale)
        )
        let result = NSImage(size: target)
        result.lockFocus()
        source.draw(
            in: NSRect(origin: .zero, size: target),
            from: NSRect(origin: .zero, size: size),
            operation: .copy,
            fraction: 1
        )
        result.unlockFocus()
        return result
    }
}
