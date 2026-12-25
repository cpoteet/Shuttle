import ShuttleCore
import SwiftUI

/// A status as the sidebar and the notice pill show it; an idle session has none.
nonisolated struct StatusLook: Equatable {
    /// nil for the weaving threads.
    let symbol: String?
    let symbolSize: CGFloat
    let color: Color
    /// The word's, which has one only when something needs the user.
    var wordColor: Color { needsUser ? color : ActivityPalette.secondary }
    private let needsUser: Bool
    /// For the status area.
    let reason: String
    /// For a folder's row.
    let word: String

    init?(_ status: SessionStatus) {
        switch status {
        case .approval: self.init("shield", 12.5, ActivityPalette.waiting, "Needs approval", "Approve")
        case .question: self.init("questionmark.circle", 12, ActivityPalette.waiting, "Has a question", "Question")
        case .failed: self.init("exclamationmark.circle", 12, ActivityPalette.failed, "Stopped with an error", "Error")
        case .working: self.init(nil, 0, ActivityPalette.secondary, "Working", "Working", needsUser: false)
        case .finished: self.init("checkmark.circle", 12, ActivityPalette.finished, "Finished", "Finished",
                                   needsUser: false)
        case .idle: return nil
        }
    }

    private init(_ symbol: String?, _ symbolSize: CGFloat, _ color: Color, _ reason: String, _ word: String,
                 needsUser: Bool = true) {
        self.symbol = symbol
        self.symbolSize = symbolSize
        self.color = color
        self.reason = reason
        self.word = word
        self.needsUser = needsUser
    }

    static func folderCount(_ count: Int) -> String? {
        switch count {
        case ...0: nil
        case 1: "1 needs you"
        default: "\(count) need you"
        }
    }
}

/// Keeps its width without a status, so titles line up.
struct StatusIcon: View {
    let look: StatusLook?

    var body: some View {
        ZStack {
            if let look {
                if let symbol = look.symbol {
                    Image(systemName: symbol)
                        .font(.system(size: look.symbolSize, weight: .semibold))
                        .foregroundStyle(look.color)
                } else {
                    WeaveView(.icon)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2.5 }
                }
            }
        }
        .frame(width: SidebarMetrics.icon)
        .accessibilityHidden(true)
    }
}

// See docs/notes/implementation-notes.md#sidebar-measures
nonisolated enum SidebarMetrics {
    static let icon: CGFloat = 14
    static let iconGap: CGFloat = 6
    /// What is under a session starts where its title does.
    static let indent = icon + iconGap
    static let small: CGFloat = 11.5
    static let folderRow: CGFloat = 28
    static let folderGap: CGFloat = 5
    /// From the sidebar's edge to a selected row's fill.
    static let selectionInset: CGFloat = 10
}
