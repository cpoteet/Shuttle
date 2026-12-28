import SwiftUI

/// What a choice of "Show tool activity" does to a turn. Drawn for Settings, not the thread's own view.
struct ToolActivitySample: View {
    let density: ThreadDensity

    private var steps: [(name: String, code: String)] {
        switch density {
        case .full: [("Thought for 4s", ""), ("Read", "DateFormat.swift"), ("Ran", "swift test --filter DateTests")]
        case .summary: [("Worked 38s", "")]
        case .answersOnly: []
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(verbatim: "Why does the date test fail?")
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(ActivityPalette.bubble, in: Corner.shape(Corner.block))
                .frame(maxWidth: .infinity, alignment: .trailing)
            ForEach(steps, id: \.name) { step in
                HStack(spacing: 7) {
                    Image(systemName: "chevron.right").font(.symbol(8, .semibold))
                    Text(verbatim: step.name)
                    if !step.code.isEmpty {
                        Text(verbatim: step.code).font(.system(size: TypeSize.small, design: .monospaced))
                    }
                }
                .foregroundStyle(ActivityPalette.secondary)
            }
            Text(verbatim: "The test assumes your Mac’s time zone.")
        }
        .font(.system(size: TypeSize.detail))
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(height: 154, alignment: .top)
        .background(ActivityPalette.window, in: Corner.shape(Corner.row))
        .overlay { Corner.shape(Corner.row).strokeBorder(ActivityPalette.outline) }
        .accessibilityHidden(true)
    }
}
