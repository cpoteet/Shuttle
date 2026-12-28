import SwiftUI

struct AppearancePane: View {
    @AppStorage(AppTheme.storageKey) private var theme = AppTheme.defaultValue
    @AppStorage(ThreadDensity.storageKey) private var density = ThreadDensity.defaultValue
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneTitle(title: "Appearance", detail: Self.detail(theme: theme, isDark: colorScheme == .dark))
            SettingsCard {
                HStack(spacing: 16) {
                    ForEach(AppTheme.allCases) { choice in
                        ThemeChoice(theme: choice, isChosen: choice == theme) { theme = choice }
                    }
                }
                .padding(.vertical, 14)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Theme")
            }
            .padding(.bottom, 12)
            SettingsCard {
                VStack(spacing: 0) {
                    SettingsRow(title: "Show tool activity", detail: density.meaning, controlSaysTitle: true) {
                        SegmentedChoice(title: "Show tool activity",
                                        choices: ThreadDensity.allCases.map { ($0, $0.title) }, selection: $density)
                    }
                    ToolActivitySample(density: density)
                        .padding(.top, 4)
                        .padding(.bottom, 14)
                }
            }
        }
        .settingsPane()
    }

    static func detail(theme: AppTheme, isDark: Bool) -> String {
        switch theme {
        case .system: "Shuttle matches your Mac, which is \(isDark ? "dark" : "light") right now."
        case .light: "Shuttle stays light, whatever your Mac does."
        case .dark: "Shuttle stays dark, whatever your Mac does."
        }
    }
}

private struct ThemeChoice: View {
    let theme: AppTheme
    let isChosen: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 10) {
                ThemePicture(theme)
                    .clipShape(Corner.shape(Corner.row))
                    .overlay { Corner.shape(Corner.row).strokeBorder(ActivityPalette.outline) }
                    .padding(4)
                    .overlay {
                        if isChosen {
                            Corner.shape(Corner.block).strokeBorder(ActivityPalette.accent, lineWidth: 2.5)
                        }
                    }
                HStack(spacing: 7) {
                    Circle()
                        .strokeBorder(isChosen ? ActivityPalette.accent : ActivityPalette.muted,
                                      lineWidth: isChosen ? 4.5 : 1.5)
                        .frame(width: 14, height: 14)
                    Text(theme.title).fontWeight(isChosen ? .semibold : .regular)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.title)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

private extension ThreadDensity {
    var meaning: String {
        switch self {
        case .full: "Every step and thought has its own row."
        case .summary: "Steps and thinking fold into one row."
        case .answersOnly: "Only the last answer to each message."
        }
    }
}
