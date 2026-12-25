import ShuttleCore
import SwiftUI

nonisolated enum SlashTab: Hashable {
    case all
    case group(ShuttleCore.CommandGroup)
}

/// A slash list's tabs and the rows under the selected one; a list's keys count in `shown`.
nonisolated struct SlashTabs: Equatable {
    struct Item: Equatable {
        let tab: SlashTab
        let title: String
        /// nil on All.
        let count: Int?
    }

    /// Empty with fewer than two kinds of commands.
    let items: [Item]
    /// All when nothing is left on the tab asked for.
    let selected: SlashTab
    let all: [SlashCommand]
    let shown: [SlashCommand]

    init(_ commands: [SlashCommand], selected: SlashTab = .all) {
        let sections = SlashSections.sections(of: commands.filter(\.isAvailable))
        all = sections.flatMap(\.commands)
        items = sections.count < 2 ? [] : [Item(tab: .all, title: "All", count: nil)] + sections.map {
            Item(tab: .group($0.group), title: $0.title, count: $0.commands.count)
        }
        let section = sections.first { .group($0.group) == selected }
        self.selected = section == nil ? .all : selected
        shown = section?.commands ?? all
    }
}

struct SlashTabStrip: View {
    nonisolated static let height: CGFloat = 37

    let tabs: SlashTabs
    let onPick: (SlashTab) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(tabs.items, id: \.tab) { item in
                SlashTabButton(item: item, isSelected: item.tab == tabs.selected) { onPick(item.tab) }
            }
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height, alignment: .leading)
        .overlay(alignment: .bottom) {
            Rectangle().fill(ShuttleTheme.hairline).frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Kinds of commands")
    }
}

private struct SlashTabButton: View {
    let item: SlashTabs.Item
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(verbatim: item.title)
                    .foregroundStyle(isSelected || isHovered ? ActivityPalette.text : ShuttleTheme.secondaryText)
                if let count = item.count {
                    Text(verbatim: "\(count)")
                        .monospacedDigit()
                        .foregroundStyle(ShuttleTheme.secondaryText)
                }
            }
            .font(.system(size: TypeSize.small, weight: .medium))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(isSelected ? ComposerLook.pressedFill : .clear, in: ComposerLook.rowShape)
            .contentShape(ComposerLook.rowShape)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(Text(verbatim: item.count.map { "\(item.title), \($0)" } ?? item.title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
