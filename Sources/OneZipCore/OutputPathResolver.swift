import Foundation

public enum OutputPathResolver {
    public static func uniqueExtractionDirectory(
        for archiveURL: URL,
        fileManager: FileManager = .default
    ) -> URL {
        uniqueDirectory(
            named: archiveURL.deletingPathExtension().lastPathComponent,
            in: archiveURL.deletingLastPathComponent(),
            fileManager: fileManager
        )
    }

    public static func uniqueDirectory(
        named name: String,
        in parent: URL,
        fileManager: FileManager = .default
    ) -> URL {
        uniqueURL(base: parent.appendingPathComponent(name), fileManager: fileManager)
    }

    public static func uniqueArchiveURL(
        preferredURL: URL,
        fileManager: FileManager = .default
    ) -> URL {
        if !fileManager.fileExists(atPath: preferredURL.path) {
            return preferredURL
        }
        let directory = preferredURL.deletingLastPathComponent()
        let baseName = preferredURL.deletingPathExtension().lastPathComponent
        let fileExtension = preferredURL.pathExtension
        var index = 2
        while true {
            let candidateName = fileExtension.isEmpty
                ? "\(baseName) \(index)"
                : "\(baseName) \(index).\(fileExtension)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            index += 1
        }
    }

    private static func uniqueURL(base: URL, fileManager: FileManager) -> URL {
        if !fileManager.fileExists(atPath: base.path) {
            return base
        }
        var index = 2
        while true {
            let candidate = URL(fileURLWithPath: "\(base.path) \(index)")
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            index += 1
        }
    }
}
