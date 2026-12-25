// Copied from Clarc (https://github.com/ttnear/Clarc), Clarc/Views/Sidebar/ProjectSidebarView.swift (SessionRow, SessionRowTrailing), Apache License 2.0. Changed: Workspace sessions and their status, time refreshed each minute, no pin or completed state.

import ShuttleCore
import SwiftUI

struct SessionRow: View {
    let session: SidebarSession
    let workspace: Workspace
    var isChild = false
    /// Only for a parent.
    var fold: SessionFold?

    var body: some View {
        let hidden = fold.map { $0.isOpen ? [] : $0.inside } ?? []
        HStack(spacing: SidebarMetrics.iconGap) {
            SessionRowIcon(workspace: workspace, ref: session.ref, hidden: hidden)
            if let fold {
                title
                    .accessibilityLabel(Text(verbatim: session.title))
                    .accessibilityValue(fold.isOpen ? "Expanded" : "Collapsed")
                SessionChevron(workspace: workspace, session: session, fold: fold)
            } else {
                title
            }
            Spacer(minLength: 0)
            SessionRowTrailing(workspace: workspace, ref: session.ref, hidden: hidden, updatedAt: session.updatedAt)
        }
        .font(.system(size: TypeSize.body))
        .foregroundStyle(ActivityPalette.text)
        .padding(.leading, isChild ? SidebarMetrics.indent : 0)
        .frame(height: SidebarMetrics.folderRow)
    }

    private var title: some View {
        Text(verbatim: session.title)
            .lineLimit(1)
            .truncationMode(.tail)
    }
}

struct SessionFold {
    let isOpen: Bool
    let inside: [SessionRef]
    let onToggle: () -> Void
}

private struct SessionChevron: View {
    let workspace: Workspace
    let session: SidebarSession
    let fold: SessionFold

    var body: some View {
        let isSelected = workspace.selection == session.ref
        Button(action: fold.onToggle) {
            Image(systemName: "chevron.right")
                .font(.symbol(9, .semibold))
                .foregroundStyle(isSelected ? ActivityPalette.text : ActivityPalette.secondary)
                .rotationEffect(.degrees(fold.isOpen ? 90 : 0))
                .frame(width: 10)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle().inset(by: -5))
        }
        .buttonStyle(.plain)
        .help(fold.isOpen ? "Hide sub-sessions" : "Show sub-sessions")
        .accessibilityLabel(fold.isOpen ? "Hide sub-sessions of \(session.title)"
                                        : "Show sub-sessions of \(session.title)")
    }
}

private struct SessionRowIcon: View {
    let workspace: Workspace
    let ref: SessionRef
    let hidden: [SessionRef]

    var body: some View {
        StatusIcon(look: StatusLook(workspace.status(of: ref, hiding: hidden)))
    }
}

/// Its own view, so a status change redraws only this, not the whole list.
private struct SessionRowTrailing: View {
    let workspace: Workspace
    let ref: SessionRef
    let hidden: [SessionRef]
    let updatedAt: Date

    private var isSelected: Bool { workspace.selection == ref }

    var body: some View {
        if workspace.isDeleting(ref) {
            Text("Deleting…")
                .font(.system(size: SidebarMetrics.small))
                .foregroundStyle(isSelected ? ActivityPalette.text : ActivityPalette.secondary)
        } else if let look = StatusLook(workspace.status(of: ref, hiding: hidden)) {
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
