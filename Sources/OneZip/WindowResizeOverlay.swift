import AppKit
import SwiftUI

struct WindowResizeOverlay: NSViewRepresentable {
    var onResizeStateChanged: (Bool) -> Void = { _ in }

    func makeNSView(context: Context) -> NSView {
        let view = WindowResizeOverlayView()
        view.onResizeStateChanged = onResizeStateChanged
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? WindowResizeOverlayView)?.onResizeStateChanged =
            onResizeStateChanged
    }
}

private struct ResizeEdges: OptionSet {
    let rawValue: Int

    static let left = ResizeEdges(rawValue: 1 << 0)
    static let right = ResizeEdges(rawValue: 1 << 1)
    static let top = ResizeEdges(rawValue: 1 << 2)
    static let bottom = ResizeEdges(rawValue: 1 << 3)

    var cursor: NSCursor {
        let horizontal = contains(.left) || contains(.right)
        let vertical = contains(.top) || contains(.bottom)
        if horizontal && vertical {
            return .crosshair
        }
        return horizontal ? .resizeLeftRight : .resizeUpDown
    }
}

private final class WindowResizeOverlayView: NSView {
    var onResizeStateChanged: ((Bool) -> Void)?
    private let edgeThickness: CGFloat = 9
    private let cornerThickness: CGFloat = 22
    private var initialFrame = NSRect.zero
    private var initialMouse = NSPoint.zero
    private var activeEdges: ResizeEdges = []

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        edges(at: point).isEmpty ? nil : self
    }

    override func resetCursorRects() {
        let width = bounds.width
        let height = bounds.height
        addCursorRect(
            NSRect(
                x: 0,
                y: cornerThickness,
                width: edgeThickness,
                height: max(0, height - cornerThickness * 2)
            ),
            cursor: .resizeLeftRight
        )
        addCursorRect(
            NSRect(
                x: max(0, width - edgeThickness),
                y: cornerThickness,
                width: edgeThickness,
                height: max(0, height - cornerThickness * 2)
            ),
            cursor: .resizeLeftRight
        )
        addCursorRect(
            NSRect(
                x: cornerThickness,
                y: 0,
                width: max(0, width - cornerThickness * 2),
                height: edgeThickness
            ),
            cursor: .resizeUpDown
        )
        addCursorRect(
            NSRect(
                x: cornerThickness,
                y: max(0, height - edgeThickness),
                width: max(0, width - cornerThickness * 2),
                height: edgeThickness
            ),
            cursor: .resizeUpDown
        )

        let size = NSSize(width: cornerThickness, height: cornerThickness)
        addCursorRect(NSRect(origin: .zero, size: size), cursor: .crosshair)
        addCursorRect(
            NSRect(
                x: width - cornerThickness,
                y: 0,
                width: size.width,
                height: size.height
            ),
            cursor: .crosshair
        )
        addCursorRect(
            NSRect(
                x: 0,
                y: height - cornerThickness,
                width: size.width,
                height: size.height
            ),
            cursor: .crosshair
        )
        addCursorRect(
            NSRect(
                x: width - cornerThickness,
                y: height - cornerThickness,
                width: size.width,
                height: size.height
            ),
            cursor: .crosshair
        )
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        activeEdges = edges(at: point)
        guard !activeEdges.isEmpty, let window else {
            super.mouseDown(with: event)
            return
        }
        window.makeKeyAndOrderFront(nil)
        initialFrame = window.frame
        initialMouse = NSEvent.mouseLocation
        onResizeStateChanged?(true)
        activeEdges.cursor.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard !activeEdges.isEmpty, let window else {
            super.mouseDragged(with: event)
            return
        }
        applyResize(currentMouse: NSEvent.mouseLocation, to: window)
        activeEdges.cursor.set()
    }

    private func applyResize(currentMouse: NSPoint, to window: NSWindow) {
        let current = currentMouse
        let dx = current.x - initialMouse.x
        let dy = current.y - initialMouse.y
        let minimumSize = NSSize(width: 560, height: 400)
        var frame = initialFrame

        if activeEdges.contains(.left) {
            let maxX = initialFrame.maxX
            frame.origin.x = min(initialFrame.minX + dx, maxX - minimumSize.width)
            frame.size.width = maxX - frame.origin.x
        } else if activeEdges.contains(.right) {
            frame.size.width = max(minimumSize.width, initialFrame.width + dx)
        }

        if activeEdges.contains(.bottom) {
            let maxY = initialFrame.maxY
            frame.origin.y = min(initialFrame.minY + dy, maxY - minimumSize.height)
            frame.size.height = maxY - frame.origin.y
        } else if activeEdges.contains(.top) {
            frame.size.height = max(minimumSize.height, initialFrame.height + dy)
        }

        window.setFrame(frame, display: false)
    }

    override func mouseUp(with event: NSEvent) {
        guard !activeEdges.isEmpty else {
            super.mouseUp(with: event)
            return
        }
        finishResize()
        super.mouseUp(with: event)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            finishResize()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private func edges(at point: NSPoint) -> ResizeEdges {
        var edges: ResizeEdges = []
        let inLeftEdge = point.x <= edgeThickness
        let inRightEdge = point.x >= bounds.width - edgeThickness
        let inBottomEdge = point.y <= edgeThickness
        let inTopEdge = point.y >= bounds.height - edgeThickness
        let inLeftCorner = point.x <= cornerThickness
        let inRightCorner = point.x >= bounds.width - cornerThickness
        let inBottomCorner = point.y <= cornerThickness
        let inTopCorner = point.y >= bounds.height - cornerThickness

        if inLeftEdge || (inLeftCorner && (inTopCorner || inBottomCorner)) {
            edges.insert(.left)
        }
        if inRightEdge || (inRightCorner && (inTopCorner || inBottomCorner)) {
            edges.insert(.right)
        }
        if inBottomEdge || (inBottomCorner && (inLeftCorner || inRightCorner)) {
            edges.insert(.bottom)
        }
        if inTopEdge || (inTopCorner && (inLeftCorner || inRightCorner)) {
            edges.insert(.top)
        }
        return edges
    }

    private func finishResize() {
        guard !activeEdges.isEmpty else { return }
        activeEdges = []
        onResizeStateChanged?(false)
        window?.invalidateCursorRects(for: self)
    }
}
