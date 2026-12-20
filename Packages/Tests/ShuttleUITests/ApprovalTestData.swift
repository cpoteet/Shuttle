import ShuttleCore
@testable import ClaudeEngine

enum ApprovalTestData {
    static let acceptEdits = ClaudeApprovals.switchToAcceptEdits

    static func plan(offersAuto: Bool) -> [ModeSwitch] {
        (offersAuto ? [ClaudeApprovals.approveIntoAuto] : []) + ClaudeApprovals.planApprovals
    }
}
