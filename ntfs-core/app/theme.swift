import AppKit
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

// MARK: - The palette: every colour the app uses, in one place

/// One colour: an Apple dynamic system colour, so it follows light and dark mode, the accent colour chosen in
/// System Settings, and Increase Contrast. Never hard-code a value here (Apple HIG: colour).
public struct Swatch: @unchecked Sendable {
    public let ns: NSColor
    public init(_ ns: NSColor) { self.ns = ns }
    public var color: Color { Color(nsColor: ns) }
    /// The lighter step of the same hue, for a meter's or progress bar's empty track.
    public var track: Color { color.opacity(0.22) }
}

/// How full a capacity meter is, for its colour.
public enum MeterLevel: Equatable, Sendable {
    case normal, warning, critical
    public init(fraction: Double) {
        self = fraction >= 0.97 ? .critical : fraction >= 0.9 ? .warning : .normal
    }
}

/// The app's colours. Change them here and only here. The rules they follow:
/// - Text is only ever `text` or `secondaryText`. Status colours sit beside a label (an icon, a dot), never as text:
///   on light backgrounds they're too faint to read (green and orange are about 2:1).
/// - The accent is the one the user picked in System Settings, so buttons, selection, progress and meters match.
/// - Status colours mean status: success, warning, danger. A meter turns warning, then danger, only as it fills.
public struct ThemePalette: @unchecked Sendable {
    /// Behind everything in the content area (folder lists, the drive header's surroundings), as in Finder.
    public var background = Swatch(.controlBackgroundColor)
    /// Cards (the drive header, inspector sections): a quiet fill over the background.
    public var surface = Swatch(.quaternarySystemFill)
    public var separator = Swatch(.separatorColor)
    /// Pill backgrounds and other small fills.
    public var fill = Swatch(.quaternarySystemFill)
    public var text = Swatch(.labelColor)
    public var secondaryText = Swatch(.secondaryLabelColor)
    public var accent = Swatch(.controlAccentColor)
    /// A selected item's background (white text on it), as the system draws selection.
    public var selection = Swatch(.selectedContentBackgroundColor)
    public var success = Swatch(.systemGreen)
    public var warning = Swatch(.systemOrange)
    public var danger = Swatch(.systemRed)

    public static let standard = ThemePalette()

    /// A capacity meter's fill: the accent, then warning past 90 % full, danger past 97 %.
    public func meter(_ fraction: Double) -> Swatch {
        switch MeterLevel(fraction: fraction) {
        case .normal: accent
        case .warning: warning
        case .critical: danger
        }
    }
}

extension RGBA {
    /// A dynamic colour as it renders in `appearance`, composited over `background` if it's translucent.
    public init(resolving color: NSColor, in appearance: NSAppearance, over background: RGBA? = nil) {
        var resolved = RGBA(red: 0, green: 0, blue: 0)
        appearance.performAsCurrentDrawingAppearance {
            let c = color.usingColorSpace(.sRGB) ?? .black
            resolved = RGBA(red: Double(c.redComponent), green: Double(c.greenComponent), blue: Double(c.blueComponent),
                            alpha: Double(c.alphaComponent))
        }
        if let background, resolved.alpha < 1 {
            let a = resolved.alpha
            resolved = RGBA(red: resolved.red * a + background.red * (1 - a), green: resolved.green * a + background.green * (1 - a),
                            blue: resolved.blue * a + background.blue * (1 - a))
        }
        self = resolved
    }
}

/// System, Light or Dark: only the appearance. The palette is the same; its colours adapt.
public enum AppTheme: String, CaseIterable, Identifiable, Sendable {
    case system, light, dark

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    /// nil follows the system appearance.
    public var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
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
