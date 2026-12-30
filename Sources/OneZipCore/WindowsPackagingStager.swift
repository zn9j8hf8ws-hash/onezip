import Foundation
#if canImport(Darwin)
import Darwin
#endif

public struct WindowsPackagingStage: Sendable {
    public let directory: URL
    public let itemNames: [String]
    public let renamedCount: Int
    public let filteredCount: Int
    public let skippedCount: Int
}

public enum WindowsPackagingStager {
    public static func stage(
        sources: [URL],
        filterAuxiliaryFiles: Bool,
        excludeRules: [ExcludeRule] = [],
        actions: [String: String] = [:],
        filterSpecialFiles: Bool = true,
        fileManager: FileManager = .default
    ) throws -> WindowsPackagingStage {
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("OneZipWindowsStage", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        var usedNames = Set<String>()
        var names: [String] = []
        var renamedCount = 0
        var filteredCount = 0
        var skippedCount = 0

        for source in sources {
            let relativePath = source.lastPathComponent
            if filterAuxiliaryFiles && isAuxiliary(source.lastPathComponent) {
                filteredCount += 1
                continue
            }
            if matchesExclude(name: source.lastPathComponent, rules: excludeRules) {
                filteredCount += 1
                continue
            }
            if filterSpecialFiles && isSpecialFile(source) {
                filteredCount += 1
                continue
            }
            let action = actions[relativePath] ?? "fix"
            if action == "skip" {
                skippedCount += 1
                continue
            }
            let baseName = action == "keep"
                ? source.lastPathComponent
                : sanitizeComponent(source.lastPathComponent)
            let targetName = uniqueName(baseName, usedNames: &usedNames)
            if targetName != source.lastPathComponent {
                renamedCount += 1
            }
            try copyItem(
                from: source,
                to: directory.appendingPathComponent(targetName),
                relativePath: relativePath,
                filterAuxiliaryFiles: filterAuxiliaryFiles,
                excludeRules: excludeRules,
                actions: actions,
                renamedCount: &renamedCount,
                filteredCount: &filteredCount,
                skippedCount: &skippedCount,
                fileManager: fileManager
            )
            names.append(targetName)
        }

        return WindowsPackagingStage(
            directory: directory,
            itemNames: names,
            renamedCount: renamedCount,
            filteredCount: filteredCount,
            skippedCount: skippedCount
        )
    }

    private static func matchesExclude(name: String, rules: [ExcludeRule]) -> Bool {
        rules.contains { ExcludeMatcher.matches(name: name, kind: $0.kind, pattern: $0.pattern) }
    }

    private static func caseKey(_ value: String) -> String {
        value.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
    }

    private static func isSpecialFile(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        let mode = info.st_mode & S_IFMT
        return mode == S_IFIFO || mode == S_IFSOCK || mode == S_IFCHR || mode == S_IFBLK
    }

    public static func sanitizeComponent(_ value: String) -> String {
        var result = value
            .replacingOccurrences(of: "\0", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let invalid = CharacterSet(charactersIn: "<>:\"/\\|?*")
            .union(.controlCharacters)
        result = result.unicodeScalars.map { scalar in
            invalid.contains(scalar) ? "_" : String(scalar)
        }.joined()

        while result.hasSuffix(" ") || result.hasSuffix(".") {
            result.removeLast()
        }
        if result.isEmpty {
            result = "_"
        }

        let stem = (result as NSString).deletingPathExtension
        let reserved = [
            "CON", "PRN", "AUX", "NUL",
            "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
            "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"
        ]
        if reserved.contains(stem.uppercased()) {
            result = "_" + result
        }
        return result
    }

    private static func copyItem(
        from source: URL,
        to destination: URL,
        relativePath: String,
        filterAuxiliaryFiles: Bool,
        excludeRules: [ExcludeRule],
        actions: [String: String],
        renamedCount: inout Int,
        filteredCount: inout Int,
        skippedCount: inout Int,
        fileManager: FileManager
    ) throws {
        let values = try source.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        if isSpecialFile(source) {
            filteredCount += 1
            try? fileManager.removeItem(at: destination)
            return
        }
        if values.isSymbolicLink == true {
            try fileManager.copyItem(at: source, to: destination)
            return
        }
        guard values.isDirectory == true else {
            try fileManager.copyItem(at: source, to: destination)
            return
        }

        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        let children = try fileManager.contentsOfDirectory(
            at: source,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        )
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        var usedNames = Set<String>()
        for child in children {
            let childRelative = relativePath + "/" + child.lastPathComponent
            if filterAuxiliaryFiles && isAuxiliary(child.lastPathComponent) {
                filteredCount += 1
                continue
            }
            if matchesExclude(name: child.lastPathComponent, rules: excludeRules) {
                filteredCount += 1
                continue
            }
            let action = actions[childRelative] ?? "fix"
            if action == "skip" {
                skippedCount += 1
                continue
            }
            let baseName = action == "keep"
                ? child.lastPathComponent
                : sanitizeComponent(child.lastPathComponent)
            let targetName = uniqueName(baseName, usedNames: &usedNames)
            if targetName != child.lastPathComponent {
                renamedCount += 1
            }
            try copyItem(
                from: child,
                to: destination.appendingPathComponent(targetName),
                relativePath: childRelative,
                filterAuxiliaryFiles: filterAuxiliaryFiles,
                excludeRules: excludeRules,
                actions: actions,
                renamedCount: &renamedCount,
                filteredCount: &filteredCount,
                skippedCount: &skippedCount,
                fileManager: fileManager
            )
        }
    }

    private static func uniqueName(_ name: String, usedNames: inout Set<String>) -> String {
        let caseKey = name.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        guard usedNames.contains(caseKey) else {
            usedNames.insert(caseKey)
            return name
        }

        let url = URL(fileURLWithPath: name)
        let stem = url.deletingPathExtension().lastPathComponent
        let fileExtension = url.pathExtension
        var index = 2
        while true {
            let candidate = fileExtension.isEmpty
                ? "\(stem) \(index)"
                : "\(stem) \(index).\(fileExtension)"
            let candidateKey = candidate.folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
            if !usedNames.contains(candidateKey) {
                usedNames.insert(candidateKey)
                return candidate
            }
            index += 1
        }
    }

    private static func isAuxiliary(_ name: String) -> Bool {
        ExcludeMatcher.isBuiltIn(name: name)
    }
}
