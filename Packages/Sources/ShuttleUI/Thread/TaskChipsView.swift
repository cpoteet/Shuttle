import SwiftUI

// See docs/notes/implementation-notes.md#task-chips
struct TaskChipsView: View {
    let chips: [TaskChip]
    let onShow: (String) -> Void

    var body: some View {
        WrappingRow(spacing: 8, maxItemWidth: 320) {
            ForEach(chips) { chip in
                Button { onShow(chip.id) } label: { TaskChipLabel(chip: chip) }
                    .buttonStyle(.plain)
            }
        }
    }
}

private struct TaskChipLabel: View {
    let chip: TaskChip
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            ActivitySpinner()
            Text(verbatim: chip.title)
                .foregroundStyle(ActivityPalette.taskChipText)
                .lineLimit(1)
                .truncationMode(.middle)
            if let startedAt = chip.startedAt {
                TimelineView(.periodic(from: startedAt, by: 1)) { context in
                    Text(verbatim: ActivityFormat.elapsed(seconds: context.date.timeIntervalSince(startedAt)))
                        .monospacedDigit()
                        .foregroundStyle(ActivityPalette.taskChipElapsed)
                }
            }
        }
        .font(.system(size: TypeSize.detail))
        .padding(.horizontal, 12)
        .frame(height: 30)
        .hoverFill(ActivityPalette.taskChip.opacity(isHovered ? 0.8 : 1), in: Capsule(), isHovered: isHovered)
        .contentShape(Capsule())
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
    }
}
