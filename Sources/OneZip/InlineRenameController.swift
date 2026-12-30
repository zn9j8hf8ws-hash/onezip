import AppKit
import OneZipCore
import SwiftUI

/// 可成为 key window 的无边框面板，保证输入框能获得键盘焦点与输入法支持。
final class InlineRenamePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 再次点按已选中的文件名时，在鼠标附近显示原地重命名输入框。
@MainActor
final class InlineRenameController: NSObject, NSTextFieldDelegate {
    static let shared = InlineRenameController()

    private var panel: InlineRenamePanel?
    private var field: NSTextField?
    private var entry: ArchiveEntry?
    private var onCommit: ((String) -> Void)?
    private var localMonitor: Any?
    private var isFinishing = false

    func begin(entry: ArchiveEntry, at screenPoint: NSPoint, onCommit: @escaping (String) -> Void) {
        cancel()
        self.entry = entry
        self.onCommit = onCommit
        isFinishing = false

        let width = max(240, min(560, CGFloat(entry.name.count) * 13 + 70))
        let panel = InlineRenamePanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 44),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.collectionBehavior = [.transient, .ignoresCycle]

        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 44))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        container.layer?.cornerRadius = 7
        container.layer?.borderWidth = 1
        container.layer?.borderColor = OneZipTheme.nsAccent.withAlphaComponent(0.8).cgColor

        let field = NSTextField(frame: NSRect(x: 8, y: 8, width: width - 16, height: 28))
        field.stringValue = entry.name
        field.isEditable = true
        field.isSelectable = true
        field.isBordered = false
        field.drawsBackground = false
        field.font = .systemFont(ofSize: 13)
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.wraps = false
        field.delegate = self
        container.addSubview(field)
        panel.contentView = container

        let screen = NSScreen.screens.first(where: { NSMouseInRect(screenPoint, $0.frame, false) }) ?? NSScreen.main
        var origin = NSPoint(x: screenPoint.x - 10, y: screenPoint.y - 48)
        if let bounds = screen?.frame {
            origin.x = min(max(origin.x, bounds.minX + 6), bounds.maxX - width - 6)
            origin.y = min(max(origin.y, bounds.minY + 6), bounds.maxY - 48)
        }
        panel.setFrameOrigin(origin)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeFirstResponder(field)

        self.panel = panel
        self.field = field

        DispatchQueue.main.async { [weak self, weak field, weak panel] in
            guard let self, let field, let panel, self.field === field, panel.isVisible else { return }
            panel.makeKey()
            panel.makeFirstResponder(field)
            field.selectText(nil)
            field.currentEditor()?.selectAll(nil)
        }

        // 点本应用内/其他应用的空白处：提交（有改动）或关闭。
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self, weak panel] event in
            guard let self, let panel else { return event }
            if event.window !== panel {
                Task { @MainActor in self.commit() }
            }
            return event
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commit()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancel()
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if let movement = obj.userInfo?["NSTextMovement"] as? Int, movement == NSCancelTextMovement {
            cancel()
        } else if panel != nil {
            commit()
        }
    }

    private func commit() {
        guard !isFinishing else { return }
        guard let field, let entry, let onCommit else { cancel(); return }
        let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let unchanged = value == entry.name
        cancel()
        if !unchanged, !value.isEmpty { onCommit(value) }
    }

    func cancel() {
        isFinishing = true
        if let localMonitor { NSEvent.removeMonitor(localMonitor); self.localMonitor = nil }
        panel?.orderOut(nil)
        panel = nil
        field = nil
        entry = nil
        onCommit = nil
        isFinishing = false
    }
}
