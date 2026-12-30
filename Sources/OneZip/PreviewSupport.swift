import AppKit
import Foundation
import UniformTypeIdentifiers

enum PreviewMediaKind {
    case video
    case audio
    case image
    case document
    case text
    case unsupported
}

enum PreviewSizeLimit: Int, CaseIterable, Identifiable {
    case mb10 = 10
    case mb50 = 50
    case mb100 = 100
    case mb500 = 500
    case gb1 = 1024
    case gb2 = 2048

    var id: Int { rawValue }
    var bytes: Int64 { Int64(rawValue) * 1024 * 1024 }
    var title: String {
        switch self {
        case .mb10: return "10 MB"
        case .mb50: return "50 MB"
        case .mb100: return "100 MB"
        case .mb500: return "500 MB"
        case .gb1: return "1 GB"
        case .gb2: return "2 GB"
        }
    }

    static func from(mb: Int) -> PreviewSizeLimit {
        PreviewSizeLimit(rawValue: mb) ?? .mb100
    }
}

enum PreviewSettings {
    static let videoLimitKey = "hoverVideoMaxSizeMB"
    static let audioLimitKey = "hoverAudioMaxSizeMB"
    static let imageLimitKey = "hoverImageMaxSizeMB"
    static let audioAutoplayKey = "hoverAudioAutoplay"
    static let quickLookLimit = 5_000

    static var videoLimitMB: Int {
        get { UserDefaults.standard.object(forKey: videoLimitKey) as? Int ?? 500 }
        set { UserDefaults.standard.set(newValue, forKey: videoLimitKey) }
    }

    static var audioLimitMB: Int {
        get { UserDefaults.standard.object(forKey: audioLimitKey) as? Int ?? 100 }
        set { UserDefaults.standard.set(newValue, forKey: audioLimitKey) }
    }

    static var imageLimitMB: Int {
        get { UserDefaults.standard.object(forKey: imageLimitKey) as? Int ?? 100 }
        set { UserDefaults.standard.set(newValue, forKey: imageLimitKey) }
    }

    static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "mkv", "avi", "webm", "mpg", "mpeg", "wmv", "flv", "ts", "3gp"]
    static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "flac", "aiff", "aif", "ogg", "opus", "wma", "mid", "midi", "caf"]
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff", "ico", "icns", "psd", "svg", "raw", "cr2", "nef"]
    static let textExtensions: Set<String> = [
        "txt", "md", "markdown", "json", "xml", "yaml", "yml", "swift", "js", "ts", "css", "html", "htm",
        "csv", "tsv", "log", "ini", "conf", "toml", "sh", "py", "rb", "go", "rs", "java", "c", "h", "cpp", "hpp",
        "sql", "plist", "strings", "properties", "rtf"
    ]
    static let documentExtensions: Set<String> = [
        "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "epub",
        "odt", "ods", "odp", "rtfd"
    ]

    static func kind(for ext: String) -> PreviewMediaKind {
        let ext = ext.lowercased()
        if videoExtensions.contains(ext) { return .video }
        if audioExtensions.contains(ext) { return .audio }
        if imageExtensions.contains(ext) { return .image }
        if textExtensions.contains(ext) { return .text }
        if documentExtensions.contains(ext) { return .document }
        return .unsupported
    }

    static func limitBytes(for kind: PreviewMediaKind) -> Int64 {
        switch kind {
        case .video: return PreviewSizeLimit.from(mb: videoLimitMB).bytes
        case .audio: return PreviewSizeLimit.from(mb: audioLimitMB).bytes
        case .image: return PreviewSizeLimit.from(mb: imageLimitMB).bytes
        case .document: return PreviewSizeLimit.from(mb: imageLimitMB).bytes
        case .text: return PreviewSizeLimit.from(mb: 50).bytes
        case .unsupported: return 0
        }
    }

    static func limitTitle(for kind: PreviewMediaKind) -> String {
        switch kind {
        case .video: return PreviewSizeLimit.from(mb: videoLimitMB).title
        case .audio: return PreviewSizeLimit.from(mb: audioLimitMB).title
        case .image, .document: return PreviewSizeLimit.from(mb: imageLimitMB).title
        case .text: return "50 MB"
        case .unsupported: return "—"
        }
    }
}
