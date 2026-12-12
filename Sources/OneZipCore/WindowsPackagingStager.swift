import Foundation

public struct WindowsPackagingStage: Sendable {
    public let directory: URL
    public let itemNames: [String]
    public let renamedCount: Int
    public let filteredCount: Int
}

public enum WindowsPackagingStager {
    public static func stage(
        sources: [URL],
        filterAuxiliaryFiles: Bool,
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

        for source in sources {
            if filterAuxiliaryFiles && isAuxiliary(source.lastPathComponent) {
                filteredCount += 1
                continue
            }
            let sanitized = sanitizeComponent(source.lastPathComponent)
            let unique = uniqueName(sanitized, usedNames: &usedNames)
            if unique != source.lastPathComponent {
                renamedCount += 1
            }
            try copyItem(
                from: source,
                to: directory.appendingPathComponent(unique),
                filterAuxiliaryFiles: filterAuxiliaryFiles,
                renamedCount: &renamedCount,
                filteredCount: &filteredCount,
                fileManager: fileManager
            )
            names.append(unique)
        }

        return WindowsPackagingStage(
            directory: directory,
            itemNames: names,
            renamedCount: renamedCount,
            filteredCount: filteredCount
        )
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
        filterAuxiliaryFiles: Bool,
        renamedCount: inout Int,
        filteredCount: inout Int,
        fileManager: FileManager
    ) throws {
        let values = try source.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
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
            if filterAuxiliaryFiles && isAuxiliary(child.lastPathComponent) {
                filteredCount += 1
                continue
            }
            let sanitized = sanitizeComponent(child.lastPathComponent)
            let unique = uniqueName(sanitized, usedNames: &usedNames)
            if unique != child.lastPathComponent {
                renamedCount += 1
            }
            try copyItem(
                from: child,
                to: destination.appendingPathComponent(unique),
                filterAuxiliaryFiles: filterAuxiliaryFiles,
                renamedCount: &renamedCount,
                filteredCount: &filteredCount,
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
        let lower = name.lowercased()
        return lower == "__macosx"
            || lower == ".ds_store"
            || lower == "thumbs.db"
            || lower == "desktop.ini"
            || lower.hasPrefix("._")
            || lower == ".spotlight-v100"
            || lower == ".trashes"
            || lower == ".fseventsd"
            || lower == ".temporaryitems"
    }
}
