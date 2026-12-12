import AppKit
import OneZipCore

@MainActor
final class ArchiveContextMenuController: NSObject, NSMenuDelegate {
    private weak var model: AppModel?
    private var contextEntry: ArchiveEntry?
    private var actions: [String: () -> Void] = [:]

    init(model: AppModel) {
        self.model = model
    }

    func menu(for entry: ArchiveEntry?) -> NSMenu {
        contextEntry = entry
        actions = [:]
        let menu = NSMenu()
        menu.delegate = self
        menu.setAccessibilityRole(.menu)
        menu.setAccessibilityLabel("OneZip 菜单")
        menuNeedsUpdate(menu)
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let model else { return }
        menu.removeAllItems()
        actions = [:]

        if let entry = contextEntry {
            if entry.isDirectory {
                add(menu, "打开文件夹", action: { model.enter(entry) })
            } else {
                add(menu, "预览", action: { model.preview(entry) })
                if entry.isNestedArchive {
                    add(menu, "进入压缩包内容", action: {
                        model.openNestedArchive(entry)
                    })
                }
            }
            add(menu, "解压所选项目到…", action: {
                model.extractToChosenDirectory(selectionOnly: true)
            })
            menu.addItem(.separator())
            add(
                menu,
                "剪切",
                enabled: model.canEditCurrentArchive && !model.isBusy,
                action: { model.cutSelectedEntries() }
            )
            add(
                menu,
                "复制",
                enabled: model.canEditCurrentArchive && !model.isBusy,
                action: { model.copySelectedEntries() }
            )
            add(
                menu,
                "粘贴",
                enabled: model.canPasteIntoArchive,
                action: { model.pasteIntoArchive() }
            )
            add(
                menu,
                "重命名…",
                enabled: model.canRenameSelectedEntry,
                action: { model.renameSelectedEntry() }
            )
            add(
                menu,
                "批量重命名…",
                enabled: model.canRenameArchiveEntries
                    && !model.selection.isEmpty
                    && !model.isBusy,
                action: { model.beginBatchRename() }
            )
            add(
                menu,
                "删除",
                enabled: model.canEditCurrentArchive
                    && !model.selection.isEmpty
                    && !model.isBusy,
                action: { model.deleteSelectedEntries() }
            )
            menu.addItem(.separator())
            add(menu, "拷贝压缩包内路径", action: { model.copyPath(entry) })
            add(menu, "拷贝解压后路径", action: {
                model.copyResolvedPath(for: entry)
            })
            add(menu, "显示简介…", action: { model.showInfo(for: entry) })
            return
        }

        add(
            menu,
            "新建文件夹…",
            enabled: model.canEditCurrentArchive && !model.isBusy,
            action: { model.createFolder() }
        )
        add(
            menu,
            "添加文件…",
            enabled: model.canEditCurrentArchive && !model.isBusy,
            action: { model.addFilesToCurrentArchive() }
        )
        add(
            menu,
            "粘贴",
            enabled: model.canPasteIntoArchive,
            action: { model.pasteIntoArchive() }
        )
        add(
            menu,
            "全选",
            enabled: !model.visibleEntries.isEmpty,
            action: { model.selectAllVisible() }
        )
        menu.addItem(.separator())
        add(menu, "全部解压到…", action: {
            model.extractToChosenDirectory(selectionOnly: false)
        })
        add(
            menu,
            "检查压缩包…",
            enabled: !model.isBusy,
            action: { model.checkCurrentArchive() }
        )
        add(menu, "重新读取", action: {
            if let archive = model.archive {
                Task { await model.openArchive(archive.url) }
            }
        })
    }

    @objc private func performAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        actions[id]?()
    }

    private func add(
        _ menu: NSMenu,
        _ title: String,
        enabled: Bool = true,
        action: @escaping () -> Void
    ) {
        let id = UUID().uuidString
        actions[id] = action
        let item = NSMenuItem(
            title: title,
            action: #selector(performAction(_:)),
            keyEquivalent: ""
        )
        item.target = self
        item.representedObject = id
        item.isEnabled = enabled
        item.setAccessibilityRole(.menuItem)
        item.setAccessibilityLabel(title)
        menu.addItem(item)
    }
}
