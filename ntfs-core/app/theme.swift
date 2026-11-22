import Foundation
import SwiftUI

/// An sRGB colour, kept framework-free so palettes are unit-testable.
public struct RGBA: Hashable, Sendable {
    public var red: Double, green: Double, blue: Double, alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }

    /// "#RRGGBB" or "#RRGGBBAA".
    public init?(hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6 || digits.count == 8, let value = UInt64(digits, radix: 16) else { return nil }
        let v = digits.count == 6 ? value << 8 | 0xFF : value
        self.init(red: Double((v >> 24) & 0xFF) / 255, green: Double((v >> 16) & 0xFF) / 255,
                  blue: Double((v >> 8) & 0xFF) / 255, alpha: Double(v & 0xFF) / 255)
    }

    /// WCAG 2 contrast ratio (1…21).
    public func contrastRatio(against other: RGBA) -> Double {
        let (a, b) = (luminance, other.luminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    private var luminance: Double {
        func channel(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(red) + 0.7152 * channel(green) + 0.0722 * channel(blue)
    }

    public var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha) }
}

public struct ThemePalette: Hashable, Sendable {
    public var background, surface, sidebar, selection, separator: RGBA
    public var text, secondaryText: RGBA
    public var accent, accentSecondary: RGBA
    public var success, warning, danger: RGBA
}

private func hex(_ s: String) -> RGBA { RGBA(hex: s)! }

public enum AppTheme: String, CaseIterable, Identifiable, Sendable {
    case system, light, dark, dracula

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        case .dracula: "Dracula"
        }
    }

    /// nil follows the system appearance.
    public var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark, .dracula: .dark
        }
    }

    public var palette: ThemePalette { palette(for: .light) }

    public func palette(for systemScheme: ColorScheme) -> ThemePalette {
        switch self {
        case .system: systemScheme == .dark ? Self.darkPalette : Self.lightPalette
        case .light: Self.lightPalette
        case .dark: Self.darkPalette
        case .dracula: Self.draculaPalette
        }
    }

    // Soft lilac paper with violet/pink accents — a quiet nod to the Y2K icon.
    static let lightPalette = ThemePalette(
        background: hex("#FBFAFF"), surface: hex("#FFFFFF"), sidebar: hex("#F3F1FA"),
        selection: hex("#E8E2FF"), separator: hex("#E4E1EE"),
        text: hex("#1B1A23"), secondaryText: hex("#6B6880"),
        accent: hex("#6E4BFF"), accentSecondary: hex("#E2458F"),
        success: hex("#167A4B"), warning: hex("#9A5B00"), danger: hex("#C8303F"))

    static let darkPalette = ThemePalette(
        background: hex("#14131A"), surface: hex("#1D1C25"), sidebar: hex("#18171F"),
        selection: hex("#2C2840"), separator: hex("#2A2833"),
        text: hex("#F1EFF8"), secondaryText: hex("#9A97AD"),
        accent: hex("#A48BFF"), accentSecondary: hex("#FF7AB6"),
        success: hex("#3DDC97"), warning: hex("#FFB454"), danger: hex("#FF6B6B"))

    /// https://draculatheme.com/contribute — official palette, except secondary text and red: Dracula's comment
    /// (#6272A4) and red (#FF5555) are too dim for small text (Apple asks 4.5:1), so they're lifted in the same hue.
    static let draculaPalette = ThemePalette(
        background: hex("#282A36"), surface: hex("#343746"), sidebar: hex("#21222C"),
        selection: hex("#44475A"), separator: hex("#44475A"),
        text: hex("#F8F8F2"), secondaryText: hex("#9AA5CE"),
        accent: hex("#BD93F9"), accentSecondary: hex("#FF79C6"),
        success: hex("#50FA7B"), warning: hex("#FFB86C"), danger: hex("#FF7A7A"))
}

/// The user's theme choice, persisted.
@MainActor
@Observable
public final class ThemeStore {
    static let key = "appearance.theme"
    @ObservationIgnored private let defaults: UserDefaults

    public var theme: AppTheme {
        didSet { defaults.set(theme.rawValue, forKey: Self.key) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        theme = defaults.string(forKey: Self.key).flatMap(AppTheme.init(rawValue:)) ?? .system
    }
}
