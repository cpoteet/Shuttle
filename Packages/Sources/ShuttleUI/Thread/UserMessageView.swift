import AppKit
import SwiftUI

struct UserMessageView: View {
    let text: String
    let attachments: [ThreadAttachment]
    let isCommand: Bool
    let isQueued: Bool
    let sentAt: Date?
    let skillNames: Set<String>
    let bytes: (ThreadAttachment) -> Data?
    let onOpenImage: (ThreadAttachment) -> Void

    static let footerHeight: CGFloat = 20

    @State private var hover: MessageHover

    init(text: String, attachments: [ThreadAttachment] = [], isCommand: Bool = false, isQueued: Bool,
         sentAt: Date? = nil, skillNames: Set<String> = [],
         bytes: @escaping (ThreadAttachment) -> Data? = { _ in nil },
         onOpenImage: @escaping (ThreadAttachment) -> Void = { _ in }, hover: MessageHover = MessageHover()) {
        self.text = text
        self.attachments = attachments
        self.isCommand = isCommand
        self.isQueued = isQueued
        self.sentAt = sentAt
        self.skillNames = skillNames
        self.bytes = bytes
        self.onOpenImage = onOpenImage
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
                    UserBubble(text: text, isCommand: isCommand, sentAt: sentAt, skillNames: skillNames) {
                        hover.copy(text)
                    }
                }
            }
            // An overlay, so hovering lays out no row; see docs/notes/implementation-notes.md#following-the-thread
            Color.clear
                .frame(height: Self.footerHeight)
                .overlay(alignment: .trailing) {
                    MessageFooter(text: text, isQueued: isQueued, sentAt: sentAt, hover: hover)
                }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .contentShape(Rectangle())
        .onHover { hover.isOver = $0 }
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
    @Bindable var hover: MessageHover

    var body: some View {
        HStack(spacing: 8) {
            if hover.isOver {
                if let sentAt { Text(verbatim: MessageTime.text(for: sentAt, now: Date())) }
                if !text.isEmpty { copyButton }
            }
            if isQueued { Text("Queued") }
        }
        .font(.system(size: 11.5))
        .foregroundStyle(ShuttleTheme.tertiaryText)
        .fixedSize()
        .hidesCopyMark($hover.copyMark)
    }

    private var copyButton: some View {
        Button { hover.copy(text) } label: {
            Image(systemName: hover.copyMark.isShown ? "checkmark" : "doc.on.doc")
                .foregroundStyle(hover.copyMark.isShown ? ShuttleTheme.added : ShuttleTheme.tertiaryText)
                .frame(width: 20, height: UserMessageView.footerHeight, alignment: .trailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Copy message")
        .accessibilityLabel(hover.copyMark.isShown ? "Copied" : "Copy message")
    }
}
