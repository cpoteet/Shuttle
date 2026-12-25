import ShuttleCore
import SwiftUI

struct ChecklistSection: View {
    let checklist: Checklist
    let isWorking: Bool
    @Binding var isCollapsed: Bool

    nonisolated static func isShown(_ checklist: Checklist?) -> Bool {
        !(checklist?.items.isEmpty ?? true)
    }

    var body: some View {
        let list = ChecklistRows(checklist, isWorking: isWorking)
        VStack(alignment: .leading, spacing: 8) {
            ActivitySectionHeader(title: "Checklist", isCollapsed: $isCollapsed) {
                Text(verbatim: list.progress)
                    .font(.system(size: TypeSize.small).monospacedDigit())
                    .foregroundStyle(ActivityPalette.secondary)
            }
            if !isCollapsed {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(list.rows) { row in
                        ChecklistRowView(row: row)
                    }
                    if let closingLine = list.closingLine {
                        Text(verbatim: closingLine)
                            .font(.system(size: TypeSize.small))
                            .foregroundStyle(ActivityPalette.secondary)
                            .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 4)
            }
        }
    }
}

private struct ChecklistRowView: View {
    let row: ChecklistRows.Row

    private static let titleLineHeight: CGFloat = 16

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            mark
                .frame(width: 16, height: Self.titleLineHeight)
                .accessibilityHidden(true)
            Text(verbatim: row.title)
                .font(.system(size: TypeSize.body))
                .foregroundStyle(isFullStrength ? ActivityPalette.text : ActivityPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if case .other(let raw) = row.mark {
                Text(verbatim: raw)
                    .font(.system(size: TypeSize.small))
                    .foregroundStyle(ActivityPalette.secondary)
                    .lineLimit(1)
                    .frame(height: Self.titleLineHeight)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(verbatim: row.mark.spoken))
    }

    private var isFullStrength: Bool {
        row.mark == .running || row.mark == .stalled
    }

    @ViewBuilder
    private var mark: some View {
        switch row.mark {
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .resizable()
                .frame(width: 12, height: 12)
                .foregroundStyle(ActivityPalette.secondary)
        case .running:
            ActivitySpinner()
        case .stalled:
            circle(StrokeStyle(lineWidth: 1.4))
        case .pending, .other:
            circle(StrokeStyle(lineWidth: 1.2, dash: [2.4, 1.84]))
        }
    }

    private func circle(_ style: StrokeStyle) -> some View {
        Circle()
            .inset(by: style.lineWidth / 2)
            .stroke(ActivityPalette.secondary, style: style)
            .frame(width: 12, height: 12)
    }
}
