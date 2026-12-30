import AppKit
import OneZipCore
import QuartzCore
import SwiftUI

struct ArchiveCollectionBrowser: NSViewRepresentable {
    @ObservedObject var model: AppModel
    @EnvironmentObject private var themeAccent: ThemeAccentStore
    @AppStorage("iconColumns") private var iconColumns = 5

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let layout = AdaptiveCollectionFlowLayout(columns: iconColumns)
        layout.minimumInteritemSpacing = 8
        layout.minimumLineSpacing = 20
        layout.sectionInset = NSEdgeInsets(top: 24, left: 16, bottom: 36, right: 16)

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
        collectionView.onRenameRequest = { [weak coordinator = context.coordinator] indexPath, point in
            coordinator?.beginRename(indexPath: indexPath, at: point)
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
        context.coordinator.installScrollObserver(scrollView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.layout?.columns = iconColumns
        context.coordinator.layout?.invalidateLayout()
        context.coordinator.update(model: model)
        context.coordinator.applyTheme(themeAccent.choice)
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
        private var lastScrollToken = UUID()
        private var scrollObserver: NSObjectProtocol?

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
        private let promiseStore = ArchivePromiseStore()
        private var contextMenuController: ArchiveContextMenuController?
        private var didAcceptDrop = false
        private var pendingJellyPath: String?
        private var appliedTheme: ThemeAccent?

        init(model: AppModel) {
            self.model = model
            self.contextMenuController = ArchiveContextMenuController(model: model)
        }

        func beginRename(indexPath: IndexPath, at screenPoint: NSPoint) {
            guard let model, entries.indices.contains(indexPath.item) else { return }
            let entry = entries[indexPath.item]
            guard model.canEditCurrentArchive, !model.isBusy else { return }
            model.selection = [entry.id]
            model.beginInlineRename(entry, at: screenPoint)
        }

        private func scrollToSelectionIfNeeded(_ model: AppModel) {
            guard let collectionView, let scrollView, lastScrollToken != model.scrollRequestToken else { return }
            lastScrollToken = model.scrollRequestToken
            let clip = scrollView.contentView
            let shouldRestorePoint = model.restoredScrollPoint != .zero
            if shouldRestorePoint {
                let maxY = max(0, collectionView.frame.height - clip.bounds.height)
                let target = NSPoint(x: 0, y: min(max(model.restoredScrollPoint.y, 0), maxY))
                clip.scroll(to: target)
                scrollView.reflectScrolledClipView(clip)
                model.currentScrollPoint = target
            }
            let indexes = Set(collectionView.selectionIndexPaths)
            guard !indexes.isEmpty else { return }
            if model.restoredScrollPoint == .zero {
                collectionView.scrollToItems(at: indexes, scrollPosition: .centeredVertically)
            } else if let first = indexes.first,
                      let attrs = collectionView.layoutAttributesForItem(at: first),
                      !clip.bounds.intersects(attrs.frame) {
                collectionView.scrollToItems(at: indexes, scrollPosition: .nearestHorizontalEdge)
            }
        }

        func applyTheme(_ theme: ThemeAccent) {
            guard appliedTheme != theme else { return }
            appliedTheme = theme
            collectionView?.reloadData()
            collectionView?.needsDisplay = true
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
            if lastScrollToken != model.scrollRequestToken {
                collectionView.layoutSubtreeIfNeeded()
                scrollToSelectionIfNeeded(model)
            }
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
            return archiveDragWriter(
                for: entry,
                archive: archive,
                model: model,
                promiseStore: promiseStore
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
            ArchiveDragPasteboard.mark(
                session.draggingPasteboard,
                payload: model?.activeInternalDrag
            )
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
                  let payload = ArchiveDragPasteboard.payload(
                      from: draggingInfo.draggingPasteboard
                  ) ?? model.activeInternalDrag else {
                return []
            }
            let sameArchive = payload.archivePath == archive.url.standardizedFileURL.path
            if !sameArchive,
               ArchiveDragPasteboard.fileURLs(
                   from: draggingInfo.draggingPasteboard
               ).isEmpty {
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
            guard let payload = ArchiveDragPasteboard.payload(
                from: draggingInfo.draggingPasteboard
            ) ?? model.activeInternalDrag else { return false }
            let destinationPath: String
            if dropOperation == .on,
               entries.indices.contains(indexPath.item),
               entries[indexPath.item].isDirectory {
                destinationPath = entries[indexPath.item].path
            } else {
                destinationPath = model.currentPath
            }
            if payload.archivePath != archive.url.standardizedFileURL.path {
                let urls = ArchiveDragPasteboard.fileURLs(
                    from: draggingInfo.draggingPasteboard
                )
                guard !urls.isEmpty else { return false }
                OneZipDiagnostics.log(
                    "drag",
                    "collection cross-archive acceptDrop count=\(urls.count)"
                )
                model.handleExternalDrop(urls, to: destinationPath)
                didAcceptDrop = true
                return true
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
            itemSize = NSSize(width: width, height: 150)
        }
        super.prepare()
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        true
    }
}

private final class ArchiveCollectionView: NSCollectionView {
    var onDoubleClick: ((IndexPath) -> Void)?
    var onRenameRequest: ((IndexPath, NSPoint) -> Void)?
    private var pendingRenameIndex: IndexPath?
    private var pendingRenamePoint = NSPoint.zero
    var onDragEnded: ((NSDragOperation, NSPoint) -> Void)?
    var contextMenuProvider: ((IndexPath?) -> NSMenu?)?
    private var selectionOrigin: NSPoint?
    private var initialSelection: Set<IndexPath> = []
    private let rubberBandView = CollectionRubberBandView()

    private var pendingRenameWorkItem: DispatchWorkItem?

    private func cancelPendingRename() {
        pendingRenameWorkItem?.cancel()
        pendingRenameWorkItem = nil
        pendingRenameIndex = nil
    }

    private func scheduleRenameIfNeeded() {
        guard let indexPath = pendingRenameIndex else { return }
        let point = pendingRenamePoint
        pendingRenameWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pendingRenameIndex == indexPath else { return }
            self.pendingRenameIndex = nil
            self.pendingRenameWorkItem = nil
            self.onRenameRequest?(indexPath, point)
        }
        pendingRenameWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let indexPath = indexPathForItem(at: point)
        if event.clickCount == 2, let indexPath {
            cancelPendingRename()
            cancelRubberBandSelection()
            onDoubleClick?(indexPath)
            return
        }
        if let indexPath {
            if event.clickCount == 1,
               selectionIndexPaths.contains(indexPath),
               event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
               let window = event.window {
                pendingRenameIndex = indexPath
                pendingRenamePoint = window.convertPoint(toScreen: event.locationInWindow)
            } else {
                pendingRenameIndex = nil
            }
            cancelRubberBandSelection()
            super.mouseDown(with: event)
            scheduleRenameIfNeeded()
            return
        }
        cancelPendingRename()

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

    private let iconContainer = NSView()
    private let iconView = NSImageView()
    private let nameLabel = ArchiveNameLabel(labelWithString: "")
    private var thumbnailTask: Task<Void, Never>?
    private var currentEntryID: String?
    private var currentName = ""
    private var hoverController: ArchiveHoverPreviewController?
    private var isEditHighlightedFlag = false

    override var isSelected: Bool {
        didSet {
            updateBackground()
        }
    }

    private func updateBackground() {
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        iconContainer.wantsLayer = true
        iconContainer.layer?.cornerRadius = 10
        iconContainer.layer?.cornerCurve = .continuous
        if isEditHighlightedFlag {
            iconContainer.layer?.backgroundColor = NSColor.systemGreen.withAlphaComponent(0.16).cgColor
        } else if isSelected {
            var selectedColor = OneZipTheme.nsSelectedIconTint
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                selectedColor = selectedColor.usingColorSpace(.deviceRGB) ?? selectedColor
            }
            iconContainer.layer?.backgroundColor = selectedColor.cgColor
        } else {
            iconContainer.layer?.backgroundColor = NSColor.clear.cgColor
        }
        let font = NSFont.systemFont(
            ofSize: 14,
            weight: isSelected ? .medium : .regular
        )
        nameLabel.font = font
        nameLabel.textColor = isSelected ? .white : OneZipTheme.nsTextPrimary
        nameLabel.isSelectedStyle = isSelected
        nameLabel.displayText = currentName
        nameLabel.needsDisplay = true
    }

    override func loadView() {
        let root = ArchiveCollectionRootView()
        root.wantsLayer = true
        iconContainer.translatesAutoresizingMaskIntoConstraints = false
        iconContainer.wantsLayer = true
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.wantsLayer = true
        iconView.layer?.cornerRadius = 8
        iconView.layer?.cornerCurve = .continuous
        iconView.layer?.masksToBounds = true
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.alignment = .center
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.maximumNumberOfLines = 1
        nameLabel.cell?.truncatesLastVisibleLine = true
        nameLabel.font = .systemFont(ofSize: 14)
        iconContainer.addSubview(iconView)
        root.addSubview(iconContainer)
        root.addSubview(nameLabel)
        let preferredIconSize = iconContainer.widthAnchor.constraint(equalToConstant: 112)
        preferredIconSize.priority = .defaultHigh
        let preferredImageSize = iconView.widthAnchor.constraint(equalToConstant: 100)
        preferredImageSize.priority = .defaultHigh
        NSLayoutConstraint.activate([
            iconContainer.topAnchor.constraint(equalTo: root.topAnchor),
            iconContainer.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            preferredIconSize,
            iconContainer.widthAnchor.constraint(equalTo: iconContainer.heightAnchor),
            iconContainer.widthAnchor.constraint(lessThanOrEqualToConstant: 112),
            iconContainer.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -4),
            iconContainer.widthAnchor.constraint(greaterThanOrEqualToConstant: 48),
            iconContainer.heightAnchor.constraint(lessThanOrEqualToConstant: 112),
            iconView.centerXAnchor.constraint(equalTo: iconContainer.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconContainer.centerYAnchor),
            preferredImageSize,
            iconView.widthAnchor.constraint(lessThanOrEqualToConstant: 100),
            iconView.heightAnchor.constraint(lessThanOrEqualToConstant: 100),
            iconView.widthAnchor.constraint(lessThanOrEqualTo: iconContainer.widthAnchor),
            iconView.heightAnchor.constraint(lessThanOrEqualTo: iconContainer.heightAnchor),
            iconView.widthAnchor.constraint(equalTo: iconView.heightAnchor),
            nameLabel.topAnchor.constraint(equalTo: iconContainer.bottomAnchor, constant: 8),
            nameLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 4),
            nameLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -4),
            nameLabel.heightAnchor.constraint(equalToConstant: 22)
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
        currentName = ""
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
        currentName = entry.displayName
        nameLabel.toolTip = entry.displayName
        let highlighted = model.isEditHighlighted(entry.path)
        isEditHighlightedFlag = highlighted
        updateBackground()
        view.toolTip = highlighted ? entry.displayPath + "（刚刚新增或替换）" : entry.displayPath
        iconView.contentTintColor = nil
        if entry.isDirectory {
            iconView.image = FolderIconRenderer.folderImage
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

enum FolderIconRenderer {
    static let folderImage: NSImage = {
        let image = NSImage(size: NSSize(width: 100, height: 100), flipped: false) { _ in
            let blue = NSColor(srgbRed: 0x5B / 255.0, green: 0x9C / 255.0, blue: 0xF2 / 255.0, alpha: 1)
            blue.setFill()
            let tab = NSBezierPath(
                roundedRect: NSRect(x: 9, y: 68, width: 38, height: 18),
                xRadius: 6,
                yRadius: 6
            )
            tab.fill()
            let body = NSBezierPath(
                roundedRect: NSRect(x: 7, y: 20, width: 86, height: 58),
                xRadius: 8,
                yRadius: 8
            )
            body.fill()
            NSColor.white.setFill()
            let line = NSBezierPath(
                roundedRect: NSRect(x: 7, y: 64, width: 86, height: 3),
                xRadius: 1.5,
                yRadius: 1.5
            )
            line.fill()
            return true
        }
        image.isTemplate = false
        return image
    }()
}

private final class ArchiveNameLabel: NSTextField {
    var isSelectedStyle = false {
        didSet { needsDisplay = true }
    }
    var displayText = "" {
        didSet {
            guard stringValue != displayText else { return }
            stringValue = displayText
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if isSelectedStyle, !displayText.isEmpty, currentEditor() == nil {
            let textSize = (displayText as NSString).size(withAttributes: [
                .font: font ?? NSFont.systemFont(ofSize: 14),
                .foregroundColor: NSColor.white
            ])
            let pillRect = NSRect(
                x: max(0, (bounds.width - textSize.width) / 2 - 8),
                y: max(0, (bounds.height - textSize.height) / 2 - 2),
                width: min(bounds.width, textSize.width + 16),
                height: textSize.height + 4
            )
            OneZipTheme.nsAccent.setFill()
            NSBezierPath(
                roundedRect: pillRect,
                xRadius: 5,
                yRadius: 5
            ).fill()
        }
        super.draw(dirtyRect)
    }
}

private final class CollectionRubberBandView: NSView {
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
