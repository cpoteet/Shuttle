// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/SlashCommandBar.swift, Apache License 2.0. Changed: rows from the engine's catalog with argument hints, mockup menu look, sections; detail sheet, registry and @-file popup dropped.
import ShuttleCore
import SwiftUI

struct SlashCommandList: View {
    let tabs: SlashTabs
    /// The keyboard's row, nil when the pointer picks; it and `onHover` count rows in `tabs.shown`.
    var selection: Int?
    var onTab: (SlashTab) -> Void = { _ in }
    var onHover: (Int, Bool) -> Void = { _, _ in }
    let onPick: (SlashCommand) -> Void
    @Environment(\.menuRoom) private var room

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if tabs.items.isEmpty {
                MenuSectionHeader(title: "Slash commands", top: 12)
                    .padding(.horizontal, SlashRowList.inset)
            }
            if tabs.all.isEmpty {
                Text("No commands yet")
                    .font(.system(size: TypeSize.body))
                    .foregroundStyle(ShuttleTheme.secondaryText)
                    .padding(16)
            } else {
                SlashTabbedRows(tabs: tabs, selection: selection, maxHeight: min(372, max(room - 40, 160)), onTab: onTab, onHover: onHover,
                                onPick: onPick)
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
    nonisolated static let gap: CGFloat = 6

    let slash: CGFloat

    nonisolated static func frame(slash: CGFloat, boxWidth: CGFloat) -> (leading: CGFloat, width: CGFloat) {
        let width = min(width, boxWidth)
        return (max(0, min(slash, boxWidth - width)), width)
    }

    /// The tabs and a row still fit in the least, which the thread's own least height leaves room for.
    nonisolated static func height(spaceAbove: CGFloat) -> CGFloat {
        min(max(spaceAbove - 2 * gap, 120), 320)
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
    let tabs: SlashTabs
    let selection: Int
    var maxHeight: CGFloat = 320
    var onTab: (SlashTab) -> Void = { _ in }
    let onPick: (SlashCommand) -> Void

    var body: some View {
        SlashTabbedRows(tabs: tabs, selection: selection, maxHeight: maxHeight, onTab: onTab, onPick: onPick)
            .clipShape(ComposerLook.menuShape)
            .background {
                ComposerLook.menuShape
                    .fill(ActivityPalette.card)
                    .shadow(color: .black.opacity(0.14), radius: 16, y: 6)
            }
            .overlay(ComposerLook.menuShape.strokeBorder(ShuttleTheme.hairline, lineWidth: 1))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Slash commands")
    }
}

/// As high on every tab as on All, so the tabs stay under the pointer.
private struct SlashTabbedRows: View {
    let tabs: SlashTabs
    let selection: Int?
    let maxHeight: CGFloat
    let onTab: (SlashTab) -> Void
    var onHover: (Int, Bool) -> Void = { _, _ in }
    let onPick: (SlashCommand) -> Void

    var body: some View {
        let strip = tabs.items.isEmpty ? 0 : SlashTabStrip.height
        VStack(alignment: .leading, spacing: 0) {
            if !tabs.items.isEmpty { SlashTabStrip(tabs: tabs, onPick: onTab) }
            SlashRowList(rows: SlashListRow.rows(of: tabs.shown), selection: selection,
                         height: min(SlashRowList.height(of: SlashListRow.rows(of: tabs.all)), maxHeight - strip),
                         onHover: onHover, onPick: onPick)
                .id(tabs.selected)
        }
    }
}

// MARK: - Rows

nonisolated struct SlashListRow: Equatable {
    static let headerHeight: CGFloat = 24
    /// Above the first row and below the last.
    static let margin: CGFloat = 6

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

/// A section's heading, which stays at the top of the list while its rows scroll by.
nonisolated struct PinnedHeading: Equatable {
    let title: String
    /// Its own place among the rows.
    let top: CGFloat
    /// How far down it can go before the next section pushes it out.
    let room: CGFloat

    static func all(in rows: [SlashListRow]) -> [PinnedHeading] {
        var headings: [PinnedHeading] = []
        var top: CGFloat = 0
        for row in rows {
            if let header = row.header {
                headings.append(PinnedHeading(title: header, top: top, room: row.commandHeight))
            } else if let last = headings.popLast() {
                headings.append(PinnedHeading(title: last.title, top: last.top, room: last.room + row.height))
            }
            top += row.height
        }
        return headings
    }

    /// `y`: its own place, from where the list's margin ends; it stays at the top of the margin.
    static func shift(at y: CGFloat, room: CGFloat) -> CGFloat {
        min(max(0, -y - SlashListRow.margin), room)
    }
}

/// Inside the scrolling content, where the wheel works on it too.
private struct PinnedHeadings: View {
    let headings: [PinnedHeading]

    var body: some View {
        ZStack(alignment: .top) {
            ForEach(headings, id: \.top) { heading in
                MenuSectionHeader(title: heading.title)
                    .frame(maxWidth: .infinity, minHeight: SlashListRow.headerHeight,
                           maxHeight: SlashListRow.headerHeight, alignment: .bottomLeading)
                    .background(ActivityPalette.card)
                    .contentShape(Rectangle())
                    .visualEffect { [room = heading.room] content, proxy in
                        content.offset(y: PinnedHeading.shift(at: proxy.frame(in: .scrollView).minY, room: room))
                    }
                    .padding(.top, heading.top)
            }
        }
        .accessibilityHidden(true)
    }
}

// See docs/notes/implementation-notes.md#composer
private struct SlashRowList: View {
    static let inset = SlashListRow.margin

    /// Where a row is scrolled to: below the pinned heading.
    private struct Reveal: Hashable { let index: Int }

    let rows: [SlashListRow]
    /// The keyboard's row; nil when the pointer picks.
    let selection: Int?
    let height: CGFloat
    let onHover: (Int, Bool) -> Void
    let onPick: (SlashCommand) -> Void
    @State private var latest = LatestActions()

    static func height(of rows: [SlashListRow]) -> CGFloat {
        rows.map(\.height).reduce(0, +) + 2 * inset
    }

    var body: some View {
        let _ = latest.pick = onPick
        let _ = latest.hover = onHover
        let headingHeight = rows.first?.header == nil ? 0 : SlashListRow.headerHeight
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                        SlashListRowView(row: row, isSelected: index == selection,
                                         highlightsOnHover: selection == nil,
                                         onHover: { latest.hover(index, $0) }) { latest.pick(row.command) }
                            .equatable()
                            .background(alignment: .bottom) {
                                Color.clear
                                    .frame(height: row.commandHeight + headingHeight)
                                    .id(Reveal(index: index))
                            }
                    }
                }
                .overlay(alignment: .top) { PinnedHeadings(headings: PinnedHeading.all(in: rows)) }
                .padding(.horizontal, Self.inset)
            }
            .contentMargins(.vertical, Self.inset, for: .scrollContent)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: height)
            .onAppear { reveal(proxy) }
            .onChange(of: selection) { reveal(proxy) }
            .onChange(of: rows) { reveal(proxy) }
        }
    }

    private func reveal(_ proxy: ScrollViewProxy) {
        if let selection { proxy.scrollTo(Reveal(index: selection)) }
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
                    .font(.system(size: TypeSize.code, weight: .medium, design: .monospaced))
                if let hint = command.argumentHint {
                    Text(hint)
                        .font(.system(size: TypeSize.code, design: .monospaced))
                        .foregroundStyle(ShuttleTheme.secondaryText)
                }
            }
            .lineLimit(1)
            if !command.summary.isEmpty {
                Text(command.summary)
                    .font(.system(size: TypeSize.small))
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
