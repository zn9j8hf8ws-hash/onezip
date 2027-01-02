import CoreFoundation
import Foundation
import OneZipCore

enum CheckFailure: Error {
    case failed(String)
}

func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    guard condition() else {
        throw CheckFailure.failed(message)
    }
}

func runTool(_ executable: String, _ arguments: [String], workingDirectory: URL? = nil) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.currentDirectoryURL = workingDirectory
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw CheckFailure.failed("测试归档创建失败：\(executable) \(arguments.joined(separator: " "))")
    }
}


func runPython(_ script: String, _ arguments: [String]) throws {
    try runTool("/usr/bin/python3", ["-c", script] + arguments)
}

func makeLegacyGBKZIP(at url: URL, name: String) throws {
    let encoding = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
    )
    let placeholder = "AAAAAAAA.txt"
    guard let nameData = name.data(using: encoding) else {
        throw CheckFailure.failed("无法生成 GBK 测试文件名")
    }
    guard nameData.count == placeholder.utf8.count else {
        throw CheckFailure.failed("GBK 测试文件名长度不匹配")
    }

    let source = url.deletingLastPathComponent()
        .appendingPathComponent(placeholder)
    try Data().write(to: source)
    try runTool(
        "/usr/bin/zip",
        ["-D", "-q", url.path, placeholder],
        workingDirectory: source.deletingLastPathComponent()
    )
    try? FileManager.default.removeItem(at: source)

    var archive = try Data(contentsOf: url)
    let placeholderData = Data(placeholder.utf8)
    while let range = archive.range(of: placeholderData) {
        archive.replaceSubrange(range, with: nameData)
    }
    try archive.write(to: url)
}

do {
    let listing = """
    Path = 资料
    Folder = +
    Size = 0
    Modified = 2026-11-13 16:18:18
    Encrypted = -

    Path = 资料/图片.png
    Folder = -
    Size = 8
    Modified = 2026-11-13 16:18:18
    Encrypted = +
    """
    let entries = ArchiveEntryParser.parse(listing: listing)
    try expect(entries.count == 2, "条目数量解析错误")
    try expect(entries[0].isDirectory, "文件夹未识别")
    try expect(entries[1].parentPath == "资料", "父目录未识别")
    try expect(entries[1].size == 8, "文件大小未识别")
    try expect(entries[1].isEncrypted, "加密属性未识别")
    try expect(entries[1].modified != nil, "带小数秒的时间未解析")
    try expect(
        ArchiveEntryParser.parse(listing: "Size = 2\nFolder = -").isEmpty,
        "无路径条目应被忽略"
    )
    let single = ArchiveEntryParser.parse(
        listing: "Path = single.bin\nSize = 1\nModified = 2026-11-14 14:43:51"
    )
    try expect(single.count == 1, "单条目目录被解析为空")
    let noisySingle = ArchiveEntryParser.parse(
        listing: "\u{8}\u{8}\u{1B}[0mPath = noisy.bin\nSize = 1\nModified = 2026-11-14 14:43:51\n\n"
    )
    try expect(
        noisySingle.first?.path == "noisy.bin",
        "终端控制序列导致首条目丢失"
    )
    try expect(
        ArchiveEntryParser.listingEntryCount(
            "\u{8}Path = noisy.bin\nSize = 1\n\n"
        ) == 1,
        "终端控制序列导致原始条目计数错误"
    )
    let attributeDirectory = ArchiveEntryParser.parse(
        listing: "Path = 项目\nSize = 0\nAttributes = D drwxr-xr-x"
    )
    try expect(attributeDirectory.first?.isDirectory == true, "7Z 目录属性未识别")
    let sameMetadata = ArchiveEntryParser.parse(
        listing: """
        Path = alpha.txt
        Size = 6
        Modified = 2026-11-14 14:49:50

        Path = beta.txt
        Size = 6
        Modified = 2026-11-14 14:49:50

        Path = gamma.txt
        Size = 6
        Modified = 2026-11-14 14:49:50
        """
    )
    try expect(sameMetadata.count == 3, "同大小同时间文件被合并")
    try expect(ArchivePathValidator.isSafe("资料/图片.png"), "普通路径被误判")
    try expect(!ArchivePathValidator.isSafe("../逃逸.txt"), "目录穿越路径未阻止")
    try expect(!ArchivePathValidator.isSafe("/tmp/absolute"), "绝对路径未阻止")
    let absoluteParsed = ArchiveEntryParser.parse(
        listing: "Path = /tmp/absolute.txt\nSize = 1\nFolder = -"
    )
    try expect(
        absoluteParsed.count == 1 && !ArchivePathValidator.isSafe(absoluteParsed[0].path),
        "绝对路径在解析时被静默改成相对路径"
    )
    try expect(
        ArchivePathValidator.isSafe("report\u{202E}txt.exe"),
        "方向控制字符不应导致整包被拒绝"
    )
    try expect(
        ArchiveNameSanitizer.display("report\u{202E}txt.exe")
            == "\u{2068}report[U+202E]txt.exe\u{2069}",
        "方向控制字符未安全转义"
    )
    try expect(
        ArchiveNameSanitizer.filesystemName("report\u{202E}txt.exe")
            == "report[U+202E]txt.exe",
        "方向控制字符未生成安全文件名"
    )

    let archiveURL = URL(fileURLWithPath: "/tmp/示例.zip")
    try expect(
        OutputPathResolver.uniqueExtractionDirectory(for: archiveURL).path == "/tmp/示例",
        "解压目录命名错误"
    )

    print("OneZipCoreChecks: 20 checks passed")
} catch {
    fputs("OneZipCoreChecks failed: \(error)\n", stderr)
    exit(1)
}

do {
    let fileManager = FileManager.default
    let root = fileManager.temporaryDirectory
        .appendingPathComponent("OneZipCoreChecks-\(UUID().uuidString)", isDirectory: true)
    try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fileManager.removeItem(at: root) }

    let source = root.appendingPathComponent("说明.txt")
    try "hello onezip\n".write(to: source, atomically: true, encoding: .utf8)

    let tool = "/opt/homebrew/bin/7zz"
    let archiveURL = root.appendingPathComponent("encrypted.7z")
    try runTool(
        tool,
        ["a", "-t7z", "-psecret", "-mhe=on", archiveURL.path, source.path],
        workingDirectory: root
    )

    let engine = ArchiveEngine()
    let nestedDirectory = root.appendingPathComponent("隐含目录", isDirectory: true)
    try fileManager.createDirectory(at: nestedDirectory, withIntermediateDirectories: true)
    try "nested\n".write(
        to: nestedDirectory.appendingPathComponent("内容.txt"),
        atomically: true,
        encoding: .utf8
    )
    let implicitArchive = root.appendingPathComponent("implicit-directory.zip")
    try runTool(
        "/usr/bin/zip",
        [
            "-D", "-q",
            implicitArchive.path,
            "隐含目录/内容.txt"
        ],
        workingDirectory: root
    )
    let implicitContents = try await engine.list(archiveURL: implicitArchive)
    try expect(
        implicitContents.entries.contains {
            $0.path == "隐含目录" && $0.isDirectory
        },
        "未补齐隐式目录"
    )
    try expect(
        implicitContents.entries.contains {
            $0.path == "隐含目录/内容.txt" && !$0.isDirectory
        },
        "隐式目录中的文件丢失"
    )

    let raceDirectory = root.appendingPathComponent("race", isDirectory: true)
    try fileManager.createDirectory(at: raceDirectory, withIntermediateDirectories: true)
    for name in ["alpha.txt", "beta.txt", "gamma.txt", "delta.txt"] {
        try "payload".write(
            to: raceDirectory.appendingPathComponent(name),
            atomically: true,
            encoding: .utf8
        )
    }
    let raceArchive = root.appendingPathComponent("race.zip")
    try runTool(
        "/usr/bin/zip",
        ["-D", "-q", raceArchive.path] + ["alpha.txt", "beta.txt", "gamma.txt", "delta.txt"],
        workingDirectory: raceDirectory
    )
    for _ in 0..<25 {
        let raceContents = try await engine.list(archiveURL: raceArchive)
        try expect(
            raceContents.entries.filter { !$0.isDirectory }.count == 4,
            "连续读取 ZIP 时丢失首条目"
        )
    }

    let singleSource = raceDirectory.appendingPathComponent("single.txt")
    try "single".write(to: singleSource, atomically: true, encoding: .utf8)
    let singleArchive = root.appendingPathComponent("single.zip")
    try runTool(
        "/usr/bin/zip",
        ["-D", "-q", singleArchive.path, "single.txt"],
        workingDirectory: raceDirectory
    )
    for _ in 0..<25 {
        let singleContents = try await engine.list(archiveURL: singleArchive)
        try expect(
            singleContents.entries.filter { !$0.isDirectory }.count == 1,
            "连续读取单条目 ZIP 时显示为空"
        )
    }

    let gbkArchive = root.appendingPathComponent("legacy-gbk.zip")
    try makeLegacyGBKZIP(at: gbkArchive, name: "测试文件.txt")
    let gbkContents = try await engine.list(archiveURL: gbkArchive)
    try expect(
        gbkContents.entries.contains { $0.path == "测试文件.txt" },
        "GBK ZIP 文件名未恢复：\(gbkContents.entries.map(\.path))"
    )
    let gbkOutput = root.appendingPathComponent("gbk-output", isDirectory: true)
    try await engine.extract(
        ExtractionRequest(
            archiveURL: gbkArchive,
            destinationURL: gbkOutput,
            selectedPaths: ["测试文件.txt"],
            legacyEncoding: gbkContents.legacyEncoding
        )
    )
    try expect(
        fileManager.fileExists(
            atPath: gbkOutput.appendingPathComponent("测试文件.txt").path
        ),
        "GBK ZIP 按正确名称解压失败"
    )

    let contents = try await engine.list(archiveURL: archiveURL, password: "secret")
    try expect(contents.entries.contains { $0.name == "说明.txt" }, "真实 7Z 列表失败")

    let destination = root.appendingPathComponent("output", isDirectory: true)
    try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
    try await engine.extract(
        ExtractionRequest(
            archiveURL: archiveURL,
            destinationURL: destination,
            password: "secret"
        )
    )
    try expect(
        fileManager.fileExists(atPath: destination.appendingPathComponent("说明.txt").path),
        "真实 7Z 解压失败"
    )

    do {
        _ = try await engine.list(archiveURL: archiveURL, password: "wrong-password")
        throw CheckFailure.failed("错误密码未被拒绝")
    } catch ArchiveError.wrongPassword {
        // Expected.
    }

    let createdURL = root.appendingPathComponent("created.7z")
    try await engine.create(
        PackagingRequest(
            sources: [source],
            destinationURL: createdURL,
            format: .sevenZip,
            password: "中文密码123"
        )
    )
    let created = try await engine.list(
        archiveURL: createdURL,
        password: "中文密码123"
    )
    try expect(created.entries.contains { $0.name == "说明.txt" }, "安全密码创建失败")
    // 中文密码建 7z 后，必须能用原密码被外部 7zz 独立验证，不能只靠 OneZip 自产自销。
    try runTool(
        try engine.executableURL().path,
        ["t", "-p中文密码123", createdURL.path]
    )
    let externalCnZipURL = root.appendingPathComponent("external-chinese-password.zip")
    try runTool(
        "/usr/bin/zip",
        ["-q", "-P", "中文密码123", externalCnZipURL.path, source.lastPathComponent],
        workingDirectory: root
    )
    let externalCnZipList = try await engine.list(
        archiveURL: externalCnZipURL,
        password: "中文密码123"
    )
    try expect(
        externalCnZipList.entries.contains { $0.name == "说明.txt" },
        "外部中文密码 ZIP 列表失败"
    )
    try await engine.testArchive(externalCnZipURL, password: "中文密码123")
    do {
        try await engine.testArchive(externalCnZipURL, password: "错误密码")
        throw CheckFailure.failed("外部中文密码 ZIP 未拒绝错误密码")
    } catch ArchiveError.wrongPassword {
        // Expected.
    }
    let zipChineseURL = root.appendingPathComponent("zip-chinese-password.zip")
    var zipChineseRejected = false
    do {
        try await engine.create(PackagingRequest(
            sources: [source],
            destinationURL: zipChineseURL,
            format: .zip,
            password: "中文密码123"
        ))
    } catch {
        zipChineseRejected = error.localizedDescription.contains("ZIP 加密密码仅支持")
    }
    try expect(zipChineseRejected, "加密 ZIP 的中文密码未被提前拒绝并给出明确提示")
    let zipLongURL = root.appendingPathComponent("zip-long-password.zip")
    var zipLongRejected = false
    do {
        try await engine.create(PackagingRequest(
            sources: [source],
            destinationURL: zipLongURL,
            format: .zip,
            password: String(repeating: "a", count: 100)
        ))
    } catch {
        zipLongRejected = error.localizedDescription.contains("ZIP 加密密码仅支持")
    }
    try expect(zipLongRejected, "加密 ZIP 的 100 字符密码未被提前拒绝")
    let zip99URL = root.appendingPathComponent("zip-99-password.zip")
    let zip99Password = String(repeating: "a", count: 99)
    try await engine.create(PackagingRequest(
        sources: [source],
        destinationURL: zip99URL,
        format: .zip,
        password: zip99Password
    ))
    try await engine.testArchive(zip99URL, password: zip99Password)
    do {
        try await engine.removeEntries(
            from: createdURL,
            paths: ["已经不存在.txt"],
            password: "中文密码123"
        )
        throw CheckFailure.failed("删除不存在的条目时未报告压缩包已变化")
    } catch ArchiveError.archiveChanged {
        // Expected.
    }

    let tarURL = root.appendingPathComponent("sample.tgz")
    try runTool(
        "/usr/bin/tar",
        ["-czf", tarURL.path, "-C", root.path, source.lastPathComponent]
    )
    let tarContents = try await engine.list(archiveURL: tarURL)
    try expect(tarContents.entries.contains { $0.name == "说明.txt" }, "TAR.GZ 列表失败")
    let tarDestination = root.appendingPathComponent("tar-output", isDirectory: true)
    try fileManager.createDirectory(
        at: tarDestination,
        withIntermediateDirectories: true
    )
    try await engine.extract(
        ExtractionRequest(archiveURL: tarURL, destinationURL: tarDestination)
    )
    try expect(
        fileManager.fileExists(atPath: tarDestination.appendingPathComponent("说明.txt").path),
        "TAR.GZ 解压失败"
    )

    // ZIP 注释读取（EOCD 注释字段）
    let commentText = "项目说明：测试压缩包注释"
    let commentData = Data(commentText.utf8)
    var zipBytes = Data([0x50, 0x4B, 0x05, 0x06])
    zipBytes.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    zipBytes.append(UInt8(commentData.count & 0xFF))
    zipBytes.append(UInt8((commentData.count >> 8) & 0xFF))
    zipBytes.append(commentData)
    let commentZipURL = root.appendingPathComponent("comment.zip")
    try zipBytes.write(to: commentZipURL)
    try expect(
        ArchiveCommentReader.read(from: commentZipURL) == commentText,
        "ZIP 注释未读取"
    )
    let noCommentBytes = Data([0x50, 0x4B, 0x05, 0x06])
        + Data(repeating: 0, count: 18)
    let noCommentURL = root.appendingPathComponent("nocomment.zip")
    try noCommentBytes.write(to: noCommentURL)
    try expect(
        ArchiveCommentReader.read(from: noCommentURL) == nil,
        "无注释 ZIP 应返回 nil"
    )

    // P2 压缩体系核心检查
    try expect(ExcludeMatcher.matches(name: "note.md", kind: .glob, pattern: "*.md"), "通配符排除规则失败")
    try expect(ExcludeMatcher.matches(name: "a.tar.gz", kind: .suffix, pattern: ".tar.gz"), "后缀排除规则失败")
    try expect(!ExcludeMatcher.matches(name: "note.txt", kind: .glob, pattern: "*.md"), "排除规则误命中")
    let smartSources = [
        root.appendingPathComponent("发票_2026_01.pdf"),
        root.appendingPathComponent("发票_2026_02.pdf")
    ]
    let smartName = PackagingSmartNaming.suggestion(sources: smartSources)
    try expect(smartName.hasPrefix("发票"), "智能命名词库未命中")
    let naming = PackagingNamingTemplate.render(
        template: "{预设名称}_{日期}_{原名称}",
        context: PackagingNamingContext(
            originalName: "合同",
            autoSuggestion: "自动",
            presetName: "业务",
            date: Date(timeIntervalSince1970: 0)
        )
    )
    try expect(naming.hasPrefix("业务_"), "命名模板未渲染预设名称")

    let badURLs = [
        URL(fileURLWithPath: "/tmp/Bad:Name?.txt"),
        URL(fileURLWithPath: "/tmp/CON.txt")
    ]
    let compatIssues = WindowsCompatibilityChecker.check(sources: badURLs)
    try expect(compatIssues.contains { $0.name.contains(":") }, "Windows 非法字符未检查")
    try expect(compatIssues.contains { $0.name == "CON.txt" }, "Windows 保留名未检查")
    let dupIssues = WindowsCompatibilityChecker.check(sources: [
        URL(fileURLWithPath: "/tmp/Report.txt"),
        URL(fileURLWithPath: "/tmp/report.txt")
    ])
    try expect(dupIssues.contains { $0.reasons.contains("大小写重名") }, "Windows 大小写重名未检查")

    let packDir = root.appendingPathComponent("pack-src", isDirectory: true)
    try fileManager.createDirectory(at: packDir, withIntermediateDirectories: true)
    try "正文".write(to: packDir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
    try "忽略".write(to: packDir.appendingPathComponent("skip.md"), atomically: true, encoding: .utf8)
    try Data(repeating: 2, count: 2048).write(to: packDir.appendingPathComponent("photo.jpg"))

    for (format, ext) in [(ArchiveFormat.tarGz, "tar.gz"), (ArchiveFormat.tarBz2, "tar.bz2"), (ArchiveFormat.tarXz, "tar.xz")] {
        let dest = root.appendingPathComponent("packed.\(ext)")
        try await engine.create(PackagingRequest(
            sources: [packDir],
            destinationURL: dest,
            format: format,
            compressionLevel: .normal,
            filterAuxiliaryFiles: true,
            excludePatterns: ["*.md"]
        ))
        let listed = try await engine.list(archiveURL: dest)
        try expect(listed.entries.contains { $0.name == "a.txt" }, "\(format.title) 创建未包含正文")
        try expect(!listed.entries.contains { $0.name == "skip.md" }, "\(format.title) 排除规则未生效")
    }

    let commentedURL = root.appendingPathComponent("commented.zip")
    try await engine.create(PackagingRequest(
        sources: [packDir],
        destinationURL: commentedURL,
        format: .zip,
        compressionLevel: .normal,
        archiveComment: "项目说明：压缩包注释",
        skipLowYieldCompression: true
    ))
    try expect(
        ArchiveCommentReader.read(from: commentedURL) == "项目说明：压缩包注释",
        "ZIP 压缩包注释未写入"
    )
    let commentedList = try await engine.list(archiveURL: commentedURL)
    try expect(commentedList.entries.contains { $0.name == "a.txt" }, "低收益两阶段压缩丢失普通文件")
    try expect(commentedList.entries.contains { $0.name == "photo.jpg" }, "低收益两阶段压缩丢失图片")

    // 一致性检查：Quick Look 预览用的 ZIP 目录读取器与引擎列表必须给出同一组文件，
    // 防止两份 ZIP 解析实现各自漂移。
    let zipDirFiles = Set(try ZIPDirectoryReader.read(url: commentedURL)
        .filter { !$0.isDirectory }
        .map(\.name))
    let engineFiles = Set(commentedList.entries
        .filter { !$0.isDirectory }
        .map(\.path))
    try expect(zipDirFiles == engineFiles, "ZIP 目录读取器与引擎列出的文件集合不一致")

    let splitBytes = PackagingSourceScanner.snapshot(packDir).totalSize
    let splitDest = root.appendingPathComponent("count-split.zip")
    try await engine.create(PackagingRequest(
        sources: [packDir],
        destinationURL: splitDest,
        format: .zip,
        compressionLevel: .normal,
        splitVolumeSize: PackagingSourceScanner.splitVolumeSize(totalBytes: max(splitBytes, 2048), count: 2)
    ))
    let splitNames = try fileManager.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix("count-split.zip") }
    try expect(splitNames.contains("count-split.zip.001"), "按数量分卷未生成分卷文件")

    // P3 解压与访达核心检查
    let junkEntries = [
        ArchiveEntry(path: "__MACOSX/._a.txt", isDirectory: false, size: 1, modified: nil, isEncrypted: false),
        ArchiveEntry(path: "sub/.DS_Store", isDirectory: false, size: 1, modified: nil, isEncrypted: false),
        ArchiveEntry(path: "App.app/Contents/._Info.plist", isDirectory: false, size: 1, modified: nil, isEncrypted: false),
        ArchiveEntry(path: "a.txt", isDirectory: false, size: 3, modified: nil, isEncrypted: false)
    ]
    let filtered = ExtractionFilter.filteredEntries(junkEntries)
    try expect(filtered.removedCount == 2, "解压筛选未去掉 __MACOSX/.DS_Store")
    try expect(filtered.entries.contains { $0.path.hasPrefix("App.app/") }, "解压筛选误删 App 包内容")
    let preservedJunk = ExtractionFilter.filteredEntries(junkEntries, preservedPaths: ["sub/.DS_Store"])
    try expect(preservedJunk.entries.contains { $0.path == "sub/.DS_Store" }, "明确选中的隐藏文件应保留")

    let orgRoot = root.appendingPathComponent("organizer", isDirectory: true)
    let orgStaging = root.appendingPathComponent("organizer-staging", isDirectory: true)
    try fileManager.createDirectory(at: orgStaging, withIntermediateDirectories: true)
    try "one".write(to: orgStaging.appendingPathComponent("唯一.txt"), atomically: true, encoding: .utf8)
    let singleResult = try ExtractionOrganizer.apply(staging: orgStaging, archiveBaseName: "测试包", destinationParent: orgRoot)
    try expect(singleResult.lastPathComponent == "唯一.txt", "单项目解压应保留原名")
    let orgStaging2 = root.appendingPathComponent("organizer-staging2", isDirectory: true)
    try fileManager.createDirectory(at: orgStaging2, withIntermediateDirectories: true)
    try "a".write(to: orgStaging2.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
    try "b".write(to: orgStaging2.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
    let multiResult = try ExtractionOrganizer.apply(staging: orgStaging2, archiveBaseName: "测试包", destinationParent: orgRoot)
    try expect(multiResult.lastPathComponent == "测试包", "多项目解压应放入压缩包同名文件夹")
    try expect(ParallelExtractionPlanner.cpuLimit(configured: 999) <= ProcessInfo.processInfo.activeProcessorCount, "CPU 核心限制未生效")
    try expect(ParallelExtractionPlanner.batches(paths: ["a", "b", "c", "d"], concurrency: 2).count == 2, "并行解压分批失败")

    let volumeDir = root.appendingPathComponent("volumes", isDirectory: true)
    try fileManager.createDirectory(at: volumeDir, withIntermediateDirectories: true)
    try Data([1]).write(to: volumeDir.appendingPathComponent("part.zip.001"))
    try Data([2]).write(to: volumeDir.appendingPathComponent("part.zip.003"))
    let missing = SplitVolumeResolver.missingVolumes(for: volumeDir.appendingPathComponent("part.zip.001"))
    try expect(missing.map(\.lastPathComponent) == ["part.zip.002"], "分卷缺失检测失败")


    // J9/F15 回归：ZIP64、数据描述符、长注释、反斜杠目录、空文件夹、Zstd 7Z、真实稀疏 TAR。
    let zip64Archive = root.appendingPathComponent("zip64-eocd.zip")
    try runPython("""
import sys, zipfile, struct
p = sys.argv[1]
with zipfile.ZipFile(p, "w") as z:
    z.writestr("zip64-eocd.txt", b"zip64-eocd")
b = bytearray(open(p, "rb").read())
i = b.rfind(b"PK\\x05\\x06")
entries, cdsize, cdoff = struct.unpack_from("<HII", b, i + 10)
eocd = bytearray(b[i:])
eocd[10:12] = b"\\xff\\xff"
eocd[12:20] = b"\\xff\\xff\\xff\\xff\\xff\\xff\\xff\\xff"
rec = struct.pack("<IQHHIIQQQQ", 0x06064b50, 44, 45, 45, 0, 0, entries, entries, cdsize, cdoff)
loc = struct.pack("<IIQI", 0x07064b50, 0, i, 1)
open(p, "wb").write(bytes(b[:i]) + rec + loc + bytes(eocd))
""", [zip64Archive.path])
    let zip64List = try await engine.list(archiveURL: zip64Archive)
    try expect(zip64List.entries.contains { $0.path == "zip64-eocd.txt" }, "ZIP64 EOCD 列表失败")
    let zip64Dest = root.appendingPathComponent("zip64-out", isDirectory: true)
    try await engine.extract(ExtractionRequest(archiveURL: zip64Archive, destinationURL: zip64Dest))
    try expect(
        (try? String(contentsOf: zip64Dest.appendingPathComponent("zip64-eocd.txt"), encoding: .utf8)) == "zip64-eocd",
        "ZIP64 EOCD 解压失败"
    )

    let streamArchive = root.appendingPathComponent("data-descriptor.zip")
    try runPython("""
import sys, struct, zlib
p = sys.argv[1]
name = b"stream.txt"
data = b"stream-data"
crc = zlib.crc32(data) & 0xffffffff
local = struct.pack("<IHHHHHIIIHH", 0x04034b50, 20, 0x0008, 0, 0, 0, 0, 0, 0, len(name), 0)
descriptor = struct.pack("<IIII", 0x08074b50, crc, len(data), len(data))
cd_offset = len(local) + len(name) + len(data) + len(descriptor)
central = struct.pack("<IHHHHHHIIIHHHHHII", 0x02014b50, 20, 20, 0x0008, 0, 0, 0, crc, len(data), len(data), len(name), 0, 0, 0, 0, 0, 0) + name
cd_size = len(central)
eocd = struct.pack("<IHHHHIIH", 0x06054b50, 0, 0, 1, 1, cd_size, cd_offset, 0)
open(p, "wb").write(local + name + data + descriptor + central + eocd)
""", [streamArchive.path])
    let streamList = try await engine.list(archiveURL: streamArchive)
    try expect(streamList.entries.contains { $0.path == "stream.txt" && $0.size == 11 }, "数据描述符 ZIP 列表失败")
    let streamDest = root.appendingPathComponent("stream-out", isDirectory: true)
    try await engine.extract(ExtractionRequest(archiveURL: streamArchive, destinationURL: streamDest))
    try expect(
        (try? String(contentsOf: streamDest.appendingPathComponent("stream.txt"), encoding: .utf8)) == "stream-data",
        "数据描述符 ZIP 解压失败"
    )

    let longCommentArchive = root.appendingPathComponent("long-comment.zip")
    try runPython("""
import sys, zipfile
p = sys.argv[1]
with zipfile.ZipFile(p, "w") as z:
    z.writestr("note.txt", "note")
    z.comment = b"C" * 60000
""", [longCommentArchive.path])
    let longCommentList = try await engine.list(archiveURL: longCommentArchive)
    try expect(longCommentList.entries.contains { $0.path == "note.txt" }, "60000 字节长注释 ZIP 列表失败")
    let longCommentDest = root.appendingPathComponent("long-comment-out", isDirectory: true)
    try await engine.extract(ExtractionRequest(archiveURL: longCommentArchive, destinationURL: longCommentDest))
    try expect(
        fileManager.fileExists(atPath: longCommentDest.appendingPathComponent("note.txt").path),
        "60000 字节长注释 ZIP 解压失败"
    )

    let backslashArchive = root.appendingPathComponent("backslash-empty.zip")
    try runPython("""
import sys, zipfile
p = sys.argv[1]
with zipfile.ZipFile(p, "w") as z:
    z.writestr("empty/", "")
    z.writestr("dir\\\\sub\\\\a.txt", "hello")
""", [backslashArchive.path])
    let backslashList = try await engine.list(archiveURL: backslashArchive)
    try expect(
        backslashList.entries.contains { $0.path == "dir/sub/a.txt" }
            && backslashList.entries.contains { $0.isDirectory && $0.path == "empty" || $0.path == "empty/" },
        "反斜杠目录/空文件夹列表失败：\(backslashList.entries.map(\.path))"
    )
    let backslashDest = root.appendingPathComponent("backslash-out", isDirectory: true)
    try await engine.extract(ExtractionRequest(archiveURL: backslashArchive, destinationURL: backslashDest))
    try expect(
        (try? String(contentsOf: backslashDest.appendingPathComponent("dir/sub/a.txt"), encoding: .utf8)) == "hello",
        "反斜杠目录 ZIP 解压未归一化为目录层级"
    )
    var emptyIsDir: ObjCBool = false
    try expect(
        fileManager.fileExists(atPath: backslashDest.appendingPathComponent("empty").path, isDirectory: &emptyIsDir) && emptyIsDir.boolValue,
        "空文件夹未解压创建"
    )
    let backslashSelectedDest = root.appendingPathComponent("backslash-selected-out", isDirectory: true)
    try await engine.extract(
        ExtractionRequest(
            archiveURL: backslashArchive,
            destinationURL: backslashSelectedDest,
            selectedPaths: ["dir/sub/a.txt"]
        )
    )
    try expect(
        (try? String(contentsOf: backslashSelectedDest.appendingPathComponent("dir/sub/a.txt"), encoding: .utf8)) == "hello",
        "反斜杠目录 ZIP 单选解压失败"
    )

    let zstd7zArchive = root.appendingPathComponent("zstd-sample.7z")
    let zstd7zz = fileManager.currentDirectoryPath + "/Resources/7zz"
    let zstdTool = fileManager.isExecutableFile(atPath: zstd7zz) ? zstd7zz : "/opt/homebrew/bin/7zz"
    try runTool(zstdTool, ["a", "-t7z", "-m0=zstd", "-bd", "-y", zstd7zArchive.path, source.path])
    let zstdList = try await engine.list(archiveURL: zstd7zArchive)
    try expect(zstdList.entries.contains { $0.name == "说明.txt" }, "Zstd 7Z 列表失败")
    let zstdDest = root.appendingPathComponent("zstd-out", isDirectory: true)
    try await engine.extract(ExtractionRequest(archiveURL: zstd7zArchive, destinationURL: zstdDest))
    try expect(
        fileManager.fileExists(atPath: zstdDest.appendingPathComponent("说明.txt").path),
        "Zstd 7Z 解压失败"
    )

    let sparseDir = root.appendingPathComponent("sparse-src", isDirectory: true)
    try fileManager.createDirectory(at: sparseDir, withIntermediateDirectories: true)
    let sparseFile = sparseDir.appendingPathComponent("sparse1")
    try runTool("/usr/sbin/mkfile", ["-n", "2g", sparseFile.path])
    _ = try? runTool("/usr/bin/xattr", ["-c", sparseFile.path])
    let sparseTar = root.appendingPathComponent("sparse-real.tar")
    try runTool(
        "/usr/bin/env",
        ["COPYFILE_DISABLE=1", "/usr/bin/tar", "--no-xattrs", "-cSf", sparseTar.path, "sparse1"],
        workingDirectory: sparseDir
    )
    let sparseDest = root.appendingPathComponent("sparse-out", isDirectory: true)
    try await engine.extract(ExtractionRequest(archiveURL: sparseTar, destinationURL: sparseDest))
    let sparseOut = sparseDest.appendingPathComponent("sparse1")
    let sparseAttrs = try fileManager.attributesOfItem(atPath: sparseOut.path)
    let sparseSize = (sparseAttrs[.size] as? NSNumber)?.int64Value ?? -1
    let sparseAllocated = try sparseOut.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize ?? Int.max
    try expect(sparseSize == 2_147_483_648, "系统 tar 稀疏 TAR 解压后逻辑大小不正确：\(sparseSize)")
    try expect(sparseAllocated < 1_000_000, "稀疏 TAR 未保持稀疏占用：allocated=\(sparseAllocated)")

    // F13：原生并行 ZIP 解压（含 stored/deflate、ZIP64、选择性解压与不支持格式回退）
    let nativeZIP = root.appendingPathComponent("native-parallel.zip")
    let nativeSrc = root.appendingPathComponent("native-src", isDirectory: true)
    try fileManager.createDirectory(at: nativeSrc, withIntermediateDirectories: true)
    try runPython("""
import sys, zipfile
p = sys.argv[1]
prefix = sys.argv[2]
with zipfile.ZipFile(p, "w", compression=zipfile.ZIP_DEFLATED) as z:
    for i in range(12):
        z.writestr(f"batch/file-{i}.txt", (f"line-{i} " * 4096))
    z.writestr("nested/dir/note.txt", "hello native zip")
    z.writestr("nested/dir/empty.txt", "")
with zipfile.ZipFile(p, "a", compression=zipfile.ZIP_STORED) as z2:
    z2.writestr("stored.txt", "stored-content")
with zipfile.ZipFile(p, "a", compression=zipfile.ZIP_DEFLATED) as z3:
    with z3.open("zip64.txt", "w", force_zip64=True) as f:
        f.write(b"zip64-payload")
""", [nativeZIP.path, nativeSrc.path])
    let nativeDest = root.appendingPathComponent("native-out", isDirectory: true)
    try await engine.extract(ExtractionRequest(archiveURL: nativeZIP, destinationURL: nativeDest, concurrency: 3))
    for i in 0..<12 {
        let expected = String(repeating: "line-\(i) ", count: 4096)
        let actual = try String(contentsOf: nativeDest.appendingPathComponent("batch/file-\(i).txt"), encoding: .utf8)
        try expect(actual == expected, "原生并行 ZIP 解压内容不正确：file-\(i).txt")
    }
    try expect(
        (try? String(contentsOf: nativeDest.appendingPathComponent("nested/dir/note.txt"), encoding: .utf8)) == "hello native zip",
        "原生并行 ZIP 嵌套目录解压失败"
    )
    try expect(
        fileManager.fileExists(atPath: nativeDest.appendingPathComponent("nested/dir/empty.txt").path),
        "原生并行 ZIP 空文件解压失败"
    )
    try expect(
        (try? String(contentsOf: nativeDest.appendingPathComponent("stored.txt"), encoding: .utf8)) == "stored-content",
        "原生并行 ZIP stored 条目解压失败"
    )
    try expect(
        (try? String(contentsOf: nativeDest.appendingPathComponent("zip64.txt"), encoding: .utf8)) == "zip64-payload",
        "原生并行 ZIP ZIP64 条目解压失败"
    )
    let nativeSelectedDest = root.appendingPathComponent("native-selected-out", isDirectory: true)
    try await engine.extract(
        ExtractionRequest(
            archiveURL: nativeZIP,
            destinationURL: nativeSelectedDest,
            selectedPaths: ["nested/dir"]
        )
    )
    try expect(
        (try? String(contentsOf: nativeSelectedDest.appendingPathComponent("nested/dir/note.txt"), encoding: .utf8)) == "hello native zip",
        "原生并行 ZIP 选择性解压失败"
    )
    try expect(
        !fileManager.fileExists(atPath: nativeSelectedDest.appendingPathComponent("stored.txt").path),
        "原生并行 ZIP 选择性解压超出所选范围"
    )
    let fallbackZIP = root.appendingPathComponent("native-fallback.zip")
    try runPython("""
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w", compression=zipfile.ZIP_BZIP2) as z:
    z.writestr("fallback.txt", "from-7zz")
""", [fallbackZIP.path])
    let fallbackDest = root.appendingPathComponent("native-fallback-out", isDirectory: true)
    try await engine.extract(ExtractionRequest(archiveURL: fallbackZIP, destinationURL: fallbackDest))
    try expect(
        (try? String(contentsOf: fallbackDest.appendingPathComponent("fallback.txt"), encoding: .utf8)) == "from-7zz",
        "原生不支持格式未回退 7zz"
    )

    let lowFile = root.appendingPathComponent("low.jpg")
    try Data(repeating: 1, count: 4096).write(to: lowFile)
    let lowSnapshot = PackagingSourceScanner.snapshot(lowFile)
    try expect(lowSnapshot.isLowYield && lowSnapshot.totalSize == 4096, "来源快照未合并大小与低收益判定")

    // A 修复回归：恶意超大尺寸累加防溢出（含真实 ZIP64 头部解析）、startNumber/分卷计算防溢出。
    try expect(Int64.max.saturatedAdding(100) == Int64.max, "Int64 饱和加法未封顶")
    let zip64MaxZIP = root.appendingPathComponent("zip64-maxsize.zip")
    try runPython("""
import sys, struct, zlib
size = 0x7fffffffffffffff
local = bytearray()
cd = bytearray()
extra = struct.pack("<HHQ", 1, 8, size)
for name, data in [(b"big1.bin", b"1234"), (b"big2.bin", b"5678")]:
    crc = zlib.crc32(data)
    off = len(local)
    local += struct.pack("<IHHHHHIIIHH", 0x04034b50, 20, 0x800, 0, 0, 0x2100, crc, len(data), 0xffffffff, len(name), len(extra)) + name + extra + data
    cd += struct.pack("<IHHHHHHIIIHHHHHII", 0x02014b50, 20, 20, 0x800, 0, 0, 0x2100, crc, len(data), 0xffffffff, len(name), len(extra), 0, 0, 0, 0, off) + name + extra
open(sys.argv[1], "wb").write(bytes(local + cd) + struct.pack("<IHHHHIIH", 0x06054b50, 0, 0, 2, 2, len(cd), len(local), 0))
""", [zip64MaxZIP.path])
    let zip64MaxContents = try await engine.list(archiveURL: zip64MaxZIP)
    try expect(zip64MaxContents.entries.count == 2 && zip64MaxContents.totalSize == Int64.max, "ZIP64 极大尺寸累加应封顶为 Int64.max 而非崩溃")
    try expect(
        PackagingSourceScanner.splitVolumeSize(totalBytes: Int64.max, count: 999) == Int64.max / 999 + 1,
        "分卷按份数切分在极大体积下溢出"
    )

    // A 修复回归：重复目录不挪子文件、APFS 折叠键不误伤 cafe/café、0555 只读目录权限延后设置。
    let nativeEdgeZIP = root.appendingPathComponent("native-edge.zip")
    try runPython("""
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    for d in ["d/", "d/"]:
        z.writestr(d, b"")
    z.writestr("d/a.txt", b"HELLO_A")
    z.writestr("cafe.txt", b"PLAIN_CAFE")
    z.writestr("café.txt", "ACCENT_CAFE".encode("utf-8"))
    zi = zipfile.ZipInfo("Dir/")
    zi.create_system = 3
    zi.external_attr = (0o40555 << 16) | 0x10
    z.writestr(zi, b"")
    z.writestr("Dir/Case.txt", b"UPPER")
    z.writestr("Dir/case.txt", b"lower")
""", [nativeEdgeZIP.path])
    let nativeEdgeDest = root.appendingPathComponent("native-edge-out", isDirectory: true)
    try await engine.extract(ExtractionRequest(archiveURL: nativeEdgeZIP, destinationURL: nativeEdgeDest, parallelZIP: true))
    try expect(
        (try? String(contentsOf: nativeEdgeDest.appendingPathComponent("d/a.txt"), encoding: .utf8)) == "HELLO_A",
        "重复目录导致子文件未落在原目录"
    )
    try expect(
        !fileManager.fileExists(atPath: nativeEdgeDest.appendingPathComponent("d (2)").path),
        "重复目录被错误改名为 d (2)"
    )
    try expect(
        (try? String(contentsOf: nativeEdgeDest.appendingPathComponent("cafe.txt"), encoding: .utf8)) == "PLAIN_CAFE",
        "cafe.txt 内容不符或被误改名"
    )
    try expect(
        (try? String(contentsOf: nativeEdgeDest.appendingPathComponent("café.txt"), encoding: .utf8)) == "ACCENT_CAFE",
        "café.txt 被错误折叠成同名而改名"
    )
    try expect(
        !fileManager.fileExists(atPath: nativeEdgeDest.appendingPathComponent("café (2).txt").path),
        "cafe/café 被变音符不敏感折叠误判为撞名"
    )
    let roDirURL = nativeEdgeDest.appendingPathComponent("Dir", isDirectory: true)
    let roFiles = try fileManager.contentsOfDirectory(atPath: roDirURL.path)
    let roContents = Set(try roFiles.map { try String(contentsOf: roDirURL.appendingPathComponent($0), encoding: .utf8) })
    let roMode = (try fileManager.attributesOfItem(atPath: roDirURL.path)[.posixPermissions] as? NSNumber)?.intValue
    try expect(roFiles.count == 2 && roContents == Set(["UPPER", "lower"]), "只读目录内大小写撞名文件丢失或损坏")
    try expect(roMode == 0o555, "目录最终权限未恢复为 ZIP 中记录的 0555")
    try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: roDirURL.path)

    // 回归：7zz 路径（关闭原生并行 / TAR）遇到仅大小写不同的同名条目，不能静默丢文件。
    let case7zzZIP = root.appendingPathComponent("case-7zz.zip")
    try runPython("""
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w", zipfile.ZIP_DEFLATED) as z:
    z.writestr("CaseTest.txt", "UPPER_CONTENT_111")
    z.writestr("casetest.txt", "lower_content_222")
""", [case7zzZIP.path])
    let case7zzDest = root.appendingPathComponent("case-7zz-out", isDirectory: true)
    try await engine.extract(
        ExtractionRequest(archiveURL: case7zzZIP, destinationURL: case7zzDest, parallelZIP: false)
    )
    let case7zzFiles = try fileManager.contentsOfDirectory(atPath: case7zzDest.path)
    let case7zzContents = Set(try case7zzFiles.map {
        try String(contentsOf: case7zzDest.appendingPathComponent($0), encoding: .utf8)
    })
    try expect(
        case7zzContents == Set(["UPPER_CONTENT_111", "lower_content_222"]),
        "7zz 路径大小写同名文件被覆盖（实际：\(case7zzFiles)）"
    )

    let caseTar = root.appendingPathComponent("case-collision.tar")
    try runPython("""
import sys, tarfile, io
with tarfile.open(sys.argv[1], "w") as t:
    for name, data in [("Docs/A.txt", b"UPPER_TAR"), ("docs/a.txt", b"lower_tar")]:
        info = tarfile.TarInfo(name)
        info.size = len(data)
        t.addfile(info, io.BytesIO(data))
""", [caseTar.path])
    let caseTarDest = root.appendingPathComponent("case-tar-out", isDirectory: true)
    try await engine.extract(ExtractionRequest(archiveURL: caseTar, destinationURL: caseTarDest))
    var caseTarContents: [String] = []
    if let enumerator = fileManager.enumerator(
        at: caseTarDest,
        includingPropertiesForKeys: [.isRegularFileKey],
        options: []
    ) {
        for case let url as URL in enumerator {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                caseTarContents.append(try String(contentsOf: url, encoding: .utf8))
            }
        }
    }
    try expect(
        Set(caseTarContents) == Set(["UPPER_TAR", "lower_tar"]),
        "TAR 经 7zz 解压时大小写同名文件被覆盖（实际：\(caseTarContents)）"
    )

    // A 修复回归：原生解压中途失败必须清掉自己已写的改名副本与半成品，不能把孤儿文件留给回退。
    let failAfterWriteZIP = root.appendingPathComponent("fail-after-write.zip")
    try runPython("""
import sys, struct
data = bytearray()
cd = bytearray()
import zlib
items = [(b"Case.txt", b"UPPER"), (b"case.txt", b"lower"), (b"bad.bin", b"good")]
for idx, (name, content) in enumerate(items):
    crc = zlib.crc32(content)
    off = len(data)
    extra = b""
    data += struct.pack("<IHHHHHIIIHH", 0x04034b50, 20, 0, 0, 0, 0x2100, crc, len(content), len(content), len(name), 0) + name + content
    if idx == 2:
        data[off + 30 + len(name):off + 34 + len(name)] = b"evil"
    cd += struct.pack("<IHHHHHHIIIHHHHHII", 0x02014b50, 20, 20, 0, 0, 0, 0x2100, crc, len(content), len(content), len(name), 0, 0, 0, 0, 0, off) + name
open(sys.argv[1], "wb").write(bytes(data + cd) + struct.pack("<IHHHHIIH", 0x06054b50, 0, 0, 3, 3, len(cd), len(data), 0))
""", [failAfterWriteZIP.path])
    let failDest = root.appendingPathComponent("fail-after-write-out", isDirectory: true)
    var failThrew = false
    do {
        try await engine.extract(
            ExtractionRequest(archiveURL: failAfterWriteZIP, destinationURL: failDest, concurrency: 1, parallelZIP: true)
        )
    } catch {
        failThrew = true
    }
    try expect(failThrew, "CRC 损坏文件解压未报错")
    try expect(
        !fileManager.fileExists(atPath: failDest.appendingPathComponent("case (2).txt").path),
        "原生失败留下的改名孤儿文件未被清理"
    )

    // A 修复回归：批量重命名按 APFS 折叠判重，但允许单文件自身改大小写；startNumber 溢出保护。
    func entry(_ path: String) -> ArchiveEntry {
        ArchiveEntry(path: path, isDirectory: false, size: 1, modified: nil, isEncrypted: false)
    }
    let caseCollisionPlan = BatchRenamePlanner.makePlan(
        entries: [entry("Foo.txt"), entry("bar.txt")],
        selectedPaths: ["bar.txt"],
        rule: BatchRenameRule(mode: .replace, findText: "bar", replacementText: "foo")
    )
    try expect(!caseCollisionPlan.isValid, "批量重命名未拦截与未选中项仅大小写不同的撞名")
    let selfCasePlan = BatchRenamePlanner.makePlan(
        entries: [entry("Foo.txt")],
        selectedPaths: ["Foo.txt"],
        rule: BatchRenameRule(mode: .replace, findText: "Foo", replacementText: "foo")
    )
    try expect(selfCasePlan.isValid && selfCasePlan.items.first?.newPath == "foo.txt", "单文件自身改大小写被误判撞名")
    let bigStartPlan = BatchRenamePlanner.makePlan(
        entries: [entry("a.txt"), entry("b.txt"), entry("c.txt")],
        selectedPaths: ["a.txt", "b.txt", "c.txt"],
        rule: BatchRenameRule(
            mode: .format,
            nameFormat: .nameAndIndex,
            customFormat: "n",
            startNumber: Int.max - 1
        )
    )
    try expect(bigStartPlan.items.count == 3, "startNumber 极大值导致编号计算异常")

    // A 修复回归：命名模板单次替换，替换结果里的 token 不再被二次替换。
    let fixedDate = Date(timeIntervalSince1970: 0)
    try expect(
        PackagingNamingTemplate.render(
            template: PackagingNamingTemplate.originalToken,
            context: PackagingNamingContext(originalName: "{日期}", autoSuggestion: "{时间}", presetName: "", date: fixedDate)
        ) == "{日期}",
        "原名称中的 {日期} 被二次替换"
    )
    try expect(
        PackagingNamingTemplate.render(
            template: PackagingNamingTemplate.autoToken,
            context: PackagingNamingContext(originalName: "", autoSuggestion: "{时间}", presetName: "{自动名称}", date: fixedDate)
        ) == "{时间}",
        "自动名称中的 {时间} 被二次替换"
    )

    // A 修复回归：临时目录清理保留本进程仍存活目录（即使外层 mtime 很旧），删除死进程与旧格式过期目录。
    let token = UUID().uuidString
    let tempManifest = root.appendingPathComponent("temp-manifest.txt")
    try runPython("""
import sys, os, time
engine_root = os.path.join(os.environ.get("TMPDIR", "/tmp"), "OneZipEngine")
os.makedirs(engine_root, exist_ok=True)
out = []
live = os.path.join(engine_root, "check-live-" + sys.argv[2] + "-p" + sys.argv[3])
pid = 99000000
while True:
    try:
        os.kill(pid, 0)
        pid += 1
    except ProcessLookupError:
        break
    except PermissionError:
        pid += 1
dead = os.path.join(engine_root, "check-dead-" + sys.argv[2] + "-p" + str(pid))
legacy = os.path.join(engine_root, "check-legacy-" + sys.argv[2])
old = time.time() - 7200
for p in (live, dead, legacy):
    os.makedirs(p, exist_ok=True)
    with open(os.path.join(p, "inner.bin"), "wb") as f:
        f.write(b"x")
    os.utime(p, (old, old))
with open(sys.argv[1], "w") as f:
    f.write(live + "\\n" + dead + "\\n" + legacy + "\\n")
""", [tempManifest.path, token, String(ProcessInfo.processInfo.processIdentifier)])
    let tempPaths = try String(contentsOf: tempManifest, encoding: .utf8)
        .split(separator: "\n").map(String.init)
    try expect(tempPaths.count == 3, "临时目录测试样本生成失败")
    ArchiveEngine.cleanupStaleTemporaryDirectories(olderThan: 3600)
    try expect(fileManager.fileExists(atPath: tempPaths[0]), "活动进程的旧 mtime 临时目录被误删")
    try expect(!fileManager.fileExists(atPath: tempPaths[1]), "死进程遗留的过期临时目录未清理")
    try expect(!fileManager.fileExists(atPath: tempPaths[2]), "旧格式无 PID 后缀过期目录未按龄清理")
    for p in tempPaths where fileManager.fileExists(atPath: p) {
        try? fileManager.removeItem(atPath: p)
    }

    // A 修复回归：EOCD 声明条数错误时按实际中央目录恢复条数，与主引擎 list 保持一致（覆盖原 M5 漏检）。
    let eocdBase = root.appendingPathComponent("eocd-base.zip")
    try runPython("""
import sys, zipfile, struct
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("a.txt", b"1")
    z.writestr("b.txt", b"2")
base = open(sys.argv[1], "rb").read()
for n in (0, 1, 5):
    b = bytearray(base)
    i = b.rfind(b"PK\\x05\\x06")
    struct.pack_into("<HH", b, i + 8, n, n)
    open(sys.argv[1] + ".n" + str(n) + ".zip", "wb").write(b)
""", [eocdBase.path])
    for n in [0, 1, 5] {
        let u = URL(fileURLWithPath: eocdBase.path + ".n\(n).zip")
        let quickCount = try ZIPDirectoryReader.read(url: u).count
        let listedCount = try await engine.list(archiveURL: u).entries.count
        try expect(quickCount == 2 && listedCount == 2, "EOCD 声明 \(n) 条时目录解析与主引擎未一致恢复为 2 条")
    }

    // A 修复回归：expect 密码最多发送次数（覆盖原 M7 漏检），新建加密包二次确认需 2 次、打开只需 1 次。
    try expect(
        ArchiveEngine.maximumPasswordSends(passwordVerification: true) == 2
            && ArchiveEngine.maximumPasswordSends(passwordVerification: false) == 1,
        "密码最大发送次数上限错误"
    )

    try await runRound5RegressionChecks(engine: engine, root: root)
    try await runFormatCoverageChecks(engine: engine, root: root)

    print("OneZipCoreChecks: 7Z、隐式目录、TAR.GZ、密码、ZIP64/流式/长注释/反斜杠/空目录/Zstd 7Z/稀疏 TAR/原生并行 ZIP/A修复/LZ4/TAR.XZ/TAR.BZ2/WIM/ITZ 检查通过")
} catch {
    fputs("OneZipCoreChecks integration failed: \(error)\n", stderr)
    exit(1)
}


func runFormatCoverageChecks(engine: ArchiveEngine, root: URL) async throws {
    let fm = FileManager.default
    let tool = try engine.executableURL().path
    let base = root.appendingPathComponent("format-coverage", isDirectory: true)
    try fm.createDirectory(at: base, withIntermediateDirectories: true)
    let payload = "fmt-payload"
    let source = base.appendingPathComponent("payload.txt")
    try Data(payload.utf8).write(to: source)

    func verify(_ archive: URL, label: String) async throws {
        let listed = try await engine.list(archiveURL: archive)
        try expect(
            listed.entries.contains(where: { !$0.isDirectory && $0.name == "payload.txt" }),
            "\(label) 列表缺少 payload.txt"
        )
        let out = base.appendingPathComponent("out-\(label)", isDirectory: true)
        try await engine.extract(ExtractionRequest(archiveURL: archive, destinationURL: out))
        var found = false
        if let enumerator = fm.enumerator(at: out, includingPropertiesForKeys: nil) {
            while let url = enumerator.nextObject() as? URL {
                if url.lastPathComponent == "payload.txt",
                   let text = try? String(contentsOf: url, encoding: .utf8),
                   text == payload {
                    found = true
                    break
                }
            }
        }
        try expect(found, "\(label) 解压内容不正确")
    }

    let tarLZ4 = base.appendingPathComponent("sample.tar.lz4")
    let rawTar = base.appendingPathComponent("sample.tar")
    try runPython("""
import sys, tarfile
with tarfile.open(sys.argv[2], 'w') as tar:
    tar.add(sys.argv[1], arcname='payload.txt')
""", [source.path, rawTar.path])
    try runTool(tool, ["a", "-tlz4", tarLZ4.path, rawTar.path], workingDirectory: base)
    try await verify(tarLZ4, label: "TAR.LZ4")

    let itz = base.appendingPathComponent("sample.itz")
    try runTool(tool, ["a", "-tzip", itz.path, source.path], workingDirectory: base)
    try await verify(itz, label: "ITZ")

    let wim = base.appendingPathComponent("sample.wim")
    try runTool(tool, ["a", "-twim", wim.path, source.path], workingDirectory: base)
    try await verify(wim, label: "WIM")

    let txz = base.appendingPathComponent("sample.tar.xz")
    let tbz = base.appendingPathComponent("sample.tar.bz2")
    try runPython("""
import sys, tarfile
for path, mode in [(sys.argv[2], 'w:xz'), (sys.argv[3], 'w:bz2')]:
    with tarfile.open(path, mode) as tar:
        tar.add(sys.argv[1], arcname='payload.txt')
""", [source.path, txz.path, tbz.path])
    try await verify(txz, label: "TAR.XZ")
    try await verify(tbz, label: "TAR.BZ2")
}

func runRound5RegressionChecks(engine: ArchiveEngine, root: URL) async throws {
    let fileManager = FileManager.default
    let colonOK = ArchivePathValidator.isSafe("a:b.txt")
    let bareDriveBlocked = !ArchivePathValidator.isSafe("C:")
    let driveSlashBlocked = !ArchivePathValidator.isSafe("C:/windows/file")
    let driveBackslashBlocked = !ArchivePathValidator.isSafe("C:\\windows\\file")
    try expect(colonOK, "a:b.txt 被路径校验误拦")
    try expect(bareDriveBlocked && driveSlashBlocked && driveBackslashBlocked, "Windows 盘符路径未被拦截")

    let absoluteZip = root.appendingPathComponent("absolute-leading-slash.zip")
    try runPython("""
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("/tmp/absolute-probe.txt", "absolute")
""", [absoluteZip.path])
    var absoluteListRejected = false
    do {
        _ = try await engine.list(archiveURL: absoluteZip)
    } catch {
        absoluteListRejected = true
    }
    var absoluteStreamRejected = false
    do {
        _ = try await engine.listStreaming(archiveURL: absoluteZip, onBatch: { _ in })
    } catch {
        absoluteStreamRejected = true
    }
    try expect(absoluteListRejected && absoluteStreamRejected, "开头带 / 的绝对路径条目未被 list/listStreaming 拒绝")

    let colonZip = root.appendingPathComponent("colon-name.zip")
    try runPython("""
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("a:b.txt", "colon-payload")
""", [colonZip.path])
    let colonContents = try await engine.list(archiveURL: colonZip)
    let colonListed = colonContents.entries.contains { $0.path == "a:b.txt" }
    try expect(colonListed, "list 未放行合法冒号文件名 a:b.txt")
    try await engine.testArchive(colonZip)
    let colonOut = root.appendingPathComponent("colon-out", isDirectory: true)
    try await engine.extract(ExtractionRequest(archiveURL: colonZip, destinationURL: colonOut, parallelZIP: true))
    let colonExtracted = try String(
        contentsOf: colonOut.appendingPathComponent("a:b.txt"),
        encoding: .utf8
    )
    try expect(colonExtracted == "colon-payload", "extract 解出的 a:b.txt 内容不正确")

    let r8VolDir = root.appendingPathComponent("r8-vol", isDirectory: true)
    try fileManager.createDirectory(at: r8VolDir, withIntermediateDirectories: true)
    let r8Payload = r8VolDir.appendingPathComponent("payload.bin")
    try runPython("import sys, os\nopen(sys.argv[1], 'wb').write(os.urandom(40000))", [r8Payload.path])
    let r8Tool = try engine.executableURL().path
    try runTool(r8Tool, ["a", "-t7z", "-v10k", r8VolDir.appendingPathComponent("split.7z").path, r8Payload.path], workingDirectory: r8VolDir)
    let r8FirstVol = r8VolDir.appendingPathComponent("split.7z.001")
    let r8VolExists = fileManager.fileExists(atPath: r8FirstVol.path)
    try expect(r8VolExists, "分卷测试包未生成 .001")
    let r8Extra = r8VolDir.appendingPathComponent("extra-note.txt")
    try Data("extra".utf8).write(to: r8Extra)
    var r8Message = ""
    do {
        try await engine.addFiles(to: r8FirstVol, files: [r8Extra])
    } catch {
        r8Message = error.localizedDescription
    }
    let r8NonEmpty = !r8Message.isEmpty
    let r8NotHeader = !r8Message.lowercased().hasSuffix("error:")
    try expect(r8NonEmpty && r8NotHeader, "分卷报错仍是标题行（实际：\(r8Message)）")
}
