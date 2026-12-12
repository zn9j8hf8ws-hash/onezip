import AppKit
import FinderSync

final class FinderSync: FIFinderSync {
    private let archiveExtensions: Set<String> = [
        "zip", "zipx", "7z", "rar", "cbr", "tar", "tgz", "tbz", "tbz2",
        "txz", "gz", "gzip", "bz2", "bzip2", "xz", "lzma", "lz", "jar",
        "apk", "cab", "cpio", "arj", "lha", "lzh", "xar", "rpm", "msi", "pkg"
    ]

    override init() {
        super.init()
        FIFinderSyncController.default().directoryURLs = [
            URL(fileURLWithPath: "/", isDirectory: true)
        ]
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        let selected = selectedURLs()
        let target = FIFinderSyncController.default().targetedURL()
        let urls: [URL]
        switch menuKind {
        case .contextualMenuForItems:
            urls = selected
        case .contextualMenuForContainer, .toolbarItemMenu:
            urls = selected.isEmpty ? target.map { [$0] } ?? [] : selected
        case .contextualMenuForSidebar:
            return nil
        @unknown default:
            return nil
        }
        guard !urls.isEmpty else { return nil }

        let menu = NSMenu(title: "OneZip")
        let selectedArchives = urls.filter {
            archiveExtensions.contains($0.pathExtension.lowercased())
        }

        if !selectedArchives.isEmpty {
            menu.addItem(
                menuItem(
                    title: "用 OneZip 浏览",
                    action: #selector(browseWithOneZip(_:)),
                    urls: selectedArchives
                )
            )
            menu.addItem(
                menuItem(
                    title: "快速解压到当前目录",
                    action: #selector(quickExtractWithOneZip(_:)),
                    urls: selectedArchives
                )
            )
            menu.addItem(.separator())
        }

        menu.addItem(
            menuItem(
                title: "发送到 OneZip 压缩",
                action: #selector(compressWithOneZip(_:)),
                urls: urls
            )
        )
        return menu
    }

    @objc private func browseWithOneZip(_ sender: NSMenuItem) {
        openURLScheme("browse", urls: urls(from: sender))
    }

    @objc private func quickExtractWithOneZip(_ sender: NSMenuItem) {
        let urls = urls(from: sender).filter {
            archiveExtensions.contains($0.pathExtension.lowercased())
        }
        openURLScheme("quick-extract", urls: urls)
    }

    @objc private func compressWithOneZip(_ sender: NSMenuItem) {
        openURLScheme("compress", urls: urls(from: sender))
    }

    private func urls(from sender: NSMenuItem) -> [URL] {
        sender.representedObject as? [URL] ?? selectedURLs()
    }

    private func menuItem(title: String, action: Selector, urls: [URL]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = urls
        return item
    }

    private func openURLScheme(_ action: String, urls: [URL]) {
        guard !urls.isEmpty else { return }
        var components = URLComponents()
        components.scheme = "onezip"
        components.host = action
        components.queryItems = urls.map {
            URLQueryItem(name: "path", value: $0.path)
        }
        if let url = components.url {
            NSWorkspace.shared.open(url)
        }
    }

    private func selectedURLs() -> [URL] {
        FIFinderSyncController.default().selectedItemURLs() ?? []
    }
}
