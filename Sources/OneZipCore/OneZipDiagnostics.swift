import Foundation

public enum OneZipDiagnostics {
    private static let lock = NSLock()
    /// 单个日志文件上限 100MB；超限时滚动为 .1.log，旧备份先清理，保证占用不超过约 100MB。
    private static let maximumBytes: UInt64 = 100 * 1024 * 1024
    private static let retention: TimeInterval = 72 * 3600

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
            cleanupOldFiles(in: directory)
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            let formatter = ISO8601DateFormatter()
            let pid = ProcessInfo.processInfo.processIdentifier
            let line = "\(formatter.string(from: Date())) [\(category)] [pid \(pid)] \(message)\n"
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

    private static func cleanupOldFiles(in directory: URL) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let cutoff = Date().addingTimeInterval(-retention)
        for item in items {
            let date = (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            if date < cutoff { try? fm.removeItem(at: item) }
        }
    }

    /// 生成可附在问题反馈里的诊断摘要（不含密码和文件内容）。
    public static func summary() -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        var text = LF(
            "OneZip %@ (%@)\nmacOS: %@\nArch: %@\n\n最近日志：\n",
            version,
            build,
            os,
            ProcessInfo.processInfo.machineHardwareName
        )
        if let data = try? Data(contentsOf: logFileURL),
           let content = String(data: data.suffix(16 * 1024), encoding: .utf8) {
            let lines = content.split(separator: "\n").suffix(60)
            text += lines.joined(separator: "\n")
        } else {
            text += L("（暂无日志）")
        }
        return text
    }
}

private extension ProcessInfo {
    var machineHardwareName: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { bytes in
            let ptr = bytes.bindMemory(to: CChar.self).baseAddress!
            return String(cString: ptr)
        }
    }
}
