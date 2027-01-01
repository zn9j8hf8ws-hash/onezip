import AppKit
import FinderSync

final class FinderSync: FIFinderSync {
    private let archiveExtensions: Set<String> = [
        "zip", "zipx", "7z", "rar", "cbr", "tar", "tgz", "tbz", "tbz2",
        "txz", "gz", "gzip", "bz2", "bzip2", "xz", "lzma", "lz", "jar",
        "apk", "cab", "cpio", "arj", "lha", "lzh", "xar", "rpm", "msi",
        "pkg", "exe", "swf", "war", "itz", "iso", "dmg", "wim", "swm",
        "esd", "lz4", "zst", "tzst", "tzstd", "cbz", "cbt", "cb7", "ear",
        "epub", "xpi", "nupkg", "whl", "ipa", "vsix", "appx", "odt", "ods", "odp"
    ]

    private func isArchiveURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if archiveExtensions.contains(ext) { return true }
        if ext.count == 3, ext.allSatisfy(\.isNumber), ext != "000" { return true }
        if ext.count == 3, let first = ext.first, first == "z" || first == "r",
           let number = Int(ext.dropFirst()), (0...99).contains(number) {
            return true
        }
        return false
    }

    private struct MenuNode: Decodable {
        let id: String
        let title: String
        let action: String?
        let children: [MenuNode]?
    }

    override init() {
        super.init()
        FIFinderSyncController.default().directoryURLs = [
            URL(fileURLWithPath: "/", isDirectory: true)
        ]
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard loadEnabled() else { return nil }
        let selected = selectedURLs()
        let target = FIFinderSyncController.default().targetedURL()
        let urls: [URL]
        let scene: String
        switch menuKind {
        case .contextualMenuForItems:
            urls = selected
            let allArchives = !urls.isEmpty && urls.allSatisfy(isArchiveURL)
            scene = allArchives ? "archives" : "files"
        case .contextualMenuForContainer, .toolbarItemMenu:
            urls = selected.isEmpty ? target.map { [$0] } ?? [] : selected
            if selected.isEmpty {
                scene = "container"
            } else {
                scene = selected.allSatisfy(isArchiveURL) ? "archives" : "files"
            }
        case .contextualMenuForSidebar:
            return nil
        @unknown default:
            return nil
        }
        guard !urls.isEmpty else { return nil }

        // 文件夹空白处场景：解压/检验类动作用于当前文件夹里的压缩包；压缩类动作仍作用于文件夹本身。
        let selectedArchives = scene == "container"
            ? archivesInsideFolders(urls)
            : urls.filter(isArchiveURL)

        let menu = NSMenu(title: "OneZip")
        menu.autoenablesItems = false
        // 已经自定义过菜单（配置文件存在）时，只按配置生成；配置里没有条目就不显示菜单，
        // 不能回落到内置默认菜单，否则用户把条目全删了菜单还会冒出来。
        if let config = loadConfigOrNil() {
            for node in config[scene] ?? [] {
                append(node, to: menu, urls: urls, archives: selectedArchives)
            }
            return menu.items.isEmpty ? nil : menu
        }

        // 没有自定义配置时的默认菜单。
        if !selectedArchives.isEmpty {
            menu.addItem(menuItem(title: "用 OneZip 浏览", action: #selector(browseWithOneZip(_:)), urls: selectedArchives))
            menu.addItem(menuItem(title: "快速解压到当前目录", action: #selector(quickExtractWithOneZip(_:)), urls: selectedArchives))
            menu.addItem(menuItem(title: "快速解压到…", action: #selector(quickExtractToWithOneZip(_:)), urls: selectedArchives))
            menu.addItem(menuItem(title: "检验压缩包", action: #selector(verifyWithOneZip(_:)), urls: selectedArchives))
            menu.addItem(.separator())
        }
        menu.addItem(menuItem(title: "发送到 OneZip 压缩", action: #selector(compressWithOneZip(_:)), urls: urls))
        menu.addItem(menuItem(title: "为每个项目分别创建压缩包", action: #selector(compressEachWithOneZip(_:)), urls: urls))
        return menu
    }

    private func archivesInsideFolders(_ urls: [URL]) -> [URL] {
        let fm = FileManager.default
        var result: [URL] = []
        for url in urls {
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { continue }
            let items = (try? fm.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )) ?? []
            result.append(contentsOf: items.filter(isArchiveURL).sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            })
        }
        return result
    }

    private func loadEnabled() -> Bool {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OneZip", isDirectory: true)
        let url = support.appendingPathComponent("finder-menu-enabled.json")
        guard let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode([String: Bool].self, from: data),
              let enabled = payload["enabled"] else {
            return true
        }
        return enabled
    }

    private func loadConfigOrNil() -> [String: [MenuNode]]? {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OneZip", isDirectory: true)
        let url = support.appendingPathComponent("finder-menu.json")
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: [MenuNode]].self, from: data) else {
            return nil
        }
        return decoded
    }

    private func append(_ node: MenuNode, to menu: NSMenu, urls: [URL], archives: [URL]) {
        if node.action == "separator" {
            menu.addItem(.separator())
            return
        }
        if let children = node.children {
            let item = NSMenuItem(title: node.title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: node.title)
            submenu.autoenablesItems = false
            for child in children {
                append(child, to: submenu, urls: urls, archives: archives)
            }
            item.submenu = submenu
            menu.addItem(item)
            return
        }
        guard let action = node.action else { return }
        switch action {
        case "browse":
            guard !archives.isEmpty else { return }
            menu.addItem(menuItem(title: node.title, action: #selector(browseWithOneZip(_:)), urls: archives))
        case "quick-extract":
            guard !archives.isEmpty else { return }
            menu.addItem(menuItem(title: node.title, action: #selector(quickExtractWithOneZip(_:)), urls: archives))
        case "quick-extract-to":
            guard !archives.isEmpty else { return }
            menu.addItem(menuItem(title: node.title, action: #selector(quickExtractToWithOneZip(_:)), urls: archives))
        case "verify":
            guard !archives.isEmpty else { return }
            menu.addItem(menuItem(title: node.title, action: #selector(verifyWithOneZip(_:)), urls: archives))
        case "compress-default":
            menu.addItem(menuItem(title: node.title, action: #selector(compressDefaultWithOneZip(_:)), urls: urls))
        case "compress-pinned":
            menu.addItem(menuItem(title: node.title, action: #selector(compressPinnedWithOneZip(_:)), urls: urls))
        case "compress-preset":
            menu.addItem(menuItem(title: node.title, action: #selector(compressPresetWithOneZip(_:)), urls: urls))
        case "compress-choose":
            menu.addItem(menuItem(title: node.title, action: #selector(compressWithOneZip(_:)), urls: urls))
        case "compress-each":
            menu.addItem(menuItem(title: node.title, action: #selector(compressEachWithOneZip(_:)), urls: urls))
        case "extract-common":
            guard !archives.isEmpty else { return }
            let dirs = commonDirectories()
            let item = NSMenuItem(title: node.title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: node.title)
            submenu.autoenablesItems = false
            for (index, path) in dirs.enumerated() {
                let title = (path as NSString).abbreviatingWithTildeInPath
                submenu.addItem(menuItem(
                    title: title,
                    action: #selector(extractToCommonWithOneZip(_:)),
                    urls: archives,
                    extra: String(index)
                ))
            }
            if dirs.isEmpty {
                let empty = NSMenuItem(title: "在 OneZip 设置中添加常用目录", action: nil, keyEquivalent: "")
                empty.isEnabled = false
                submenu.addItem(empty)
            }
            item.submenu = submenu
            menu.addItem(item)
        case "copy-path":
            menu.addItem(menuItem(title: node.title, action: #selector(copyPathWithOneZip(_:)), urls: urls))
        case "share":
            menu.addItem(menuItem(title: node.title, action: #selector(shareWithOneZip(_:)), urls: urls))
        default:
            break
        }
    }

    private func commonDirectories() -> [String] {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OneZip", isDirectory: true)
        let url = support.appendingPathComponent("common-extraction-dirs.json")
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return list
    }

    @objc private func browseWithOneZip(_ sender: NSMenuItem) {
        openURLScheme("browse", urls: urls(from: sender))
    }

    @objc private func quickExtractWithOneZip(_ sender: NSMenuItem) {
        let list = urls(from: sender).filter(isArchiveURL)
        openURLScheme("quick-extract", urls: list)
    }

    @objc private func quickExtractToWithOneZip(_ sender: NSMenuItem) {
        let list = urls(from: sender).filter(isArchiveURL)
        guard !list.isEmpty else { return }
        openURLScheme("quick-extract-to", urls: list)
    }

    @objc private func verifyWithOneZip(_ sender: NSMenuItem) {
        let list = urls(from: sender).filter(isArchiveURL)
        guard !list.isEmpty else { return }
        openURLScheme("verify", urls: list)
    }

    @objc private func compressWithOneZip(_ sender: NSMenuItem) {
        openURLScheme("compress", urls: urls(from: sender))
    }

    @objc private func compressDefaultWithOneZip(_ sender: NSMenuItem) {
        openURLScheme("compress-default", urls: urls(from: sender))
    }

    @objc private func compressPinnedWithOneZip(_ sender: NSMenuItem) {
        openURLScheme("compress-pinned", urls: urls(from: sender))
    }

    @objc private func compressPresetWithOneZip(_ sender: NSMenuItem) {
        openURLScheme("compress-preset", urls: urls(from: sender))
    }

    @objc private func compressEachWithOneZip(_ sender: NSMenuItem) {
        openURLScheme("compress-each", urls: urls(from: sender))
    }

    @objc private func extractToCommonWithOneZip(_ sender: NSMenuItem) {
        let payload = sender.representedObject as? MenuPayload
        let list = (payload?.urls ?? selectedURLs()).filter(isArchiveURL)
        guard !list.isEmpty else { return }
        openURLScheme(
            "extract-common",
            urls: list,
            extra: payload?.extra
        )
    }

    @objc private func copyPathWithOneZip(_ sender: NSMenuItem) {
        let paths = urls(from: sender).map(\.path).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths, forType: .string)
    }

    @objc private func shareWithOneZip(_ sender: NSMenuItem) {
        let items = urls(from: sender)
        guard !items.isEmpty else { return }
        NSSharingService(named: .sendViaAirDrop)?.perform(withItems: items)
    }

    private final class MenuPayload {
        let urls: [URL]
        let extra: String?
        init(urls: [URL], extra: String? = nil) {
            self.urls = urls
            self.extra = extra
        }
    }

    private func urls(from sender: NSMenuItem) -> [URL] {
        (sender.representedObject as? MenuPayload)?.urls ?? selectedURLs()
    }

    private func menuItem(title: String, action: Selector, urls: [URL], extra: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = MenuPayload(urls: urls, extra: extra)
        return item
    }

    private func openURLScheme(_ action: String, urls: [URL], extra: String? = nil) {
        guard !urls.isEmpty else { return }
        var components = URLComponents()
        components.scheme = "onezip"
        components.host = action
        var items = urls.map {
            URLQueryItem(name: "path", value: $0.path)
        }
        if let extra {
            items.append(URLQueryItem(name: "index", value: extra))
        }
        components.queryItems = items
        if let url = components.url {
            NSWorkspace.shared.open(url)
        }
    }

    private func selectedURLs() -> [URL] {
        FIFinderSyncController.default().selectedItemURLs() ?? []
    }
}
