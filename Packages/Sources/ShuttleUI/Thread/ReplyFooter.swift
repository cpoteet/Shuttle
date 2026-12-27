import SwiftUI

/// Which reply the pointer is over. Read only by the footers, as `MessageHover` is.
@MainActor @Observable
final class ReplyHover {
    private(set) var turnID: String?
    @ObservationIgnored private var leaving: Task<Void, Never>?

    init(turnID: String? = nil) {
        self.turnID = turnID
    }

    func enter(_ id: String) {
        leaving?.cancel()
        if turnID != id { turnID = id }
    }

    /// Late enough to cross the gap to the reply's next row.
    func leave(_ id: String) {
        guard turnID == id else { return }
        leaving?.cancel()
        leaving = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            if !Task.isCancelled { self?.turnID = nil }
        }
    }
}

extension View {
    /// `turnID` is nil on a row that belongs to no finished reply.
    func shows(footerOf turnID: String?, in hover: ReplyHover) -> some View {
        onHover { isOver in
            guard let turnID else { return }
            if isOver { hover.enter(turnID) } else { hover.leave(turnID) }
        }
    }
}

struct ReplyFooter: View {
    let turnID: String
    let hover: ReplyHover
    /// nil for a reply without text.
    let onCopy: (() -> Void)?
    let onFork: () -> Void

    /// Pulls the icons up to the reply; the thread's rows are further apart.
    private static let lift: CGFloat = 12

    var body: some View {
        // An overlay, so hovering lays out no row; see docs/notes/implementation-notes.md#following-the-thread
        Color.clear
            .frame(height: UserMessageView.footerHeight)
            .overlay(alignment: .leading) {
                ReplyIcons(turnID: turnID, hover: hover, onCopy: onCopy, onFork: onFork)
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("End of reply")
            .accessibilityActions {
                if let onCopy { Button("Copy Reply", action: onCopy) }
                Button("Fork from Here", action: onFork)
            }
            .padding(.top, -Self.lift)
    }
}

private struct ReplyIcons: View {
    let turnID: String
    let hover: ReplyHover
    let onCopy: (() -> Void)?
    let onFork: () -> Void

    @State private var copyMark = CopyMark()

    var body: some View {
        HStack(spacing: 8) {
            if hover.turnID == turnID {
                if let onCopy {
                    FooterButton(symbol: copyMark.isShown ? "checkmark" : "doc.on.doc",
                                 label: copyMark.isShown ? "Copied" : "Copy reply", alignment: .leading,
                                 color: copyMark.isShown ? ShuttleTheme.added : ShuttleTheme.tertiaryText) {
                        onCopy()
                        copyMark.show()
                    }
                    .help("Copy reply")
                }
                FooterButton(symbol: "arrow.triangle.branch", label: "Fork from here", alignment: .leading,
                             action: onFork)
                    .help("Fork from here: a new session with everything up to this reply")
            }
        }
        .fixedSize()
        .hidesCopyMark($copyMark)
    }
}

/// A small icon under a message or a reply.
struct FooterButton: View {
    let symbol: String
    let label: String
    var alignment = Alignment.trailing
    var color = ShuttleTheme.tertiaryText
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: TypeSize.small))
                .foregroundStyle(color)
                .frame(width: 20, height: UserMessageView.footerHeight, alignment: alignment)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
