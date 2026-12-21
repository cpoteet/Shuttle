import SwiftUI

// See docs/notes/implementation-notes.md#main-window
public struct SidebarFooter: View {
    private let advisories: [String]
    private let onAddProject: () -> Void
    private let onSettings: () -> Void

    public init(advisories: [String], onAddProject: @escaping () -> Void, onSettings: @escaping () -> Void) {
        self.advisories = advisories
        self.onAddProject = onAddProject
        self.onSettings = onSettings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(advisories.enumerated()), id: \.offset) { advisoryRow($0.element) }
            Button(action: onAddProject) { label("Add project…", icon: "plus") }
                .help("Add a project folder")
            Button(action: onSettings) { label("Settings", icon: "gearshape") }
                .help("Settings (⌘,)")
        }
        .buttonStyle(FooterRowStyle())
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
        .font(.system(size: 12))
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
    }
}

private struct FooterRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 13))
                .foregroundStyle(ShuttleTheme.secondaryText)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .background(fill, in: ComposerLook.rowShape)
                .contentShape(ComposerLook.rowShape)
                .onHover { isHovered = $0 }
        }

        private var fill: Color {
            if configuration.isPressed { return ComposerLook.pressedFill }
            return isHovered ? ComposerLook.hoverFill : .clear
        }
    }
}
