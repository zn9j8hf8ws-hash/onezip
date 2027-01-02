import Foundation
import OneZipCore

enum RoundFailure: Error, CustomStringConvertible {
    case failed(String)

    var description: String {
        switch self {
        case .failed(let message): return message
        }
    }
}

func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    guard condition() else {
        throw RoundFailure.failed(message)
    }
}

func requireValue<T>(_ value: T?, _ message: String) throws -> T {
    guard let value else {
        throw RoundFailure.failed(message)
    }
    return value
}

func runTool(
    _ executable: String,
    _ arguments: [String],
    workingDirectory: URL? = nil
) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.currentDirectoryURL = workingDirectory
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw RoundFailure.failed(
            "命令失败：\(executable) \(arguments.joined(separator: " "))"
        )
    }
}

func makeRoot(_ name: String) throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("OneZipRound-\(name)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

func write(_ text: String, to url: URL) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try Data(text.utf8).write(to: url)
}

func expectFile(_ url: URL, content: String) throws {
    let data = try Data(contentsOf: url)
    try require(String(decoding: data, as: UTF8.self) == content, "文件内容不一致：\(url.path)")
}

final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []

    func record(_ value: Double) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }

    func snapshot() -> [Double] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}

@main
struct OneZipRoundChecks {
    static func main() async {
        let rounds: [(String, () async throws -> Void)] = [
            ("ZIP 中文目录浏览与解压", testBasicZIP),
            ("7Z 创建、浏览、解压", testSevenZipRoundTrip),
            ("TAR.GZ 透明浏览与解压", testTarGzip),
            ("加密 ZIP 正确与错误密码", testEncryptedZIP),
            ("加密 7Z 中文密码与头部加密", testEncryptedSevenZip),
            ("嵌套压缩包提取与再打开", testNestedArchive),
            ("特殊字符及空格文件名", testSpecialCharacters),
            ("7Z 分卷创建与解压", testMultiVolume),
            ("RAR4/RAR5、损坏包与路径防护", testDamageAndPathSafety),
            ("进度回调、冲突命名与大文件", testProgressAndConflicts),
            ("Windows 文件名修复与辅助文件过滤", testWindowsPackaging),
            ("分卷创建与压缩强度", testSplitAndCompression),
            ("归档添加、删除与重命名", testArchiveEditing),
            ("GZ/BZ2/XZ 单文件流", testSingleFileStreams),
            ("空文件、前导连字符和空目录", testEmptyAndLeadingDash),
            ("特殊字符密码", testSpecialPassword),
            ("四层嵌套压缩包", testDeepNesting),
            ("恶意路径、控制字符与符号链接", testMaliciousArchives),
            ("2000 文件归档压力", testManyFiles),
            ("大文件并发与取消", testCancellation)
        ]

        var passed = 0
        for (index, round) in rounds.enumerated() {
            do {
                try await round.1()
                passed += 1
                print("PASS \(index + 1)/\(rounds.count)  \(round.0)")
            } catch {
                print("FAIL \(index + 1)/\(rounds.count)  \(round.0)")
                print("     \(error)")
                fflush(stdout)
                exit(1)
            }
            fflush(stdout)
        }
        print("SUMMARY \(passed)/\(rounds.count) rounds passed")
    }

    static func testBasicZIP() async throws {
        let root = try makeRoot("zip")
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("source", isDirectory: true)
        try write("中文内容\n", to: source.appendingPathComponent("文档/说明.txt"))
        try write("nested\n", to: source.appendingPathComponent("文档/子目录/嵌套.txt"))
        try FileManager.default.createDirectory(
            at: source.appendingPathComponent("空目录"),
            withIntermediateDirectories: true
        )
        let archive = root.appendingPathComponent("中文归档.zip")
        try runTool("/usr/bin/zip", ["-qr", archive.path, "."], workingDirectory: source)

        let engine = ArchiveEngine()
        let contents = try await engine.list(archiveURL: archive)
        try require(contents.entries.contains { $0.path == "文档/说明.txt" }, "未列出中文文件")
        try require(contents.entries.contains { $0.isDirectory && $0.path == "空目录" }, "未列出空目录")

        let output = root.appendingPathComponent("output", isDirectory: true)
        try await engine.extract(
            ExtractionRequest(archiveURL: archive, destinationURL: output)
        )
        try expectFile(
            output.appendingPathComponent("文档/说明.txt"),
            content: "中文内容\n"
        )
        try expectFile(
            output.appendingPathComponent("文档/子目录/嵌套.txt"),
            content: "nested\n"
        )
        try require(
            FileManager.default.fileExists(atPath: output.appendingPathComponent("空目录").path),
            "空目录未解压"
        )
    }

    static func testSevenZipRoundTrip() async throws {
        let root = try makeRoot("7z")
        defer { try? FileManager.default.removeItem(at: root) }

        let first = root.appendingPathComponent("项目/甲.txt")
        let second = root.appendingPathComponent("项目/乙.txt")
        try write("alpha\n", to: first)
        try write("beta\n", to: second)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("项目/空文件夹"),
            withIntermediateDirectories: true
        )
        let archive = root.appendingPathComponent("roundtrip.7z")
        let engine = ArchiveEngine()
        try await engine.create(
            PackagingRequest(
                sources: [root.appendingPathComponent("项目")],
                destinationURL: archive,
                format: .sevenZip
            )
        )
        try require(FileManager.default.fileExists(atPath: archive.path), "7Z 未创建")

        let contents = try await engine.list(archiveURL: archive)
        try require(contents.entries.contains { $0.name == "甲.txt" }, "7Z 列表缺少甲.txt")
        let output = root.appendingPathComponent("output", isDirectory: true)
        try await engine.extract(
            ExtractionRequest(archiveURL: archive, destinationURL: output)
        )
        try expectFile(output.appendingPathComponent("项目/甲.txt"), content: "alpha\n")
        try expectFile(output.appendingPathComponent("项目/乙.txt"), content: "beta\n")

        try await engine.createDirectory(in: archive, path: "新目录")
        try await engine.copyEntries(
            in: archive,
            paths: ["项目/甲.txt"],
            destinationPath: "项目/副本",
            destinationNames: ["甲 副本.txt"]
        )
        try await engine.moveEntries(
            in: archive,
            paths: ["项目/乙.txt"],
            destinationPath: "新目录",
            destinationNames: ["乙.txt"]
        )
        try await engine.batchRename(
            in: archive,
            renames: [
                ArchiveRename(
                    fromPath: "项目/副本/甲 副本.txt",
                    toPath: "项目/副本/已改名.txt"
                )
            ]
        )
        try await engine.testArchive(archive)
        let edited = try await engine.list(archiveURL: archive)
        try require(edited.entries.contains { $0.path == "新目录" }, "7Z 新建目录失败")
        try require(
            edited.entries.contains {
                $0.path == "项目/副本/已改名.txt"
            },
            "7Z 内部复制或重命名失败"
        )
        try require(
            edited.entries.contains { $0.path == "新目录/乙.txt" },
            "7Z 内部移动失败"
        )
    }

    static func testTarGzip() async throws {
        let root = try makeRoot("targz")
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("材料/说明.txt")
        try write("tar gzip\n", to: source)
        let archive = root.appendingPathComponent("材料.tgz")
        try runTool(
            "/usr/bin/tar",
            ["-czf", archive.path, "-C", root.path, "材料"]
        )

        let engine = ArchiveEngine()
        let contents = try await engine.list(archiveURL: archive)
        try require(contents.formatName == "TAR.GZ", "TAR.GZ 格式识别错误")
        try require(contents.entries.contains { $0.name == "说明.txt" }, "TAR.GZ 未展开 TAR")
        let output = root.appendingPathComponent("output", isDirectory: true)
        try await engine.extract(
            ExtractionRequest(archiveURL: archive, destinationURL: output)
        )
        try expectFile(
            output.appendingPathComponent("材料/说明.txt"),
            content: "tar gzip\n"
        )
    }

    static func testEncryptedZIP() async throws {
        let root = try makeRoot("encrypted-zip")
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("secret.txt")
        try write("confidential\n", to: source)
        let archive = root.appendingPathComponent("encrypted.zip")
        try runTool(
            "/usr/bin/zip",
            ["-q", "-P", "secret", archive.path, source.lastPathComponent],
            workingDirectory: root
        )

        let engine = ArchiveEngine()
        let contents = try await engine.list(archiveURL: archive)
        try require(contents.isEncrypted, "未识别 ZIP 加密条目")

        do {
            try await engine.extract(
                ExtractionRequest(
                    archiveURL: archive,
                    destinationURL: root.appendingPathComponent("missing-password")
                )
            )
            throw RoundFailure.failed("无密码解压未失败")
        } catch ArchiveError.passwordRequired {
            // Expected.
        }

        do {
            try await engine.extract(
                ExtractionRequest(
                    archiveURL: archive,
                    destinationURL: root.appendingPathComponent("wrong-password"),
                    password: "wrong"
                )
            )
            throw RoundFailure.failed("错误密码未被拒绝")
        } catch ArchiveError.wrongPassword {
            // Expected.
        }

        let output = root.appendingPathComponent("correct", isDirectory: true)
        try await engine.extract(
            ExtractionRequest(
                archiveURL: archive,
                destinationURL: output,
                password: "secret"
            )
        )
        try expectFile(output.appendingPathComponent("secret.txt"), content: "confidential\n")
    }

    static func testEncryptedSevenZip() async throws {
        let root = try makeRoot("encrypted-7z")
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("密文.txt")
        try write("加密七压\n", to: source)
        let archive = root.appendingPathComponent("secret.7z")
        let engine = ArchiveEngine()
        try await engine.create(
            PackagingRequest(
                sources: [source],
                destinationURL: archive,
                format: .sevenZip,
                password: "中文密码123"
            )
        )

        let contents = try await engine.list(
            archiveURL: archive,
            password: "中文密码123"
        )
        try require(contents.isEncrypted, "7Z 头部加密未识别")

        do {
            _ = try await engine.list(archiveURL: archive, password: "错误密码")
            throw RoundFailure.failed("7Z 错误密码未被拒绝")
        } catch ArchiveError.wrongPassword {
            // Expected.
        }

        let output = root.appendingPathComponent("output", isDirectory: true)
        try await engine.extract(
            ExtractionRequest(
                archiveURL: archive,
                destinationURL: output,
                password: "中文密码123"
            )
        )
        try expectFile(output.appendingPathComponent("密文.txt"), content: "加密七压\n")
    }

    static func testNestedArchive() async throws {
        let root = try makeRoot("nested")
        defer { try? FileManager.default.removeItem(at: root) }

        let innerSource = root.appendingPathComponent("inner/data.txt")
        try write("inside\n", to: innerSource)
        let inner = root.appendingPathComponent("inner.7z")
        let engine = ArchiveEngine()
        try await engine.create(
            PackagingRequest(
                sources: [root.appendingPathComponent("inner")],
                destinationURL: inner,
                format: .sevenZip
            )
        )
        let outer = root.appendingPathComponent("outer.zip")
        try runTool(
            "/usr/bin/zip",
            ["-q", outer.path, inner.lastPathComponent],
            workingDirectory: root
        )

        let outerContents = try await engine.list(archiveURL: outer)
        guard let nestedEntry = outerContents.entries.first(where: { $0.name == "inner.7z" }) else {
            throw RoundFailure.failed("外层包未列出嵌套 7Z")
        }
        let nestedDir = root.appendingPathComponent("nested-output", isDirectory: true)
        try await engine.extract(
            ExtractionRequest(
                archiveURL: outer,
                destinationURL: nestedDir,
                selectedPaths: [nestedEntry.path]
            )
        )
        let nestedURL = nestedDir.appendingPathComponent(nestedEntry.path)
        let nestedContents = try await engine.list(archiveURL: nestedURL)
        try require(nestedContents.entries.contains { $0.name == "data.txt" }, "嵌套包内容读取失败")
    }

    static func testSpecialCharacters() async throws {
        let root = try makeRoot("special")
        defer { try? FileManager.default.removeItem(at: root) }

        let namesAndContent = [
            "空格 文件.txt": "space\n",
            "emoji-😀.txt": "emoji\n",
            "hash#100%.txt": "hash\n",
            "brackets[1].txt": "brackets\n",
            "amp&quote'.txt": "quote\n"
        ]
        let source = root.appendingPathComponent("source", isDirectory: true)
        for (name, content) in namesAndContent {
            try write(content, to: source.appendingPathComponent(name))
        }
        let archive = root.appendingPathComponent("special.zip")
        try runTool("/usr/bin/zip", ["-qr", archive.path, "."], workingDirectory: source)

        let engine = ArchiveEngine()
        let contents = try await engine.list(archiveURL: archive)
        for name in namesAndContent.keys {
            try require(contents.entries.contains { $0.name == name }, "未列出特殊文件名：\(name)")
        }

        let output = root.appendingPathComponent("selected", isDirectory: true)
        try await engine.extract(
            ExtractionRequest(
                archiveURL: archive,
                destinationURL: output,
                selectedPaths: Array(namesAndContent.keys)
            )
        )
        for (name, content) in namesAndContent {
            try expectFile(output.appendingPathComponent(name), content: content)
        }
    }

    static func testMultiVolume() async throws {
        let root = try makeRoot("multivolume")
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("volume.txt")
        try write(String(repeating: "multivolume-data\n", count: 30_000), to: source)
        let baseArchive = root.appendingPathComponent("split.7z")
        let firstVolume = URL(fileURLWithPath: baseArchive.path + ".001")
        try runTool(
            "/opt/homebrew/bin/7zz",
            [
                "a", "-t7z", "-mx=0", "-v256k",
                baseArchive.path,
                source.path
            ]
        )
        let engine = ArchiveEngine()
        let contents = try await engine.list(archiveURL: firstVolume)
        try require(contents.entries.contains { $0.name == "volume.txt" }, "分卷列表缺少文件")
        let output = root.appendingPathComponent("output", isDirectory: true)
        try await engine.extract(
            ExtractionRequest(archiveURL: firstVolume, destinationURL: output)
        )
        try require(
            FileManager.default.fileExists(atPath: output.appendingPathComponent("volume.txt").path),
            "分卷解压失败"
        )
    }

    static func testDamageAndPathSafety() async throws {
        let root = try makeRoot("damage")
        defer { try? FileManager.default.removeItem(at: root) }

        let engine = ArchiveEngine()
        let offlineRAR = ProcessInfo.processInfo.environment["ONEZIP_OFFLINE_RAR"] == "1"
        let rar4 = root.appendingPathComponent("RAR4.rar")
        if offlineRAR {
            print("SKIP network RAR4/RAR5 fixtures (ONEZIP_OFFLINE_RAR=1)")
        } else {
            try downloadUU(
                "https://raw.githubusercontent.com/libarchive/libarchive/master/libarchive/test/test_read_format_rar.rar.uu",
                to: rar4
            )
            let rar4Contents = try await engine.list(archiveURL: rar4)
            try require(rar4Contents.entries.contains { $0.name == "test.txt" }, "RAR4 列表失败")
            let rar4Output = root.appendingPathComponent("rar4", isDirectory: true)
            try await engine.extract(
                ExtractionRequest(archiveURL: rar4, destinationURL: rar4Output)
            )
            try expectFile(
                rar4Output.appendingPathComponent("test.txt"),
                content: "test text document\r\n"
            )

            let rar5 = root.appendingPathComponent("RAR5.rar")
            try downloadUU(
                "https://raw.githubusercontent.com/libarchive/libarchive/master/libarchive/test/test_read_format_rar5_compressed.rar.uu",
                to: rar5
            )
            let rar5Contents = try await engine.list(archiveURL: rar5)
            try require(rar5Contents.entries.contains { $0.name == "test.bin" }, "RAR5 列表失败")
            let rar5Output = root.appendingPathComponent("rar5", isDirectory: true)
            try await engine.extract(
                ExtractionRequest(archiveURL: rar5, destinationURL: rar5Output)
            )
            let rar5File = rar5Output.appendingPathComponent("test.bin")
            let rar5Data = try Data(contentsOf: rar5File)
            try require(rar5Data.count == 1200, "RAR5 后备解压内容不完整")
        }

        let broken = root.appendingPathComponent("broken.zip")
        try Data(repeating: 0x7A, count: 4096).write(to: broken)
        do {
            _ = try await engine.list(archiveURL: broken)
            throw RoundFailure.failed("损坏包未被拒绝")
        } catch ArchiveError.unsupportedFormat {
            // Expected.
        } catch ArchiveError.failed {
            // Also acceptable when 7zz reports a generic archive error.
        }

        let corruptSource = root.appendingPathComponent("corrupt-source.txt")
        try write(String(repeating: "CRC data\n", count: 4096), to: corruptSource)
        let corruptArchive = root.appendingPathComponent("corrupt.zip")
        try runTool(
            "/usr/bin/zip",
            ["-q", corruptArchive.path, corruptSource.lastPathComponent],
            workingDirectory: root
        )
        var corruptData = try Data(contentsOf: corruptArchive)
        if corruptData.count > 80 {
            corruptData[corruptData.count / 2] ^= 0xFF
            try corruptData.write(to: corruptArchive)
            do {
                try await engine.testArchive(corruptArchive)
                throw RoundFailure.failed("CRC 损坏的压缩包未被识别")
            } catch ArchiveError.archiveCorrupted {
                // Expected.
            }
        }

        try require(ArchivePathValidator.isSafe("目录/正常文件.txt"), "普通路径被误判")
        try require(!ArchivePathValidator.isSafe("../逃逸.txt"), "目录穿越路径未拦截")
        try require(!ArchivePathValidator.isSafe("..\\逃逸.txt"), "反斜杠目录穿越未拦截")
        try require(!ArchivePathValidator.isSafe("/absolute/file"), "绝对路径未拦截")
        try require(!ArchivePathValidator.isSafe("C:/windows/file"), "Windows 绝对路径未拦截")
    }

    static func downloadUU(_ url: String, to destination: URL) throws {
        let encoded = destination.appendingPathExtension("uu")
        try runTool(
            "/usr/bin/curl",
            ["-L", "--fail", "--silent", "--show-error", "-o", encoded.path, url]
        )
        try runTool(
            "/usr/bin/uudecode",
            ["-o", destination.path, encoded.path]
        )
    }

    static func testProgressAndConflicts() async throws {
        let root = try makeRoot("progress")
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("large.bin")
        let fileHandle = FileManager.default.createFile(atPath: source.path, contents: nil)
        try require(fileHandle, "无法创建测试大文件")
        let handle = try FileHandle(forWritingTo: source)
        let block = Data(count: 1024 * 1024)
        for _ in 0..<64 {
            try handle.write(contentsOf: block)
        }
        try handle.close()

        let archive = root.appendingPathComponent("large.zip")
        let engine = ArchiveEngine()
        let createRecorder = ProgressRecorder()
        try await engine.create(
            PackagingRequest(
                sources: [source],
                destinationURL: archive,
                format: .zip
            ),
            progress: { value, _ in
                createRecorder.record(value)
            }
        )

        let createValues = createRecorder.snapshot()
        try require(!createValues.isEmpty, "创建压缩包时未收到进度回调")
        try require(
            createValues.contains { $0 > 0 },
            "创建压缩包进度始终为 0，回调值：\(createValues)"
        )

        let extractRecorder = ProgressRecorder()
        let output = root.appendingPathComponent("output", isDirectory: true)
        try await engine.extract(
            ExtractionRequest(archiveURL: archive, destinationURL: output),
            progress: { value, _ in
                extractRecorder.record(value)
            }
        )
        try require(!extractRecorder.snapshot().isEmpty, "解压时未收到进度回调")
        try require(
            FileManager.default.fileExists(atPath: output.appendingPathComponent("large.bin").path),
            "大文件解压失败"
        )

        let preferred = root.appendingPathComponent("collision.zip")
        try Data("occupied".utf8).write(to: preferred)
        let unique = OutputPathResolver.uniqueArchiveURL(preferredURL: preferred)
        try require(unique.lastPathComponent == "collision 2.zip", "冲突文件名未递增")
    }

    static func testWindowsPackaging() async throws {
        let root = try makeRoot("windows-packaging")
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("windows-source", isDirectory: true)
        try write("question\n", to: source.appendingPathComponent("bad:name?.txt"))
        try write("reserved\n", to: source.appendingPathComponent("CON.txt"))
        try write("collision\n", to: source.appendingPathComponent("a:b.txt"))
        try write("collision\n", to: source.appendingPathComponent("a?b.txt"))
        try write("metadata\n", to: source.appendingPathComponent(".DS_Store"))

        let archive = root.appendingPathComponent("windows.zip")
        let engine = ArchiveEngine()
        try await engine.create(
            PackagingRequest(
                sources: [source.appendingPathComponent("bad:name?.txt")],
                destinationURL: root.appendingPathComponent("single.zip"),
                format: .zip,
                windowsFriendlyNames: true
            )
        )
        let single = try await engine.list(
            archiveURL: root.appendingPathComponent("single.zip")
        )
        try require(single.entries.contains { $0.name == "bad_name_.txt" }, "Windows 文件名未修复")

        try await engine.create(
            PackagingRequest(
                sources: [source],
                destinationURL: archive,
                format: .zip,
                filterAuxiliaryFiles: true,
                windowsFriendlyNames: true
            )
        )
        let contents = try await engine.list(archiveURL: archive)
        let names = Set(contents.entries.map(\.name))
        try require(!names.contains(".DS_Store"), "辅助文件未被过滤")
        try require(names.contains("CON.txt") == false, "Windows 保留名未修复")
        try require(names.contains("_CON.txt"), "Windows 保留名修复错误")
        try require(names.contains("a_b.txt") && names.contains("a_b 2.txt"), "名称冲突未修复")
    }

    static func testSplitAndCompression() async throws {
        let root = try makeRoot("split-compression")
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("payload.txt")
        try write(String(repeating: "compressible-data\n", count: 30_000), to: source)
        let engine = ArchiveEngine()

        let stored = root.appendingPathComponent("stored.zip")
        let maximum = root.appendingPathComponent("maximum.zip")
        try await engine.create(
            PackagingRequest(
                sources: [source],
                destinationURL: stored,
                format: .zip,
                compressionLevel: .store
            )
        )
        try await engine.create(
            PackagingRequest(
                sources: [source],
                destinationURL: maximum,
                format: .zip,
                compressionLevel: .maximum
            )
        )
        let storedSize = try FileManager.default.attributesOfItem(atPath: stored.path)[.size] as? Int64
        let maximumSize = try FileManager.default.attributesOfItem(atPath: maximum.path)[.size] as? Int64
        try require(
            (maximumSize ?? .max) < (storedSize ?? 0),
            "最大压缩强度没有减小体积"
        )

        let splitBase = root.appendingPathComponent("engine-split.7z")
        try await engine.create(
            PackagingRequest(
                sources: [source],
                destinationURL: splitBase,
                format: .sevenZip,
                compressionLevel: .store,
                splitVolumeSize: 64 * 1024
            )
        )
        let firstVolume = URL(fileURLWithPath: splitBase.path + ".001")
        try require(FileManager.default.fileExists(atPath: firstVolume.path), "分卷未创建")
        let contents = try await engine.list(archiveURL: firstVolume)
        try require(contents.entries.contains { $0.name == "payload.txt" }, "分卷列表失败")
    }

    static func testArchiveEditing() async throws {
        let root = try makeRoot("editing")
        defer { try? FileManager.default.removeItem(at: root) }

        let a = root.appendingPathComponent("a.txt")
        let b = root.appendingPathComponent("b.txt")
        let c = root.appendingPathComponent("c.txt")
        let d = root.appendingPathComponent("d.txt")
        let e = root.appendingPathComponent("e.txt")
        let folder = root.appendingPathComponent("资料", isDirectory: true)
        try write("a\n", to: a)
        try write("b\n", to: b)
        try write("c\n", to: c)
        try write("d\n", to: d)
        try write("e\n", to: e)
        try write("folder\n", to: folder.appendingPathComponent("内部/说明.txt"))

        let archive = root.appendingPathComponent("editable.zip")
        let engine = ArchiveEngine()
        try await engine.create(
            PackagingRequest(
                sources: [a, b],
                destinationURL: archive,
                format: .zip
            )
        )
        try await engine.addFiles(to: archive, files: [c])
        try await engine.addFiles(
            to: archive,
            files: [d],
            destinationPath: "文档",
            destinationNames: ["指南.txt"]
        )
        try await engine.addFiles(
            to: archive,
            files: [folder, e],
            destinationPath: "文档"
        )
        try await engine.createDirectory(
            in: archive,
            path: "文档/空目录"
        )
        try await engine.copyEntries(
            in: archive,
            paths: ["c.txt"],
            destinationPath: "文档",
            destinationNames: ["副本.txt"]
        )
        try await engine.moveEntries(
            in: archive,
            paths: ["文档/e.txt"],
            destinationPath: "移动",
            destinationNames: ["e.txt"]
        )
        try await engine.renameEntry(in: archive, from: "c.txt", to: "renamed.txt")
        try await engine.removeEntries(from: archive, paths: ["a.txt"])
        try await engine.batchRename(
            in: archive,
            renames: [
                ArchiveRename(fromPath: "b.txt", toPath: "B.txt"),
                ArchiveRename(fromPath: "文档/指南.txt", toPath: "文档/手册.txt")
            ]
        )
        try await engine.testArchive(archive)

        let contents = try await engine.list(archiveURL: archive)
        let names = Set(contents.entries.map(\.name))
        let paths = Set(contents.entries.map(\.path))
        try require(!names.contains("a.txt"), "删除归档条目失败")
        try require(!names.contains("c.txt"), "重命名前条目仍存在")
        try require(paths.contains("B.txt"), "批量重命名失败")
        try require(names.contains("renamed.txt"), "重命名归档条目失败")
        try require(
            paths.contains("文档/手册.txt"),
            "添加到子目录或自定义名称失败：\(paths.sorted())"
        )
        try require(
            paths.contains("移动/e.txt"),
            "移动文件失败：\(paths.sorted())"
        )
        try require(
            paths.contains("文档/资料/内部/说明.txt"),
            "添加文件夹时未保留内部结构"
        )
        try require(paths.contains("文档/空目录"), "新建空文件夹失败")
        try require(paths.contains("文档/副本.txt"), "内部复制文件失败")
        try require(!paths.contains("文档/e.txt"), "移动后原文件仍存在")
        try testBatchRenamePlanner()
    }

    static func testBatchRenamePlanner() throws {
        let entries = [
            ArchiveEntry(
                path: "a.txt",
                isDirectory: false,
                size: 1,
                modified: nil,
                isEncrypted: false
            ),
            ArchiveEntry(
                path: "b.txt",
                isDirectory: false,
                size: 1,
                modified: nil,
                isEncrypted: false
            )
        ]
        let renamed = BatchRenamePlanner.makePlan(
            entries: entries,
            selectedPaths: ["a.txt"],
            rule: BatchRenameRule(
                mode: .format,
                nameFormat: .nameAndIndex,
                customFormat: "B",
                startNumber: 3
            )
        )
        try require(renamed.isValid, "批量重命名计划无效")
        try require(
            renamed.items.first?.newPath == "B 3.txt",
            "访达式格式批量重命名规则或序号错误"
        )

        let replaced = BatchRenamePlanner.makePlan(
            entries: entries,
            selectedPaths: ["a.txt"],
            rule: BatchRenameRule(mode: .replace, findText: "a", replacementText: "b")
        )
        try require(
            !replaced.isValid,
            "批量重命名未检测与未选中项重名"
        )
        let added = BatchRenamePlanner.makePlan(
            entries: entries,
            selectedPaths: ["a.txt"],
            rule: BatchRenameRule(mode: .add, addedText: "pre-", addPosition: .before)
        )
        try require(added.items.first?.newPath == "pre-a.txt", "添加文本未在扩展名前添加")

        let conflicting = BatchRenamePlanner.makePlan(
            entries: entries,
            selectedPaths: ["a.txt"],
            rule: BatchRenameRule(mode: .replace, findText: "a", replacementText: "b")
        )
        try require(!conflicting.isValid, "批量重命名未检测重复路径")
    }

    static func testSingleFileStreams() async throws {
        let root = try makeRoot("streams")
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("stream.txt")
        try write("single stream data\n", to: source)
        let engine = ArchiveEngine()
        let formats: [(String, String)] = [
            ("gz", "gzip"),
            ("bz2", "bzip2"),
            ("xz", "xz")
        ]
        for (fileExtension, format) in formats {
            let archive = root.appendingPathComponent("stream.\(fileExtension)")
            try runTool(
                "/opt/homebrew/bin/7zz",
                ["a", "-t\(format)", archive.path, source.path]
            )
            let contents = try await engine.list(archiveURL: archive)
            let expectedName = format == "gzip" ? "stream.txt" : "stream"
            try require(contents.entries.contains { $0.name == expectedName }, "\(format) 列表失败")
            let output = root.appendingPathComponent("out-\(fileExtension)", isDirectory: true)
            try await engine.extract(
                ExtractionRequest(archiveURL: archive, destinationURL: output)
            )
            try expectFile(
                output.appendingPathComponent(expectedName),
                content: "single stream data\n"
            )
        }
    }

    static func testEmptyAndLeadingDash() async throws {
        let root = try makeRoot("empty-leading")
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("source", isDirectory: true)
        let emptyFile = source.appendingPathComponent("empty.txt")
        try write("", to: emptyFile)
        try write("dash\n", to: source.appendingPathComponent("-leading.txt"))
        try FileManager.default.createDirectory(
            at: source.appendingPathComponent("空目录"),
            withIntermediateDirectories: true
        )

        let archive = root.appendingPathComponent("edge.zip")
        let engine = ArchiveEngine()
        try await engine.create(
            PackagingRequest(
                sources: [
                    emptyFile,
                    source.appendingPathComponent("-leading.txt"),
                    source.appendingPathComponent("空目录")
                ],
                destinationURL: archive,
                format: .zip
            )
        )
        let contents = try await engine.list(archiveURL: archive)
        let names = Set(contents.entries.map(\.name))
        try require(names.contains("empty.txt"), "空文件丢失")
        try require(names.contains("-leading.txt"), "前导连字符文件丢失")
        try require(names.contains("空目录"), "空目录丢失")

        let editableTar = root.appendingPathComponent("editable.tar")
        try runTool(
            "/usr/bin/tar",
            [
                "-cf", editableTar.path, "-C",
                source.deletingLastPathComponent().path,
                source.lastPathComponent
            ]
        )
        try await engine.renameEntry(
            in: editableTar,
            from: "source/empty.txt",
            to: "source/tar-renamed.txt"
        )
        try await engine.testArchive(editableTar)
        let tarEntries = try await engine.list(archiveURL: editableTar)
        try require(
            tarEntries.entries.contains { $0.path == "source/tar-renamed.txt" },
            "TAR 重命名失败"
        )

        let output = root.appendingPathComponent("output", isDirectory: true)
        try await engine.extract(
            ExtractionRequest(archiveURL: archive, destinationURL: output)
        )
        try expectFile(output.appendingPathComponent("-leading.txt"), content: "dash\n")
        let emptyData = try Data(contentsOf: output.appendingPathComponent("empty.txt"))
        try require(
            emptyData.isEmpty,
            "空文件解压后不为空"
        )
    }

    static func testSpecialPassword() async throws {
        let root = try makeRoot("special-password")
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("secret.txt")
        try write("special password\n", to: source)
        let password = "空 格$'\"\\密码123"
        let archive = root.appendingPathComponent("special.7z")
        let engine = ArchiveEngine()
        try await engine.create(
            PackagingRequest(
                sources: [source],
                destinationURL: archive,
                format: .sevenZip,
                password: password
            )
        )
        let contents = try await engine.list(archiveURL: archive, password: password)
        try require(contents.entries.contains { $0.name == "secret.txt" }, "特殊密码列表失败")
        let output = root.appendingPathComponent("output", isDirectory: true)
        try await engine.extract(
            ExtractionRequest(
                archiveURL: archive,
                destinationURL: output,
                password: password
            )
        )
        try expectFile(output.appendingPathComponent("secret.txt"), content: "special password\n")
    }

    static func testDeepNesting() async throws {
        let root = try makeRoot("deep")
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("source.txt")
        try write("deep\n", to: source)
        let engine = ArchiveEngine()
        var current = root.appendingPathComponent("level0.7z")
        try await engine.create(
            PackagingRequest(
                sources: [source],
                destinationURL: current,
                format: .sevenZip
            )
        )

        for index in 1...4 {
            let parent = root.appendingPathComponent("parent-\(index).zip")
            try runTool(
                "/usr/bin/zip",
                ["-q", parent.path, current.lastPathComponent],
                workingDirectory: root
            )
            current = parent
        }

        var currentArchive = current
        var extractedNestedDirectory: URL?
        for level in 0..<4 {
            let contents = try await engine.list(archiveURL: currentArchive)
            guard let nested = contents.entries.first(where: \.isNestedArchive) else {
                throw RoundFailure.failed("第 \(level) 层没有嵌套压缩包")
            }
            let output = root.appendingPathComponent("nested-\(level)", isDirectory: true)
            try await engine.extract(
                ExtractionRequest(
                    archiveURL: currentArchive,
                    destinationURL: output,
                    selectedPaths: [nested.path]
                )
            )
            currentArchive = output.appendingPathComponent(nested.path)
            extractedNestedDirectory = output
        }
        let final = try await engine.list(archiveURL: currentArchive)
        try require(final.entries.contains { $0.name == "source.txt" }, "深层嵌套内容丢失")
        try require(extractedNestedDirectory != nil, "嵌套提取目录缺失")
    }

    static func testMaliciousArchives() async throws {
        let root = try makeRoot("malicious")
        defer { try? FileManager.default.removeItem(at: root) }

        let malicious = root.appendingPathComponent("malicious.zip")
        let script = """
        import zipfile
        with zipfile.ZipFile(r'\(malicious.path)', 'w') as archive:
            archive.writestr('../escape.txt', 'bad')
            archive.writestr('safe.txt', 'safe')
        """
        try runTool("/usr/bin/python3", ["-c", script])
        do {
            _ = try await ArchiveEngine().list(archiveURL: malicious)
            throw RoundFailure.failed("恶意路径归档未被阻止")
        } catch ArchiveError.failed {
            // Expected.
        }

        try require(!ArchivePathValidator.isSafe("bad\nname.txt"), "换行控制字符未阻止")
        try require(!ArchivePathValidator.isSafe("bad\u{7F}name.txt"), "DEL 控制字符未阻止")

        let source = root.appendingPathComponent("symlink-source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let outside = root.appendingPathComponent("outside.txt")
        try write("outside\n", to: outside)
        try FileManager.default.createSymbolicLink(
            at: source.appendingPathComponent("link-out"),
            withDestinationURL: outside
        )
        let symlinkArchive = root.appendingPathComponent("symlink.tar")
        try runTool(
            "/usr/bin/tar",
            ["-cf", symlinkArchive.path, "-C", source.path, "link-out"]
        )
        let symlinkContents = try await ArchiveEngine().list(
            archiveURL: symlinkArchive
        )
        let linkEntry = try requireValue(
            symlinkContents.entries.first(where: { $0.isSymbolicLink }),
            "符号链接元数据未识别"
        )
        try require(linkEntry.linkTarget != nil, "符号链接目标未识别")
        let output = root.appendingPathComponent("symlink-output", isDirectory: true)
        try await ArchiveEngine().extract(
            ExtractionRequest(archiveURL: symlinkArchive, destinationURL: output)
        )
        let outsideContent = try String(contentsOf: outside, encoding: .utf8)
        try require(outsideContent == "outside\n", "符号链接改写了目录外文件")
    }

    static func testManyFiles() async throws {
        let root = try makeRoot("many-files")
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("many", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        for index in 0..<2_000 {
            let subdirectory = source.appendingPathComponent(String(format: "%02d", index % 20))
            try FileManager.default.createDirectory(
                at: subdirectory,
                withIntermediateDirectories: true
            )
            try Data("file-\(index)\n".utf8).write(
                to: subdirectory.appendingPathComponent(
                    String(format: "item-%04d.txt", index)
                )
            )
        }

        let archive = root.appendingPathComponent("many.zip")
        let engine = ArchiveEngine()
        try await engine.create(
            PackagingRequest(
                sources: [source],
                destinationURL: archive,
                format: .zip,
                compressionLevel: .fast
            )
        )
        let contents = try await engine.list(archiveURL: archive)
        try require(
            contents.entries.filter { !$0.isDirectory }.count >= 2_000,
            "2000 文件列表不完整"
        )
        let output = root.appendingPathComponent("output", isDirectory: true)
        try await engine.extract(
            ExtractionRequest(archiveURL: archive, destinationURL: output)
        )
        let extractedCount = try FileManager.default
            .subpathsOfDirectory(atPath: output.path)
            .filter { $0.hasSuffix(".txt") }
            .count
        try require(extractedCount == 2_000, "2000 文件解压不完整")
    }

    static func testCancellation() async throws {
        let root = try makeRoot("cancel")
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("large.bin")
        FileManager.default.createFile(atPath: source.path, contents: nil)
        let handle = try FileHandle(forWritingTo: source)
        try handle.truncate(atOffset: 512 * 1024 * 1024)
        try handle.close()

        let archive = root.appendingPathComponent("large.zip")
        try runTool(
            "/opt/homebrew/bin/7zz",
            ["a", "-tzip", "-mx=0", archive.path, source.path]
        )

        let engine = ArchiveEngine()
        let output = root.appendingPathComponent("output", isDirectory: true)
        let task = Task {
            try await engine.extract(
                ExtractionRequest(archiveURL: archive, destinationURL: output)
            )
        }
        try await Task.sleep(nanoseconds: 5_000_000)
        task.cancel()

        do {
            try await task.value
            try require(
                FileManager.default.fileExists(
                    atPath: output.appendingPathComponent("large.bin").path
                ),
                "取消任务既不报错也没有生成结果"
            )
        } catch ArchiveError.cancelled {
            // Expected.
        }

        let concurrentOutput = root.appendingPathComponent("concurrent", isDirectory: true)
        try await engine.extract(
            ExtractionRequest(archiveURL: archive, destinationURL: concurrentOutput)
        )
        try require(
            FileManager.default.fileExists(
                atPath: concurrentOutput.appendingPathComponent("large.bin").path
            ),
            "取消后后续解压失败"
        )
    }
}
