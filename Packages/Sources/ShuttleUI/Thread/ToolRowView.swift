// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/ToolResultView.swift, Apache License 2.0. Changed: icons by ToolKind, input and result text from ToolCall and ToolResult, denied line, pictures as thumbnails, no edit-diff, terminal or Codex branches, Shuttle theme.

import ShuttleCore
import SwiftUI

struct ToolRowView: View {
    let call: ToolCall
    let result: ToolResult?
    let isRunning: Bool

    @State private var isExpanded: Bool
    @Environment(\.rowToggleRelay) private var rowToggles
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.agentName) private var agentName
    @Environment(\.imageRelay) private var imageRelay

    init(call: ToolCall, result: ToolResult?, isRunning: Bool, expanded: Bool = false) {
        self.call = call
        self.result = result
        self.isRunning = isRunning
        _isExpanded = State(initialValue: expanded)
    }

    private var input: String? { Self.nonEmpty(call.input) }
    private var output: String? { Self.nonEmpty(result?.text) }
    private var isError: Bool { result?.isError == true }
    private var isDenied: Bool { result?.refusedBy != nil }
    private var canExpand: Bool { input != nil || output != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if canExpand {
                Button {
                    rowToggles?.onToggle(!isExpanded)
                    withAnimation(Motion.move.move(reduceMotion: reduceMotion)) { isExpanded.toggle() }
                } label: {
                    header.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                header.accessibilityElement(children: .combine)
            }

            if let refuser = result?.refusedBy {
                Text(verbatim: Self.refusal(by: refuser, agentName: agentName))
                    .font(.system(size: TypeSize.small))
                    .foregroundStyle(ShuttleTheme.warning)
            }

            if isExpanded {
                if let input { detail(input, color: .primary) }
                if let output { detail(output, color: isError && !isDenied ? ShuttleTheme.error : .primary) }
            }

            if let images = result?.images, !images.isEmpty {
                AttachmentThumbnails(attachments: images.map(ThreadAttachment.init),
                                     bytes: { Self.bytes(of: $0, in: images) }) { image in
                    imageRelay?.onOpen(image, ImageSource(image, bytes: { Self.bytes(of: image, in: images) }))
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(ShuttleTheme.rowBackground, in: ShuttleTheme.blockShape)
        .overlay(ShuttleTheme.blockShape.strokeBorder(borderColor, lineWidth: 0.5))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: Self.symbol(for: call.kind))
                .font(.symbol(12, .medium))
                .foregroundStyle(ShuttleTheme.secondaryText)
                .frame(width: 16, height: 16)
            Text(verbatim: call.name)
                .font(.system(size: TypeSize.body, weight: .medium))
                .layoutPriority(1)
            if let summary = Self.shownSummary(of: call) {
                Text(verbatim: summary)
                    .font(.system(size: TypeSize.detail))
                    .foregroundStyle(ShuttleTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if let outcome = Self.outcome(of: call, result: result) {
                Text(verbatim: outcome)
                    .font(.system(size: TypeSize.detail))
                    .foregroundStyle(ShuttleTheme.secondaryText)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            status
            if canExpand {
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.symbol(9, .semibold))
                    .foregroundStyle(ShuttleTheme.tertiaryText)
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        if isError && !isDenied {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.symbol(12))
                .foregroundStyle(ShuttleTheme.error)
                .accessibilityLabel(Text("Failed"))
        } else if result == nil && isRunning {
            ProgressView()
                .controlSize(.mini)
                .accessibilityLabel(Text("Running"))
        }
    }

    private var borderColor: Color {
        isError && !isDenied ? ShuttleTheme.error.opacity(0.5) : ShuttleTheme.hairline
    }

    private func detail(_ text: String, color: Color) -> some View {
        CappedScrollText(text: text, color: color)
            .padding(8)
            .background(ShuttleTheme.codeBackground, in: Corner.shape(Corner.row))
    }

    private static func bytes(of image: ThreadAttachment, in images: [Attachment]) -> Data? {
        images.first { $0.id == image.id }?.data
    }

    static func refusal(by refuser: Refuser, agentName: String) -> String {
        switch refuser {
        case .user: "You denied this"
        case .agent: "Refused by \(agentName.isEmpty ? "the agent" : agentName)"
        case .hook: "Refused by a hook"
        case .unknown: "Declined"
        }
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.allSatisfy(\.isWhitespace) else { return nil }
        return text
    }

    static func outcome(of call: ToolCall, result: ToolResult?) -> String? {
        let git = WorkSummary.parts(of: (result?.gitActions ?? []) + call.subagentGitActions)
        return nonEmpty(((call.workTitle.map { [$0] } ?? []) + git).joined(separator: " · "))
    }

    static func shownSummary(of call: ToolCall) -> String? {
        call.summary.isEmpty || call.summary == call.name ? nil : call.summary
    }

    static func symbol(for kind: ToolKind) -> String {
        switch kind {
        case .read: "doc.text"
        case .edit: "pencil"
        case .command: "terminal"
        case .search: "magnifyingglass"
        case .fetch: "globe"
        case .subagent: "cpu"
        case .question: "questionmark.bubble"
        case .plan: "list.bullet.clipboard"
        case .checklist: "checklist"
        case .image: "photo"
        case .sentFiles: "paperclip"
        case .drawing: "paintbrush"
        case .other: "wrench.and.screwdriver"
        }
    }
}

extension EnvironmentValues {
    /// The program behind the agent of the thread a row is in.
    @Entry var agentName = ""
}

struct CappedScrollText: View {
    let text: String
    let color: Color
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            Text(verbatim: text)
                .font(.system(size: TypeSize.code, design: .monospaced))
                .foregroundStyle(color)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .frame(height: min(max(contentHeight, 16), 200))
    }
}
