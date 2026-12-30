import AppKit
import SwiftUI

/// 自绘的红黄绿窗口按钮，固定在 58 高标题栏内垂直居中。
struct TrafficLightsView: NSViewRepresentable {
    func makeNSView(context: Context) -> TrafficLightsContainerView {
        TrafficLightsContainerView()
    }

    func updateNSView(_ nsView: TrafficLightsContainerView, context: Context) {
        nsView.refreshWindowState()
    }
}

final class TrafficLightsContainerView: NSView {
    private let closeButton = TrafficLightButton(kind: .close)
    private let minimizeButton = TrafficLightButton(kind: .minimize)
    private let zoomButton = TrafficLightButton(kind: .zoom)
    private var buttons: [TrafficLightButton] { [closeButton, minimizeButton, zoomButton] }
    private var observedWindow: NSWindow?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        closeButton.target = self
        closeButton.action = #selector(closeAction)
        minimizeButton.target = self
        minimizeButton.action = #selector(minimizeAction)
        zoomButton.target = self
        zoomButton.action = #selector(zoomAction)
        buttons.forEach { addSubview($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override var isOpaque: Bool { false }

    override func layout() {
        super.layout()
        let diameter: CGFloat = 14
        let spacing: CGFloat = 9
        let y = (bounds.height - diameter) / 2
        for (index, button) in buttons.enumerated() {
            button.frame = NSRect(
                x: CGFloat(index) * (diameter + spacing),
                y: y,
                width: diameter,
                height: diameter
            )
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview.map { convert(point, from: $0) } ?? point
        return buttons.first { $0.frame.contains(local) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        observedWindow = window
        if let window {
            let center = NotificationCenter.default
            center.addObserver(
                self,
                selector: #selector(windowStateChanged),
                name: NSWindow.didBecomeKeyNotification,
                object: window
            )
            center.addObserver(
                self,
                selector: #selector(windowStateChanged),
                name: NSWindow.didResignKeyNotification,
                object: window
            )
        }
        refreshWindowState()
    }

    @objc private func windowStateChanged() {
        refreshWindowState()
    }

    func refreshWindowState() {
        let active = window?.isKeyWindow ?? true
        buttons.forEach { button in
            button.isActiveWindow = active
            button.needsDisplay = true
        }
    }

    @objc private func closeAction() {
        window?.performClose(nil)
    }

    @objc private func minimizeAction() {
        window?.performMiniaturize(nil)
    }

    @objc private func zoomAction() {
        window?.performZoom(nil)
    }
}

private final class TrafficLightButton: NSButton {
    enum Kind {
        case close
        case minimize
        case zoom
    }

    let kind: Kind
    var isActiveWindow = true {
        didSet {
            if oldValue != isActiveWindow {
                needsDisplay = true
            }
        }
    }

    private var isHovering = false
    private var trackingArea: NSTrackingArea?

    init(kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        refusesFirstResponder = true
        setAccessibilityLabel(accessibilityTitle)
        toolTip = accessibilityTitle
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var accessibilityTitle: String {
        switch kind {
        case .close: return "关闭"
        case .minimize: return "最小化"
        case .zoom: return "缩放"
        }
    }

    private var symbolName: String {
        switch kind {
        case .close: return "xmark"
        case .minimize: return "minus"
        case .zoom: return "plus"
        }
    }

    private var baseColor: NSColor {
        switch kind {
        case .close:
            return NSColor(srgbRed: 1.0, green: 0.373, blue: 0.341, alpha: 1)
        case .minimize:
            return NSColor(srgbRed: 0.996, green: 0.737, blue: 0.180, alpha: 1)
        case .zoom:
            return NSColor(srgbRed: 0.157, green: 0.784, blue: 0.251, alpha: 1)
        }
    }

    override var acceptsFirstResponder: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        needsDisplay = true
    }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let active = window?.isKeyWindow ?? isActiveWindow
        let circleRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let fillColor: NSColor
        if !active {
            fillColor = NSColor(srgbRed: 0.793, green: 0.793, blue: 0.806, alpha: 1)
        } else if isHighlighted {
            fillColor = baseColor.blended(withFraction: 0.16, of: .black) ?? baseColor
        } else {
            fillColor = baseColor
        }

        let path = NSBezierPath(ovalIn: circleRect)
        fillColor.setFill()
        path.fill()

        NSColor.black.withAlphaComponent(active ? 0.13 : 0.08).setStroke()
        path.lineWidth = 0.75
        path.stroke()

        guard active, isHovering else { return }
        let pointSize: CGFloat = kind == .minimize ? 8 : 7
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .bold)
            .applying(.init(paletteColors: [NSColor.black.withAlphaComponent(0.55)]))
        guard let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return }
        let size = symbol.size
        let symbolRect = NSRect(
            x: (bounds.width - size.width) / 2,
            y: (bounds.height - size.height) / 2,
            width: size.width,
            height: size.height
        )
        symbol.draw(
            in: symbolRect,
            from: .zero,
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: nil
        )
    }
}