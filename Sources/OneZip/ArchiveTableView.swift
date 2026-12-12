import AppKit
import OneZipCore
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
        tableView.rowHeight = 30
        tableView.intercellSpacing = NSSize(width: 4, height: 2)
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.backgroundColor = .clear
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.allowsColumnReordering = false
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.selectionHighlightStyle = .regular
        tableView.registerForDraggedTypes([ArchiveDragPasteboard.type])
        tableView.dataSource = context.coordinator
        tableView.delegate = context.coordinator
        tableView.onDoubleClickRow = { [weak coordinator = context.coordinator] row in
            coordinator?.openRow(row)
        }
        tableView.onDragEnded = { [weak coordinator = context.coordinator] operation in
            coordinator?.dragEnded(operation)
        }
        tableView.onContextMenu = { [weak coordinator = context.coordinator] row in
            coordinator?.contextMenu(row: row)
        }
        tableView.setDraggingSourceOperationMask([.copy, .delete], forLocal: false)
        tableView.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        context.coordinator.tableView = tableView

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
        private var entries: [ArchiveEntry] = []
        private var archive: ArchiveContents?
        private let promiseStore = ArchivePromiseStore()
        private var contextMenuController: ArchiveContextMenuController?
        private var isApplyingSelection = false
        private var isApplyingSort = false

        init(model: AppModel) {
            self.model = model
            self.contextMenuController = ArchiveContextMenuController(model: model)
        }

        func update(model: AppModel) {
            self.model = model
            if contextMenuController == nil {
                contextMenuController = ArchiveContextMenuController(model: model)
            }
            entries = model.visibleEntries
            archive = model.archive
            guard let tableView else { return }
            if !isApplyingSort {
                isApplyingSort = true
                tableView.sortDescriptors = [
                    NSSortDescriptor(
                        key: model.sortField.rawValue,
                        ascending: model.sortAscending
                    )
                ]
                isApplyingSort = false
            }
            isApplyingSelection = true
            tableView.reloadData()
            let indexes = IndexSet(
                entries.indices.filter { model.selection.contains(entries[$0].id) }
            )
            tableView.selectRowIndexes(indexes, byExtendingSelection: false)
            if let scrollView {
                let rowHeight = tableView.rowHeight + tableView.intercellSpacing.height
                let contentHeight = CGFloat(entries.count) * rowHeight
                let viewportHeight = scrollView.contentView.bounds.height
                tableView.frame = NSRect(
                    x: 0,
                    y: 0,
                    width: scrollView.contentView.bounds.width,
                    height: max(contentHeight, viewportHeight)
                )
            }
            isApplyingSelection = false
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            entries.count
        }

        func tableView(
            _ tableView: NSTableView,
            viewFor tableColumn: NSTableColumn?,
            row: Int
        ) -> NSView? {
            guard entries.indices.contains(row), let model, let tableColumn else {
                return nil
            }
            let entry = entries[row]
            switch tableColumn.identifier.rawValue {
            case "name":
                let identifier = NSUserInterfaceItemIdentifier("ArchiveNameCell")
                let cell = tableView.makeView(
                    withIdentifier: identifier,
                    owner: self
                ) as? ArchiveNameCellView ?? ArchiveNameCellView()
                cell.identifier = identifier
                cell.configure(
                    entry: entry,
                    query: model.searchText,
                    model: model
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
                            .second()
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
                entries.indices.contains(index) ? entries[index].id : nil
            }
            model.selection = Set(selected)
        }

        func tableView(
            _ tableView: NSTableView,
            pasteboardWriterForRow row: Int
        ) -> NSPasteboardWriting? {
            guard entries.indices.contains(row), let model, let archive else {
                return nil
            }
            let entry = entries[row]
            return promiseStore.provider(
                for: entry,
                archive: archive,
                model: model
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
                  let payload = model.activeInternalDrag,
                  payload.archivePath == archive.url.standardizedFileURL.path else {
                return []
            }
            if entries.indices.contains(row), entries[row].isDirectory {
                tableView.setDropRow(row, dropOperation: .on)
            } else {
                tableView.setDropRow(-1, dropOperation: .on)
            }
            return NSEvent.modifierFlags.contains(.option) ? .copy : .move
        }

        func tableView(
            _ tableView: NSTableView,
            draggingSession session: NSDraggingSession,
            willBeginAt screenPoint: NSPoint,
            forRowIndexes rowIndexes: IndexSet
        ) {
            let paths = rowIndexes.compactMap { row in
                entries.indices.contains(row) ? entries[row].path : nil
            }
            if let archive, !paths.isEmpty {
                model?.beginInternalDrag(archive: archive, paths: paths)
            }
            ArchiveDragPasteboard.mark(session.draggingPasteboard)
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
            guard let model,
                  let archive,
                  archive.url.standardizedFileURL.path
                    == model.archive?.url.standardizedFileURL.path else {
                return false
            }
            guard let payload = model.activeInternalDrag else { return false }
            let destinationPath: String
            if dropOperation == .on,
               entries.indices.contains(row),
               entries[row].isDirectory {
                destinationPath = entries[row].path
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

        func openRow(_ row: Int) {
            guard let model, entries.indices.contains(row) else {
                return
            }
            model.enter(entries[row])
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

        func contextMenu(row: Int?) -> NSMenu? {
            guard let model, let tableView else { return nil }
            guard let row, entries.indices.contains(row) else {
                model.selection = []
                tableView.deselectAll(nil)
                return contextMenuController?.menu(for: nil)
            }
            let entry = entries[row]
            if !model.selection.contains(entry.id) {
                model.selection = [entry.id]
                tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
            return contextMenuController?.menu(for: entry)
        }

        @objc func contextOpen() {
            guard let model, let tableView,
                  entries.indices.contains(tableView.clickedRow) else {
                return
            }
            model.enter(entries[tableView.clickedRow])
        }

        @objc func contextReveal() {
            guard let model, let tableView,
                  entries.indices.contains(tableView.clickedRow) else {
                return
            }
            model.revealTemporaryFile(for: entries[tableView.clickedRow])
        }

        @objc func contextCopyPath() {
            guard let model, let tableView,
                  entries.indices.contains(tableView.clickedRow) else {
                return
            }
            model.copyPath(entries[tableView.clickedRow])
        }

        private func makeTextCell(
            identifier: NSUserInterfaceItemIdentifier
        ) -> NSTableCellView {
            let cell = NSTableCellView()
            let field = NSTextField(labelWithString: "")
            field.font = .systemFont(ofSize: 11)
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

@MainActor
private final class ArchiveNameCellView: NSTableCellView {
    private let archiveIcon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var thumbnailTask: Task<Void, Never>?
    private var currentEntryID: String?
    private var hoverController: ArchiveHoverPreviewController?
    private var trackingAreaReference: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        archiveIcon.translatesAutoresizingMaskIntoConstraints = false
        archiveIcon.imageScaling = .scaleProportionallyDown
        archiveIcon.wantsLayer = true
        archiveIcon.layer?.cornerRadius = 4
        archiveIcon.layer?.masksToBounds = true
        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingMiddle
        label.font = .systemFont(ofSize: 12)
        addSubview(archiveIcon)
        addSubview(label)
        NSLayoutConstraint.activate([
            archiveIcon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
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

    func configure(entry: ArchiveEntry, query: String, model: AppModel) {
        thumbnailTask?.cancel()
        hoverController?.endHover()
        currentEntryID = entry.id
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
            archiveIcon.contentTintColor = .controlAccentColor
        } else {
            archiveIcon.image = FileIconCache.icon(for: entry.fileExtension)
        }
        let displayName = query.isEmpty ? entry.displayName : entry.displayPath
        label.attributedStringValue = highlightedName(displayName, query: query)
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
            attributes: [.font: NSFont.systemFont(ofSize: 12)]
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
                    .foregroundColor: NSColor.controlAccentColor,
                    .font: NSFont.systemFont(ofSize: 12, weight: .semibold)
                ],
                range: queryRange
            )
        }
        return result
    }
}
