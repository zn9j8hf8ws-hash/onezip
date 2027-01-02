import CLibdeflate
import Foundation

/// F13：纯原生并行 ZIP 解压（stored / deflate，支持 ZIP64）。
/// 解析中央目录后按条目并行调用 libdeflate；遇到加密、非 stored/deflate、
/// 旧编码、符号链接、超大条目或任何错误时返回 false / 抛出，让调用方回退 7zz。
enum NativeZIPExtractor {
    private static let maxNativeEntryBytes: UInt64 = 128 * 1024 * 1024

    private struct Entry: Sendable {
        let path: String
        let isDirectory: Bool
        let method: UInt16
        let crc32: UInt32
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let dataOffset: UInt64
        let modified: Date?
        let unixMode: UInt32
    }

    private enum SkipReason: Error {
        case unsupported
    }

    static func extract(
        archiveURL: URL,
        destinationURL: URL,
        selectedPaths: [String],
        excludedPaths: [String],
        concurrency: Int,
        progress: ArchiveEngine.ProgressHandler?
    ) async throws -> Bool {
        let entries = try parse(archiveURL: archiveURL)
        let normalizedSelection = selectedPaths
            .map(ArchivePathValidator.normalized)
            .filter { !$0.isEmpty }
        let normalizedExcluded = excludedPaths
            .map(ArchivePathValidator.normalized)
            .filter { !$0.isEmpty }

        func isExcluded(_ path: String) -> Bool {
            normalizedExcluded.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
        func isSelected(_ path: String) -> Bool {
            normalizedSelection.isEmpty
                || normalizedSelection.contains { path == $0 || path.hasPrefix($0 + "/") }
        }

        var directories: [Entry] = []
        var files: [Entry] = []
        var matched = false
        for entry in entries {
            guard !isExcluded(entry.path) else { continue }
            if entry.isDirectory {
                if isSelected(entry.path) {
                    directories.append(entry)
                    matched = true
                }
            } else if isSelected(entry.path) {
                files.append(entry)
                matched = true
            }
        }
        guard normalizedSelection.isEmpty || matched else {
            throw SkipReason.unsupported
        }
        for entry in files where entry.uncompressedSize > maxNativeEntryBytes {
            throw SkipReason.unsupported
        }
        for entry in files where entry.compressedSize > maxNativeEntryBytes {
            throw SkipReason.unsupported
        }

        // 重名（含 APFS 大小写/变音符折叠后碰撞）不能丢数据：改为按 “名称 (2).扩展名” 重命名后写盘。
        let (renamedDirectories, renamedFiles) = assignCollisionFreePaths(
            directories: directories,
            files: files
        )

        let fileManager = FileManager.default
        // 记录涉及的目录及事前已存在的目录，失败清理时只删本次新建且为空的目录。
        var candidateDirPaths = Set<String>()
        for directory in renamedDirectories {
            candidateDirPaths.insert(destinationURL.appendingPathComponent(directory.path).path)
        }
        for entry in renamedFiles {
            var parent = (entry.path as NSString).deletingLastPathComponent
            while !parent.isEmpty && parent != "." {
                candidateDirPaths.insert(destinationURL.appendingPathComponent(parent).path)
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        let preexistingDirs = Set(candidateDirPaths.filter { fileManager.fileExists(atPath: $0) })
        let allDirTargets = renamedDirectories.map { destinationURL.appendingPathComponent($0.path) }

        do {
            try fileManager.createDirectory(at: destinationURL, withIntermediateDirectories: true)
            // 目录权限与修改时间推迟到全部文件写完后统一设置，避免只读目录（如 0555）写不进子文件。
            for target in allDirTargets.sorted(by: { $0.path.count < $1.path.count }) {
                try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
            }

            let applyDirAttributes: () -> Void = {
                for (directory, target) in zip(renamedDirectories, allDirTargets)
                    .sorted(by: { $0.0.path.count > $1.0.path.count }) {
                    applyAttributes(directory, to: target)
                }
            }

            let totalBytes = renamedFiles.reduce(UInt64(0)) { $0 + $1.uncompressedSize }
            if renamedFiles.isEmpty {
                applyDirAttributes()
                progress?(1, "完成")
                return true
            }

            // 给并发解压加一个总工作集预算，避免多个高压缩比大文件同时展开把内存顶到 1GB 以上；
            // 普通小文件的单文件工作集很小，并发数不会受影响。
            let memoryBudget: UInt64 = 256 * 1024 * 1024
            let maxEntryWorkingBytes = renamedFiles.reduce(UInt64(0)) { current, entry in
                let (sum, overflow) = entry.compressedSize.addingReportingOverflow(entry.uncompressedSize)
                return max(current, overflow ? UInt64.max : sum)
            }
            let cappedEntryBytes = min(max(maxEntryWorkingBytes, 1), memoryBudget)
            let memoryLimitedWorkers = max(1, Int(memoryBudget / cappedEntryBytes))
            let workerCount = max(
                1,
                min(
                    concurrency > 0 ? concurrency : ProcessInfo.processInfo.activeProcessorCount,
                    ProcessInfo.processInfo.activeProcessorCount,
                    renamedFiles.count,
                    memoryLimitedWorkers
                )
            )
            let progressState = ProgressState(total: totalBytes, progress: progress)
            let url = archiveURL
            let dest = destinationURL
            try await withThrowingTaskGroup(of: UInt64.self) { group in
                var nextIndex = 0
                func addNext() {
                    guard nextIndex < renamedFiles.count else { return }
                    let entry = renamedFiles[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        try Task.checkCancellation()
                        let bytes = try decode(entry, archiveURL: url, destinationURL: dest)
                        progressState.add(bytes: bytes, path: entry.path)
                        return bytes
                    }
                }
                for _ in 0..<workerCount {
                    addNext()
                }
                while try await group.next() != nil {
                    try Task.checkCancellation()
                    addNext()
                }
            }
            applyDirAttributes()
            progress?(1, "完成")
            return true
        } catch {
            // withThrowingTaskGroup 抛出前已等待所有子任务结束，此处清理不会与在写任务冲突。
            // 只删本次原生路线写的文件，再用 rmdir 从深到浅删空目录（非空目录自动跳过，不碰用户文件）。
            for entry in renamedFiles {
                try? fileManager.removeItem(at: destinationURL.appendingPathComponent(entry.path))
            }
            for path in candidateDirPaths.subtracting(preexistingDirs)
                .sorted(by: { $0.count > $1.count }) {
                _ = rmdir(path)
            }
            throw error
        }
    }

    /// 撞名条目不丢数据：按 APFS 折叠规则判定冲突后，用 “名称 (2).扩展名” 递增重命名。
    /// 目录被重命名时，其子条目前缀同步改写；重复目录条目合并到同一目标目录。
    private static func assignCollisionFreePaths(
        directories: [Entry],
        files: [Entry]
    ) -> (directories: [Entry], files: [Entry]) {
        struct Item {
            let entry: Entry
            let isDirectory: Bool
            let order: Int
        }
        var items: [Item] = []
        items.reserveCapacity(directories.count + files.count)
        for (index, entry) in directories.enumerated() {
            items.append(Item(entry: entry, isDirectory: true, order: index))
        }
        for (index, entry) in files.enumerated() {
            items.append(Item(entry: entry, isDirectory: false, order: directories.count + index))
        }
        items.sort { lhs, rhs in
            let lhsDepth = pathDepth(lhs.entry.path)
            let rhsDepth = pathDepth(rhs.entry.path)
            if lhsDepth != rhsDepth { return lhsDepth < rhsDepth }
            return lhs.order < rhs.order
        }

        var taken = Set<String>()
        taken.reserveCapacity(items.count)
        var resolvedDirPaths: [String: String] = [:]
        var outputDirectories: [Entry] = []
        var outputFiles: [Entry] = []

        for item in items {
            let original = item.entry.path
            let originalKey = ArchivePathValidator.collisionKey(original)
            if item.isDirectory, resolvedDirPaths[originalKey] != nil {
                // 重复目录（或仅大小写/字形等价的同一目录）复用已有落盘目录，不能改名成 d (2) 挪走子文件。
                continue
            }
            var candidate = original
            if let parent = parentPath(of: original),
               let mappedParent = resolvedDirPaths[ArchivePathValidator.collisionKey(parent)] {
                candidate = mappedParent + "/" + lastComponent(of: original)
            }
            var unique = candidate
            var suffixIndex = 2
            while taken.contains(ArchivePathValidator.collisionKey(unique)) {
                unique = appendingSuffix(to: candidate, index: suffixIndex)
                suffixIndex += 1
            }
            taken.insert(ArchivePathValidator.collisionKey(unique))
            if item.isDirectory {
                resolvedDirPaths[originalKey] = unique
            }
            if unique != original {
                OneZipDiagnostics.log(
                    "nativezip",
                    "collision renamed \(original) -> \(unique)"
                )
            }
            let mapped = Entry(
                path: unique,
                isDirectory: item.entry.isDirectory,
                method: item.entry.method,
                crc32: item.entry.crc32,
                compressedSize: item.entry.compressedSize,
                uncompressedSize: item.entry.uncompressedSize,
                dataOffset: item.entry.dataOffset,
                modified: item.entry.modified,
                unixMode: item.entry.unixMode
            )
            if item.isDirectory {
                outputDirectories.append(mapped)
            } else {
                outputFiles.append(mapped)
            }
        }
        return (outputDirectories, outputFiles)
    }

    private static func pathDepth(_ path: String) -> Int {
        path.reduce(0) { $1 == "/" ? $0 + 1 : $0 }
    }

    private static func parentPath(of path: String) -> String? {
        guard let slash = path.lastIndex(of: "/"), slash != path.startIndex else { return nil }
        return String(path[path.startIndex..<slash])
    }

    private static func lastComponent(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return path }
        return String(path[path.index(after: slash)...])
    }

    /// “a/b.txt” → “a/b (2).txt”，无扩展名则追加到末尾。
    private static func appendingSuffix(to path: String, index: Int) -> String {
        let parent = parentPath(of: path).map { $0 + "/" } ?? ""
        let name = lastComponent(of: path)
        let nsName = name as NSString
        let ext = nsName.pathExtension
        if !ext.isEmpty, !name.hasPrefix(".") {
            let base = nsName.deletingPathExtension
            return parent + base + " (\(index))." + ext
        }
        return parent + name + " (\(index))"
    }

    private final class ProgressState: @unchecked Sendable {
        private let lock = NSLock()
        private let total: UInt64
        private var completed: UInt64 = 0
        private let progress: ArchiveEngine.ProgressHandler?

        init(total: UInt64, progress: ArchiveEngine.ProgressHandler?) {
            self.total = total
            self.progress = progress
        }

        func add(bytes: UInt64, path: String) {
            lock.lock()
            completed += bytes
            let fraction = total == 0 ? 1 : min(1, Double(completed) / Double(total))
            lock.unlock()
            progress?(fraction, "解压 \(path)")
        }
    }

    private static func decode(
        _ entry: Entry,
        archiveURL: URL,
        destinationURL: URL
    ) throws -> UInt64 {
        let fileManager = FileManager.default
        let handle = try FileHandle(forReadingFrom: archiveURL)
        defer { try? handle.close() }
        let compressed: Data
        if entry.compressedSize == 0 {
            compressed = Data()
        } else {
            try handle.seek(toOffset: entry.dataOffset)
            guard let data = try handle.read(upToCount: Int(entry.compressedSize)),
                  data.count == Int(entry.compressedSize) else {
                throw ArchiveError.archiveCorrupted
            }
            compressed = data
        }

        let output: Data
        if entry.method == 0 {
            guard entry.compressedSize == entry.uncompressedSize else {
                throw ArchiveError.archiveCorrupted
            }
            output = compressed
        } else if entry.method == 8 {
            let outputSize = Int(entry.uncompressedSize)
            var buffer = Data(count: max(outputSize, 1))
            guard let decompressor = libdeflate_alloc_decompressor() else {
                throw ArchiveError.unsupportedMethod
            }
            defer { libdeflate_free_decompressor(decompressor) }
            var actualOut = 0
            let status = compressed.withUnsafeBytes { inputRaw in
                buffer.withUnsafeMutableBytes { outputRaw in
                    libdeflate_deflate_decompress(
                        decompressor,
                        inputRaw.baseAddress,
                        inputRaw.count,
                        outputRaw.baseAddress,
                        outputSize,
                        &actualOut
                    )
                }
            }
            guard status == LIBDEFLATE_SUCCESS, actualOut == outputSize else {
                throw ArchiveError.archiveCorrupted
            }
            buffer.removeSubrange(outputSize...)
            output = buffer
        } else {
            throw SkipReason.unsupported
        }

        let checksum: UInt32
        if output.isEmpty {
            checksum = 0
        } else {
            checksum = output.withUnsafeBytes { raw in
                libdeflate_crc32(0, raw.baseAddress, raw.count)
            }
        }
        guard checksum == entry.crc32 else {
            throw ArchiveError.archiveCorrupted
        }

        let target = destinationURL.appendingPathComponent(entry.path)
        try fileManager.createDirectory(
            at: target.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if fileManager.fileExists(atPath: target.path) {
            try fileManager.removeItem(at: target)
        }
        try output.write(to: target, options: .atomic)
        applyAttributes(entry, to: target)
        return entry.uncompressedSize
    }

    private static func applyAttributes(_ entry: Entry, to url: URL) {
        let fileManager = FileManager.default
        if entry.unixMode & 0o777 != 0 {
            try? fileManager.setAttributes(
                [.posixPermissions: Int(entry.unixMode & 0o777)],
                ofItemAtPath: url.path
            )
        }
        if let modified = entry.modified {
            try? fileManager.setAttributes(
                [.modificationDate: modified],
                ofItemAtPath: url.path
            )
        }
    }

    private static func parse(archiveURL: URL) throws -> [Entry] {
        let handle = try FileHandle(forReadingFrom: archiveURL)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        guard fileSize >= 22 else { throw SkipReason.unsupported }

        let tailLength = min(fileSize, 65_557)
        try handle.seek(toOffset: fileSize - tailLength)
        guard let tail = try handle.read(upToCount: Int(tailLength)) ?? nil else {
            throw SkipReason.unsupported
        }
        guard let eocdOffset = lastSignature(Data([0x50, 0x4B, 0x05, 0x06]), in: tail) else {
            throw SkipReason.unsupported
        }
        guard eocdOffset + 22 <= tail.count else { throw SkipReason.unsupported }
        let diskNumber = readUInt16(tail, at: eocdOffset + 4)
        let directoryDisk = readUInt16(tail, at: eocdOffset + 6)
        var totalEntries = UInt64(readUInt16(tail, at: eocdOffset + 10))
        var directorySize = UInt64(readUInt32(tail, at: eocdOffset + 12))
        var directoryOffset = UInt64(readUInt32(tail, at: eocdOffset + 16))
        guard diskNumber == 0, directoryDisk == 0 else { throw SkipReason.unsupported }

        if totalEntries == 0xFFFF || directorySize == 0xFFFF_FFFF || directoryOffset == 0xFFFF_FFFF {
            let eocdAbsolute = fileSize - tailLength + UInt64(eocdOffset)
            guard eocdAbsolute >= 20 else { throw SkipReason.unsupported }
            try handle.seek(toOffset: eocdAbsolute - 20)
            guard let locator = try handle.read(upToCount: 20) ?? nil,
                  readUInt32(locator, at: 0) == 0x0706_4B50 else {
                throw SkipReason.unsupported
            }
            let zip64Offset = readUInt64(locator, at: 8)
            try handle.seek(toOffset: zip64Offset)
            guard let record = try handle.read(upToCount: 56) ?? nil,
                  readUInt32(record, at: 0) == 0x0606_4B50 else {
                throw SkipReason.unsupported
            }
            totalEntries = readUInt64(record, at: 32)
            directorySize = readUInt64(record, at: 40)
            directoryOffset = readUInt64(record, at: 48)
        }
        guard directorySize <= 128 * 1024 * 1024,
              directoryOffset <= fileSize,
              directorySize <= fileSize - directoryOffset,
              totalEntries <= 2_000_000 else {
            throw SkipReason.unsupported
        }

        try handle.seek(toOffset: directoryOffset)
        guard let directory = try handle.read(upToCount: Int(directorySize)) ?? nil else {
            throw SkipReason.unsupported
        }

        var entries: [Entry] = []
        entries.reserveCapacity(Int(min(totalEntries, 10_000)))
        var offset = 0
        var parsedCount: UInt64 = 0
        while parsedCount < totalEntries, offset + 46 <= directory.count {
            guard readUInt32(directory, at: offset) == 0x0201_4B50 else {
                throw SkipReason.unsupported
            }
            let versionMadeBy = readUInt16(directory, at: offset + 4)
            let flags = readUInt16(directory, at: offset + 8)
            let method = readUInt16(directory, at: offset + 10)
            let modTime = readUInt16(directory, at: offset + 12)
            let modDate = readUInt16(directory, at: offset + 14)
            let crc = readUInt32(directory, at: offset + 16)
            var compressedSize = UInt64(readUInt32(directory, at: offset + 20))
            var uncompressedSize = UInt64(readUInt32(directory, at: offset + 24))
            let nameLength = Int(readUInt16(directory, at: offset + 28))
            let extraLength = Int(readUInt16(directory, at: offset + 30))
            let commentLength = Int(readUInt16(directory, at: offset + 32))
            let diskStart = readUInt16(directory, at: offset + 34)
            let externalAttributes = readUInt32(directory, at: offset + 38)
            var localOffset = UInt64(readUInt32(directory, at: offset + 42))
            let nameStart = offset + 46
            let extraStart = nameStart + nameLength
            let nextOffset = extraStart + extraLength + commentLength
            guard nextOffset <= directory.count else { throw SkipReason.unsupported }

            if compressedSize == 0xFFFF_FFFF
                || uncompressedSize == 0xFFFF_FFFF
                || localOffset == 0xFFFF_FFFF
                || diskStart == 0xFFFF {
                let extra = directory.subdata(in: extraStart..<(extraStart + extraLength))
                var extraOffset = 0
                var foundZip64 = false
                while extraOffset + 4 <= extra.count {
                    let identifier = readUInt16(extra, at: extraOffset)
                    let length = Int(readUInt16(extra, at: extraOffset + 2))
                    let valueStart = extraOffset + 4
                    guard valueStart + length <= extra.count else { break }
                    if identifier == 0x0001 {
                        var valueOffset = valueStart
                        let end = valueStart + length
                        if uncompressedSize == 0xFFFF_FFFF, valueOffset + 8 <= end {
                            uncompressedSize = readUInt64(extra, at: valueOffset)
                            valueOffset += 8
                        }
                        if compressedSize == 0xFFFF_FFFF, valueOffset + 8 <= end {
                            compressedSize = readUInt64(extra, at: valueOffset)
                            valueOffset += 8
                        }
                        if localOffset == 0xFFFF_FFFF, valueOffset + 8 <= end {
                            localOffset = readUInt64(extra, at: valueOffset)
                            valueOffset += 8
                        }
                        foundZip64 = true
                        break
                    }
                    extraOffset = valueStart + length
                }
                guard foundZip64,
                      uncompressedSize != 0xFFFF_FFFF,
                      compressedSize != 0xFFFF_FFFF,
                      localOffset != 0xFFFF_FFFF else {
                    throw SkipReason.unsupported
                }
            }

            guard flags & (1 | 0x40 | 0x2000) == 0 else { throw SkipReason.unsupported }
            guard method == 0 || method == 8 else { throw SkipReason.unsupported }
            let nameData = directory.subdata(in: nameStart..<extraStart)
            // 没有 UTF-8 标志位的非 ASCII 文件名可能是 GBK/Big5 等旧编码，交给 7zz/unar 回退；
            // 纯 ASCII 名在所有编码里字节相同，可以安全地走原生路线。
            if flags & 0x0800 == 0, nameData.contains(where: { $0 >= 0x80 }) {
                throw SkipReason.unsupported
            }
            guard let rawName = String(data: nameData, encoding: .utf8) else {
                throw SkipReason.unsupported
            }
            guard !rawName.hasPrefix("/"), !rawName.hasPrefix("\\") else {
                throw SkipReason.unsupported
            }
            let normalizedName = ArchivePathValidator.normalized(rawName)
            guard ArchivePathValidator.isSafe(normalizedName) else {
                throw SkipReason.unsupported
            }
            let hostOS = UInt8((versionMadeBy >> 8) & 0xFF)
            let unixMode: UInt32 = hostOS == 3 ? (externalAttributes >> 16) & 0xFFFF : 0
            let fileType = unixMode & 0o170000
            guard fileType != 0o120000 else { throw SkipReason.unsupported }
            let isDirectory = rawName.hasSuffix("/") || fileType == 0o040000
            if isDirectory {
                entries.append(Entry(
                    path: normalizedName,
                    isDirectory: true,
                    method: method,
                    crc32: crc,
                    compressedSize: compressedSize,
                    uncompressedSize: uncompressedSize,
                    dataOffset: 0,
                    modified: dosDate(modDate, modTime),
                    unixMode: unixMode
                ))
                offset = nextOffset
                parsedCount += 1
                continue
            }

            guard localOffset <= fileSize, fileSize - localOffset >= 30 else {
                throw SkipReason.unsupported
            }
            try handle.seek(toOffset: localOffset)
            guard let localHeader = try handle.read(upToCount: 30) ?? nil,
                  readUInt32(localHeader, at: 0) == 0x0403_4B50 else {
                throw SkipReason.unsupported
            }
            let localNameLength = UInt64(readUInt16(localHeader, at: 26))
            let localExtraLength = UInt64(readUInt16(localHeader, at: 28))
            let headerSize = localOffset + 30 + localNameLength + localExtraLength
            guard headerSize <= fileSize, compressedSize <= fileSize - headerSize else {
                throw SkipReason.unsupported
            }
            entries.append(Entry(
                path: normalizedName,
                isDirectory: false,
                method: method,
                crc32: crc,
                compressedSize: compressedSize,
                uncompressedSize: uncompressedSize,
                dataOffset: headerSize,
                modified: dosDate(modDate, modTime),
                unixMode: unixMode
            ))
            offset = nextOffset
            parsedCount += 1
        }
        guard parsedCount == totalEntries else { throw SkipReason.unsupported }
        return entries
    }

    private static func dosDate(_ date: UInt16, _ time: UInt16) -> Date? {
        let year = Int((date >> 9) & 0x7F) + 1980
        let month = Int((date >> 5) & 0x0F)
        let day = Int(date & 0x1F)
        let hour = Int((time >> 11) & 0x1F)
        let minute = Int((time >> 5) & 0x3F)
        let second = Int(time & 0x1F) * 2
        guard (1...12).contains(month), (1...31).contains(day),
              (0...23).contains(hour), (0...59).contains(minute),
              (0...59).contains(second) else {
            return nil
        }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        return Calendar.current.date(from: components)
    }

    private static func lastSignature(_ signature: Data, in data: Data) -> Int? {
        guard data.count >= signature.count else { return nil }
        var index = data.count - signature.count
        while index >= 0 {
            if data.subdata(in: index..<(index + signature.count)) == signature {
                return index
            }
            index -= 1
        }
        return nil
    }

    private static func readUInt16(_ data: Data, at offset: Int) -> UInt16 {
        guard offset + 2 <= data.count else { return 0 }
        return data.withUnsafeBytes {
            UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
        }
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        guard offset + 4 <= data.count else { return 0 }
        return data.withUnsafeBytes {
            UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        }
    }

    private static func readUInt64(_ data: Data, at offset: Int) -> UInt64 {
        guard offset + 8 <= data.count else { return 0 }
        return data.withUnsafeBytes {
            UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
        }
    }
}
