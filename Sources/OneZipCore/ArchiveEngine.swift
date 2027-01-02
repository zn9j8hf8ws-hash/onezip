import Foundation
import zlib
#if canImport(Darwin)
import Darwin
#endif

public final class ArchiveEngine: @unchecked Sendable {
    public static let shared = ArchiveEngine()

    public typealias ProgressHandler = @Sendable (Double, String?) -> Void

    private let fileManager = FileManager.default

    public init() {}

    public func list(archiveURL: URL, password: String? = nil) async throws -> ArchiveContents {
        try validatePassword(password)
        if isCompressedTar(archiveURL) {
            let temporaryDirectory = try makeTemporaryDirectory()
            defer { try? fileManager.removeItem(at: temporaryDirectory) }
            let tarURL = try await materializeTar(
                archiveURL: archiveURL,
                in: temporaryDirectory
            )
            let inner = try await list(archiveURL: tarURL, password: nil)
            return ArchiveContents(
                url: archiveURL,
                entries: inner.entries,
                formatName: compressedTarFormatName(for: archiveURL)
            )
        }
        if isLZ4(archiveURL) {
            guard let info = try lz4FrameInfo(archiveURL) else {
                throw ArchiveError.unsupportedFormat
            }
            let name = archiveURL.deletingPathExtension().lastPathComponent
            let contentSize = info.contentSize.flatMap { $0 <= UInt64(Int64.max) ? Int64($0) : nil }
            return ArchiveContents(
                url: archiveURL,
                entries: [ArchiveEntry(
                    path: name,
                    isDirectory: false,
                    size: contentSize ?? 0,
                    hasKnownSize: contentSize != nil,
                    modified: (try? archiveURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                    isEncrypted: false
                )],
                formatName: "LZ4"
            )
        }
        if isBzip2(archiveURL), !archiveURL.lastPathComponent.lowercased().hasSuffix(".tar.bz2"),
           !archiveURL.lastPathComponent.lowercased().hasSuffix(".tbz"),
           !archiveURL.lastPathComponent.lowercased().hasSuffix(".tbz2") {
            let directory = try makeTemporaryDirectory()
            defer { try? fileManager.removeItem(at: directory) }
            let output = directory.appendingPathComponent("stream")
            let size = try decompressBzip2(archiveURL, to: output)
            let name = archiveURL.deletingPathExtension().lastPathComponent
            return ArchiveContents(
                url: archiveURL,
                entries: [ArchiveEntry(
                    path: name,
                    isDirectory: false,
                    size: size,
                    hasKnownSize: true,
                    modified: (try? archiveURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                    isEncrypted: false
                )],
                formatName: "BZIP2"
            )
        }
        var sanitizedDirectory: URL?
        var effectiveArchiveURL = archiveURL
        if isGzip(archiveURL) || isBzip2(archiveURL) || isXZ(archiveURL),
           let sanitized = try? sanitizeSingleStreamTrailingData(archiveURL) {
            sanitizedDirectory = sanitized.deletingLastPathComponent()
            effectiveArchiveURL = sanitized
        }
        defer {
            if let sanitizedDirectory { try? fileManager.removeItem(at: sanitizedDirectory) }
        }
        var arguments = ["l", "-slt", "-ba", "-sccUTF-8", "--"]
        arguments.append(effectiveArchiveURL.path)

        let result = try await run(arguments: arguments, password: password)
        guard result.status == 0 else {
            if isZIP(archiveURL),
               let recovered = recoverCorruptedZIP(archiveURL),
               !recovered.isEmpty {
                return ArchiveContents(
                    url: archiveURL,
                    entries: try addingImplicitDirectories(to: recovered),
                    formatName: "ZIP（目录受损，只读恢复）",
                    isRecovered: true
                )
            }
            throw classifyFailure(output: result.combinedOutput, status: result.status)
        }

        let parsed = ArchiveEntryParser.parseListing(result.stdout)
        let rawEntryCount = parsed.blockCount
        var entries = parsed.entries
        if entries.isEmpty, isSingleStream(archiveURL) {
            let synthesizedName = archiveURL.deletingPathExtension().lastPathComponent
            let reportedSize = reportedStreamSize(from: result.stdout)
            entries = [
                ArchiveEntry(
                    path: synthesizedName,
                    isDirectory: false,
                    size: reportedSize ?? 0,
                    hasKnownSize: reportedSize != nil,
                    modified: nil,
                    isEncrypted: false
                )
            ]
        }
        var legacyEncoding: String?
        if isZIP(archiveURL),
           let recovered = try? await recoverZIPListing(
               archiveURL,
               originalEntries: entries
           ) {
            entries = recovered.entries
            legacyEncoding = recovered.encoding
        }
        OneZipDiagnostics.log(
            "engine",
            "list outputBytes=\(result.stdout.utf8.count) rawEntries=\(rawEntryCount) parsedEntries=\(entries.count)"
        )
        if rawEntryCount > 0, entries.count < rawEntryCount {
            throw ArchiveError.listingIncomplete(
                "原始目录包含 \(rawEntryCount) 项，只成功解析 \(entries.count) 项。"
            )
        }
        guard entries.allSatisfy({ ArchivePathValidator.isSafe($0.path) }) else {
            throw ArchiveError.failed("压缩包包含不安全路径，OneZip 已阻止打开。")
        }
        entries = try addingImplicitDirectories(to: entries)
        let formatName = archiveFormatName(for: archiveURL, output: result.stdout)
        return ArchiveContents(
            url: archiveURL,
            entries: entries,
            formatName: formatName,
            legacyEncoding: legacyEncoding
        )
    }

    /// A14：流式列目录。普通 7zz 支持的归档逐块解析并通过 onBatch 分批回调（主队列），
    /// 其余特殊格式/带密码归档回退一次性 list 后回调一次，调用方行为一致。
    public func listStreaming(
        archiveURL: URL,
        password: String? = nil,
        onBatch: @escaping @Sendable ([ArchiveEntry]) -> Void
    ) async throws -> ArchiveContents {
        try validatePassword(password)
        let useFallback = password?.isEmpty == false
            || isLZ4(archiveURL)
            || isBzip2(archiveURL)
            || isCompressedTar(archiveURL)
            || isGzip(archiveURL)
            || isXZ(archiveURL)
            || isSingleStream(archiveURL)
        if useFallback {
            let contents = try await list(archiveURL: archiveURL, password: password)
            DispatchQueue.main.async { onBatch(contents.entries) }
            return contents
        }
        var args = ["l", "-slt", "-ba", "-sccUTF-8", "--"]
        args.append(archiveURL.path)
        let exe = try executableURL()

        let process = Process()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.executableURL = exe
        process.arguments = args
        process.environment = [
            "LANG": "en_US.UTF-8",
            "LC_ALL": "en_US.UTF-8",
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"
        ]
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        final class StreamState: @unchecked Sendable {
            let lock = NSLock()
            var entries: [ArchiveEntry] = []
            var readError: Error?
        }
        let state = StreamState()
        let cancellationFlag = CancellationFlag()
        let group = DispatchGroup()
        let readQueue = DispatchQueue(label: "onezip.listing.stream", qos: .userInitiated)

        group.enter()
        readQueue.async {
            defer { group.leave() }
            var lineBytes: [UInt8] = []
            var currentBlock: [String] = []
            var pendingBatch: [ArchiveEntry] = []
            var pendingBytes = 0
            var totalParsed = 0
            var sawUnsafePath = false

            func acceptParsedEntry(_ entry: ArchiveEntry) {
                guard !sawUnsafePath else { return }
                guard ArchivePathValidator.isSafe(entry.path) else {
                    sawUnsafePath = true
                    pendingBatch.removeAll(keepingCapacity: false)
                    pendingBytes = 0
                    state.lock.lock()
                    if state.readError == nil {
                        state.readError = ArchiveError.failed("压缩包包含不安全路径，OneZip 已阻止打开。")
                    }
                    state.lock.unlock()
                    return
                }
                pendingBatch.append(entry)
                pendingBytes += entry.path.utf8.count + 64
            }

            func flushBatch(force: Bool) {
                guard !sawUnsafePath else { return }
                guard !pendingBatch.isEmpty, force || pendingBatch.count >= 200 || pendingBytes >= 256 * 1024 else { return }
                let batch = pendingBatch
                pendingBatch = []
                pendingBytes = 0
                state.lock.lock(); state.entries.append(contentsOf: batch); state.lock.unlock()
                DispatchQueue.main.async { onBatch(batch) }
            }
            func handleLine(_ line: String) {
                if line.hasPrefix("Path = ") {
                    if !currentBlock.isEmpty {
                        if let entry = ArchiveEntryParser.parse(blockLines: currentBlock) {
                            acceptParsedEntry(entry)
                        }
                    }
                    currentBlock = [line]
                } else if !currentBlock.isEmpty {
                    currentBlock.append(line)
                }
                totalParsed += 1
                if totalParsed.isMultiple(of: 100) || pendingBatch.count >= 200 {
                    flushBatch(force: false)
                }
            }
            let handle = stdoutPipe.fileHandleForReading
            var cancelled = false
            while true {
                if cancellationFlag.isSet { cancelled = true }
                let data = handle.availableData
                if data.isEmpty { break }
                if cancelled { continue }
                for byte in data {
                    if byte == 0x0A {
                        if let line = String(bytes: lineBytes, encoding: .utf8) {
                            handleLine(String(line.drop(while: { $0 == "\r" })))
                        }
                        lineBytes.removeAll(keepingCapacity: true)
                    } else {
                        lineBytes.append(byte)
                    }
                }
            }
            if cancelled {
                state.lock.lock(); state.readError = ArchiveError.cancelled; state.lock.unlock()
                return
            }
            if !lineBytes.isEmpty, let line = String(bytes: lineBytes, encoding: .utf8) {
                handleLine(String(line.drop(while: { $0 == "\r" })))
            }
            if !currentBlock.isEmpty, let entry = ArchiveEntryParser.parse(blockLines: currentBlock) {
                acceptParsedEntry(entry)
            }
            flushBatch(force: true)
        }

        let startedAt = Date()
        let launchState = ProcessLaunchState()
        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { proc in
                    group.notify(queue: .global(qos: .userInitiated)) {
                        state.lock.lock()
                        let readError = state.readError
                        var entries = state.entries
                        state.lock.unlock()
                        if cancellationFlag.isSet {
                            continuation.resume(throwing: ArchiveError.cancelled)
                            return
                        }
                        if let readError {
                            continuation.resume(throwing: readError)
                            return
                        }
                        if proc.terminationStatus != 0 {
                            continuation.resume(returning: -1)
                            return
                        }
                        // 补齐隐式目录并校验安全路径（在后台线程完成，不阻塞主线程）
                        do {
                            entries = try self.addingImplicitDirectories(to: entries, preserveOrder: true)
                        } catch {
                            continuation.resume(throwing: error)
                            return
                        }
                        let bad = entries.contains { !ArchivePathValidator.isSafe($0.path) }
                        if bad {
                            continuation.resume(throwing: ArchiveError.failed("压缩包包含不安全路径，OneZip 已阻止打开。"))
                            return
                        }
                        state.lock.lock(); state.entries = entries; state.lock.unlock()
                        continuation.resume(returning: proc.terminationStatus)
                    }
                }
                group.enter()
                do {
                    try process.run()
                    launchState.markLaunched()
                    if Task.isCancelled {
                        cancellationFlag.set()
                        launchState.terminateIfLaunched(process)
                    }
                    // stderr 只由一个读者消费，避免与 terminationHandler 抢同一个管道。
                    DispatchQueue.global(qos: .utility).async {
                        defer { group.leave() }
                        let errHandle = stderrPipe.fileHandleForReading
                        while true {
                            let d = errHandle.availableData
                            if d.isEmpty { break }
                        }
                    }
                } catch {
                    group.leave()
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            cancellationFlag.set()
            launchState.terminateIfLaunched(process)
        }
        _ = startedAt
        if Task.isCancelled || cancellationFlag.isSet {
            throw ArchiveError.cancelled
        }
        if status != 0 {
            if isZIP(archiveURL), let recovered = recoverCorruptedZIP(archiveURL), !recovered.isEmpty {
                let fixed = try addingImplicitDirectories(to: recovered)
                DispatchQueue.main.async { onBatch(fixed) }
                return ArchiveContents(url: archiveURL, entries: fixed, formatName: "ZIP（目录受损，只读恢复）", isRecovered: true)
            }
            throw ArchiveError.failed("无法读取压缩包目录。")
        }
        let readEntries: () -> [ArchiveEntry] = {
            state.lock.lock()
            defer { state.lock.unlock() }
            return state.entries
        }
        var entries = readEntries()
        // 旧编码 ZIP 文件名恢复（仅在需要时执行，可能替换条目）
        var legacyEncoding: String?
        if isZIP(archiveURL), let recovered = try? await recoverZIPListing(archiveURL, originalEntries: entries) {
            let recoveredEntries = recovered.entries
            entries = recoveredEntries
            legacyEncoding = recovered.encoding
            DispatchQueue.main.async { onBatch(recoveredEntries) }
        }
        let formatName = archiveFormatName(for: archiveURL, output: "")
        OneZipDiagnostics.log("engine", "streamList entries=\(entries.count) elapsed=\(Self.elapsed(since: startedAt))")
        return ArchiveContents(url: archiveURL, entries: entries, formatName: formatName, legacyEncoding: legacyEncoding)
    }

    public func extract(
        _ request: ExtractionRequest,
        progress: ProgressHandler? = nil
    ) async throws {
        try validatePassword(request.password)
        if isBzip2(request.archiveURL), !request.archiveURL.lastPathComponent.lowercased().hasSuffix(".tar.bz2"),
           !request.archiveURL.lastPathComponent.lowercased().hasSuffix(".tbz"),
           !request.archiveURL.lastPathComponent.lowercased().hasSuffix(".tbz2") {
            let name = request.archiveURL.deletingPathExtension().lastPathComponent
            try fileManager.createDirectory(at: request.destinationURL, withIntermediateDirectories: true)
            guard request.selectedPaths.isEmpty || request.selectedPaths.contains(name) else { return }
            _ = try decompressBzip2(request.archiveURL, to: request.destinationURL.appendingPathComponent(name))
            progress?(1, "完成")
            return
        }
        if isCompressedTar(request.archiveURL) {
            let temporaryDirectory = try makeTemporaryDirectory()
            defer { try? fileManager.removeItem(at: temporaryDirectory) }
            let tarURL = try await materializeTar(
                archiveURL: request.archiveURL,
                in: temporaryDirectory,
                progress: { value, detail in
                    progress?(value * 0.1, detail)
                }
            )
            try await extract(
                ExtractionRequest(
                    archiveURL: tarURL,
                    destinationURL: request.destinationURL,
                    selectedPaths: request.selectedPaths,
                    password: nil
                ),
                progress: { value, detail in
                    progress?(0.1 + value * 0.9, detail)
                }
            )
            return
        }
        if isZIP(request.archiveURL),
           let encoding = request.legacyEncoding?.lowercased(),
           !["utf-8", "utf8", "ascii"].contains(encoding) {
            try await extractWithUnar(request, progress: progress)
            return
        }
        if isZIP(request.archiveURL),
           request.parallelZIP,
           request.password == nil || request.password?.isEmpty == true {
            let startedAt = Date()
            do {
                let handled = try await NativeZIPExtractor.extract(
                    archiveURL: request.archiveURL,
                    destinationURL: request.destinationURL,
                    selectedPaths: request.selectedPaths,
                    excludedPaths: request.excludedPaths,
                    concurrency: request.concurrency,
                    progress: progress
                )
                if handled {
                    OneZipDiagnostics.log(
                        "nativezip",
                        "handled entries selected=\(request.selectedPaths.count) elapsed=\(Self.elapsed(since: startedAt))"
                    )
                    return
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                OneZipDiagnostics.log(
                    "nativezip",
                    "fallback reason=\(error.localizedDescription)"
                )
            }
        }
        if request.archiveURL.pathExtension.lowercased() == "tar",
           containsGNUSparseMarker(request.archiveURL) {
            try await extractSparseTarWithSystemTar(request, progress: progress)
            return
        }

        var sanitizedDirectory: URL?
        var effectiveArchiveURL = request.archiveURL
        if isGzip(request.archiveURL) || isBzip2(request.archiveURL) || isXZ(request.archiveURL),
           let sanitized = try? sanitizeSingleStreamTrailingData(request.archiveURL) {
            sanitizedDirectory = sanitized.deletingLastPathComponent()
            effectiveArchiveURL = sanitized
        }
        defer {
            if let sanitizedDirectory { try? fileManager.removeItem(at: sanitizedDirectory) }
        }
        var arguments = [
            "x", "-y", "-bb1", "-bsp1", "-bso1", "-sccUTF-8",
            "-o\(request.destinationURL.path)"
        ]
        if await hasCaseInsensitiveCollision(
            archiveURL: effectiveArchiveURL,
            password: request.password
        ) {
            // 7zz 在大小写不敏感的 APFS 上会直接覆盖仅大小写不同的同名条目；
            // -aou 让后解出的同名条目自动加序号，避免静默少文件。
            arguments.append("-aou")
            OneZipDiagnostics.log("engine", "extract collision guard enabled (7zz -aou)")
        }
        let effectiveSelection: [String]
        if isZIP(request.archiveURL), !request.selectedPaths.isEmpty {
            effectiveSelection = await mapZIPSelectionToRawPaths(
                request.selectedPaths,
                archiveURL: request.archiveURL
            )
        } else {
            effectiveSelection = request.selectedPaths
        }
        arguments.append(contentsOf: request.excludedPaths.map { "-x!\($0)" })
        // 用 -- 结束开关解析，避免包内以 - 或 @ 开头的文件名被 7zz 当成开关/列表文件。
        arguments.append("--")
        arguments.append(effectiveArchiveURL.path)
        if !isSingleStream(request.archiveURL) {
            arguments.append(contentsOf: effectiveSelection)
        }

        let result = try await run(
            arguments: arguments,
            password: request.password,
            progress: progress
        )
        guard result.status == 0 else {
            if isZIP(request.archiveURL), !isPasswordFailure(result.combinedOutput) {
                if (try? extractRecoveredZIP(request, progress: progress)) == true { return }
            }
            if (isRAR(request.archiveURL) || isZIP(request.archiveURL)),
               !isPasswordFailure(result.combinedOutput) {
                try await extractWithUnar(request, progress: progress)
                return
            }
            throw classifyFailure(output: result.combinedOutput, status: result.status)
        }
        if isZIP(request.archiveURL) {
            normalizeExtractedBackslashPaths(in: request.destinationURL)
        }
    }

    public func create(
        _ incomingRequest: PackagingRequest,
        progress: ProgressHandler? = nil
    ) async throws {
        let originalDestination = incomingRequest.destinationURL
        let isSplit = incomingRequest.splitVolumeSize != nil
            && (incomingRequest.format == .zip || incomingRequest.format == .sevenZip)
        if isSplit {
            try? fileManager.removeItem(at: originalDestination)
            try await createArchiveContent(incomingRequest, progress: progress)
            return
        }
        let temporaryDestination = originalDestination.deletingLastPathComponent()
            .appendingPathComponent(".onezip-\(UUID().uuidString).tmp")
        defer { try? fileManager.removeItem(at: temporaryDestination) }
        try await createArchiveContent(
            incomingRequest.withDestination(temporaryDestination),
            progress: progress
        )
        if fileManager.fileExists(atPath: originalDestination.path) {
            _ = try fileManager.replaceItemAt(
                originalDestination,
                withItemAt: temporaryDestination
            )
        } else {
            try fileManager.moveItem(
                at: temporaryDestination,
                to: originalDestination
            )
        }
    }

    private func createArchiveContent(
        _ request: PackagingRequest,
        progress: ProgressHandler? = nil
    ) async throws {
        try validatePassword(request.password)
        if request.format.isTarFamily, request.password?.isEmpty == false {
            throw ArchiveError.failed("TAR 格式不支持密码保护。")
        }
        if request.format.isTarFamily, request.splitVolumeSize != nil {
            throw ArchiveError.failed("TAR 格式不支持分卷。")
        }
        try? fileManager.removeItem(at: request.destinationURL)

        let excludeRules = request.excludePatterns.map {
            ExcludeRule(pattern: $0, kind: ExcludeMatcher.guessKind(for: $0))
        }

        var stagedSources: [String] = request.sources.map(\.path)
        var workingDirectory: URL?
        var temporaryStage: WindowsPackagingStage?
        if request.windowsFriendlyNames {
            let stage = try WindowsPackagingStager.stage(
                sources: request.sources,
                filterAuxiliaryFiles: request.filterAuxiliaryFiles,
                excludeRules: excludeRules,
                actions: request.windowsNameActions,
                filterSpecialFiles: true,
                fileManager: fileManager
            )
            guard !stage.itemNames.isEmpty else {
                try? fileManager.removeItem(at: stage.directory)
                throw ArchiveError.failed("所有源项目都被过滤，没有可压缩的内容。")
            }
            temporaryStage = stage
            stagedSources = stage.itemNames
            workingDirectory = stage.directory
        }
        defer {
            if let temporaryStage {
                try? fileManager.removeItem(at: temporaryStage.directory)
            }
        }

        // 直接交给 7zz 时，先把不可压缩的 FIFO / 套接字等特殊文件排除掉（与辅助文件过滤开关无关，避免打开管道卡死）。
        var specialExclusions: [String] = []
        if !request.windowsFriendlyNames {
            var filtered: [String] = []
            for sourcePath in stagedSources {
                let url = URL(fileURLWithPath: sourcePath, relativeTo: workingDirectory)
                if isSpecialSource(url) { continue }
                filtered.append(sourcePath)
            }
            stagedSources = filtered
            guard !stagedSources.isEmpty else {
                throw ArchiveError.failed("所有源项目都被过滤，没有可压缩的内容。")
            }
            for sourcePath in stagedSources {
                let url = URL(fileURLWithPath: sourcePath, relativeTo: workingDirectory)
                specialExclusions.append(contentsOf: specialRelativePaths(in: url, rootName: url.lastPathComponent))
            }
        }

        if request.format.isTarFamily {
            if request.format == .tar {
                try await createArchivePass(
                    format: request.format,
                    destination: request.destinationURL,
                    sources: stagedSources,
                    workingDirectory: workingDirectory,
                    request: request,
                    excludeRules: excludeRules,
                    specialExclusions: specialExclusions,
                    compressionLevelOverride: nil,
                    progress: progress
                )
            } else {
                let tempDirectory = try makeTemporaryDirectory()
                defer { try? fileManager.removeItem(at: tempDirectory) }
                let tarURL = tempDirectory.appendingPathComponent("onezip-archive.tar")
                try await createArchivePass(
                    format: .tar,
                    destination: tarURL,
                    sources: stagedSources,
                    workingDirectory: workingDirectory,
                    request: request,
                    excludeRules: excludeRules,
                    specialExclusions: specialExclusions,
                    compressionLevelOverride: nil,
                    progress: nil
                )
                let compressArgs: [String] = [
                    "a", "-y", "-bb1", "-bsp1", "-bso1",
                    "-t\(compressedTarFormatSwitch(for: request.format))",
                    "-mx=\(request.compressionLevel.rawValue)",
                    request.destinationURL.path,
                    tarURL.lastPathComponent
                ]
                let result = try await run(
                    arguments: compressArgs,
                    password: nil,
                    passwordVerification: false,
                    progress: progress,
                    workingDirectory: tempDirectory
                )
                guard result.status == 0 else {
                    throw classifyFailure(output: result.combinedOutput, status: result.status)
                }
            }
            return
        }

        // 已压缩格式（图片、视频、压缩包等）使用“仅存储”，减少无效耗时。
        if request.skipLowYieldCompression,
           request.format == .zip || request.format == .sevenZip,
           request.compressionLevel != .store,
           request.splitVolumeSize == nil {
            let effectiveSources = stagedSources.map { path -> URL in
                if let workingDirectory {
                    return workingDirectory.appendingPathComponent(path)
                }
                return URL(fileURLWithPath: path)
            }
            let partition = PackagingSourceScanner.partitionLowYield(effectiveSources, snapshots: request.sourceSnapshots)
            if !partition.stored.isEmpty && !partition.compressed.isEmpty {
                let storedNames = Set(partition.stored.map(\.lastPathComponent))
                let storedSources = stagedSources.filter { storedNames.contains(($0 as NSString).lastPathComponent) }
                let compressedSources = stagedSources.filter { !storedNames.contains(($0 as NSString).lastPathComponent) }
                try await createArchivePass(
                    format: request.format,
                    destination: request.destinationURL,
                    sources: storedSources,
                    workingDirectory: workingDirectory,
                    request: request,
                    excludeRules: excludeRules,
                    specialExclusions: specialExclusions,
                    compressionLevelOverride: .store,
                    progress: nil,
                    append: false
                )
                try await createArchivePass(
                    format: request.format,
                    destination: request.destinationURL,
                    sources: compressedSources,
                    workingDirectory: workingDirectory,
                    request: request,
                    excludeRules: excludeRules,
                    specialExclusions: specialExclusions,
                    compressionLevelOverride: nil,
                    progress: progress,
                    append: true
                )
                if request.format == .zip,
                   request.splitVolumeSize == nil,
                   let comment = request.archiveComment, !comment.isEmpty {
                    try? ZIPCommentWriter.appendComment(comment, to: request.destinationURL)
                }
                return
            }
            if !partition.stored.isEmpty && partition.compressed.isEmpty {
                try await createArchivePass(
                    format: request.format,
                    destination: request.destinationURL,
                    sources: stagedSources,
                    workingDirectory: workingDirectory,
                    request: request,
                    excludeRules: excludeRules,
                    specialExclusions: specialExclusions,
                    compressionLevelOverride: .store,
                    progress: progress
                )
                if request.format == .zip,
                   request.splitVolumeSize == nil,
                   let comment = request.archiveComment, !comment.isEmpty {
                    try? ZIPCommentWriter.appendComment(comment, to: request.destinationURL)
                }
                return
            }
        }

        try await createArchivePass(
            format: request.format,
            destination: request.destinationURL,
            sources: stagedSources,
            workingDirectory: workingDirectory,
            request: request,
            excludeRules: excludeRules,
            specialExclusions: specialExclusions,
            compressionLevelOverride: nil,
            progress: progress
        )
        if request.format == .zip,
           request.splitVolumeSize == nil,
           let comment = request.archiveComment, !comment.isEmpty {
            try? ZIPCommentWriter.appendComment(comment, to: request.destinationURL)
        }
    }

    private func createArchivePass(
        format: ArchiveFormat,
        destination: URL,
        sources: [String],
        workingDirectory: URL?,
        request: PackagingRequest,
        excludeRules: [ExcludeRule],
        specialExclusions: [String],
        compressionLevelOverride: CompressionLevel?,
        progress: ProgressHandler?,
        append: Bool = false
    ) async throws {
        if format == .zip, let password = request.password, !password.isEmpty {
            let isASCII = password.utf8.allSatisfy { $0 < 0x80 }
            if !isASCII || password.utf8.count >= 100 {
                throw ArchiveError.failed(
                    "ZIP 加密密码仅支持英文字符、数字和符号，且长度需少于 100 个字符；使用中文密码请改用 7z 格式。"
                )
            }
        }
        var arguments = [
            append ? "u" : "a", "-y", "-bb1", "-bsp1", "-bso1", "-sccUTF-8",
            "-snl",
            "-t\(format.rawValue)"
        ]
        let level = compressionLevelOverride ?? request.compressionLevel
        if format != .tar {
            arguments.append("-mx=\(level.rawValue)")
        }
        if format == .sevenZip,
           level == .maximum,
           request.reduceHighLevelMemory {
            // 极限 7Z 默认字典偏大，降低字典并限制线程以换取更低内存占用。
            arguments.append("-md=32m")
            arguments.append("-mmt=2")
        }
        if let splitVolumeSize = request.splitVolumeSize,
           format == .zip || format == .sevenZip {
            arguments.append("-v\(splitVolumeSize)b")
        }
        if request.filterAuxiliaryFiles {
            arguments.append(contentsOf: [
                "-xr!__MACOSX",
                "-xr!*.DS_Store",
                "-xr!._*",
                "-xr!Icon\r",
                "-xr!.git",
                "-xr!.svn",
                "-xr!node_modules",
                "-xr!Thumbs.db",
                "-xr!desktop.ini"
            ])
        }
        for rule in excludeRules {
            guard !rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            var pattern = rule.pattern
            if rule.kind == .suffix && !pattern.hasPrefix(".") { pattern = "." + pattern }
            if rule.kind == .suffix && !pattern.contains("*") && !pattern.contains("?") {
                pattern = "*" + pattern
            }
            arguments.append("-xr!\(pattern)")
        }
        for path in specialExclusions {
            arguments.append("-x!\(path)")
        }
        if let password = request.password, !password.isEmpty {
            arguments.append("-p")
            if format == .sevenZip {
                arguments.append("-mhe=on")
            } else if format == .zip {
                arguments.append("-mem=AES256")
            }
        }
        arguments.append("--")
        arguments.append(destination.path)
        arguments.append(contentsOf: sources)

        let result = try await run(
            arguments: arguments,
            password: request.password,
            passwordVerification: !append || request.password != nil,
            progress: progress,
            workingDirectory: workingDirectory
        )
        guard result.status == 0 else {
            if format == .zip,
               request.password?.isEmpty == false,
               result.combinedOutput.lowercased().contains("e_invalidarg") {
                throw ArchiveError.failed(
                    "ZIP 加密密码无效：仅支持英文字符、数字和符号，且长度需少于 100 个字符。"
                )
            }
            throw classifyFailure(
                output: result.combinedOutput,
                status: result.status,
                passwordPromptImpliesRequired: false
            )
        }
    }

    private func compressedTarFormatSwitch(for format: ArchiveFormat) -> String {
        switch format {
        case .tarGz: return "gzip"
        case .tarBz2: return "bzip2"
        case .tarXz: return "xz"
        default: return "tar"
        }
    }

    private func isSpecialSource(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        let mode = info.st_mode & S_IFMT
        return mode == S_IFIFO || mode == S_IFSOCK || mode == S_IFCHR || mode == S_IFBLK
    }

    private func specialRelativePaths(in url: URL, rootName: String) -> [String] {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return [] }
        if !isDirectory.boolValue {
            return isSpecialSource(url) ? [rootName] : []
        }
        var result: [String] = []
        guard let enumerator = fileManager.enumerator(at: url, includingPropertiesForKeys: nil) else {
            return []
        }
        let basePath = url.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        while let child = enumerator.nextObject() as? URL {
            if isSpecialSource(child) {
                let childPath = child.resolvingSymlinksInPath().standardizedFileURL.path
                guard childPath.hasPrefix(basePath) else { continue }
                let relative = String(childPath.dropFirst(basePath.count))
                result.append(rootName + "/" + relative)
            }
        }
        return result
    }

    public func addFiles(
        to archiveURL: URL,
        files: [URL],
        destinationPath: String = "",
        destinationNames: [String]? = nil,
        password: String? = nil
    ) async throws {
        try validatePassword(password)
        guard !files.isEmpty else { return }
        guard destinationPath.isEmpty || ArchivePathValidator.isSafe(destinationPath) else {
            throw ArchiveError.invalidDestination
        }
        let stage = try makeTemporaryDirectory()
        defer { try? fileManager.removeItem(at: stage) }

        let destinationDirectory: URL
        if destinationPath.isEmpty {
            destinationDirectory = stage
        } else {
            destinationDirectory = stage.appendingPathComponent(
                destinationPath,
                isDirectory: true
            )
            try fileManager.createDirectory(
                at: destinationDirectory,
                withIntermediateDirectories: true
            )
        }

        for (index, file) in files.enumerated() {
            let requestedName: String
            if let destinationNames, destinationNames.indices.contains(index) {
                requestedName = destinationNames[index]
            } else {
                requestedName = file.lastPathComponent
            }
            guard !requestedName.isEmpty,
                  requestedName != ".",
                  requestedName != "..",
                  !requestedName.contains("/"),
                  !requestedName.contains("\\") else {
                throw ArchiveError.failed("文件名无效：\(requestedName)")
            }
            let name = uniqueStagedName(
                for: requestedName,
                in: destinationDirectory
            )
            let archivePath = destinationPath.isEmpty
                ? name
                : destinationPath + "/" + name
            guard ArchivePathValidator.isSafe(archivePath) else {
                throw ArchiveError.invalidDestination
            }
            try fileManager.copyItem(
                at: file,
                to: destinationDirectory.appendingPathComponent(name)
            )
        }

        let arguments = [
            "a", "-y", "-bb1", "-bsp1", "-bso1", "-sccUTF-8",
            "-snl",
            "--", archiveURL.path, "."
        ]
        let result = try await run(
            arguments: arguments,
            password: password,
            workingDirectory: stage
        )
        guard result.status == 0 else {
            throw classifyFailure(output: result.combinedOutput, status: result.status)
        }
    }

    public func createDirectory(
        in archiveURL: URL,
        path: String,
        password: String? = nil
    ) async throws {
        guard ArchivePathValidator.isSafe(path) else {
            throw ArchiveError.invalidDestination
        }
        let components = path.split(separator: "/").map(String.init)
        guard let newName = components.last,
              !newName.isEmpty,
              newName != ".",
              newName != ".." else {
            throw ArchiveError.invalidDestination
        }

        let stage = try makeTemporaryDirectory()
        defer { try? fileManager.removeItem(at: stage) }
        let directory = stage.appendingPathComponent(path, isDirectory: true)
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )

        let result = try await run(
            arguments: [
                "a", "-y", "-bb1", "-bsp1", "-bso1", "-sccUTF-8",
                "--", archiveURL.path, "."
            ],
            password: password,
            workingDirectory: stage
        )
        guard result.status == 0 else {
            throw classifyFailure(output: result.combinedOutput, status: result.status)
        }
    }

    public func copyEntries(
        in archiveURL: URL,
        paths: [String],
        destinationPath: String,
        destinationNames: [String],
        password: String? = nil,
        move: Bool = false
    ) async throws {
        guard !paths.isEmpty else { return }
        guard destinationPath.isEmpty || ArchivePathValidator.isSafe(destinationPath),
              paths.allSatisfy(ArchivePathValidator.isSafe) else {
            throw ArchiveError.invalidDestination
        }

        let roots = topLevelPaths(from: paths)
        guard destinationNames.count == roots.count else {
            throw ArchiveError.invalidDestination
        }
        for root in roots {
            if destinationPath == root || destinationPath.hasPrefix(root + "/") {
                throw ArchiveError.failed("不能把文件夹移动到自身内部。")
            }
        }

        let extractionDirectory = try makeTemporaryDirectory()
        defer { try? fileManager.removeItem(at: extractionDirectory) }
        try await extract(
            ExtractionRequest(
                archiveURL: archiveURL,
                destinationURL: extractionDirectory,
                selectedPaths: roots,
                password: password
            )
        )

        let extractedFiles = try roots.map { root -> URL in
            guard let url = findExtractedItem(
                forArchivePath: root,
                in: extractionDirectory
            ) else {
                throw ArchiveError.fileNotFound
            }
            return url
        }
        try await addFiles(
            to: archiveURL,
            files: extractedFiles,
            destinationPath: destinationPath,
            destinationNames: destinationNames,
            password: password
        )
        if move {
            try await removeEntries(
                from: archiveURL,
                paths: roots,
                password: password
            )
        }
    }

    public func moveEntries(
        in archiveURL: URL,
        paths: [String],
        destinationPath: String,
        destinationNames: [String],
        password: String? = nil
    ) async throws {
        try await copyEntries(
            in: archiveURL,
            paths: paths,
            destinationPath: destinationPath,
            destinationNames: destinationNames,
            password: password,
            move: true
        )
    }

    public func batchRename(
        in archiveURL: URL,
        renames: [ArchiveRename],
        password: String? = nil
    ) async throws {
        let effective = renames.filter { $0.fromPath != $0.toPath }
        guard effective.allSatisfy({
            ArchivePathValidator.isSafe($0.fromPath)
                && ArchivePathValidator.isSafe($0.toPath)
        }) else {
            throw ArchiveError.invalidDestination
        }

        var staged: [(temporaryPath: String, finalPath: String)] = []
        for rename in effective {
            let parent = (rename.fromPath as NSString).deletingLastPathComponent
            let temporaryName = ".onezip-rename-\(UUID().uuidString)"
            let temporaryPath = parent.isEmpty
                ? temporaryName
                : parent + "/" + temporaryName
            try await renameEntry(
                in: archiveURL,
                from: rename.fromPath,
                to: temporaryPath,
                password: password
            )
            staged.append((temporaryPath, rename.toPath))
        }
        for rename in staged {
            try await renameEntry(
                in: archiveURL,
                from: rename.temporaryPath,
                to: rename.finalPath,
                password: password
            )
        }
    }

    public func testArchive(
        _ archiveURL: URL,
        password: String? = nil
    ) async throws {
        let result = try await run(
            arguments: [
                "t", "-y", "-bb1", "-bsp1", "-bso1", "-sccUTF-8",
                "--",
                archiveURL.path
            ],
            password: password
        )
        guard result.status == 0 else {
            throw classifyFailure(output: result.combinedOutput, status: result.status)
        }
        // 与 list 使用同一套路径安全校验，避免 7zz t 通过但目录含危险路径时误报“通过”。
        _ = try await list(archiveURL: archiveURL, password: password)
    }

    public func removeEntries(
        from archiveURL: URL,
        paths: [String],
        password: String? = nil
    ) async throws {
        guard !paths.isEmpty else { return }
        let roots = topLevelPaths(from: paths)
        let before = try await list(archiveURL: archiveURL, password: password)
        if let missing = roots.first(where: { root in
            !before.entries.contains { $0.path == root }
        }) {
            throw ArchiveError.archiveChanged(
                "“\(ArchiveNameSanitizer.display(missing))”已不存在，压缩包内容可能已经变化。"
            )
        }
        let arguments = [
            "d", "-y", "-bb1", "-bsp1", "-bso1", "-sccUTF-8",
            "--", archiveURL.path
        ] + paths
        let result = try await run(arguments: arguments, password: password)
        guard result.status == 0 else {
            throw classifyFailure(output: result.combinedOutput, status: result.status)
        }
        let remaining = try await list(archiveURL: archiveURL, password: password)
        if let path = remaining.entries.first(where: { entry in
            roots.contains { root in
                entry.path == root || entry.path.hasPrefix(root + "/")
            }
        })?.path {
            throw ArchiveError.archiveChanged(
                "删除没有生效，压缩包中的“\(ArchiveNameSanitizer.display(path))”仍然存在。"
            )
        }
    }

    public func renameEntry(
        in archiveURL: URL,
        from oldPath: String,
        to newPath: String,
        password: String? = nil
    ) async throws {
        if archiveURL.pathExtension.lowercased() == "tar" {
            try await rebuildTarRenaming(
                archiveURL: archiveURL,
                from: oldPath,
                to: newPath
            )
            return
        }
        let arguments = [
            "rn", "-y", "-bb1", "-bsp1", "-bso1", "-sccUTF-8",
            "--",
            archiveURL.path,
            oldPath,
            newPath
        ]
        let result = try await run(arguments: arguments, password: password)
        guard result.status == 0 else {
            throw classifyFailure(output: result.combinedOutput, status: result.status)
        }
        let contents = try await list(archiveURL: archiveURL, password: password)
        guard !contents.entries.contains(where: { $0.path == ArchivePathValidator.normalized(oldPath) }),
              contents.entries.contains(where: { $0.path == ArchivePathValidator.normalized(newPath) }) else {
            throw ArchiveError.archiveChanged("重命名没有生效，压缩包目录可能已发生变化。")
        }
    }

    public func executableURL() throws -> URL {
        var candidates = [
            URL(fileURLWithPath: "/opt/homebrew/bin/7zz"),
            URL(fileURLWithPath: "/usr/local/bin/7zz")
        ]
        if let resourceURL = hostApplicationResourcesURL() {
            candidates.insert(resourceURL.appendingPathComponent("7zz"), at: 0)
        }
        let repoBundled = URL(fileURLWithPath: fileManager.currentDirectoryPath)
            .appendingPathComponent("Resources/7zz")
        if fileManager.isExecutableFile(atPath: repoBundled.path) {
            candidates.insert(repoBundled, at: 0)
        }
        guard let executable = candidates.first(where: {
            fileManager.isExecutableFile(atPath: $0.path)
        }) else {
            throw ArchiveError.toolMissing
        }
        return executable
    }

    public func availableCapacity(at url: URL) -> Int64? {
        let values = try? url.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        )
        return values?.volumeAvailableCapacityForImportantUsage
    }

    private func detectFormatName(from output: String) -> String? {
        let lines = output.split(separator: "\n")
        for (index, line) in lines.enumerated() where line.hasPrefix("Path = ") {
            let nextIndex = lines.index(after: index)
            guard nextIndex < lines.endIndex,
                  lines[nextIndex].hasPrefix("Folder = ") == false else {
                continue
            }
            break
        }
        if output.contains("Type = 7z") { return "7Z" }
        if output.contains("Type = zip") { return "ZIP" }
        if output.contains("Type = tar") { return "TAR" }
        if output.contains("Type = rar") { return "RAR" }
        if output.contains("Type = gzip") { return "GZIP" }
        return nil
    }

    private func addingImplicitDirectories(
        to entries: [ArchiveEntry],
        preserveOrder: Bool = false
    ) throws -> [ArchiveEntry] {
        var byPath: [String: ArchiveEntry] = [:]
        var orderedEntries: [ArchiveEntry] = []
        var addedDirectories: [ArchiveEntry] = []
        for entry in entries {
            if let existing = byPath[entry.path] {
                if existing.isDirectory != entry.isDirectory {
                    throw ArchiveError.listingIncomplete(
                        "“\(ArchiveNameSanitizer.display(entry.path))”同时被识别为文件和文件夹。"
                    )
                }
                continue
            }
            byPath[entry.path] = entry
            orderedEntries.append(entry)
        }

        for entry in entries {
            let components = entry.path.split(separator: "/").map(String.init)
            guard components.count > 1 else { continue }
            var current: [String] = []
            for component in components.dropLast() {
                current.append(component)
                let directoryPath = current.joined(separator: "/")
                if let existing = byPath[directoryPath] {
                    guard existing.isDirectory else {
                        throw ArchiveError.listingIncomplete(
                            "“\(ArchiveNameSanitizer.display(directoryPath))”的目录结构发生冲突。"
                        )
                    }
                } else {
                    let directory = ArchiveEntry(
                        path: directoryPath,
                        isDirectory: true,
                        size: 0,
                        modified: nil,
                        isEncrypted: false
                    )
                    byPath[directoryPath] = directory
                    addedDirectories.append(directory)
                }
            }
        }
        if preserveOrder {
            return orderedEntries + addedDirectories
        }
        return byPath.values.sorted {
            $0.path.localizedStandardCompare($1.path) == .orderedAscending
        }
    }

    private func archiveFormatName(for url: URL, output: String) -> String {
        if let detected = detectFormatName(from: output) {
            return detected
        }
        if let sniffed = sniffFormatName(for: url) {
            return sniffed
        }

        var candidate = url
        if candidate.pathExtension.lowercased() == "001" {
            candidate.deletePathExtension()
        }
        let name = candidate.lastPathComponent.lowercased()
        if name.hasSuffix(".tar.gz") || name.hasSuffix(".tgz") { return "TAR.GZ" }
        if name.hasSuffix(".tar.bz2") || name.hasSuffix(".tbz") || name.hasSuffix(".tbz2") {
            return "TAR.BZ2"
        }
        if name.hasSuffix(".tar.xz") || name.hasSuffix(".txz") { return "TAR.XZ" }
        let fileExtension = candidate.pathExtension.lowercased()
        switch fileExtension {
        case "7z": return "7Z"
        case "zip", "zipx", "jar", "war", "apk", "itz": return "ZIP"
        case "rar", "cbr": return "RAR"
        case "iso": return "ISO"
        case "dmg": return "DMG"
        case "wim", "swm", "esd": return "WIM"
        case "lz4": return "LZ4"
        case "zst", "tzst": return "ZST"
        case "tar": return "TAR"
        case "gz", "gzip": return "GZIP"
        case "bz2", "bzip2": return "BZIP2"
        case "xz", "lzma", "lz": return "XZ"
        default: return fileExtension.isEmpty ? "压缩包" : fileExtension.uppercased()
        }
    }

    private func sniffFormatName(for url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let data = try? handle.read(upToCount: 16),
              !data.isEmpty else {
            return nil
        }
        try? handle.close()
        let bytes = [UInt8](data)
        if bytes.starts(with: [0x50, 0x4B]) { return "ZIP" }
        if bytes.starts(with: [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) { return "7Z" }
        if bytes.starts(with: [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07]) { return "RAR" }
        if bytes.starts(with: [0x1F, 0x8B]) { return "GZIP" }
        if bytes.starts(with: [0x42, 0x5A, 0x68]) { return "BZIP2" }
        if bytes.starts(with: [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]) { return "XZ" }
        return nil
    }

    private func isCompressedTar(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return [
            ".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst", ".tar.lz4",
            ".tgz", ".tbz", ".tbz2", ".txz", ".tzst", ".tlz4"
        ].contains { name.hasSuffix($0) }
    }

    private func isSingleStream(_ url: URL) -> Bool {
        [
            "gz", "gzip", "bz2", "bzip2", "xz", "lzma", "lz", "z", "zst", "tzst"
        ].contains(url.pathExtension.lowercased())
    }

    private func reportedStreamSize(from output: String) -> Int64? {
        guard let regex = try? NSRegularExpression(
            pattern: #"(?m)^Size = (\d+)\s*$"#
        ),
        let match = regex.firstMatch(
            in: output,
            range: NSRange(output.startIndex..., in: output)
        ),
        let range = Range(match.range(at: 1), in: output),
        let size = Int64(output[range]) else {
            return nil
        }
        return size
    }

    private func compressedTarFormatName(for url: URL) -> String {
        let name = url.lastPathComponent.lowercased()
        if name.hasSuffix(".tar.gz") || name.hasSuffix(".tgz") { return "TAR.GZ" }
        if name.hasSuffix(".tar.bz2") || name.hasSuffix(".tbz") || name.hasSuffix(".tbz2") {
            return "TAR.BZ2"
        }
        if name.hasSuffix(".tar.xz") || name.hasSuffix(".txz") { return "TAR.XZ" }
        if name.hasSuffix(".tar.lz4") || name.hasSuffix(".tlz4") { return "TAR.LZ4" }
        return "TAR.ZST"
    }

    /// 清理异常退出（崩溃/强杀/断电）遗留的引擎临时目录；正常退出时各流程自己会删。
    public static func cleanupStaleTemporaryDirectories(olderThan age: TimeInterval = 3600) {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("OneZipEngine", isDirectory: true)
        guard let items = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-age)
        for item in items {
            let values = try? item.resourceValues(
                forKeys: [.contentModificationDateKey, .isDirectoryKey]
            )
            guard values?.isDirectory == true,
                  let modified = values?.contentModificationDate,
                  modified < cutoff else { continue }
            // 目录名末尾 -p<pid> 标识所属进程：进程仍存活（或跨用户运行）则跳过，不误删长任务目录。
            let name = item.lastPathComponent
            if let marker = name.range(of: "-p", options: .backwards) {
                let digits = String(name[marker.upperBound...])
                if !digits.isEmpty, digits.allSatisfy(\.isNumber), let pid = Int32(digits), pid > 0,
                   kill(pid_t(pid), 0) == 0 || errno == EPERM {
                    continue
                }
            }
            try? fileManager.removeItem(at: item)
        }
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("OneZipEngine", isDirectory: true)
            .appendingPathComponent(
                "\(UUID().uuidString)-p\(ProcessInfo.processInfo.processIdentifier)",
                isDirectory: true
            )
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try? fileManager.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directory.path
        )
        return directory
    }

    private func materializeTar(
        archiveURL: URL,
        in directory: URL,
        progress: ProgressHandler? = nil
    ) async throws -> URL {
        let arguments = [
            "x", "-y", "-bb1", "-bsp1", "-bso1", "-sccUTF-8",
            archiveURL.path,
            "-o\(directory.path)"
        ]
        let result = try await run(arguments: arguments, progress: progress)
        guard result.status == 0 else {
            throw classifyFailure(output: result.combinedOutput, status: result.status)
        }
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey]
        ) else {
            throw ArchiveError.failed("无法读取 TAR 归档。")
        }
        while let url = enumerator.nextObject() as? URL {
            if url.pathExtension.lowercased() == "tar" {
                return url
            }
        }
        throw ArchiveError.failed("压缩包中没有找到 TAR 归档。")
    }

    /// J9：ZIP 条目路径在界面上已归一化为正斜杠，单选解压时要映射回归档里的原始反斜杠路径。
    private func mapZIPSelectionToRawPaths(
        _ selectedPaths: [String],
        archiveURL: URL
    ) async -> [String] {
        guard let result = try? await run(
            arguments: ["l", "-slt", "-ba", "-sccUTF-8", "--", archiveURL.path],
            progress: nil
        ), result.status == 0 else {
            return selectedPaths
        }
        var rawPaths: [String] = []
        for line in result.combinedOutput.split(separator: "\n") {
            let text = String(line)
            if text.hasPrefix("Path = ") {
                rawPaths.append(String(text.dropFirst("Path = ".count)))
            }
        }
        let backslashRaw = rawPaths.filter { $0.contains("\\") }
        guard !backslashRaw.isEmpty else { return selectedPaths }
        var mapped: [String] = []
        var seen: Set<String> = []
        for selected in selectedPaths {
            var matched = false
            for raw in backslashRaw {
                let normalized = raw.replacingOccurrences(of: "\\", with: "/")
                if normalized == selected || normalized.hasPrefix(selected + "/") {
                    if seen.insert(raw).inserted { mapped.append(raw) }
                    matched = true
                }
            }
            if !matched, seen.insert(selected).inserted {
                mapped.append(selected)
            }
        }
        return mapped
    }

    private func classifyFailure(
        output: String,
        status: Int32,
        passwordPromptImpliesRequired: Bool = true
    ) -> ArchiveError {
        let lower = output.lowercased()
        if lower.contains("wrong password") || lower.contains("password is incorrect") {
            return .wrongPassword
        }
        if passwordPromptImpliesRequired,
           lower.contains("enter password") || lower.contains("encrypted archive") {
            return .passwordRequired
        }
        if lower.contains("unsupported method") {
            return .unsupportedMethod
        }
        if lower.contains("no such file") || lower.contains("cannot find archive") {
            return .fileNotFound
        }
        if lower.contains("permission denied") || lower.contains("operation not permitted") {
            return .permissionDenied
        }
        if lower.contains("no space left") || lower.contains("disk full") {
            return .diskFull
        }
        if lower.contains("dangerous link path was ignored") {
            return .unsafeSymbolicLink
        }
        if lower.contains("cannot open output file")
            || lower.contains("can not open output file") {
            return .destinationNotWritable
        }
        if lower.contains("crc failed")
            || lower.contains("data error")
            || lower.contains("unexpected end")
            || lower.contains("headers error")
            || lower.contains("missing volume")
            || lower.contains("unexpected end of archive") {
            return .archiveCorrupted
        }
        if lower.contains("can not open the file as archive")
            || lower.contains("is not archive") {
            return .unsupportedFormat
        }
        if status == 2,
           lower.contains("path =") || lower.contains("offset =") {
            return .archiveCorrupted
        }
        let lines = output
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { line in
                !line.isEmpty
                    && !line.contains("7-Zip (z)")
                    && !line.contains("64-bit arm_v")
                    && !line.hasPrefix("Scanning the drive")
                    && !line.hasPrefix("Extracting archive:")
            }
        // “System ERROR:” 这类纯标题行不含原因，真正原因在下一行（如 E_NOTIMPL : Not implemented）。
        let detailLines = lines.filter { !$0.lowercased().hasSuffix("error:") }
        let candidates = detailLines.isEmpty ? lines : detailLines
        let errorLine = candidates.last {
            let value = $0.lowercased()
            return value.contains("error:") || value.contains("warning")
                || value.contains("cannot") || value.contains("can not")
                || value.contains("failed") || value.contains("unknown option")
        }
        let usefulLine = errorLine ?? candidates.last
        return .failed(usefulLine ?? "7zz 执行失败，退出码 \(status)。")
    }

    private func topLevelPaths(from paths: [String]) -> [String] {
        let unique = Array(Set(paths.filter(ArchivePathValidator.isSafe))).sorted()
        return unique.filter { candidate in
            !unique.contains { parent in
                parent != candidate && candidate.hasPrefix(parent + "/")
            }
        }
    }

    private func rebuildTarRenaming(
        archiveURL: URL,
        from oldPath: String,
        to newPath: String
    ) async throws {
        guard ArchivePathValidator.isSafe(oldPath),
              ArchivePathValidator.isSafe(newPath),
              oldPath != newPath else {
            throw ArchiveError.invalidDestination
        }
        let extractionDirectory = try makeTemporaryDirectory()
        let rebuiltURL = archiveURL.deletingLastPathComponent()
            .appendingPathComponent(".onezip-rebuilt-\(UUID().uuidString).tar")
        defer {
            try? fileManager.removeItem(at: extractionDirectory)
            try? fileManager.removeItem(at: rebuiltURL)
        }
        try await extract(
            ExtractionRequest(
                archiveURL: archiveURL,
                destinationURL: extractionDirectory
            )
        )
        let source = extractionDirectory.appendingArchivePath(oldPath)
        let destination = extractionDirectory.appendingArchivePath(newPath)
        guard fileManager.fileExists(atPath: source.path) else {
            throw ArchiveError.fileNotFound
        }
        guard !fileManager.fileExists(atPath: destination.path) else {
            throw ArchiveError.failed("目标路径已存在。")
        }
        try fileManager.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try fileManager.moveItem(at: source, to: destination)

        let result = try await run(
            arguments: [
                "a", "-ttar", "-y", "-bb1", "-bsp1", "-bso1", "-sccUTF-8",
                "--", rebuiltURL.path, "."
            ],
            workingDirectory: extractionDirectory
        )
        guard result.status == 0 else {
            throw classifyFailure(output: result.combinedOutput, status: result.status)
        }
        _ = try fileManager.replaceItemAt(
            archiveURL,
            withItemAt: rebuiltURL,
            backupItemName: nil,
            options: []
        )
    }

    private func findExtractedItem(
        forArchivePath path: String,
        in directory: URL
    ) -> URL? {
        let exact = directory.appendingArchivePath(path)
        if fileManager.fileExists(atPath: exact.path) {
            return exact
        }
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        var suffixMatches: [URL] = []
        for case let url as URL in enumerator {
            let relative = url.path
                .replacingOccurrences(of: directory.path + "/", with: "")
            if relative == path {
                return url
            }
            if relative.hasSuffix("/" + path) || path.hasSuffix("/" + relative) {
                suffixMatches.append(url)
            }
        }
        return suffixMatches.count == 1 ? suffixMatches[0] : nil
    }

    private func run(
        arguments: [String],
        password: String? = nil,
        passwordVerification: Bool = false,
        progress: ProgressHandler? = nil,
        workingDirectory: URL? = nil
    ) async throws -> ProcessResult {
        try await run(
            executableURL: try executableURL(),
            arguments: arguments,
            password: password,
            passwordVerification: passwordVerification,
            progress: progress,
            workingDirectory: workingDirectory
        )
    }

    private func run(
        executableURL: URL,
        arguments: [String],
        password: String? = nil,
        passwordVerification: Bool = false,
        progress: ProgressHandler? = nil,
        workingDirectory: URL? = nil
    ) async throws -> ProcessResult {
        try validatePassword(password)
        let operation = arguments.first ?? "unknown"
        let startedAt = Date()
        let hasPassword = password?.isEmpty == false
        OneZipDiagnostics.log(
            "engine",
            "start \(operation) password=\(hasPassword)"
        )
        let processExecutableURL = executableURL
        let processArguments = arguments
        let passwordInput: Data?
        if hasPassword {
            let line = (password ?? "") + "\n"
            let sends = Self.maximumPasswordSends(
                passwordVerification: passwordVerification
            )
            passwordInput = Data(String(repeating: line, count: sends).utf8)
        } else {
            passwordInput = nil
        }

        let process = Process()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let stdinPipe = Pipe()

        process.executableURL = processExecutableURL
        process.arguments = processArguments
        process.currentDirectoryURL = workingDirectory
        process.environment = [
            "LANG": "en_US.UTF-8",
            "LC_ALL": "en_US.UTF-8",
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"
        ]
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = stdinPipe

        let collector = OutputCollector(progress: progress)
        let readGroup = DispatchGroup()
        let cancellationFlag = CancellationFlag()
        let launchState = ProcessLaunchState()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { process in
                    readGroup.notify(queue: .global(qos: .userInitiated)) {
                        if cancellationFlag.isSet || process.terminationStatus == 15 {
                            OneZipDiagnostics.log(
                                "engine",
                                "cancelled \(operation) elapsed=\(Self.elapsed(since: startedAt))"
                            )
                            continuation.resume(throwing: ArchiveError.cancelled)
                        } else {
                            let result = collector.result(status: process.terminationStatus)
                            OneZipDiagnostics.log(
                                "engine",
                                "finish \(operation) status=\(result.status) elapsed=\(Self.elapsed(since: startedAt))"
                            )
                            continuation.resume(returning: result)
                        }
                    }
                }

                do {
                    try process.run()
                    launchState.markLaunched()
                    drain(
                        stdoutPipe,
                        isError: false,
                        group: readGroup,
                        collector: collector
                    )
                    drain(
                        stderrPipe,
                        isError: true,
                        group: readGroup,
                        collector: collector
                    )
                    if cancellationFlag.isSet {
                        launchState.terminateIfLaunched(process)
                    }
                    if let passwordInput {
                        stdinPipe.fileHandleForWriting.write(passwordInput)
                    }
                    try? stdinPipe.fileHandleForWriting.close()
                } catch {
                    OneZipDiagnostics.log(
                        "engine",
                        "launchFailed \(operation) error=\(error.localizedDescription)"
                    )
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            cancellationFlag.set()
            launchState.terminateIfLaunched(process)
        }
    }

    private static func elapsed(since date: Date) -> String {
        String(format: "%.2fs", Date().timeIntervalSince(date))
    }

    private func extractWithUnar(
        _ request: ExtractionRequest,
        progress: ProgressHandler?
    ) async throws {
        let unarURL = try fallbackToolURL(named: "unar")
        try fileManager.createDirectory(
            at: request.destinationURL,
            withIntermediateDirectories: true
        )

        let hasCollision = await hasCaseInsensitiveCollision(
            archiveURL: request.archiveURL,
            password: request.password
        )
        var arguments = [
            "-q", hasCollision ? "-r" : "-f", "-D", "-nr",
        ]
        if hasCollision {
            OneZipDiagnostics.log("engine", "extract collision guard enabled (unar -r)")
        }
        if let encoding = request.legacyEncoding {
            arguments.append(contentsOf: ["-e", encoding])
        }
        if let password = request.password, !password.isEmpty {
            // unar 需要独立的 "-p" 与密码两个 argv，粘连写法会被判为未知选项。
            arguments.append(contentsOf: ["-p", password])
        }
        arguments.append(contentsOf: [
            "-o", request.destinationURL.path,
            "--",
            request.archiveURL.path
        ])
        arguments.append(contentsOf: request.selectedPaths)
        let result = try await run(
            executableURL: unarURL,
            arguments: arguments,
            password: nil,
            passwordVerification: false,
            progress: progress
        )
        guard result.status == 0 else {
            throw classifyFailure(output: result.combinedOutput, status: result.status)
        }
        if isZIP(request.archiveURL) {
            normalizeExtractedBackslashPaths(in: request.destinationURL)
        }
        removeExcludedPaths(request.excludedPaths, in: request.destinationURL)
    }

    /// 解压前检查压缩包内是否有仅大小写不同（或文件/目录同名）的条目。
    /// 返回 true 时调用方需打开 7zz 的 -aou 或 unar 的 -r，避免在大小写不敏感的磁盘上互相覆盖。
    private func hasCaseInsensitiveCollision(
        archiveURL: URL,
        password: String?
    ) async -> Bool {
        guard let contents = try? await list(archiveURL: archiveURL, password: password) else {
            return false
        }
        var filePaths: [String: String] = [:]
        var directoryKeys: Set<String> = []
        for entry in contents.entries {
            let key = ArchivePathValidator.collisionKey(entry.path)
            if entry.isDirectory {
                if filePaths[key] != nil { return true }
                directoryKeys.insert(key)
            } else {
                if let existing = filePaths[key], existing != entry.path { return true }
                if directoryKeys.contains(key) { return true }
                filePaths[key] = entry.path
            }
        }
        return false
    }

    /// J9/F15：检测稀疏 TAR 标记（PAX GNU.sparse / 旧 GNUSparseFile），交给系统 bsdtar 正确还原稀疏文件。
    private func containsGNUSparseMarker(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 256 * 1024)) ?? Data()
        if data.range(of: Data("GNU.sparse.".utf8)) != nil { return true }
        if data.range(of: Data("GNUSparseFile".utf8)) != nil { return true }
        return false
    }

    private func extractSparseTarWithSystemTar(
        _ request: ExtractionRequest,
        progress: ProgressHandler?
    ) async throws {
        let temp = try makeTemporaryDirectory()
        defer { try? fileManager.removeItem(at: temp) }
        var arguments = ["-xf", request.archiveURL.path, "-C", temp.path, "--no-same-owner"]
        if !request.selectedPaths.isEmpty {
            arguments.append("--")
            arguments.append(contentsOf: request.selectedPaths)
        }
        let result = try await run(
            executableURL: URL(fileURLWithPath: "/usr/bin/tar"),
            arguments: arguments,
            progress: progress
        )
        guard result.status == 0 else {
            throw classifyFailure(output: result.combinedOutput, status: result.status)
        }
        try fileManager.createDirectory(at: request.destinationURL, withIntermediateDirectories: true)
        let items = try fileManager.contentsOfDirectory(
            at: temp,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        )
        for item in items {
            let relative = item.lastPathComponent
            guard ArchivePathValidator.isSafe(relative) else { continue }
            let target = request.destinationURL.appendingPathComponent(relative)
            if fileManager.fileExists(atPath: target.path) {
                try? fileManager.removeItem(at: target)
            }
            do {
                try fileManager.moveItem(at: item, to: target)
            } catch {
                try fileManager.copyItem(at: item, to: target)
                try? fileManager.removeItem(at: item)
            }
        }
        removeExcludedPaths(request.excludedPaths, in: request.destinationURL)
        progress?(1, "完成")
    }

    private func removeExcludedPaths(_ excludedPaths: [String], in directory: URL) {
        for rawPath in excludedPaths {
            let path = ArchivePathValidator.normalized(rawPath)
            guard !path.isEmpty, ArchivePathValidator.isSafe(path) else { continue }
            let target = path.split(separator: "/").reduce(directory) { partial, component in
                partial.appendingPathComponent(String(component))
            }
            try? fileManager.removeItem(at: target)
        }
    }

    /// J9：7zz/unar 在 macOS 上会把 ZIP 里的反斜杠当成普通文件名字符；解压后归一化为真正的目录层级。
    private func normalizeExtractedBackslashPaths(in directory: URL) {
        let keys: [URLResourceKey] = [.isDirectoryKey]
        for _ in 0..<8 {
            guard let enumerator = fileManager.enumerator(
                at: directory,
                includingPropertiesForKeys: keys,
                options: []
            ) else { return }
            var pending: [URL] = []
            for case let url as URL in enumerator where url.lastPathComponent.contains("\\") {
                pending.append(url)
            }
            guard !pending.isEmpty else { return }
            var movedAny = false
            for url in pending {
                let parts = url.lastPathComponent
                    .split(separator: "\\", omittingEmptySubsequences: true)
                    .map(String.init)
                guard !parts.isEmpty else { continue }
                let target = parts.reduce(url.deletingLastPathComponent()) {
                    $0.appendingPathComponent($1)
                }
                guard ArchivePathValidator.isSafe(parts.joined(separator: "/")) else { continue }
                do {
                    try fileManager.createDirectory(
                        at: target.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    if fileManager.fileExists(atPath: target.path) {
                        try? fileManager.removeItem(at: target)
                    }
                    try fileManager.moveItem(at: url, to: target)
                    movedAny = true
                } catch {
                    if let data = try? Data(contentsOf: url) {
                        try? fileManager.createDirectory(
                            at: target.deletingLastPathComponent(),
                            withIntermediateDirectories: true
                        )
                        if (try? data.write(to: target)) != nil {
                            try? fileManager.removeItem(at: url)
                            movedAny = true
                        }
                    }
                }
            }
            if !movedAny { return }
        }
    }

    private func fallbackToolURL(named name: String) throws -> URL {
        var candidates = [
            URL(fileURLWithPath: "/opt/homebrew/bin/\(name)"),
            URL(fileURLWithPath: "/usr/local/bin/\(name)")
        ]
        if let resourceURL = hostApplicationResourcesURL() {
            candidates.insert(resourceURL.appendingPathComponent(name), at: 0)
        }
        guard let executable = candidates.first(where: {
            fileManager.isExecutableFile(atPath: $0.path)
        }) else {
            throw ArchiveError.toolMissing
        }
        return executable
    }

    private func hostApplicationResourcesURL() -> URL? {
        var url = Bundle.main.bundleURL
        for _ in 0..<8 {
            if url.pathExtension == "app" {
                return url.appendingPathComponent("Contents/Resources", isDirectory: true)
            }
            if url.path == "/" {
                return nil
            }
            let parent = url.deletingLastPathComponent()
            guard parent.path != url.path else { return nil }
            url = parent
        }
        return nil
    }

    private func uniqueStagedName(for name: String, in directory: URL) -> String {
        let preferred = directory.appendingPathComponent(name)
        guard !fileManager.fileExists(atPath: preferred.path) else {
            let stem = (name as NSString).deletingPathExtension
            let fileExtension = (name as NSString).pathExtension
            var index = 2
            while true {
                let candidate = fileExtension.isEmpty
                    ? "\(stem) \(index)"
                    : "\(stem) \(index).\(fileExtension)"
                if !fileManager.fileExists(
                    atPath: directory.appendingPathComponent(candidate).path
                ) {
                    return candidate
                }
                index += 1
            }
        }
        return name
    }

    private func isGzip(_ url: URL) -> Bool {
        if ["gz", "gzip", "tgz"].contains(url.pathExtension.lowercased()) { return true }
        guard let handle = try? FileHandle(forReadingFrom: url),
              let head = try? handle.read(upToCount: 2) else { return false }
        try? handle.close()
        return head == Data([0x1F, 0x8B])
    }

    private func decompressBzip2(_ source: URL, to destination: URL) throws -> Int64 {
        let tool = "/usr/bin/bzip2"
        guard fileManager.isExecutableFile(atPath: tool) else { throw ArchiveError.toolMissing }
        fileManager.createFile(atPath: destination.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: destination) else {
            throw ArchiveError.destinationNotWritable
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = ["-dc", source.path]
        process.standardOutput = handle
        let errorPipe = Pipe()
        process.standardError = errorPipe
        try process.run()
        process.waitUntilExit()
        try? handle.close()
        guard process.terminationStatus == 0 else {
            throw ArchiveError.archiveCorrupted
        }
        let size = Int64((try? fileManager.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0)
        return size
    }

    private func isBzip2(_ url: URL) -> Bool {
        if ["bz2", "bzip2", "tbz", "tbz2"].contains(url.pathExtension.lowercased()) { return true }
        guard let handle = try? FileHandle(forReadingFrom: url),
              let head = try? handle.read(upToCount: 3) else { return false }
        try? handle.close()
        return head == Data([0x42, 0x5A, 0x68])
    }

    private func isXZ(_ url: URL) -> Bool {
        if ["xz", "txz"].contains(url.pathExtension.lowercased()) { return true }
        guard let handle = try? FileHandle(forReadingFrom: url),
              let head = try? handle.read(upToCount: 6) else { return false }
        try? handle.close()
        return head == Data([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00])
    }

    private func sanitizeSingleStreamTrailingData(_ url: URL) throws -> URL? {
        if isGzip(url) { return try sanitizeGzipTrailingData(url) }
        if isBzip2(url) { return try sanitizeBzip2TrailingData(url) }
        if isXZ(url) { return try sanitizeXZTrailingData(url) }
        return nil
    }

    private func sanitizeBzip2TrailingData(_ url: URL) throws -> URL? {
        let data = try Data(contentsOf: url)
        let bytes = [UInt8](data)
        let magic: [UInt8] = [0x17, 0x72, 0x45, 0x38, 0x50, 0x90]
        guard bytes.count > 10 else { return nil }
        var index = bytes.count - 6
        while index >= 0 {
            if bytes[index] == magic[0], bytes[index+1] == magic[1], bytes[index+2] == magic[2],
               bytes[index+3] == magic[3], bytes[index+4] == magic[4], bytes[index+5] == magic[5] {
                let end = index + 10
                if end < bytes.count {
                    return try writeSanitizedSingleStream(url: url, data: data.prefix(end))
                }
                return nil
            }
            index -= 1
        }
        return nil
    }

    private func sanitizeXZTrailingData(_ url: URL) throws -> URL? {
        let data = try Data(contentsOf: url)
        let bytes = [UInt8](data)
        guard bytes.count >= 12 else { return nil }
        var index = bytes.count - 2
        while index >= 10 {
            if bytes[index] == 0x59, bytes[index+1] == 0x5A {
                let footerStart = index - 10
                let crc = UInt32(bytes[footerStart]) | (UInt32(bytes[footerStart+1]) << 8)
                    | (UInt32(bytes[footerStart+2]) << 16) | (UInt32(bytes[footerStart+3]) << 24)
                let crcInput = Data(bytes[(footerStart+4)..<(footerStart+10)])
                let computed = crcInput.withUnsafeBytes { raw -> UInt32 in
                    let base = raw.bindMemory(to: Bytef.self).baseAddress
                    return UInt32(crc32(0, base, uInt(crcInput.count)))
                }
                let flagsOK = bytes[footerStart+8] == 0x00
                if flagsOK, crc == computed {
                    let end = index + 2
                    if end < bytes.count {
                        return try writeSanitizedSingleStream(url: url, data: data.prefix(end))
                    }
                    return nil
                }
            }
            index -= 1
        }
        return nil
    }

    private func writeSanitizedSingleStream(url: URL, data: Data) throws -> URL {
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("OneZipStream-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let cleanURL = directory.appendingPathComponent(url.lastPathComponent)
        try data.write(to: cleanURL, options: .atomic)
        return cleanURL
    }

    /// 去掉 GZIP 成员后面的尾随附加数据，避免 7zz 解析出错误大小/损坏。
    private func sanitizeGzipTrailingData(_ url: URL) throws -> URL? {
        let data = try Data(contentsOf: url)
        guard data.count >= 18 else { return nil }
        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, 16 + 15, zlibVersion(), Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else { return nil }
        defer { inflateEnd(&stream) }
        var output = [UInt8](repeating: 0, count: 64 * 1024)
        var consumed = 0
        let total = data.count
        let finished: Bool = data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: Bytef.self).baseAddress else { return false }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(total)
            while true {
                var status: Int32 = Z_OK
                output.withUnsafeMutableBytes { outRaw in
                    stream.next_out = outRaw.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(outRaw.count)
                    status = inflate(&stream, Z_NO_FLUSH)
                }
                if status == Z_STREAM_END {
                    consumed = Int(stream.total_in)
                    return true
                }
                if status != Z_OK { return false }
                if stream.avail_in == 0 && stream.avail_out > 0 { return false }
            }
        }
        guard finished, consumed > 0, consumed < total else { return nil }
        // 后面紧跟另一个 gzip 成员（多成员 gzip）时不能截断，交给 7zz 完整解压。
        if consumed + 1 < total, data[consumed] == 0x1F, data[consumed + 1] == 0x8B {
            return nil
        }
        return try writeSanitizedSingleStream(url: url, data: data.prefix(consumed))
    }

    private func isLZ4(_ url: URL) -> Bool {
        if url.pathExtension.lowercased() == "lz4" { return true }
        guard let handle = try? FileHandle(forReadingFrom: url),
              let head = try? handle.read(upToCount: 4) else { return false }
        try? handle.close()
        return head == Data([0x04, 0x22, 0x4D, 0x18])
    }

    private struct LZ4FrameInfo {
        let contentSize: UInt64?
    }

    /// 只解析 LZ4 Frame 头部读取声明的原始大小，不做全量解压，避免打开列表时触发内存放大。
    private func lz4FrameInfo(_ url: URL) throws -> LZ4FrameInfo? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 19), head.count >= 7 else { return nil }
        let bytes = [UInt8](head)
        guard bytes[0] == 0x04, bytes[1] == 0x22, bytes[2] == 0x4D, bytes[3] == 0x18 else { return nil }
        let flg = bytes[4]
        guard (flg >> 6) == 1, flg & 0x02 == 0 else { return nil }
        let contentSizeFlag = (flg & 0x08) != 0
        let dictIDFlag = (flg & 0x01) != 0
        // 4 字节 magic + 1 字节 FLG + 1 字节 BD 之后就是可选的 Content Size。
        var pos = 6
        guard pos <= bytes.count else { return nil }
        var contentSize: UInt64?
        if contentSizeFlag {
            guard pos + 8 <= bytes.count else { return nil }
            var value: UInt64 = 0
            for index in 0..<8 {
                value |= UInt64(bytes[pos + index]) << UInt64(index * 8)
            }
            contentSize = value
            pos += 8
        }
        if dictIDFlag {
            guard pos + 4 <= bytes.count else { return nil }
            pos += 4
        }
        guard pos < bytes.count else { return nil } // header checksum
        return LZ4FrameInfo(contentSize: contentSize)
    }

    /// 目录中央目录损坏时，从本地文件头扫描恢复可读条目（只读）。
    /// J8：ZIP 中央目录损坏时，按本地文件头扫描并尽量解出未加密的 stored/deflate 条目。
    private func extractRecoveredZIP(_ request: ExtractionRequest, progress: ProgressHandler?) throws -> Bool {
        guard let data = try? Data(contentsOf: request.archiveURL), data.count >= 30 else { return false }
        let bytes = [UInt8](data)
        var i = 0
        var extracted = 0
        var targetCount = 0
        var failed = 0
        let fm = fileManager
        let normalizedExcluded = request.excludedPaths
            .map(ArchivePathValidator.normalized)
            .filter { !$0.isEmpty }
        let normalizedSelected = request.selectedPaths
            .map(ArchivePathValidator.normalized)
            .filter { !$0.isEmpty }
        func isExcluded(_ path: String) -> Bool {
            normalizedExcluded.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
        func isSelected(_ path: String) -> Bool {
            normalizedSelected.isEmpty
                || normalizedSelected.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
        try fm.createDirectory(at: request.destinationURL, withIntermediateDirectories: true)
        while i + 30 <= bytes.count {
            guard bytes[i] == 0x50, bytes[i+1] == 0x4B, bytes[i+2] == 0x03, bytes[i+3] == 0x04 else { i += 1; continue }
            let flags = UInt16(bytes[i+6]) | (UInt16(bytes[i+7]) << 8)
            let method = UInt16(bytes[i+8]) | (UInt16(bytes[i+9]) << 8)
            let localCRC = UInt32(bytes[i+14]) | (UInt32(bytes[i+15]) << 8) | (UInt32(bytes[i+16]) << 16) | (UInt32(bytes[i+17]) << 24)
            var compSize = Int(UInt32(bytes[i+18]) | (UInt32(bytes[i+19]) << 8) | (UInt32(bytes[i+20]) << 16) | (UInt32(bytes[i+21]) << 24))
            let uncompSize = Int(UInt32(bytes[i+22]) | (UInt32(bytes[i+23]) << 8) | (UInt32(bytes[i+24]) << 16) | (UInt32(bytes[i+25]) << 24))
            let nameLen = Int(UInt16(bytes[i+26]) | (UInt16(bytes[i+27]) << 8))
            let extraLen = Int(UInt16(bytes[i+28]) | (UInt16(bytes[i+29]) << 8))
            let nameStart = i + 30
            let dataStart = nameStart + nameLen + extraLen
            guard nameStart + nameLen <= bytes.count, dataStart <= bytes.count else { break }
            let nameData = Data(bytes[nameStart..<(nameStart + nameLen)])
            var name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))))
                ?? String(decoding: nameData, as: UTF8.self)
            name = name.replacingOccurrences(of: "\\", with: "/")
            let isDir = name.hasSuffix("/")
            var next = dataStart + compSize
            if flags & 0x0008 != 0 || (compSize == 0 && !isDir) {
                var scan = dataStart
                while scan + 4 <= bytes.count {
                    if bytes[scan] == 0x50, bytes[scan+1] == 0x4B,
                       (bytes[scan+2] == 0x03 || bytes[scan+2] == 0x01 || bytes[scan+2] == 0x05) {
                        // 找到下一个头；若有数据描述符，回退 12/16 字节
                        if scan >= dataStart + 12, bytes[scan-12] == 0x50, bytes[scan-11] == 0x4B, bytes[scan-10] == 0x07, bytes[scan-9] == 0x08 {
                            scan -= 12
                        } else if scan >= dataStart + 16, bytes[scan-16] == 0x50, bytes[scan-15] == 0x4B, bytes[scan-14] == 0x07, bytes[scan-13] == 0x08 {
                            scan -= 16
                        }
                        break
                    }
                    scan += 1
                }
                compSize = max(0, scan - dataStart)
                next = scan
            }
            if !isDir, flags & 0x0001 == 0, ArchivePathValidator.isSafe(name),
               isSelected(name), !isExcluded(name) {
                targetCount += 1
                let target = request.destinationURL.appendingArchivePath(name)
                let end = min(dataStart + compSize, bytes.count)
                guard end > dataStart else { failed += 1; i = max(next, i + 4); continue }
                let payload = Data(bytes[dataStart..<end])
                var output: Data?
                if method == 0 {
                    output = payload
                } else if method == 8, let inflated = inflateRawDeflate(payload, limit: 1 << 30) {
                    output = inflated
                }
                guard let output else { failed += 1; i = max(next, i + 4); continue }
                let hasDescriptor = flags & 0x0008 != 0
                if !hasDescriptor {
                    let actualCRC = output.withUnsafeBytes { raw -> UInt32 in
                        guard let base = raw.bindMemory(to: Bytef.self).baseAddress else { return 0 }
                        return UInt32(crc32(0, base, uInt(output.count)))
                    }
                    if actualCRC != localCRC || (uncompSize > 0 && output.count != uncompSize) {
                        failed += 1
                        i = max(next, i + 4)
                        continue
                    }
                }
                do {
                    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try output.write(to: target, options: .atomic)
                    extracted += 1
                } catch {
                    failed += 1
                }
            }
            i = max(next, i + 4)
        }
        if extracted > 0 { progress?(targetCount > 0 ? Double(extracted) / Double(targetCount) : 1, "恢复解压完成") }
        return extracted > 0 && failed == 0 && extracted == targetCount
    }

    private func inflateRawDeflate(_ input: Data, limit: Int) -> Data? {
        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, -15, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else { return nil }
        defer { inflateEnd(&stream) }
        var output = Data()
        let chunkSize = 1 << 16
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        let ok: Bool = input.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: Bytef.self).baseAddress else { return false }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(input.count)
            while true {
                let status: Int32 = chunk.withUnsafeMutableBytes { outRaw in
                    stream.next_out = outRaw.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(contentsOf: chunk[0..<produced])
                    if output.count > limit { return false }
                }
                if status == Z_STREAM_END { return true }
                if status != Z_OK && status != Z_BUF_ERROR { return false }
                if stream.avail_in == 0 && produced == 0 { return false }
            }
        }
        return ok ? output : nil
    }

    private func recoverCorruptedZIP(_ url: URL) -> [ArchiveEntry]? {
        guard let data = try? Data(contentsOf: url), data.count >= 30 else { return nil }
        let bytes = [UInt8](data)
        var entries: [ArchiveEntry] = []
        var i = 0
        let signature: [UInt8] = [0x50, 0x4B, 0x03, 0x04]
        while i + 30 <= bytes.count {
            guard bytes[i] == signature[0], bytes[i+1] == signature[1],
                  bytes[i+2] == signature[2], bytes[i+3] == signature[3] else {
                i += 1
                continue
            }
            let flags = UInt16(bytes[i+6]) | (UInt16(bytes[i+7]) << 8)
            let compSize = Int(UInt32(bytes[i+18]) | (UInt32(bytes[i+19]) << 8) | (UInt32(bytes[i+20]) << 16) | (UInt32(bytes[i+21]) << 24))
            let uncompSize = Int(UInt32(bytes[i+22]) | (UInt32(bytes[i+23]) << 8) | (UInt32(bytes[i+24]) << 16) | (UInt32(bytes[i+25]) << 24))
            let nameLen = Int(UInt16(bytes[i+26]) | (UInt16(bytes[i+27]) << 8))
            let extraLen = Int(UInt16(bytes[i+28]) | (UInt16(bytes[i+29]) << 8))
            let nameStart = i + 30
            let dataStart = nameStart + nameLen + extraLen
            guard nameStart + nameLen <= bytes.count else { break }
            let nameData = Data(bytes[nameStart..<(nameStart + nameLen)])
            var name: String
            if flags & 0x0800 != 0 {
                name = String(data: nameData, encoding: .utf8) ?? String(decoding: nameData, as: UTF8.self)
            } else {
                name = String(data: nameData, encoding: .utf8)
                    ?? String(data: nameData, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))))
                    ?? String(decoding: nameData, as: UTF8.self)
            }
            name = name.replacingOccurrences(of: "\\", with: "/")
            let isDir = name.hasSuffix("/")
            var realComp = compSize
            var next = dataStart + compSize
            if flags & 0x0008 != 0 || compSize == 0 && !isDir {
                // 数据描述符：寻找下一个本地文件头或中央目录作为边界
                var scan = dataStart
                while scan + 4 <= bytes.count {
                    if bytes[scan] == 0x50, bytes[scan+1] == 0x4B,
                       (bytes[scan+2] == 0x03 || bytes[scan+2] == 0x01 || bytes[scan+2] == 0x05) {
                        break
                    }
                    scan += 1
                }
                realComp = max(0, scan - dataStart - (flags & 0x0008 != 0 ? 16 : 0))
                next = scan
            }
            if !name.isEmpty, ArchivePathValidator.isSafe(name) {
                entries.append(ArchiveEntry(
                    path: name,
                    isDirectory: isDir,
                    size: Int64(isDir ? 0 : (uncompSize > 0 ? uncompSize : realComp)),
                    hasKnownSize: uncompSize > 0 || isDir,
                    modified: nil,
                    isEncrypted: flags & 0x0001 != 0
                ))
            }
            i = max(next, i + 4)
        }
        return entries.isEmpty ? nil : entries
    }

    private func isRAR(_ url: URL) -> Bool {
        ["rar", "cbr"].contains(url.pathExtension.lowercased())
    }

    private func isZIP(_ url: URL) -> Bool {
        ["zip", "zipx", "jar", "war", "apk", "itz"].contains(url.pathExtension.lowercased())
    }

    private func recoverZIPListing(
        _ archiveURL: URL,
        originalEntries: [ArchiveEntry]
    ) async throws -> (entries: [ArchiveEntry], encoding: String?) {
        guard !originalEntries.contains(where: {
            containsCJKOrEmoji($0.name)
        }), originalEntries.contains(where: {
            $0.name.utf8.contains { $0 >= 0x80 }
        }) else {
            throw ArchiveError.failed("ZIP 文件名已经是有效 Unicode。")
        }
        let lsarURL = try fallbackToolURL(named: "lsar")
        guard var listing = try? await lsarListing(
            executableURL: lsarURL,
            archiveURL: archiveURL,
            arguments: []
        ), !listing.contents.isEmpty else {
            throw ArchiveError.failed("旧编码 ZIP 文件名恢复失败。")
        }
        if listing.confidence ?? 0 < 0.9,
           let chinese = try? await lsarListing(
               executableURL: lsarURL,
               archiveURL: archiveURL,
               arguments: ["-e", "cp936"]
           ),
           chinese.contents.contains(where: { containsCJK($0.name) }) {
            listing = chinese
        }
        let normalizedEncoding = listing.encoding?.lowercased() ?? ""
        let legacyEncodings: Set<String> = [
            "gb18030", "gbk", "cp936", "gb2312",
            "big5", "cp950",
            "shift-jis", "shift_jis", "cp932"
        ]
        guard legacyEncodings.contains(normalizedEncoding) else {
            throw ArchiveError.failed("ZIP 文件名不需要旧编码恢复。")
        }
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        let entries = listing.contents.map { item in
            let linkTarget = item.linkDestination?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return ArchiveEntry(
                path: item.name,
                isDirectory: item.isDirectory,
                size: item.fileSize,
                modified: item.modified.flatMap(dateFormatter.date(from:)),
                isEncrypted: (item.flags ?? 0) & 1 != 0,
                isSymbolicLink: item.isSymbolicLink
                    || (linkTarget?.isEmpty == false),
                linkTarget: linkTarget?.isEmpty == true ? nil : linkTarget
            )
        }
        return (entries, listing.encoding)
    }

    private func lsarListing(
        executableURL: URL,
        archiveURL: URL,
        arguments: [String]
    ) async throws -> LSARListing {
        let result = try await run(
            executableURL: executableURL,
            arguments: ["-j"] + arguments + [archiveURL.path]
        )
        guard result.status == 0,
              let data = result.stdout.data(using: .utf8) else {
            throw ArchiveError.failed("lsar 无法读取此 ZIP。")
        }
        return try JSONDecoder().decode(LSARListing.self, from: data)
    }

    private func containsCJK(_ value: String) -> Bool {
        value.unicodeScalars.contains { scalar in
            (0x3400...0x9FFF).contains(scalar.value)
                || (0x20000...0x2FA1F).contains(scalar.value)
        }
    }

    private func containsCJKOrEmoji(_ value: String) -> Bool {
        value.unicodeScalars.contains { scalar in
            (0x3400...0x9FFF).contains(scalar.value)
                || (0x20000...0x2FA1F).contains(scalar.value)
                || (0x1F000...0x1FAFF).contains(scalar.value)
        }
    }

    private func isPasswordFailure(_ output: String) -> Bool {
        let lower = output.lowercased()
        return lower.contains("wrong password")
            || lower.contains("password is incorrect")
            || lower.contains("enter password")
            || lower.contains("encrypted archive")
    }

    private func drain(
        _ pipe: Pipe,
        isError: Bool,
        group: DispatchGroup,
        collector: OutputCollector
    ) {
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { group.leave() }
            while true {
                let data: Data?
                do {
                    data = try pipe.fileHandleForReading.read(upToCount: 64 * 1024)
                } catch {
                    return
                }
                guard let data, !data.isEmpty else { return }
                collector.append(data, isError: isError)
            }
        }
    }

    private func validatePassword(_ password: String?) throws {
        guard let password, !password.isEmpty else { return }
        if password.utf8.count > 512 {
            throw ArchiveError.failed("密码过长，最多支持 512 字节。")
        }
        if password.contains("\n") || password.contains("\r") || password.contains("\0") {
            throw ArchiveError.failed("密码不能包含换行符或空字符。")
        }
    }

    /// 首次发送一次密码；开启密码验证的交互（如新建加密 7z）最多再应答一次二次确认提示。
    public static func maximumPasswordSends(passwordVerification: Bool) -> Int {
        passwordVerification ? 2 : 1
    }

}

private extension URL {
    func appendingArchivePath(_ path: String) -> URL {
        path.split(separator: "/").reduce(self) { partial, component in
            partial.appendingPathComponent(String(component))
        }
    }
}

private final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set() {
        lock.lock()
        value = true
        lock.unlock()
    }
}

/// 记录 Process 是否真正启动成功；未启动就调用 terminate() 会抛出 NSInvalidArgumentException 导致崩溃。
private final class ProcessLaunchState: @unchecked Sendable {
    private let lock = NSLock()
    private var launched = false

    func markLaunched() {
        lock.lock()
        launched = true
        lock.unlock()
    }

    func terminateIfLaunched(_ process: Process) {
        lock.lock()
        let canTerminate = launched
        lock.unlock()
        guard canTerminate else { return }
        process.terminate()
        // 某些 7zz 列表场景会忽略 SIGTERM 或阻塞在管道写入，短暂宽限后强制结束。
        let pid = process.processIdentifier
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.2) {
            if process.isRunning {
                kill(pid, SIGKILL)
            }
        }
    }
}

private struct ProcessResult: Sendable {
    let stdout: String
    let stderr: String
    let status: Int32

    var combinedOutput: String {
        [stderr, stdout].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

private struct LSARListing: Decodable {
    let contents: [LSARItem]
    let encoding: String?
    let confidence: Double?

    enum CodingKeys: String, CodingKey {
        case contents = "lsarContents"
        case encoding = "lsarEncoding"
        case confidence = "lsarConfidence"
    }
}

private struct LSARItem: Decodable {
    let name: String
    let isDirectory: Bool
    let fileSize: Int64
    let modified: String?
    let flags: UInt16?
    let isSymbolicLink: Bool
    let linkDestination: String?

    enum CodingKeys: String, CodingKey {
        case name = "XADFileName"
        case isDirectory = "XADIsDirectory"
        case fileSize = "XADFileSize"
        case modified = "XADLastModificationDate"
        case flags = "ZipFlags"
        case isSymbolicLink = "XADIsLink"
        case linkDestination = "XADLinkDestination"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        isDirectory = try container.decodeIfPresent(
            Bool.self,
            forKey: .isDirectory
        ) ?? false
        fileSize = try container.decodeIfPresent(
            Int64.self,
            forKey: .fileSize
        ) ?? 0
        modified = try container.decodeIfPresent(String.self, forKey: .modified)
        flags = try container.decodeIfPresent(UInt16.self, forKey: .flags)
        isSymbolicLink = try container.decodeIfPresent(
            Bool.self,
            forKey: .isSymbolicLink
        ) ?? false
        linkDestination = try container.decodeIfPresent(
            String.self,
            forKey: .linkDestination
        )
    }
}

private final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private let progress: ArchiveEngine.ProgressHandler?
    private var stdoutData = Data()
    private var stderrData = Data()
    private var progressTail = ""
    private var lastReportedPercent = -1.0

    init(progress: ArchiveEngine.ProgressHandler?) {
        self.progress = progress
    }

    func append(_ data: Data, isError: Bool) {
        guard !data.isEmpty else { return }
        lock.lock()
        if isError {
            stderrData.append(data)
        } else {
            stdoutData.append(data)
        }
        guard progress != nil else {
            lock.unlock()
            return
        }
        let text = String(decoding: data, as: UTF8.self)
        progressTail.append(text)
        if progressTail.count > 2048 {
            progressTail = String(progressTail.suffix(2048))
        }
        let percent = extractPercent(from: progressTail)
        let shouldReport = percent.map { $0 > lastReportedPercent } ?? false
        if let percent, shouldReport {
            lastReportedPercent = percent
        }
        let detail = lastFileName(from: text)
        lock.unlock()

        if let percent, shouldReport, let progress {
            progress(percent, detail)
        }
    }

    func result(status: Int32) -> ProcessResult {
        lock.lock()
        defer { lock.unlock() }
        return ProcessResult(
            stdout: String(decoding: stdoutData, as: UTF8.self),
            stderr: String(decoding: stderrData, as: UTF8.self),
            status: status
        )
    }

    private func extractPercent(from text: String) -> Double? {
        guard let regex = try? NSRegularExpression(pattern: #"(\d{1,3})%"#),
              let match = regex.matches(
                in: text,
                range: NSRange(text.startIndex..., in: text)
              ).last,
              let range = Range(match.range(at: 1), in: text),
              let value = Double(text[range]) else {
            return nil
        }
        return min(max(value / 100, 0), 1)
    }

    private func lastFileName(from text: String) -> String? {
        let cleaned = text
            .replacingOccurrences(of: "\u{8}", with: "")
            .replacingOccurrences(of: "\r", with: "\n")
        return cleaned
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { line in
                line.contains(" - ") && !line.hasPrefix("7-Zip")
            }
            .map { line in
                line.components(separatedBy: " - ").last ?? line
            }
    }
}
