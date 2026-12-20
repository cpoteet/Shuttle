// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/SlashCommandBar.swift, Apache License 2.0. Changed: rows from the engine's catalog with argument hints, mockup menu look; detail sheet, registry and @-file popup dropped.
import ShuttleCore
import SwiftUI

public struct SlashCommandList: View {
    private let commands: [SlashCommand]
    private let onPick: (SlashCommand) -> Void
    @State private var hovered: String?

    public init(commands: [SlashCommand], onPick: @escaping (SlashCommand) -> Void) {
        self.commands = commands.filter(\.isAvailable)
        self.onPick = onPick
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Slash commands")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(ShuttleTheme.secondaryText)
                .textCase(.uppercase)
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 2)
            if commands.isEmpty {
                Text("No commands yet")
                    .font(.system(size: 13))
                    .foregroundStyle(ShuttleTheme.secondaryText)
                    .padding(10)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(commands) { command in
                            Button { onPick(command) } label: {
                                SlashCommandRow(command: command, isSelected: hovered == command.id)
                            }
                            .buttonStyle(.plain)
                            .onHover { hovered = $0 ? command.id : (hovered == command.id ? nil : hovered) }
                        }
                    }
                }
                .frame(maxHeight: 360)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(6)
        .frame(width: 320)
    }
}

struct SlashCompletionList: View {
    let commands: [SlashCommand]
    let selection: Int
    let onPick: (SlashCommand) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(commands.enumerated()), id: \.element.id) { index, command in
                Button { onPick(command) } label: {
                    SlashCommandRow(command: command, isSelected: index == selection)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .background(Color(nsColor: .textBackgroundColor), in: ComposerLook.menuShape)
        .overlay(ComposerLook.menuShape.strokeBorder(ShuttleTheme.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(0.14), radius: 16, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Slash commands")
    }
}

struct SlashCommandRow: View {
    let command: SlashCommand
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text("/" + command.name)
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                if let hint = command.argumentHint {
                    Text(hint)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(ShuttleTheme.secondaryText)
                }
            }
            .lineLimit(1)
            if !command.summary.isEmpty {
                Text(command.summary)
                    .font(.system(size: 12))
                    .foregroundStyle(ShuttleTheme.secondaryText)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(isSelected ? ComposerLook.hoverFill : .clear, in: ComposerLook.rowShape)
        .contentShape(ComposerLook.rowShape)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
