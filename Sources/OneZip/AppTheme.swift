import AppKit
import SwiftUI

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }
}

enum ThemeAccent: String, CaseIterable, Identifiable {
    // 原始值沿用旧设置，升级后用户已选的主题色不会丢失。
    case daiPurple = "daiPurple"
    case lavender = "purple"
    case pomegranate = "pink"
    case indigo = "blue"
    case emerald = "green"
    case gamboge = "orange"
    case rouge = "rouge"
    case mistyTeal = "teal"
    case nightPurple = "nightPurple"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .daiPurple: return "黛紫"
        case .lavender: return "薰衣草紫"
        case .pomegranate: return "石榴裙"
        case .indigo: return "青黛"
        case .emerald: return "翠青"
        case .gamboge: return "鸦黄"
        case .rouge: return "胭脂"
        case .mistyTeal: return "烟雨青"
        case .nightPurple: return "凝夜紫"
        }
    }

    var baseHex: UInt32 {
        switch self {
        case .daiPurple: return 0x574266
        case .lavender: return 0xB57EDC
        case .pomegranate: return 0xE63946
        case .indigo: return 0x1A3A5F
        case .emerald: return 0x2AAE6F
        case .gamboge: return 0xE6C24D
        case .rouge: return 0x9D2933
        case .mistyTeal: return 0x6A8D8C
        case .nightPurple: return 0x422256
        }
    }

    var hexString: String { String(format: "#%06X", baseHex) }
    var swatchColor: Color { Color(hex: baseHex) }
}

struct ThemePalette {
    let baseNSColor: NSColor
    let accent: Color
    let accentText: Color
    let inspectorTint: Color
    let previewTint: Color
    let previewSelectedBackground: Color
    let previewSelectedText: Color
    let gradientStart: Color
    let gradientEnd: Color
    let selectionFill: Color

    init(accent: ThemeAccent) {
        let base = Self.color(accent.baseHex)
        let white = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        let black = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        let darkWindow = Self.color(0x1E1E21)

        baseNSColor = base
        self.accent = Color(nsColor: base)
        accentText = Color(nsColor: Self.adaptive(
            light: base,
            dark: Self.mix(base, white, 0.50)
        ))
        inspectorTint = Color(nsColor: Self.adaptive(
            light: Self.mix(base, white, 0.92),
            dark: Self.mix(darkWindow, base, 0.10)
        ))
        previewTint = Color(nsColor: Self.adaptive(
            light: Self.mix(base, white, 0.90),
            dark: Self.mix(darkWindow, base, 0.16)
        ))
        previewSelectedBackground = Color(nsColor: Self.adaptive(
            light: Self.mix(base, white, 0.925),
            dark: Self.mix(darkWindow, base, 0.16)
        ))
        previewSelectedText = Color(nsColor: Self.adaptive(
            light: Self.mix(base, black, 0.12),
            dark: Self.mix(base, white, 0.52)
        ))
        gradientStart = Color(nsColor: Self.mix(base, white, 0.20))
        gradientEnd = Color(nsColor: Self.mix(base, black, 0.08))
        selectionFill = Color(nsColor: Self.adaptive(
            light: base.withAlphaComponent(0.12),
            dark: base.withAlphaComponent(0.22)
        ))
    }

    private static func color(_ hex: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }

    private static func mix(_ a: NSColor, _ b: NSColor, _ t: CGFloat) -> NSColor {
        let ca = a.usingColorSpace(.sRGB) ?? a
        let cb = b.usingColorSpace(.sRGB) ?? b
        return NSColor(
            srgbRed: ca.redComponent + (cb.redComponent - ca.redComponent) * t,
            green: ca.greenComponent + (cb.greenComponent - ca.greenComponent) * t,
            blue: ca.blueComponent + (cb.blueComponent - ca.blueComponent) * t,
            alpha: 1
        )
    }

    private static func adaptive(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }
}

final class ThemeAccentStore: ObservableObject {
    static let shared = ThemeAccentStore()
    static let defaultsKey = "themeAccent"

    @Published var choice: ThemeAccent {
        didSet {
            guard choice != oldValue else { return }
            palette = ThemePalette(accent: choice)
            UserDefaults.standard.set(choice.rawValue, forKey: Self.defaultsKey)
            DispatchQueue.main.async {
                for window in NSApp.windows {
                    guard let contentView = window.contentView else { continue }
                    Self.refresh(view: contentView)
                }
            }
        }
    }

    private(set) var palette: ThemePalette

    private init() {
        let initial = ThemeAccent(
            rawValue: UserDefaults.standard.string(forKey: Self.defaultsKey) ?? ""
        ) ?? .lavender
        choice = initial
        palette = ThemePalette(accent: initial)
    }

    func select(_ accent: ThemeAccent) {
        choice = accent
    }

    func resetToDefault() {
        choice = .lavender
    }

    private static func refresh(view: NSView) {
        view.needsDisplay = true
        if let collection = view as? NSCollectionView {
            collection.reloadData()
        }
        for subview in view.subviews {
            refresh(view: subview)
        }
    }
}

enum OneZipTheme {
    static var accent: Color { ThemeAccentStore.shared.palette.accent }
    static var accentText: Color { ThemeAccentStore.shared.palette.accentText }
    static var inspectorTint: Color { ThemeAccentStore.shared.palette.inspectorTint }
    static var previewTint: Color { ThemeAccentStore.shared.palette.previewTint }
    static var previewSelectedBackground: Color {
        ThemeAccentStore.shared.palette.previewSelectedBackground
    }
    static var previewSelectedText: Color {
        ThemeAccentStore.shared.palette.previewSelectedText
    }
    static var welcomeDropBackground: Color { inspectorTint }
    static var welcomeGradientStart: Color { ThemeAccentStore.shared.palette.gradientStart }
    static var welcomeGradientEnd: Color { ThemeAccentStore.shared.palette.gradientEnd }
    static var nsAccent: NSColor { ThemeAccentStore.shared.palette.baseNSColor }
    static var selectionFill: Color { ThemeAccentStore.shared.palette.selectionFill }
    static let folderTint = Color(hex: 0x5B9CF2)

    static let windowBackground = adaptiveColor(light: 0xFFFFFF, dark: 0x1E1E21)
    static let textPrimary = adaptiveColor(light: 0x1D1D1F, dark: 0xF2F2F7)
    static let textSecondary = adaptiveColor(light: 0x66666B, dark: 0xA1A1A8)
    static let textMuted = adaptiveColor(light: 0x55555A, dark: 0xA1A1A8)
    static let pathBorder = adaptiveColor(light: 0xE9E9ED, dark: 0x45454B)
    static let controlBorder = adaptiveColor(light: 0xE6E6EA, dark: 0x45454B)
    static let windowDivider = adaptiveColor(light: 0xE5E5E9, dark: 0x38383D)
    static let selectedIconTint = adaptiveColor(light: 0xEFEFF2, dark: 0x38383D)
    static let breadcrumbPill = adaptiveColor(light: 0xF2F2F5, dark: 0x38383D)
    static let infoDivider = adaptiveColor(light: 0xEEEEF1, dark: 0x38383D)
    static let editableText = adaptiveColor(light: 0x1C7A34, dark: 0x6FDC8C)
    static let editableBackground = adaptiveColor(light: 0xE6F6E9, dark: 0x1F3A27)
    static let readOnlyText = adaptiveColor(light: 0x9A5B00, dark: 0xFFCE7A)
    static let readOnlyBackground = adaptiveColor(light: 0xFFF3DF, dark: 0x3A2E1B)
    static let disabledText = adaptiveColor(light: 0x8E8E93, dark: 0x85858C)
    static let disabledNavigation = adaptiveColor(light: 0xB8B8BE, dark: 0x5C5C63)
    static let disabledBackground = adaptiveColor(light: 0xF5F5F7, dark: 0x2A2A2E)
    static let secondaryButtonBackground = adaptiveColor(light: 0xFFFFFF, dark: 0x2C2C30)
    static let welcomeSubtitle = adaptiveColor(light: 0x6E6E73, dark: 0xA1A1A8)
    static let welcomeFormats = adaptiveColor(light: 0x76767B, dark: 0x85858C)

    static let pageGradient = LinearGradient(
        colors: [
            adaptive(
                light: NSColor(calibratedRed: 0.925, green: 0.910, blue: 0.985, alpha: 1),
                dark: NSColor(calibratedRed: 0.105, green: 0.095, blue: 0.145, alpha: 1)
            ),
            adaptive(
                light: NSColor(calibratedRed: 0.985, green: 0.945, blue: 0.965, alpha: 1),
                dark: NSColor(calibratedRed: 0.125, green: 0.105, blue: 0.130, alpha: 1)
            ),
            adaptive(
                light: NSColor(calibratedRed: 0.940, green: 0.925, blue: 0.985, alpha: 1),
                dark: NSColor(calibratedRed: 0.105, green: 0.095, blue: 0.145, alpha: 1)
            )
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let cardBackground = adaptiveColor(light: 0xFFFFFF, dark: 0x1E1E21)
    static var inspectorBackground: Color { inspectorTint }
    static var inspectorHeader: Color { previewTint }
    static let fieldBackground = adaptiveColor(light: 0xFFFFFF, dark: 0x2A2A2E)
    static let chipBackground = adaptiveColor(light: 0xF5F5F7, dark: 0x2A2A2E)
    static let hairline = adaptiveColor(light: 0xE5E5E9, dark: 0x38383D)
    static let cardBorder = adaptiveColor(light: 0xE6E6EA, dark: 0x45454B)
    static let hoverFill = Color(
        nsColor: adaptiveNSColor(
            light: NSColor(calibratedWhite: 0.0, alpha: 0.045),
            dark: NSColor(calibratedWhite: 1.0, alpha: 0.06)
        )
    )

    static let nsTextPrimary = adaptiveNSColorValue(light: 0x1D1D1F, dark: 0xF2F2F7)
    static let nsSelectedIconTint = adaptiveNSColorValue(light: 0xEFEFF2, dark: 0x38383D)
    static let nsWindowBackground = adaptiveNSColorValue(light: 0xFFFFFF, dark: 0x1E1E21)

    static func adaptiveColor(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: adaptiveNSColorValue(light: light, dark: dark))
    }

    static func adaptiveNSColorValue(light: UInt32, dark: UInt32) -> NSColor {
        adaptiveNSColor(
            light: NSColor(srgbRed: CGFloat((light >> 16) & 0xFF) / 255,
                           green: CGFloat((light >> 8) & 0xFF) / 255,
                           blue: CGFloat(light & 0xFF) / 255,
                           alpha: 1),
            dark: NSColor(srgbRed: CGFloat((dark >> 16) & 0xFF) / 255,
                          green: CGFloat((dark >> 8) & 0xFF) / 255,
                          blue: CGFloat(dark & 0xFF) / 255,
                          alpha: 1)
        )
    }

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: adaptiveNSColor(light: light, dark: dark))
    }

    private static func adaptiveNSColor(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }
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

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}
