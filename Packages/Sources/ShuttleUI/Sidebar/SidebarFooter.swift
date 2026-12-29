import ShuttleCore
import SwiftUI

// See docs/notes/implementation-notes.md#main-window
public struct SidebarFooter: View {
    private let release: ShuttleRelease?
    private let updates: [CLIUpdate]
    private let advisories: [String]
    private let onHideRelease: () -> Void
    private let onAddProject: () -> Void
    private let onSettings: () -> Void

    public init(release: ShuttleRelease? = nil, updates: [CLIUpdate] = [], advisories: [String],
                onHideRelease: @escaping () -> Void = {}, onAddProject: @escaping () -> Void,
                onSettings: @escaping () -> Void) {
        self.release = release
        self.updates = updates
        self.advisories = advisories
        self.onHideRelease = onHideRelease
        self.onAddProject = onAddProject
        self.onSettings = onSettings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let release {
                ReleaseRow(release: release, onHide: onHideRelease)
                    .font(.system(size: TypeSize.small))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            }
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

/// Says a newer Shuttle is out. It never installs anything itself.
struct ReleaseRow: View {
    let release: ShuttleRelease
    let onHide: () -> Void

    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "arrow.down.circle")
                .foregroundStyle(ShuttleTheme.secondaryText)
                .frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Shuttle update available")
                    .foregroundStyle(ShuttleTheme.secondaryText)
                    .help("Shuttle \(release.latest.description). You have \(release.installed.description).")
                HStack(spacing: 14) {
                    Button("What’s new") { openURL(release.whatsNew) }
                    Button("Download") { openURL(ShuttleRelease.download) }
                }
                .foregroundStyle(ActivityPalette.link)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button(action: onHide) {
                Image(systemName: "xmark")
                    .font(.symbol(9, .semibold))
                    .frame(width: 18, height: 18)
                    .contentShape(.rect)
            }
            .foregroundStyle(ShuttleTheme.secondaryText)
            .accessibilityLabel("Hide for a week")
            .help("Hide for a week")
        }
        .buttonStyle(.borderless)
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
