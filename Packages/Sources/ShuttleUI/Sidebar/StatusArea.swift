import ShuttleCore
import SwiftUI

// See docs/notes/implementation-notes.md#session-lists
struct StatusArea<RowMenu: View>: View {
    let workspace: Workspace
    let notices: InAppNotices
    let finishedLimit: Int
    let onFinishedLimit: (Int) -> Void
    let menu: (SidebarSession) -> RowMenu

    var body: some View {
        let groups = workspace.statusGroups
        if !groups.isEmpty {
            group("Needs you", groups.needsYou, isFirst: true)
            group("Working", groups.working, isFirst: groups.needsYou.isEmpty)
            finished(groups.finished, isFirst: groups.needsYou.isEmpty && groups.working.isEmpty)
        }
    }

    @ViewBuilder
    private func group(_ title: LocalizedStringKey, _ rows: [StatusRow], isFirst: Bool) -> some View {
        if !rows.isEmpty {
            StatusHeading(title: title, count: rows.count, isFirst: isFirst)
            list(rows)
        }
    }

    @ViewBuilder
    private func finished(_ rows: [StatusRow], isFirst: Bool) -> some View {
        if !rows.isEmpty {
            let shown = SidebarSessions(rows.map(\.session), limit: finishedLimit, isFlat: true) { _ in false }
            StatusHeading(title: "Finished", count: rows.count, isFirst: isFirst, onClear: workspace.clearFinished)
            list(Array(rows.prefix(shown.rows.count)))
            LengthRows(list: shown, onLimit: onFinishedLimit)
        }
    }

    private func list(_ rows: [StatusRow]) -> some View {
        ForEach(rows) { row in
            StatusAreaRow(row: row, workspace: workspace, notices: notices)
                .contextMenu { menu(row.session) }
        }
    }
}

/// Between the area and the first folder, in that folder's heading: a row of its own would be 28 points high.
struct StatusAreaDivider: View {
    let workspace: Workspace

    var body: some View {
        if !workspace.statusGroups.isEmpty {
            Rectangle()
                .fill(ActivityPalette.outline)
                .frame(height: 1)
                .padding(.top, 12)
                .accessibilityHidden(true)
        }
    }
}

private struct StatusHeading: View {
    let title: LocalizedStringKey
    let count: Int
    /// The list starts with space of its own.
    let isFirst: Bool
    var onClear: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.heading(TypeSize.group))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            if let onClear {
                Button("Clear", action: onClear)
                    .buttonStyle(QuietButtonStyle())
                    .help("Mark every finished session as read")
            }
            Text(verbatim: "\(count)")
                .monospacedDigit()
        }
        .font(.system(size: SidebarMetrics.small, weight: .semibold))
        .foregroundStyle(ActivityPalette.secondary)
        .padding(.top, isFirst ? 5 : 12)
        .padding(.bottom, 4)
        .sidebarRow()
        .selectionDisabled()
    }
}

/// In the text around it until the pointer is there.
private struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Quiet(configuration: configuration) }

    private struct Quiet: View {
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .foregroundStyle(isHovered || configuration.isPressed ? ActivityPalette.text
                                                                      : ActivityPalette.secondary)
                .contentShape(Rectangle())
                .onHover { isHovered = $0 }
        }
    }
}

private struct StatusAreaRow: View {
    let row: StatusRow
    let workspace: Workspace
    let notices: InAppNotices

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    private var ref: SessionRef { row.session.ref }

    var body: some View {
        let look = StatusLook(row.status)
        let isLit = notices.lit.contains(ref)
        Button { workspace.open(ref) } label: {
            HStack(alignment: .firstTextBaseline, spacing: SidebarMetrics.iconGap) {
                StatusIcon(look: look)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(verbatim: row.session.title)
                            .font(.system(size: TypeSize.body))
                            .foregroundStyle(ActivityPalette.text)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 0)
                        TimelineView(.everyMinute) { context in
                            Text(verbatim: RelativeTime.string(for: row.since, now: context.date, calendar: .current))
                                .monospacedDigit()
                        }
                    }
                    StatusDetail(row: row, reason: look?.reason ?? "", workspace: workspace)
                }
            }
            .font(.system(size: SidebarMetrics.small))
            .foregroundStyle(isOpen ? ActivityPalette.text : ActivityPalette.secondary)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .background {
                Corner.shape(Corner.row)
                    .fill(isLit ? ActivityPalette.lit : isOpen ? ActivityPalette.selected
                        : isHovering ? ActivityPalette.sidebarHover : .clear)
                    .animation(Motion.quick.fade(), value: isHovering)
                    .padding(.horizontal, -SidebarRowModifier.highlightInset)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.9), value: isLit)
            }
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .sidebarRow()
        .selectionDisabled()
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }

    private var isOpen: Bool { workspace.selection == ref }
}

/// Its own view, so each new step redraws only this line.
private struct StatusDetail: View {
    let row: StatusRow
    let reason: String
    let workspace: Workspace

    var body: some View {
        let step = row.status == .working ? workspace.currentStep(of: row.session.ref) : nil
        Text(verbatim: "\(step ?? reason) · \(row.folderName)")
            .lineLimit(1)
            .truncationMode(.middle)
            .accessibilityLabel(Text(verbatim: "\(step.map { "\(reason), \($0)" } ?? reason) · \(row.folderName)"))
    }
}

/// Fills the list's own highlight, so each row's padding decides its height.
struct SidebarRowModifier: ViewModifier {
    /// From the edge of the list's selection to a row's content; the list itself keeps 6 of it.
    static let highlightInset: CGFloat = 7
    private static let inset = highlightInset - 6

    func body(content: Content) -> some View {
        content.listRowInsets(EdgeInsets(top: 0, leading: Self.inset, bottom: 0, trailing: Self.inset))
    }
}

extension View {
    func sidebarRow() -> some View { modifier(SidebarRowModifier()) }
}
