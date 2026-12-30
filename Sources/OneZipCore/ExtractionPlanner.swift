import Foundation

/// 解压筛选：去掉系统附属文件、卷索引、DMG 布局辅助项目，同时保留用户明确选中/隐藏文件和 App 包。
public enum ExtractionFilter {
    private static let junkNames: Set<String> = [
        ".DS_Store", "Thumbs.db", "desktop.ini", "Icon\r",
        ".VolumeIcon.icns", ".fseventsd", ".Spotlight-V100", ".Trashes",
        ".TemporaryItems", ".DocumentRevisions-V100", ".com.apple.timemachine.donotpresent"
    ]

    public static func isJunk(path: String, explicitlySelected: Bool = false, userHidden: Bool = false, insideAppBundle: Bool = false) -> Bool {
        if explicitlySelected || userHidden || insideAppBundle { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if parts.contains(where: { $0.lowercased().hasSuffix(".app") }) { return false }
        if parts.contains("__MACOSX") { return true }
        if parts.contains(".Trashes") || parts.contains(".fseventsd") || parts.contains(".Spotlight-V100") { return true }
        guard let leaf = parts.last else { return false }
        if leaf.hasPrefix("._") || junkNames.contains(leaf) { return true }
        if leaf == ".background" || leaf == "Applications" && parts.count == 1 { return false }
        return false
    }

    public static func filteredEntries(_ entries: [ArchiveEntry], preservedPaths: Set<String> = [], showHidden: Bool = false) -> (entries: [ArchiveEntry], removedCount: Int) {
        let appBundleRoots = Set(entries.filter { $0.isDirectory && $0.name.lowercased().hasSuffix(".app") }.map(\.path))
        var kept: [ArchiveEntry] = []
        var removed = 0
        for entry in entries {
            let explicit = preservedPaths.contains(entry.path) || preservedPaths.contains(where: { entry.path.hasPrefix($0 + "/") })
            let hidden = showHidden && entry.name.hasPrefix(".")
            let inApp = appBundleRoots.contains { entry.path == $0 || entry.path.hasPrefix($0 + "/") }
            if isJunk(path: entry.path, explicitlySelected: explicit, userHidden: hidden, insideAppBundle: inApp) {
                removed += 1
            } else {
                kept.append(entry)
            }
        }
        return (kept, removed)
    }
}

/// 分卷路径解析与缺失核对。
public enum SplitVolumeResolver {
    public static func isSplitVolume(_ url: URL) -> Bool {
        splitBase(for: url) != nil
    }

    public static func splitBase(for url: URL) -> (base: URL, startSuffix: String)? {
        let ext = url.pathExtension.lowercased()
        let stem = url.deletingPathExtension()
        if ext.count == 3, ext.allSatisfy(\.isNumber), let n = Int(ext), n >= 1, n <= 999 {
            let baseExt = stem.pathExtension.lowercased()
            if baseExt == "z" || baseExt == "r" { return nil }
            return (stem, String(format: ".%03d", n))
        }
        if (ext.hasPrefix("z") || ext.hasPrefix("r")), ext.count == 3, let n = Int(ext.dropFirst()), n >= 1, n <= 99 {
            let base = stem.deletingPathExtension()
            return (base, "." + ext)
        }
        return nil
    }

    /// 返回从首卷开始缺失的卷路径；非分卷或完整时返回空数组。
    public static func missingVolumes(for url: URL) -> [URL] {
        let fm = FileManager.default
        let ext = url.pathExtension.lowercased()
        if ext.count == 3, ext.allSatisfy(\.isNumber), let number = Int(ext), (1...999).contains(number) {
            let base = url.deletingPathExtension()
            let existing: [Int: URL] = {
                var map: [Int: URL] = [:]
                for n in 1...999 {
                    let candidate = base.appendingPathExtension(String(format: "%03d", n))
                    if fm.fileExists(atPath: candidate.path) { map[n] = candidate }
                }
                return map
            }()
            guard let maxNumber = existing.keys.max() else { return [base.appendingPathExtension("001")] }
            return (1...maxNumber).compactMap { existing[$0] == nil ? base.appendingPathExtension(String(format: "%03d", $0)) : nil }
        }
        if (ext.hasPrefix("z") || ext.hasPrefix("r")), ext.count == 3, let number = Int(ext.dropFirst()), number >= 1 {
            let base = url.deletingPathExtension()
            let prefix = ext.hasPrefix("z") ? "z" : "r"
            let start = prefix == "r" ? 0 : 1
            var existing: [Int: URL] = [:]
            for n in start...99 {
                let candidate = base.appendingPathExtension(String(format: "%@%02d", prefix, n))
                if fm.fileExists(atPath: candidate.path) { existing[n] = candidate }
            }
            guard let maxNumber = existing.keys.max() else { return [base.appendingPathExtension(String(format: "%@%02d", prefix, start))] }
            return (start...maxNumber).compactMap { existing[$0] == nil ? base.appendingPathExtension(String(format: "%@%02d", prefix, $0)) : nil }
        }
        return []
    }
}

/// 解压结果整理：单个项目保留原名，多项放进压缩包同名文件夹，重名自动编号。
public enum ExtractionOrganizer {
    public struct TopLevel: Equatable {
        public let name: String
        public let isDirectory: Bool
    }

    public enum Plan: Equatable {
        case empty
        case single(TopLevel)
        case multiple([TopLevel])
    }

    public static func plan(topLevel: [TopLevel]) -> Plan {
        if topLevel.isEmpty { return .empty }
        if topLevel.count == 1 { return .single(topLevel[0]) }
        return .multiple(topLevel)
    }

    public static func uniqueURL(named name: String, in parent: URL, fileManager: FileManager = .default) -> URL {
        let safe = ArchiveNameSanitizer.filesystemName(name)
        var candidate = parent.appendingPathComponent(safe)
        guard fileManager.fileExists(atPath: candidate.path) else { return candidate }
        let ns = safe as NSString
        let ext = ns.pathExtension
        let stem = ext.isEmpty ? safe : ns.deletingPathExtension
        var index = 2
        while fileManager.fileExists(atPath: candidate.path) {
            let nextName = ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)"
            candidate = parent.appendingPathComponent(nextName)
            index += 1
        }
        return candidate
    }

    /// 把临时目录里的顶层结果移动到目标父目录，返回最终结果位置。
    public static func apply(
        staging: URL,
        archiveBaseName: String,
        destinationParent: URL,
        excludeNames: Set<String> = [],
        fileManager: FileManager = .default
    ) throws -> URL {
        let children = try fileManager.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil, options: [])
            .filter { !excludeNames.contains($0.lastPathComponent) }
        let top = children.map { TopLevel(name: $0.lastPathComponent, isDirectory: (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false) }
        try fileManager.createDirectory(at: destinationParent, withIntermediateDirectories: true)
        switch plan(topLevel: top) {
        case .empty:
            return destinationParent
        case .single(let item):
            let src = staging.appendingPathComponent(item.name)
            let dst = uniqueURL(named: item.name, in: destinationParent, fileManager: fileManager)
            try moveWithFallback(from: src, to: dst, fileManager: fileManager)
            return dst
        case .multiple:
            let folder = uniqueURL(named: archiveBaseName, in: destinationParent, fileManager: fileManager)
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            for child in children {
                try moveWithFallback(
                    from: child,
                    to: folder.appendingPathComponent(child.lastPathComponent),
                    fileManager: fileManager
                )
            }
            return folder
        }
    }

    /// F15：跨卷（exFAT 外置盘、SMB 共享、iCloud 云盘）移动失败时，回退为复制后删除源；
    /// 复制也失败时保留源并抛出，避免半途丢数据。
    private static func moveWithFallback(from src: URL, to dst: URL, fileManager: FileManager) throws {
        do {
            try fileManager.moveItem(at: src, to: dst)
        } catch {
            try fileManager.copyItem(at: src, to: dst)
            try? fileManager.removeItem(at: src)
        }
    }
}

/// 多密码压缩包分组：按顶层目录/文件分组，已解压组保留，跳过组记录。
public struct PasswordGroup: Equatable, Sendable {
    public let name: String
    public let paths: [String]
    public init(name: String, paths: [String]) {
        self.name = name
        self.paths = paths
    }
}

public enum PasswordGroupPlanner {
    public static func groups(for entries: [ArchiveEntry], encryptedOnly: Bool = true) -> [PasswordGroup] {
        var buckets: [String: [String]] = [:]
        var order: [String] = []
        for entry in entries where !encryptedOnly || entry.isEncrypted {
            let top = entry.path.split(separator: "/").first.map(String.init) ?? entry.name
            if buckets[top] == nil { order.append(top) }
            buckets[top, default: []].append(entry.path)
        }
        return order.map { PasswordGroup(name: $0, paths: buckets[$0] ?? []) }
    }
}

/// ZIP 并行解压分批与 CPU 限制。
public enum ParallelExtractionPlanner {
    public static func cpuLimit(configured: Int) -> Int {
        let cores = ProcessInfo.processInfo.activeProcessorCount
        return max(1, min(max(1, configured), cores))
    }

    public static func batches(paths: [String], concurrency: Int) -> [[String]] {
        let count = max(1, concurrency)
        var result = Array(repeating: [String](), count: count)
        for (index, path) in paths.enumerated() {
            result[index % count].append(path)
        }
        return result.filter { !$0.isEmpty }
    }
}
