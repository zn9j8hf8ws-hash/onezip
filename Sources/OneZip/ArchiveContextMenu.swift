import AppKit
import OneZipCore
import QuartzCore

struct ArchiveContextMenuItem {
    let title: String
    let symbolName: String
    let isEnabled: Bool
    let isDestructive: Bool
    let group: Int
    let action: () -> Void
}

@MainActor
final class ArchiveContextMenuController: NSObject {
    private weak var model: AppModel?

    init(model: AppModel) {
        self.model = model
    }

    func present(
        for entry: ArchiveEntry?,
        columnPath: String? = nil,
        at event: NSEvent,
        in view: NSView
    ) {
        guard let model else { return }
        let items = makeItems(for: entry, columnPath: columnPath, model: model)
        guard !items.isEmpty else { return }
        let point = view.window?.convertToScreen(
            NSRect(origin: event.locationInWindow, size: .zero)
        ).origin ?? NSEvent.mouseLocation
        ArchiveContextMenuPresenter.shared.show(items: items, at: point)
    }

    private func makeItems(
        for entry: ArchiveEntry?,
        columnPath: String?,
        model: AppModel
    ) -> [ArchiveContextMenuItem] {
        var items: [ArchiveContextMenuItem] = []

        func add(
            _ title: String,
            symbol: String,
            enabled: Bool = true,
            destructive: Bool = false,
            group: Int,
            action: @escaping () -> Void
        ) {
            items.append(
                ArchiveContextMenuItem(
                    title: title,
                    symbolName: symbol,
                    isEnabled: enabled,
                    isDestructive: destructive,
                    group: group,
                    action: action
                )
            )
        }

        if let entry {
            if model.searchActive {
                add("前往所在文件夹", symbol: "folder", group: 0, action: {
                    model.revealSelectedEntryInFolder()
                })
            }
            if entry.isDirectory {
                add("打开文件夹", symbol: "folder", group: 0, action: {
                    model.enter(entry)
                })
            } else {
                if model.canEditCurrentArchive {
                    add(
                        "编辑",
                        symbol: "square.and.pencil",
                        enabled: !model.isBusy,
                        group: 0,
                        action: { model.editEntryWithExternalApp(entry) }
                    )
                }
                if entry.isNestedArchive {
                    add("进入压缩包内容", symbol: "archivebox", group: 0, action: {
                        model.openNestedArchive(entry)
                    })
                }
                if entry.fileExtension == "app" || entry.fileExtension == "pkg" {
                    add(
                        entry.fileExtension == "app" ? "快速安装到应用程序…" : "安装软件包…",
                        symbol: "shippingbox",
                        group: 0,
                        action: { model.installArchiveApplication(entry: entry) }
                    )
                }
            }
            add("解压所选项目到…", symbol: "arrow.down.circle", group: 0, action: {
                model.extractToChosenDirectory(selectionOnly: true)
            })

            let selectionCount = model.selection.count
            if selectionCount >= 2 {
                add(
                    "用所选项目新建文件夹…",
                    symbol: "folder.badge.plus",
                    enabled: model.canEditCurrentArchive && !model.isBusy,
                    group: 1,
                    action: { model.createFolderFromSelection() }
                )
                add(
                    "分别压缩为单独压缩包…",
                    symbol: "archivebox",
                    enabled: !model.isBusy,
                    group: 1,
                    action: { model.beginPerItemPackagingForSelectedEntries() }
                )
            }
            add(
                "剪切",
                symbol: "scissors",
                enabled: model.canEditCurrentArchive && !model.isBusy,
                group: 1,
                action: { model.cutSelectedEntries() }
            )
            add(
                "复制",
                symbol: "doc.on.doc",
                enabled: model.canEditCurrentArchive && !model.isBusy,
                group: 1,
                action: { model.copySelectedEntries() }
            )
            add(
                "粘贴",
                symbol: "doc.on.clipboard",
                enabled: model.canPasteIntoArchive,
                group: 1,
                action: { model.pasteIntoArchive() }
            )
            add(
                "重命名…",
                symbol: "pencil",
                enabled: model.canRenameSelectedEntry,
                group: 1,
                action: { model.renameSelectedEntry() }
            )
            if selectionCount >= 2 {
                add(
                    "批量重命名…",
                    symbol: "pencil",
                    enabled: model.canRenameArchiveEntries
                        && !model.selection.isEmpty
                        && !model.isBusy,
                    group: 1,
                    action: { model.beginBatchRename() }
                )
            }
            add(
                "删除",
                symbol: "trash",
                enabled: model.canEditCurrentArchive
                    && !model.selection.isEmpty
                    && !model.isBusy,
                destructive: true,
                group: 1,
                action: { model.deleteSelectedEntries() }
            )

            add("拷贝压缩包内路径", symbol: "link", group: 2, action: {
                model.copyPath(entry)
            })
            add("拷贝解压后路径", symbol: "folder", group: 2, action: {
                model.copyResolvedPath(for: entry)
            })
            if entry.parentPath != model.currentPath {
                add("在压缩包内定位", symbol: "location", group: 2, action: {
                    model.locateEntryInFolder(entry)
                })
            }
            return items
        }

        add(
            "新建文件夹…",
            symbol: "folder.badge.plus",
            enabled: model.canEditCurrentArchive && !model.isBusy,
            group: 0,
            action: { model.createFolder(in: columnPath) }
        )
        add(
            "添加文件…",
            symbol: "plus.circle",
            enabled: model.canEditCurrentArchive && !model.isBusy,
            group: 0,
            action: { model.addFilesToCurrentArchive(to: columnPath) }
        )
        add(
            "粘贴",
            symbol: "doc.on.clipboard",
            enabled: model.canPasteIntoArchive,
            group: 0,
            action: { model.pasteIntoArchive(to: columnPath) }
        )
        add(
            "全选",
            symbol: "checkmark.circle",
            enabled: !model.visibleEntries.isEmpty,
            group: 0,
            action: { model.selectAllVisible() }
        )
        add("全部解压到…", symbol: "arrow.down.circle", group: 1, action: {
            model.extractToChosenDirectory(selectionOnly: false)
        })
        add(
            "检查压缩包…",
            symbol: "checkmark.shield",
            enabled: !model.isBusy,
            group: 1,
            action: { model.checkCurrentArchive() }
        )
        add("重新读取", symbol: "arrow.clockwise", group: 1, action: {
            if let archive = model.archive {
                Task { await model.openArchive(archive.url) }
            }
        })
        add("在访达中显示源文件", symbol: "folder", group: 2, action: {
            model.revealSourceArchive()
        })
        add("拷贝源文件路径", symbol: "link", group: 2, action: {
            guard let archive = model.archive else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(archive.url.path, forType: .string)
        })
        if model.archive?.isEncrypted == true {
            add("移除压缩包密码…", symbol: "lock.open", group: 2, action: {
                model.removeArchivePassword()
            })
        }
        return items
    }
}

@MainActor
final class ArchiveContextMenuPresenter: NSObject {
    static let shared = ArchiveContextMenuPresenter()

    private var panel: ArchiveMenuPanel?
    private var localMonitor: Any?
    private var keyMonitor: Any?
    private var globalMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var pendingItems: [ArchiveContextMenuItem] = []

    func show(items: [ArchiveContextMenuItem], at screenPoint: NSPoint) {
        close(animated: false)
        pendingItems = items
        let content = ArchiveMenuContentView(items: items)
        content.onActivate = { [weak self] index in
            guard let self, self.pendingItems.indices.contains(index) else { return }
            let action = self.pendingItems[index].action
            self.close(animated: false)
            action()
        }
        let size = content.preferredSize
        let panel = ArchiveMenuPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.transient, .ignoresCycle]
        panel.contentView = content
        panel.setFrameOrigin(origin(for: size, near: screenPoint))
        content.layoutRows()

        self.panel = panel
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            if let self, let panel = self.panel, event.window !== panel {
                self.close(animated: false)
            }
            return event
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel else { return event }
            if event.keyCode == 53 {
                self.close(animated: false)
                return nil
            }
            if let content = panel.contentView as? ArchiveMenuContentView,
               content.handleKey(event) {
                return nil
            }
            self.close(animated: false)
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in
                self?.close(animated: false)
            }
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.close(animated: false)
            }
        }
    }

    func close(animated: Bool = false) {
        guard let panel else { return }
        self.panel = nil
        pendingItems = []
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
        panel.orderOut(nil)
    }

    private func origin(for size: NSSize, near point: NSPoint) -> NSPoint {
        let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main
        let visible = screen?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var origin = NSPoint(x: point.x + 2, y: point.y - size.height - 2)
        if origin.x + size.width > visible.maxX {
            origin.x = point.x - size.width - 2
        }
        if origin.x < visible.minX {
            origin.x = visible.minX + 4
        }
        if origin.y < visible.minY {
            origin.y = point.y + 2
        }
        if origin.y + size.height > visible.maxY {
            origin.y = visible.maxY - size.height - 4
        }
        return origin
    }
}

final class ArchiveMenuPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class ArchiveMenuContentView: NSView {
    let items: [ArchiveContextMenuItem]
    let preferredSize: NSSize
    var onActivate: ((Int) -> Void)?
    private var rows: [ArchiveMenuRowView] = []
    private var rowFrames: [NSRect] = []
    private var highlightedRow: Int?
    private let paddingX: CGFloat = 8
    private let paddingY: CGFloat = 7
    private let rowHeight: CGFloat = 32
    private let groupGap: CGFloat = 6

    init(items: [ArchiveContextMenuItem]) {
        self.items = items
        let font = NSFont.systemFont(ofSize: 13.5)
        let maxTextWidth = items.map { item -> CGFloat in
            let attributes: [NSAttributedString.Key: Any] = [.font: font]
            return (item.title as NSString).size(withAttributes: attributes).width
        }.max() ?? 160
        let width = min(320, max(228, ceil(maxTextWidth) + 16 + 10 + 12 + 12 + 4))
        var y = paddingY
        var previousGroup: Int?
        var frames: [NSRect] = []
        for item in items {
            if let previousGroup, previousGroup != item.group {
                y += groupGap
            }
            frames.append(
                NSRect(
                    x: paddingX,
                    y: y,
                    width: width - paddingX * 2,
                    height: rowHeight
                )
            )
            y += rowHeight
            previousGroup = item.group
        }
        let height = y + paddingY
        self.preferredSize = NSSize(width: width, height: height)
        self.rowFrames = frames
        super.init(frame: NSRect(origin: .zero, size: preferredSize))
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.masksToBounds = true
        setAccessibilityRole(.menu)
        setAccessibilityLabel("OneZip 菜单")

        for (index, item) in items.enumerated() {
            let row = ArchiveMenuRowView(item: item)
            row.onHover = { [weak self] in
                self?.setHighlighted(index)
            }
            row.onExit = { [weak self] in
                guard let self, self.highlightedRow == index else { return }
                self.setHighlighted(nil)
            }
            row.onActivate = { [weak self] in
                self?.activate(index)
            }
            rows.append(row)
            addSubview(row)
        }
        updateLayerColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        layoutRows()
    }

    func layoutRows() {
        for (index, row) in rows.enumerated() where rowFrames.indices.contains(index) {
            row.frame = rowFrames[index]
        }
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        updateLayerColors()
    }

    private func updateLayerColors() {
        let appearance = effectiveAppearance
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let card = isDark
            ? NSColor(srgbRed: 0.16, green: 0.16, blue: 0.18, alpha: 0.985)
            : NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.985)
        let border = isDark
            ? NSColor(white: 1.0, alpha: 0.13)
            : NSColor(white: 0.0, alpha: 0.09)
        layer?.backgroundColor = card.cgColor
        layer?.borderColor = border.cgColor
    }

    private func setHighlighted(_ index: Int?) {
        highlightedRow = index
        for (rowIndex, row) in rows.enumerated() {
            row.isHighlighted = rowIndex == index
        }
    }

    private func activate(_ index: Int) {
        guard items.indices.contains(index), items[index].isEnabled else { return }
        onActivate?(index)
    }

    func handleKey(_ event: NSEvent) -> Bool {
        let enabledIndices = items.indices.filter { items[$0].isEnabled }
        guard !enabledIndices.isEmpty else { return false }
        switch event.keyCode {
        case 125:
            let next = enabledIndices.first(where: { ($0) > (highlightedRow ?? -1) })
                ?? enabledIndices.first
            setHighlighted(next)
            return true
        case 126:
            let previous = enabledIndices.last(where: { $0 < (highlightedRow ?? Int.max) })
                ?? enabledIndices.last
            setHighlighted(previous)
            return true
        case 36, 76:
            if let highlightedRow {
                activate(highlightedRow)
            }
            return true
        default:
            return false
        }
    }
}

final class ArchiveMenuRowView: NSView {
    let item: ArchiveContextMenuItem
    var onHover: (() -> Void)?
    var onExit: (() -> Void)?
    var onActivate: (() -> Void)?
    var isHighlighted = false {
        didSet {
            guard oldValue != isHighlighted else { return }
            updateColors()
        }
    }
    private var isPressed = false
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var trackingArea: NSTrackingArea?

    init(item: ArchiveContextMenuItem) {
        self.item = item
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.imageAlignment = .alignCenter
        iconView.symbolConfiguration = NSImage.SymbolConfiguration(
            pointSize: 13.5,
            weight: .regular
        )
        if let image = NSImage(
            systemSymbolName: item.symbolName,
            accessibilityDescription: nil
        ) {
            iconView.image = image
        }
        addSubview(iconView)

        label.stringValue = item.title
        label.font = .systemFont(ofSize: 13.5)
        label.lineBreakMode = .byTruncatingTail
        label.isSelectable = false
        label.isEditable = false
        label.isBezeled = false
        label.drawsBackground = false
        addSubview(label)

        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(item.title)
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        let iconSize: CGFloat = 16
        iconView.frame = NSRect(
            x: 12,
            y: floor((bounds.height - iconSize) / 2),
            width: iconSize,
            height: iconSize
        )
        let labelX = iconView.frame.maxX + 9
        let labelHeight = ceil(label.intrinsicContentSize.height)
        label.frame = NSRect(
            x: labelX,
            y: floor((bounds.height - labelHeight) / 2),
            width: max(0, bounds.width - labelX - 12),
            height: labelHeight
        )
    }

    private func updateColors() {
        let appearance = effectiveAppearance
        let accent = Self.resolve(OneZipTheme.nsAccent, appearance: appearance)
        if isHighlighted && item.isEnabled {
            let alpha: CGFloat = isPressed ? 0.22 : 0.14
            layer?.backgroundColor = accent.withAlphaComponent(alpha).cgColor
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
        }
        let baseColor: NSColor
        if item.isDestructive {
            baseColor = item.isEnabled
                ? NSColor.systemRed
                : NSColor.systemRed.withAlphaComponent(0.35)
        } else if item.isEnabled {
            baseColor = NSColor.labelColor
        } else {
            baseColor = NSColor.tertiaryLabelColor
        }
        let resolved = Self.resolve(baseColor, appearance: appearance)
        iconView.contentTintColor = item.isDestructive
            ? resolved
            : (item.isEnabled ? accent : resolved)
        label.textColor = resolved
        alphaValue = isHighlighted && item.isEnabled ? 1.0 : (item.isEnabled ? 1.0 : 0.62)
    }

    private static func resolve(_ color: NSColor, appearance: NSAppearance) -> NSColor {
        var resolved = color
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB) ?? color
        }
        return resolved
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard item.isEnabled else { return }
        onHover?()
    }

    override func mouseExited(with event: NSEvent) {
        if isHighlighted {
            onExit?()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard item.isEnabled else { return }
        isPressed = true
        updateColors()
        onHover?()
    }

    override func mouseUp(with event: NSEvent) {
        guard item.isEnabled, isPressed else { return }
        isPressed = false
        updateColors()
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) {
            onActivate?()
        }
    }
}
