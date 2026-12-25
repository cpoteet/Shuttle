import SwiftUI

// See docs/notes/implementation-notes.md#right-panel-background
struct PanelBackground: View {
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        (appearsActive ? ActivityPalette.panel : ActivityPalette.panelInactive)
            .overlay(alignment: .leading) {
                Rectangle().fill(ActivityPalette.hairline).frame(width: 1)
            }
            .ignoresSafeArea(.container, edges: .top)
            .accessibilityHidden(true)
    }
}

struct Hairline: View {
    var body: some View {
        Rectangle().fill(ActivityPalette.hairline).frame(height: 1).accessibilityHidden(true)
    }
}
