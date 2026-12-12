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
        linkTarget: String? = nil
    ) {
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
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

public struct ArchiveContents: Sendable {
    public let url: URL
    public let entries: [ArchiveEntry]
    public let formatName: String
    public let legacyEncoding: String?

    public var totalSize: Int64 {
        entries.reduce(0) { partial, entry in
            partial + (entry.isDirectory ? 0 : entry.size)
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
        legacyEncoding: String? = nil
    ) {
        self.url = url
        self.entries = entries
        self.formatName = formatName
        self.legacyEncoding = legacyEncoding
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
            return "找不到内置的 7zz 解压引擎。"
        case .passwordRequired:
            return "此压缩包需要密码。"
        case .wrongPassword:
            return "密码错误，请重新输入。"
        case .unsupportedFormat:
            return "不支持或无法识别此压缩包格式。"
        case .unsupportedMethod:
            return "此压缩包使用了当前引擎不支持的压缩方法。"
        case .fileNotFound:
            return "文件或压缩包不存在。"
        case .permissionDenied:
            return "没有读取文件或压缩包的权限。"
        case .destinationNotWritable:
            return "目标文件夹不可写。"
        case .unsafeSymbolicLink:
            return "压缩包包含指向外部的符号链接，OneZip 已停止操作。"
        case .diskFull:
            return "磁盘空间不足。"
        case .archiveCorrupted:
            return "压缩包已损坏或内容不完整。"
        case .listingIncomplete(let detail):
            return "无法完整读取压缩包目录。\(detail)"
        case .archiveChanged(let detail):
            return detail
        case .dragRejected:
            return "拖拽目标不接受这些文件。"
        case .invalidDestination:
            return "解压目标位置无效。"
        case .cancelled:
            return "操作已取消。"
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

    public init(
        archiveURL: URL,
        destinationURL: URL,
        selectedPaths: [String] = [],
        excludedPaths: [String] = [],
        legacyEncoding: String? = nil,
        password: String? = nil
    ) {
        self.archiveURL = archiveURL
        self.destinationURL = destinationURL
        self.selectedPaths = selectedPaths
        self.excludedPaths = excludedPaths
        self.legacyEncoding = legacyEncoding
        self.password = password
    }
}

public enum ArchiveFormat: String, CaseIterable, Sendable {
    case zip
    case sevenZip = "7z"
    case tar

    public var title: String {
        switch self {
        case .zip: return "ZIP"
        case .sevenZip: return "7Z"
        case .tar: return "TAR"
        }
    }

    public var fileExtension: String {
        rawValue
    }

    public static let archiveExtensions: Set<String> = [
        "zip", "zipx", "7z", "rar", "cbr", "tar", "tgz", "tbz", "tbz2",
        "txz", "gz", "gzip", "bz2", "bzip2", "xz", "lzma", "lz", "jar",
        "apk", "cab", "cpio", "arj", "lha", "lzh", "xar", "rpm", "msi",
        "pkg", "exe", "swf", "001"
    ]
}

public enum CompressionLevel: Int, CaseIterable, Sendable {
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

    public init(
        sources: [URL],
        destinationURL: URL,
        format: ArchiveFormat,
        password: String? = nil,
        compressionLevel: CompressionLevel = .normal,
        splitVolumeSize: Int64? = nil,
        filterAuxiliaryFiles: Bool = false,
        windowsFriendlyNames: Bool = false
    ) {
        self.sources = sources
        self.destinationURL = destinationURL
        self.format = format
        self.password = password
        self.compressionLevel = compressionLevel
        self.splitVolumeSize = splitVolumeSize
        self.filterAuxiliaryFiles = filterAuxiliaryFiles
        self.windowsFriendlyNames = windowsFriendlyNames
    }
}
