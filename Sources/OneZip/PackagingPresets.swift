import AppKit
import CryptoKit
import Foundation
import LocalAuthentication
import OneZipCore
import Security
import SwiftUI

// MARK: - 预设数据结构

enum PackagingPasswordSource: String, Codable, CaseIterable, Identifiable {
    case none
    case fixed
    case passwordBook
    case ask

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "不设密码"
        case .fixed: return "固定密码"
        case .passwordBook: return "密码本"
        case .ask: return "每次询问"
        }
    }
}

enum PackagingDestinationMode: String, Codable, CaseIterable, Identifiable {
    case sameDirectory
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sameDirectory: return "源文件同目录"
        case .custom: return "指定文件夹"
        }
    }
}

enum PackagingSourceHandling: String, Codable, CaseIterable, Identifiable {
    case keep
    case trash

    var id: String { rawValue }

    var title: String {
        switch self {
        case .keep: return "保留源文件"
        case .trash: return "压缩成功后移到废纸篓"
        }
    }
}

enum PackagingFileCheckMode: String, Codable, CaseIterable, Identifiable {
    case off
    case fix

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "不检查"
        case .fix: return "检查并修正兼容性"
        }
    }
}

enum PackagingSplitMode: String, Codable, CaseIterable, Identifiable {
    case none
    case bySize
    case byCount

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "不分卷"
        case .bySize: return "按大小"
        case .byCount: return "按数量"
        }
    }
}

enum PackagingMode: String, Codable, CaseIterable, Identifiable {
    case merged
    case perItem

    var id: String { rawValue }

    var title: String {
        switch self {
        case .merged: return "合并为一个压缩包"
        case .perItem: return "每个项目单独一个压缩包"
        }
    }
}

struct PackagingSettings: Codable, Equatable {
    var format: ArchiveFormat = .zip
    var compressionLevel: CompressionLevel = .normal
    var packagingMode: PackagingMode = .merged
    var namingTemplate: String = PackagingNamingTemplate.originalToken
    var comment: String = ""
    var passwordSource: PackagingPasswordSource = .none
    var passwordBookName: String = ""
    var splitMode: PackagingSplitMode = .none
    var splitSizeBytes: Int64?
    var splitCount: Int = 2
    var excludePatterns: [String] = []
    var destinationMode: PackagingDestinationMode = .sameDirectory
    var customDestinationPath: String = ""
    var sourceHandling: PackagingSourceHandling = .keep
    var filenameCheck: PackagingFileCheckMode = .off
    var filterAuxiliaryFiles: Bool = true
    var windowsFriendlyNames: Bool = true

    static let splitSizePresets: [Int64] = [
        10 * 1024 * 1024,
        50 * 1024 * 1024,
        100 * 1024 * 1024,
        500 * 1024 * 1024,
        1024 * 1024 * 1024,
        4 * 1024 * 1024 * 1024
    ]

    mutating func normalize() {
        if format.isTarFamily {
            splitMode = .none
            splitSizeBytes = nil
            if passwordSource != .none { passwordSource = .none }
            passwordBookName = ""
        }
        if format == .tar {
            compressionLevel = .store
        }
        if splitMode == .byCount {
            splitCount = max(2, min(999, splitCount))
            splitSizeBytes = nil
        } else if splitMode == .bySize {
            if splitSizeBytes == nil { splitSizeBytes = PackagingSettings.splitSizePresets[1] }
        } else {
            splitSizeBytes = nil
        }
        if splitMode != .none && !format.supportsSplitVolumes {
            splitMode = .none
            splitSizeBytes = nil
        }
        if passwordSource != .fixed && passwordSource != .passwordBook {
            passwordBookName = passwordBookName.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// 根据分卷设置计算实际传给引擎的单卷字节数。
    func resolvedSplitVolumeSize(sources: [URL]) -> Int64? {
        guard format.supportsSplitVolumes else { return nil }
        switch splitMode {
        case .none:
            return nil
        case .bySize:
            return splitSizeBytes
        case .byCount:
            let total = PackagingSourceScanner.snapshots(sources).reduce(Int64(0)) { $0.saturatedAdding($1.totalSize) }
            return PackagingSourceScanner.splitVolumeSize(totalBytes: total, count: splitCount)
        }
    }
}

struct PackagingPreset: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var icon: String = "archivebox.fill"
    var color: String = "blue"
    var settings: PackagingSettings = PackagingSettings()
    var isDefault: Bool = false
    var isPinned: Bool = false
    var createdAt: Date = Date()
}

enum PresetAppearance {
    struct PaletteItem: Identifiable {
        let id: String
        let title: String
        let color: Color
        let hex: String
    }

    static let palette: [PaletteItem] = [
        PaletteItem(id: "blue", title: "蓝色", color: .blue, hex: "#0A84FF"),
        PaletteItem(id: "teal", title: "青色", color: .teal, hex: "#30B0C7"),
        PaletteItem(id: "green", title: "绿色", color: .green, hex: "#34C759"),
        PaletteItem(id: "orange", title: "橙色", color: .orange, hex: "#FF9F0A"),
        PaletteItem(id: "red", title: "红色", color: .red, hex: "#FF3B30"),
        PaletteItem(id: "pink", title: "粉色", color: .pink, hex: "#FF375F"),
        PaletteItem(id: "purple", title: "紫色", color: .purple, hex: "#AF52DE"),
        PaletteItem(id: "indigo", title: "靛蓝", color: .indigo, hex: "#5856D6"),
        PaletteItem(id: "brown", title: "棕色", color: .brown, hex: "#A2845E"),
        PaletteItem(id: "gray", title: "灰色", color: .gray, hex: "#8E8E93")
    ]

    static let icons: [(id: String, title: String)] = [
        ("archivebox.fill", "归档盒"),
        ("doc.zipper", "压缩包"),
        ("photo.on.rectangle", "照片"),
        ("folder.fill", "文件夹"),
        ("briefcase.fill", "合同/业务"),
        ("cart.fill", "发票/采购"),
        ("tray.and.arrow.down.fill", "下载"),
        ("square.and.arrow.up.fill", "分享"),
        ("laptopcomputer", "Mac"),
        ("pc", "Windows"),
        ("terminal.fill", "Linux/服务器"),
        ("arrow.down.right.and.arrow.up.left", "尽可能小"),
        ("film.fill", "视频"),
        ("book.fill", "学习资料"),
        ("lock.fill", "加密"),
        ("cloud.fill", "备份")
    ]

    static func color(named id: String) -> Color {
        palette.first { $0.id == id }?.color ?? .blue
    }

    static func hex(named id: String) -> String {
        palette.first { $0.id == id }?.hex ?? "#0A84FF"
    }
}

enum PackagingPurpose: String, Codable, CaseIterable, Identifiable {
    case general
    case windows
    case mac
    case smallest
    case linux

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "通用分享"
        case .windows: return "Windows 用户"
        case .mac: return "Mac 之间传递"
        case .smallest: return "尽可能小"
        case .linux: return "Linux 与服务器"
        }
    }

    var subtitle: String {
        switch self {
        case .general: return "使用默认格式与强度"
        case .windows: return "ZIP · 兼容 Windows 文件名"
        case .mac: return "保留 Mac 属性与扩展信息"
        case .smallest: return "ZIP/7Z · 极限压缩"
        case .linux: return "TAR 家族 · 不加密不分卷"
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "square.and.arrow.up"
        case .windows: return "pc"
        case .mac: return "laptopcomputer"
        case .smallest: return "arrow.down.right.and.arrow.up.left"
        case .linux: return "terminal.fill"
        }
    }

    func settings(defaults: UserDefaults = .standard) -> PackagingSettings {
        var settings = PackagingSettings()
        let configuredFormat = ArchiveFormat(rawValue: defaults.string(forKey: "defaultArchiveFormat") ?? "") ?? .zip
        let configuredLevel = CompressionLevel(rawValue: defaults.integer(forKey: "defaultCompressionLevel")) ?? .normal
        let configuredFilter = defaults.object(forKey: "defaultFilterAuxiliaryFiles") as? Bool ?? true
        let configuredWindows = defaults.object(forKey: "defaultWindowsFriendlyNames") as? Bool ?? true
        switch self {
        case .general:
            settings.format = configuredFormat
            settings.compressionLevel = configuredFormat == .tar ? .store : configuredLevel
            settings.filterAuxiliaryFiles = configuredFilter
            settings.windowsFriendlyNames = configuredWindows
            settings.filenameCheck = configuredWindows ? .fix : .off
        case .windows:
            settings.format = .zip
            settings.compressionLevel = .normal
            settings.filterAuxiliaryFiles = true
            settings.windowsFriendlyNames = true
            settings.filenameCheck = .fix
        case .mac:
            settings.format = .zip
            settings.compressionLevel = .normal
            settings.filterAuxiliaryFiles = false
            settings.windowsFriendlyNames = false
            settings.filenameCheck = .off
        case .smallest:
            settings.format = configuredFormat == .zip ? .zip : .sevenZip
            settings.compressionLevel = .maximum
            settings.filterAuxiliaryFiles = false
            settings.windowsFriendlyNames = false
            settings.filenameCheck = .off
        case .linux:
            settings.format = .tar
            settings.compressionLevel = .store
            settings.filterAuxiliaryFiles = true
            settings.windowsFriendlyNames = false
            settings.filenameCheck = .off
        }
        settings.normalize()
        return settings
    }

    /// 应用用途规则限制，返回提示文案（如有）。
    func constrained(_ input: PackagingSettings) -> (settings: PackagingSettings, note: String?) {
        var settings = input
        var note: String?
        switch self {
        case .smallest:
            if settings.format != .zip && settings.format != .sevenZip {
                settings.format = .sevenZip
                note = "“尽可能小”仅支持 ZIP 或 7Z，已切换为 7Z。"
            }
            settings.compressionLevel = .maximum
            settings.splitMode = .none
            _ = note
        case .linux:
            if !settings.format.isTarFamily {
                settings.format = .tar
                note = "Linux 与服务器仅支持 TAR 家族，已切换为 TAR。"
            }
            settings.passwordSource = .none
            settings.splitMode = .none
        default:
            break
        }
        if settings.format.isTarFamily {
            settings.passwordSource = .none
            settings.passwordBookName = ""
            settings.splitMode = .none
            settings.splitSizeBytes = nil
            if settings.format == .tar { settings.compressionLevel = .store }
        }
        settings.normalize()
        return (settings, note)
    }
}

enum PackagingPresetBuiltIn {
    static let purposes = PackagingPurpose.allCases
}

// MARK: - 密码本与预设密钥

struct PasswordBookEntry: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var password: String
}

@MainActor
final class PackagingPasswordBookStore: ObservableObject {
    static let shared = PackagingPasswordBookStore()
    @Published private(set) var entries: [PasswordBookEntry] = []
    @Published private(set) var pendingEntries: [PasswordBookEntry] = []
    @Published private(set) var isLocked = false
    @Published private(set) var hasMasterPassword = false
    @Published var notice: String?

    private let service = "local.liu.onezip.packaging-password-book"
    private let account = "book"
    private let pendingAccount = "pending"
    private let masterService = "local.liu.onezip.password-book-master"
    private let masterAccount = "master"

    private init() {
        refreshMasterState()
        load()
        pendingEntries = Self.readEntries(service: service, account: pendingAccount, dataKey: pendingAccount)
        if hasMasterPassword { isLocked = true }
    }

    func load() {
        entries = Self.readEntries(service: service, account: account, dataKey: account)
    }

    func save() {
        guard !isLocked || !hasMasterPassword else { return }
        Self.writeEntries(entries, service: service, account: account)
    }

    func refreshMasterState() {
        hasMasterPassword = Self.readKeychain(service: masterService, account: masterAccount) != nil
    }

    func add(name: String, password: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !password.isEmpty else { return }
        if isLocked && hasMasterPassword {
            if let index = pendingEntries.firstIndex(where: { $0.name == trimmed }) {
                pendingEntries[index].password = password
            } else {
                pendingEntries.append(PasswordBookEntry(name: trimmed, password: password))
            }
            Self.writeEntries(pendingEntries, service: service, account: pendingAccount)
            notice = "密码本已锁定：新密码已暂存，解锁后即可使用。"
            return
        }
        if let index = entries.firstIndex(where: { $0.name == trimmed }) {
            entries[index].password = password
        } else {
            entries.append(PasswordBookEntry(name: trimmed, password: password))
        }
        save()
        notice = "已保存到密码本。"
    }

    func update(id: UUID, name: String, password: String) {
        guard !isLocked || !hasMasterPassword else {
            notice = "密码本已锁定，请先解锁再编辑。"
            return
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !password.isEmpty,
              let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].name = trimmed
        entries[index].password = password
        save()
        notice = "已更新密码条目。"
    }

    func remove(id: UUID) {
        guard !isLocked || !hasMasterPassword else { return }
        entries.removeAll { $0.id == id }
        save()
    }

    func remove(ids: Set<UUID>) {
        guard !isLocked || !hasMasterPassword else { return }
        entries.removeAll { ids.contains($0.id) }
        save()
    }

    func removeAll() {
        entries.removeAll()
        save()
        notice = "已清空密码本。"
    }

    func password(named name: String) -> String? {
        guard !isLocked || !hasMasterPassword else { return nil }
        return entries.first { $0.name == name }?.password
    }

    func password(matchingArchiveName name: String) -> String? {
        guard !isLocked || !hasMasterPassword else { return nil }
        let lower = name.lowercased()
        let stem = (name as NSString).deletingPathExtension.lowercased()
        return entries.first(where: {
            let key = $0.name.lowercased()
            return lower.contains(key) || key.contains(stem)
        })?.password
    }

    func search(_ query: String) -> [PasswordBookEntry] {
        guard !isLocked || !hasMasterPassword else { return [] }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return entries }
        return entries.filter {
            $0.name.lowercased().contains(q) || $0.password.lowercased().contains(q)
        }
    }

    // MARK: 主密码保护

    static func hash(_ password: String) -> String {
        let digest = SHA256.hash(data: Data(("OneZip.PasswordBook.v1." + password).utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func setMasterPassword(_ password: String) -> Bool {
        guard password.count >= 4 else {
            notice = "主密码至少需要 4 个字符。"
            return false
        }
        Self.writeKeychain(Data(Self.hash(password).utf8), service: masterService, account: masterAccount)
        hasMasterPassword = true
        isLocked = false
        notice = "已设置密码本主密码。下次进入密码本需要解锁。"
        return true
    }

    func changeMasterPassword(current: String, new: String) -> Bool {
        guard hasMasterPassword else { return setMasterPassword(new) }
        guard Self.readKeychain(service: masterService, account: masterAccount) == Data(Self.hash(current).utf8) else {
            notice = "当前主密码不正确。"
            return false
        }
        return setMasterPassword(new)
    }

    func unlock(_ password: String) -> Bool {
        guard hasMasterPassword else { return true }
        guard Self.readKeychain(service: masterService, account: masterAccount) == Data(Self.hash(password).utf8) else {
            notice = "主密码不正确。"
            return false
        }
        isLocked = false
        mergePending()
        notice = "密码本已解锁。"
        return true
    }

    func unlockWithBiometrics() async -> Bool {
        guard hasMasterPassword else { return true }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            notice = "此设备未启用 Touch ID、Apple Watch 或系统密码验证。"
            return false
        }
        do {
            let ok = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "解锁 OneZip 密码本"
            )
            if ok {
                isLocked = false
                mergePending()
                notice = "已通过 Touch ID / Apple Watch / 系统验证解锁密码本。"
            }
            return ok
        } catch {
            notice = "生物识别或系统验证未通过。"
            return false
        }
    }

    func lock() {
        isLocked = true
        notice = "密码本已锁定。"
    }

    func resetMasterPasswordAndClear() {
        Self.deleteKeychain(service: masterService, account: masterAccount)
        hasMasterPassword = false
        isLocked = false
        entries.removeAll()
        pendingEntries.removeAll()
        Self.writeEntries([], service: service, account: account)
        Self.writeEntries([], service: service, account: pendingAccount)
        notice = "已重置主密码并清空密码本。"
    }

    private func mergePending() {
        guard !pendingEntries.isEmpty else { return }
        for item in pendingEntries {
            if let index = entries.firstIndex(where: { $0.name == item.name }) {
                entries[index].password = item.password
            } else {
                entries.append(item)
            }
        }
        pendingEntries.removeAll()
        Self.writeEntries([], service: service, account: pendingAccount)
        save()
    }

    // MARK: 钥匙串读写

    static func readEntries(service: String, account: String, dataKey: String) -> [PasswordBookEntry] {
        guard let data = readKeychain(service: service, account: account),
              let entries = try? JSONDecoder().decode([PasswordBookEntry].self, from: data) else {
            return []
        }
        return entries
    }

    static func writeEntries(_ entries: [PasswordBookEntry], service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        guard !entries.isEmpty,
              let data = try? JSONEncoder().encode(entries) else { return }
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(attributes as CFDictionary, nil)
    }

    private static func readKeychain(service: String, account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    private static func writeKeychain(_ data: Data, service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(attributes as CFDictionary, nil)
    }

    private static func deleteKeychain(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}


enum PresetSecretStore {
    private static let service = "local.liu.onezip.preset-password"

    static func password(for presetID: UUID) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: presetID.uuidString,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func save(_ password: String, for presetID: UUID) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: presetID.uuidString
        ]
        SecItemDelete(query as CFDictionary)
        guard !password.isEmpty else { return }
        var attributes = query
        attributes[kSecValueData as String] = Data(password.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(attributes as CFDictionary, nil)
    }

    static func remove(for presetID: UUID) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: presetID.uuidString
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - 预设存储

@MainActor
final class PackagingPresetStore: ObservableObject {
    static let shared = PackagingPresetStore()

    @Published var presets: [PackagingPreset] = []
    @Published var excludeRules: [ExcludeRule] = []

    private let presetsKey = "packagingPresets.v1"
    private let rulesKey = "packagingExcludeRules.v1"
    private let defaults = UserDefaults.standard

    private init() {
        load()
    }

    var defaultPreset: PackagingPreset? {
        if let idString = defaults.string(forKey: "defaultPackagingPresetID"),
           let id = UUID(uuidString: idString),
           let preset = presets.first(where: { $0.id == id }) {
            return preset
        }
        return presets.first(where: \.isDefault)
    }

    var pinnedCount: Int {
        presets.filter(\.isPinned).count
    }

    func load() {
        if let data = defaults.data(forKey: presetsKey),
           let decoded = try? JSONDecoder().decode([PackagingPreset].self, from: data) {
            presets = decoded
        } else {
            presets = []
        }
        if let data = defaults.data(forKey: rulesKey),
           let decoded = try? JSONDecoder().decode([ExcludeRule].self, from: data) {
            excludeRules = decoded
        }
    }

    func save() {
        if let data = try? JSONEncoder().encode(presets) {
            defaults.set(data, forKey: presetsKey)
        }
        if let data = try? JSONEncoder().encode(excludeRules) {
            defaults.set(data, forKey: rulesKey)
        }
    }

    @discardableResult
    func addPreset(_ preset: PackagingPreset) -> PackagingPreset {
        var copy = preset
        copy.settings.normalize()
        presets.append(copy)
        save()
        return copy
    }

    func update(_ preset: PackagingPreset) {
        guard let index = presets.firstIndex(where: { $0.id == preset.id }) else { return }
        var copy = preset
        copy.settings.normalize()
        presets[index] = copy
        if copy.isDefault {
            setDefault(id: copy.id)
        }
        save()
    }

    func duplicate(_ preset: PackagingPreset) -> PackagingPreset {
        var copy = preset
        copy.id = UUID()
        copy.name = preset.name + " 副本"
        copy.isDefault = false
        copy.isPinned = false
        copy.createdAt = Date()
        let originalPassword = PresetSecretStore.password(for: preset.id)
        if !originalPassword.isEmpty {
            PresetSecretStore.save(originalPassword, for: copy.id)
        }
        presets.append(copy)
        save()
        return copy
    }

    func delete(id: UUID) {
        presets.removeAll { $0.id == id }
        PresetSecretStore.remove(for: id)
        if defaults.string(forKey: "defaultPackagingPresetID") == id.uuidString {
            defaults.removeObject(forKey: "defaultPackagingPresetID")
        }
        if !presets.contains(where: \.isDefault), !presets.isEmpty {
            presets[0].isDefault = true
        }
        save()
    }

    func setDefault(id: UUID?) {
        for index in presets.indices {
            presets[index].isDefault = (presets[index].id == id)
        }
        if let id {
            defaults.set(id.uuidString, forKey: "defaultPackagingPresetID")
        } else {
            defaults.removeObject(forKey: "defaultPackagingPresetID")
        }
        save()
    }

    func togglePinned(id: UUID) -> Bool {
        guard let index = presets.firstIndex(where: { $0.id == id }) else { return false }
        if presets[index].isPinned {
            presets[index].isPinned = false
            save()
            return true
        }
        guard pinnedCount < 5 else { return false }
        presets[index].isPinned = true
        save()
        return true
    }

    func addExcludeRule(_ rule: ExcludeRule) {
        let pattern = ExcludeMatcher.normalized(pattern: rule.pattern, kind: rule.kind)
        guard !pattern.isEmpty else { return }
        if excludeRules.contains(where: { $0.pattern == pattern && $0.kind == rule.kind }) { return }
        excludeRules.append(ExcludeRule(id: rule.id, pattern: pattern, kind: rule.kind))
        save()
    }

    func removeExcludeRule(id: UUID) {
        excludeRules.removeAll { $0.id == id }
        save()
    }

    /// 把全局排除规则转为传给 7zz 的通配模式。
    func wildcardPatterns() -> [String] {
        excludeRules.map { rule in
            switch rule.kind {
            case .exact: return rule.pattern
            case .suffix:
                let suffix = ExcludeMatcher.normalized(pattern: rule.pattern, kind: .suffix)
                return "*" + suffix
            case .glob: return rule.pattern
            }
        }
    }

    func resolvePassword(for settings: PackagingSettings, presetID: UUID?, ask: () -> String?) -> String? {
        switch settings.passwordSource {
        case .none:
            return nil
        case .fixed:
            if let presetID {
                let stored = PresetSecretStore.password(for: presetID)
                if !stored.isEmpty { return stored }
            }
            return ask()
        case .passwordBook:
            if let password = PackagingPasswordBookStore.shared.password(named: settings.passwordBookName) {
                return password
            }
            return ask()
        case .ask:
            return ask()
        }
    }
}
