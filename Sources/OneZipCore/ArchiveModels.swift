import Foundation

public struct ArchiveEntry: Identifiable, Hashable, Sendable {
    public let path: String
    public let name: String
    public let parentPath: String
    public let isDirectory: Bool
    public let size: Int64
    public let hasKnownSize: Bool
    public let modified: Date?
    public let isEncrypted: Bool
    public let isSymbolicLink: Bool
    public let linkTarget: String?
    /// 归档内实际打包字节（`7zz` 的 Packed Size）。对 TAR 稀疏文件，它远小于逻辑大小 size。
    public let packedSize: Int64?

    public var id: String { path }

    public var displayName: String {
        ArchiveNameSanitizer.display(name)
    }

    public var displayPath: String {
        path.split(separator: "/", omittingEmptySubsequences: true)
            .map { ArchiveNameSanitizer.display(String($0)) }
            .joined(separator: "/")
    }

    public var fileExtension: String {
        (name as NSString).pathExtension.lowercased()
    }

    public var isNestedArchive: Bool {
        ArchiveFormat.archiveExtensions.contains(fileExtension)
    }

    public var isImage: Bool {
        [
            "jpg", "jpeg", "png", "heic", "heif", "gif", "tiff", "tif",
            "bmp", "webp", "avif", "ico", "psd", "raw", "dng"
        ].contains(fileExtension)
    }

    public init(
        path: String,
        isDirectory: Bool,
        size: Int64,
        hasKnownSize: Bool = true,
        modified: Date?,
        isEncrypted: Bool,
        isSymbolicLink: Bool = false,
        linkTarget: String? = nil,
        packedSize: Int64? = nil
    ) {
        // 只去掉末尾的目录分隔符；开头的 "/" 必须保留给路径校验器拒绝绝对路径。
        var trimmed = path
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        self.path = trimmed
        self.name = (trimmed as NSString).lastPathComponent
        self.parentPath = (trimmed as NSString).deletingLastPathComponent
        self.isDirectory = isDirectory
        self.size = size
        self.hasKnownSize = hasKnownSize
        self.modified = modified
        self.isEncrypted = isEncrypted
        self.isSymbolicLink = isSymbolicLink
        self.linkTarget = linkTarget
        self.packedSize = packedSize
    }
}

public enum ArchiveNameSanitizer {
    private static let bidiControls: Set<UInt32> = [
        0x061C, 0x200E, 0x200F,
        0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
        0x2066, 0x2067, 0x2068, 0x2069
    ]

    public static func display(_ value: String) -> String {
        let value = escaped(value) { scalar in
            bidiControls.contains(scalar.value)
                || CharacterSet.controlCharacters.contains(scalar)
        }
        return "\u{2068}\(value)\u{2069}"
    }

    public static func isBidiControl(_ scalar: UnicodeScalar) -> Bool {
        bidiControls.contains(scalar.value)
    }

    public static func filesystemName(_ value: String) -> String {
        let sanitized = escaped(value) { scalar in
            bidiControls.contains(scalar.value)
                || CharacterSet.controlCharacters.contains(scalar)
                || scalar == "/"
                || scalar == ":"
        }
        return sanitized.isEmpty ? "_" : sanitized
    }

    private static func escaped(
        _ value: String,
        when shouldEscape: (UnicodeScalar) -> Bool
    ) -> String {
        var result = ""
        result.reserveCapacity(value.count)
        for scalar in value.unicodeScalars {
            if shouldEscape(scalar) {
                result += String(format: "[U+%04X]", scalar.value)
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }
}

public extension Int64 {
    /// 字节大小累加防溢出：超过 Int64 上限时封顶，避免恶意超大头部声明把统计直接算崩。
    func saturatedAdding(_ other: Int64) -> Int64 {
        let (sum, overflow) = addingReportingOverflow(other)
        return overflow ? (other >= 0 ? Int64.max : Int64.min) : sum
    }
}

public struct ArchiveContents: Sendable {
    public let url: URL
    public let entries: [ArchiveEntry]
    public let formatName: String
    public let legacyEncoding: String?
    public let comment: String?
    public let isRecovered: Bool

    public var totalSize: Int64 {
        entries.reduce(0) { partial, entry in
            partial.saturatedAdding(entry.isDirectory ? 0 : entry.size)
        }
    }

    public var encryptedCount: Int {
        entries.filter(\.isEncrypted).count
    }

    public var isEncrypted: Bool {
        encryptedCount > 0
    }

    public init(
        url: URL,
        entries: [ArchiveEntry],
        formatName: String,
        legacyEncoding: String? = nil,
        comment: String? = nil,
        isRecovered: Bool = false
    ) {
        self.url = url
        self.entries = entries
        self.formatName = formatName
        self.legacyEncoding = legacyEncoding
        self.comment = comment
        self.isRecovered = isRecovered
    }

    public func withComment(_ comment: String?) -> ArchiveContents {
        ArchiveContents(
            url: url,
            entries: entries,
            formatName: formatName,
            legacyEncoding: legacyEncoding,
            comment: comment ?? self.comment,
            isRecovered: isRecovered
        )
    }
}

public enum ArchiveError: LocalizedError, Equatable {
    case toolMissing
    case passwordRequired
    case wrongPassword
    case unsupportedFormat
    case unsupportedMethod
    case fileNotFound
    case permissionDenied
    case destinationNotWritable
    case unsafeSymbolicLink
    case diskFull
    case archiveCorrupted
    case listingIncomplete(String)
    case archiveChanged(String)
    case dragRejected
    case invalidDestination
    case cancelled
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .toolMissing:
            return L("找不到内置的 7zz 解压引擎。")
        case .passwordRequired:
            return L("此压缩包需要密码。")
        case .wrongPassword:
            return L("密码错误，请重新输入。")
        case .unsupportedFormat:
            return L("不支持或无法识别此压缩包格式。")
        case .unsupportedMethod:
            return L("此压缩包使用了当前引擎不支持的压缩方法。")
        case .fileNotFound:
            return L("文件或压缩包不存在。")
        case .permissionDenied:
            return L("没有读取文件或压缩包的权限。")
        case .destinationNotWritable:
            return L("目标文件夹不可写。")
        case .unsafeSymbolicLink:
            return L("压缩包包含指向外部的符号链接，OneZip 已停止操作。")
        case .diskFull:
            return L("磁盘空间不足。")
        case .archiveCorrupted:
            return L("压缩包已损坏或内容不完整。")
        case .listingIncomplete(let detail):
            return LF("无法完整读取压缩包目录。%@", detail)
        case .archiveChanged(let detail):
            return detail
        case .dragRejected:
            return L("拖拽目标不接受这些文件。")
        case .invalidDestination:
            return L("解压目标位置无效。")
        case .cancelled:
            return L("操作已取消。")
        case .failed(let message):
            return message
        }
    }
}

public struct ArchiveRename: Sendable, Equatable {
    public let fromPath: String
    public let toPath: String

    public init(fromPath: String, toPath: String) {
        self.fromPath = fromPath
        self.toPath = toPath
    }
}

public struct ExtractionRequest: Sendable {
    public let archiveURL: URL
    public let destinationURL: URL
    public let selectedPaths: [String]
    public let excludedPaths: [String]
    public let legacyEncoding: String?
    public let password: String?
    /// 原生并行解压使用的 CPU 线程上限；0 表示按可用核心自动决定。
    public let concurrency: Int
    /// 是否允许 ZIP 走原生并行解压路线（关闭后回退 7zz）。
    public let parallelZIP: Bool

    public init(
        archiveURL: URL,
        destinationURL: URL,
        selectedPaths: [String] = [],
        excludedPaths: [String] = [],
        legacyEncoding: String? = nil,
        password: String? = nil,
        concurrency: Int = 0,
        parallelZIP: Bool = true
    ) {
        self.archiveURL = archiveURL
        self.destinationURL = destinationURL
        self.selectedPaths = selectedPaths
        self.excludedPaths = excludedPaths
        self.legacyEncoding = legacyEncoding
        self.password = password
        self.concurrency = concurrency
        self.parallelZIP = parallelZIP
    }
}

public enum ArchiveFormat: String, CaseIterable, Codable, Sendable {
    case zip
    case sevenZip = "7z"
    case tar
    case tarGz = "tar.gz"
    case tarBz2 = "tar.bz2"
    case tarXz = "tar.xz"

    public var title: String {
        switch self {
        case .zip: return "ZIP"
        case .sevenZip: return "7Z"
        case .tar: return "TAR"
        case .tarGz: return "TAR.GZ"
        case .tarBz2: return "TAR.BZ2"
        case .tarXz: return "TAR.XZ"
        }
    }

    public var fileExtension: String {
        rawValue
    }

    /// TAR 家族仅打包，不支持加密、分卷和压缩强度控制。
    public var isTarFamily: Bool {
        self == .tar || self == .tarGz || self == .tarBz2 || self == .tarXz
    }

    public var supportsEncryption: Bool {
        self == .zip || self == .sevenZip
    }

    public var supportsSplitVolumes: Bool {
        self == .zip || self == .sevenZip
    }

    public var supportsCompressionLevel: Bool {
        self != .tar
    }

    public static let archiveExtensions: Set<String> = [
        "zip", "zipx", "7z", "rar", "cbr", "tar", "tgz", "tbz", "tbz2",
        "txz", "gz", "gzip", "bz2", "bzip2", "xz", "lzma", "lz", "jar",
        "apk", "cab", "cpio", "arj", "lha", "lzh", "xar", "rpm", "msi",
        "pkg", "exe", "swf", "001",
        "war", "itz", "iso", "dmg", "wim", "swm", "esd",
        "lz4", "zst", "tzst", "z01", "z02", "z03", "z04", "z05", "z06", "z07", "z08", "z09",
        "r00", "r01", "cbz", "cbt", "cb7", "ear", "epub", "xpi", "nupkg", "whl", "ipa",
        "vsix", "appx", "odt", "ods", "odp", "tar.zst", "tzstd"
    ]
}

public enum CompressionLevel: Int, CaseIterable, Codable, Sendable {
    case store = 0
    case fast = 1
    case normal = 5
    case maximum = 9
}

public struct PackagingRequest: Sendable {
    public let sources: [URL]
    public let destinationURL: URL
    public let format: ArchiveFormat
    public let password: String?
    public let compressionLevel: CompressionLevel
    public let splitVolumeSize: Int64?
    public let filterAuxiliaryFiles: Bool
    public let windowsFriendlyNames: Bool
    /// 用户额外排除规则（完整名称、后缀或通配符）。
    public let excludePatterns: [String]
    /// Windows 兼容性逐项处理：路径 -> fix / skip / keep。
    public let windowsNameActions: [String: String]
    public let archiveComment: String?
    public let skipLowYieldCompression: Bool
    public let reduceHighLevelMemory: Bool
    public let sourceSnapshots: [PackagingSourceSnapshot]

    public init(
        sources: [URL],
        destinationURL: URL,
        format: ArchiveFormat,
        password: String? = nil,
        compressionLevel: CompressionLevel = .normal,
        splitVolumeSize: Int64? = nil,
        filterAuxiliaryFiles: Bool = false,
        windowsFriendlyNames: Bool = false,
        excludePatterns: [String] = [],
        windowsNameActions: [String: String] = [:],
        archiveComment: String? = nil,
        skipLowYieldCompression: Bool = false,
        reduceHighLevelMemory: Bool = true,
        sourceSnapshots: [PackagingSourceSnapshot] = []
    ) {
        self.sources = sources
        self.destinationURL = destinationURL
        self.format = format
        self.password = password
        self.compressionLevel = compressionLevel
        self.splitVolumeSize = splitVolumeSize
        self.filterAuxiliaryFiles = filterAuxiliaryFiles
        self.windowsFriendlyNames = windowsFriendlyNames
        self.excludePatterns = excludePatterns
        self.windowsNameActions = windowsNameActions
        self.archiveComment = archiveComment
        self.skipLowYieldCompression = skipLowYieldCompression
        self.reduceHighLevelMemory = reduceHighLevelMemory
        self.sourceSnapshots = sourceSnapshots
    }

    func withDestination(_ url: URL) -> PackagingRequest {
        PackagingRequest(
            sources: sources,
            destinationURL: url,
            format: format,
            password: password,
            compressionLevel: compressionLevel,
            splitVolumeSize: splitVolumeSize,
            filterAuxiliaryFiles: filterAuxiliaryFiles,
            windowsFriendlyNames: windowsFriendlyNames,
            excludePatterns: excludePatterns,
            windowsNameActions: windowsNameActions,
            archiveComment: archiveComment,
            skipLowYieldCompression: skipLowYieldCompression,
            reduceHighLevelMemory: reduceHighLevelMemory,
            sourceSnapshots: sourceSnapshots
        )
    }
}
