// Copied from Clarc (https://github.com/ttnear/Clarc), Clarc/Views/Sidebar/ProjectSidebarView.swift (SessionRow, SessionRowTrailing), Apache License 2.0. Changed: Workspace sessions and running state, time refreshed each minute, no pin or completed state.

import ShuttleCore
import SwiftUI

struct SessionRow: View {
    let session: SidebarSession
    let workspace: Workspace

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: session.title)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            SessionRowTrailing(workspace: workspace, ref: session.ref, updatedAt: session.updatedAt)
        }
    }
}

/// Its own view, so a running state change redraws only this, not the whole list.
private struct SessionRowTrailing: View {
    let workspace: Workspace
    let ref: SessionRef
    let updatedAt: Date

    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        if workspace.isDeleting(ref) {
            Text("Deleting…")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if workspace.isRunning(ref) {
            Circle()
                .fill(prominence == .increased ? AnyShapeStyle(.white) : AnyShapeStyle(ShuttleTheme.accent))
                .frame(width: 6, height: 6)
                .help("Running")
                .accessibilityLabel("Running")
        } else {
            TimelineView(.everyMinute) { context in
                Text(verbatim: RelativeTime.string(for: updatedAt, now: context.date, calendar: .current))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }
}
