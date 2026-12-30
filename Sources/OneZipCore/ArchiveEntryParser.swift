import Foundation

public enum ArchiveEntryParser {
    public static func parse(listing output: String) -> [ArchiveEntry] {
        let blocks = listingBlocks(output)
        return blocks.compactMap { parse(fieldLines: $0) }
    }

    /// 解析单个 `7zz l -slt -ba` 条目块（供流式列目录逐块调用）。
    public static func parse(blockLines: [String]) -> ArchiveEntry? {
        parse(fieldLines: blockLines.map { cleanedLine(Substring($0)) })
    }

    private static func parse(fieldLines: [Substring]) -> ArchiveEntry? {
        // 直接按行取字段，不再 join 成整块再 split，省掉每条目两次大分配（10 万条目时相差数秒）。
        var fields: [String: String] = [:]
        fields.reserveCapacity(16)
        for line in fieldLines {
            guard let separator = line.firstIndex(of: "=") else { continue }
            let key = line[..<separator].trimmingCharacters(in: .whitespaces)
            let rawValue = line[line.index(after: separator)...]
            if key == "Path" {
                fields[key] = rawValue.first == " " ? String(rawValue.dropFirst()) : String(rawValue)
            } else {
                fields[key] = rawValue.trimmingCharacters(in: .whitespaces)
            }
        }
        guard let rawPath = fields["Path"], !rawPath.isEmpty else {
            return nil
        }
        // Windows 创建的 ZIP 可能用反斜杠分隔目录，统一归一化为 POSIX 路径。
        let path = rawPath.replacingOccurrences(of: "\\", with: "/")
        let modified = parseDate(fields["Modified"])
        let linkTarget = fields["Symbolic Link"].flatMap {
            $0.isEmpty ? nil : $0
        }
        let attributes = (fields["Attributes"] ?? "")
            .trimmingCharacters(in: .whitespaces)
        let isDirectory = fields["Folder"] == "+"
            || attributes == "D"
            || attributes.hasPrefix("D ")
        return ArchiveEntry(
            path: path,
            isDirectory: isDirectory,
            size: Int64(fields["Size"] ?? "0") ?? 0,
            hasKnownSize: fields["Size"] != nil,
            modified: modified,
            isEncrypted: fields["Encrypted"] == "+",
            isSymbolicLink: linkTarget != nil
                || fields["Mode"]?.hasPrefix("l") == true
                || attributes.hasPrefix("l"),
            linkTarget: linkTarget,
            packedSize: fields["Packed Size"].flatMap { Int64($0) }
        )
    }

    public static func listingEntryCount(_ output: String) -> Int {
        listingBlocks(output).count
    }

    /// 一次遍历同时得到条目与原始块数，避免引擎为了做完整性校验把整份列表再切一遍块。
    public static func parseListing(_ output: String) -> (entries: [ArchiveEntry], blockCount: Int) {
        let blocks = listingBlocks(output)
        return (blocks.compactMap { parse(fieldLines: $0) }, blocks.count)
    }

    private static func listingBlocks(_ output: String) -> [[Substring]] {
        // 7zz 输出在 macOS 上只有 \n，先判断再规整，避免对几十 MB 的整块重复拷贝。
        // 注意：Swift 里 "\r\n" 是单个 Character，用 output.contains("\r") 判断会漏掉纯 CRLF 文本
        // （例如经 expect pty 输出的密码保护压缩包列表），所以这里必须按 Unicode 标量判断。
        let normalized = output.unicodeScalars.contains("\r")
            ? output
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            : output
        var blocks: [[Substring]] = []
        var currentBlock: [Substring] = []
        for line in normalized.split(
            separator: "\n",
            omittingEmptySubsequences: false
        ) {
            let cleaned = cleanedLine(line)
            if cleaned.hasPrefix("Path = ") {
                if !currentBlock.isEmpty {
                    blocks.append(currentBlock)
                }
                currentBlock = [cleaned]
            } else if !currentBlock.isEmpty {
                currentBlock.append(cleaned)
            }
        }
        if !currentBlock.isEmpty {
            blocks.append(currentBlock)
        }
        return blocks
    }

    private static let escapeRegex = try! NSRegularExpression(
        pattern: #"\x1B\[[0-9;?]*[ -/]*[@-~]"#
    )
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()
    private static let dateLock = NSLock()
    private static let fastCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }()

    private static func cleanedLine(_ line: Substring) -> Substring {
        let line = line.hasSuffix("\r") ? line.dropLast() : line
        // 按 UTF-8 字节判断控制字符，比逐 Character 扫描快一个数量级（10 万条目时差近一秒）。
        guard line.utf8.contains(where: { $0 == 0x1B || $0 == 0x08 || $0 == 0x0C || $0 == 0x00 }) else {
            return line
        }
        var value = String(line)
        let range = NSRange(value.startIndex..., in: value)
        value = escapeRegex.stringByReplacingMatches(in: value, range: range, withTemplate: "")
        value.removeAll {
            $0 == "\u{8}" || $0 == "\u{000C}" || $0 == "\u{0000}"
        }
        return Substring(value)
    }

    private static func parseDate(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let bytes = Array(value.utf8.prefix(19))
        if bytes.count == 19,
           bytes[4] == 45, bytes[7] == 45, bytes[10] == 32,
           bytes[13] == 58, bytes[16] == 58 {
            func number(_ range: Range<Int>) -> Int? {
                var result = 0
                for index in range {
                    let byte = bytes[index]
                    guard byte >= 48, byte <= 57 else { return nil }
                    result = result * 10 + Int(byte - 48)
                }
                return result
            }
            if let year = number(0..<4), let month = number(5..<7),
               let day = number(8..<10), let hour = number(11..<13),
               let minute = number(14..<16), let second = number(17..<19) {
                var components = DateComponents()
                components.year = year
                components.month = month
                components.day = day
                components.hour = hour
                components.minute = minute
                components.second = second
                if let date = fastCalendar.date(from: components) {
                    return date
                }
            }
        }
        dateLock.lock()
        defer { dateLock.unlock() }
        return dateFormatter.date(from: String(value.prefix(19)))
    }

}
