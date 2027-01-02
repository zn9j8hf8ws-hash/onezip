import AppKit
import SwiftUI

struct FinderMenuNode: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    var title: String
    var action: String?
    var children: [FinderMenuNode]? = nil

    var isSeparator: Bool { action == "separator" }
    var isSubmenu: Bool { children != nil }

    static func separator() -> FinderMenuNode {
        FinderMenuNode(title: "-", action: "separator")
    }
}

enum FinderMenuScene: String, CaseIterable, Identifiable {
    case files
    case archives
    case container

    var id: String { rawValue }
    var title: String {
        switch self {
        case .files: return "选中文件/文件夹"
        case .archives: return "选中压缩包"
        case .container: return "文件夹空白处"
        }
    }
}

struct FinderMenuActionDefinition: Identifiable {
    let id: String
    let title: String
    let systemImage: String

    static let all: [FinderMenuActionDefinition] = [
        .init(id: "browse", title: "用 OneZip 浏览", systemImage: "eye"),
        .init(id: "quick-extract", title: "快速解压到当前目录", systemImage: "arrow.down.doc"),
        .init(id: "quick-extract-to", title: "快速解压到…", systemImage: "folder"),
        .init(id: "compress-default", title: "用默认预设压缩", systemImage: "archivebox"),
        .init(id: "compress-pinned", title: "用固定预设压缩", systemImage: "pin"),
        .init(id: "compress-preset", title: "选择预设压缩…", systemImage: "square.stack.3d.up"),
        .init(id: "compress-choose", title: "压缩为…", systemImage: "slider.horizontal.3"),
        .init(id: "compress-each", title: "为每项单独压缩", systemImage: "square.grid.2x2"),
        .init(id: "extract-common", title: "解压到常用目录", systemImage: "folder.badge.plus"),
        .init(id: "verify", title: "检验压缩包", systemImage: "checkmark.seal"),
        .init(id: "copy-path", title: "拷贝路径", systemImage: "doc.on.doc"),
        .init(id: "share", title: "共享…", systemImage: "square.and.arrow.up")
    ]

    static func title(for action: String) -> String {
        all.first(where: { $0.id == action })?.title ?? action
    }
}

final class FinderMenuConfigStore: ObservableObject {
    static let shared = FinderMenuConfigStore()

    @Published var scenes: [FinderMenuScene: [FinderMenuNode]] = [:]
    @Published private(set) var savedScenes: [FinderMenuScene: [FinderMenuNode]] = [:]
    @Published var savedNotice: String?
    @Published var isFinderMenuEnabled: Bool = true {
        didSet {
            guard !isLoading, isFinderMenuEnabled != oldValue else { return }
            writeEnabledFile()
        }
    }
    private let defaultsKey = "finderMenuConfig.v1"
    private let enabledKey = "finderMenuEnabled"
    private var isLoading = true

    var configURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OneZip", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return support.appendingPathComponent("finder-menu.json")
    }

    /// 访达扩展运行在沙盒容器内，读取的是容器里的 Application Support；主应用同步写一份过去。
    var extensionConfigURL: URL {
        let support = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(
                "Library/Containers/local.liu.onezip.FinderSync/Data/Library/Application Support/OneZip",
                isDirectory: true
            )
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return support.appendingPathComponent("finder-menu.json")
    }

    private init() {
        load()
    }

    private var enabledConfigURL: URL {
        configURL.deletingLastPathComponent().appendingPathComponent("finder-menu-enabled.json")
    }

    private var extensionEnabledConfigURL: URL {
        extensionConfigURL.deletingLastPathComponent().appendingPathComponent("finder-menu-enabled.json")
    }

    static func defaults(for scene: FinderMenuScene) -> [FinderMenuNode] {
        switch scene {
        case .files:
            return [
                node("compress-default"),
                node("compress-pinned"),
                node("compress-preset"),
                node("compress-choose"),
                .separator(),
                node("compress-each"),
                .separator(),
                node("copy-path"),
                node("share")
            ]
        case .archives:
            return [
                node("browse"),
                node("quick-extract"),
                node("quick-extract-to"),
                node("verify"),
                .separator(),
                node("compress-default"),
                node("compress-each"),
                .separator(),
                node("copy-path"),
                node("share")
            ]
        case .container:
            return [
                node("compress-choose"),
                node("quick-extract-to"),
                node("extract-common")
            ]
        }
    }

    static func node(_ action: String) -> FinderMenuNode {
        FinderMenuNode(title: FinderMenuActionDefinition.title(for: action), action: action)
    }

    func load() {
        isLoading = true
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let decoded = try? JSONDecoder().decode([String: [FinderMenuNode]].self, from: data) {
            var result: [FinderMenuScene: [FinderMenuNode]] = [:]
            for scene in FinderMenuScene.allCases {
                result[scene] = decoded[scene.rawValue] ?? Self.defaults(for: scene)
            }
            scenes = result
        } else {
            resetToDefaults(save: false)
        }
        savedScenes = scenes
        isFinderMenuEnabled = UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
        // 启动/读取设置时不要写访达扩展容器：那是其他 App 的数据目录，会在打开压缩包时触发系统权限弹窗。
        // 只有用户真正保存访达菜单设置时才同步过去。
        isLoading = false
    }

    var hasUnsavedChanges: Bool {
        for scene in FinderMenuScene.allCases where (scenes[scene] ?? []) != (savedScenes[scene] ?? []) {
            return true
        }
        return false
    }

    func discardUnsavedChanges() {
        scenes = savedScenes
        savedNotice = "已放弃未保存的访达菜单更改。"
    }

    func resetToDefaults(save: Bool = true) {
        var result: [FinderMenuScene: [FinderMenuNode]] = [:]
        for scene in FinderMenuScene.allCases {
            result[scene] = Self.defaults(for: scene)
        }
        scenes = result
        if save {
            savedScenes = scenes
            persist()
            savedNotice = "已恢复默认访达菜单。"
        }
    }

    func save() {
        savedScenes = scenes
        persist()
        savedNotice = "访达菜单已保存，访达扩展会在下一次打开菜单时读取。"
        NotificationCenter.default.post(name: .finderMenuConfigChanged, object: nil)
    }

    private func persist() {
        var dict: [String: [FinderMenuNode]] = [:]
        for scene in FinderMenuScene.allCases {
            dict[scene.rawValue] = scenes[scene] ?? []
        }
        if let data = try? JSONEncoder().encode(dict) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
        writeSharedFile()
    }

    private func writeSharedFile() {
        var dict: [String: [FinderMenuNode]] = [:]
        for scene in FinderMenuScene.allCases {
            dict[scene.rawValue] = scenes[scene] ?? []
        }
        if let data = try? JSONEncoder().encode(dict) {
            try? data.write(to: configURL, options: .atomic)
            try? data.write(to: extensionConfigURL, options: .atomic)
        }
        writeEnabledFile()
    }

    private func writeEnabledFile() {
        UserDefaults.standard.set(isFinderMenuEnabled, forKey: enabledKey)
        let payload = ["enabled": isFinderMenuEnabled]
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: enabledConfigURL, options: .atomic)
        try? data.write(to: extensionEnabledConfigURL, options: .atomic)
    }
}

extension Notification.Name {
    static let finderMenuConfigChanged = Notification.Name("OneZip.finderMenuConfigChanged")
}

struct FinderMenuEditorView: View {
    @ObservedObject var store = FinderMenuConfigStore.shared
    @State private var scene: FinderMenuScene = .files
    @State private var selection: FinderMenuNode.ID?
    @State private var pendingDeleteAll = false

    private var nodes: [FinderMenuNode] {
        get { store.scenes[scene] ?? [] }
        set { store.scenes[scene] = newValue }
    }

    var body: some View {
        SettingsSection("自定义访达右键菜单") {
            Picker("编辑场景", selection: $scene) {
                ForEach(FinderMenuScene.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)

            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("当前菜单（可拖动排序）").font(.caption).foregroundStyle(.secondary)
                    List(selection: $selection) {
                        ForEach(Array(nodes.enumerated()), id: \.element.id) { index, node in
                            HStack {
                                if node.isSeparator {
                                    Text("──────── 分隔线").foregroundStyle(.secondary)
                                } else if node.isSubmenu {
                                    Image(systemName: "folder")
                                    Text("子菜单：\(node.title)")
                                } else {
                                    Image(systemName: FinderMenuActionDefinition.all.first(where: { $0.id == node.action })?.systemImage ?? "menubar.rectangle")
                                    Text(node.title)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                            .tag(node.id)
                            .draggable("node:\(node.id)")
                            .dropDestination(for: String.self) { items, _ in
                                handleDrop(items, at: index)
                            }
                        }
                        .onMove { source, destination in
                            var copy = nodes
                            copy.move(fromOffsets: source, toOffset: destination)
                            store.scenes[scene] = copy
                        }
                    }
                    .frame(height: 250)
                    HStack {
                        Button("移除所选") {
                            guard let selection, let index = nodes.firstIndex(where: { $0.id == selection }) else { return }
                            var copy = nodes
                            copy.remove(at: index)
                            store.scenes[scene] = copy
                            self.selection = nil
                        }
                        .disabled(selection == nil)
                        Button("添加分隔线") {
                            store.scenes[scene] = nodes + [.separator()]
                        }
                        Button("添加子菜单") {
                            let child = FinderMenuNode(title: "子菜单", action: nil, children: [FinderMenuConfigStore.node("copy-path")])
                            store.scenes[scene] = nodes + [child]
                        }
                        Spacer()
                        Button("恢复默认") { pendingDeleteAll = true }
                    }
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 6) {
                    Text("可用项目（点击添加，或拖入左侧；把左侧项目拖到这里可移除）")
                        .font(.caption).foregroundStyle(.secondary)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(FinderMenuActionDefinition.all) { item in
                                Button {
                                    store.scenes[scene] = nodes + [FinderMenuConfigStore.node(item.id)]
                                } label: {
                                    Label(item.title, systemImage: item.systemImage)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.borderless)
                                .draggable("action:\(item.id)")
                            }
                        }
                    }
                    .frame(height: 250)
                    .dropDestination(for: String.self) { items, _ in
                        guard let payload = items.first, payload.hasPrefix("node:") else { return false }
                        let id = String(payload.dropFirst("node:".count))
                        guard let index = nodes.firstIndex(where: { $0.id == id }) else { return false }
                        var copy = nodes
                        copy.remove(at: index)
                        store.scenes[scene] = copy
                        if selection == id { selection = nil }
                        return true
                    }
                }
                .frame(width: 230)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("菜单预览").font(.caption).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(store.scenes[scene] ?? []) { node in
                        if node.isSeparator {
                            Divider()
                        } else if node.isSubmenu {
                            Label(node.title, systemImage: "chevron.right")
                        } else {
                            Text(node.title)
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack {
                if store.hasUnsavedChanges {
                    Label("有未保存的更改", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if let notice = store.savedNotice {
                    Text(notice).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("放弃更改") { store.discardUnsavedChanges() }
                    .disabled(!store.hasUnsavedChanges)
                Button("保存菜单") { store.save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!store.hasUnsavedChanges)
            }
        }
        .confirmationDialog("恢复默认访达菜单？", isPresented: $pendingDeleteAll) {
            Button("恢复默认", role: .destructive) { store.resetToDefaults() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("三个场景的自定义菜单都会恢复为默认项。")
        }
    }

    private func handleDrop(_ items: [String], at index: Int) -> Bool {
        guard let payload = items.first else { return false }
        var copy = nodes
        if payload.hasPrefix("action:") {
            let action = String(payload.dropFirst("action:".count))
            guard FinderMenuActionDefinition.all.contains(where: { $0.id == action }) else { return false }
            let insertion = min(max(0, index), copy.count)
            copy.insert(FinderMenuConfigStore.node(action), at: insertion)
            store.scenes[scene] = copy
            return true
        }
        if payload.hasPrefix("node:") {
            let id = String(payload.dropFirst("node:".count))
            guard let from = copy.firstIndex(where: { $0.id == id }) else { return false }
            guard from != index else { return false }
            let moved = copy.remove(at: from)
            let insertion = min(max(0, index), copy.count)
            copy.insert(moved, at: insertion)
            store.scenes[scene] = copy
            return true
        }
        return false
    }
}

struct FinderMenuEditorView_Previews: PreviewProvider {
    static var previews: some View {
        FinderMenuEditorView()
            .frame(width: 820, height: 600)
    }
}
