import SwiftUI
import NTFSCore

extension EnvironmentValues {
    @Entry var palette: ThemePalette = .standard
}

extension View {
    /// Applies the chosen theme. That's only the appearance (System, Light or Dark): the palette is Apple's
    /// dynamic colours, and controls keep the accent people chose in System Settings, so selection matches them.
    func themed(_ theme: AppTheme) -> some View {
        environment(\.palette, .standard).preferredColorScheme(theme.colorScheme)
    }
}
