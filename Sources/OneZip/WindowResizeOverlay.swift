import AppKit
import SwiftUI

struct WindowResizeOverlay: NSViewRepresentable {
    var minimumWidth: CGFloat = OneZipWindowMetrics.minimumWidth
    var onResizeStateChanged: (Bool) -> Void = { _ in }

    func makeNSView(context: Context) -> NSView {
        let view = WindowResizeOverlayView()
        view.minimumWidth = minimumWidth
        view.onResizeStateChanged = onResizeStateChanged
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let overlay = view as? WindowResizeOverlayView else { return }
        overlay.minimumWidth = minimumWidth
        overlay.onResizeStateChanged = onResizeStateChanged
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
    var minimumWidth: CGFloat = OneZipWindowMetrics.minimumWidth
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

    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        edges(at: point).isEmpty ? nil : self
    }

    override func resetCursorRects() {
        guard let window else { return }
        let width = window.frame.width
        let height = window.frame.height
        let rects: [(NSRect, NSCursor)] = [
            (
                NSRect(
                    x: 0,
                    y: cornerThickness,
                    width: edgeThickness,
                    height: max(0, height - cornerThickness * 2)
                ),
                .resizeLeftRight
            ),
            (
                NSRect(
                    x: max(0, width - edgeThickness),
                    y: cornerThickness,
                    width: edgeThickness,
                    height: max(0, height - cornerThickness * 2)
                ),
                .resizeLeftRight
            ),
            (
                NSRect(
                    x: cornerThickness,
                    y: 0,
                    width: max(0, width - cornerThickness * 2),
                    height: edgeThickness
                ),
                .resizeUpDown
            ),
            (
                NSRect(
                    x: cornerThickness,
                    y: max(0, height - edgeThickness),
                    width: max(0, width - cornerThickness * 2),
                    height: edgeThickness
                ),
                .resizeUpDown
            ),
            (NSRect(x: 0, y: 0, width: cornerThickness, height: cornerThickness), .crosshair),
            (NSRect(x: width - cornerThickness, y: 0, width: cornerThickness, height: cornerThickness), .crosshair),
            (NSRect(x: 0, y: height - cornerThickness, width: cornerThickness, height: cornerThickness), .crosshair),
            (NSRect(x: width - cornerThickness, y: height - cornerThickness, width: cornerThickness, height: cornerThickness), .crosshair)
        ]
        for (windowRect, cursor) in rects {
            let viewRect = convert(windowRect, from: nil).intersection(bounds)
            if !viewRect.isEmpty {
                addCursorRect(viewRect, cursor: cursor)
            }
        }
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
        let minimumSize = NSSize(
            width: max(minimumWidth, OneZipWindowMetrics.minimumWidth),
            height: OneZipWindowMetrics.minimumHeight
        )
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
        // 只在窗口真正的外边缘响应缩放，避免标题栏/工具栏内部误触发。
        let windowPoint = convert(point, to: nil)
        let width = window?.frame.width ?? bounds.width
        let height = window?.frame.height ?? bounds.height
        var edges: ResizeEdges = []
        let inLeftEdge = windowPoint.x <= edgeThickness
        let inRightEdge = windowPoint.x >= width - edgeThickness
        let inBottomEdge = windowPoint.y <= edgeThickness
        let inTopEdge = windowPoint.y >= height - edgeThickness
        let inLeftCorner = windowPoint.x <= cornerThickness
        let inRightCorner = windowPoint.x >= width - cornerThickness
        let inBottomCorner = windowPoint.y <= cornerThickness
        let inTopCorner = windowPoint.y >= height - cornerThickness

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
