import Foundation

public enum BatchRenameMode: String, CaseIterable, Sendable {
    case format
    case replace
    case add

    public var title: String {
        switch self {
        case .format: return "格式"
        case .replace: return "替换文本"
        case .add: return "添加文本"
        }
    }
}

public enum BatchRenameNameFormat: String, CaseIterable, Sendable {
    case nameAndIndex
    case name
    case index

    public var title: String {
        switch self {
        case .nameAndIndex: return "名称和索引"
        case .name: return "名称"
        case .index: return "索引"
        }
    }
}

public enum BatchRenamePosition: String, CaseIterable, Sendable {
    case before
    case after

    public var title: String {
        switch self {
        case .before: return "名称之前"
        case .after: return "名称之后"
        }
    }
}

public struct BatchRenameRule: Sendable {
    public var mode: BatchRenameMode
    public var nameFormat: BatchRenameNameFormat
    public var namePosition: BatchRenamePosition
    public var customFormat: String
    public var startNumber: Int
    public var findText: String
    public var replacementText: String
    public var addedText: String
    public var addPosition: BatchRenamePosition

    public init(
        mode: BatchRenameMode = .format,
        nameFormat: BatchRenameNameFormat = .nameAndIndex,
        namePosition: BatchRenamePosition = .after,
        customFormat: String = "",
        startNumber: Int = 1,
        findText: String = "",
        replacementText: String = "",
        addedText: String = "",
        addPosition: BatchRenamePosition = .before
    ) {
        self.mode = mode
        self.nameFormat = nameFormat
        self.namePosition = namePosition
        self.customFormat = customFormat
        self.startNumber = startNumber
        self.findText = findText
        self.replacementText = replacementText
        self.addedText = addedText
        self.addPosition = addPosition
    }
}

public struct BatchRenamePlanItem: Identifiable, Sendable, Equatable {
    public let oldPath: String
    public let newPath: String

    public var id: String { oldPath }

    public init(oldPath: String, newPath: String) {
        self.oldPath = oldPath
        self.newPath = newPath
    }
}

public struct BatchRenamePlan: Sendable, Equatable {
    public let items: [BatchRenamePlanItem]
    public let errorMessage: String?

    public var isValid: Bool {
        errorMessage == nil
            && !items.isEmpty
            && items.contains { $0.oldPath != $0.newPath }
    }

    public init(items: [BatchRenamePlanItem], errorMessage: String? = nil) {
        self.items = items
        self.errorMessage = errorMessage
    }
}

public enum BatchRenamePlanner {
    public static func makePlan(
        entries: [ArchiveEntry],
        selectedPaths: Set<String>,
        rule: BatchRenameRule
    ) -> BatchRenamePlan {
        let selectedEntries = entries
            .filter { selectedPaths.contains($0.path) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        guard !selectedEntries.isEmpty else {
            return BatchRenamePlan(items: [], errorMessage: "没有选择要重命名的项目。")
        }

        let roots = selectedEntries.filter { entry in
            !selectedEntries.contains { parent in
                parent.path != entry.path
                    && entry.path.hasPrefix(parent.path + "/")
                    && parent.isDirectory
            }
        }
        let rootPaths = Set(roots.map(\.path))
        let existingPaths = Set(entries.map(\.path))
        var renameMap: [String: String] = [:]
        var planItems: [BatchRenamePlanItem] = []

        for (offset, entry) in roots.enumerated() {
            let sequence = offset > 0 && rule.startNumber > Int.max - offset
                ? Int.max : rule.startNumber + offset
            let rawName = transformedName(
                entry.name,
                isDirectory: entry.isDirectory,
                sequence: sequence,
                rule: rule
            )
            let newName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !newName.isEmpty,
                  !newName.contains("/"),
                  !newName.contains("\\") else {
                return BatchRenamePlan(
                    items: planItems,
                    errorMessage: "“\(entry.name)”生成的新名称无效。"
                )
            }
            let newPath = entry.parentPath.isEmpty
                ? newName
                : entry.parentPath + "/" + newName
            guard ArchivePathValidator.isSafe(newPath) else {
                return BatchRenamePlan(
                    items: planItems,
                    errorMessage: "“\(entry.name)”生成的新路径不安全。"
                )
            }
            renameMap[entry.path] = newPath
            planItems.append(BatchRenamePlanItem(oldPath: entry.path, newPath: newPath))
        }

        var finalPaths: [String] = []
        finalPaths.reserveCapacity(entries.count)
        for entry in entries {
            if let replacement = renameMap[entry.path] {
                finalPaths.append(replacement)
                continue
            }
            if let root = rootPaths
                .filter({ entry.path.hasPrefix($0 + "/") })
                .max(by: { $0.count < $1.count }),
               let replacement = renameMap[root] {
                finalPaths.append(replacement + entry.path.dropFirst(root.count))
            } else {
                finalPaths.append(entry.path)
            }
        }

        let counts = Dictionary(grouping: finalPaths, by: { ArchivePathValidator.collisionKey($0) })
            .mapValues(\.count)
        if let duplicate = counts.first(where: { $0.value > 1 }) {
            let sample = finalPaths.first { ArchivePathValidator.collisionKey($0) == duplicate.key } ?? duplicate.key
            return BatchRenamePlan(
                items: planItems,
                errorMessage: "重命名后存在重复路径：“\(sample)”。"
            )
        }
        if finalPaths.contains(where: {
            !existingPaths.contains($0) && ArchivePathValidator.isSafe($0) == false
        }) {
            return BatchRenamePlan(items: planItems, errorMessage: "批量重命名产生了不安全路径。")
        }
        return BatchRenamePlan(items: planItems)
    }

    private static func transformedName(
        _ name: String,
        isDirectory: Bool,
        sequence: Int,
        rule: BatchRenameRule
    ) -> String {
        // 扩展名始终保留，编号和添加文本都放在扩展名之前。
        let originalExtension = isDirectory ? "" : (name as NSString).pathExtension
        let stem = originalExtension.isEmpty
            ? name
            : (name as NSString).deletingPathExtension
        var result = stem
        switch rule.mode {
        case .format:
            let custom = rule.customFormat.trimmingCharacters(in: .whitespacesAndNewlines)
            let indexText = String(max(sequence, 0))
            switch rule.nameFormat {
            case .nameAndIndex:
                let base = custom.isEmpty ? stem : custom
                result = rule.namePosition == .before
                    ? "\(indexText) \(base)"
                    : "\(base) \(indexText)"
            case .name:
                result = custom.isEmpty ? stem : custom
            case .index:
                result = indexText
            }
        case .replace:
            if !rule.findText.isEmpty {
                result = stem.replacingOccurrences(
                    of: rule.findText,
                    with: rule.replacementText,
                    options: [.caseInsensitive]
                )
            }
        case .add:
            if !rule.addedText.isEmpty {
                result = rule.addPosition == .before
                    ? rule.addedText + stem
                    : stem + rule.addedText
            }
        }
        if originalExtension.isEmpty {
            return result
        }
        return result + "." + originalExtension
    }
}
