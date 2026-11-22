import XCTest
import AppKit
import SwiftUI
@testable import NTFSCore

final class ThemeTests: XCTestCase {
    func test_hexParsing() {
        XCTAssertEqual(RGBA(hex: "#282a36"), RGBA(red: 0x28 / 255, green: 0x2a / 255, blue: 0x36 / 255, alpha: 1))
        XCTAssertEqual(RGBA(hex: "FF000080"), RGBA(red: 1, green: 0, blue: 0, alpha: 0x80 / 255))
        XCTAssertNil(RGBA(hex: "#12"))
        XCTAssertNil(RGBA(hex: "zzzzzz"))
    }

    func test_theThemesAreSystemLightAndDark() {
        XCTAssertEqual(AppTheme.allCases, [.system, .light, .dark])
        XCTAssertNil(AppTheme.system.colorScheme)
        XCTAssertEqual(AppTheme.light.colorScheme, .light)
        XCTAssertEqual(AppTheme.dark.colorScheme, .dark)
        for theme in AppTheme.allCases { XCTAssertFalse(theme.displayName.isEmpty) }
    }

    /// The palette is Apple's dynamic system colours, so it must hold up in both appearances. Body text gets AAA;
    /// secondary text is Apple's secondary label (about 4:1 in light mode, more with Increase Contrast).
    func test_textIsReadableInLightAndDark() {
        let p = ThemePalette.standard
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = NSAppearance(named: name)!
            let back = RGBA(resolving: p.background.ns, in: appearance)
            let card = RGBA(resolving: p.surface.ns, in: appearance, over: back)
            for (label, surface) in [("background", back), ("card", card)] {
                XCTAssertGreaterThanOrEqual(RGBA(resolving: p.text.ns, in: appearance, over: surface).contrastRatio(against: surface), 7,
                                            "\(name) text on \(label)")
                XCTAssertGreaterThanOrEqual(RGBA(resolving: p.secondaryText.ns, in: appearance, over: surface).contrastRatio(against: surface), 3.5,
                                            "\(name) secondary text on \(label)")
            }
        }
    }

    /// A capacity meter's fill carries severity: the accent, then warning, then danger as the drive fills.
    func test_aMeterTurnsWarningThenDangerAsItFills() {
        XCTAssertEqual(MeterLevel(fraction: 0), .normal)
        XCTAssertEqual(MeterLevel(fraction: 0.899), .normal)
        XCTAssertEqual(MeterLevel(fraction: 0.9), .warning)
        XCTAssertEqual(MeterLevel(fraction: 0.969), .warning)
        XCTAssertEqual(MeterLevel(fraction: 0.97), .critical)
        XCTAssertEqual(MeterLevel(fraction: 1.2), .critical)
        let p = ThemePalette.standard
        XCTAssertEqual(p.meter(0.5).ns, p.accent.ns)
        XCTAssertEqual(p.meter(0.95).ns, p.warning.ns)
        XCTAssertEqual(p.meter(0.99).ns, p.danger.ns)
    }

    @MainActor
    func test_themeStorePersists() {
        let defaults = UserDefaults(suiteName: "theme-tests-\(UUID())")!
        let store = ThemeStore(defaults: defaults)
        XCTAssertEqual(store.theme, .system)
        store.theme = .dark
        XCTAssertEqual(ThemeStore(defaults: defaults).theme, .dark)
        defaults.set("bogus", forKey: ThemeStore.key)
        XCTAssertEqual(ThemeStore(defaults: defaults).theme, .system)
        defaults.set("dracula", forKey: ThemeStore.key)          // a theme that's gone falls back to System
        XCTAssertEqual(ThemeStore(defaults: defaults).theme, .system)
    }
}
