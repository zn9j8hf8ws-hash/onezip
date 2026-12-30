import AppKit
import SwiftUI

struct PasswordBookSettingsView: View {
    @ObservedObject private var book = PackagingPasswordBookStore.shared
    @AppStorage("passwordBookAutoSave") private var autoSave = true
    @AppStorage("passwordBookAutoUnlock") private var autoUnlock = true

    @State private var search = ""
    @State private var selection = Set<UUID>()
    @State private var revealed = Set<UUID>()
    @State private var editingEntry: PasswordBookEntry?
    @State private var showAdd = false
    @State private var masterMode: MasterSheetMode?
    @State private var unlockPassword = ""
    @State private var errorText: String?
    @State private var confirmReset = false
    @AppStorage("passwordBookIntroShown") private var introShown = false
    @State private var showIntro = false

    var body: some View {
        Group {
            SettingsSection("自动保存与自动解锁") {
                Toggle("成功打开加密压缩包或创建加密包后，自动保存到密码本", isOn: $autoSave)
                Toggle("打开加密压缩包时自动尝试密码本中已保存的密码", isOn: $autoUnlock)
                Text("密码本中的密码保存在系统钥匙串；不勾选自动保存时仍可在密码输入窗口手动勾选“保存到密码本”。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            SettingsSection("主密码保护") {
                if book.hasMasterPassword {
                    Text(book.isLocked ? "密码本当前已锁定。" : "已启用独立主密码，当前已解锁。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("修改主密码…") { masterMode = .change }
                        Button("立即锁定") { book.lock() }
                        Button("重置并清空…", role: .destructive) { confirmReset = true }
                    }
                    .controlSize(.small)
                } else {
                    Text("未设置主密码。设置后需要先解锁才能查看、复制、编辑和自动填入密码本。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("设置主密码…") { masterMode = .set }
                        .controlSize(.small)
                }
                if let notice = book.notice {
                    Text(notice).font(.caption).foregroundStyle(.secondary)
                }
                if let errorText {
                    Text(errorText).font(.caption).foregroundStyle(.red)
                }
            }

            if book.hasMasterPassword && book.isLocked {
                SettingsSection("解锁密码本") {
                    HStack {
                        SecureField("输入主密码", text: $unlockPassword)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { tryUnlock() }
                        Button("解锁") { tryUnlock() }
                    }
                    Button("使用 Touch ID / Apple Watch / 系统验证解锁") {
                        Task {
                            let ok = await book.unlockWithBiometrics()
                            if !ok { errorText = book.notice }
                        }
                    }
                    if !book.pendingEntries.isEmpty {
                        Text("锁定期间暂存了 \(book.pendingEntries.count) 条新密码，解锁后自动合并。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    Text("忘记主密码？只能重置主密码，重置会清空密码本中全部条目。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("重置主密码并清空…", role: .destructive) { confirmReset = true }
                        .controlSize(.small)
                }
            } else {
                SettingsSection("密码记录") {
                    if book.entries.isEmpty {
                        Text("密码本为空。可在下方添加，或在打开/创建加密压缩包时保存。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                            TextField("搜索名称或密码", text: $search)
                                .textFieldStyle(.plain)
                            if !search.isEmpty {
                                Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(6)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7))

                        let shown = book.search(search)
                        HStack {
                            Text("共 \(book.entries.count) 条" + (search.isEmpty ? "" : "，匹配 \(shown.count) 条") + (selection.isEmpty ? "" : "，已选 \(selection.count) 条"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(selection.count == shown.count && !shown.isEmpty ? "取消全选" : "全选") {
                                if selection.count == shown.count && !shown.isEmpty {
                                    selection.removeAll()
                                } else {
                                    selection = Set(shown.map(\.id))
                                }
                            }
                            .controlSize(.small)
                            Button("删除所选", role: .destructive) {
                                book.remove(ids: selection)
                                revealed.subtract(selection)
                                selection.removeAll()
                            }
                            .controlSize(.small)
                            .disabled(selection.isEmpty)
                        }

                        if shown.isEmpty {
                            Text("没有匹配的密码记录。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(shown) { entry in
                                HStack(spacing: 8) {
                                    Toggle("", isOn: Binding(
                                        get: { selection.contains(entry.id) },
                                        set: { on in
                                            if on { selection.insert(entry.id) } else { selection.remove(entry.id) }
                                        }
                                    ))
                                    .labelsHidden()
                                    .toggleStyle(.checkbox)
                                    Image(systemName: "key.fill").foregroundStyle(.secondary)
                                    Text(entry.name).lineLimit(1)
                                    Spacer()
                                    Text(revealed.contains(entry.id) ? entry.password : String(repeating: "•", count: max(4, min(12, entry.password.count))))
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                    Button {
                                        if revealed.contains(entry.id) { revealed.remove(entry.id) } else { revealed.insert(entry.id) }
                                    } label: {
                                        Image(systemName: revealed.contains(entry.id) ? "eye.slash" : "eye")
                                    }
                                    .buttonStyle(.plain)
                                    .help("查看/隐藏密码")
                                    Button {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(entry.password, forType: .string)
                                        book.notice = "已复制“\(entry.name)”的密码。"
                                    } label: {
                                        Image(systemName: "doc.on.doc")
                                    }
                                    .buttonStyle(.plain)
                                    .help("复制密码")
                                    Button { editingEntry = entry } label: {
                                        Image(systemName: "pencil")
                                    }
                                    .buttonStyle(.plain)
                                    .help("编辑")
                                    Button(role: .destructive) {
                                        book.remove(id: entry.id)
                                        selection.remove(entry.id)
                                        revealed.remove(entry.id)
                                    } label: {
                                        Image(systemName: "minus.circle").foregroundStyle(.red)
                                    }
                                    .buttonStyle(.plain)
                                    .help("删除")
                                }
                                Divider()
                            }
                        }
                    }
                    Button("添加密码记录…") { showAdd = true }
                        .controlSize(.small)
                }
            }
        }
        .sheet(isPresented: $showAdd) {
            PasswordBookEntryEditor(entry: nil)
        }
        .sheet(item: $editingEntry) { entry in
            PasswordBookEntryEditor(entry: entry)
        }
        .sheet(item: $masterMode) { mode in
            PasswordMasterEditor(mode: mode)
        }
        .confirmationDialog("重置主密码并清空密码本？", isPresented: $confirmReset) {
            Button("重置并清空全部记录", role: .destructive) {
                book.resetMasterPasswordAndClear()
                selection.removeAll()
                revealed.removeAll()
                unlockPassword = ""
                errorText = nil
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("此操作不可撤销：主密码会被移除，密码本中的全部密码都会删除。")
        }
        .onAppear {
            book.refreshMasterState()
            if !introShown {
                introShown = true
                showIntro = true
            }
        }
        .alert("密码本可以帮你记住压缩包密码", isPresented: $showIntro) {
            Button("知道了") {}
            Button("立即添加") { showAdd = true }
        } message: {
            Text("成功打开或创建加密压缩包后会自动保存密码（可在上方关闭）；打开加密包时会自动尝试匹配的密码。密码仅保存在本机系统钥匙串，可随时设置主密码锁定或删除记录。")
        }
        .onChange(of: search) { _, _ in selection.removeAll() }
    }

    private func tryUnlock() {
        guard !unlockPassword.isEmpty else {
            errorText = "请输入主密码。"
            return
        }
        if book.unlock(unlockPassword) {
            unlockPassword = ""
            errorText = nil
        } else {
            errorText = book.notice ?? "主密码不正确。"
        }
    }
}

private enum MasterSheetMode: String, Identifiable {
    case set
    case change
    var id: String { rawValue }
}

private struct PasswordBookEntryEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var book = PackagingPasswordBookStore.shared
    let entry: PasswordBookEntry?
    @State private var name = ""
    @State private var password = ""
    @State private var reveal = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(entry == nil ? "添加密码记录" : "编辑密码记录")
                .font(.headline)
            TextField("名称（如压缩包文件名）", text: $name)
                .textFieldStyle(.roundedBorder)
            HStack {
                if reveal {
                    TextField("密码", text: $password)
                        .textFieldStyle(.roundedBorder)
                } else {
                    SecureField("密码", text: $password)
                        .textFieldStyle(.roundedBorder)
                }
                Button {
                    reveal.toggle()
                } label: {
                    Image(systemName: reveal ? "eye.slash" : "eye")
                }
                .help("显示/隐藏密码")
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存") {
                    if let entry {
                        book.update(id: entry.id, name: name, password: password)
                    } else {
                        book.add(name: name, password: password)
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
            }
        }
        .padding(18)
        .frame(width: 360)
        .onAppear {
            name = entry?.name ?? ""
            password = entry?.password ?? ""
        }
    }
}

private struct PasswordMasterEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var book = PackagingPasswordBookStore.shared
    let mode: MasterSheetMode
    @State private var current = ""
    @State private var newPassword = ""
    @State private var confirm = ""
    @State private var errorText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(mode == .set ? "设置密码本主密码" : "修改主密码")
                .font(.headline)
            if mode == .change {
                SecureField("当前主密码", text: $current)
                    .textFieldStyle(.roundedBorder)
            }
            SecureField("新主密码（至少 4 个字符）", text: $newPassword)
                .textFieldStyle(.roundedBorder)
            SecureField("再次输入新主密码", text: $confirm)
                .textFieldStyle(.roundedBorder)
            if let errorText {
                Text(errorText).font(.caption).foregroundStyle(.red)
            }
            Text("主密码独立于压缩包密码，只用于锁定/解锁本机密码本；请妥善记住，忘了只能重置清空。")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存") {
                    guard newPassword.count >= 4 else {
                        errorText = "主密码至少需要 4 个字符。"
                        return
                    }
                    guard newPassword == confirm else {
                        errorText = "两次输入的新主密码不一致。"
                        return
                    }
                    let ok: Bool
                    if mode == .change {
                        ok = book.changeMasterPassword(current: current, new: newPassword)
                    } else {
                        ok = book.setMasterPassword(newPassword)
                    }
                    if ok { dismiss() } else { errorText = book.notice }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 360)
    }
}
