import AppKit
import Quartz

final class QuickLookCoordinator: NSResponder, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLookCoordinator()

    private var previewURL: URL?

    var isVisible: Bool {
        QLPreviewPanel.shared()?.isVisible == true
    }

    @discardableResult
    func preview(url: URL) -> Bool {
        previewURL = url
        guard let panel = QLPreviewPanel.shared() else { return false }
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        let wasVisible = panel.isVisible
        panel.makeKeyAndOrderFront(nil)
        if !wasVisible {
            panel.setContentSize(NSSize(width: 760, height: 560))
            panel.center()
            DispatchQueue.main.async {
                guard panel.isVisible else { return }
                panel.setContentSize(NSSize(width: 760, height: 560))
                panel.center()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                guard panel.isVisible else { return }
                panel.setContentSize(NSSize(width: 760, height: 560))
                panel.center()
            }
        }
        return true
    }

    func close() {
        QLPreviewPanel.shared()?.orderOut(nil)
        previewURL = nil
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewURL == nil ? 0 : 1
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        previewURL as NSURL?
    }
}
