import XCTest
@testable import NTFSCore

final class ThemeTests: XCTestCase {
    func test_hexParsing() {
        XCTAssertEqual(RGBA(hex: "#282a36"), RGBA(red: 0x28 / 255, green: 0x2a / 255, blue: 0x36 / 255, alpha: 1))
        XCTAssertEqual(RGBA(hex: "FF000080"), RGBA(red: 1, green: 0, blue: 0, alpha: 0x80 / 255))
        XCTAssertNil(RGBA(hex: "#12"))
        XCTAssertNil(RGBA(hex: "zzzzzz"))
    }

    func test_draculaUsesTheOfficialPalette() {
        let p = AppTheme.dracula.palette
        XCTAssertEqual(p.background, RGBA(hex: "#282A36"))
        XCTAssertEqual(p.surface, RGBA(hex: "#343746"))
        XCTAssertEqual(p.selection, RGBA(hex: "#44475A"))
        XCTAssertEqual(p.text, RGBA(hex: "#F8F8F2"))
        XCTAssertEqual(p.secondaryText, RGBA(hex: "#6272A4"))
        XCTAssertEqual(p.accent, RGBA(hex: "#BD93F9"))
        XCTAssertEqual(p.accentSecondary, RGBA(hex: "#FF79C6"))
        XCTAssertEqual(p.success, RGBA(hex: "#50FA7B"))
        XCTAssertEqual(p.warning, RGBA(hex: "#FFB86C"))
        XCTAssertEqual(p.danger, RGBA(hex: "#FF5555"))
        XCTAssertEqual(AppTheme.dracula.colorScheme, .dark)
    }

    func test_colorSchemes() {
        XCTAssertNil(AppTheme.system.colorScheme)
        XCTAssertEqual(AppTheme.light.colorScheme, .light)
        XCTAssertEqual(AppTheme.dark.colorScheme, .dark)
        XCTAssertEqual(AppTheme.system.palette(for: .dark), AppTheme.dark.palette)
        XCTAssertEqual(AppTheme.system.palette(for: .light), AppTheme.light.palette)
        XCTAssertEqual(AppTheme.dracula.palette(for: .light), AppTheme.dracula.palette)
    }

    func test_everyThemeHasReadableText() {
        for theme in AppTheme.allCases {
            let p = theme.palette
            XCTAssertGreaterThanOrEqual(p.text.contrastRatio(against: p.background), 7, "\(theme) body text must meet WCAG AAA")
            XCTAssertGreaterThanOrEqual(p.secondaryText.contrastRatio(against: p.background), 3, "\(theme) secondary text")
            XCTAssertFalse(theme.displayName.isEmpty)
        }
    }

    @MainActor
    func test_themeStorePersists() {
        let defaults = UserDefaults(suiteName: "theme-tests-\(UUID())")!
        let store = ThemeStore(defaults: defaults)
        XCTAssertEqual(store.theme, .system)
        store.theme = .dracula
        XCTAssertEqual(ThemeStore(defaults: defaults).theme, .dracula)
        defaults.set("bogus", forKey: ThemeStore.key)
        XCTAssertEqual(ThemeStore(defaults: defaults).theme, .system)
    }
}
