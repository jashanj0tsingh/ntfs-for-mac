import SwiftUI
import NTFSCore

extension EnvironmentValues {
    @Entry var palette: ThemePalette = AppTheme.light.palette
}

private struct ThemedContent: ViewModifier {
    let theme: AppTheme
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let palette = theme.palette(for: scheme)
        content
            .environment(\.palette, palette)
            .tint(palette.accent.color)
            .foregroundStyle(palette.text.color)
    }
}

extension View {
    /// Applies the chosen theme: colour scheme, palette and accent.
    func themed(_ theme: AppTheme) -> some View {
        modifier(ThemedContent(theme: theme)).preferredColorScheme(theme.colorScheme)
    }
}
