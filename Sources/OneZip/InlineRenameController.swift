import AppKit

enum InlineEditKind {
    case rename
    case newFolder
}

/// 一次原地编辑的宿主与位置信息：输入框直接挂到文件视图的滚动内容区里，不再另开白色浮层。
struct InlineEditAnchor {
    /// 挂载输入框的视图（通常是滚动视图的 contentView / 文件视图本身）。
    let hostView: NSView
    /// 输入框位置（hostView 坐标系）。
    let fieldRect: NSRect
    /// 新建文件夹占位图标的方形区域（hostView 坐标系），重命名时为 nil。
    let iconRect: NSRect?
    let alignment: NSTextAlignment
    let fontSize: CGFloat
    let textColor: NSColor
    /// 编辑开始前隐藏原名称标签，返回恢复显示的回调。
    let prepare: (() -> (() -> Void))?
}

/// 单项目管理器里的原地编辑输入框：用于重命名和新建文件夹。
/// 输入框没有边框和底色，直接替换名称位置；新建文件夹会同时在旁边显示文件夹图标。
@MainActor
final class InlineRenameController: NSObject, NSTextFieldDelegate {
    static let shared = InlineRenameController()

    private weak var hostView: NSView?
    private var field: NSTextField?
    private var iconView: NSImageView?
    private var errorLabel: NSTextField?
    private var anchor: InlineEditAnchor?
    private var validator: ((String) -> String?)?
    private var onCommit: ((String) -> Void)?
    private var restoreOriginalLabel: (() -> Void)?
    private weak var previousResponder: NSResponder?
    private var originalText = ""
    private var skipUnchanged = true
    private var localMonitor: Any?
    private var isFinishing = false

    func begin(
        initialText: String,
        anchor: InlineEditAnchor,
        skipUnchanged: Bool,
        validate: @escaping (String) -> String?,
        onCommit: @escaping (String) -> Void
    ) {
        cancel()
        guard let window = anchor.hostView.window else { return }
        self.anchor = anchor
        self.hostView = anchor.hostView
        self.originalText = initialText.trimmingCharacters(in: .whitespacesAndNewlines)
        self.skipUnchanged = skipUnchanged
        self.validator = validate
        self.onCommit = onCommit
        self.previousResponder = window.firstResponder
        self.restoreOriginalLabel = anchor.prepare?()

        if let iconRect = anchor.iconRect {
            let imageView = NSImageView(frame: iconRect)
            imageView.image = FolderIconRenderer.folderImage
            imageView.imageScaling = .scaleProportionallyUpOrDown
            imageView.imageAlignment = .alignCenter
            imageView.isEditable = false
            imageView.wantsLayer = true
            anchor.hostView.addSubview(imageView)
            self.iconView = imageView
        }

        let field = NSTextField(frame: anchor.fieldRect)
        field.stringValue = initialText
        field.isEditable = true
        field.isSelectable = true
        // 用系统圆角输入框：白底、细边框、圆角，和访达原地重命名的观感一致，
        // 同时保留图标的居中/列表的左对齐与相同字号，避免“只有文字没有输入框”。
        field.isBordered = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        field.focusRingType = .exterior
        field.textColor = anchor.textColor
        field.font = .systemFont(ofSize: anchor.fontSize)
        field.alignment = anchor.alignment
        field.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.lineBreakMode = .byTruncatingMiddle
        field.delegate = self
        anchor.hostView.addSubview(field)
        self.field = field

        window.makeFirstResponder(field)
        field.selectText(nil)
        field.currentEditor()?.selectAll(nil)

        DispatchQueue.main.async { [weak self, weak field, weak window] in
            guard let self, let field, let window, self.field === field else { return }
            window.makeFirstResponder(field)
            field.selectText(nil)
            field.currentEditor()?.selectAll(nil)
        }

        // 点本应用内的别处：提交（有改动）或关闭；校验失败时保持编辑状态。
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let host = self.hostView, let field = self.field else { return event }
            if event.window === host.window {
                let point = host.convert(event.locationInWindow, from: nil)
                var hitRect = field.frame.insetBy(dx: -3, dy: -3)
                if let icon = self.iconView {
                    hitRect = hitRect.union(icon.frame)
                }
                if hitRect.contains(point) {
                    return event
                }
            }
            Task { @MainActor in self.commit() }
            return event
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        clearError()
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
        // 只处理 Esc；失焦可能来自右键菜单关闭或切换窗口，不能据此取消重命名。
        if let movement = obj.userInfo?["NSTextMovement"] as? Int, movement == NSCancelTextMovement {
            cancel()
        }
    }

    private func commit() {
        guard !isFinishing else { return }
        guard let field else { cancel(); return }
        let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if skipUnchanged, value == originalText {
            cancel()
            return
        }
        if let message = validator?(value) {
            showError(message)
            return
        }
        let callback = onCommit
        cancel()
        callback?(value)
    }

    private func showError(_ message: String) {
        guard let hostView, let field else { return }
        let label: NSTextField
        if let existing = errorLabel {
            label = existing
        } else {
            let created = NSTextField(labelWithString: "")
            created.font = .systemFont(ofSize: 10.5)
            created.textColor = .systemRed
            created.backgroundColor = .clear
            created.isBordered = false
            created.drawsBackground = false
            created.lineBreakMode = .byTruncatingTail
            hostView.addSubview(created)
            errorLabel = created
            label = created
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: label.font ?? NSFont.systemFont(ofSize: 10.5)]
        let width = max(field.frame.width, min(320, (message as NSString).size(withAttributes: attributes).width + 6))
        let y: CGFloat
        if hostView.isFlipped {
            y = field.frame.maxY + 2
        } else {
            y = field.frame.minY - 17
        }
        label.stringValue = message
        label.frame = NSRect(x: field.frame.minX + 2, y: y, width: width, height: 15)
        label.isHidden = false
        field.textColor = .systemRed
        NSSound.beep()
    }

    private func clearError() {
        guard let field, let anchor = anchor else { return }
        errorLabel?.isHidden = true
        field.textColor = anchor.textColor
    }

    func cancel() {
        guard !isFinishing else { return }
        isFinishing = true
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        field?.removeFromSuperview()
        iconView?.removeFromSuperview()
        errorLabel?.removeFromSuperview()
        if let restoreOriginalLabel {
            restoreOriginalLabel()
        }
        if let previous = previousResponder as? NSView, previous.window != nil {
            previous.window?.makeFirstResponder(previous)
        }
        field = nil
        iconView = nil
        errorLabel = nil
        hostView = nil
        anchor = nil
        validator = nil
        onCommit = nil
        restoreOriginalLabel = nil
        previousResponder = nil
        isFinishing = false
    }
}
