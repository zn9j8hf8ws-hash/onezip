import Foundation
import ImageIO
import OneZipCore
import PDFKit

struct EntryInspectorMetadata: Sendable, Equatable {
    var pixelWidth: Int?
    var pixelHeight: Int?
    var pdfPageCount: Int?
    var wordPageCount: Int?
    var wordCount: Int?
    var sheetCount: Int?
    var slideCount: Int?
    var lineCount: Int?
    var characterCount: Int?
    var folderFileCount: Int?
    var folderTotalSize: Int64?
    var folderHasUnknownSize = false
}

enum DocumentMetadataKind {
    case image
    case pdf
    case word
    case spreadsheet
    case presentation
    case text

    static func kind(for entry: ArchiveEntry) -> DocumentMetadataKind? {
        guard !entry.isDirectory else { return nil }
        if entry.isImage { return .image }
        let ext = entry.fileExtension
        switch ext {
        case "pdf":
            return .pdf
        case "doc", "docx", "docm", "dotx", "dotm":
            return .word
        case "xls", "xlsx", "xlsm", "xlsb", "xltx", "xltm":
            return .spreadsheet
        case "ppt", "pptx", "pptm", "ppsx", "ppsm", "potx", "potm":
            return .presentation
        case "txt", "text", "md", "markdown", "csv", "tsv", "json", "xml",
             "yaml", "yml", "log", "ini", "conf", "cfg", "toml", "html", "htm",
             "css", "scss", "less", "js", "ts", "tsx", "jsx", "swift", "py",
             "java", "kt", "c", "h", "cpp", "hpp", "cc", "cs", "go", "rs",
             "rb", "php", "sh", "zsh", "bash", "fish", "sql", "plist":
            return .text
        default:
            return nil
        }
    }
}

enum EntryMetadataReader {
    private static let metadataFileLimit: Int64 = 200 * 1024 * 1024
    private static let textFileLimit: Int = 8 * 1024 * 1024

    static func read(
        entry: ArchiveEntry,
        fileURL: URL
    ) async -> EntryInspectorMetadata {
        await Task.detached(priority: .utility) {
            readSync(entry: entry, fileURL: fileURL)
        }.value
    }

    static func folderMetadata(
        entry: ArchiveEntry,
        entries: [ArchiveEntry]
    ) async -> EntryInspectorMetadata {
        await Task.detached(priority: .utility) {
            folderMetadataSync(entry: entry, entries: entries)
        }.value
    }

    static func emptyMetadata() -> EntryInspectorMetadata {
        EntryInspectorMetadata()
    }

    private static func folderMetadataSync(
        entry: ArchiveEntry,
        entries: [ArchiveEntry]
    ) -> EntryInspectorMetadata {
        let prefix = entry.path.hasSuffix("/") ? entry.path : entry.path + "/"
        var count = 0
        var total: Int64 = 0
        var hasUnknownSize = false
        for item in entries
        where item.path != entry.path
            && item.path.hasPrefix(prefix)
            && !item.isDirectory {
            count += 1
            if item.hasKnownSize {
                total += item.size
            } else {
                hasUnknownSize = true
            }
        }
        var metadata = EntryInspectorMetadata()
        metadata.folderFileCount = count
        metadata.folderTotalSize = hasUnknownSize ? nil : total
        metadata.folderHasUnknownSize = hasUnknownSize
        return metadata
    }

    private static func readSync(
        entry: ArchiveEntry,
        fileURL: URL
    ) -> EntryInspectorMetadata {
        if entry.hasKnownSize, entry.size > metadataFileLimit {
            return EntryInspectorMetadata()
        }
        guard let kind = DocumentMetadataKind.kind(for: entry) else {
            return EntryInspectorMetadata()
        }
        switch kind {
        case .image:
            return imageMetadata(at: fileURL)
        case .pdf:
            return pdfMetadata(at: fileURL)
        case .word:
            return wordMetadata(extension: entry.fileExtension, at: fileURL)
        case .spreadsheet:
            return spreadsheetMetadata(extension: entry.fileExtension, at: fileURL)
        case .presentation:
            return presentationMetadata(extension: entry.fileExtension, at: fileURL)
        case .text:
            return textMetadata(at: fileURL)
        }
    }

    private static func imageMetadata(at url: URL) -> EntryInspectorMetadata {
        var metadata = EntryInspectorMetadata()
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return metadata
        }
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
            as? [CFString: Any] {
            metadata.pixelWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
            metadata.pixelHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        }
        if metadata.pixelWidth == nil || metadata.pixelHeight == nil,
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            metadata.pixelWidth = image.width
            metadata.pixelHeight = image.height
        }
        return metadata
    }

    private static func pdfMetadata(at url: URL) -> EntryInspectorMetadata {
        var metadata = EntryInspectorMetadata()
        metadata.pdfPageCount = PDFDocument(url: url)?.pageCount
        return metadata
    }

    private static func wordMetadata(
        extension ext: String,
        at url: URL
    ) -> EntryInspectorMetadata {
        var metadata = EntryInspectorMetadata()
        guard ["docx", "docm", "dotx", "dotm"].contains(ext) else {
            return metadata
        }
        if let appXML = unzipEntry("docProps/app.xml", from: url),
           let text = String(data: appXML, encoding: .utf8) {
            metadata.wordPageCount = firstInt(
                in: text,
                pattern: "<(?:[A-Za-z0-9]+:)?Pages>\\s*(\\d+)\\s*</"
            )
            metadata.wordCount = firstInt(
                in: text,
                pattern: "<(?:[A-Za-z0-9]+:)?Words>\\s*(\\d+)\\s*</"
            )
        }
        if metadata.wordPageCount == nil || metadata.wordPageCount == 0,
           let documentXML = unzipEntry(
               "word/document.xml",
               from: url,
               maxBytes: 12 * 1024 * 1024
           ),
           let text = String(data: documentXML, encoding: .utf8) {
            let breaks = matchCount(
                in: text,
                pattern: "w:type\\s*=\\s*\"page\""
            )
            metadata.wordPageCount = max(1, breaks + 1)
            if metadata.wordCount == nil {
                metadata.wordCount = nil
            }
        }
        return metadata
    }

    private static func spreadsheetMetadata(
        extension ext: String,
        at url: URL
    ) -> EntryInspectorMetadata {
        var metadata = EntryInspectorMetadata()
        guard ["xlsx", "xlsm", "xltx", "xltm"].contains(ext) else {
            return metadata
        }
        if let workbookXML = unzipEntry("xl/workbook.xml", from: url),
           let text = String(data: workbookXML, encoding: .utf8) {
            let count = matchCount(
                in: text,
                pattern: "<(?:[A-Za-z0-9]+:)?sheet(?=[\\s>])"
            )
            metadata.sheetCount = count > 0 ? count : nil
        }
        return metadata
    }

    private static func presentationMetadata(
        extension ext: String,
        at url: URL
    ) -> EntryInspectorMetadata {
        var metadata = EntryInspectorMetadata()
        guard ["pptx", "pptm", "ppsx", "ppsm", "potx", "potm"].contains(ext) else {
            return metadata
        }
        if let appXML = unzipEntry("docProps/app.xml", from: url),
           let text = String(data: appXML, encoding: .utf8) {
            metadata.slideCount = firstInt(
                in: text,
                pattern: "<(?:[A-Za-z0-9]+:)?Slides>\\s*(\\d+)\\s*</"
            )
        }
        if metadata.slideCount == nil || metadata.slideCount == 0,
           let presentationXML = unzipEntry("ppt/presentation.xml", from: url),
           let text = String(data: presentationXML, encoding: .utf8) {
            let count = matchCount(
                in: text,
                pattern: "<(?:[A-Za-z0-9]+:)?sldId(?=[\\s>])"
            )
            metadata.slideCount = count > 0 ? count : nil
        }
        return metadata
    }

    private static func textMetadata(at url: URL) -> EntryInspectorMetadata {
        var metadata = EntryInspectorMetadata()
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        if let size = values?.fileSize, size > textFileLimit {
            return metadata
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count <= textFileLimit else {
            return metadata
        }
        let text: String
        if let utf8 = String(data: data, encoding: .utf8) {
            text = utf8
        } else if let utf16 = String(data: data, encoding: .utf16) {
            text = utf16
        } else {
            text = String(decoding: data, as: UTF8.self)
        }
        guard !text.isEmpty else {
            metadata.lineCount = 0
            metadata.characterCount = 0
            return metadata
        }
        let newlineCount = data.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
        let endsWithNewline = text.hasSuffix("\n") || text.hasSuffix("\r")
        metadata.lineCount = newlineCount + (endsWithNewline ? 0 : 1)
        metadata.characterCount = text.count
        return metadata
    }

    private static func unzipEntry(
        _ entryPath: String,
        from archiveURL: URL,
        maxBytes: Int = 2 * 1024 * 1024
    ) -> Data? {
        let tool = "/usr/bin/unzip"
        guard FileManager.default.isExecutableFile(atPath: tool) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = ["-p", archiveURL.path, entryPath]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let handle = pipe.fileHandleForReading
        var data = Data()
        while data.count < maxBytes {
            let remaining = maxBytes - data.count
            let chunk: Data?
            do {
                chunk = try handle.read(upToCount: min(65_536, remaining))
            } catch {
                break
            }
            guard let chunk, !chunk.isEmpty else { break }
            data.append(chunk)
        }
        try? handle.close()
        process.waitUntilExit()
        return data.isEmpty ? nil : data
    }

    private static func firstInt(in string: String, pattern: String) -> Int? {
        guard let regex = try? NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive]
        ) else { return nil }
        let nsString = string as NSString
        guard let match = regex.firstMatch(
            in: string,
            range: NSRange(location: 0, length: nsString.length)
        ), match.numberOfRanges > 1 else { return nil }
        return Int(nsString.substring(with: match.range(at: 1)))
    }

    private static func matchCount(in string: String, pattern: String) -> Int {
        guard let regex = try? NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive]
        ) else { return 0 }
        let nsString = string as NSString
        return regex.numberOfMatches(
            in: string,
            range: NSRange(location: 0, length: nsString.length)
        )
    }
}