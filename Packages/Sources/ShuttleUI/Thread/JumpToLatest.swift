import Observation
import SwiftUI

/// Read only by the button, so a scroll never rebuilds the thread.
@MainActor @Observable
final class ThreadEnd {
    private(set) var isAway = false
    private(set) var hasNews = false

    func update(isAway: Bool) {
        if self.isAway != isAway { self.isAway = isAway }
        if !isAway, hasNews { hasNews = false }
    }

    func newsArrived() {
        if isAway, !hasNews { hasNews = true }
    }
}

// See docs/notes/implementation-notes.md#jump-to-latest
struct JumpToLatest: View {
    let end: ThreadEnd
    let onJump: () -> Void

    @Environment(\.widthUnderPanel) private var widthUnderPanel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if end.isAway {
                Button(action: onJump) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(JumpButtonStyle(hasNews: end.hasNews))
                .help("Jump to latest")
                .accessibilityLabel(end.hasNews ? "Jump to latest, new activity" : "Jump to latest")
                .transition(.opacity)
            }
        }
        .padding(.bottom, 10)
        .padding(.trailing, widthUnderPanel)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: end.isAway)
    }
}

private struct JumpButtonStyle: ButtonStyle {
    let hasNews: Bool

    func makeBody(configuration: Configuration) -> some View {
        Look(configuration: configuration, hasNews: hasNews)
    }

    private struct Look: View {
        let configuration: Configuration
        let hasNews: Bool
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .foregroundStyle(ActivityPalette.chipText)
                .frame(width: 34, height: 34)
                .background(isHovered || configuration.isPressed ? ActivityPalette.hover : .clear, in: Circle())
                .background(ActivityPalette.card, in: Circle())
                .overlay(Circle().strokeBorder(ActivityPalette.outline))
                .overlay(alignment: .topTrailing) {
                    if hasNews {
                        Circle()
                            .fill(ShuttleTheme.accent)
                            .frame(width: 9, height: 9)
                            .padding(2)
                            .background(Color(nsColor: .windowBackgroundColor), in: Circle())
                            .offset(x: 2, y: -2)
                    }
                }
                .shadow(color: .black.opacity(0.14), radius: 4, y: 2)
                .contentShape(Circle())
                .onHover { isHovered = $0 }
        }
    }
}
