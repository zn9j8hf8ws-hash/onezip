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
        guard !path.hasPrefix("~") else { return false }
        if path.count >= 2, path[path.index(path.startIndex, offsetBy: 1)] == ":" {
            return false
        }

        let components = path
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true)
        return components.allSatisfy { $0 != ".." }
    }
}
