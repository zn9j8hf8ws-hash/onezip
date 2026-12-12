import Foundation

public final class ArchiveEngine: @unchecked Sendable {
    public static let shared = ArchiveEngine()

    public typealias ProgressHandler = @Sendable (Double, String?) -> Void

    private let fileManager = FileManager.default

    public init() {}

    public func list(archiveURL: URL, password: String? = nil) async throws -> ArchiveContents {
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

        var arguments = ["l", "-slt", "-ba", "-sccUTF-8"]
        arguments.append(archiveURL.path)

        let result = try await run(arguments: arguments, password: password)
        guard result.status == 0 else {
            throw classifyFailure(output: result.combinedOutput, status: result.status)
        }

        let rawEntryCount = ArchiveEntryParser.listingEntryCount(result.stdout)
        var entries = ArchiveEntryParser.parse(listing: result.stdout)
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

    public func extract(
        _ request: ExtractionRequest,
        progress: ProgressHandler? = nil
    ) async throws {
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

        var arguments = [
            "x", "-y", "-bb1", "-bsp1", "-bso1", "-sccUTF-8",
            request.archiveURL.path,
            "-o\(request.destinationURL.path)"
        ]
        arguments.append(contentsOf: isSingleStream(request.archiveURL) ? [] : request.selectedPaths)
        arguments.append(contentsOf: request.excludedPaths.map { "-x!\($0)" })

        let result = try await run(
            arguments: arguments,
            password: request.password,
            progress: progress
        )
        guard result.status == 0 else {
            if (isRAR(request.archiveURL) || isZIP(request.archiveURL)),
               !isPasswordFailure(result.combinedOutput) {
                try await extractWithUnar(request, progress: progress)
                return
            }
            throw classifyFailure(output: result.combinedOutput, status: result.status)
        }
    }

    public func create(
        _ request: PackagingRequest,
        progress: ProgressHandler? = nil
    ) async throws {
        if request.format == .tar, request.password?.isEmpty == false {
            throw ArchiveError.failed("TAR 格式不支持密码保护。")
        }
        try? fileManager.removeItem(at: request.destinationURL)

        var stagedSources: [String] = request.sources.map(\.path)
        var workingDirectory: URL?
        var temporaryStage: WindowsPackagingStage?
        if request.windowsFriendlyNames {
            let stage = try WindowsPackagingStager.stage(
                sources: request.sources,
                filterAuxiliaryFiles: request.filterAuxiliaryFiles,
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

        var arguments = [
            "a", "-y", "-bb1", "-bsp1", "-bso1", "-sccUTF-8",
            "-t\(request.format.rawValue)"
        ]
        if request.format != .tar {
            arguments.append("-mx=\(request.compressionLevel.rawValue)")
        }
        if let splitVolumeSize = request.splitVolumeSize,
           request.format == .zip || request.format == .sevenZip {
            arguments.append("-v\(splitVolumeSize)b")
        }
        if request.filterAuxiliaryFiles {
            arguments.append(contentsOf: [
                "-xr!__MACOSX",
                "-x!*.DS_Store",
                "-x!Thumbs.db",
                "-x!desktop.ini"
            ])
        }
        if let password = request.password, !password.isEmpty {
            arguments.append("-p")
            if request.format == .sevenZip {
                arguments.append("-mhe=on")
            } else if request.format == .zip {
                arguments.append("-mem=AES256")
            }
        }
        arguments.append(request.destinationURL.path)
        arguments.append(contentsOf: stagedSources)

        let result = try await run(
            arguments: arguments,
            password: request.password,
            passwordVerification: true,
            progress: progress,
            workingDirectory: workingDirectory
        )
        guard result.status == 0 else {
            throw classifyFailure(output: result.combinedOutput, status: result.status)
        }
    }

    public func addFiles(
        to archiveURL: URL,
        files: [URL],
        destinationPath: String = "",
        destinationNames: [String]? = nil,
        password: String? = nil
    ) async throws {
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
            archiveURL.path, "."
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
                archiveURL.path, "."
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
                archiveURL.path
            ],
            password: password
        )
        guard result.status == 0 else {
            throw classifyFailure(output: result.combinedOutput, status: result.status)
        }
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
            archiveURL.path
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
        to entries: [ArchiveEntry]
    ) throws -> [ArchiveEntry] {
        var byPath: [String: ArchiveEntry] = [:]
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
                    byPath[directoryPath] = ArchiveEntry(
                        path: directoryPath,
                        isDirectory: true,
                        size: 0,
                        modified: nil,
                        isEncrypted: false
                    )
                }
            }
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
        case "zip", "zipx", "jar", "apk": return "ZIP"
        case "rar", "cbr": return "RAR"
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
            ".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst",
            ".tgz", ".tbz", ".tbz2", ".txz"
        ].contains { name.hasSuffix($0) }
    }

    private func isSingleStream(_ url: URL) -> Bool {
        [
            "gz", "gzip", "bz2", "bzip2", "xz", "lzma", "lz", "z"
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
        return "TAR.ZST"
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("OneZipEngine", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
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

    private func classifyFailure(output: String, status: Int32) -> ArchiveError {
        let lower = output.lowercased()
        if lower.contains("wrong password") || lower.contains("password is incorrect") {
            return .wrongPassword
        }
        if lower.contains("enter password") || lower.contains("encrypted archive") {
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
        let usefulLine = output
            .split(separator: "\n")
            .map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .last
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
                rebuiltURL.path, "."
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
        let operation = arguments.first ?? "unknown"
        let startedAt = Date()
        let hasPassword = password?.isEmpty == false
        OneZipDiagnostics.log(
            "engine",
            "start \(operation) password=\(hasPassword)"
        )
        let processExecutableURL: URL
        let processArguments: [String]
        let inputScript: String?

        if hasPassword {
            let expectURL = URL(fileURLWithPath: "/usr/bin/expect")
            guard fileManager.isExecutableFile(atPath: expectURL.path) else {
                throw ArchiveError.toolMissing
            }
            processExecutableURL = expectURL
            processArguments = ["-f", "/dev/stdin", executableURL.path] + arguments
            inputScript = expectScript(
                password: password ?? "",
                maximumPasswordSends: passwordVerification ? 2 : 1
            )
        } else {
            processExecutableURL = executableURL
            processArguments = arguments
            inputScript = nil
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
                        process.terminate()
                    }
                    if let inputScript {
                        stdinPipe.fileHandleForWriting.write(Data(inputScript.utf8))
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
            process.terminate()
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
        try? fileManager.removeItem(at: request.destinationURL)
        try fileManager.createDirectory(
            at: request.destinationURL,
            withIntermediateDirectories: true
        )

        var arguments = [
            "-q", "-f", "-D", "-nr",
        ]
        if let encoding = request.legacyEncoding {
            arguments.append(contentsOf: ["-e", encoding])
        }
        arguments.append(contentsOf: [
            "-o", request.destinationURL.path,
            request.archiveURL.path
        ])
        arguments.append(contentsOf: request.selectedPaths)
        let result = try await run(
            executableURL: unarURL,
            arguments: arguments,
            password: request.password,
            passwordVerification: false,
            progress: progress
        )
        guard result.status == 0 else {
            throw classifyFailure(output: result.combinedOutput, status: result.status)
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

    private func isRAR(_ url: URL) -> Bool {
        ["rar", "cbr"].contains(url.pathExtension.lowercased())
    }

    private func isZIP(_ url: URL) -> Bool {
        ["zip", "zipx", "jar", "apk"].contains(url.pathExtension.lowercased())
    }

    private func recoverZIPListing(
        _ archiveURL: URL,
        originalEntries: [ArchiveEntry]
    ) async throws -> (entries: [ArchiveEntry], encoding: String?) {
        guard !originalEntries.contains(where: {
            containsCJKOrEmoji($0.name)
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

    private func expectScript(password: String, maximumPasswordSends: Int) -> String {
        let passwordHex = Data(password.utf8)
            .map { String(format: "%02x", $0) }
            .joined()
        return """
        set timeout 3600
        set stty_init "-echo"
        set password [binary format H* "\(passwordHex)"]
        set sends 0
        set maximumSends \(maximumPasswordSends)
        spawn [lindex $argv 0] {*}[lrange $argv 1 end]
        send -- "$password\\r"
        incr sends
        expect {
            -re "(?i)(enter|verify) password:" {
                if {$sends < $maximumSends} {
                    send -- "$password\\r"
                    incr sends
                }
                exp_continue
            }
            eof {}
            timeout { exit 124 }
        }
        set result [wait]
        exit [lindex $result 3]
        """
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
