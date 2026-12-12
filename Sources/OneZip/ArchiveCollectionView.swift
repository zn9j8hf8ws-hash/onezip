import AppKit
import OneZipCore
import QuartzCore
import SwiftUI

struct ArchiveCollectionBrowser: NSViewRepresentable {
    @ObservedObject var model: AppModel
    @AppStorage("iconColumns") private var iconColumns = 4

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let layout = AdaptiveCollectionFlowLayout(columns: iconColumns)
        layout.minimumInteritemSpacing = 10
        layout.minimumLineSpacing = 22
        layout.sectionInset = NSEdgeInsets(top: 24, left: 24, bottom: 28, right: 24)

        let collectionView = ArchiveCollectionView()
        collectionView.collectionViewLayout = layout
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        collectionView.allowsEmptySelection = true
        collectionView.backgroundColors = [.clear]
        collectionView.register(
            ArchiveCollectionItem.self,
            forItemWithIdentifier: ArchiveCollectionItem.identifier
        )
        collectionView.registerForDraggedTypes([ArchiveDragPasteboard.type])
        collectionView.dataSource = context.coordinator
        collectionView.delegate = context.coordinator
        collectionView.setDraggingSourceOperationMask([.copy, .delete], forLocal: false)
        collectionView.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        collectionView.onDoubleClick = { [weak coordinator = context.coordinator] indexPath in
            coordinator?.open(indexPath)
        }
        collectionView.onDragEnded = {
            [weak coordinator = context.coordinator] operation, screenPoint in
            coordinator?.dragEnded(operation, screenPoint: screenPoint)
        }

        let scrollView = NSScrollView()
        scrollView.documentView = collectionView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        context.coordinator.collectionView = collectionView
        context.coordinator.scrollView = scrollView
        context.coordinator.layout = layout
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.layout?.columns = iconColumns
        context.coordinator.layout?.invalidateLayout()
        context.coordinator.update(model: model)
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
        private weak var model: AppModel?
        fileprivate weak var collectionView: ArchiveCollectionView?
        weak var scrollView: NSScrollView?
        fileprivate weak var layout: AdaptiveCollectionFlowLayout?
        private var entries: [ArchiveEntry] = []
        private var archive: ArchiveContents?
        private var isApplyingSelection = false
        private let promiseStore = ArchivePromiseStore()
        private var contextMenuController: ArchiveContextMenuController?
        private var didAcceptDrop = false
        private var pendingJellyPath: String?

        init(model: AppModel) {
            self.model = model
            self.contextMenuController = ArchiveContextMenuController(model: model)
        }

        func update(model: AppModel) {
            self.model = model
            if contextMenuController == nil {
                contextMenuController = ArchiveContextMenuController(model: model)
            }
            let newEntries = model.visibleEntries
            let dataChanged = newEntries != entries
            entries = newEntries
            archive = model.archive
            guard let collectionView else { return }
            if dataChanged {
                isApplyingSelection = true
                collectionView.reloadData()
                isApplyingSelection = false
            }
            let paths = Set(
                entries.enumerated().compactMap { index, entry in
                    model.selection.contains(entry.id)
                        ? IndexPath(item: index, section: 0)
                        : nil
                }
            )
            if collectionView.selectionIndexPaths != paths {
                isApplyingSelection = true
                collectionView.selectionIndexPaths = paths
                isApplyingSelection = false
            }
            collectionView.contextMenuProvider = { [weak self] indexPath in
                self?.contextMenu(indexPath: indexPath)
            }
            animatePendingJellyIfNeeded()
        }

        func numberOfSections(in collectionView: NSCollectionView) -> Int {
            1
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            numberOfItemsInSection section: Int
        ) -> Int {
            entries.count
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            itemForRepresentedObjectAt indexPath: IndexPath
        ) -> NSCollectionViewItem {
            let item = collectionView.makeItem(
                withIdentifier: ArchiveCollectionItem.identifier,
                for: indexPath
            )
            guard let item = item as? ArchiveCollectionItem,
                  entries.indices.contains(indexPath.item),
                  let model else {
                return item
            }
            item.configure(
                entry: entries[indexPath.item],
                model: model
            )
            return item
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            didSelectItemsAt indexPaths: Set<IndexPath>
        ) {
            updateSelection()
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            didDeselectItemsAt indexPaths: Set<IndexPath>
        ) {
            updateSelection()
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            pasteboardWriterForItemAt indexPath: IndexPath
        ) -> NSPasteboardWriting? {
            guard entries.indices.contains(indexPath.item),
                  let model,
                  let archive else {
                return nil
            }
            let entry = entries[indexPath.item]
            return promiseStore.provider(
                for: entry,
                archive: archive,
                model: model
            )
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            draggingSession session: NSDraggingSession,
            willBeginAt screenPoint: NSPoint,
            forItemsAt indexPaths: Set<IndexPath>
        ) {
            didAcceptDrop = false
            let paths = indexPaths.compactMap { indexPath in
                entries.indices.contains(indexPath.item)
                    ? entries[indexPath.item].path
                    : nil
            }
            if let archive, !paths.isEmpty {
                model?.beginInternalDrag(archive: archive, paths: paths)
            }
            ArchiveDragPasteboard.mark(session.draggingPasteboard)
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            validateDrop draggingInfo: NSDraggingInfo,
            proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
            dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>
        ) -> NSDragOperation {
            OneZipDiagnostics.log(
                "drag",
                "collection validateDrop item=\(proposedIndexPath.pointee.item)"
            )
            guard let model,
                  model.canEditCurrentArchive,
                  let archive,
                  let payload = model.activeInternalDrag,
                  payload.archivePath == archive.url.standardizedFileURL.path else {
                return []
            }
            let item = proposedIndexPath.pointee.item
            if entries.indices.contains(item), entries[item].isDirectory {
                dropOperation.pointee = .on
            } else {
                dropOperation.pointee = .before
            }
            return .copy
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            acceptDrop draggingInfo: NSDraggingInfo,
            indexPath: IndexPath,
            dropOperation: NSCollectionView.DropOperation
        ) -> Bool {
            OneZipDiagnostics.log(
                "drag",
                "collection acceptDrop item=\(indexPath.item)"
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
               entries.indices.contains(indexPath.item),
               entries[indexPath.item].isDirectory {
                destinationPath = entries[indexPath.item].path
            } else {
                destinationPath = model.currentPath
            }
            model.transferArchiveEntries(
                payload.entryPaths,
                to: destinationPath,
                copy: NSEvent.modifierFlags.contains(.option),
                archive: archive,
                onSuccess: { [weak self] in
                    self?.scheduleJelly(for: destinationPath)
                }
            )
            didAcceptDrop = true
            return true
        }

        func open(_ indexPath: IndexPath) {
            guard entries.indices.contains(indexPath.item), let model else { return }
            model.enter(entries[indexPath.item])
        }

        func dragEnded(_ operation: NSDragOperation, screenPoint: NSPoint) {
            guard let model else { return }
            if didAcceptDrop {
                didAcceptDrop = false
            } else if let destination = directoryPath(at: screenPoint) {
                guard let archive, let payload = model.activeInternalDrag else {
                    model.endInternalDrag()
                    return
                }
                OneZipDiagnostics.log(
                    "drag",
                    "collection fallback destination=\(destination)"
                )
                model.transferArchiveEntries(
                    payload.entryPaths,
                    to: destination,
                    copy: NSEvent.modifierFlags.contains(.option),
                    archive: archive,
                    onSuccess: { [weak self] in
                        self?.scheduleJelly(for: destination)
                    }
                )
            } else if operation.contains(.delete) {
                model.deleteSelectedEntries()
            } else if operation.isEmpty {
                model.cancelPendingDragPreparations()
            }
            model.endInternalDrag()
        }

        private func directoryPath(at screenPoint: NSPoint) -> String? {
            guard let collectionView,
                  let window = collectionView.window else {
                return nil
            }
            let windowPoint = window.convertPoint(fromScreen: screenPoint)
            let localPoint = collectionView.convert(windowPoint, from: nil)
            guard let indexPath = collectionView.indexPathForItem(at: localPoint),
                  entries.indices.contains(indexPath.item),
                  entries[indexPath.item].isDirectory else {
                return nil
            }
            return entries[indexPath.item].path
        }

        private func scheduleJelly(for path: String) {
            pendingJellyPath = path
            DispatchQueue.main.async { [weak self] in
                self?.animatePendingJellyIfNeeded()
            }
        }

        private func animatePendingJellyIfNeeded() {
            guard let pendingJellyPath,
                  let collectionView,
                  let index = entries.firstIndex(where: {
                      $0.path == pendingJellyPath && $0.isDirectory
                  }) else {
                return
            }
            let indexPath = IndexPath(item: index, section: 0)
            collectionView.layoutSubtreeIfNeeded()
            if let item = collectionView.item(at: indexPath)
                as? ArchiveCollectionItem {
                OneZipDiagnostics.log(
                    "drag",
                    "collection jelly destination=\(pendingJellyPath)"
                )
                item.animateJelly()
                self.pendingJellyPath = nil
            }
        }

        private func updateSelection() {
            guard !isApplyingSelection,
                  let model,
                  let collectionView else {
                return
            }
            let selected = collectionView.selectionIndexPaths.compactMap {
                entries.indices.contains($0.item) ? entries[$0.item].id : nil
            }
            model.selection = Set(selected)
        }

        private func contextMenu(indexPath: IndexPath?) -> NSMenu? {
            guard let model, let collectionView else { return nil }
            guard let indexPath, entries.indices.contains(indexPath.item) else {
                model.selection = []
                collectionView.selectionIndexPaths = []
                return contextMenuController?.menu(for: nil)
            }
            let entry = entries[indexPath.item]
            if !model.selection.contains(entry.id) {
                model.selection = [entry.id]
                collectionView.selectionIndexPaths = [indexPath]
            }
            return contextMenuController?.menu(for: entry)
        }
    }
}

private final class AdaptiveCollectionFlowLayout: NSCollectionViewFlowLayout {
    var columns: Int {
        didSet {
            if columns != oldValue {
                invalidateLayout()
            }
        }
    }

    init(columns: Int) {
        self.columns = max(3, min(columns, 8))
        super.init()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepare() {
        if let collectionView {
            let count = max(3, min(columns, 8))
            let available = collectionView.bounds.width
                - sectionInset.left
                - sectionInset.right
                - minimumInteritemSpacing * CGFloat(count - 1)
            let width = max(44, floor(available / CGFloat(count)))
            itemSize = NSSize(width: width, height: 144)
        }
        super.prepare()
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        true
    }
}

private final class ArchiveCollectionView: NSCollectionView {
    var onDoubleClick: ((IndexPath) -> Void)?
    var onDragEnded: ((NSDragOperation, NSPoint) -> Void)?
    var contextMenuProvider: ((IndexPath?) -> NSMenu?)?
    private var selectionOrigin: NSPoint?
    private var initialSelection: Set<IndexPath> = []
    private let rubberBandView = CollectionRubberBandView()

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let indexPath = indexPathForItem(at: point)
        if event.clickCount == 2, let indexPath {
            cancelRubberBandSelection()
            onDoubleClick?(indexPath)
            return
        }
        guard indexPath == nil else {
            cancelRubberBandSelection()
            super.mouseDown(with: event)
            return
        }

        window?.makeFirstResponder(self)
        selectionOrigin = point
        let extend = !event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .isDisjoint(with: [.command, .shift])
        initialSelection = extend ? selectionIndexPaths : []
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
        let selectionRect = NSRect(
            x: min(selectionOrigin.x, current.x),
            y: min(selectionOrigin.y, current.y),
            width: abs(current.x - selectionOrigin.x),
            height: abs(current.y - selectionOrigin.y)
        )
        rubberBandView.frame = selectionRect
        var selected = initialSelection
        for indexPath in indexPathsForVisibleItems() {
            if let attributes = layoutAttributesForItem(at: indexPath),
               selectionRect.intersects(attributes.frame) {
                selected.insert(indexPath)
            }
        }
        selectionIndexPaths = selected
        autoscroll(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        cancelRubberBandSelection()
        super.mouseUp(with: event)
    }

    private func cancelRubberBandSelection() {
        selectionOrigin = nil
        initialSelection = []
        rubberBandView.removeFromSuperview()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let indexPath = indexPathForItem(at: point)
        return contextMenuProvider?(indexPath)
    }

    override func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        super.draggingSession(
            session,
            endedAt: screenPoint,
            operation: operation
        )
        onDragEnded?(operation, screenPoint)
    }
}

private final class ArchiveCollectionItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("ArchiveCollectionItem")

    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private var thumbnailTask: Task<Void, Never>?
    private var currentEntryID: String?
    private var hoverController: ArchiveHoverPreviewController?

    override var isSelected: Bool {
        didSet {
            view.layer?.backgroundColor = isSelected
                ? NSColor(
                    calibratedRed: 0.45,
                    green: 0.18,
                    blue: 0.96,
                    alpha: 0.16
                ).cgColor
                : NSColor.clear.cgColor
        }
    }

    override func loadView() {
        let root = ArchiveCollectionRootView()
        root.wantsLayer = true
        root.layer?.cornerRadius = 12
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.alignment = .center
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.maximumNumberOfLines = 2
        nameLabel.font = .systemFont(ofSize: 14)
        root.addSubview(iconView)
        root.addSubview(nameLabel)
        let preferredWidth = iconView.widthAnchor.constraint(equalToConstant: 104)
        preferredWidth.priority = .defaultHigh
        let preferredHeight = iconView.heightAnchor.constraint(
            equalTo: iconView.widthAnchor,
            multiplier: 74.0 / 104.0
        )
        preferredHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            iconView.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            iconView.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            preferredWidth,
            iconView.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -12),
            iconView.widthAnchor.constraint(greaterThanOrEqualToConstant: 36),
            preferredHeight,
            iconView.heightAnchor.constraint(lessThanOrEqualToConstant: 74),
            iconView.heightAnchor.constraint(greaterThanOrEqualToConstant: 26),
            nameLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 9),
            nameLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            nameLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8)
        ])
        root.onMouseEntered = { [weak self] in
            self?.hoverController?.beginHover()
        }
        root.onMouseExited = { [weak self] in
            self?.hoverController?.endHover()
        }
        view = root
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        thumbnailTask?.cancel()
        thumbnailTask = nil
        currentEntryID = nil
        hoverController?.endHover()
        hoverController = nil
        iconView.image = nil
    }

    func configure(entry: ArchiveEntry, model: AppModel) {
        thumbnailTask?.cancel()
        hoverController?.endHover()
        currentEntryID = entry.id
        hoverController = ArchiveHoverPreviewController(
            model: model,
            entry: entry,
            anchorView: view
        )
        nameLabel.stringValue = entry.displayName
        view.toolTip = entry.displayPath
        iconView.contentTintColor = nil
        if entry.isDirectory {
            iconView.image = NSImage(
                systemSymbolName: "folder.fill",
                accessibilityDescription: "文件夹"
            )
            iconView.contentTintColor = .controlAccentColor
            return
        }
        iconView.image = FileIconCache.icon(for: entry.fileExtension)
        guard entry.isImage else { return }
        thumbnailTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let image = await model.imageThumbnail(for: entry)
            guard !Task.isCancelled, currentEntryID == entry.id, let image else {
                return
            }
            iconView.image = image
            iconView.contentTintColor = nil
        }
    }

    func animateJelly() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            return
        }
        let scaleX = CAKeyframeAnimation(keyPath: "transform.scale.x")
        scaleX.values = [1.0, 1.10, 0.96, 1.03, 1.0]
        scaleX.keyTimes = [0.0, 0.25, 0.50, 0.75, 1.0]
        scaleX.duration = 0.30
        scaleX.timingFunctions = [
            CAMediaTimingFunction(name: .easeOut),
            CAMediaTimingFunction(name: .easeInEaseOut),
            CAMediaTimingFunction(name: .easeInEaseOut),
            CAMediaTimingFunction(name: .easeIn)
        ]

        let scaleY = CAKeyframeAnimation(keyPath: "transform.scale.y")
        scaleY.values = [1.0, 0.92, 1.05, 0.99, 1.0]
        scaleY.keyTimes = scaleX.keyTimes
        scaleY.duration = scaleX.duration
        scaleY.timingFunctions = scaleX.timingFunctions

        let rotation = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        rotation.values = [0.0, 0.018, -0.012, 0.006, 0.0]
        rotation.keyTimes = scaleX.keyTimes
        rotation.duration = scaleX.duration
        rotation.timingFunctions = scaleX.timingFunctions

        view.layer?.add(scaleX, forKey: "onezip.jelly.scaleX")
        view.layer?.add(scaleY, forKey: "onezip.jelly.scaleY")
        view.layer?.add(rotation, forKey: "onezip.jelly.rotation")
    }

}

private final class ArchiveCollectionRootView: NSView {
    var onMouseEntered: (() -> Void)?
    var onMouseExited: (() -> Void)?
    private var trackingAreaReference: NSTrackingArea?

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
        onMouseEntered?()
    }

    override func mouseExited(with event: NSEvent) {
        onMouseExited?()
    }
}

private final class CollectionRubberBandView: NSView {
    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard !bounds.isEmpty else { return }
        NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
        bounds.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.8).setStroke()
        let path = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
        path.lineWidth = 1
        path.stroke()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
