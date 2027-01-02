import AppKit
import OneZipCore
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

struct ArchiveTableView: NSViewRepresentable {
    @ObservedObject var model: AppModel

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let tableView = ArchiveSelectionTableView()
        tableView.headerView = NSTableHeaderView()
        tableView.style = .plain
        tableView.rowHeight = 34
        tableView.intercellSpacing = NSSize(width: 4, height: 4)
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.backgroundColor = .clear
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.allowsColumnReordering = false
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.selectionHighlightStyle = .none
        tableView.registerForDraggedTypes([ArchiveDragPasteboard.type])
        tableView.dataSource = context.coordinator
        tableView.delegate = context.coordinator
        tableView.onDoubleClickRow = { [weak coordinator = context.coordinator] row in
            coordinator?.openRow(row)
        }
        tableView.onDragEnded = { [weak coordinator = context.coordinator] operation in
            coordinator?.dragEnded(operation)
        }
        tableView.onDropTargetCleared = { [weak coordinator = context.coordinator] in
            coordinator?.clearDropTarget()
        }
        tableView.onContextMenu = { [weak coordinator = context.coordinator] row, event in
            coordinator?.contextMenu(row: row, event: event)
        }
        tableView.setDraggingSourceOperationMask([.copy, .delete], forLocal: false)
        tableView.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        context.coordinator.tableView = tableView
        context.coordinator.restoreSavedColumnWidths()

        let nameColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        nameColumn.title = "名称"
        nameColumn.minWidth = 220
        nameColumn.width = 460
        nameColumn.maxWidth = 640
        nameColumn.sortDescriptorPrototype = NSSortDescriptor(
            key: "name",
            ascending: true
        )
        nameColumn.resizingMask = .autoresizingMask
        tableView.addTableColumn(nameColumn)

        let sizeColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("size"))
        sizeColumn.title = "大小"
        sizeColumn.minWidth = 76
        sizeColumn.width = 92
        sizeColumn.maxWidth = 120
        sizeColumn.sortDescriptorPrototype = NSSortDescriptor(
            key: "size",
            ascending: true
        )
        tableView.addTableColumn(sizeColumn)

        let dateColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("modified"))
        dateColumn.title = "修改时间"
        dateColumn.minWidth = 120
        dateColumn.width = 145
        dateColumn.maxWidth = 190
        dateColumn.sortDescriptorPrototype = NSSortDescriptor(
            key: "modified",
            ascending: true
        )
        tableView.addTableColumn(dateColumn)

        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        context.coordinator.scrollView = scrollView
        context.coordinator.installScrollObserver(scrollView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.update(model: model)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private weak var model: AppModel?
        weak var tableView: NSTableView?
        weak var scrollView: NSScrollView?
        private var rows: [ArchiveListRow] = []
        private var archive: ArchiveContents?
        private var lastViewportWidth: CGFloat = 0
        private var hasNewFolderPlaceholder = false
        private let promiseStore = ArchivePromiseStore()
        private var contextMenuController: ArchiveContextMenuController?
        private let inlineAnchorToken = UUID()
        private var isApplyingSelection = false
        private var isApplyingSort = false
        private var lastScrollToken = UUID()
        private var scrollObserver: NSObjectProtocol?
        private var dropTargetRow: Int?
        private var pendingJellyPath: String?

        func installScrollObserver(_ scrollView: NSScrollView) {
            let clip = scrollView.contentView
            clip.postsBoundsChangedNotifications = true
            scrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: clip,
                queue: .main
            ) { [weak self, weak clip] _ in
                MainActor.assumeIsolated {
                    guard let self, let clip, let model = self.model,
                          self.lastScrollToken == model.scrollRequestToken else { return }
                    model.currentScrollPoint = clip.bounds.origin
                }
            }
        }
        private static let columnWidthsKey = "archiveListColumnWidths"

        func restoreSavedColumnWidths() {
            guard let tableView else { return }
            let saved = UserDefaults.standard.dictionary(
                forKey: Self.columnWidthsKey
            ) as? [String: Double] ?? [:]
            for column in tableView.tableColumns {
                guard let width = saved[column.identifier.rawValue] else { continue }
                column.width = max(
                    column.minWidth,
                    min(column.maxWidth, CGFloat(width))
                )
            }
            if let header = tableView.headerView {
                let menu = NSMenu()
                let item = NSMenuItem(
                    title: "恢复自动列宽",
                    action: #selector(restoreAutoColumnWidths),
                    keyEquivalent: ""
                )
                item.target = self
                menu.addItem(item)
                header.menu = menu
            }
        }

        @objc func restoreAutoColumnWidths() {
            guard let tableView else { return }
            for column in tableView.tableColumns {
                switch column.identifier.rawValue {
                case "name": column.width = 460
                case "size": column.width = 92
                case "modified": column.width = 145
                default: break
                }
            }
            UserDefaults.standard.removeObject(forKey: Self.columnWidthsKey)
            saveColumnWidths()
        }

        func tableViewColumnDidResize(_ notification: Notification) {
            saveColumnWidths()
        }

        private func saveColumnWidths() {
            guard let tableView else { return }
            var widths: [String: Double] = [:]
            for column in tableView.tableColumns {
                widths[column.identifier.rawValue] = Double(column.width)
            }
            UserDefaults.standard.set(widths, forKey: Self.columnWidthsKey)
        }

        init(model: AppModel) {
            self.model = model
            self.contextMenuController = ArchiveContextMenuController(model: model)
        }

        private func scrollToSelectionIfNeeded(_ model: AppModel) {
            guard let tableView, let scrollView, lastScrollToken != model.scrollRequestToken else { return }
            lastScrollToken = model.scrollRequestToken
            let clip = scrollView.contentView
            let shouldRestorePoint = model.restoredScrollPoint != .zero
            if shouldRestorePoint {
                let docHeight = tableView.frame.height
                let maxY = max(0, docHeight - clip.bounds.height)
                let target = NSPoint(x: 0, y: min(max(model.restoredScrollPoint.y, 0), maxY))
                clip.scroll(to: target)
                scrollView.reflectScrolledClipView(clip)
                model.currentScrollPoint = target
            }
            guard let row = model.listRows.firstIndex(where: { model.selection.contains($0.entry.id) }) else { return }
            let rowRect = tableView.rect(ofRow: row)
            if !shouldRestorePoint || !clip.bounds.intersects(rowRect) {
                tableView.scrollRowToVisible(row)
            }
        }

        func update(model: AppModel) {
            self.model = model
            if contextMenuController == nil {
                contextMenuController = ArchiveContextMenuController(model: model)
            }
            model.registerInlineAnchorProvider(inlineAnchorToken) { [weak self] kind in
                self?.inlineAnchor(for: kind)
            }
            let newRows = model.listRows
            let rowsChanged = newRows != rows
            rows = newRows
            archive = model.archive
            guard let tableView else { return }
            if !isApplyingSort {
                let current = tableView.sortDescriptors.first
                if current?.key != model.sortField.rawValue || current?.ascending != model.sortAscending {
                    isApplyingSort = true
                    tableView.sortDescriptors = [
                        NSSortDescriptor(
                            key: model.sortField.rawValue,
                            ascending: model.sortAscending
                        )
                    ]
                    isApplyingSort = false
                }
            }
            isApplyingSelection = true
            if rowsChanged {
                tableView.reloadData()
            }
            let indexes = IndexSet(
                rows.indices.filter { model.selection.contains(rows[$0].entry.id) }
            )
            if tableView.selectedRowIndexes != indexes {
                tableView.selectRowIndexes(indexes, byExtendingSelection: false)
            }
            if let scrollView {
                let rowHeight = tableView.rowHeight + tableView.intercellSpacing.height
                let contentHeight = CGFloat(rows.count + (hasNewFolderPlaceholder ? 1 : 0)) * rowHeight
                let viewport = scrollView.contentView.bounds
                if rowsChanged || abs(viewport.width - lastViewportWidth) > 0.5 {
                    lastViewportWidth = viewport.width
                    let target = NSRect(
                        x: 0,
                        y: 0,
                        width: viewport.width,
                        height: max(contentHeight, viewport.height)
                    )
                    if tableView.frame != target {
                        tableView.frame = target
                    }
                }
            }
            isApplyingSelection = false
            animatePendingJellyIfNeeded()
            scrollToSelectionIfNeeded(model)
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            rows.count + (hasNewFolderPlaceholder ? 1 : 0)
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            row < rows.count
        }

        func tableView(
            _ tableView: NSTableView,
            rowViewForRow row: Int
        ) -> NSTableRowView? {
            let identifier = NSUserInterfaceItemIdentifier("ArchiveTableRowView")
            let view: ArchiveTableRowView
            if let reused = tableView.makeView(
                withIdentifier: identifier,
                owner: self
            ) as? ArchiveTableRowView {
                view = reused
            } else {
                view = ArchiveTableRowView()
                view.identifier = identifier
            }
            view.isDropTargetRow = (row == dropTargetRow)
            return view
        }

        func tableView(
            _ tableView: NSTableView,
            viewFor tableColumn: NSTableColumn?,
            row: Int
        ) -> NSView? {
            guard let model, let tableColumn else { return nil }
            if row >= rows.count {
                let id = NSUserInterfaceItemIdentifier("ArchiveTablePlaceholderCell")
                if let reused = tableView.makeView(withIdentifier: id, owner: nil) {
                    return reused
                }
                let cell = NSTableCellView()
                cell.identifier = id
                return cell
            }
            guard rows.indices.contains(row) else { return nil }
            let listRow = rows[row]
            let entry = listRow.entry
            switch tableColumn.identifier.rawValue {
            case "name":
                let identifier = NSUserInterfaceItemIdentifier("ArchiveNameCell")
                let cell = tableView.makeView(
                    withIdentifier: identifier,
                    owner: self
                ) as? ArchiveNameCellView ?? ArchiveNameCellView()
                cell.identifier = identifier
                let hasChildren = entry.isDirectory && model.hasChildren(of: entry.path)
                cell.configure(
                    entry: entry,
                    query: model.searchText,
                    model: model,
                    depth: listRow.depth,
                    isExpanded: listRow.isExpanded,
                    hasChildren: hasChildren
                )
                return cell
            case "size":
                let identifier = NSUserInterfaceItemIdentifier("ArchiveSizeCell")
                let cell = tableView.makeView(
                    withIdentifier: identifier,
                    owner: self
                ) as? NSTableCellView ?? makeTextCell(identifier: identifier)
                cell.textField?.stringValue = entry.isDirectory
                    ? ""
                    : (entry.hasKnownSize
                        ? ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file)
                        : "—")
                return cell
            default:
                let identifier = NSUserInterfaceItemIdentifier("ArchiveDateCell")
                let cell = tableView.makeView(
                    withIdentifier: identifier,
                    owner: self
                ) as? NSTableCellView ?? makeTextCell(identifier: identifier)
                cell.textField?.stringValue = entry.modified?
                    .formatted(
                        .dateTime
                            .year()
                            .month()
                            .day()
                            .hour()
                            .minute()
                    ) ?? ""
                return cell
            }
        }

        func tableView(
            _ tableView: NSTableView,
            sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]
        ) {
            guard !isApplyingSort,
                  let descriptor = tableView.sortDescriptors.first,
                  let rawKey = descriptor.key,
                  let field = ArchiveSortField(rawValue: rawKey),
                  let model else {
                return
            }
            model.setSort(
                field: field,
                ascending: descriptor.ascending
            )
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isApplyingSelection,
                  let model,
                  let tableView else {
                return
            }
            let selected = IndexSet(tableView.selectedRowIndexes).compactMap { index in
                rows.indices.contains(index) ? rows[index].entry.id : nil
            }
            model.selection = Set(selected)
        }

        func tableView(
            _ tableView: NSTableView,
            pasteboardWriterForRow row: Int
        ) -> NSPasteboardWriting? {
            guard rows.indices.contains(row), let model, let archive else {
                return nil
            }
            let entry = rows[row].entry
            return archiveDragWriter(
                for: entry,
                archive: archive,
                model: model,
                promiseStore: promiseStore
            )
        }

        func tableView(
            _ tableView: NSTableView,
            validateDrop info: NSDraggingInfo,
            proposedRow row: Int,
            proposedDropOperation dropOperation: NSTableView.DropOperation
        ) -> NSDragOperation {
            OneZipDiagnostics.log(
                "drag",
                "table validateDrop row=\(row) operation=\(dropOperation.rawValue)"
            )
            guard let model,
                  let archive,
                  model.canEditCurrentArchive,
                  let payload = ArchiveDragPasteboard.payload(
                      from: info.draggingPasteboard
                  ) ?? model.activeInternalDrag else {
                setDropTargetRow(nil)
                return []
            }
            let sameArchive = payload.archivePath == archive.url.standardizedFileURL.path
            if !sameArchive,
               ArchiveDragPasteboard.fileURLs(
                   from: info.draggingPasteboard
               ).isEmpty {
                setDropTargetRow(nil)
                return []
            }
            if rows.indices.contains(row), rows[row].entry.isDirectory {
                tableView.setDropRow(row, dropOperation: .on)
                setDropTargetRow(row)
            } else {
                tableView.setDropRow(-1, dropOperation: .on)
                setDropTargetRow(nil)
            }
            if !sameArchive { return .copy }
            return NSEvent.modifierFlags.contains(.option) ? .copy : .move
        }

        func tableView(
            _ tableView: NSTableView,
            draggingSession session: NSDraggingSession,
            willBeginAt screenPoint: NSPoint,
            forRowIndexes rowIndexes: IndexSet
        ) {
            let paths = rowIndexes.compactMap { row in
                rows.indices.contains(row) ? rows[row].entry.path : nil
            }
            if let archive, !paths.isEmpty {
                model?.beginInternalDrag(archive: archive, paths: paths)
            }
            ArchiveDragPasteboard.mark(
                session.draggingPasteboard,
                payload: model?.activeInternalDrag
            )
        }

        func tableView(
            _ tableView: NSTableView,
            acceptDrop info: NSDraggingInfo,
            row: Int,
            dropOperation: NSTableView.DropOperation
        ) -> Bool {
            OneZipDiagnostics.log(
                "drag",
                "table acceptDrop row=\(row) operation=\(dropOperation.rawValue)"
            )
            defer { setDropTargetRow(nil) }
            guard let model,
                  let archive,
                  archive.url.standardizedFileURL.path
                    == model.archive?.url.standardizedFileURL.path else {
                return false
            }
            guard let payload = ArchiveDragPasteboard.payload(
                from: info.draggingPasteboard
            ) ?? model.activeInternalDrag else { return false }
            let destinationPath: String
            let droppedOnFolder: Bool
            if dropOperation == .on,
               rows.indices.contains(row),
               rows[row].entry.isDirectory {
                destinationPath = rows[row].entry.path
                droppedOnFolder = true
            } else {
                destinationPath = model.currentPath
                droppedOnFolder = false
            }
            if payload.archivePath != archive.url.standardizedFileURL.path {
                let urls = ArchiveDragPasteboard.fileURLs(
                    from: info.draggingPasteboard
                )
                guard !urls.isEmpty else { return false }
                OneZipDiagnostics.log(
                    "drag",
                    "table cross-archive acceptDrop count=\(urls.count)"
                )
                model.handleExternalDrop(urls, to: destinationPath)
                return true
            }
            model.transferArchiveEntries(
                payload.entryPaths,
                to: destinationPath,
                copy: NSEvent.modifierFlags.contains(.option),
                archive: archive,
                onSuccess: { [weak self] in
                    guard droppedOnFolder else { return }
                    self?.scheduleJelly(for: destinationPath)
                }
            )
            return true
        }

        func openRow(_ row: Int) {
            guard let model, rows.indices.contains(row) else {
                return
            }
            model.enter(rows[row].entry)
        }

        func clearDropTarget() {
            setDropTargetRow(nil)
        }

        private func setDropTargetRow(_ row: Int?) {
            guard dropTargetRow != row else { return }
            let previous = dropTargetRow
            dropTargetRow = row
            applyDropHighlight(toRow: previous, highlighted: false)
            applyDropHighlight(toRow: row, highlighted: true)
        }

        private func applyDropHighlight(toRow row: Int?, highlighted: Bool) {
            guard let row,
                  let tableView,
                  let rowView = tableView.rowView(
                      atRow: row,
                      makeIfNecessary: false
                  ) as? ArchiveTableRowView else { return }
            rowView.isDropTargetRow = highlighted
        }

        private func scheduleJelly(for path: String) {
            pendingJellyPath = path
            DispatchQueue.main.async { [weak self] in
                self?.animatePendingJellyIfNeeded()
            }
        }

        private func animatePendingJellyIfNeeded() {
            guard let pendingJellyPath,
                  let tableView,
                  let index = rows.firstIndex(where: {
                      $0.entry.path == pendingJellyPath && $0.entry.isDirectory
                  }),
                  let rowView = tableView.rowView(
                      atRow: index,
                      makeIfNecessary: false
                  ) as? ArchiveTableRowView else { return }
            self.pendingJellyPath = nil
            rowView.animateJelly()
        }

        func dragEnded(_ operation: NSDragOperation) {
            setDropTargetRow(nil)
            guard let model else { return }
            if operation.contains(.delete) {
                model.deleteSelectedEntries()
            } else if operation.isEmpty {
                model.cancelPendingDragPreparations()
            }
            model.endInternalDrag()
        }

        private func inlineAnchor(for kind: InlineEditKind) -> InlineEditAnchor? {
            guard let tableView,
                  let window = tableView.window,
                  window === NSApp.keyWindow || (NSApp.keyWindow == nil && window.isMainWindow),
                  let clipView = scrollView?.contentView ?? tableView.enclosingScrollView?.contentView else { return nil }
            switch kind {
            case .rename:
                guard let model,
                      model.selectedEntries.count == 1,
                      let entry = model.selectedEntries.first,
                      let row = rows.firstIndex(where: { $0.entry.id == entry.id }) else { return nil }
                if let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ArchiveNameCellView {
                    let rect = clipView.convert(cell.nameLabelRect(in: tableView), from: tableView)
                    let prepare: () -> (() -> Void) = { [weak cell] in
                        cell?.setInlineEditingHidden(true)
                        return { [weak cell] in cell?.setInlineEditingHidden(false) }
                    }
                    return InlineEditAnchor(
                        hostView: clipView,
                        fieldRect: rect,
                        iconRect: nil,
                        alignment: .left,
                        fontSize: 13,
                        textColor: .labelColor,
                        prepare: prepare
                    )
                }
                let rowRect = tableView.rect(ofRow: row)
                let fallback = NSRect(
                    x: rowRect.minX + 34,
                    y: rowRect.midY - 11,
                    width: max(120, min(rowRect.width - 50, 280)),
                    height: 22
                )
                return InlineEditAnchor(
                    hostView: clipView,
                    fieldRect: clipView.convert(fallback, from: tableView),
                    iconRect: nil,
                    alignment: .left,
                    fontSize: 13,
                    textColor: .labelColor,
                    prepare: nil
                )
            case .newFolder:
                // 真正追加一行占位行，输入框跟随表格滚动，不会盖住已有项目。
                setNewFolderPlaceholder(true)
                let row = rows.count
                tableView.layoutSubtreeIfNeeded()
                tableView.scrollRowToVisible(row)
                tableView.layoutSubtreeIfNeeded()
                let rowRect = tableView.rect(ofRow: row)
                let iconLocal = NSRect(x: 19, y: rowRect.midY - 10, width: 20, height: 20)
                let fieldLocal = NSRect(
                    x: iconLocal.maxX + 6,
                    y: rowRect.midY - 11,
                    width: max(140, min(rowRect.width - 60, 280)),
                    height: 22
                )
                let prepare: () -> (() -> Void) = { [weak self] in
                    return { [weak self] in self?.setNewFolderPlaceholder(false) }
                }
                return InlineEditAnchor(
                    hostView: clipView,
                    fieldRect: clipView.convert(fieldLocal, from: tableView),
                    iconRect: clipView.convert(iconLocal, from: tableView),
                    alignment: .left,
                    fontSize: 13,
                    textColor: .labelColor,
                    prepare: prepare
                )
            }
        }

        private func setNewFolderPlaceholder(_ on: Bool) {
            guard hasNewFolderPlaceholder != on else { return }
            hasNewFolderPlaceholder = on
            guard let tableView else { return }
            isApplyingSelection = true
            tableView.reloadData()
            let indexes = IndexSet(rows.indices.filter { model?.selection.contains(rows[$0].entry.id) == true })
            if tableView.selectedRowIndexes != indexes {
                tableView.selectRowIndexes(indexes, byExtendingSelection: false)
            }
            if let scrollView {
                let rowHeight = tableView.rowHeight + tableView.intercellSpacing.height
                let contentHeight = CGFloat(rows.count + (hasNewFolderPlaceholder ? 1 : 0)) * rowHeight
                let viewport = scrollView.contentView.bounds
                tableView.frame = NSRect(
                    x: 0,
                    y: 0,
                    width: viewport.width,
                    height: max(contentHeight, viewport.height)
                )
            }
            if on {
                tableView.scrollRowToVisible(rows.count)
            }
            isApplyingSelection = false
        }

        func contextMenu(row: Int?, event: NSEvent) {
            guard let model, let tableView else { return }
            guard let row, rows.indices.contains(row) else {
                model.selection = []
                tableView.deselectAll(nil)
                contextMenuController?.present(for: nil, at: event, in: tableView)
                return
            }
            let entry = rows[row].entry
            if !model.selection.contains(entry.id) {
                model.selection = [entry.id]
                tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
            contextMenuController?.present(for: entry, at: event, in: tableView)
        }

        @objc func contextOpen() {
            guard let model, let tableView,
                  rows.indices.contains(tableView.clickedRow) else {
                return
            }
            model.enter(rows[tableView.clickedRow].entry)
        }

        @objc func contextReveal() {
            guard let model, let tableView,
                  rows.indices.contains(tableView.clickedRow) else {
                return
            }
            model.revealTemporaryFile(for: rows[tableView.clickedRow].entry)
        }

        @objc func contextCopyPath() {
            guard let model, let tableView,
                  rows.indices.contains(tableView.clickedRow) else {
                return
            }
            model.copyPath(rows[tableView.clickedRow].entry)
        }

        private func makeTextCell(
            identifier: NSUserInterfaceItemIdentifier
        ) -> NSTableCellView {
            let cell = NSTableCellView()
            let field = NSTextField(labelWithString: "")
            field.font = .systemFont(ofSize: 12)
            field.textColor = .secondaryLabelColor
            field.alignment = identifier.rawValue == "ArchiveSizeCell" ? .right : .left
            field.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(field)
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
            cell.textField = field
            return cell
        }
    }
}

final class ArchiveTableRowView: NSTableRowView {
    var isDropTargetRow = false {
        didSet { if oldValue != isDropTargetRow { needsDisplay = true } }
    }
    private var isHovered = false
    private var hoverTrackingArea: NSTrackingArea?

    private static let selectedFill = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(calibratedRed: 0.56, green: 0.40, blue: 1.0, alpha: 0.24)
            : NSColor(calibratedRed: 0.45, green: 0.18, blue: 0.96, alpha: 0.12)
    }

    private static let hoverFill = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(calibratedWhite: 1.0, alpha: 0.06)
            : NSColor(calibratedWhite: 0.0, alpha: 0.045)
    }

    override var isSelected: Bool {
        didSet {
            if oldValue != isSelected {
                needsDisplay = true
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        if !isHovered {
            isHovered = true
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if isHovered {
            isHovered = false
            needsDisplay = true
        }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        NSColor.clear.setFill()
        bounds.fill()
        let rect = bounds.insetBy(dx: 4, dy: 2)
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        if isDropTargetRow {
            OneZipTheme.nsAccent.withAlphaComponent(isSelected ? 0.20 : 0.14).setFill()
            path.fill()
        } else if isSelected {
            Self.selectedFill.setFill()
            path.fill()
        } else if isHovered {
            Self.hoverFill.setFill()
            path.fill()
        }
        if isDropTargetRow {
            let border = NSBezierPath(
                roundedRect: rect.insetBy(dx: 1, dy: 1),
                xRadius: 8,
                yRadius: 8
            )
            border.lineWidth = 2
            OneZipTheme.nsAccent.withAlphaComponent(0.9).setStroke()
            border.stroke()
        }
    }

    func animateJelly() {
        wantsLayer = true
        OneZipDropFeedback.playJelly(on: layer)
    }

    override func drawSelection(in dirtyRect: NSRect) {
        // Selection is drawn as a rounded lavender fill in drawBackground(in:).
    }
}

private final class ArchiveTreeGuideView: NSView {
    var depth: Int = 0 {
        didSet {
            if depth != oldValue { needsDisplay = true }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        bounds.fill()
        guard depth > 0 else { return }
        NSColor.separatorColor.withAlphaComponent(0.45).setStroke()
        let path = NSBezierPath()
        path.lineWidth = 1
        for level in 0..<depth {
            let x = 3 + CGFloat(level) * 16 + 7
            path.move(to: NSPoint(x: x, y: 0))
            path.line(to: NSPoint(x: x, y: bounds.height))
        }
        path.stroke()
    }
}

@MainActor
private final class ArchiveNameCellView: NSTableCellView {
    private let treeGuides = ArchiveTreeGuideView()
    private let disclosureButton = NSButton()
    private let archiveIcon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var chevronLeading: NSLayoutConstraint?
    private var onToggleExpand: (() -> Void)?
    private var thumbnailTask: Task<Void, Never>?
    private var currentEntryID: String?
    private var hoverController: ArchiveHoverPreviewController?
    private var trackingAreaReference: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        treeGuides.translatesAutoresizingMaskIntoConstraints = false
        disclosureButton.translatesAutoresizingMaskIntoConstraints = false
        disclosureButton.isBordered = false
        disclosureButton.imagePosition = .imageOnly
        disclosureButton.contentTintColor = .secondaryLabelColor
        disclosureButton.target = self
        disclosureButton.action = #selector(toggleExpand)
        archiveIcon.translatesAutoresizingMaskIntoConstraints = false
        archiveIcon.imageScaling = .scaleProportionallyDown
        archiveIcon.wantsLayer = true
        archiveIcon.layer?.cornerRadius = 4
        archiveIcon.layer?.masksToBounds = true
        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingMiddle
        label.font = .systemFont(ofSize: 13)
        addSubview(treeGuides)
        addSubview(disclosureButton)
        addSubview(archiveIcon)
        addSubview(label)
        NSLayoutConstraint.activate([
            treeGuides.leadingAnchor.constraint(equalTo: leadingAnchor),
            treeGuides.trailingAnchor.constraint(equalTo: trailingAnchor),
            treeGuides.topAnchor.constraint(equalTo: topAnchor),
            treeGuides.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        let leading = disclosureButton.leadingAnchor.constraint(
            equalTo: leadingAnchor,
            constant: 3
        )
        chevronLeading = leading
        NSLayoutConstraint.activate([
            leading,
            disclosureButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            disclosureButton.widthAnchor.constraint(equalToConstant: 14),
            disclosureButton.heightAnchor.constraint(equalToConstant: 20),
            archiveIcon.leadingAnchor.constraint(equalTo: disclosureButton.trailingAnchor, constant: 2),
            archiveIcon.centerYAnchor.constraint(equalTo: centerYAnchor),
            archiveIcon.widthAnchor.constraint(equalToConstant: 22),
            archiveIcon.heightAnchor.constraint(equalToConstant: 22),
            label.leadingAnchor.constraint(equalTo: archiveIcon.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func toggleExpand() {
        onToggleExpand?()
    }

    func configure(
        entry: ArchiveEntry,
        query: String,
        model: AppModel,
        depth: Int,
        isExpanded: Bool,
        hasChildren: Bool
    ) {
        thumbnailTask?.cancel()
        hoverController?.endHover()
        currentEntryID = entry.id
        treeGuides.depth = depth
        chevronLeading?.constant = 3 + CGFloat(depth) * 16
        if entry.isDirectory && hasChildren {
            disclosureButton.isHidden = false
            disclosureButton.isEnabled = true
            disclosureButton.image = NSImage(
                systemSymbolName: isExpanded ? "chevron.down" : "chevron.right",
                accessibilityDescription: isExpanded ? "收起文件夹" : "展开文件夹"
            )
            onToggleExpand = { [weak model] in
                model?.toggleFolderExpansion(entry.path)
            }
        } else {
            disclosureButton.isHidden = true
            disclosureButton.isEnabled = false
            disclosureButton.image = nil
            onToggleExpand = nil
        }
        hoverController = ArchiveHoverPreviewController(
            model: model,
            entry: entry,
            anchorView: self
        )
        toolTip = entry.displayPath
        archiveIcon.contentTintColor = nil
        if entry.isDirectory {
            archiveIcon.image = NSImage(
                systemSymbolName: "folder.fill",
                accessibilityDescription: "文件夹"
            )
            archiveIcon.contentTintColor = NSColor(
                calibratedRed: 0.27,
                green: 0.61,
                blue: 0.98,
                alpha: 1
            )
        } else {
            archiveIcon.image = FileIconCache.icon(for: entry.fileExtension)
        }
        let displayName = query.isEmpty ? entry.displayName : entry.displayPath
        label.attributedStringValue = highlightedName(displayName, query: query)
        let highlighted = model.isEditHighlighted(entry.path)
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.backgroundColor = highlighted
            ? NSColor.systemGreen.withAlphaComponent(0.16).cgColor
            : NSColor.clear.cgColor
        if highlighted {
            toolTip = entry.displayPath + "（刚刚新增或替换）"
        }
        guard entry.isImage else { return }
        thumbnailTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let image = await model.imageThumbnail(for: entry)
            guard !Task.isCancelled, self.currentEntryID == entry.id, let image else {
                return
            }
            archiveIcon.image = image
            archiveIcon.contentTintColor = nil
        }
    }

    func nameLabelRect(in targetView: NSView) -> NSRect {
        targetView.convert(label.bounds, from: label)
    }

    func setInlineEditingHidden(_ hidden: Bool) {
        label.isHidden = hidden
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaReference {
            removeTrackingArea(trackingAreaReference)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaReference = area
    }

    override func mouseEntered(with event: NSEvent) {
        hoverController?.beginHover()
    }

    override func mouseExited(with event: NSEvent) {
        hoverController?.endHover()
    }

    private func highlightedName(_ name: String, query: String) -> NSAttributedString {
        let result = NSMutableAttributedString(
            string: name,
            attributes: [.font: NSFont.systemFont(ofSize: 13)]
        )
        guard !query.isEmpty else { return result }
        let nsRange = NSRange(location: 0, length: (name as NSString).length)
        let queryRange = (name as NSString).range(
            of: query,
            options: [.caseInsensitive, .diacriticInsensitive],
            range: nsRange
        )
        if queryRange.location != NSNotFound {
            result.addAttributes(
                [
                    .foregroundColor: OneZipTheme.nsAccent,
                    .font: NSFont.systemFont(ofSize: 12, weight: .semibold)
                ],
                range: queryRange
            )
        }
        return result
    }
}
