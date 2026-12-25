import SwiftUI

// See docs/notes/implementation-notes.md#right-panel-background
struct PanelBackground: View {
    @State private var id = UUID()
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.fullScreenTitle) private var fullScreenTitle

    var body: some View {
        (appearsActive ? ActivityPalette.panel : ActivityPalette.panelInactive)
            .overlay(alignment: .leading) {
                Rectangle().fill(ActivityPalette.hairline).frame(width: 1)
            }
            .ignoresSafeArea(.container, edges: .top)
            .accessibilityHidden(true)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { fullScreenTitle?.panel(id, is: $0) }
            .onDisappear { fullScreenTitle?.panel(id, is: nil) }
    }
}

struct Hairline: View {
    var body: some View {
        Rectangle().fill(ActivityPalette.hairline).frame(height: 1).accessibilityHidden(true)
    }
}
