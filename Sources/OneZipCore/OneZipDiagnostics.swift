import Foundation

public enum OneZipDiagnostics {
    private static let lock = NSLock()
    private static let maximumBytes: UInt64 = 2 * 1024 * 1024

    public static var logFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/OneZip", isDirectory: true)
            .appendingPathComponent("OneZip.log")
    }

    public static func log(_ category: String, _ message: String) {
        lock.lock()
        defer { lock.unlock() }
        do {
            let url = logFileURL
            let directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: directory.path
            )
            rotateIfNeeded(url)
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            let formatter = ISO8601DateFormatter()
            let line = "\(formatter.string(from: Date())) [\(category)] \(message)\n"
            try handle.write(contentsOf: Data(line.utf8))
            try handle.close()
        } catch {
            return
        }
    }

    private static func rotateIfNeeded(_ url: URL) {
        guard let attributes = try? FileManager.default.attributesOfItem(
            atPath: url.path
        ), let size = attributes[.size] as? UInt64, size >= maximumBytes else {
            return
        }
        let oldURL = url.deletingPathExtension().appendingPathExtension("1.log")
        try? FileManager.default.removeItem(at: oldURL)
        try? FileManager.default.moveItem(at: url, to: oldURL)
    }
}
