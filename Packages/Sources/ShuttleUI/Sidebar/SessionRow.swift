// Copied from Clarc (https://github.com/ttnear/Clarc), Clarc/Views/Sidebar/ProjectSidebarView.swift (SessionRow, SessionRowTrailing), Apache License 2.0. Changed: Workspace sessions and their status, time refreshed each minute, no pin or completed state.

import ShuttleCore
import SwiftUI

struct SessionRow: View {
    let session: SidebarSession
    let workspace: Workspace

    var body: some View {
        HStack(spacing: SidebarMetrics.iconGap) {
            SessionRowIcon(workspace: workspace, ref: session.ref)
            Text(verbatim: session.title)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            SessionRowTrailing(workspace: workspace, ref: session.ref, updatedAt: session.updatedAt)
        }
        .font(.system(size: TypeSize.body))
        .foregroundStyle(ActivityPalette.text)
        .frame(height: SidebarMetrics.folderRow)
    }
}

private struct SessionRowIcon: View {
    let workspace: Workspace
    let ref: SessionRef

    var body: some View {
        StatusIcon(look: StatusLook(workspace.status(of: ref)))
    }
}

/// Its own view, so a status change redraws only this, not the whole list.
private struct SessionRowTrailing: View {
    let workspace: Workspace
    let ref: SessionRef
    let updatedAt: Date

    private var isSelected: Bool { workspace.selection == ref }

    var body: some View {
        if workspace.isDeleting(ref) {
            Text("Deleting…")
                .font(.system(size: SidebarMetrics.small))
                .foregroundStyle(isSelected ? ActivityPalette.text : ActivityPalette.secondary)
        } else if let look = StatusLook(workspace.status(of: ref)) {
            Text(verbatim: look.word)
                .font(.system(size: SidebarMetrics.small))
                .foregroundStyle(isSelected ? ActivityPalette.text : look.wordColor)
                .help(Text(verbatim: look.reason))
        } else {
            TimelineView(.everyMinute) { context in
                Text(verbatim: RelativeTime.string(for: updatedAt, now: context.date, calendar: .current))
                    .font(.system(size: SidebarMetrics.small))
                    .foregroundStyle(isSelected ? ActivityPalette.text : ActivityPalette.secondary)
                    .monospacedDigit()
            }
        }
    }
}
