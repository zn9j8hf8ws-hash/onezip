import Foundation

// MARK: - 排除规则

public enum ExcludeRuleKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case exact
    case suffix
    case glob

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .exact: return "完整名称"
        case .suffix: return "后缀"
        case .glob: return "通配符"
        }
    }
}

public struct ExcludeRule: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var pattern: String
    public var kind: ExcludeRuleKind

    public init(id: UUID = UUID(), pattern: String, kind: ExcludeRuleKind) {
        self.id = id
        self.pattern = pattern
        self.kind = kind
    }
}

public enum ExcludeMatcher {
    public static let builtInExactNames: Set<String> = [
        ".ds_store", "__macosx", "icon\r", ".git", ".svn", "node_modules",
        "thumbs.db", "desktop.ini", ".spotlight-v100", ".trashes",
        ".fseventsd", ".temporaryitems"
    ]

    public static func isBuiltIn(name: String) -> Bool {
        let lower = name.lowercased()
        return builtInExactNames.contains(lower) || lower.hasPrefix("._")
    }

    public static func matches(name: String, kind: ExcludeRuleKind, pattern: String) -> Bool {
        let value = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return false }
        switch kind {
        case .exact:
            return name == value || name.lowercased() == value.lowercased()
        case .suffix:
            let suffix = value.hasPrefix(".") ? value : "." + value
            return name.lowercased().hasSuffix(suffix.lowercased())
        case .glob:
            return fnmatch(value, name, 0) == 0
                || (value.hasPrefix("*") && fnmatch(value, name, FNM_CASEFOLD) == 0)
        }
    }

    public static func matchesAny(name: String, rules: [ExcludeRule]) -> Bool {
        if isBuiltIn(name: name) { return true }
        return rules.contains { matches(name: name, kind: $0.kind, pattern: $0.pattern) }
    }

    public static func normalized(pattern: String, kind: ExcludeRuleKind) -> String {
        var value = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind == .suffix {
            while value.hasPrefix(".") { value.removeFirst() }
            return value.isEmpty ? "" : "." + value
        }
        return value
    }

    public static func guessKind(for name: String) -> ExcludeRuleKind {
        if name.contains("*") || name.contains("?") { return .glob }
        let ext = (name as NSString).pathExtension
        if (name as NSString).deletingPathExtension.isEmpty, !ext.isEmpty {
            return .suffix
        }
        return .exact
    }
}

// MARK: - Windows 兼容性

public struct WindowsCompatibilityIssue: Identifiable, Hashable, Sendable {
    public let id: String
    public let path: String
    public let name: String
    public let reasons: [String]
    public let suggestedName: String

    public init(path: String, name: String, reasons: [String], suggestedName: String) {
        self.id = path
        self.path = path
        self.name = name
        self.reasons = reasons
        self.suggestedName = suggestedName
    }
}

public enum WindowsCompatibilityAction: String, CaseIterable, Sendable, Identifiable {
    case fix
    case skip
    case keep

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fix: return "修正"
        case .skip: return "跳过"
        case .keep: return "保留"
        }
    }
}

public enum WindowsCompatibilityChecker {
    private static let reservedNames: Set<String> = {
        var set: Set<String> = ["CON", "PRN", "AUX", "NUL"]
        for index in 1...9 {
            set.insert("COM\(index)")
            set.insert("LPT\(index)")
        }
        return set
    }()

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
        if result.isEmpty { result = "_" }
        let stem = (result as NSString).deletingPathExtension
        if reservedNames.contains(stem.uppercased()) {
            result = "_" + result
        }
        return result
    }

    public static func check(sources: [URL], fileManager: FileManager = .default) -> [WindowsCompatibilityIssue] {
        var issues: [WindowsCompatibilityIssue] = []
        var usedTopLevel = Set<String>()
        for source in sources {
            let name = source.lastPathComponent
            let result = checkPath(
                relativePath: name,
                name: name,
                usedNames: &usedTopLevel,
                parentPathLength: 0,
                fileManager: fileManager
            )
            issues.append(contentsOf: result)
        }
        return issues
    }

    private static func checkPath(
        relativePath: String,
        name: String,
        usedNames: inout Set<String>,
        parentPathLength: Int,
        fileManager: FileManager
    ) -> [WindowsCompatibilityIssue] {
        var issues: [WindowsCompatibilityIssue] = []
        let reasons = reasons(for: name)
        let sanitized = sanitizeComponent(name)
        var caseKey = sanitized.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        var duplicate = false
        if usedNames.contains(caseKey) {
            duplicate = true
            var index = 2
            let url = URL(fileURLWithPath: sanitized)
            let stem = url.deletingPathExtension().lastPathComponent
            let ext = url.pathExtension.isEmpty ? "" : "." + url.pathExtension
            var candidate = "\(stem) \(index)\(ext)"
            while usedNames.contains(candidate.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))) {
                index += 1
                candidate = "\(stem) \(index)\(ext)"
            }
            caseKey = candidate.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            let combined = reasons + ["大小写重名"]
            issues.append(WindowsCompatibilityIssue(
                path: relativePath,
                name: name,
                reasons: combined,
                suggestedName: candidate
            ))
            usedNames.insert(caseKey)
            _ = sanitized
        } else {
            usedNames.insert(caseKey)
            let utf16Count = name.utf16.count
            let fullLength = parentPathLength + 1 + utf16Count
            var fullReasons = reasons
            if utf16Count > 255 { fullReasons.append("文件名过长（超过 255 字符）") }
            if fullLength > 260 { fullReasons.append("完整路径过长（超过 260 字符）") }
            if !fullReasons.isEmpty && !duplicate {
                var suggestion = sanitized
                if utf16Count == 255 || fullLength > 260 {
                    let url = URL(fileURLWithPath: sanitized)
                    let stem = url.deletingPathExtension().lastPathComponent
                    let ext = url.pathExtension.isEmpty ? "" : "." + url.pathExtension
                    let limit = max(16, 120 - ext.utf16.count)
                    suggestion = String(stem.prefix(limit)) + ext
                }
                issues.append(WindowsCompatibilityIssue(
                    path: relativePath,
                    name: name,
                    reasons: fullReasons,
                    suggestedName: suggestion
                ))
            }
        }

        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: relativePath, isDirectory: &isDirectory) {
            return issues
        }
        _ = isDirectory
        return issues
    }

    private static func reasons(for name: String) -> [String] {
        var result: [String] = []
        let invalid = CharacterSet(charactersIn: "<>:\"/\\|?*").union(.controlCharacters)
        if name.unicodeScalars.contains(where: { invalid.contains($0) }) {
            result.append("包含非法字符")
        }
        if name.hasSuffix(" ") || name.hasSuffix(".") {
            result.append("结尾为空格或点")
        }
        let stem = (name as NSString).deletingPathExtension
        if reservedNames.contains(stem.uppercased()) {
            result.append("Windows 保留名称")
        }
        if name.utf16.count > 255 {
            result.append("文件名过长（超过 255 字符）")
        }
        return result
    }

    /// 递归检查实际目录。path 形如“源目录/子目录/文件”。
    public static func checkTree(sources: [URL], fileManager: FileManager = .default) -> [WindowsCompatibilityIssue] {
        var issues: [WindowsCompatibilityIssue] = []
        var usedTop = Set<String>()
        for source in sources {
            let rootName = source.lastPathComponent
            var rootUsed = Set<String>()
            issues.append(contentsOf: checkNode(
                url: source,
                relativePath: rootName,
                usedNames: &rootUsed,
                parentLength: 0,
                fileManager: fileManager
            ))
            usedTop.insert(rootName.lowercased())
        }
        return issues
    }

    private static func checkNode(
        url: URL,
        relativePath: String,
        usedNames: inout Set<String>,
        parentLength: Int,
        fileManager: FileManager
    ) -> [WindowsCompatibilityIssue] {
        var result: [WindowsCompatibilityIssue] = []
        let name = url.lastPathComponent
        let reasons = reasons(for: name)
        let sanitized = sanitizeComponent(name)
        let key = sanitized.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var suggested = sanitized
        var combined = reasons
        if usedNames.contains(key) {
            combined.append("大小写重名")
            suggested = uniqueName(sanitized, usedNames: usedNames)
            usedNames.insert(suggested.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")))
        } else {
            usedNames.insert(key)
        }
        let utf16Count = name.utf16.count
        let fullLength = parentLength + 1 + utf16Count
        if utf16Count > 255, !combined.contains("文件名过长（超过 255 字符）") {
            combined.append("文件名过长（超过 255 字符）")
        }
        if fullLength > 260, !combined.contains("完整路径过长（超过 260 字符）") {
            combined.append("完整路径过长（超过 260 字符）")
        }
        if !combined.isEmpty {
            if utf16Count > 255 || fullLength > 260 {
                let url = URL(fileURLWithPath: sanitized)
                let stem = url.deletingPathExtension().lastPathComponent
                let ext = url.pathExtension.isEmpty ? "" : "." + url.pathExtension
                suggested = String(stem.prefix(120)) + ext
            }
            result.append(WindowsCompatibilityIssue(
                path: relativePath,
                name: name,
                reasons: combined,
                suggestedName: suggested
            ))
        }
        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            let children = (try? fileManager.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: []
            ))?.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending } ?? []
            var childUsed = Set<String>()
            for child in children {
                result.append(contentsOf: checkNode(
                    url: child,
                    relativePath: relativePath + "/" + child.lastPathComponent,
                    usedNames: &childUsed,
                    parentLength: fullLength,
                    fileManager: fileManager
                ))
            }
        }
        return result
    }

    private static func uniqueName(_ name: String, usedNames: Set<String>) -> String {
        let url = URL(fileURLWithPath: name)
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "" : "." + url.pathExtension
        var index = 2
        while true {
            let candidate = "\(stem) \(index)\(ext)"
            let key = candidate.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            if !usedNames.contains(key) { return candidate }
            index += 1
        }
    }
}

// MARK: - 智能命名与命名模板

public enum PackagingSmartNaming {
    public struct Category: Sendable {
        public let keywords: [String]
        public let extensions: [String]
        public let name: String
    }

    public static let categories: [Category] = [
        Category(keywords: ["发票", "invoice", "receipt", "报销"], extensions: ["pdf", "ofd"], name: "发票"),
        Category(keywords: ["合同", "contract", "协议", "agreement"], extensions: ["pdf", "doc", "docx"], name: "合同"),
        Category(keywords: ["照片", "相册", "photo", "image", "img_", "dsc_"], extensions: ["jpg", "jpeg", "png", "heic", "raw", "dng"], name: "照片"),
        Category(keywords: ["设计", "素材", "design", "asset", "mockup", "ui", "logo"], extensions: ["psd", "ai", "sketch", "fig", "xd"], name: "设计素材"),
        Category(keywords: ["截图", "screenshot", "截屏", "屏幕快照"], extensions: [], name: "屏幕截图"),
        Category(keywords: ["视频", "video", "movie", "录屏", "clip"], extensions: ["mp4", "mov", "mkv", "avi", "webm"], name: "视频"),
        Category(keywords: ["字幕", "subtitle", "srt", "ass", "vtt"], extensions: ["srt", "ass", "ssa", "vtt"], name: "字幕"),
        Category(keywords: ["学习", "课程", "教程", "课件", "study", "course", "lecture"], extensions: ["pdf", "ppt", "pptx", "epub"], name: "学习资料")
    ]

    public static func suggestion(sources: [URL], date: Date = Date()) -> String {
        guard !sources.isEmpty else { return "归档" }
        if sources.count == 1, let source = sources.first {
            return source.deletingPathExtension().lastPathComponent
        }
        let names = sources.map { $0.lastPathComponent.lowercased() }
        let extensions = sources.map { $0.pathExtension.lowercased() }
        var best: (name: String, score: Int)?
        for category in categories {
            var score = 0
            for name in names {
                if category.keywords.contains(where: { name.contains($0) }) { score += 2 }
            }
            for ext in extensions where category.extensions.contains(ext) { score += 1 }
            if score > 0, score > (best?.score ?? 0) {
                best = (category.name, score)
            }
        }
        if let best, best.score >= max(2, sources.count) {
            return best.name + "_" + dateString(date, format: "yyyyMMdd")
        }
        let common = commonPrefix(names.map { ($0 as NSString).deletingPathExtension })
        if common.count >= 2 {
            return common
        }
        return "归档_" + dateString(date, format: "yyyyMMdd_HHmm")
    }

    private static func commonPrefix(_ values: [String]) -> String {
        guard let first = values.first else { return "" }
        var prefix = first
        for value in values.dropFirst() {
            while !value.hasPrefix(prefix) && !prefix.isEmpty {
                prefix.removeLast()
            }
        }
        return prefix.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func dateString(_ date: Date, format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
}

public struct PackagingNamingContext: Sendable {
    public let originalName: String
    public let autoSuggestion: String
    public let presetName: String
    public let date: Date

    public init(originalName: String, autoSuggestion: String, presetName: String, date: Date = Date()) {
        self.originalName = originalName
        self.autoSuggestion = autoSuggestion
        self.presetName = presetName
        self.date = date
    }
}

public enum PackagingNamingTemplate {
    public static let originalToken = "{原名称}"
    public static let autoToken = "{自动名称}"
    public static let dateToken = "{日期}"
    public static let timeToken = "{时间}"
    public static let presetToken = "{预设名称}"

    public static let presets: [(title: String, template: String)] = [
        ("原名称", originalToken),
        ("原名称+日期", originalToken + "_" + dateToken),
        ("日期+原名称", dateToken + "_" + originalToken),
        ("自动名称", autoToken),
        ("日期", dateToken),
        ("时间", timeToken),
        ("预设名称+日期时间", presetToken + "_" + dateToken + "_" + timeToken)
    ]

    public static func render(template: String, context: PackagingNamingContext) -> String {
        let date = PackagingSmartNaming.dateString(context.date, format: "yyyyMMdd")
        let time = PackagingSmartNaming.dateString(context.date, format: "HHmmss")
        var result = template.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.isEmpty { result = originalToken }
        let replacements = [
            originalToken: context.originalName,
            autoToken: context.autoSuggestion,
            dateToken: date,
            timeToken: time,
            presetToken: context.presetName
        ]
        let tokens = [originalToken, autoToken, dateToken, timeToken, presetToken]
        // 单次扫描模板，替换结果不再二次替换，避免原名称里含 {日期}/{时间} 等 token 串台。
        var replaced = ""
        var cursor = result.startIndex
        while cursor < result.endIndex {
            let slice = result[cursor...]
            if let token = tokens.first(where: { slice.hasPrefix($0) }) {
                replaced += replacements[token] ?? ""
                cursor = result.index(cursor, offsetBy: token.count)
            } else {
                replaced.append(result[cursor])
                cursor = result.index(after: cursor)
            }
        }
        result = replaced
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        while result.hasSuffix(" ") || result.hasSuffix(".") { result.removeLast() }
        if result.isEmpty { result = "归档" }
        return result
    }

    public static func tokens(for template: String) -> Bool {
        template.contains(originalToken) || template.contains(autoToken)
    }
}

// MARK: - 源项目扫描/分卷/低收益判断

public struct PackagingSourceSnapshot: Sendable {
    public let url: URL
    public let isDirectory: Bool
    public let totalSize: Int64
    public let modified: Date?
    public let exists: Bool
    public let isLowYield: Bool

    public init(url: URL, isDirectory: Bool, totalSize: Int64, modified: Date?, exists: Bool, isLowYield: Bool = false) {
        self.url = url
        self.isDirectory = isDirectory
        self.totalSize = totalSize
        self.modified = modified
        self.exists = exists
        self.isLowYield = isLowYield
    }
}

public enum PackagingSourceScanner {
    private static let lowYieldExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "psd", "zip",
        "7z", "rar", "gz", "bz2", "xz", "zst", "mp3", "m4a", "aac", "flac",
        "mp4", "mov", "mkv", "avi", "webm", "docx", "xlsx", "pptx", "epub",
        "jar", "apk", "dmg", "pkg", "iso", "pdf"
    ]

    /// 一次遍历同时得到大小与低收益判定，避免创建压缩包时重复扫描目录。
    public static func snapshot(_ url: URL) -> PackagingSourceSnapshot {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            return PackagingSourceSnapshot(url: url, isDirectory: false, totalSize: 0, modified: nil, exists: false)
        }
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
        let isDir = values?.isDirectory ?? false
        let modified = values?.contentModificationDate
        if !isDir {
            let low = lowYieldExtensions.contains(url.pathExtension.lowercased())
            return PackagingSourceSnapshot(
                url: url,
                isDirectory: false,
                totalSize: Int64(values?.fileSize ?? 0),
                modified: modified,
                exists: true,
                isLowYield: low
            )
        }
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: []
        ) else {
            return PackagingSourceSnapshot(url: url, isDirectory: true, totalSize: 0, modified: modified, exists: true)
        }
        var total: Int64 = 0
        var low: Int64 = 0
        while let child = enumerator.nextObject() as? URL {
            let childValues = try? child.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard childValues?.isRegularFile == true else { continue }
            let size = Int64(childValues?.fileSize ?? 0)
            total += size
            if lowYieldExtensions.contains(child.pathExtension.lowercased()) { low += size }
        }
        let lowYield = total > 0 && Double(low) / Double(total) >= 0.8
        return PackagingSourceSnapshot(
            url: url,
            isDirectory: true,
            totalSize: total,
            modified: modified,
            exists: true,
            isLowYield: lowYield
        )
    }

    public static func snapshots(_ sources: [URL]) -> [PackagingSourceSnapshot] {
        sources.map(snapshot)
    }

    public static func directorySize(_ url: URL) -> Int64 {
        snapshot(url).totalSize
    }

    public static func splitVolumeSize(totalBytes: Int64, count: Int) -> Int64 {
        let safeCount = max(2, min(999, count))
        guard totalBytes > 0 else { return 1 }
        // 商+余数法做向上取整，避免 totalBytes + count - 1 在极大值时溢出。
        return max(1, totalBytes / Int64(safeCount) + (totalBytes % Int64(safeCount) == 0 ? 0 : 1))
    }

    public static func isLowYield(_ url: URL) -> Bool {
        snapshot(url).isLowYield
    }

    public static func partitionLowYield(_ sources: [URL], snapshots: [PackagingSourceSnapshot] = []) -> (stored: [URL], compressed: [URL]) {
        let byName = Dictionary(snapshots.map { ($0.url.lastPathComponent, $0.isLowYield) }, uniquingKeysWith: { first, _ in first })
        var stored: [URL] = []
        var compressed: [URL] = []
        for source in sources {
            let low = byName[source.lastPathComponent] ?? isLowYield(source)
            if low { stored.append(source) } else { compressed.append(source) }
        }
        return (stored, compressed)
    }
}

// MARK: - ZIP 注释

public enum ZIPCommentWriter {
    public static let maximumCommentBytes = 65_535

    public static func appendComment(_ comment: String, to url: URL) throws {
        var bytes = Array(comment.utf8.prefix(maximumCommentBytes))
        // 截断不能劈开 UTF-8 多字节字符，回退到完整字符边界。
        while !bytes.isEmpty, String(bytes: bytes, encoding: .utf8) == nil {
            bytes.removeLast()
        }
        let signature: [UInt8] = [0x50, 0x4B, 0x05, 0x06]
        let minimumLength = 22
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        guard fileSize >= UInt64(minimumLength) else { return }
        let tailLength = min(fileSize, UInt64(minimumLength + maximumCommentBytes))
        try handle.seek(toOffset: fileSize - tailLength)
        let tail = try handle.read(upToCount: Int(tailLength)) ?? Data()
        let raw = [UInt8](tail)
        guard raw.count >= minimumLength else { return }
        var eocdOffset: Int?
        var index = raw.count - minimumLength
        while index >= 0 {
            if raw[index] == signature[0], raw[index + 1] == signature[1],
               raw[index + 2] == signature[2], raw[index + 3] == signature[3] {
                eocdOffset = index
                break
            }
            index -= 1
        }
        guard let offset = eocdOffset else { return }
        let writeOffset = fileSize - tailLength + UInt64(offset) + 20
        try handle.truncate(atOffset: writeOffset)
        try handle.seek(toOffset: writeOffset)
        let length = UInt16(bytes.count)
        var suffix = Data([
            UInt8(length & 0xFF),
            UInt8((length >> 8) & 0xFF)
        ])
        suffix.append(contentsOf: bytes)
        try handle.write(contentsOf: suffix)
    }

    public static func readComment(from url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let raw = [UInt8](data)
        guard raw.count >= 22 else { return nil }
        let signature: [UInt8] = [0x50, 0x4B, 0x05, 0x06]
        let lowerBound = max(0, raw.count - 22 - maximumCommentBytes)
        var index = raw.count - 22
        while index >= lowerBound {
            if raw[index] == signature[0], raw[index + 1] == signature[1],
               raw[index + 2] == signature[2], raw[index + 3] == signature[3] {
                let length = Int(raw[index + 20]) | (Int(raw[index + 21]) << 8)
                let start = index + 22
                guard length > 0, start + length <= raw.count else { return nil }
                return String(bytes: raw[start..<(start + length)], encoding: .utf8)
            }
            index -= 1
        }
        return nil
    }
}
