import XCTest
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
    }

    func test_colorSchemes() {
        XCTAssertNil(AppTheme.system.colorScheme)
        XCTAssertEqual(AppTheme.light.colorScheme, .light)
        XCTAssertEqual(AppTheme.dark.colorScheme, .dark)
        XCTAssertEqual(AppTheme.system.palette(for: .dark), AppTheme.dark.palette)
        XCTAssertEqual(AppTheme.system.palette(for: .light), AppTheme.light.palette)
    }

    func test_everyThemeHasReadableText() {
        for theme in AppTheme.allCases {
            let p = theme.palette
            XCTAssertGreaterThanOrEqual(p.text.contrastRatio(against: p.background), 7, "\(theme) body text must meet WCAG AAA")
            XCTAssertFalse(theme.displayName.isEmpty)
        }
    }

    /// Apple HIG (accessibility, color): text under 18 pt needs 4.5:1. Secondary text (dates, kinds, figures) and
    /// the status colours used as badge text sit on the window background and on cards (surface).
    func test_secondaryAndStatusTextMeetAppleMinimumContrast() {
        for theme in AppTheme.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let p = theme.palette(for: scheme)
                for (name, color) in [("secondary", p.secondaryText), ("accent", p.accent), ("success", p.success),
                                      ("warning", p.warning), ("danger", p.danger)] {
                    for (where_, back) in [("background", p.background), ("surface", p.surface)] {
                        XCTAssertGreaterThanOrEqual(color.contrastRatio(against: back), 4.5,
                                                    "\(theme)/\(scheme) \(name) text on \(where_)")
                    }
                }
            }
        }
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
