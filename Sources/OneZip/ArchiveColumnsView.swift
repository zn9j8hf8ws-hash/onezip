import AppKit
import OneZipCore
import QuartzCore
import SwiftUI

extension Notification.Name {
    static let oneZipColumnsArrowKey = Notification.Name("oneZipColumnsArrowKey")
}

struct ArchiveColumnsView: NSViewRepresentable {
    @ObservedObject var model: AppModel

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeNSView(context: Context) -> ArchiveColumnsContainerView {
        let container = ArchiveColumnsContainerView()
        container.coordinator = context.coordinator
        context.coordinator.attach(container)
        return container
    }

    func updateNSView(_ view: ArchiveColumnsContainerView, context: Context) {
        context.coordinator.update(model: model)
    }

    static func dismantleNSView(
        _ nsView: ArchiveColumnsContainerView,
        coordinator: Coordinator
    ) {
        coordinator.detach()
        nsView.coordinator = nil
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private weak var model: AppModel?
        private weak var container: ArchiveColumnsContainerView?

        private var entries: [ArchiveEntry] = []
        private var children: [String: [ArchiveEntry]] = [:]
        private var directoryPaths: Set<String> = []
        private var archivePath: String?
        private var searchActive = false
        private var cachedSearchQuery: String?
        private var cachedSearchEntries: [ArchiveEntry] = []

        private var columnViews: [String: ArchiveColumnView] = [:]
        private var orderedColumns: [ArchiveColumnView] = []
        private var columnOwners: [ObjectIdentifier: ArchiveColumnView] = [:]

        private let promiseStore = ArchivePromiseStore()
        private var contextMenuController: ArchiveContextMenuController?
        private let inlineAnchorToken = UUID()
        private var arrowObserver: NSObjectProtocol?
        private var ignoreSelectionChanges = false
        private var lastScrollToken = UUID()
        private weak var dropTargetColumn: ArchiveColumnView?
        private var pendingJellyPath: String?
        private var dropTargetRow: Int?
        private weak var activeDragTableView: NSTableView?
        private var activeDragRowIndexes: IndexSet?

        private struct ColumnSpec {
            let key: String
            let path: String
            let entries: [ArchiveEntry]
            let isSearch: Bool
            let isLast: Bool
        }

        init(model: AppModel) {
            self.model = model
            self.contextMenuController = ArchiveContextMenuController(model: model)
            super.init()
            arrowObserver = NotificationCenter.default.addObserver(
                forName: .oneZipColumnsArrowKey,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                MainActor.assumeIsolated {
                    guard let self,
                          let keyCode = notification.userInfo?["keyCode"] as? UInt16
                    else { return }
                    self.handleArrowKey(keyCode)
                }
            }
        }

        deinit {
            if let arrowObserver {
                NotificationCenter.default.removeObserver(arrowObserver)
            }
        }

        func attach(_ container: ArchiveColumnsContainerView) {
            self.container = container
        }

        func detach() {
            columnViews.values.forEach { $0.removeFromSuperview() }
            columnViews.removeAll()
            orderedColumns.removeAll()
            columnOwners.removeAll()
            container = nil
        }

        func update(model: AppModel) {
            self.model = model
            if contextMenuController == nil {
                contextMenuController = ArchiveContextMenuController(model: model)
            }
            model.registerInlineAnchorProvider(inlineAnchorToken) { [weak self] kind in
                self?.inlineAnchor(for: kind)
            }
            guard let container else { return }

            let newArchivePath = model.archive?.url.standardizedFileURL.path
            let newSearchActive = model.searchActive
            let newEntries = model.archive?.entries ?? []
            let entriesChanged = newEntries != entries
            let dataChanged = entriesChanged
                || newSearchActive != searchActive
                || newArchivePath != archivePath

            if newArchivePath != archivePath {
                removeAllColumnViews()
            }
            archivePath = newArchivePath
            searchActive = newSearchActive
            entries = newEntries

            // 选择变化等普通刷新也会进入这里；只在归档内容变化时重新分组和排序，避免大目录反复全量计算。
            if entriesChanged || children.isEmpty && !entries.isEmpty {
                var grouped = Dictionary(grouping: entries, by: \.parentPath)
                for key in grouped.keys {
                    grouped[key]?.sort(by: Self.entrySort)
                }
                children = grouped
                directoryPaths = Set(entries.filter(\.isDirectory).map(\.path))
                cachedSearchQuery = nil
                cachedSearchEntries = []
            }

            let specs = buildSpecs(model: model)
            let oldKeys = orderedColumns.map(\.key)
            let newKeys = specs.map(\.key)
            let keysChanged = oldKeys != newKeys
            let shouldScrollToLast = keysChanged
                && (newKeys.last != oldKeys.last || newKeys.count > oldKeys.count)

            syncColumnViews(specs: specs, forceReload: dataChanged)
            syncSelectionAndAppearance(model: model)
            animatePendingJellyIfNeeded()

            if container.bounds.width > 0, container.bounds.height > 0 {
                layoutColumns(preserveScroll: true, scrollToLast: shouldScrollToLast)
            }
            scrollToSelectionIfNeeded(model: model)
        }

        private static func entrySort(_ left: ArchiveEntry, _ right: ArchiveEntry) -> Bool {
            if left.isDirectory != right.isDirectory { return left.isDirectory }
            return left.name.localizedStandardCompare(right.name) == .orderedAscending
        }

        private func buildSpecs(model: AppModel) -> [ColumnSpec] {
            if model.searchActive {
                let filtered: [ArchiveEntry]
                if cachedSearchQuery == model.searchText {
                    filtered = cachedSearchEntries
                } else {
                    let query = model.searchText.folding(
                        options: [.caseInsensitive, .diacriticInsensitive],
                        locale: .current
                    )
                    let computed = entries.filter {
                        $0.path.folding(
                            options: [.caseInsensitive, .diacriticInsensitive],
                            locale: .current
                        ).contains(query)
                    }.sorted(by: Self.entrySort)
                    cachedSearchQuery = model.searchText
                    cachedSearchEntries = computed
                    filtered = computed
                }
                return [
                    ColumnSpec(
                        key: "search",
                        path: "",
                        entries: filtered,
                        isSearch: true,
                        isLast: true
                    )
                ]
            }

            var prefixes = [""]
            if !model.currentPath.isEmpty {
                var accumulated = ""
                for component in model.currentPath.split(
                    separator: "/",
                    omittingEmptySubsequences: true
                ) {
                    let piece = String(component)
                    accumulated = accumulated.isEmpty
                        ? piece
                        : accumulated + "/" + piece
                    guard directoryPaths.contains(accumulated) else { break }
                    prefixes.append(accumulated)
                }
            }

            return prefixes.enumerated().map { index, prefix in
                ColumnSpec(
                    key: prefix.isEmpty ? "dir:" : "dir:" + prefix,
                    path: prefix,
                    entries: children[prefix, default: []],
                    isSearch: false,
                    isLast: index == prefixes.count - 1
                )
            }
        }

        private func removeAllColumnViews() {
            ignoreSelectionChanges = true
            for column in columnViews.values {
                columnOwners.removeValue(forKey: ObjectIdentifier(column.tableView))
                column.removeFromSuperview()
            }
            columnViews.removeAll()
            orderedColumns.removeAll()
            ignoreSelectionChanges = false
        }

        private func syncColumnViews(specs: [ColumnSpec], forceReload: Bool) {
            ignoreSelectionChanges = true
            defer { ignoreSelectionChanges = false }

            let newKeySet = Set(specs.map(\.key))
            for (key, column) in columnViews where !newKeySet.contains(key) {
                columnOwners.removeValue(forKey: ObjectIdentifier(column.tableView))
                column.removeFromSuperview()
                columnViews.removeValue(forKey: key)
            }

            guard let container else { return }
            var ordered: [ArchiveColumnView] = []
            for (index, spec) in specs.enumerated() {
                let column: ArchiveColumnView
                let isNew: Bool
                if let existing = columnViews[spec.key] {
                    column = existing
                    isNew = false
                } else {
                    column = ArchiveColumnView(key: spec.key)
                    column.tableView.dataSource = self
                    column.tableView.delegate = self
                    column.tableView.columnKey = spec.key
                    column.onScroll = { [weak self] in
                        self?.scrollPositionChanged()
                    }
                    let table = column.tableView
                    table.onDoubleClickRow = { [weak self, weak column] row in
                        guard let self, let column else { return }
                        self.openRow(row, in: column)
                    }
                    table.onDragEnded = { [weak self] operation in
                        self?.dragEnded(operation)
                    }
                    table.onDragExit = { [weak self] in
                        self?.clearDropPreview()
                    }
                    table.onContextMenu = { [weak self, weak column] row, event in
                        guard let self, let column else { return }
                        self.contextMenu(row: row, in: column, event: event)
                    }
                    columnViews[spec.key] = column
                    columnOwners[ObjectIdentifier(table)] = column
                    container.documentView.addSubview(column)
                    isNew = true
                }

                let placeholder: String?
                if spec.isSearch {
                    placeholder = spec.entries.isEmpty
                        ? NSLocalizedString("没有匹配的文件", comment: "")
                        : nil
                } else if spec.isLast && spec.entries.isEmpty {
                    placeholder = NSLocalizedString("空文件夹", comment: "")
                } else {
                    placeholder = nil
                }

                let entriesChanged = isNew
                    || forceReload
                    || column.entries != spec.entries
                    || column.placeholderText != placeholder
                    || column.isSearch != spec.isSearch

                column.columnIndex = index
                column.columnPath = spec.path
                column.isSearch = spec.isSearch
                column.isLast = spec.isLast
                column.showsSeparator = index < specs.count - 1
                column.entries = spec.entries
                column.placeholderText = placeholder
                column.hasPlaceholder = placeholder != nil

                if entriesChanged {
                    column.tableView.reloadData()
                    column.placeholderLabel.stringValue = placeholder ?? ""
                    column.placeholderLabel.isHidden = placeholder == nil
                    column.scrollView.isHidden = placeholder != nil
                    column.needsLayout = true
                }
                ordered.append(column)
            }
            orderedColumns = ordered
        }

        // MARK: - Layout & scroll

        func layoutColumns(preserveScroll: Bool, scrollToLast: Bool) {
            guard let container else { return }
            if container.scrollView.frame != container.bounds {
                container.scrollView.frame = container.bounds
            }
            let viewportWidth = container.bounds.width
            let viewportHeight = container.bounds.height
            guard viewportWidth > 0, viewportHeight > 0 else { return }

            let count = orderedColumns.count
            let columnWidth = max(200, viewportWidth / CGFloat(max(count, 5)))
            let oldX = container.scrollView.contentView.bounds.origin.x
            var x: CGFloat = 0
            for column in orderedColumns {
                column.applyLayout(
                    frame: NSRect(x: x, y: 0, width: columnWidth, height: viewportHeight)
                )
                x += columnWidth
            }
            let documentWidth = max(x, viewportWidth)
            let documentFrame = NSRect(
                x: 0,
                y: 0,
                width: documentWidth,
                height: viewportHeight
            )
            if container.documentView.frame != documentFrame {
                container.documentView.frame = documentFrame
            }

            let clip = container.scrollView.contentView
            let maxX = max(0, documentWidth - clip.bounds.width)
            let targetX: CGFloat
            if scrollToLast {
                targetX = maxX
            } else if preserveScroll {
                targetX = min(max(0, oldX), maxX)
            } else {
                targetX = 0
            }
            if abs(clip.bounds.origin.x - targetX) > 0.5 || abs(clip.bounds.origin.y) > 0.5 {
                clip.scroll(to: NSPoint(x: targetX, y: 0))
                container.scrollView.reflectScrolledClipView(clip)
            }
        }

        func scrollPositionChanged() {
            guard let model, let container else { return }
            let outer = container.scrollView.contentView.bounds.origin
            let lastY = orderedColumns.last?.scrollView.contentView.bounds.origin.y ?? 0
            model.currentScrollPoint = NSPoint(x: outer.x, y: lastY)
        }

        func windowFocusChanged() {
            refreshAppearance()
        }

        private func scrollToSelectionIfNeeded(model: AppModel) {
            guard lastScrollToken != model.scrollRequestToken else { return }
            lastScrollToken = model.scrollRequestToken
            guard let container else { return }

            if model.restoredScrollPoint != .zero {
                let clip = container.scrollView.contentView
                let maxX = max(0, container.documentView.frame.width - clip.bounds.width)
                let x = min(max(0, model.restoredScrollPoint.x), maxX)
                clip.scroll(to: NSPoint(x: x, y: 0))
                container.scrollView.reflectScrolledClipView(clip)
                if let last = orderedColumns.last {
                    let columnClip = last.scrollView.contentView
                    let maxY = max(0, last.tableView.frame.height - columnClip.bounds.height)
                    let y = min(max(0, model.restoredScrollPoint.y), maxY)
                    columnClip.scroll(to: NSPoint(x: 0, y: y))
                    last.scrollView.reflectScrolledClipView(columnClip)
                }
                model.currentScrollPoint = model.restoredScrollPoint
            } else {
                scrollSelectionIntoView()
            }
        }

        private func scrollSelectionIntoView() {
            guard let model, let container else { return }
            for column in orderedColumns {
                guard let row = column.entries.firstIndex(where: {
                    model.selection.contains($0.id)
                }) else { continue }
                column.tableView.scrollRowToVisible(row)
                let outer = container.scrollView
                let clip = outer.contentView
                let visible = clip.bounds
                let frame = column.frame
                if frame.minX < visible.minX {
                    clip.scroll(to: NSPoint(x: max(0, frame.minX), y: 0))
                    outer.reflectScrolledClipView(clip)
                } else if frame.maxX > visible.maxX {
                    let maxX = max(0, container.documentView.frame.width - visible.width)
                    let x = min(maxX, frame.maxX - visible.width)
                    clip.scroll(to: NSPoint(x: max(0, x), y: 0))
                    outer.reflectScrolledClipView(clip)
                }
                return
            }
        }

        // MARK: - Selection & appearance

        private func syncSelectionAndAppearance(model: AppModel) {
            ignoreSelectionChanges = true
            for column in orderedColumns {
                let selectedRows = IndexSet(
                    column.entries.enumerated().compactMap { index, entry in
                        model.selection.contains(entry.id) ? index : nil
                    }
                )
                if column.tableView.selectedRowIndexes != selectedRows {
                    column.tableView.selectRowIndexes(
                        selectedRows,
                        byExtendingSelection: false
                    )
                }
            }
            ignoreSelectionChanges = false
            refreshAppearance()
        }

        private func refreshAppearance() {
            guard let model else { return }
            let selection = model.selection
            let currentPath = model.currentPath
            let isKeyWindow = container?.window?.isKeyWindow ?? true
            for column in orderedColumns {
                column.refreshAppearance(
                    selection: selection,
                    currentPath: currentPath,
                    isKeyWindow: isKeyWindow
                )
            }
        }

        nonisolated static func isPathRow(path: String, currentPath: String) -> Bool {
            guard !path.isEmpty, !currentPath.isEmpty else { return false }
            return currentPath == path || currentPath.hasPrefix(path + "/")
        }

        private func applySelection(from table: ArchiveColumnTableView) {
            guard !ignoreSelectionChanges,
                  let model,
                  let column = columnOwner(for: table)
            else { return }

            let selectedEntries = table.selectedRowIndexes.compactMap { index in
                column.entries.indices.contains(index) ? column.entries[index] : nil
            }
            let clickedRow = table.lastClickedRow
            let clickedEntry = column.entries.indices.contains(clickedRow)
                ? column.entries[clickedRow]
                : nil

            if selectedEntries.isEmpty {
                model.selection = []
                model.noteSelectionInteraction(anchor: nil)
                if let clicked = clickedEntry,
                   clicked.isDirectory,
                   model.currentPath == clicked.path {
                    model.currentPath = column.columnPath
                }
                return
            }

            let selectedPaths = Set(selectedEntries.map(\.path))
            if column.isSearch {
                model.selection = selectedPaths
                model.noteSelectionInteraction(
                    anchor: clickedEntry?.id ?? selectedEntries.last?.id
                )
                return
            }

            if !column.isLast {
                model.selection = selectedPaths
                model.noteSelectionInteraction(
                    anchor: clickedEntry?.id ?? selectedEntries.last?.id
                )
                if selectedEntries.count == 1,
                   let clicked = clickedEntry,
                   clicked.isDirectory {
                    model.currentPath = clicked.path
                }
                return
            }

            model.selection = selectedPaths
            if let clicked = clickedEntry {
                model.noteSelectionInteraction(anchor: clicked.id)
                if clicked.isDirectory && selectedPaths.contains(clicked.path) {
                    model.currentPath = clicked.path
                } else {
                    model.currentPath = column.columnPath
                }
            } else {
                model.noteSelectionInteraction(anchor: selectedEntries.last?.id)
                model.currentPath = column.columnPath
            }
        }

        private func columnOwner(for table: NSTableView) -> ArchiveColumnView? {
            columnOwners[ObjectIdentifier(table)]
        }

        // MARK: - Row actions

        private func openRow(_ row: Int, in column: ArchiveColumnView) {
            guard let model, column.entries.indices.contains(row) else { return }
            model.enter(column.entries[row])
        }

        private func dragEnded(_ operation: NSDragOperation) {
            activeDragTableView = nil
            activeDragRowIndexes = nil
            clearDropPreview()
            guard let model else { return }
            if operation.contains(.delete) {
                model.deleteSelectedEntries()
            } else if operation.isEmpty {
                model.cancelPendingDragPreparations()
            }
            model.endInternalDrag()
        }

        private func inlineAnchor(for kind: InlineEditKind) -> InlineEditAnchor? {
            guard let container,
                  let window = container.window,
                  window === NSApp.keyWindow || (NSApp.keyWindow == nil && window.isMainWindow) else { return nil }
            switch kind {
            case .rename:
                guard let model,
                      model.selectedEntries.count == 1,
                      let entry = model.selectedEntries.first else { return nil }
                let column = orderedColumns.first(where: { $0.columnPath == entry.parentPath })
                    ?? orderedColumns.first(where: { $0.entries.contains(where: { $0.id == entry.id }) })
                guard let column,
                      let row = column.entries.firstIndex(where: { $0.id == entry.id }),
                      let clipView = column.scrollView.contentView as NSView? else { return nil }
                if let cell = column.tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ArchiveColumnCellView {
                    let rect = clipView.convert(cell.nameLabelRect(in: column.tableView), from: column.tableView)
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
                let rowRect = column.tableView.rect(ofRow: row)
                let fallback = NSRect(
                    x: rowRect.minX + 28,
                    y: rowRect.midY - 11,
                    width: max(100, min(rowRect.width - 40, 230)),
                    height: 22
                )
                return InlineEditAnchor(
                    hostView: clipView,
                    fieldRect: clipView.convert(fallback, from: column.tableView),
                    iconRect: nil,
                    alignment: .left,
                    fontSize: 13,
                    textColor: .labelColor,
                    prepare: nil
                )
            case .newFolder:
                guard let column = orderedColumns.last(where: { $0.isLast && !$0.isSearch })
                    ?? orderedColumns.last else { return nil }
                let clipView = column.scrollView.contentView
                // 在表格里真正追加一行占位行，输入框就落在末尾新行上，不再悬浮盖住已有项目。
                column.setNewFolderPlaceholder(true)
                let table = column.tableView
                table.layoutSubtreeIfNeeded()
                let row = column.entries.count
                table.scrollRowToVisible(row)
                table.layoutSubtreeIfNeeded()
                let rowRect = table.rect(ofRow: row)
                let iconLocal = NSRect(x: 12, y: rowRect.midY - 9, width: 18, height: 18)
                let fieldLocal = NSRect(
                    x: iconLocal.maxX + 8,
                    y: rowRect.midY - 11,
                    width: max(140, min(rowRect.width - 50, 280)),
                    height: 22
                )
                let prepare: () -> (() -> Void) = { [weak column] in
                    return { [weak column] in column?.setNewFolderPlaceholder(false) }
                }
                return InlineEditAnchor(
                    hostView: clipView,
                    fieldRect: clipView.convert(fieldLocal, from: table),
                    iconRect: clipView.convert(iconLocal, from: table),
                    alignment: .left,
                    fontSize: 13,
                    textColor: .labelColor,
                    prepare: prepare
                )
            }
        }

        private func contextMenu(row: Int?, in column: ArchiveColumnView, event: NSEvent) {
            guard let model else { return }
            guard let row, column.entries.indices.contains(row) else {
                model.selection = []
                contextMenuController?.present(
                    for: nil,
                    columnPath: column.isSearch ? nil : column.columnPath,
                    at: event,
                    in: column.tableView
                )
                return
            }
            let entry = column.entries[row]
            if !model.selection.contains(entry.id) {
                model.selection = [entry.id]
            }
            contextMenuController?.present(for: entry, at: event, in: column.tableView)
        }

        private func handleArrowKey(_ keyCode: UInt16) {
            guard let model, !model.searchActive, model.archive != nil else { return }
            if keyCode == 124 {
                // → 进入文件夹
                guard let folder = model.visibleEntries.first(where: {
                    model.selection.contains($0.id) && $0.isDirectory
                }) ?? model.selectedEntries.first(where: \.isDirectory) else { return }
                model.selection = [folder.id]
                model.currentPath = folder.path
            } else if keyCode == 123 {
                // ← 返回上级，并在上一级选中当前文件夹
                let oldPath = model.currentPath
                guard !oldPath.isEmpty else { return }
                let parentPath = (oldPath as NSString).deletingLastPathComponent
                model.navigate(to: parentPath)
                if !parentPath.isEmpty,
                   let folder = model.archive?.entries.first(where: {
                       $0.path == parentPath && $0.isDirectory
                   }) {
                    model.selection = [folder.id]
                    model.noteSelectionInteraction(anchor: folder.id)
                }
                model.requestScrollToSelection()
            }
        }

        // MARK: - NSTableViewDataSource

        func numberOfRows(in tableView: NSTableView) -> Int {
            guard let column = columnOwner(for: tableView) else { return 0 }
            return column.entries.count + (column.hasNewFolderPlaceholder ? 1 : 0)
        }

        func tableView(
            _ tableView: NSTableView,
            pasteboardWriterForRow row: Int
        ) -> NSPasteboardWriting? {
            guard let model,
                  let archive = model.archive,
                  let column = columnOwner(for: tableView),
                  column.entries.indices.contains(row)
            else { return nil }
            return archiveDragWriter(
                for: column.entries[row],
                archive: archive,
                model: model,
                promiseStore: promiseStore
            )
        }

        // MARK: - NSTableViewDelegate

        func tableView(
            _ tableView: NSTableView,
            viewFor tableColumn: NSTableColumn?,
            row: Int
        ) -> NSView? {
            guard let model, let column = columnOwner(for: tableView) else { return nil }
            if row >= column.entries.count {
                let id = NSUserInterfaceItemIdentifier("ArchiveColumnPlaceholderCell")
                if let reused = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView {
                    return reused
                }
                let cell = NSTableCellView()
                cell.identifier = id
                return cell
            }
            guard column.entries.indices.contains(row) else { return nil }
            let identifier = NSUserInterfaceItemIdentifier("ArchiveColumnCell")
            let cell: ArchiveColumnCellView
            if let reused = tableView.makeView(withIdentifier: identifier, owner: nil)
                as? ArchiveColumnCellView {
                cell = reused
            } else {
                cell = ArchiveColumnCellView(frame: .zero)
                cell.identifier = identifier
            }
            let entry = column.entries[row]
            let isSelected = model.selection.contains(entry.id)
            let isPathRow = !column.isSearch
                && entry.isDirectory
                && !isSelected
                && Self.isPathRow(path: entry.path, currentPath: model.currentPath)
            let displayName = column.isSearch ? entry.displayPath : entry.displayName
            cell.configure(
                entry: entry,
                displayName: displayName,
                isSelected: isSelected,
                isPathRow: isPathRow,
                isKeyWindow: tableView.window?.isKeyWindow ?? true,
                model: model
            )
            return cell
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            ArchiveColumnRowView()
        }

        func tableView(
            _ tableView: NSTableView,
            didAdd rowView: NSTableRowView,
            forRow row: Int
        ) {
            guard let model,
                  let column = columnOwner(for: tableView),
                  column.entries.indices.contains(row),
                  let rowView = rowView as? ArchiveColumnRowView
            else { return }
            let entry = column.entries[row]
            let isSelected = model.selection.contains(entry.id)
            rowView.isSelectedRow = isSelected
            rowView.isPathRow = !column.isSearch
                && entry.isDirectory
                && !isSelected
                && Self.isPathRow(path: entry.path, currentPath: model.currentPath)
            rowView.isDropTargetRow = column.dropTargetRow == row
            rowView.needsDisplay = true
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !ignoreSelectionChanges,
                  let table = notification.object as? ArchiveColumnTableView
            else { return }
            if table === activeDragTableView,
               let dragRows = activeDragRowIndexes,
               table.selectedRowIndexes != dragRows,
               model?.activeInternalDrag != nil {
                ignoreSelectionChanges = true
                table.selectRowIndexes(dragRows, byExtendingSelection: false)
                ignoreSelectionChanges = false
                if let model, let column = columnOwner(for: table) {
                    let paths = dragRows.compactMap { row in
                        column.entries.indices.contains(row) ? column.entries[row].path : nil
                    }
                    if !paths.isEmpty {
                        model.selection = Set(paths)
                    }
                }
                return
            }
            applySelection(from: table)
        }

        func tableView(
            _ tableView: NSTableView,
            validateDrop info: NSDraggingInfo,
            proposedRow row: Int,
            proposedDropOperation dropOperation: NSTableView.DropOperation
        ) -> NSDragOperation {
            guard let model,
                  let archive = model.archive,
                  let column = columnOwner(for: tableView),
                  !column.isSearch,
                  model.canEditCurrentArchive,
                  let payload = ArchiveDragPasteboard.payload(
                      from: info.draggingPasteboard
                  ) ?? model.activeInternalDrag
            else {
                clearDropPreview()
                return []
            }
            let sameArchive = payload.archivePath == archive.url.standardizedFileURL.path
            if !sameArchive,
               ArchiveDragPasteboard.fileURLs(
                   from: info.draggingPasteboard
               ).isEmpty {
                clearDropPreview()
                return []
            }

            let targetRow: Int?
            if column.entries.indices.contains(row), column.entries[row].isDirectory {
                tableView.setDropRow(row, dropOperation: .on)
                targetRow = row
            } else {
                tableView.setDropRow(-1, dropOperation: .on)
                targetRow = nil
            }
            let isCopy = sameArchive
                ? NSEvent.modifierFlags.contains(.option)
                : true
            updateDropPreview(
                column: column,
                row: targetRow,
                isCopy: isCopy,
                windowPoint: info.draggingLocation
            )
            return isCopy ? .copy : .move
        }

        func tableView(
            _ tableView: NSTableView,
            draggingSession session: NSDraggingSession,
            willBeginAt screenPoint: NSPoint,
            forRowIndexes rowIndexes: IndexSet
        ) {
            (tableView as? ArchiveColumnTableView)?.noteDragSessionBegan()
            guard let model,
                  let archive = model.archive,
                  let column = columnOwner(for: tableView)
            else { return }
            let rows = rowIndexes.compactMap { index -> ArchiveEntry? in
                column.entries.indices.contains(index) ? column.entries[index] : nil
            }
            guard !rows.isEmpty else { return }
            let paths = rows.map(\.path)
            if model.selection != Set(paths) {
                model.selection = Set(paths)
                model.noteSelectionInteraction(anchor: paths.first)
            }
            model.beginInternalDrag(archive: archive, paths: paths)
            activeDragTableView = tableView
            activeDragRowIndexes = rowIndexes
            tableView.selectRowIndexes(rowIndexes, byExtendingSelection: false)
            ArchiveDragPasteboard.mark(
                session.draggingPasteboard,
                payload: model.activeInternalDrag
            )
            if let firstRow = rowIndexes.first, column.entries.indices.contains(firstRow) {
                let firstEntry = column.entries[firstRow]
                let cell = tableView.view(atColumn: 0, row: firstRow, makeIfNecessary: false)
                    as? ArchiveColumnCellView
                let icon = cell?.dragIconImage()
                    ?? FileIconCache.constrainedIcon(for: firstEntry.fileExtension, maxDimension: 22)
                let card = ArchiveColumnDragCard.image(
                    icon: icon,
                    name: firstEntry.displayName,
                    count: rows.count
                )
                applyDragImage(card, to: session, in: tableView)
            }
        }

        func tableView(
            _ tableView: NSTableView,
            acceptDrop info: NSDraggingInfo,
            row: Int,
            dropOperation: NSTableView.DropOperation
        ) -> Bool {
            guard let model,
                  let archive = model.archive,
                  let column = columnOwner(for: tableView),
                  !column.isSearch,
                  let payload = ArchiveDragPasteboard.payload(
                      from: info.draggingPasteboard
                  ) ?? model.activeInternalDrag
            else { return false }

            let destinationPath: String
            let droppedOnFolder: Bool
            if dropOperation == .on,
               column.entries.indices.contains(row),
               column.entries[row].isDirectory {
                destinationPath = column.entries[row].path
                droppedOnFolder = true
            } else {
                destinationPath = column.columnPath
                droppedOnFolder = false
            }
            let destinationVisible = destinationPath.isEmpty
                || model.currentPath == destinationPath
                || model.currentPath.hasPrefix(destinationPath + "/")
            activeDragTableView = nil
            activeDragRowIndexes = nil
            clearDropPreview()
            if payload.archivePath != archive.url.standardizedFileURL.path {
                let urls = ArchiveDragPasteboard.fileURLs(
                    from: info.draggingPasteboard
                )
                guard !urls.isEmpty else { return false }
                OneZipDiagnostics.log(
                    "drag",
                    "columns cross-archive acceptDrop count=\(urls.count)"
                )
                model.handleExternalDrop(urls, to: destinationPath)
                return true
            }
            model.transferArchiveEntries(
                payload.entryPaths,
                to: destinationPath,
                copy: NSEvent.modifierFlags.contains(.option),
                archive: archive,
                selectTransferredEntries: destinationVisible,
                onSuccess: { [weak self] in
                    guard droppedOnFolder else { return }
                    self?.scheduleJelly(for: destinationPath)
                }
            )
            return true
        }

        private func scheduleJelly(for path: String) {
            pendingJellyPath = path
            DispatchQueue.main.async { [weak self] in
                self?.animatePendingJellyIfNeeded()
            }
        }

        private func animatePendingJellyIfNeeded() {
            guard let pendingJellyPath else { return }
            let parentPath: String
            if let slash = pendingJellyPath.lastIndex(of: "/") {
                parentPath = String(pendingJellyPath[..<slash])
            } else {
                parentPath = ""
            }
            guard let column = orderedColumns.first(where: {
                !$0.isSearch && $0.columnPath == parentPath
            }),
                  let index = column.entries.firstIndex(where: {
                      $0.path == pendingJellyPath && $0.isDirectory
                  }),
                  let rowView = column.tableView.rowView(
                      atRow: index,
                      makeIfNecessary: false
                  ) as? ArchiveColumnRowView else { return }
            self.pendingJellyPath = nil
            rowView.animateJelly()
        }

        // MARK: - Drop feedback

        private func dropDestinationName(column: ArchiveColumnView, row: Int?) -> String {
            if let row, column.entries.indices.contains(row) {
                return column.entries[row].displayName
            }
            let path = column.columnPath
            guard let last = path.split(separator: "/").last else { return "根目录" }
            return ArchiveNameSanitizer.display(String(last))
        }

        private func updateDropPreview(
            column: ArchiveColumnView?,
            row: Int?,
            isCopy: Bool,
            windowPoint: NSPoint
        ) {
            if dropTargetColumn !== column {
                dropTargetColumn?.setDropTarget(row: nil, columnHighlight: false)
                dropTargetColumn = column
            }
            if let column {
                column.setDropTarget(row: row, columnHighlight: row == nil)
            }
            dropTargetRow = row
            guard let column else {
                container?.hideDropHint()
                container?.stopDragAutoScroll()
                return
            }
            let folderName = dropDestinationName(column: column, row: row)
            let text = L(isCopy ? "复制到「\(folderName)」" : "移入「\(folderName)」")
            container?.showDropHint(text: text, atWindowPoint: windowPoint)
            container?.updateDragAutoScroll(windowPoint: windowPoint)
        }

        private func clearDropPreview() {
            dropTargetColumn?.setDropTarget(row: nil, columnHighlight: false)
            dropTargetColumn = nil
            dropTargetRow = nil
            container?.hideDropHint()
            container?.stopDragAutoScroll()
        }

        func refreshDropPreviewAfterAutoScroll(windowPoint: NSPoint) {
            guard let container,
                  let model,
                  let archive = model.archive,
                  model.canEditCurrentArchive,
                  let payload = model.activeInternalDrag,
                  payload.archivePath == archive.url.standardizedFileURL.path,
                  let (column, row) = container.dropTarget(atWindowPoint: windowPoint),
                  !column.isSearch
            else { return }
            let folderRow: Int? = column.entries.indices.contains(row)
                && column.entries[row].isDirectory ? row : nil
            updateDropPreview(
                column: column,
                row: folderRow,
                isCopy: NSEvent.modifierFlags.contains(.option),
                windowPoint: windowPoint
            )
        }

        private func applyDragImage(
            _ image: NSImage,
            to session: NSDraggingSession,
            in tableView: NSTableView
        ) {
            let clear = NSImage(size: NSSize(width: 1, height: 1))
            session.enumerateDraggingItems(
                options: [],
                for: tableView,
                classes: [NSPasteboardItem.self, NSURL.self],
                searchOptions: [:]
            ) { item, index, _ in
                if index == 0 {
                    let current = item.draggingFrame
                    let frame = NSRect(
                        x: current.midX - image.size.width / 2,
                        y: current.midY - image.size.height / 2,
                        width: image.size.width,
                        height: image.size.height
                    )
                    item.setDraggingFrame(frame, contents: image)
                } else {
                    item.setDraggingFrame(
                        NSRect(x: 0, y: 0, width: 1, height: 1),
                        contents: clear
                    )
                }
            }
        }
    }
}

@MainActor
final class ArchiveColumnsContainerView: NSView {
    weak var coordinator: ArchiveColumnsView.Coordinator?
    let scrollView = NSScrollView()
    let documentView = ArchiveColumnsDocumentView()

    private let dropHintView = ArchiveDropHintView()
    private var dragAutoScrollTimer: Timer?
    private var dragAutoScrollWindowPoint: NSPoint?

    private var clipObserver: NSObjectProtocol?
    private var windowObservers: [NSObjectProtocol] = []
    private var isLayingOut = false

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        scrollView.hasHorizontalScroller = true
        scrollView.hasVerticalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.borderType = .noBorder
        scrollView.horizontalScrollElasticity = .automatic
        scrollView.verticalScrollElasticity = .none
        scrollView.contentView.drawsBackground = false
        scrollView.documentView = documentView
        addSubview(scrollView)

        dropHintView.isHidden = true
        addSubview(dropHintView)

        let clip = scrollView.contentView
        clip.postsBoundsChangedNotifications = true
        clipObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: clip,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.coordinator?.scrollPositionChanged()
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let clipObserver {
            NotificationCenter.default.removeObserver(clipObserver)
        }
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    override func layout() {
        super.layout()
        guard !isLayingOut else { return }
        isLayingOut = true
        scrollView.frame = bounds
        coordinator?.layoutColumns(preserveScroll: true, scrollToLast: false)
        isLayingOut = false
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        installWindowObservers()
        coordinator?.windowFocusChanged()
    }

    // MARK: - Drop feedback

    func showDropHint(text: String, atWindowPoint windowPoint: NSPoint) {
        let size = ArchiveDropHintView.size(for: text)
        let local = convert(windowPoint, from: nil)
        var x = local.x + 14
        var y = local.y + 16
        if x + size.width > bounds.maxX - 6 {
            x = local.x - 14 - size.width
        }
        if y + size.height > bounds.maxY - 6 {
            y = local.y - 16 - size.height
        }
        x = min(max(6, x), max(6, bounds.width - size.width - 6))
        y = min(max(6, y), max(6, bounds.height - size.height - 6))
        dropHintView.update(text: text, frame: NSRect(origin: NSPoint(x: x, y: y), size: size))
        dropHintView.isHidden = false
    }

    func hideDropHint() {
        dropHintView.isHidden = true
    }

    func dropTarget(atWindowPoint windowPoint: NSPoint) -> (ArchiveColumnView, Int)? {
        let local = convert(windowPoint, from: nil)
        guard bounds.contains(local) else { return nil }
        for case let column as ArchiveColumnView in documentView.subviews.reversed() {
            guard !column.isHidden else { continue }
            let frameInContainer = column.convert(column.bounds, to: self)
            guard frameInContainer.contains(local) else { continue }
            let tablePoint = column.tableView.convert(windowPoint, from: nil)
            return (column, column.tableView.row(at: tablePoint))
        }
        return nil
    }

    func updateDragAutoScroll(windowPoint: NSPoint) {
        dragAutoScrollWindowPoint = windowPoint
        guard dragAutoScrollDelta(forWindowPoint: windowPoint) != 0 else {
            stopDragAutoScroll()
            return
        }
        guard dragAutoScrollTimer == nil else { return }
        let timer = Timer(timeInterval: 0.035, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.dragAutoScrollStep()
            }
        }
        dragAutoScrollTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stopDragAutoScroll() {
        dragAutoScrollTimer?.invalidate()
        dragAutoScrollTimer = nil
        dragAutoScrollWindowPoint = nil
    }

    private func dragAutoScrollDelta(forWindowPoint windowPoint: NSPoint) -> CGFloat {
        let local = convert(windowPoint, from: nil)
        guard bounds.contains(local) else { return 0 }
        let threshold: CGFloat = 32
        if local.x < threshold {
            return -max(3, min(16, (threshold - local.x) * 0.5))
        }
        if local.x > bounds.width - threshold {
            return max(3, min(16, (local.x - (bounds.width - threshold)) * 0.5))
        }
        return 0
    }

    private func dragAutoScrollStep() {
        guard let windowPoint = dragAutoScrollWindowPoint else {
            stopDragAutoScroll()
            return
        }
        let delta = dragAutoScrollDelta(forWindowPoint: windowPoint)
        guard delta != 0 else {
            stopDragAutoScroll()
            return
        }
        let clip = scrollView.contentView
        let visible = clip.bounds
        let maxX = max(0, documentView.frame.width - visible.width)
        let targetX = min(max(visible.origin.x + delta, 0), maxX)
        guard abs(targetX - visible.origin.x) > 0.2 else {
            stopDragAutoScroll()
            return
        }
        clip.scroll(to: NSPoint(x: targetX, y: visible.origin.y))
        scrollView.reflectScrolledClipView(clip)
        coordinator?.refreshDropPreviewAfterAutoScroll(windowPoint: windowPoint)
    }

    private func installWindowObservers() {
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
        windowObservers.removeAll()
        guard let window else { return }
        let center = NotificationCenter.default
        windowObservers.append(
            center.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.coordinator?.windowFocusChanged()
                }
            }
        )
        windowObservers.append(
            center.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.coordinator?.windowFocusChanged()
                }
            }
        )
    }
}

final class ArchiveColumnsDocumentView: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
}

@MainActor
final class ArchiveColumnView: NSView {
    let key: String
    let scrollView = NSScrollView()
    let tableView = ArchiveColumnTableView()
    let placeholderLabel = NSTextField(labelWithString: "")

    var columnPath = ""
    var columnIndex = 0
    var entries: [ArchiveEntry] = []
    var isSearch = false
    var isLast = true
    var showsSeparator = false {
        didSet {
            if oldValue != showsSeparator {
                needsDisplay = true
            }
        }
    }
    var placeholderText: String?
    var hasPlaceholder = false
    var hasNewFolderPlaceholder = false
    var onScroll: (() -> Void)?
    private(set) var dropTargetRow: Int?

    private let dropOverlay = ArchiveColumnDropOverlayView()
    private var scrollObserver: NSObjectProtocol?
    private let padding: CGFloat = 8
    private let rowHeight: CGFloat = 34
    private let rowSpacing: CGFloat = 2

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    init(key: String) {
        self.key = key
        super.init(frame: .zero)

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.borderType = .noBorder
        scrollView.contentView.drawsBackground = false

        tableView.headerView = nil
        tableView.rowHeight = rowHeight
        tableView.intercellSpacing = NSSize(width: 0, height: rowSpacing)
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.allowsColumnReordering = false
        tableView.allowsColumnResizing = false
        tableView.allowsColumnSelection = false
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        tableView.gridStyleMask = []
        tableView.draggingDestinationFeedbackStyle = .none
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.style = .plain
        tableView.focusRingType = .none
        tableView.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        tableView.setDraggingSourceOperationMask([.copy, .delete], forLocal: false)
        tableView.registerForDraggedTypes([ArchiveDragPasteboard.type])

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ColumnItem"))
        column.resizingMask = []
        tableView.addTableColumn(column)
        scrollView.documentView = tableView
        addSubview(scrollView)

        placeholderLabel.font = .systemFont(ofSize: 13)
        placeholderLabel.textColor = .secondaryLabelColor
        placeholderLabel.alignment = .center
        placeholderLabel.drawsBackground = false
        placeholderLabel.isBordered = false
        placeholderLabel.isEditable = false
        placeholderLabel.isSelectable = false
        placeholderLabel.isHidden = true
        addSubview(placeholderLabel)

        dropOverlay.isHidden = true
        addSubview(dropOverlay)

        let clip = scrollView.contentView
        clip.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: clip,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.onScroll?()
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let scrollObserver {
            NotificationCenter.default.removeObserver(scrollObserver)
        }
    }

    func applyLayout(frame newFrame: NSRect) {
        if self.frame != newFrame {
            self.frame = newFrame
        }
        layoutContent()
    }

    override func layout() {
        super.layout()
        layoutContent()
    }

    private func layoutContent() {
        let width = bounds.width
        let height = bounds.height
        guard width > 0, height > 0 else { return }

        let innerWidth = max(0, width - padding * 2)
        let scrollFrame = NSRect(x: padding, y: 0, width: innerWidth, height: height)
        if scrollView.frame != scrollFrame {
            scrollView.frame = scrollFrame
        }

        let rowCount = entries.count + (hasNewFolderPlaceholder ? 1 : 0)
        let rowTotal = CGFloat(rowCount) * (rowHeight + rowSpacing)
        let contentHeight = max(height, rowTotal + 8)
        let tableFrame = NSRect(x: 0, y: 0, width: innerWidth, height: contentHeight)
        if tableView.frame != tableFrame {
            tableView.frame = tableFrame
        }
        if let tableColumn = tableView.tableColumns.first,
           abs(tableColumn.width - innerWidth) > 0.5 {
            tableColumn.width = innerWidth
        }

        placeholderLabel.sizeToFit()
        let labelSize = placeholderLabel.frame.size
        placeholderLabel.frame = NSRect(
            x: (width - labelSize.width) / 2,
            y: (height - labelSize.height) / 2,
            width: labelSize.width,
            height: labelSize.height
        )
        if dropOverlay.frame != bounds {
            dropOverlay.frame = bounds
        }

        if scrollView.contentView.bounds.origin.y > max(0, contentHeight - height) {
            let columnClip = scrollView.contentView
            columnClip.scroll(
                to: NSPoint(x: 0, y: max(0, contentHeight - height))
            )
            scrollView.reflectScrolledClipView(columnClip)
        }
    }

    func setNewFolderPlaceholder(_ on: Bool) {
        guard hasNewFolderPlaceholder != on else { return }
        hasNewFolderPlaceholder = on
        tableView.reloadData()
        needsLayout = true
        layoutSubtreeIfNeeded()
        layoutContent()
        if on {
            let row = entries.count
            tableView.scrollRowToVisible(row)
        }
    }

    func setDropTarget(row: Int?, columnHighlight: Bool) {
        if dropOverlay.isHidden == columnHighlight {
            dropOverlay.isHidden = !columnHighlight
            if columnHighlight {
                dropOverlay.needsDisplay = true
            }
        }
        guard dropTargetRow != row else { return }
        let previous = dropTargetRow
        dropTargetRow = row
        if let previous,
           let rowView = tableView.rowView(atRow: previous, makeIfNecessary: false)
            as? ArchiveColumnRowView {
            rowView.isDropTargetRow = false
        }
        if let row,
           let rowView = tableView.rowView(atRow: row, makeIfNecessary: false)
            as? ArchiveColumnRowView {
            rowView.isDropTargetRow = true
        }
    }

    func refreshAppearance(
        selection: Set<String>,
        currentPath: String,
        isKeyWindow: Bool
    ) {
        let count = tableView.numberOfRows
        guard count > 0 else { return }
        for row in 0..<min(count, entries.count) {
            let entry = entries[row]
            let isSelected = selection.contains(entry.id)
            let isPathRow = !isSearch
                && entry.isDirectory
                && !isSelected
                && ArchiveColumnsView.Coordinator.isPathRow(
                    path: entry.path,
                    currentPath: currentPath
                )
            if let rowView = tableView.rowView(atRow: row, makeIfNecessary: false)
                as? ArchiveColumnRowView {
                rowView.isSelectedRow = isSelected
                rowView.isPathRow = isPathRow
                rowView.needsDisplay = true
            }
            if let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false)
                as? ArchiveColumnCellView {
                cell.applyStyle(
                    isSelected: isSelected,
                    isPathRow: isPathRow,
                    isKeyWindow: isKeyWindow
                )
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard showsSeparator else { return }
        let color = NSColor(
            calibratedRed: 0xEE / 255.0,
            green: 0xEE / 255.0,
            blue: 0xF1 / 255.0,
            alpha: 1
        )
        color.setFill()
        NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill()
    }
}

@MainActor
final class ArchiveColumnTableView: NSTableView {
    var columnKey = ""
    var onDoubleClickRow: ((Int) -> Void)?
    var onDragEnded: ((NSDragOperation) -> Void)?
    var onDragExit: (() -> Void)?
    var onContextMenu: ((Int?, NSEvent) -> Void)?
    var lastClickedRow = -1
    private(set) var isDragSessionActive = false

    private var selectionOrigin: NSPoint?
    private var initialSelection = IndexSet()
    private let rubberBandView = ArchiveColumnRubberBandView()

    func noteDragSessionBegan() {
        isDragSessionActive = true
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: point)
        lastClickedRow = clickedRow

        if event.clickCount == 2, clickedRow >= 0 {
            onDoubleClickRow?(clickedRow)
            return
        }

        guard clickedRow == -1 else {
            window?.makeFirstResponder(self)
            super.mouseDown(with: event)
            return
        }

        window?.makeFirstResponder(self)
        selectionOrigin = point
        let extend = !event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .isDisjoint(with: [.command, .shift])
        initialSelection = extend ? selectedRowIndexes : IndexSet()
        if !extend {
            deselectAll(nil)
        }
        rubberBandView.frame = NSRect(origin: point, size: .zero)
        if rubberBandView.superview == nil {
            addSubview(rubberBandView)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin = selectionOrigin else {
            super.mouseDragged(with: event)
            return
        }
        let current = convert(event.locationInWindow, from: nil)
        let selectionRect = NSRect(
            x: min(origin.x, current.x),
            y: min(origin.y, current.y),
            width: abs(current.x - origin.x),
            height: abs(current.y - origin.y)
        )
        rubberBandView.frame = selectionRect

        let rowRange = rows(in: selectionRect)
        var selection = initialSelection
        if rowRange.location != NSNotFound, rowRange.length > 0 {
            selection.insert(
                integersIn: rowRange.location..<(rowRange.location + rowRange.length)
            )
        }
        selectRowIndexes(selection, byExtendingSelection: false)
        autoscroll(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        guard selectionOrigin != nil else {
            super.mouseUp(with: event)
            return
        }
        selectionOrigin = nil
        initialSelection = IndexSet()
        rubberBandView.removeFromSuperview()
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.numericPad, .function])
        if modifiers.isEmpty, event.keyCode == 123 || event.keyCode == 124 {
            NotificationCenter.default.post(
                name: .oneZipColumnsArrowKey,
                object: nil,
                userInfo: ["keyCode": event.keyCode]
            )
            return
        }
        super.keyDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: point)
        onContextMenu?(clickedRow >= 0 ? clickedRow : nil, event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: point)
        onContextMenu?(clickedRow >= 0 ? clickedRow : nil, event)
        return nil
    }

    override func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        isDragSessionActive = false
        super.draggingSession(session, endedAt: screenPoint, operation: operation)
        onDragEnded?(operation)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        super.draggingExited(sender)
        onDragExit?()
    }
}

private final class ArchiveColumnRubberBandView: NSView {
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

@MainActor
final class ArchiveColumnRowView: NSTableRowView {
    var isSelectedRow = false {
        didSet { if oldValue != isSelectedRow { needsDisplay = true } }
    }
    var isPathRow = false {
        didSet { if oldValue != isPathRow { needsDisplay = true } }
    }
    var isDropTargetRow = false {
        didSet { if oldValue != isDropTargetRow { needsDisplay = true } }
    }
    private var isHovered = false
    private var hoverTrackingArea: NSTrackingArea?

    private static let pathFill = NSColor(
        calibratedRed: 0xF1 / 255.0,
        green: 0xEE / 255.0,
        blue: 0xFC / 255.0,
        alpha: 1
    )
    private static let inactiveSelectionFill = NSColor(
        calibratedRed: 0xDC / 255.0,
        green: 0xD7 / 255.0,
        blue: 0xEC / 255.0,
        alpha: 1
    )
    private static let hoverFill = NSColor(calibratedWhite: 0, alpha: 0.035)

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
        let rect = bounds
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        if isDropTargetRow && !isSelectedRow && !isPathRow {
            OneZipTheme.nsAccent.withAlphaComponent(0.14).setFill()
            path.fill()
        } else if isSelectedRow {
            let isKey = window?.isKeyWindow ?? true
            (isKey ? OneZipTheme.nsAccent : Self.inactiveSelectionFill).setFill()
            path.fill()
        } else if isPathRow {
            Self.pathFill.setFill()
            path.fill()
        } else if isHovered {
            Self.hoverFill.setFill()
            path.fill()
        }
        if isDropTargetRow {
            let border = NSBezierPath(
                roundedRect: bounds.insetBy(dx: 1, dy: 1),
                xRadius: 8,
                yRadius: 8
            )
            border.lineWidth = 2
            (isSelectedRow ? NSColor.white : OneZipTheme.nsAccent).setStroke()
            border.stroke()
        }
    }

    func animateJelly() {
        wantsLayer = true
        OneZipDropFeedback.playJelly(on: layer)
    }

    override func drawSelection(in dirtyRect: NSRect) {
        // 选中背景由 drawBackground(in:) 自绘。
    }

    override func drawSeparator(in dirtyRect: NSRect) {
        // 行之间靠 intercellSpacing 留白，不绘制分隔线。
    }
}

@MainActor
final class ArchiveColumnCellView: NSTableCellView {
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let arrowView = NSImageView()
    private var thumbnailTask: Task<Void, Never>?
    private var currentEntryID: String?
    private var hoverController: ArchiveHoverPreviewController?
    private var trackingAreaReference: NSTrackingArea?
    private var entry: ArchiveEntry?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.imageAlignment = .alignCenter
        iconView.wantsLayer = true
        iconView.layer?.cornerRadius = 4
        iconView.layer?.masksToBounds = true
        iconView.translatesAutoresizingMaskIntoConstraints = true

        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.usesSingleLineMode = true
        nameLabel.maximumNumberOfLines = 1
        nameLabel.font = .systemFont(ofSize: 13)
        nameLabel.drawsBackground = false
        nameLabel.isBordered = false
        nameLabel.isEditable = false
        nameLabel.isSelectable = false
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.translatesAutoresizingMaskIntoConstraints = true
        textField = nameLabel

        arrowView.image = NSImage(
            systemSymbolName: "chevron.right",
            accessibilityDescription: nil
        )?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        )
        arrowView.imageScaling = .scaleProportionallyDown
        arrowView.imageAlignment = .alignCenter
        arrowView.contentTintColor = .secondaryLabelColor
        arrowView.setAccessibilityElement(false)
        arrowView.translatesAutoresizingMaskIntoConstraints = true

        addSubview(iconView)
        addSubview(nameLabel)
        addSubview(arrowView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, alphaValue > 0 else { return nil }
        let local = superview.map { convert(point, from: $0) } ?? point
        return bounds.contains(local) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        var responder: NSResponder? = nextResponder
        while let current = responder {
            if let table = current as? NSTableView {
                table.mouseDown(with: event)
                return
            }
            responder = current.nextResponder
        }
        super.mouseDown(with: event)
    }

    deinit {
        thumbnailTask?.cancel()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            thumbnailTask?.cancel()
            hoverController?.endHover()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func layout() {
        super.layout()
        let leading: CGFloat = 6
        let iconSize = NSSize(width: 22, height: 24)
        iconView.frame = NSRect(
            x: leading,
            y: (bounds.height - iconSize.height) / 2,
            width: iconSize.width,
            height: iconSize.height
        )
        let hasArrow = entry?.isDirectory == true
        let arrowWidth: CGFloat = hasArrow ? 10 : 0
        let arrowGap: CGFloat = hasArrow ? 4 : 0
        let trailing: CGFloat = 4
        let arrowX = bounds.width - trailing - arrowWidth
        arrowView.frame = hasArrow
            ? NSRect(x: arrowX, y: (bounds.height - 16) / 2, width: arrowWidth, height: 16)
            : .zero
        let labelX = iconView.frame.maxX + 8
        let labelWidth = max(0, arrowX - arrowGap - labelX)
        nameLabel.frame = NSRect(
            x: labelX,
            y: (bounds.height - 18) / 2,
            width: labelWidth,
            height: 18
        )
    }

    func nameLabelRect(in targetView: NSView) -> NSRect {
        targetView.convert(nameLabel.bounds, from: nameLabel)
    }

    func setInlineEditingHidden(_ hidden: Bool) {
        nameLabel.isHidden = hidden
    }

    var labelTextColor: NSColor {
        nameLabel.textColor ?? .labelColor
    }

    func configure(
        entry: ArchiveEntry,
        displayName: String,
        isSelected: Bool,
        isPathRow: Bool,
        isKeyWindow: Bool,
        model: AppModel
    ) {
        thumbnailTask?.cancel()
        hoverController?.endHover()
        self.entry = entry
        currentEntryID = entry.id
        nameLabel.stringValue = displayName
        nameLabel.toolTip = entry.displayPath
        setAccessibilityLabel(displayName)
        toolTip = entry.displayPath
        arrowView.isHidden = !entry.isDirectory

        iconView.contentTintColor = nil
        if entry.isDirectory {
            iconView.image = NSImage(
                systemSymbolName: "folder.fill",
                accessibilityDescription: "文件夹"
            )?.withSymbolConfiguration(
                NSImage.SymbolConfiguration(pointSize: 18, weight: .regular)
            )
            iconView.contentTintColor = NSColor(
                calibratedRed: 0.27,
                green: 0.61,
                blue: 0.98,
                alpha: 1
            )
        } else {
            iconView.image = FileIconCache.constrainedIcon(
                for: entry.fileExtension,
                maxDimension: 22
            )
        }

        let highlighted = model.isEditHighlighted(entry.path)
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.backgroundColor = highlighted
            ? NSColor.systemGreen.withAlphaComponent(0.16).cgColor
            : NSColor.clear.cgColor
        if highlighted {
            toolTip = entry.displayPath + "（刚刚新增或替换）"
        }

        hoverController = ArchiveHoverPreviewController(
            model: model,
            entry: entry,
            anchorView: self
        )
        applyStyle(
            isSelected: isSelected,
            isPathRow: isPathRow,
            isKeyWindow: isKeyWindow
        )
        needsLayout = true

        guard entry.isImage else { return }
        thumbnailTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let image = await model.imageThumbnail(for: entry)
            guard !Task.isCancelled, self.currentEntryID == entry.id, let image else {
                return
            }
            iconView.image = image
            iconView.contentTintColor = nil
        }
    }

    func dragIconImage() -> NSImage? {
        iconView.image
    }

    func applyStyle(isSelected: Bool, isPathRow: Bool, isKeyWindow: Bool) {
        if isSelected {
            nameLabel.textColor = isKeyWindow
                ? .white
                : NSColor(calibratedWhite: 0.12, alpha: 1)
            arrowView.contentTintColor = isKeyWindow
                ? .white
                : NSColor(calibratedWhite: 0.35, alpha: 1)
        } else if isPathRow {
            nameLabel.textColor = NSColor(calibratedWhite: 0.12, alpha: 1)
            arrowView.contentTintColor = NSColor(calibratedWhite: 0.38, alpha: 1)
        } else {
            nameLabel.textColor = .labelColor
            arrowView.contentTintColor = .secondaryLabelColor
        }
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
}
// MARK: - Drag feedback views

@MainActor
final class ArchiveColumnDropOverlayView: NSView {
    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 2, dy: 2)
        guard rect.width > 0, rect.height > 0 else { return }
        let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        OneZipTheme.nsAccent.withAlphaComponent(0.055).setFill()
        path.fill()
        OneZipTheme.nsAccent.withAlphaComponent(0.85).setStroke()
        path.lineWidth = 2
        path.stroke()
    }
}

@MainActor
final class ArchiveDropHintView: NSView {
    private var text = ""

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    private static let font = NSFont.systemFont(ofSize: 12, weight: .semibold)

    static func size(for text: String) -> NSSize {
        let width = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        return NSSize(width: width + 20, height: 26)
    }

    func update(text: String, frame: NSRect) {
        self.text = text
        self.frame = frame
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !text.isEmpty else { return }
        let path = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        OneZipTheme.nsAccent.withAlphaComponent(0.95).setFill()
        path.fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Self.font,
            .foregroundColor: NSColor.white
        ]
        let string = text as NSString
        let size = string.size(withAttributes: attributes)
        string.draw(
            at: NSPoint(
                x: (bounds.width - size.width) / 2,
                y: (bounds.height - size.height) / 2
            ),
            withAttributes: attributes
        )
    }
}

@MainActor
enum ArchiveColumnDragCard {
    static func image(icon: NSImage?, name: String, count: Int) -> NSImage {
        let nameFont = NSFont.systemFont(ofSize: 13, weight: .medium)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        paragraph.alignment = .left
        let nameAttributes: [NSAttributedString.Key: Any] = [
            .font: nameFont,
            .foregroundColor: NSColor(calibratedWhite: 0.12, alpha: 1),
            .paragraphStyle: paragraph
        ]
        let measuredName = ceil((name as NSString).size(withAttributes: [.font: nameFont]).width)
        let nameWidth = min(max(measuredName, 48), 190)

        let badgeFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let badgeText = count > 1 ? LF("%lld 项", count) : ""
        let badgeAttributes: [NSAttributedString.Key: Any] = [
            .font: badgeFont,
            .foregroundColor: NSColor.white
        ]
        let badgeTextSize = badgeText.isEmpty
            ? .zero
            : (badgeText as NSString).size(withAttributes: [.font: badgeFont])
        let badgeWidth = badgeText.isEmpty ? 0 : ceil(badgeTextSize.width) + 14

        let cardHeight: CGFloat = 38
        let cardWidth = 9 + 22 + 8 + nameWidth + (badgeWidth > 0 ? 8 + badgeWidth : 0) + 10
        let stackOffset: CGFloat = count > 1 ? 4 : 0
        let size = NSSize(width: cardWidth + stackOffset, height: cardHeight + stackOffset)

        return NSImage(size: size, flipped: false) { _ in
            let frontRect = NSRect(
                x: 0,
                y: stackOffset,
                width: cardWidth,
                height: cardHeight
            )
            if count > 1 {
                let backRect = NSRect(x: 4, y: 0, width: cardWidth, height: cardHeight)
                let backPath = NSBezierPath(roundedRect: backRect, xRadius: 9, yRadius: 9)
                NSColor(
                    calibratedRed: 0xEF / 255.0,
                    green: 0xEB / 255.0,
                    blue: 0xFA / 255.0,
                    alpha: 0.96
                ).setFill()
                backPath.fill()
                NSColor(
                    calibratedRed: 0xD8 / 255.0,
                    green: 0xD0 / 255.0,
                    blue: 0xF0 / 255.0,
                    alpha: 1
                ).setStroke()
                backPath.lineWidth = 1
                backPath.stroke()
            }

            let cardPath = NSBezierPath(roundedRect: frontRect, xRadius: 9, yRadius: 9)
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.18)
            shadow.shadowBlurRadius = 8
            shadow.shadowOffset = NSSize(width: 0, height: -2)
            NSGraphicsContext.saveGraphicsState()
            shadow.set()
            NSColor(calibratedWhite: 1.0, alpha: 0.97).setFill()
            cardPath.fill()
            NSGraphicsContext.restoreGraphicsState()
            NSColor(
                calibratedRed: 0xDD / 255.0,
                green: 0xD8 / 255.0,
                blue: 0xEE / 255.0,
                alpha: 1
            ).setStroke()
            cardPath.lineWidth = 1
            cardPath.stroke()

            if let icon {
                let iconRect = NSRect(
                    x: frontRect.minX + 9,
                    y: frontRect.minY + (cardHeight - 24) / 2,
                    width: 22,
                    height: 24
                )
                icon.draw(
                    in: iconRect,
                    from: .zero,
                    operation: .sourceOver,
                    fraction: 1,
                    respectFlipped: true,
                    hints: nil
                )
            }

            let textRect = NSRect(
                x: frontRect.minX + 39,
                y: frontRect.minY + (cardHeight - 18) / 2,
                width: nameWidth,
                height: 18
            )
            (name as NSString).draw(in: textRect, withAttributes: nameAttributes)

            if badgeWidth > 0 {
                let badgeRect = NSRect(
                    x: frontRect.maxX - 10 - badgeWidth,
                    y: frontRect.minY + (cardHeight - 18) / 2,
                    width: badgeWidth,
                    height: 18
                )
                OneZipTheme.nsAccent.setFill()
                NSBezierPath(roundedRect: badgeRect, xRadius: 9, yRadius: 9).fill()
                (badgeText as NSString).draw(
                    at: NSPoint(
                        x: badgeRect.minX + 7,
                        y: badgeRect.minY + (18 - badgeTextSize.height) / 2
                    ),
                    withAttributes: badgeAttributes
                )
            }
            return true
        }
    }
}
