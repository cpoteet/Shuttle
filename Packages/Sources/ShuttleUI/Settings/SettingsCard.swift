import SwiftUI

struct PaneTitle: View {
    let title: String
    let detail: String
    var logo: AgentLogo?

    var body: some View {
        HStack(spacing: 12) {
            logo
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title)
                    .font(.heading(TypeSize.title))
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: detail)
                    .foregroundStyle(ActivityPalette.secondary)
            }
        }
        .padding(.bottom, 18)
    }
}

struct SettingsCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(rows) { row in
                    if row.id != rows.first?.id { Hairline() }
                    row
                }
            }
        }
        .padding(.horizontal, 14)
        .background(ActivityPalette.card, in: Corner.shape(Corner.block))
        .overlay { Corner.shape(Corner.block).strokeBorder(ActivityPalette.outline) }
    }
}

struct SettingsRow<Control: View>: View {
    let title: String
    var detail: String?
    /// The control reads the title to VoiceOver itself.
    var controlSaysTitle = false
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title)
                    .accessibilityHidden(controlSaysTitle)
                if let detail, !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(.system(size: TypeSize.small))
                        .foregroundStyle(ActivityPalette.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            CappedWidth(limit: 310) { control }.layoutPriority(1)
        }
        .padding(.vertical, 7)
        .frame(minHeight: 44)
    }
}

struct SettingsNotice<Control: View>: View {
    let text: String
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: SettingsSign.warning.symbol)
                .foregroundStyle(ActivityPalette.warning)
                .accessibilityLabel(SettingsSign.warning.label)
            Text(verbatim: text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            control
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(ActivityPalette.taskChip, in: Corner.shape(Corner.block))
        .overlay { Corner.shape(Corner.block).strokeBorder(ActivityPalette.outline) }
        .padding(.bottom, 14)
    }
}

/// The child's own width up to `limit`.
private struct CappedWidth: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = min(proposal.width ?? limit, limit)
        return subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: proposal.height)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

struct SettingsButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Pill(configuration: configuration) }

    private struct Pill: View {
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .hoverFill(configuration.isPressed ? ActivityPalette.menuPressed
                    : isHovered ? ActivityPalette.menuHover : .clear, in: Capsule(), isHovered: isHovered)
                .overlay { Capsule().strokeBorder(ActivityPalette.outline) }
                .contentShape(Capsule())
                .onHover { isHovered = $0 }
        }
    }
}

extension View {
    /// The space around a pane's content; the panes are as wide as they are offered.
    func settingsPane() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.vertical, 26)
    }
}
