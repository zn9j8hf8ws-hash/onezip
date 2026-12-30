import AppKit
import OneZipCore
import SwiftUI

struct ArchiveBrowserView: NSViewRepresentable {
    @ObservedObject var model: AppModel

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeNSView(context: Context) -> NSView {
        let browser = ArchiveNativeBrowser()
        browser.translatesAutoresizingMaskIntoConstraints = false
        browser.delegate = context.coordinator
        browser.allowsMultipleSelection = true
        browser.allowsTypeSelect = true
        browser.isTitled = false
        browser.maxVisibleColumns = 1
        browser.backgroundColor = .clear
        browser.rowHeight = 32
        browser.setDefaultColumnWidth(180)
        browser.minColumnWidth = 130
        browser.hasHorizontalScroller = true
        browser.columnResizingType = .autoColumnResizing
        browser.pathSeparator = "/"
        browser.setDraggingSourceOperationMask(.copy, forLocal: false)
        browser.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        browser.registerForDraggedTypes([ArchiveDragPasteboard.type])
        browser.onDoubleClick = { [weak coordinator = context.coordinator] item in
            coordinator?.open(item)
        }
        browser.onRenameRequest = { [weak coordinator = context.coordinator] item, point in
            coordinator?.beginRename(item, at: point)
        }
        browser.onDragEnded = { [weak coordinator = context.coordinator] operation in
            coordinator?.dragEnded(operation)
        }
        browser.onContextMenu = { [weak coordinator = context.coordinator] item in
            coordinator?.contextMenu(item)
        }
        browser.rowCountProvider = { [weak coordinator = context.coordinator] browser, column in
            coordinator?.rowCount(in: browser, column: column) ?? 0
        }
        browser.nodeSelectedProvider = { [weak coordinator = context.coordinator] node in
            coordinator?.isSelected(node) ?? false
        }
        context.coordinator.browser = browser
        context.coordinator.installScrollObserver(browser)
        browser.loadColumnZero()

        let container = NSView()
        container.addSubview(browser)
        NSLayoutConstraint.activate([
            browser.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            browser.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            browser.topAnchor.constraint(equalTo: container.topAnchor),
            browser.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        return container
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.update(model: model)
    }

    @MainActor
    final class Coordinator: NSObject, NSBrowserDelegate {
        private weak var model: AppModel?
        fileprivate weak var browser: ArchiveNativeBrowser?
        private var entries: [ArchiveEntry] = []
        private var children: [String: [ArchiveEntry]] = [:]
        private var archive: ArchiveContents?
        private var searchActive = false
        private let promiseStore = ArchivePromiseStore()
        private var contextMenuController: ArchiveContextMenuController?
        private var isApplyingSelection = false
        private var lastAppliedPath = ""
        private var lastAppliedSelection: Set<String> = []
        private var lastScrollToken = UUID()
        private var scrollObserver: NSObjectProtocol?

        func installScrollObserver(_ browser: NSBrowser) {
            guard let scroll = Self.firstScrollView(in: browser) else { return }
            let clip = scroll.contentView
            clip.postsBoundsChangedNotifications = true
            scrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: clip,
                queue: .main
            ) { [weak self, weak clip, weak browser] _ in
                MainActor.assumeIsolated {
                    guard let self, let clip, let browser,
                          let model = self.model,
                          self.lastScrollToken == model.scrollRequestToken else { return }
                    // 分栏视图保存主列表列（最后可见列）的滚动位置
                    model.currentScrollPoint = clip.bounds.origin
                    _ = browser
                }
            }
        }

        private static func firstScrollView(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for sub in view.subviews {
                if let found = firstScrollView(in: sub) { return found }
            }
            return nil
        }

        private func scrollToSelectionIfNeeded(_ model: AppModel) {
            guard let browser, lastScrollToken != model.scrollRequestToken else { return }
            lastScrollToken = model.scrollRequestToken
            guard let scroll = Self.firstScrollView(in: browser) else { return }
            let clip = scroll.contentView
            if model.restoredScrollPoint != .zero {
                let maxY = max(0, scroll.documentView?.frame.height ?? 0 - clip.bounds.height)
                let target = NSPoint(x: 0, y: min(max(model.restoredScrollPoint.y, 0), maxY))
                clip.scroll(to: target)
                scroll.reflectScrolledClipView(clip)
                model.currentScrollPoint = target
            }
        }

        init(model: AppModel) {
            self.model = model
            self.contextMenuController = ArchiveContextMenuController(model: model)
        }

        fileprivate func isSelected(_ node: BrowserNode) -> Bool {
            model?.selection.contains(node.entry.id) ?? false
        }

        fileprivate func beginRename(_ node: BrowserNode, at screenPoint: NSPoint) {
            guard let model, model.canEditCurrentArchive, !model.isBusy else { return }
            model.selection = [node.entry.id]
            model.beginInlineRename(node.entry, at: screenPoint)
        }

        func update(model: AppModel) {
            self.model = model
            if contextMenuController == nil {
                contextMenuController = ArchiveContextMenuController(model: model)
            }
            let previousArchivePath = archive?.url.standardizedFileURL.path
            let previousSearchActive = searchActive
            let newSearchActive = model.searchActive
            let newEntries: [ArchiveEntry]
            if newSearchActive {
                let query = model.searchText.folding(
                    options: [.caseInsensitive, .diacriticInsensitive],
                    locale: .current
                )
                newEntries = (model.archive?.entries ?? []).filter {
                    $0.path.folding(
                        options: [.caseInsensitive, .diacriticInsensitive],
                        locale: .current
                    ).contains(query)
                }
            } else {
                newEntries = model.archive?.entries ?? []
            }
            let dataChanged = newEntries != entries
                || newSearchActive != previousSearchActive
                || model.archive?.url.standardizedFileURL.path != previousArchivePath
            archive = model.archive
            searchActive = newSearchActive
            entries = newEntries
            children = Dictionary(grouping: entries, by: \.parentPath)
            if searchActive {
                children = ["": entries.sorted {
                    if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                    return $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }]
            }
            for key in children.keys {
                children[key]?.sort {
                    if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                    return $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
            }
            guard let browser else { return }
            updateVisibleColumnCount(in: browser)
            if dataChanged {
                isApplyingSelection = true
                browser.loadColumnZero()
                isApplyingSelection = false
                lastAppliedPath = ""
                lastAppliedSelection = []
                DispatchQueue.main.async { [weak browser] in
                    guard let browser else { return }
                    browser.scrollRowToVisible(0, inColumn: 0)
                }
            }
            if !searchActive, model.currentPath != lastAppliedPath {
                isApplyingSelection = true
                if model.currentPath.isEmpty {
                    browser.selectionIndexPaths = []
                } else {
                    browser.setPath(model.currentPath)
                }
                lastAppliedPath = model.currentPath
                isApplyingSelection = false
            }
            let requestedSelection = Set(model.selectedEntries.map(\.path))
            if requestedSelection != lastAppliedSelection {
                isApplyingSelection = true
                if let selected = model.selectedEntries.first,
                   selected.parentPath == model.currentPath {
                    select(entry: selected)
                } else {
                    browser.selectionIndexPaths = []
                }
                lastAppliedSelection = requestedSelection
                isApplyingSelection = false
            }
            scrollToSelectionIfNeeded(model)
        }

        func browser(
            _ browser: NSBrowser,
            numberOfChildrenOfItem item: Any?
        ) -> Int {
            if let node = item as? BrowserNode {
                return node.isDirectory && !searchActive
                    ? children[node.path, default: []].count
                    : 0
            }
            return children["", default: []].count
        }

        func browser(
            _ browser: NSBrowser,
            child index: Int,
            ofItem item: Any?
        ) -> Any {
            let path = (item as? BrowserNode)?.path ?? ""
            let entry = children[path, default: []][index]
            return BrowserNode(entry: entry)
        }

        func browser(_ browser: NSBrowser, isLeafItem item: Any?) -> Bool {
            guard let node = item as? BrowserNode else { return true }
            return searchActive || !node.isDirectory
        }

        func browser(_ browser: NSBrowser, objectValueForItem item: Any?) -> Any? {
            (item as? BrowserNode)?.name
        }

        func browser(
            _ browser: NSBrowser,
            willDisplayCell cell: Any,
            atRow row: Int,
            column: Int
        ) {
            guard let item = browser.item(atRow: row, inColumn: column) as? BrowserNode else {
                return
            }
            let title = searchActive
                ? item.entry.displayPath
                : item.entry.displayName
            let image: NSImage
            if item.isDirectory {
                let config = NSImage.SymbolConfiguration(
                    paletteColors: [NSColor(calibratedRed: 0.27, green: 0.61, blue: 0.98, alpha: 1)]
                )
                image = NSImage(
                    systemSymbolName: "folder.fill",
                    accessibilityDescription: "文件夹"
                )?.withSymbolConfiguration(config) ?? FileIconCache.icon(for: "")
            } else {
                image = FileIconCache.constrainedIcon(
                    for: item.entry.fileExtension,
                    maxDimension: 18
                )
            }
            if let browserCell = cell as? NSBrowserCell {
                browserCell.title = title
                browserCell.isLeaf = !item.isDirectory
                browserCell.image = image
            } else if let textCell = cell as? NSTextFieldCell {
                // macOS 15 的 NSBrowser 实际传入 NSTextFieldCell（纯文字单元格），
                // 不会再传带图标的 NSBrowserCell；用图文混排把图标拼在文件名前面。
                let font = textCell.font ?? NSFont.systemFont(ofSize: 13)
                let attachment = NSTextAttachment()
                attachment.attachmentCell = BrowserIconAttachmentCell(imageCell: image)
                let attributed = NSMutableAttributedString()
                attributed.append(NSAttributedString(attachment: attachment))
                attributed.append(
                    NSAttributedString(string: " " + title, attributes: [.font: font])
                )
                textCell.attributedStringValue = attributed
            }
        }

        func browser(
            _ browser: NSBrowser,
            heightOfRow row: Int,
            inColumn columnIndex: Int
        ) -> CGFloat {
            32
        }

        func browser(
            _ browser: NSBrowser,
            selectionIndexesForProposedSelection proposedSelectionIndexes: IndexSet,
            inColumn column: Int
        ) -> IndexSet {
            // NSBrowser 在代理返回后才真正提交选中；若在提交前同步模型并触发
            // SwiftUI 更新，这次鼠标点击的选中会被回滚（第二列起无法用鼠标选中）。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                self?.syncSelection()
            }
            return proposedSelectionIndexes
        }

        func browser(
            _ browser: NSBrowser,
            canDragRowsWith rowIndexes: IndexSet,
            inColumn column: Int,
            with event: NSEvent
        ) -> Bool {
            !rowIndexes.isEmpty
        }

        func browser(
            _ browser: NSBrowser,
            writeRowsWith rowIndexes: IndexSet,
            inColumn column: Int,
            to pasteboard: NSPasteboard
        ) -> Bool {
            guard let model, let archive else { return false }
            let nodes = rowIndexes.compactMap {
                browser.item(atRow: $0, inColumn: column) as? BrowserNode
            }
            guard !nodes.isEmpty else { return false }
            browser.selectRowIndexes(rowIndexes, inColumn: column)
            model.selection = Set(nodes.map(\.path))
            model.beginInternalDrag(
                archive: archive,
                paths: nodes.map(\.path)
            )
            let providers = nodes.map {
                promiseStore.provider(
                    for: $0.entry,
                    archive: archive,
                    model: model
                )
            }
            pasteboard.clearContents()
            return pasteboard.writeObjects(providers)
        }

        func browser(
            _ browser: NSBrowser,
            validateDrop info: NSDraggingInfo,
            proposedRow row: UnsafeMutablePointer<Int>,
            column: UnsafeMutablePointer<Int>,
            dropOperation: UnsafeMutablePointer<NSBrowser.DropOperation>
        ) -> NSDragOperation {
            OneZipDiagnostics.log(
                "drag",
                "browser validateDrop row=\(row.pointee) column=\(column.pointee)"
            )
            guard let model,
                  let archive,
                  model.canEditCurrentArchive,
                  let payload = model.activeInternalDrag,
                  payload.archivePath == archive.url.standardizedFileURL.path else {
                return []
            }
            if row.pointee >= 0,
               let node = browser.item(atRow: row.pointee, inColumn: column.pointee)
                as? BrowserNode,
               node.isDirectory {
                dropOperation.pointee = .on
            } else {
                dropOperation.pointee = .on
                row.pointee = -1
            }
            return NSEvent.modifierFlags.contains(.option) ? .copy : .move
        }

        func browser(
            _ browser: NSBrowser,
            acceptDrop info: NSDraggingInfo,
            atRow row: Int,
            column: Int,
            dropOperation: NSBrowser.DropOperation
        ) -> Bool {
            OneZipDiagnostics.log(
                "drag",
                "browser acceptDrop row=\(row) column=\(column)"
            )
            guard let model,
                  let archive,
                  archive.url.standardizedFileURL.path
                    == model.archive?.url.standardizedFileURL.path else {
                return false
            }
            guard let payload = model.activeInternalDrag else { return false }
            let destinationPath: String
            if row >= 0,
               let node = browser.item(atRow: row, inColumn: column) as? BrowserNode,
               node.isDirectory {
                destinationPath = node.path
            } else {
                destinationPath = model.currentPath
            }
            model.transferArchiveEntries(
                payload.entryPaths,
                to: destinationPath,
                copy: NSEvent.modifierFlags.contains(.option),
                archive: archive
            )
            return true
        }

        fileprivate func contextMenu(_ item: BrowserNode?) -> NSMenu? {
            guard let model, let browser else { return nil }
            if let item {
                if !model.selection.contains(item.path) {
                    model.selection = [item.path]
                }
                return contextMenuController?.menu(for: item.entry)
            }
            model.selection = []
            browser.selectionIndexPaths = []
            return contextMenuController?.menu(for: nil)
        }

        fileprivate func open(_ item: BrowserNode) {
            guard let model,
                  let entry = entries.first(where: { $0.path == item.path }) else {
                return
            }
            model.enter(entry)
        }

        func dragEnded(_ operation: NSDragOperation) {
            guard let model else { return }
            if operation.contains(.delete) {
                model.deleteSelectedEntries()
            } else if operation.isEmpty {
                model.cancelPendingDragPreparations()
            }
            model.endInternalDrag()
        }

        private func select(entry: ArchiveEntry) {
            guard let browser else { return }
            for column in 0..<max(browser.lastColumn + 1, 1) {
                for row in 0..<rowCount(in: browser, column: column) {
                    guard let node = browser.item(atRow: row, inColumn: column)
                        as? BrowserNode,
                        node.path == entry.path else {
                        continue
                    }
                    var path = IndexPath()
                    for previousColumn in 0..<column {
                        guard let selectedRow = browser.selectedRow(inColumn: previousColumn) as Int?,
                              selectedRow >= 0 else {
                            return
                        }
                        path.append(selectedRow)
                    }
                    path.append(row)
                    browser.selectionIndexPaths = [path]
                    return
                }
            }
        }

        private func syncSelection() {
            guard !isApplyingSelection, let browser, let model else { return }
            let selectedNodes = browser.selectionIndexPaths.compactMap {
                browser.item(at: $0) as? BrowserNode
            }
            model.selection = Set(selectedNodes.map(\.path))
            lastAppliedSelection = model.selection
            if let last = selectedNodes.last {
                model.currentPath = last.isDirectory
                    ? last.path
                    : last.entry.parentPath
                lastAppliedPath = model.currentPath
            }
            updateVisibleColumnCount(in: browser)
        }

        fileprivate func rowCount(
            in browser: NSBrowser,
            column: Int
        ) -> Int {
            let parent = browser.parentForItems(inColumn: column) as? BrowserNode
            guard !searchActive || parent == nil else { return 0 }
            return children[parent?.path ?? "", default: []].count
        }

        private func updateVisibleColumnCount(in browser: NSBrowser) {
            guard let model else {
                browser.maxVisibleColumns = 1
                return
            }
            let depth = model.currentPath.split(separator: "/").count
            let hasChildren = !children[model.currentPath, default: []].isEmpty
            let desiredColumns = max(
                1,
                depth + (hasChildren ? 1 : 0)
            )
            browser.maxVisibleColumns = desiredColumns
            DispatchQueue.main.async { [weak browser] in
                guard let browser else { return }
                if browser.lastColumn >= desiredColumns {
                    browser.lastColumn = desiredColumns - 1
                }
                OneZipDiagnostics.log(
                    "columns",
                    "desired=\(desiredColumns) visible=\(browser.lastColumn + 1)"
                )
            }
        }
    }
}

private final class BrowserNode: NSObject {
    let entry: ArchiveEntry

    var path: String { entry.path }
    var name: String { entry.name }
    var isDirectory: Bool { entry.isDirectory }

    init(entry: ArchiveEntry) {
        self.entry = entry
    }
}

private final class ArchiveNativeBrowser: NSBrowser, NSDraggingSource {
    var onDoubleClick: ((BrowserNode) -> Void)?
    var onRenameRequest: ((BrowserNode, NSPoint) -> Void)?
    var nodeSelectedProvider: ((BrowserNode) -> Bool)?
    private var pendingRenameNode: BrowserNode?
    private var pendingRenamePoint = NSPoint.zero
    var onDragEnded: ((NSDragOperation) -> Void)?
    var onContextMenu: ((BrowserNode?) -> NSMenu?)?
    var rowCountProvider: ((NSBrowser, Int) -> Int)?
    private var selectionOrigin: NSPoint?
    private var initialSelection: Set<IndexPath> = []
    private let rubberBandView = BrowserRubberBandView()

    private var pendingRenameWorkItem: DispatchWorkItem?

    private func cancelPendingRename() {
        pendingRenameWorkItem?.cancel()
        pendingRenameWorkItem = nil
        pendingRenameNode = nil
    }

    private func scheduleRenameIfNeeded() {
        guard let node = pendingRenameNode else { return }
        let point = pendingRenamePoint
        pendingRenameWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pendingRenameNode === node else { return }
            self.pendingRenameNode = nil
            self.pendingRenameWorkItem = nil
            self.onRenameRequest?(node, point)
        }
        pendingRenameWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2, let node = node(at: point) {
            cancelPendingRename()
            onDoubleClick?(node)
            return
        }
        if let node = node(at: point) {
            if event.clickCount == 1,
               nodeSelectedProvider?(node) == true,
               event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
               let window = event.window {
                pendingRenameNode = node
                pendingRenamePoint = window.convertPoint(toScreen: event.locationInWindow)
            } else {
                pendingRenameNode = nil
            }
            super.mouseDown(with: event)
            scheduleRenameIfNeeded()
            return
        } else {
            cancelPendingRename()
        }
        guard node(at: point) == nil else {
            super.mouseDown(with: event)
            return
        }
        window?.makeFirstResponder(self)
        selectionOrigin = point
        let extend = !event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .isDisjoint(with: [.command, .shift])
        initialSelection = extend ? Set(selectionIndexPaths) : []
        if !extend {
            selectionIndexPaths = []
        }
        rubberBandView.frame = NSRect(origin: point, size: .zero)
        if rubberBandView.superview == nil {
            addSubview(rubberBandView)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let selectionOrigin else {
            super.mouseDragged(with: event)
            return
        }
        let current = convert(event.locationInWindow, from: nil)
        let rect = NSRect(
            x: min(selectionOrigin.x, current.x),
            y: min(selectionOrigin.y, current.y),
            width: abs(current.x - selectionOrigin.x),
            height: abs(current.y - selectionOrigin.y)
        )
        rubberBandView.frame = rect
        var selected = initialSelection
        for column in 0..<max(lastColumn + 1, 1) {
            for row in 0..<(rowCountProvider?(self, column) ?? 0) {
                if rect.intersects(frame(ofRow: row, inColumn: column)),
                   let path = indexPath(row: row, column: column) {
                    selected.insert(path)
                }
            }
        }
        selectionIndexPaths = Array(selected)
    }

    override func mouseUp(with event: NSEvent) {
        selectionOrigin = nil
        initialSelection = []
        rubberBandView.removeFromSuperview()
        super.mouseUp(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        return onContextMenu?(node(at: point))
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        onDragEnded?(operation)
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        context == .withinApplication ? [.copy, .move] : [.copy, .delete]
    }

    override func beginDraggingSession(
        with items: [NSDraggingItem],
        event: NSEvent,
        source: NSDraggingSource
    ) -> NSDraggingSession {
        let session = super.beginDraggingSession(
            with: items,
            event: event,
            source: source
        )
        ArchiveDragPasteboard.mark(session.draggingPasteboard)
        return session
    }

    private func node(at point: NSPoint) -> BrowserNode? {
        guard lastColumn >= 0 else { return nil }
        for column in 0...lastColumn {
            guard frame(ofColumn: column).contains(point) else { continue }
            for row in 0..<(rowCountProvider?(self, column) ?? 0) {
                let rowFrame = frame(ofRow: row, inColumn: column)
                if point.y >= rowFrame.minY, point.y < rowFrame.maxY {
                    return item(atRow: row, inColumn: column) as? BrowserNode
                }
            }
        }
        return nil
    }

    private func indexPath(row: Int, column: Int) -> IndexPath? {
        guard column >= 0 else { return nil }
        var path = IndexPath()
        for previousColumn in 0..<column {
            let selected = selectedRow(inColumn: previousColumn)
            guard selected >= 0 else { return nil }
            path.append(selected)
        }
        path.append(row)
        return path
    }
}

private final class BrowserRubberBandView: NSView {
    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard !bounds.isEmpty else { return }
        OneZipTheme.nsAccent.withAlphaComponent(0.12).setFill()
        bounds.fill()
        OneZipTheme.nsAccent.withAlphaComponent(0.8).setStroke()
        let path = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
        path.lineWidth = 1
        path.stroke()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

private final class BrowserIconAttachmentCell: NSTextAttachmentCell {
    override func cellBaselineOffset() -> NSPoint {
        var point = super.cellBaselineOffset()
        point.y -= 3
        return point
    }
}
