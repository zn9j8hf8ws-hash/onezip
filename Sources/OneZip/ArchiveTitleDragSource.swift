import AppKit
import SwiftUI

/// 只响应按住 Option 的标题拖拽；不按 Option 时仍交给窗口背景移动窗口。
struct CommandArchiveDragOverlay: NSViewRepresentable {
    let fileURL: URL?

    func makeNSView(context: Context) -> CommandArchiveDragView {
        let view = CommandArchiveDragView()
        view.fileURL = fileURL
        return view
    }

    func updateNSView(_ nsView: CommandArchiveDragView, context: Context) {
        nsView.fileURL = fileURL
    }
}

final class CommandArchiveDragView: NSView, NSDraggingSource {
    var fileURL: URL?
    private var pendingDragEvent: NSEvent?
    private var mouseDownPoint: NSPoint = .zero

    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.option),
           let url = fileURL,
           url.isFileURL,
           FileManager.default.fileExists(atPath: url.path) {
            pendingDragEvent = event
            mouseDownPoint = convert(event.locationInWindow, from: nil)
            return
        }
        pendingDragEvent = nil
        window?.performDrag(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard pendingDragEvent != nil, let url = fileURL else {
            super.mouseDragged(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - mouseDownPoint.x, point.y - mouseDownPoint.y) >= 3 else {
            return
        }
        pendingDragEvent = nil
        let item = NSDraggingItem(pasteboardWriter: url.standardizedFileURL as NSURL)
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 44, height: 44)
        item.setDraggingFrame(
            NSRect(x: point.x - 22, y: point.y - 22, width: 44, height: 44),
            contents: icon
        )
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .pile
    }

    override func mouseUp(with event: NSEvent) {
        pendingDragEvent = nil
        super.mouseUp(with: event)
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        .copy
    }
}

extension AppModel {
    /// 当前已保存到磁盘的压缩包地址；草稿或文件已不存在时不可拖出。
    var commandDraggableArchiveURL: URL? {
        guard let archive = archive,
              !isDraftArchive,
              archive.url.isFileURL,
              FileManager.default.fileExists(atPath: archive.url.path) else {
            return nil
        }
        return archive.url.standardizedFileURL
    }
}
