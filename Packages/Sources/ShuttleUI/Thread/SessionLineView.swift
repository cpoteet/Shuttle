import ShuttleCore
import SwiftUI

// See docs/notes/implementation-notes.md#session-lines
struct SessionLineView: View {
    let line: SessionLine
    let isLinked: Bool
    let onOpen: () -> Void
    /// nil when there is nothing to continue.
    let onContinue: (() -> Void)?

    private static let iconWidth: CGFloat = 14
    private static let gap: CGFloat = 5

    @State private var isExpanded: Bool
    @State private var isNameHovered = false
    @State private var hasContinued = false
    @Environment(\.rowToggleRelay) private var rowToggles
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(line: SessionLine, isLinked: Bool = false, isNew: Bool = false, expanded: Bool? = nil,
         onOpen: @escaping () -> Void = {}, onContinue: (() -> Void)? = nil) {
        self.line = line
        self.isLinked = isLinked
        self.onOpen = onOpen
        self.onContinue = onContinue
        _isExpanded = State(initialValue: expanded ?? SessionLineText.startsOpen(line, isNew: isNew))
    }

    private var text: SessionLineText { SessionLineText(line) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let explanation = text.explanation {
                Text(verbatim: explanation)
                    .font(.system(size: TypeSize.small))
                    .foregroundStyle(ShuttleTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 3)
                    .padding(.leading, text.isProblem ? Self.iconWidth + Self.gap : 0)
            }
            if isExpanded, text.canOpen { content }
            if let onContinue, !hasContinued {
                Button("Continue") {
                    hasContinued = true
                    onContinue()
                }
                .padding(.top, 6)
                .padding(.leading, Self.iconWidth + Self.gap)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        HStack(spacing: Self.gap) {
            if text.isProblem {
                Image(systemName: "exclamationmark.triangle")
                    .font(.symbol(11))
                    .foregroundStyle(ShuttleTheme.warning)
                    .frame(width: Self.iconWidth)
                    .accessibilityHidden(true)
            }
            sentence
            if text.canOpen { arrow }
        }
        .font(.system(size: TypeSize.detail))
        .foregroundStyle(ShuttleTheme.secondaryText)
        .padding(.vertical, 3)
    }

    private var sentence: some View {
        HStack(spacing: 0) {
            if !text.before.isEmpty { words(text.before) }
            if let name = text.name {
                if isLinked {
                    Button(action: onOpen) { nameText(name, isUnderlined: isNameHovered) }
                        .buttonStyle(.plain)
                        .pointerStyle(.link)
                        .onHover { isNameHovered = $0 }
                        .help("Open this session")
                        .accessibilityLabel(Text(verbatim: "Open " + name))
                } else {
                    nameText(name).accessibilityHidden(true)
                }
            }
            if !text.after.isEmpty {
                words(text.after).accessibilityHidden(!text.before.isEmpty)
            }
        }
    }

    /// Reads as the whole sentence, and opens the text as the arrow does.
    @ViewBuilder
    private func words(_ words: String) -> some View {
        if text.canOpen {
            Button(action: toggle) { Text(verbatim: words).fixedSize().contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: text.sentence))
                .accessibilityValue(Text(isExpanded ? "Expanded" : "Collapsed"))
        } else {
            Text(verbatim: words)
                .fixedSize()
                .accessibilityLabel(Text(verbatim: text.sentence))
        }
    }

    private func nameText(_ name: String, isUnderlined: Bool = false) -> some View {
        Text(verbatim: name)
            .fontWeight(.medium)
            .underline(isUnderlined)
            .foregroundStyle(isLinked ? ShuttleTheme.text : ShuttleTheme.secondaryText)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    private var arrow: some View {
        Button(action: toggle) {
            Image(systemName: "chevron.right")
                .font(.symbol(9, .semibold))
                .foregroundStyle(ShuttleTheme.tertiaryText)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: 14, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHidden(true)
    }

    private func toggle() {
        rowToggles?.onToggle(!isExpanded)
        withAnimation(Motion.move.move(reduceMotion: reduceMotion)) { isExpanded.toggle() }
    }

    private var content: some View {
        HStack(alignment: .top, spacing: 10) {
            Rectangle()
                .fill(ShuttleTheme.hairline)
                .frame(width: 2)
            VStack(alignment: .leading, spacing: 10) {
                if let reason = text.reason {
                    Text(verbatim: reason)
                        .font(.system(size: TypeSize.body))
                        .foregroundStyle(ShuttleTheme.warning)
                }
                if let body = text.body { MarkdownView(body) }
            }
            .foregroundStyle(ShuttleTheme.secondaryText)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 5)
        .padding(.vertical, 6)
    }
}

/// What a line about another session says, with the session's name on its own so that it can be a link.
nonisolated struct SessionLineText: Equatable {
    let before: String
    let name: String?
    let after: String
    /// Always shown.
    var explanation: String?
    /// Why a message wasn't delivered; shown with the text.
    var reason: String?
    var body: String?
    var isProblem = false

    var sentence: String { before + (name ?? "") + after }
    var canOpen: Bool { reason != nil || body != nil }

    init(_ line: SessionLine) {
        body = Self.nonBlank(line.text)
        switch line.kind {
        case .received: (before, name, after) = ("Message from ", line.name, "")
        case .sent(failure: nil): (before, name, after) = ("Message to ", line.name, "")
        case .sent(let failure?):
            (before, name, after) = ("Message to ", line.name, " wasn't delivered")
            reason = Self.nonBlank(failure)
            isProblem = true
        case .started: (before, name, after) = ("Started ", line.name, "")
        case .brief: (before, name, after) = ("Brief from ", line.name, "")
        case .finished: (before, name, after) = ("", line.name, " finished a turn")
        case .failed:
            (before, name, after) = ("", line.name, " stopped with an error")
            isProblem = true
        case .held:
            (before, name, after) = ("Message from ", line.name, " is on hold")
            explanation = "The two sessions have different permission modes, so it wasn't read. "
                + "Give both the same mode, then have it sent again."
            isProblem = true
        case .paused:
            (before, name, after) = ("Shuttle paused these sessions", nil, "")
            explanation = "They kept setting each other off without a word from you."
            isProblem = true
        }
    }

    /// A short brief that wasn't seen before can be read at once.
    static func startsOpen(_ line: SessionLine, isNew: Bool) -> Bool {
        line.kind == .brief && isNew && line.text.count <= 600
            && line.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count <= 10
    }

    private static func nonBlank(_ text: String) -> String? {
        text.allSatisfy(\.isWhitespace) ? nil : text
    }
}
