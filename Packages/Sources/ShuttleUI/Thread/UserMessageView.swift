import SwiftUI

struct UserMessageView: View {
    let text: String
    var attachments: [ThreadAttachment] = []
    var isCommand = false
    let isQueued: Bool
    var bytes: (ThreadAttachment) -> Data? = { _ in nil }
    var onOpenImage: (ThreadAttachment) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text("You")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ShuttleTheme.secondaryText)
                if isQueued {
                    Text("Queued")
                        .font(.system(size: 11.5))
                        .foregroundStyle(ShuttleTheme.tertiaryText)
                }
            }
            if !text.isEmpty {
                Text(verbatim: text)
                    .font(isCommand ? .system(size: 13.5, design: .monospaced) : .system(size: 15))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !attachments.isEmpty {
                AttachmentThumbnails(attachments: attachments, bytes: bytes, onOpen: onOpenImage)
                    .padding(.top, 6)
            }
        }
    }
}
