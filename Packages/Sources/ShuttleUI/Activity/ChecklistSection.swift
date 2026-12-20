import ShuttleCore
import SwiftUI

struct ChecklistSection: View {
    let checklist: Checklist
    @Binding var isCollapsed: Bool

    nonisolated static func isShown(_ checklist: Checklist?) -> Bool {
        !(checklist?.items.isEmpty ?? true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ActivitySectionHeader(title: "Checklist", isCollapsed: $isCollapsed) {
                if let updatedAt = checklist.updatedAt {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text(verbatim: ActivityFormat.updated(updatedAt, now: context.date))
                            .font(.system(size: 12))
                            .foregroundStyle(ActivityPalette.secondary)
                    }
                }
            }
            if !isCollapsed {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(checklist.items) { item in
                        ChecklistRow(item: item)
                    }
                }
                .padding(.horizontal, 4)
            }
        }
    }
}

struct ChecklistRow: View {
    let item: ChecklistItem

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: glyph)
                .font(.system(size: 12))
                .foregroundStyle(glyphColor)
                .frame(width: 14)
                .accessibilityHidden(true)
            Text(verbatim: shownTitle)
                .font(.system(size: 13, weight: item.status == .active ? .medium : .regular))
                .foregroundStyle(item.status == .done ? ActivityPalette.secondary : ActivityPalette.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if case .other(let raw) = item.status {
                Text(verbatim: raw)
                    .font(.system(size: 11))
                    .foregroundStyle(ActivityPalette.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(statusDescription))
    }

    private var shownTitle: String {
        item.status == .active ? item.activeTitle ?? item.title : item.title
    }

    private var glyph: String {
        switch item.status {
        case .done: "✓"
        case .active: "◉"
        case .pending, .other: "○"
        }
    }

    private var glyphColor: Color {
        switch item.status {
        case .done: ActivityPalette.secondary
        case .active: ShuttleTheme.accent
        case .pending, .other: ActivityPalette.muted
        }
    }

    private var statusDescription: String {
        switch item.status {
        case .done: "Done"
        case .active: "In progress"
        case .pending: "Not started"
        case .other(let raw): raw
        }
    }
}
