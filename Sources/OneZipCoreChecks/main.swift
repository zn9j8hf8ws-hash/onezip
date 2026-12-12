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

    print("OneZipCoreChecks: 7Z、隐式目录、TAR.GZ、密码与错误密码检查通过")
} catch {
    fputs("OneZipCoreChecks integration failed: \(error)\n", stderr)
    exit(1)
}
