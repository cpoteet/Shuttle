import SwiftUI

// See docs/notes/implementation-notes.md#title
struct TitleFade: View {
    static let height: CGFloat = 24

    var body: some View {
        LinearGradient(colors: [ActivityPalette.window, ActivityPalette.window.opacity(0)], startPoint: .top,
                       endPoint: .bottom)
            .frame(height: Self.height)
            .background(alignment: .top) {
                Color.clear
                    .frame(height: 0)
                    .background { ActivityPalette.window.ignoresSafeArea(.container, edges: .top) }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Fades a thread out below the window's title.
    public func fadesUnderTitle() -> some View {
        scrollEdgeEffectHidden(true, for: .top).overlay(alignment: .top) { TitleFade() }
    }
}
