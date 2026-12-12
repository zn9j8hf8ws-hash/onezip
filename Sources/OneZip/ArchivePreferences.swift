import Foundation

enum ExtractionLocation: String, CaseIterable, Identifiable {
    case archiveFolder
    case downloads
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .archiveFolder: return "压缩包所在文件夹"
        case .downloads: return "下载文件夹"
        case .custom: return "自定义文件夹"
        }
    }
}

enum ArchiveConflictPolicy: String, CaseIterable, Identifiable {
    case ask
    case keepBoth
    case replace
    case skip

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ask: return "每次询问"
        case .keepBoth: return "保留两者"
        case .replace: return "替换"
        case .skip: return "跳过"
        }
    }
}
