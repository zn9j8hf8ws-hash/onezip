import AppKit

final class ArchiveSelectionTableView: NSTableView {
    var onDoubleClickRow: ((Int) -> Void)?
    var onRenameRow: ((Int, NSPoint) -> Void)?
    private var pendingRenameRow = -1
    private var pendingRenamePoint = NSPoint.zero
    var onDragEnded: ((NSDragOperation) -> Void)?
    var onContextMenu: ((Int?) -> NSMenu?)?
    private var selectionOrigin: NSPoint?
    private var initialSelection = IndexSet()
    private let rubberBandView = RubberBandSelectionView()

    private var pendingRenameWorkItem: DispatchWorkItem?

    private func cancelPendingRename() {
        pendingRenameWorkItem?.cancel()
        pendingRenameWorkItem = nil
        pendingRenameRow = -1
    }

    private func scheduleRenameIfNeeded() {
        guard pendingRenameRow >= 0, pendingRenameRow < numberOfRows else { return }
        let row = pendingRenameRow
        let point = pendingRenamePoint
        pendingRenameWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pendingRenameRow == row else { return }
            self.pendingRenameRow = -1
            self.pendingRenameWorkItem = nil
            self.onRenameRow?(row, point)
        }
        pendingRenameWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2 {
            cancelPendingRename()
            let clickedRow = row(at: point)
            if clickedRow >= 0 {
                onDoubleClickRow?(clickedRow)
                return
            }
        }
        let clickedRow = row(at: point)
        guard clickedRow == -1 else {
            if event.clickCount == 1,
               selectedRowIndexes.contains(clickedRow),
               event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
               let window = event.window {
                pendingRenameRow = clickedRow
                pendingRenamePoint = window.convertPoint(toScreen: event.locationInWindow)
            } else {
                cancelPendingRename()
            }
            super.mouseDown(with: event)
            // NSTableView 在 super.mouseDown 内部完成鼠标跟踪，mouseUp 不一定会回调；
            // 延迟到双击判定窗口之后再弹出重命名浮层。
            scheduleRenameIfNeeded()
            return
        }
        cancelPendingRename()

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
        selectionOrigin = nil
        initialSelection = IndexSet()
        rubberBandView.removeFromSuperview()
        super.mouseUp(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: point)
        return onContextMenu?(clickedRow >= 0 ? clickedRow : nil)
    }

    override func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        super.draggingSession(session, endedAt: screenPoint, operation: operation)
        onDragEnded?(operation)
    }
}

private final class RubberBandSelectionView: NSView {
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
