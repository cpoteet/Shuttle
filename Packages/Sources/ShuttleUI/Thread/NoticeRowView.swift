import ShuttleCore
import SwiftUI

struct NoticeRowView: View {
    let kind: NoticeKind
    let text: String

    var body: some View {
        Label {
            Text(verbatim: text)
                .textSelection(.enabled)
        } icon: {
            Image(systemName: symbol)
        }
        .font(.system(size: 13))
        .foregroundStyle(color)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var symbol: String {
        switch kind {
        case .interrupted: "stop.circle"
        case .permissionDenied: "hand.raised"
        case .compacted: "arrow.down.right.and.arrow.up.left"
        }
    }

    private var color: Color {
        switch kind {
        case .permissionDenied: ShuttleTheme.warning
        case .interrupted, .compacted: ShuttleTheme.secondaryText
        }
    }
}
