import ShuttleCore
import SwiftUI

// See docs/notes/implementation-notes.md#main-window
public struct SidebarFooter: View {
    private let updates: [CLIUpdate]
    private let advisories: [String]
    private let onAddProject: () -> Void
    private let onSettings: () -> Void

    public init(updates: [CLIUpdate] = [], advisories: [String], onAddProject: @escaping () -> Void,
                onSettings: @escaping () -> Void) {
        self.updates = updates
        self.advisories = advisories
        self.onAddProject = onAddProject
        self.onSettings = onSettings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(updates) { update in
                UpdateRow(update: update)
                    .buttonStyle(.borderless)
                    .foregroundStyle(ActivityPalette.link)
                    .font(.system(size: TypeSize.small))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            }
            ForEach(Array(advisories.enumerated()), id: \.offset) { advisoryRow($0.element) }
            Button(action: onAddProject) { label("Add project…", icon: "plus") }
                .help("Add a project folder")
            Button(action: onSettings) { label("Settings", icon: "gearshape") }
                .help("Settings (⌘,)")
        }
        .font(.system(size: TypeSize.body))
        .foregroundStyle(ShuttleTheme.secondaryText)
        .buttonStyle(SidebarRowStyle(shape: ComposerLook.rowShape))
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
    }

    private func advisoryRow(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(ShuttleTheme.warning)
                .frame(width: 16)
                .accessibilityLabel("Warning")
            Text(verbatim: text)
                .foregroundStyle(ShuttleTheme.secondaryText)
                .lineLimit(2)
        }
        .font(.system(size: TypeSize.small))
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .help(Text(verbatim: text))
        .accessibilityElement(children: .combine)
    }

    private func label(_ title: String, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .frame(width: 16)
            Text(title)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
    }
}

/// Says a newer CLI is out and copies the command that installs it.
struct UpdateRow: View {
    let update: CLIUpdate

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "arrow.down.circle")
                .foregroundStyle(ShuttleTheme.secondaryText)
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(verbatim: update.text)
                .foregroundStyle(ShuttleTheme.secondaryText)
                .lineLimit(3)
                .help(Text(verbatim: update.text))
            Spacer(minLength: 0)
            CopyButton(title: "Copy", text: update.command)
                .help(Text(verbatim: update.command))
        }
    }
}

/// A plain row, filled only under the pointer.
struct SidebarRowStyle: ButtonStyle {
    let shape: RoundedRectangle

    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration, shape: shape)
    }

    private struct Row: View {
        let configuration: Configuration
        let shape: RoundedRectangle
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .hoverFill(fill, in: shape, isHovered: isHovered)
                .contentShape(shape)
                .onHover { isHovered = $0 }
        }

        private var fill: Color {
            if configuration.isPressed { return ComposerLook.pressedFill }
            return isHovered ? ComposerLook.hoverFill : .clear
        }
    }
}
