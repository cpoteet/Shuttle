// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/ThinkingBlockView.swift, Apache License 2.0. Changed: reads a thinking item, DurationText label, no redacted state, no copy button, Shuttle theme.

import SwiftUI

struct ThinkingRowView: View {
    let text: String
    let durationMs: Int?
    let isStreaming: Bool

    @State private var isExpanded: Bool
    @Environment(\.rowToggleRelay) private var rowToggles
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(text: String, durationMs: Int?, isStreaming: Bool, expanded: Bool = false) {
        self.text = text
        self.durationMs = durationMs
        self.isStreaming = isStreaming
        _isExpanded = State(initialValue: expanded)
    }

    private var isThinking: Bool { isStreaming && durationMs == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if isExpanded, !text.isEmpty { content }
        }
    }

    private var header: some View {
        Button {
            rowToggles?.onToggle(!isExpanded)
            withAnimation(Motion.move.move(reduceMotion: reduceMotion)) { isExpanded.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "brain")
                    .font(.symbol(11))
                Text(verbatim: label)
                    .font(.system(size: TypeSize.detail, weight: .medium))
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.symbol(9, .semibold))
                    .foregroundStyle(ShuttleTheme.tertiaryText)
            }
            .foregroundStyle(ShuttleTheme.secondaryText)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(Text(isExpanded ? "Expanded" : "Collapsed"))
    }

    private var label: String {
        if isThinking { return "Thinking…" }
        if let durationMs { return "Thought for " + DurationText.format(milliseconds: durationMs) }
        return "Thought"
    }

    private var content: some View {
        HStack(alignment: .top, spacing: 10) {
            Rectangle()
                .fill(ShuttleTheme.hairline)
                .frame(width: 2)
            MarkdownView(text, isStreaming: isThinking)
                .environment(\.commandRunner, nil)
                .foregroundStyle(ShuttleTheme.secondaryText)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 5)
        .padding(.vertical, 6)
    }
}
