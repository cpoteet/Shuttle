// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/SlashCommandBar.swift, Apache License 2.0. Changed: rows from the engine's catalog with argument hints, mockup menu look, sections; detail sheet, registry and @-file popup dropped.
import ShuttleCore
import SwiftUI

public struct SlashCommandList: View {
    private let rows: [SlashListRow]
    private let selection: Int?
    private let onHover: (Int, Bool) -> Void
    private let onPick: (SlashCommand) -> Void

    /// `selection` is the keyboard's row, nil when the pointer picks; it and `onHover` count rows in `shown(_:)`.
    public init(commands: [SlashCommand], selection: Int? = nil, onHover: @escaping (Int, Bool) -> Void = { _, _ in },
                onPick: @escaping (SlashCommand) -> Void) {
        rows = Self.rows(of: commands)
        self.selection = selection
        self.onHover = onHover
        self.onPick = onPick
    }

    /// The commands in the order of the list's rows.
    nonisolated static func shown(_ commands: [SlashCommand]) -> [SlashCommand] {
        rows(of: commands).map(\.command)
    }

    private nonisolated static func rows(of commands: [SlashCommand]) -> [SlashListRow] {
        SlashListRow.rows(of: commands.filter(\.isAvailable))
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if rows.first?.header == nil {
                MenuSectionHeader(title: "Slash commands", top: 12)
                    .padding(.horizontal, SlashRowList.inset)
            }
            if rows.isEmpty {
                Text("No commands yet")
                    .font(.system(size: 13))
                    .foregroundStyle(ShuttleTheme.secondaryText)
                    .padding(16)
            } else {
                SlashRowList(rows: rows, selection: selection, maxHeight: 372, onHover: onHover, onPick: onPick)
            }
        }
        .frame(width: 320, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Slash commands")
    }
}

/// Puts the completion list's leading edge at the "/", or as near as the box's trailing edge allows.
struct SlashListLayout: Layout {
    nonisolated static let width: CGFloat = 420

    let slash: CGFloat

    nonisolated static func frame(slash: CGFloat, boxWidth: CGFloat) -> (leading: CGFloat, width: CGFloat) {
        let width = min(width, boxWidth)
        return (max(0, min(slash, boxWidth - width)), width)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let boxWidth = proposal.width ?? Self.width
        let list = ProposedViewSize(width: Self.frame(slash: slash, boxWidth: boxWidth).width, height: nil)
        return CGSize(width: boxWidth, height: subviews.first?.sizeThatFits(list).height ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frame = Self.frame(slash: slash, boxWidth: bounds.width)
        subviews.first?.place(at: CGPoint(x: bounds.minX + frame.leading, y: bounds.minY),
                              proposal: ProposedViewSize(width: frame.width, height: nil))
    }
}

struct SlashCompletionList: View {
    let commands: [SlashCommand]
    let selection: Int
    let onPick: (SlashCommand) -> Void

    var body: some View {
        SlashRowList(rows: SlashListRow.rows(of: commands), selection: selection, maxHeight: 320, onPick: onPick)
            .clipShape(ComposerLook.menuShape)
            .background {
                ComposerLook.menuShape
                    .fill(Color(nsColor: .textBackgroundColor))
                    .shadow(color: .black.opacity(0.14), radius: 16, y: 6)
            }
            .overlay(ComposerLook.menuShape.strokeBorder(ShuttleTheme.hairline, lineWidth: 1))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Slash commands")
    }
}

// MARK: - Rows

nonisolated struct SlashListRow: Equatable {
    static let headerHeight: CGFloat = 24

    let command: SlashCommand
    /// On a section's first row, when the list has several sections.
    let header: String?

    var commandHeight: CGFloat { command.summary.isEmpty ? 28 : 44 }
    var height: CGFloat { commandHeight + (header == nil ? 0 : Self.headerHeight) }

    static func rows(of commands: [SlashCommand]) -> [SlashListRow] {
        let sections = SlashSections.sections(of: commands)
        return sections.flatMap { section in
            section.commands.enumerated().map { index, command in
                SlashListRow(command: command, header: index == 0 && sections.count > 1 ? section.title : nil)
            }
        }
    }
}

// See docs/notes/implementation-notes.md#composer
private struct SlashRowList: View {
    static let inset: CGFloat = 6

    let rows: [SlashListRow]
    /// The keyboard's row; nil when the pointer picks.
    let selection: Int?
    let maxHeight: CGFloat
    var onHover: (Int, Bool) -> Void = { _, _ in }
    let onPick: (SlashCommand) -> Void
    @State private var latest = LatestActions()

    var body: some View {
        let _ = latest.pick = onPick
        let _ = latest.hover = onHover
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                        SlashListRowView(row: row, isSelected: index == selection,
                                         highlightsOnHover: selection == nil,
                                         onHover: { latest.hover(index, $0) }) { latest.pick(row.command) }
                            .equatable()
                    }
                }
                .padding(.horizontal, Self.inset)
            }
            .contentMargins(.vertical, Self.inset, for: .scrollContent)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(rows.map(\.height).reduce(0, +) + 2 * Self.inset, maxHeight))
            .onAppear { reveal(proxy) }
            .onChange(of: selection) { reveal(proxy) }
            .onChange(of: rows) { reveal(proxy) }
        }
    }

    private func reveal(_ proxy: ScrollViewProxy) {
        if let selection { proxy.scrollTo(selection) }
    }
}

/// Rows that skip a redraw still reach the actions of the latest one.
private final class LatestActions {
    var pick: (SlashCommand) -> Void = { _ in }
    var hover: (Int, Bool) -> Void = { _, _ in }
}

/// Equal without its actions, so an arrow key redraws two rows and not the whole list.
private struct SlashListRowView: View, Equatable {
    let row: SlashListRow
    let isSelected: Bool
    let highlightsOnHover: Bool
    let onHover: (Bool) -> Void
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.menuHighlightsPointer) private var highlightsPointer

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.row == b.row && a.isSelected == b.isSelected && a.highlightsOnHover == b.highlightsOnHover
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let header = row.header {
                MenuSectionHeader(title: header)
                    .frame(height: SlashListRow.headerHeight, alignment: .bottomLeading)
            }
            Button(action: action) {
                SlashCommandRow(command: row.command,
                                isSelected: isSelected || (highlightsOnHover && highlightsPointer && isHovered))
            }
            .buttonStyle(.plain)
            .onHover {
                isHovered = $0
                onHover($0)
            }
            .frame(height: row.commandHeight)
        }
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
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(isSelected ? ComposerLook.hoverFill : .clear, in: ComposerLook.rowShape)
        .contentShape(ComposerLook.rowShape)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
