import AppKit
import OneZipCore

@MainActor
final class ArchiveContextMenuController: NSObject, NSMenuDelegate {
    private weak var model: AppModel?
    private var contextEntry: ArchiveEntry?
    private var contextColumnPath: String?
    private var actions: [String: () -> Void] = [:]

    init(model: AppModel) {
        self.model = model
    }

    func menu(for entry: ArchiveEntry?, columnPath: String? = nil) -> NSMenu {
        contextEntry = entry
        contextColumnPath = entry == nil ? columnPath : nil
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
            if model.searchActive {
                add(menu, "前往所在文件夹", action: { model.revealSelectedEntryInFolder() })
                menu.addItem(.separator())
            }
            if model.selection.contains(entry.id) {
                var quickActions: [FlowActionDescriptor] = []
                if let primary = model.primaryFlowAction {
                    quickActions.append(primary)
                }
                for action in model.alternateFlowActions
                    where !quickActions.contains(where: {
                        $0.kind == action.kind && $0.title == action.title
                    }) {
                    quickActions.append(action)
                }
                if !quickActions.isEmpty {
                    let submenu = NSMenu(title: "快速操作")
                    for action in quickActions {
                        add(submenu, action.title, action: {
                            model.performFlowAction(action.kind, for: entry)
                        })
                    }
                    let quickItem = NSMenuItem(
                        title: "快速操作",
                        action: nil,
                        keyEquivalent: ""
                    )
                    quickItem.submenu = submenu
                    menu.addItem(quickItem)
                    menu.addItem(.separator())
                }
            }
            if entry.isDirectory {
                add(menu, "打开文件夹", action: { model.enter(entry) })
            } else {
                add(menu, "预览", action: { model.preview(entry) })
                if model.canEditCurrentArchive && !entry.isDirectory {
                    add(menu, "用外部应用编辑（自动回写）…", enabled: !model.isBusy, action: {
                        model.editEntryWithExternalApp(entry)
                    })
                }
                if entry.isNestedArchive {
                    add(menu, "进入压缩包内容", action: {
                        model.openNestedArchive(entry)
                    })
                }
            }
            add(menu, "解压所选项目到…", action: {
                model.extractToChosenDirectory(selectionOnly: true)
            })
            if entry.fileExtension == "app" || entry.fileExtension == "pkg" {
                add(menu, entry.fileExtension == "app" ? "快速安装到应用程序…" : "安装软件包…", action: {
                    model.installArchiveApplication(entry: entry)
                })
            }
            add(
                menu,
                "分别压缩为单独压缩包…",
                enabled: !model.selection.isEmpty && !model.isBusy,
                action: { model.beginPerItemPackagingForSelectedEntries() }
            )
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
            add(menu, "分享所选…", action: { model.shareSelectedEntries() })
            add(menu, "在压缩包内定位", action: { model.locateEntryInFolder(entry) })
            add(menu, "显示简介…", action: { model.showInfo(for: entry) })
            return
        }

        let blankTargetPath = contextColumnPath
        add(
            menu,
            "新建文件夹…",
            enabled: model.canEditCurrentArchive && !model.isBusy,
            action: { model.createFolder(in: blankTargetPath) }
        )
        add(
            menu,
            "添加文件…",
            enabled: model.canEditCurrentArchive && !model.isBusy,
            action: { model.addFilesToCurrentArchive(to: blankTargetPath) }
        )
        add(
            menu,
            "粘贴",
            enabled: model.canPasteIntoArchive,
            action: { model.pasteIntoArchive(to: blankTargetPath) }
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
        menu.addItem(.separator())
        add(menu, "在访达中显示源文件", action: { model.revealSourceArchive() })
        add(menu, "拷贝源文件路径", action: {
            guard let archive = model.archive else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(archive.url.path, forType: .string)
        })
        add(menu, "共享压缩包…", action: { model.shareSourceArchive() })
        if model.archive?.isEncrypted == true {
            add(menu, "移除压缩包密码…", action: { model.removeArchivePassword() })
        }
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
