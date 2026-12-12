import SwiftUI

enum OneZipTheme {
    static let accent = Color(red: 0.45, green: 0.18, blue: 0.96)
}

private struct OneZipResizingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var oneZipResizing: Bool {
        get { self[OneZipResizingKey.self] }
        set { self[OneZipResizingKey.self] = newValue }
    }
}

enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}
