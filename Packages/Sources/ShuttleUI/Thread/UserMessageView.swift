import AppKit
import SwiftUI

/// For a message that waits behind what the agent is running.
enum SendNowState: Equatable, Sendable { case offered, sending }

struct UserMessageView: View {
    let text: String
    let attachments: [ThreadAttachment]
    let isCommand: Bool
    let isQueued: Bool
    let sentAt: Date?
    let skillNames: Set<String>
    let bytes: (ThreadAttachment) -> Data?
    let onOpenImage: (ThreadAttachment) -> Void
    let sendNow: SendNowState?
    let onSendNow: () -> Void
    /// Set for the message sent last.
    let flight: SendFlight?
    let id: UUID?
    /// nil where the message can't be forked from or edited.
    let onFork: (() -> Void)?
    let onEdit: (() -> Void)?
    let isFound: Bool

    static let footerHeight: CGFloat = 20

    @State private var hover: MessageHover

    init(text: String, attachments: [ThreadAttachment] = [], isCommand: Bool = false, isQueued: Bool,
         sentAt: Date? = nil, skillNames: Set<String> = [],
         bytes: @escaping (ThreadAttachment) -> Data? = { _ in nil },
         onOpenImage: @escaping (ThreadAttachment) -> Void = { _ in }, sendNow: SendNowState? = nil,
         onSendNow: @escaping () -> Void = {}, flight: SendFlight? = nil, id: UUID? = nil,
         onFork: (() -> Void)? = nil, onEdit: (() -> Void)? = nil, isFound: Bool = false,
         hover: MessageHover = MessageHover()) {
        self.text = text
        self.attachments = attachments
        self.isCommand = isCommand
        self.isQueued = isQueued
        self.sentAt = sentAt
        self.skillNames = skillNames
        self.bytes = bytes
        self.onOpenImage = onOpenImage
        self.sendNow = sendNow
        self.onSendNow = onSendNow
        self.flight = flight
        self.id = id
        self.onFork = onFork
        self.onEdit = onEdit
        self.isFound = isFound
        _hover = State(initialValue: hover)
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            if !attachments.isEmpty {
                AttachmentThumbnails(attachments: attachments, alignment: .trailing, bytes: bytes,
                                     onOpen: onOpenImage)
                    .padding(.bottom, text.isEmpty ? 0 : 6)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("You attached")
            }
            if !text.isEmpty {
                TrailingBubbleLayout {
                    if isFound {
                        bubble.overlay {
                            UserBubble.shape.strokeBorder(FoundOutline.color, lineWidth: FoundOutline.width)
                                .transition(.opacity)
                        }
                    } else {
                        bubble
                    }
                }
            }
            // An overlay, so hovering lays out no row; see docs/notes/implementation-notes.md#following-the-thread
            Color.clear
                .frame(height: Self.footerHeight)
                .overlay(alignment: .trailing) {
                    MessageFooter(text: text, isQueued: isQueued, sentAt: sentAt, sendNow: sendNow,
                                  onSendNow: onSendNow, onFork: onFork, onEdit: onEdit, hover: hover)
                }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .contentShape(Rectangle())
        .onHover { hover.isOver = $0 }
        .modifier(RisesInPlace(flight: flight, id: id))
    }

    private var bubble: some View {
        UserBubble(text: text, isCommand: isCommand, sentAt: sentAt, skillNames: skillNames,
                   onFork: onFork, onEdit: onEdit) {
            hover.copy(text)
        }
        .modifier(FlightTarget(flight: flight, id: id, isCommand: isCommand, skillNames: skillNames))
    }

    static func copy(_ text: String, to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

/// Read only by the footer: a row that read it would be laid out again on every hover.
@MainActor @Observable
final class MessageHover {
    var isOver: Bool
    fileprivate var copyMark = CopyMark()

    init(isOver: Bool = false) {
        self.isOver = isOver
    }

    func copy(_ text: String) {
        UserMessageView.copy(text)
        copyMark.show()
    }
}

private struct MessageFooter: View {
    let text: String
    let isQueued: Bool
    let sentAt: Date?
    let sendNow: SendNowState?
    let onSendNow: () -> Void
    let onFork: (() -> Void)?
    let onEdit: (() -> Void)?
    @Bindable var hover: MessageHover

    var body: some View {
        HStack(spacing: 8) {
            if hover.isOver {
                if let sentAt { Text(verbatim: MessageTime.text(for: sentAt, now: Date())) }
                if let onFork {
                    FooterButton(symbol: "arrow.triangle.branch", label: "Fork from this message", action: onFork)
                        .help("Fork: a new session with everything before this message, to ask it differently")
                }
                if let onEdit {
                    FooterButton(symbol: "pencil", label: "Edit message", action: onEdit)
                        .help("Edit: replaces this message and everything after it")
                }
                if !text.isEmpty { copyButton }
            }
            if isQueued { Text(sendNow == .sending ? "Sending…" : "Queued") }
            if isQueued, sendNow == .offered { sendNowButton }
        }
        .font(.system(size: TypeSize.small))
        .foregroundStyle(ShuttleTheme.tertiaryText)
        .fixedSize()
        .hidesCopyMark($hover.copyMark)
    }

    private var sendNowButton: some View {
        Button(action: onSendNow) {
            Text("Send now")
                .fontWeight(.medium)
                .foregroundStyle(ShuttleTheme.accent)
                .frame(height: UserMessageView.footerHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Have this read now. A command that is running goes on in the background.")
    }

    private var copyButton: some View {
        FooterButton(symbol: hover.copyMark.isShown ? "checkmark" : "doc.on.doc",
                     label: hover.copyMark.isShown ? "Copied" : "Copy message",
                     color: hover.copyMark.isShown ? ShuttleTheme.added : ShuttleTheme.tertiaryText) {
            hover.copy(text)
        }
        .help("Copy message")
    }
}
