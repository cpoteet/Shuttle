import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#drift-record
enum CodexWireDrift {
    static let handledNotifications: Set<String> = [
        "account/rateLimits/updated", "configWarning", "error", "item/agentMessage/delta",
        "item/autoApprovalReview/completed", "item/completed", "item/started",
        "mcpServer/oauthLogin/completed", "mcpServer/startupStatus/updated",
        "model/rerouted", "serverRequest/resolved", "skills/changed", "thread/settings/updated",
        "thread/tokenUsage/updated", "turn/completed", "turn/plan/updated", "turn/started", "warning",
    ]

    static let ignoredNotifications: Set<String> = [
        "account/updated", "deprecationNotice", "guardianWarning", "item/autoApprovalReview/started",
        "item/commandExecution/outputDelta", "item/commandExecution/terminalInteraction", "item/plan/delta",
        "thread/archived", "thread/deleted", "thread/goal/cleared", "thread/name/updated", "thread/queue/changed",
        "thread/readState/changed", "thread/reverted", "thread/started", "thread/status/changed", "thread/unarchived",
        "turn/diff/updated",
    ]

    /// Left out by the server, so a chatty command isn't sent only to be dropped.
    static let unwanted = ignoredNotifications.union(CodexMessage.droppedNotifications).sorted()

    static let handledRequests: Set<String> = [
        "item/commandExecution/requestApproval", "item/fileChange/requestApproval",
        "item/permissions/requestApproval", "item/tool/requestUserInput", "mcpServer/elicitation/request",
    ]

    static let handledItems: Set<String> = [
        "agentMessage", "commandExecution", "contextCompaction", "enteredReviewMode", "exitedReviewMode",
        "fileChange", "imageGeneration", "imageView", "mcpToolCall", "plan", "reasoning", "subAgentActivity",
        "userMessage", "webSearch",
    ]

    static let ignoredItems: Set<String> = ["collabAgentToolCall", "functionCallOutput", "sleep"]

    /// In the server's schema and never seen; still reported when one comes.
    static let unseenItems: Set<String> = ["dynamicToolCall", "hookPrompt"]

    /// What a tool server's result can hold; the resources show as the text of the result.
    static let handledResults: Set<String> = ["image", "resource", "resource_link", "text"]

    /// As the drift record spells them.
    static let knownNames = Set(handledNotifications.union(ignoredNotifications).map { "notification:" + $0 }
        + handledRequests.map { "request:" + $0 } + handledItems.union(ignoredItems).map { "item:" + $0 }
        + handledResults.map { "result:" + $0 })

    static func findings(in incoming: CodexIncoming) -> [DriftFinding] {
        var names: [String] = []
        var reason = DriftReason.unrecognized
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
            if method == "item/completed", params["item"]?["type"] == "mcpToolCall" {
                let types = (params["item"]?["result"]?["content"]?.arrayValue ?? []).compactMap { $0["type"]?.stringValue }
                names += Set(types).subtracting(handledResults).sorted().map { "result:" + $0 }
            }
        case .serverRequest(_, let method, _):
            reason = .refused
            if !handledRequests.contains(method) { names.append("request:\(method)") }
        case .ended:
            break
        }
        return names.map { DriftFinding(name: $0, reason: reason) }
    }

    /// The server's version from `initialize`'s `userAgent` ("name/0.179.0 (…)").
    static func version(inUserAgent userAgent: String) -> String? {
        userAgent.firstMatch(of: /\/([0-9]+\.[0-9]+\.[0-9]+)/).map { String($0.1) }
    }
}
