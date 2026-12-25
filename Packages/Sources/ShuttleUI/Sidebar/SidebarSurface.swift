import AppKit
import ShuttleCore
import SwiftUI

// See docs/notes/implementation-notes.md#sidebar-background-and-selection
struct SidebarSurface: View {
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        (appearsActive ? ActivityPalette.panel : ActivityPalette.panelInactive)
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

/// Reads the selection in its own body, so a click redraws only the backgrounds.
struct SelectedRowFill: View {
    let workspace: Workspace
    let ref: SessionRef

    var body: some View {
        Corner.shape(Corner.row)
            .fill(workspace.selection == ref ? ActivityPalette.selected : .clear)
            .padding(.horizontal, SidebarMetrics.selectionInset)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Turns off the highlight the list's table draws under a selected row.
    func plainSelection() -> some View { background { PlainSelection() } }
}

private struct PlainSelection: NSViewRepresentable {
    func makeNSView(context: Context) -> TableFinder { TableFinder() }
    func updateNSView(_ view: TableFinder, context: Context) {}

    final class TableFinder: NSView {
        private weak var table: NSTableView?
        private var highlight: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            find()
        }

        override func layout() {
            super.layout()
            find()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func find() {
            guard window != nil, table?.window == nil else { return }
            var view: NSView? = self
            while let parent = view?.superview {
                if let found = Self.table(in: parent) { return watch(found) }
                view = parent
            }
            DispatchQueue.main.async { [weak self] in self?.needsLayout = true }
        }

        private func watch(_ table: NSTableView) {
            self.table = table
            highlight = table.observe(\.selectionHighlightStyle, options: [.initial]) { table, _ in
                MainActor.assumeIsolated {
                    if table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }
                }
            }
        }

        private static func table(in view: NSView) -> NSTableView? {
            (view as? NSTableView) ?? view.subviews.lazy.compactMap { table(in: $0) }.first
        }
    }
}
