// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/WorkSummaryView.swift, Apache License 2.0. Changed: rows from ThreadRow.work, Shuttle headline and live line, no file-edit rows (the changed-files card has them), Shuttle theme.

import ShuttleCore
import SwiftUI

struct WorkSummaryView: View {
    let summary: WorkSummary
    let items: [ThreadItem]
    let isRunning: Bool
    let streamingItemID: String?
    let startedAt: Date?
    let folder: URL

    @State private var isExpanded: Bool
    @Environment(\.rowToggleRelay) private var rowToggles
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(summary: WorkSummary, items: [ThreadItem], isRunning: Bool, streamingItemID: String?, startedAt: Date?,
         folder: URL, expanded: Bool = false) {
        self.summary = summary
        self.items = items
        self.isRunning = isRunning
        self.streamingItemID = streamingItemID
        self.startedAt = startedAt
        self.folder = folder
        _isExpanded = State(initialValue: expanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                rowToggles?.onToggle(!isExpanded)
                withAnimation(Motion.move.move(reduceMotion: reduceMotion)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 7) {
                    if isRunning { PulseRingView() }
                    label
                        .font(.system(size: TypeSize.detail))
                        .foregroundStyle(ShuttleTheme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.symbol(9, .semibold))
                        .foregroundStyle(ShuttleTheme.tertiaryText)
                        .frame(width: 10)
                }
                .padding(.vertical, isRunning ? 6 : 4)
                .padding(.horizontal, isRunning ? 12 : 0)
                .background {
                    if isRunning {
                        Corner.shape(Corner.row).fill(ShuttleTheme.rowBackground)
                            .strokeBorder(ShuttleTheme.hairline, lineWidth: 0.5)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(Text(isExpanded ? "Expanded" : "Collapsed"))

            if isExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(items) { item in
                        WorkItemView(item: item, isRunning: isRunning, isStreaming: item.id == streamingItemID)
                    }
                }
                .padding(.leading, 12)
            }
        }
    }

    @ViewBuilder
    private var label: some View {
        if isRunning {
            WorkingLabel(tool: currentTool, startedAt: startedAt)
        } else {
            Text(verbatim: summary.headline.isEmpty ? Self.plainHeadline(of: items) : summary.headline)
        }
    }

    /// For work that counts as nothing.
    static func plainHeadline(of items: [ThreadItem]) -> String {
        items.allSatisfy { if case .thinking = $0 { true } else { false } } ? "Thinking" : "Work details"
    }

    private var currentTool: String? { Self.currentTool(in: items, folder: folder) }

    /// The tool still waiting for its result, else the last one.
    static func currentTool(in items: [ThreadItem], folder: URL) -> String? {
        var last: ToolCall?
        for case .tool(let call, let result) in items.reversed() {
            if result == nil { return label(of: call, folder: folder) }
            if last == nil { last = call }
        }
        return last.map { label(of: $0, folder: folder) }
    }

    private static func label(of call: ToolCall, folder: URL) -> String {
        if let path = call.filePath, call.summary == path { return FilePaths.display(path, in: folder) }
        return call.summary.isEmpty ? call.name : call.summary
    }

    static func workingLine(tool: String?, elapsedMs: Int?) -> String {
        guard tool != nil || elapsedMs != nil else { return "Working…" }
        return (["Working", tool, elapsedMs.map { DurationText.format(milliseconds: $0) }] as [String?])
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}

/// The work row's and the footer's line, with a time that counts up each second.
struct WorkingLabel: View {
    var tool: String?
    let startedAt: Date?

    var body: some View {
        if let startedAt {
            TimelineView(.periodic(from: startedAt, by: 1)) { context in
                Text(verbatim: WorkSummaryView.workingLine(
                    tool: tool, elapsedMs: Self.milliseconds(since: startedAt, now: context.date)))
            }
        } else {
            Text(verbatim: WorkSummaryView.workingLine(tool: tool, elapsedMs: nil))
        }
    }

    private static func milliseconds(since start: Date, now: Date) -> Int {
        max(0, Int(now.timeIntervalSince(start) * 1_000))
    }
}

struct WorkItemView: View {
    let item: ThreadItem
    let isRunning: Bool
    let isStreaming: Bool

    var body: some View {
        switch item {
        case .assistant(_, let text):
            MarkdownView(text, isStreaming: isStreaming)
                .textSelection(.enabled)
                .foregroundStyle(ShuttleTheme.secondaryText)
        case .thinking(_, let text, let durationMs):
            ThinkingRowView(text: text, durationMs: durationMs, isStreaming: isStreaming)
        case .tool(let call, let result):
            ToolRowView(call: call, result: result, isRunning: isRunning)
        case .notice(_, let kind, let text):
            NoticeRowView(kind: kind, text: text)
        case .commandOutput(_, let text):
            CommandOutputView(text: text)
        case .user:
            EmptyView()
        }
    }
}
