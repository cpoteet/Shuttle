import ShuttleCore
import SwiftUI

// See docs/notes/implementation-notes.md#side-chat
public struct SideChatPanel: View {
    let chat: SideChat
    private let note: String
    private let onAddToChat: (SideExchange) -> Void
    private let onContinue: () -> Void
    @FocusState private var isFocused: Bool

    /// `note` says what the agent knows and can do here.
    public init(chat: SideChat, note: String, onAddToChat: @escaping (SideExchange) -> Void, onContinue: @escaping () -> Void) {
        self.chat = chat
        self.note = note
        self.onAddToChat = onAddToChat
        self.onContinue = onContinue
    }

    public var body: some View {
        VStack(spacing: 0) {
            if chat.entries.isEmpty {
                intro
            } else {
                exchanges
            }
            footer
        }
        .onAppear { isFocused = true }
    }

    private var intro: some View {
        VStack(spacing: 6) {
            Text("Ask about this conversation")
                .font(.system(size: 14, weight: .semibold))
            Text(verbatim: (note.isEmpty ? "" : note + " ") + "Nothing is added to the main conversation.")
                .font(.system(size: 12.5))
                .foregroundStyle(ActivityPalette.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: 300)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(20)
    }

    private var exchanges: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ForEach(chat.entries) { entry in
                    SideChatEntryView(entry: entry, onAddToChat: onAddToChat)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !chat.exchanges.isEmpty {
                Button("Continue as its own session", action: onContinue)
                    .buttonStyle(ActivityLinkButtonStyle())
                    .help("Open a copy of this conversation that can use files and tools")
                    .padding(.horizontal, 2)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Ask a side question", text: Bindable(chat).draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .lineLimit(1...6)
                    .focused($isFocused)
                    .onSubmit(send)
                    .padding(.vertical, 5)
                sendButton
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
            .background(ActivityPalette.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(ActivityPalette.outline))
        }
        .padding(EdgeInsets(top: 10, leading: 14, bottom: 14, trailing: 14))
    }

    @ViewBuilder private var sendButton: some View {
        if chat.isWaiting {
            Button { chat.stop() } label: {
                Image(systemName: "stop.fill").font(.system(size: 10))
            }
            .buttonStyle(ComposerSendButtonStyle())
            .help("Stop the answer")
            .accessibilityLabel("Stop the answer")
        } else {
            Button(action: send) {
                Image(systemName: "arrow.up").font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(ComposerSendButtonStyle())
            .disabled(chat.draft.allSatisfy(\.isWhitespace))
            .help("Ask")
            .accessibilityLabel("Ask")
        }
    }

    private func send() {
        chat.sendDraft()
        isFocused = true
    }
}

private struct SideChatEntryView: View {
    let entry: SideChat.Entry
    let onAddToChat: (SideExchange) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TrailingBubbleLayout {
                Text(verbatim: entry.question)
                    .font(.system(size: 13.5))
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(ShuttleTheme.bubble, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .accessibilityLabel(Text(verbatim: "You asked: " + entry.question))
            }
            switch entry.state {
            case .waiting:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Answering…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(ActivityPalette.secondary)
                }
            case .answered(let answer):
                MarkdownView(answer)
                HStack(spacing: 14) {
                    Button("Add to chat") { onAddToChat(SideExchange(question: entry.question, answer: answer)) }
                        .help("Put this answer in the main message box")
                    Button("Copy") { copy(answer) }
                }
                .buttonStyle(ActivityLinkButtonStyle())
            case .failed(let reason):
                Text(verbatim: reason)
                    .font(.system(size: 12.5))
                    .foregroundStyle(ActivityPalette.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

public enum SideChatText {
    public static func quoted(_ exchange: SideExchange) -> String {
        let question = exchange.question.split(separator: "\n", omittingEmptySubsequences: false)
            .map { "> \($0)" }.joined(separator: "\n")
        return "From a side chat:\n\(question)\n\n\(exchange.answer)\n\n"
    }

    public static func opening(_ exchanges: [SideExchange]) -> String {
        "I asked about this conversation in a side chat:\n\n" + exchanges.map {
            "Question: \($0.question)\nAnswer: \($0.answer)"
        }.joined(separator: "\n\n") + "\n\n"
    }

    public static func title(_ exchanges: [SideExchange]) -> String {
        let line = exchanges.first?.question.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.isEmpty ? "Side chat" : "Side chat: " + line.prefix(60)
    }
}
