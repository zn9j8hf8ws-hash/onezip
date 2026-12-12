import Foundation

public enum ArchiveEntryParser {
    public static func parse(listing output: String) -> [ArchiveEntry] {
        let blocks = listingBlocks(output)
        return blocks.compactMap { block in
            let fields = dictionary(from: block.joined(separator: "\n"))
            guard let path = fields["Path"], !path.isEmpty else {
                return nil
            }

            let modified = parseDate(fields["Modified"])
            let linkTarget = fields["Symbolic Link"].flatMap {
                $0.isEmpty ? nil : $0
            }
            let attributes = fields["Attributes"] ?? ""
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
                    || fields["Mode"]?.hasPrefix("l") == true,
                linkTarget: linkTarget
            )
        }
    }

    public static func listingEntryCount(_ output: String) -> Int {
        listingBlocks(output).count
    }

    private static func listingBlocks(_ output: String) -> [[Substring]] {
        let normalized = output
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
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

    private static func cleanedLine(_ line: Substring) -> Substring {
        var value = String(line)
        value = value.replacingOccurrences(
            of: #"\x1B\[[0-9;?]*[ -/]*[@-~]"#,
            with: "",
            options: .regularExpression
        )
        value.removeAll {
            $0 == "\u{8}" || $0 == "\u{000C}" || $0 == "\u{0000}"
        }
        let cleaned = value.trimmingCharacters(in: .whitespaces)
        return Substring(cleaned)
    }

    private static func parseDate(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.date(from: String(value.prefix(19)))
    }

    private static func dictionary(from block: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in block.split(separator: "\n", omittingEmptySubsequences: false) {
            guard let separator = line.firstIndex(of: "=") else {
                continue
            }
            let key = line[..<separator].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: separator)...]
                .trimmingCharacters(in: .whitespaces)
            result[key] = value
        }
        return result
    }
}
