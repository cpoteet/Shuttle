import ShuttleCore
import SwiftUI

struct NoticeRowView: View {
    let kind: NoticeKind
    let text: String
    /// For a block the user can still allow.
    var onAllow: () -> Void = {}

    @Environment(\.threadServers) private var servers

    var body: some View {
        if case .serversNeedSignIn(let ids) = kind, let servers {
            ThreadSignIn(ids: ids, thread: servers)
        } else {
            notice
        }
    }

    private var notice: some View {
        VStack(alignment: .leading, spacing: 8) {
            line
            if kind == .reviewBlocked(canAllow: true) {
                Button("Allow anyway", action: onAllow)
                    .help("Allows this action once and asks for it again")
                    .padding(.leading, 26)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var line: some View {
        Label {
            Text(verbatim: text)
                .textSelection(.enabled)
        } icon: {
            Image(systemName: symbol)
        }
        .font(.system(size: TypeSize.body))
        .foregroundStyle(color)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var symbol: String {
        switch kind {
        case .interrupted: "stop.circle"
        case .permissionDenied: "hand.raised"
        case .compacted: "arrow.down.right.and.arrow.up.left"
        case .refused, .reviewBlocked: "hand.raised"
        case .toolServer, .serversNeedSignIn: "powerplug"
        case .modelSwitched: "arrow.triangle.swap"
        case .warning: "exclamationmark.triangle"
        }
    }

    private var color: Color {
        switch kind {
        case .permissionDenied, .refused, .reviewBlocked, .warning: ShuttleTheme.warning
        case .interrupted, .compacted, .toolServer, .serversNeedSignIn, .modelSwitched: ShuttleTheme.secondaryText
        }
    }
}
