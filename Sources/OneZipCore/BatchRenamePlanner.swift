import Foundation

public enum BatchRenameCaseStyle: String, CaseIterable, Sendable {
    case unchanged
    case lowercase
    case uppercase
    case capitalized

    public var title: String {
        switch self {
        case .unchanged: return "保持原样"
        case .lowercase: return "小写"
        case .uppercase: return "大写"
        case .capitalized: return "首字母大写"
        }
    }
}

public struct BatchRenameRule: Sendable {
    public var findText: String
    public var replacementText: String
    public var prefix: String
    public var suffix: String
    public var numberingEnabled: Bool
    public var startNumber: Int
    public var numberDigits: Int
    public var preserveExtension: Bool
    public var caseStyle: BatchRenameCaseStyle
    public var caseSensitive: Bool

    public init(
        findText: String = "",
        replacementText: String = "",
        prefix: String = "",
        suffix: String = "",
        numberingEnabled: Bool = false,
        startNumber: Int = 1,
        numberDigits: Int = 1,
        preserveExtension: Bool = true,
        caseStyle: BatchRenameCaseStyle = .unchanged,
        caseSensitive: Bool = true
    ) {
        self.findText = findText
        self.replacementText = replacementText
        self.prefix = prefix
        self.suffix = suffix
        self.numberingEnabled = numberingEnabled
        self.startNumber = startNumber
        self.numberDigits = numberDigits
        self.preserveExtension = preserveExtension
        self.caseStyle = caseStyle
        self.caseSensitive = caseSensitive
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
        let originalExtension = isDirectory ? "" : (name as NSString).pathExtension
        let stem = rule.preserveExtension && !originalExtension.isEmpty
            ? (name as NSString).deletingPathExtension
            : name
        var result = stem
        if !rule.findText.isEmpty {
            result = result.replacingOccurrences(
                of: rule.findText,
                with: rule.replacementText,
                options: rule.caseSensitive ? [] : [.caseInsensitive]
            )
        }
        result = rule.prefix + result + rule.suffix
        if rule.numberingEnabled {
            let width = max(rule.numberDigits, 1)
            result += String(format: "%0\(width)d", max(sequence, 0))
        }
        switch rule.caseStyle {
        case .unchanged:
            break
        case .lowercase:
            result = result.lowercased()
        case .uppercase:
            result = result.uppercased()
        case .capitalized:
            result = result.capitalized
        }
        if rule.preserveExtension, !originalExtension.isEmpty {
            return result + "." + originalExtension
        }
        return result
    }
}
