import SwiftUI
import NTFSCore

struct SettingsView: View {
    @Environment(ThemeStore.self) private var themes
    @Environment(\.palette) private var palette

    var body: some View {
        @Bindable var themes = themes
        Form {
            Section("Appearance") {
                HStack(spacing: 14) {
                    ForEach(AppTheme.allCases) { theme in
                        ThemeSwatch(theme: theme, selected: themes.theme == theme) { themes.theme = theme }
                    }
                }
                .padding(.vertical, 6)
            }
            Section("About") {
                LabeledContent("Engine", value: "libntfs-3g 2022.10.3 (in-process)")
                LabeledContent("Licence", value: "GPL-2.0-or-later")
                Text("Writing to NTFS needs no kernel extensions or macFUSE. The drive is opened directly after macOS asks for an administrator password.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .padding(.vertical, 8)
    }
}

private struct ThemeSwatch: View {
    let theme: AppTheme
    let selected: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = ThemePalette.standard
        Button(action: action) {
            VStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(p.background.color)
                    .overlay(alignment: .bottomLeading) {
                        HStack(spacing: 3) {
                            Circle().fill(p.accent.color)
                            Capsule().fill(p.secondaryText.color).frame(width: 22)
                        }
                        .frame(height: 10)
                        .padding(7)
                    }
                    .overlay(alignment: .topLeading) {
                        Capsule().fill(p.text.color.opacity(0.8)).frame(width: 34, height: 4).padding(8)
                    }
                    .frame(width: 84, height: 56)
                    .environment(\.colorScheme, theme.colorScheme ?? scheme)   // preview in that appearance
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(selected ? p.accent.color : .secondary.opacity(0.3), lineWidth: selected ? 2.5 : 1))
                Text(theme.displayName).font(.caption)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
