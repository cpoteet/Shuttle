// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/WorkSummaryView.swift, Apache License 2.0. Changed: rows from ThreadRow.work, Shuttle headline and live line, no file-edit rows (the changed-files card has them), Shuttle theme.

import ShuttleCore
import SwiftUI

struct WorkSummaryView: View {
    let summary: WorkSummary
    let items: [ThreadItem]
    let isRunning: Bool
    let isWaiting: Bool
    let streamingItemID: String?
    let startedAt: Date?
    let folder: URL

    @State private var isExpanded: Bool
    /// Where the pill begins in the thread.
    @State private var top: CGFloat = 0
    @Environment(\.rowToggleRelay) private var rowToggles
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(summary: WorkSummary, items: [ThreadItem], isRunning: Bool, isWaiting: Bool = false, streamingItemID: String?,
         startedAt: Date?, folder: URL, expanded: Bool = false) {
        self.summary = summary
        self.items = items
        self.isRunning = isRunning
        self.isWaiting = isWaiting
        self.streamingItemID = streamingItemID
        self.startedAt = startedAt
        self.folder = folder
        _isExpanded = State(initialValue: expanded)
    }

    var body: some View {
        PillRow(isPill: isRunning, startedAt: startedAt,
                spokenTime: { DurationText.format(milliseconds: $0) }, isExpanded: isExpanded) {
            StepsLayout(isPill: isRunning) {
                Button {
                    if isRunning, !isExpanded {
                        rowToggles?.onOpenPill(top)
                    } else {
                        rowToggles?.onToggle(!isExpanded)
                    }
                    withAnimation(Motion.move.move(reduceMotion: reduceMotion)) { isExpanded.toggle() }
                } label: {
                    label
                        .frame(maxWidth: isRunning ? .infinity : nil, alignment: .leading)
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
                    .padding(.top, isRunning ? 2 : 10)
                    .padding([.bottom, .trailing], isRunning ? 12 : 0)
                }
            }
        }
        .background {
            if isRunning {
                Color.clear.onGeometryChange(for: CGFloat.self) { $0.frame(in: .thread).minY } action: { top = $0 }
            }
        }
    }

    @ViewBuilder
    private var label: some View {
        if isRunning {
            PillLabel(tool: currentTool, isWaiting: isWaiting)
                .padding(.trailing, 7 + PillLook.chevron)
                .padding(PillLook.labelInsets)
                .frame(height: PillLook.height)
        } else {
            HStack(spacing: 7) {
                Text(verbatim: summary.headline.isEmpty ? Self.plainHeadline(of: items) : summary.headline)
                    .font(.system(size: TypeSize.detail))
                    .foregroundStyle(ShuttleTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                WorkChevron(isExpanded: isExpanded)
            }
            .padding(.vertical, 4)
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

    static func workingLine(tool: String?, elapsedMs: Int?, isWaiting: Bool = false) -> String {
        guard tool != nil || elapsedMs != nil || isWaiting else { return "Working…" }
        return ([isWaiting ? StepLabel.waiting : "Working", isWaiting ? nil : tool,
                 elapsedMs.map { DurationText.format(milliseconds: $0) }] as [String?])
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}

/// The line and, once it is open, the steps below it.
private struct StepsLayout: Layout {
    let isPill: Bool

    /// The line takes the width of the steps, so the chevron at a pill's end is part of its button.
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let offered = ProposedViewSize(width: proposal.width, height: nil)
        // Most rows of a long thread are a line alone: measured once.
        if !isPill, subviews.count == 1 { return subviews[0].sizeThatFits(offered) }
        let steps = subviews.dropFirst().map { $0.sizeThatFits(offered) }
        let line = min(subviews.first?.sizeThatFits(.unspecified).width ?? 0, proposal.width ?? .infinity)
        let height = (subviews.first?.sizeThatFits(offered).height ?? 0) + steps.reduce(0) { $0 + $1.height }
        return CGSize(width: steps.reduce(line) { max($0, $1.width) }, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let offered = ProposedViewSize(width: bounds.width, height: nil)
        if subviews.count == 1 { return subviews[0].place(at: bounds.origin, proposal: offered) }
        var y = bounds.minY
        for view in subviews {
            view.place(at: CGPoint(x: bounds.minX, y: y), proposal: offered)
            y += view.sizeThatFits(offered).height
        }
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
        case .user, .session:
            EmptyView()
        }
    }
}
