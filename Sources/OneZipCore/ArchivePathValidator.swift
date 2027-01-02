import Foundation

public enum ArchivePathValidator {
    public static func normalized(_ path: String) -> String {
        path
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    public static func isSafe(_ path: String) -> Bool {
        guard !path.isEmpty, !path.contains("\0") else { return false }
        guard !path.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0)
                && !ArchiveNameSanitizer.isBidiControl($0)
        }) else {
            return false
        }
        guard !path.hasPrefix("/"), !path.hasPrefix("\\") else { return false }
        if path.count >= 2, path[path.index(path.startIndex, offsetBy: 1)] == ":" {
            let afterColon = path.index(path.startIndex, offsetBy: 2)
            // 只拦截 Windows 盘符形式（C:、C:\x、C:/x）；a:b.txt 这类普通冒号文件名在 APFS 合法。
            if afterColon == path.endIndex || path[afterColon] == "/" || path[afterColon] == "\\" {
                return false
            }
        }

        let components = path
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true)
        return components.allSatisfy { $0 != ".." }
    }

    /// 与 macOS 默认 APFS（大小写不敏感、变音符敏感、规范等价不敏感）一致的文件名折叠键。
    public static func collisionKey(_ path: String) -> String {
        path
            .folding(options: [.caseInsensitive], locale: nil)
            .precomposedStringWithCanonicalMapping
    }
}
