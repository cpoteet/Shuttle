import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#drift-record
enum CodexWireDrift {
    static let handledNotifications: Set<String> = [
        "account/rateLimits/updated", "error", "item/agentMessage/delta", "item/completed", "item/started",
        "serverRequest/resolved", "skills/changed", "thread/settings/updated", "thread/tokenUsage/updated",
        "turn/completed", "turn/plan/updated", "turn/started",
    ]

    static let ignoredNotifications: Set<String> = [
        "account/updated", "deprecationNotice", "guardianWarning", "item/autoApprovalReview/completed",
        "item/autoApprovalReview/started", "item/commandExecution/outputDelta",
        "item/commandExecution/terminalInteraction", "item/plan/delta", "thread/archived", "thread/deleted",
        "thread/goal/cleared", "thread/name/updated", "thread/queue/changed", "thread/readState/changed",
        "thread/reverted", "thread/started", "thread/status/changed", "thread/unarchived", "turn/diff/updated",
        "warning",
    ]

    static let handledRequests: Set<String> = [
        "item/commandExecution/requestApproval", "item/fileChange/requestApproval",
        "item/permissions/requestApproval", "mcpServer/elicitation/request",
    ]

    static let handledItems: Set<String> = [
        "agentMessage", "commandExecution", "contextCompaction", "enteredReviewMode", "exitedReviewMode",
        "fileChange", "mcpToolCall", "plan", "reasoning", "subAgentActivity", "userMessage", "webSearch",
    ]

    static let ignoredItems: Set<String> = ["collabAgentToolCall", "functionCallOutput", "sleep"]

    static func findings(in incoming: CodexIncoming) -> [DriftFinding] {
        var names: [String] = []
        switch incoming {
        case .notification(let method, let params):
            if !handledNotifications.contains(method), !ignoredNotifications.contains(method) {
                names.append("notification:\(method)")
            }
            if method == "item/started" || method == "item/completed",
               let type = params["item"]?["type"]?.stringValue,
               !handledItems.contains(type), !ignoredItems.contains(type) {
                names.append("item:\(type)")
            }
        case .serverRequest(_, let method, _):
            if !handledRequests.contains(method) { names.append("request:\(method)") }
        case .ended:
            break
        }
        return names.map { DriftFinding(name: $0, reason: .unrecognized) }
    }

    /// The server's version from `initialize`'s `userAgent` ("name/0.179.0 (…)").
    static func version(inUserAgent userAgent: String) -> String? {
        userAgent.firstMatch(of: /\/([0-9]+\.[0-9]+\.[0-9]+)/).map { String($0.1) }
    }
}
