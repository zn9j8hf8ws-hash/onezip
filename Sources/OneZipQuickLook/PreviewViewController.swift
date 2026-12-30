import AppKit
import QuickLookUI
import UniformTypeIdentifiers

private final class QLNode: NSObject {
    let name: String
    let path: String
    let isDirectory: Bool
    let size: Int64
    let hasSize: Bool
    var children: [QLNode] = []
    init(name: String, path: String, isDirectory: Bool, size: Int64, hasSize: Bool) {
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.size = size
        self.hasSize = hasSize
    }
}

private final class QLRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let rect = bounds.insetBy(dx: 4, dy: 2)
        NSColor.systemPurple.withAlphaComponent(0.16).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

final class PreviewViewController: NSViewController, QLPreviewingController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate {
    private let outlineView = NSOutlineView()
    private let scrollView = NSScrollView()
    private let headerLabel = NSTextField(labelWithString: L("正在读取压缩包…"))
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let footerLabel = NSTextField(labelWithString: "")
    private let brandFooterLabel = NSTextField(labelWithString: L("由 OneZip 提供预览"))
    private let searchField = NSSearchField()
    private var iconCache: [String: NSImage] = [:]
    private var rootNodes: [QLNode] = []
    private var allNodes: [QLNode] = []
    private var requestGeneration = 0
    private var visibleLimit = 0

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 760, height: 540))

        let brandIcon = NSImageView()
        brandIcon.translatesAutoresizingMaskIntoConstraints = false
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
        brandIcon.image = NSImage(systemSymbolName: "archivebox.fill", accessibilityDescription: "OneZip")?.withSymbolConfiguration(symbolConfig)
        brandIcon.contentTintColor = .systemPurple
        brandIcon.imageScaling = .scaleProportionallyUpOrDown
        view.addSubview(brandIcon)

        headerLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        headerLabel.lineBreakMode = .byTruncatingMiddle
        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerLabel)

        subtitleLabel.font = .systemFont(ofSize: 11)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingMiddle
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(subtitleLabel)

        searchField.placeholderString = L("筛选名称或路径")
        searchField.delegate = self
        searchField.controlSize = .small
        searchField.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(searchField)

        let expandButton = NSButton(title: L("全部展开"), target: self, action: #selector(expandAll))
        let collapseButton = NSButton(title: L("全部折叠"), target: self, action: #selector(collapseAll))
        for button in [expandButton, collapseButton] {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.font = .systemFont(ofSize: 11)
            button.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(button)
        }
        expandButton.identifier = NSUserInterfaceItemIdentifier("ql.expand")
        collapseButton.identifier = NSUserInterfaceItemIdentifier("ql.collapse")

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(separator)

        let nameColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        nameColumn.title = L("名称")
        nameColumn.width = 420
        nameColumn.minWidth = 180
        let sizeColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("size"))
        sizeColumn.title = L("大小")
        sizeColumn.width = 110
        let typeColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("type"))
        typeColumn.title = L("类型")
        typeColumn.width = 90
        for column in [nameColumn, sizeColumn, typeColumn] {
            outlineView.addTableColumn(column)
        }
        outlineView.outlineTableColumn = nameColumn
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.rowHeight = 30
        outlineView.usesAlternatingRowBackgroundColors = false
        outlineView.backgroundColor = .clear
        outlineView.selectionHighlightStyle = .regular
        outlineView.intercellSpacing = NSSize(width: 0, height: 2)
        outlineView.indentationPerLevel = 14
        outlineView.style = .plain
        outlineView.allowsMultipleSelection = true
        outlineView.allowsEmptySelection = true
        outlineView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle

        scrollView.documentView = outlineView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        footerLabel.font = .systemFont(ofSize: 11)
        footerLabel.textColor = .secondaryLabelColor
        footerLabel.translatesAutoresizingMaskIntoConstraints = false
        footerLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.addSubview(footerLabel)

        brandFooterLabel.font = .systemFont(ofSize: 11, weight: .medium)
        brandFooterLabel.textColor = .systemPurple
        brandFooterLabel.translatesAutoresizingMaskIntoConstraints = false
        brandFooterLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        brandFooterLabel.setContentHuggingPriority(.required, for: .horizontal)
        view.addSubview(brandFooterLabel)

        NSLayoutConstraint.activate([
            brandIcon.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            brandIcon.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            brandIcon.widthAnchor.constraint(equalToConstant: 26),
            brandIcon.heightAnchor.constraint(equalToConstant: 26),

            headerLabel.leadingAnchor.constraint(equalTo: brandIcon.trailingAnchor, constant: 9),
            headerLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: 7),
            headerLabel.trailingAnchor.constraint(lessThanOrEqualTo: expandButton.leadingAnchor, constant: -12),

            subtitleLabel.leadingAnchor.constraint(equalTo: headerLabel.leadingAnchor),
            subtitleLabel.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 1),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: expandButton.leadingAnchor, constant: -12),

            searchField.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            searchField.centerYAnchor.constraint(equalTo: brandIcon.centerYAnchor),
            searchField.widthAnchor.constraint(equalToConstant: 200),

            collapseButton.trailingAnchor.constraint(equalTo: searchField.leadingAnchor, constant: -8),
            collapseButton.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),
            expandButton.trailingAnchor.constraint(equalTo: collapseButton.leadingAnchor, constant: -4),
            expandButton.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),

            separator.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            separator.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            separator.topAnchor.constraint(equalTo: brandIcon.bottomAnchor, constant: 10),

            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            scrollView.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 4),
            scrollView.bottomAnchor.constraint(equalTo: footerLabel.topAnchor, constant: -6),

            footerLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            footerLabel.trailingAnchor.constraint(lessThanOrEqualTo: brandFooterLabel.leadingAnchor, constant: -10),
            footerLabel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10),

            brandFooterLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            brandFooterLabel.centerYAnchor.constraint(equalTo: footerLabel.centerYAnchor)
        ])
    }

    func preparePreviewOfFile(
        at url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        requestGeneration += 1
        let generation = requestGeneration
        headerLabel.stringValue = url.lastPathComponent
        subtitleLabel.stringValue = L("正在读取压缩包…")
        footerLabel.stringValue = ""
        brandFooterLabel.stringValue = L("由 OneZip 提供预览")

        Task { @MainActor [weak self] in
            do {
                let loaded = try await Self.loadNodes(url)
                guard let self, requestGeneration == generation else { return }
                requestGeneration += 1
                self.rootNodes = loaded.nodes
                self.allNodes = loaded.all
                self.visibleLimit = loaded.limit
                self.headerLabel.stringValue = url.lastPathComponent
                self.subtitleLabel.stringValue = LF("%@ · %lld 个项目", loaded.formatName, loaded.totalCount)
                if loaded.nodes.isEmpty {
                    self.footerLabel.stringValue = L("压缩包为空。")
                } else if let notice = loaded.notice {
                    self.footerLabel.stringValue = notice
                } else if loaded.totalCount > loaded.limit {
                    self.footerLabel.stringValue = LF("目录较大：仅展示前 %lld 个项目（共 %lld 个），可右键选择“用 OneZip 浏览”查看全部。", loaded.limit, loaded.totalCount)
                } else {
                    self.footerLabel.stringValue = L("只读预览：点击文件夹前的三角可原地展开；可按名称筛选。")
                }
                self.outlineView.reloadData()
                for node in self.rootNodes where node.isDirectory {
                    self.outlineView.expandItem(node)
                }
                completionHandler(nil)
            } catch {
                guard let self, requestGeneration == generation else { return }
                requestGeneration += 1
                self.rootNodes = []
                self.allNodes = []
                self.headerLabel.stringValue = url.lastPathComponent
                self.subtitleLabel.stringValue = url.pathExtension.isEmpty ? "" : url.pathExtension.uppercased()
                self.footerLabel.stringValue = LF("无法生成预览：%@（可右键选择“用 OneZip 浏览”）", error.localizedDescription)
                self.outlineView.reloadData()
                completionHandler(nil)
            }
        }
    }

    private static let limit = 5_000
    private static var directoryCache: [String: [ZIPDirectoryEntry]] = [:]
    private static let cacheLock = NSLock()

    private static var diskCacheDirectory: URL? {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("local.liu.onezip.quicklook", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func diskCacheURL(_ key: String) -> URL? {
        guard let dir = diskCacheDirectory else { return nil }
        let hash = key.utf8.reduce(UInt64(1469598103934665603)) { ($0 ^ UInt64($1)) &* 1099511628211 }
        return dir.appendingPathComponent(String(hash, radix: 16) + ".json")
    }

    private static func cacheKey(for url: URL) -> String {
        let key = url.standardizedFileURL.path
        let attrs = try? FileManager.default.attributesOfItem(atPath: key)
        let mod = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return "\(key)|\(mod)|\(size)"
    }

    private static func cachedZIPEntries(_ url: URL) -> [ZIPDirectoryEntry]? {
        let cacheKey = cacheKey(for: url)
        cacheLock.lock()
        if let hit = directoryCache[cacheKey] {
            cacheLock.unlock()
            return hit
        }
        cacheLock.unlock()
        guard let diskURL = diskCacheURL(cacheKey),
              let data = try? Data(contentsOf: diskURL),
              let decoded = try? JSONDecoder().decode([ZIPDirectoryEntry].self, from: data) else {
            return nil
        }
        cacheLock.lock()
        directoryCache[cacheKey] = decoded
        cacheLock.unlock()
        return decoded
    }

    private static func storeZIPEntries(_ url: URL, entries: [ZIPDirectoryEntry]) {
        let cacheKey = cacheKey(for: url)
        if let diskURL = diskCacheURL(cacheKey), let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: diskURL, options: .atomic)
            if let files = try? FileManager.default.contentsOfDirectory(at: diskURL.deletingLastPathComponent(), includingPropertiesForKeys: [.contentModificationDateKey], options: []) {
                if files.count > 40 {
                    let sorted = files.sorted { a, b in
                        let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                        let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                        return da < db
                    }
                    for old in sorted.prefix(files.count - 40) { try? FileManager.default.removeItem(at: old) }
                }
            }
        }
        cacheLock.lock()
        if directoryCache.count > 24 { directoryCache.removeAll(keepingCapacity: true) }
        directoryCache[cacheKey] = entries
        cacheLock.unlock()
    }

    private struct Loaded {
        let nodes: [QLNode]
        let all: [QLNode]
        let totalCount: Int
        let limit: Int
        let formatName: String
        let notice: String?
    }

    private static func isZIPBased(_ url: URL) -> Bool {
        ["zip", "zipx", "jar", "war", "apk", "itz"].contains(url.pathExtension.lowercased())
    }

    private static func loadNodes(_ url: URL) async throws -> Loaded {
        var raw: [(path: String, isDirectory: Bool, size: Int64, hasSize: Bool)] = []
        var formatName = L("压缩包")
        var notice: String?
        if isZIPBased(url) {
            let entries: [ZIPDirectoryEntry]
            if let cached = cachedZIPEntries(url) {
                entries = cached
            } else {
                do {
                    entries = try ZIPDirectoryReader.read(url: url)
                    storeZIPEntries(url, entries: entries)
                } catch {
                    // G9：ZIP 目录受损时回退到 OneZip 的只读恢复列表，并明确提示只读恢复视图。
                    let contents = try await ArchiveEngine.shared.list(archiveURL: url)
                    entries = contents.entries.map {
                        ZIPDirectoryEntry(
                            name: $0.path,
                            isDirectory: $0.isDirectory,
                            compressedSize: $0.size,
                            uncompressedSize: $0.size,
                            isEncrypted: $0.isEncrypted
                        )
                    }
                    notice = contents.isRecovered
                        ? L("只读恢复视图：压缩包目录受损，以下条目由本地文件头恢复；内容可能不完整，修改请在 OneZip 中打开。")
                        : nil
                }
            }
            formatName = "ZIP"
            for e in entries {
                raw.append((e.name, e.isDirectory, e.uncompressedSize, true))
            }
            if notice == nil, entries.contains(where: { $0.isEncrypted == true }) {
                notice = L("压缩包已加密：Quick Look 仅能列出文件名，解锁并预览内容请在 OneZip 中输入密码。")
            }
        } else {
            let contents = try await ArchiveEngine.shared.list(archiveURL: url)
            formatName = contents.formatName
            if contents.isRecovered {
                notice = L("只读恢复视图：压缩包目录受损，以下条目由恢复结果列出；内容可能不完整，修改请在 OneZip 中打开。")
            } else if contents.isEncrypted {
                notice = L("压缩包已加密：Quick Look 仅能列出文件名，解锁并预览内容请在 OneZip 中输入密码。")
            }
            for e in contents.entries {
                raw.append((e.path, e.isDirectory, e.size, e.hasKnownSize))
            }
        }
        let total = raw.count
        let capped = Array(raw.prefix(limit))
        let root = QLNode(name: "", path: "", isDirectory: true, size: 0, hasSize: false)
        var nodesByPath: [String: QLNode] = ["": root]
        var all: [QLNode] = []

        func ensureDirectory(_ path: String) -> QLNode {
            let clean = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if let existing = nodesByPath[clean] { return existing }
            let name = (clean as NSString).lastPathComponent
            let node = QLNode(name: name, path: clean, isDirectory: true, size: 0, hasSize: false)
            nodesByPath[clean] = node
            all.append(node)
            let parent = ensureDirectory((clean as NSString).deletingLastPathComponent)
            parent.children.append(node)
            return node
        }

        for item in capped {
            let clean = item.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !clean.isEmpty else { continue }
            if item.isDirectory {
                let node = nodesByPath[clean] ?? QLNode(name: (clean as NSString).lastPathComponent, path: clean, isDirectory: true, size: item.size, hasSize: item.hasSize)
                nodesByPath[clean] = node
                if node.children.isEmpty, !all.contains(where: { $0 === node }) { all.append(node) }
                let parent = ensureDirectory((clean as NSString).deletingLastPathComponent)
                if !parent.children.contains(where: { $0 === node }) { parent.children.append(node) }
            } else {
                let node = QLNode(
                    name: (clean as NSString).lastPathComponent,
                    path: clean,
                    isDirectory: false,
                    size: item.size,
                    hasSize: item.hasSize
                )
                all.append(node)
                let parent = ensureDirectory((clean as NSString).deletingLastPathComponent)
                parent.children.append(node)
            }
        }

        func sortRecursive(_ node: QLNode) {
            node.children.sort {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory && !$1.isDirectory }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            for child in node.children { sortRecursive(child) }
        }
        sortRecursive(root)
        return Loaded(nodes: root.children, all: all, totalCount: total, limit: limit, formatName: formatName, notice: notice)
    }

    // MARK: 筛选

    func controlTextDidChange(_ obj: Notification) {
        reloadFiltered()
    }

    private func reloadFiltered() {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else {
            outlineView.reloadData()
            for node in rootNodes where node.isDirectory { outlineView.expandItem(node) }
            return
        }
        func matches(_ node: QLNode) -> Bool {
            node.name.lowercased().contains(query) || node.path.lowercased().contains(query)
        }
        func filter(_ nodes: [QLNode]) -> [QLNode] {
            var result: [QLNode] = []
            for node in nodes {
                let childFiltered = filter(node.children)
                if matches(node) || !childFiltered.isEmpty {
                    result.append(node)
                }
            }
            return result
        }
        let filtered = filter(rootNodes)
        displayedChildren = { node in
            guard let node else { return filtered }
            return filter(node.children)
        }
        searchActive = true
        outlineView.reloadData()
        outlineView.expandItem(nil, expandChildren: true)
    }

    private var displayedChildren: ((QLNode?) -> [QLNode])?
    private var searchActive = false

    // MARK: NSOutlineViewDataSource

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if searchActive, let displayedChildren {
            return displayedChildren(item as? QLNode).count
        }
        let node = item as? QLNode
        return node?.children.count ?? rootNodes.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if searchActive, let displayedChildren {
            return displayedChildren(item as? QLNode)[index]
        }
        let node = item as? QLNode
        return node?.children[index] ?? rootNodes[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? QLNode else { return false }
        let children = searchActive ? (displayedChildren?(node) ?? node.children) : node.children
        return node.isDirectory && !children.isEmpty
    }

    // MARK: NSOutlineViewDelegate

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        QLRowView()
    }

    private func icon(for node: QLNode) -> NSImage {
        let ext = node.isDirectory ? "" : (node.name as NSString).pathExtension.lowercased()
        let key = node.isDirectory ? "__folder" : (ext.isEmpty ? "__file" : ext)
        if let cached = iconCache[key] { return cached }
        let image: NSImage
        if node.isDirectory {
            image = NSWorkspace.shared.icon(forFileType: "public.folder")
        } else if !ext.isEmpty, let type = UTType(filenameExtension: ext) {
            image = NSWorkspace.shared.icon(for: type)
        } else {
            image = NSWorkspace.shared.icon(forFileType: "public.data")
        }
        image.size = NSSize(width: 18, height: 18)
        iconCache[key] = image
        return image
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? QLNode, let column = tableColumn else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("cell." + column.identifier.rawValue)
        if column.identifier.rawValue == "name" {
            let cell: NSTableCellView
            if let reused = outlineView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
                cell = reused
            } else {
                cell = NSTableCellView()
                cell.identifier = identifier
                let iconView = NSImageView()
                iconView.imageScaling = .scaleProportionallyUpOrDown
                iconView.translatesAutoresizingMaskIntoConstraints = false
                let text = NSTextField(labelWithString: "")
                text.lineBreakMode = .byTruncatingMiddle
                text.translatesAutoresizingMaskIntoConstraints = false
                cell.textField = text
                cell.imageView = iconView
                cell.addSubview(iconView)
                cell.addSubview(text)
                NSLayoutConstraint.activate([
                    iconView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                    iconView.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    iconView.widthAnchor.constraint(equalToConstant: 17),
                    iconView.heightAnchor.constraint(equalToConstant: 17),
                    text.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 7),
                    text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                    text.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
                ])
            }
            cell.textField?.stringValue = node.name
            cell.textField?.font = .systemFont(ofSize: 12.5)
            cell.textField?.textColor = .labelColor
            cell.textField?.alignment = .left
            cell.imageView?.image = icon(for: node)
            return cell
        }
        let cell: NSTableCellView
        if let reused = outlineView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = identifier
            let text = NSTextField(labelWithString: "")
            text.lineBreakMode = .byTruncatingMiddle
            text.translatesAutoresizingMaskIntoConstraints = false
            cell.textField = text
            cell.addSubview(text)
            NSLayoutConstraint.activate([
                text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }
        switch column.identifier.rawValue {
        case "size":
            if node.isDirectory {
                cell.textField?.stringValue = "—"
            } else if node.hasSize {
                cell.textField?.stringValue = ByteCountFormatter.string(fromByteCount: node.size, countStyle: .file)
            } else {
                cell.textField?.stringValue = "—"
            }
            cell.textField?.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            cell.textField?.textColor = .secondaryLabelColor
            cell.textField?.alignment = .right
        default:
            cell.textField?.stringValue = node.isDirectory
                ? L(node.children.isEmpty ? "文件夹（空）" : "文件夹")
                : ((node.name as NSString).pathExtension.uppercased().isEmpty ? L("文件") : (node.name as NSString).pathExtension.uppercased())
            cell.textField?.font = .systemFont(ofSize: 11)
            cell.textField?.textColor = .secondaryLabelColor
            cell.textField?.alignment = .left
        }
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        true
    }

    @objc private func expandAll() {
        searchActive = false
        displayedChildren = nil
        outlineView.reloadData()
        outlineView.expandItem(nil, expandChildren: true)
        if !searchField.stringValue.isEmpty { reloadFiltered() }
    }

    @objc private func collapseAll() {
        if searchActive { reloadFiltered(); return }
        outlineView.collapseItem(nil, collapseChildren: true)
    }
}
