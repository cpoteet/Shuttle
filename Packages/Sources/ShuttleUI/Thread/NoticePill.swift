import ShuttleCore
import SwiftUI

/// One line over the thread while another session needs the user.
public struct NoticePill: View {
    private let notices: InAppNotices
    private let workspace: Workspace

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(notices: InAppNotices, workspace: Workspace) {
        self.notices = notices
        self.workspace = workspace
    }

    nonisolated static func text(for status: SessionStatus) -> String {
        guard let reason = StatusLook(status)?.reason else { return "" }
        return reason.prefix(1).lowercased() + reason.dropFirst()
    }

    public var body: some View {
        let shown = notices.visiblePill(status: workspace.status)
        ZStack {
            if let shown {
                let status = workspace.status(of: shown.ref)
                Button { open(shown.ref) } label: { label(workspace.title(of: shown.ref), status) }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .help("Open this session")
                    .transition(.opacity)
                    .id(shown.ref)
            }
        }
        .padding(.top, 12)
        .padding(.horizontal, 16)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: shown)
        .onChange(of: shown, initial: true) { _, shown in
            guard let shown else { return }
            let text = Self.text(for: workspace.status(of: shown.ref))
            AccessibilityNotification.Announcement("\(workspace.title(of: shown.ref)) \(text)").post()
        }
    }

    private func label(_ title: String, _ status: SessionStatus) -> some View {
        HStack(spacing: 7) {
            StatusIcon(look: StatusLook(status))
            Text(verbatim: title)
                .foregroundStyle(ActivityPalette.text)
                .lineLimit(1)
                .truncationMode(.tail)
            Text(verbatim: Self.text(for: status))
                .foregroundStyle(ActivityPalette.secondary)
                .fixedSize()
        }
        .font(.system(size: TypeSize.body))
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(ActivityPalette.card, in: Capsule())
        .overlay(Capsule().strokeBorder(ActivityPalette.outline))
        .contentShape(Capsule())
    }

    private func open(_ ref: SessionRef) {
        workspace.open(ref)
        notices.dismiss(ref)
    }
}
