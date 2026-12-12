import AppKit

final class ArchiveSelectionTableView: NSTableView {
    var onDoubleClickRow: ((Int) -> Void)?
    var onDragEnded: ((NSDragOperation) -> Void)?
    var onContextMenu: ((Int?) -> NSMenu?)?
    private var selectionOrigin: NSPoint?
    private var initialSelection = IndexSet()
    private let rubberBandView = RubberBandSelectionView()

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2 {
            let clickedRow = row(at: point)
            if clickedRow >= 0 {
                onDoubleClickRow?(clickedRow)
                return
            }
        }
        guard row(at: point) == -1 else {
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
