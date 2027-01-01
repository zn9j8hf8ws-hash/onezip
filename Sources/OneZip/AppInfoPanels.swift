import AppKit
import Foundation

@MainActor
enum AppInfoPanels {
    /// 打开项目反馈入口，由系统浏览器处理。
    static func openFeedback() {
        guard let url = URL(string: "https://github.com/zn9j8hf8ws-hash/onezip/issues/new") else { return }
        NSWorkspace.shared.open(url)
    }

    static func showShortcuts() {
        let alert = NSAlert()
        alert.messageText = "OneZip 快捷键"
        alert.informativeText = """
        ⌘O 打开压缩包 · ⇧⌘O 在新窗口打开
        ⌘N 创建压缩包 · ⇧⌘N 新建文件夹
        ⌘E 全部解压 · ⇧⌘E 解压所选项目
        ⌥⌘E 全部解压到… · ⇧⌥⌘E 解压所选项目到…
        ⌘A 全选 · ⌘X / ⌘C / ⌘V 剪切 / 拷贝 / 粘贴
        ⌘⌫ 删除 · ⌘↩ 原地重命名 · ⌥⌘R 批量重命名
        ⌘F 搜索 · ⌘↑ 上一级 · ⌘[ / ⌘] 后退 / 前进
        ⌘⌥I 显示/隐藏详情 · ⇧⌘. 显示/隐藏辅助项目
        空格 预览 · 回车 重命名
        """
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    static func showLicenses() {
        let resources = Bundle.main.resourceURL
        var sections: [String] = []
        for (title, file) in [
            ("7-Zip / 7zz", "7zip-License.txt"),
            ("libdeflate (native parallel ZIP)", "libdeflate-COPYING.txt"),
            ("XADMaster / unar / lsar", "XADMaster-License.txt")
        ] {
            if let url = resources?.appendingPathComponent(file),
               let text = try? String(contentsOf: url, encoding: .utf8) {
                sections.append("===== \(title) =====\n\n\(text)")
            }
        }
        let body = sections.isEmpty
            ? "未找到随应用附带的许可文件。"
            : sections.joined(separator: "\n\n")
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
        textView.isEditable = false
        textView.string = body
        textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.textContainerInset = NSSize(width: 10, height: 10)

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
        scroll.hasVerticalScroller = true
        scroll.documentView = textView

        let alert = NSAlert()
        alert.messageText = "开源许可"
        alert.informativeText = "OneZip 使用了以下开源组件，并遵循各自许可："
        alert.accessoryView = scroll
        alert.addButton(withTitle: "关闭")
        alert.runModal()
    }
}
