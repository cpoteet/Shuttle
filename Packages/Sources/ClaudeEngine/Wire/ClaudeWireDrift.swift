import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#drift-record
enum ClaudeWireDrift {
    static let handled: Set<String> = [
        "type:assistant", "type:command_lifecycle", "type:control_cancel_request", "type:control_request",
        "type:control_response", "type:rate_limit_event", "type:result", "type:stream_event", "type:system",
        "type:user",
        "system:background_tasks_changed", "system:commands_changed", "system:compact_boundary", "system:init",
        "system:model_consent_fallback", "system:model_fallback", "system:model_refusal_fallback",
        "system:peer_message_hold", "system:permission_denied", "system:status", "system:task_notification",
        "system:task_progress", "system:task_started", "system:task_updated",
        "control_request:can_use_tool", "control_request:elicitation",
        "control_request:hook_callback", "control_request:mcp_message",
        "block:text", "block:thinking", "block:tool_result", "block:tool_use",
        "result:image", "result:text",
        "stream:content_block_delta", "stream:content_block_start", "stream:message_start",
        "delta:text_delta", "delta:thinking_delta",
    ]

    static let ignored: Set<String> = [
        "type:conversation_reset", "type:tool_progress",
        "system:control_request_progress", "system:dev_intent", "system:elicitation_complete", "system:hook_response",
        "system:hook_started", "system:informational",
        "system:model_refusal_no_fallback", "system:permission_check_status", "system:post_turn_summary",
        "system:session_metadata", "system:session_title_changed", "system:task_summary", "system:thinking_tokens",
        "system:ui_invalidate", "system:ui_log", "system:ui_panes", "system:ui_status", "system:ui_toast",
        "system:vcs_state_changed",
        "block:advisor_tool_result", "block:document", "block:image", "block:server_tool_use",
        "result:document", "result:tool_reference",
        "stream:content_block_stop", "stream:message_delta", "stream:message_stop", "stream:ping",
        "delta:input_json_delta", "delta:signature_delta",
    ]

    /// Skipped in what the user sent; in a reply they would be something Shuttle doesn't show.
    private static let sentOnly: Set<String> = ["document", "image"]

    /// Lines that never decode to nothing on purpose, so one that does has changed shape.
    static let mustDecode: Set<String> = [
        "type:assistant", "type:command_lifecycle", "type:control_cancel_request", "type:control_response",
        "type:rate_limit_event",
        "system:permission_denied", "system:task_notification", "system:task_progress", "system:task_started",
        "system:task_updated",
    ]

    /// `decoded` says whether `ClaudeWireEvent.decode` made an event of the line.
    static func findings(in line: Data, decoded: Bool) -> [DriftFinding] {
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let type = object["type"] as? String else { return [] }
        var names = ["type:\(type)"]
        var isSubagentLine = false
        switch type {
        case "system":
            if let subtype = object["subtype"] as? String { names.append("system:\(subtype)") }
        case "control_request":
            if let subtype = (object["request"] as? [String: Any])?["subtype"] as? String {
                names.append("control_request:\(subtype)")
            }
        case "assistant", "user":
            isSubagentLine = object["parent_tool_use_id"] is String
            let blocks = (object["message"] as? [String: Any])?["content"] as? [Any] ?? []
            for case let block as [String: Any] in blocks {
                guard let blockType = block["type"] as? String else { continue }
                let isSent = type == "user" || !sentOnly.contains(blockType)
                names.append((isSent ? "block:" : "reply:") + blockType)
                if blockType == "tool_result" {
                    let parts = block["content"] as? [[String: Any]] ?? []
                    names += parts.compactMap { $0["type"] as? String }.map { "result:" + $0 }
                }
            }
        case "stream_event":
            let event = object["event"] as? [String: Any]
            if let eventType = event?["type"] as? String { names.append("stream:\(eventType)") }
            if let delta = (event?["delta"] as? [String: Any])?["type"] as? String { names.append("delta:\(delta)") }
        default:
            break
        }
        var seen: Set<String> = []
        var findings = names.filter { seen.insert($0).inserted }.filter { !handled.contains($0) && !ignored.contains($0) }
            .map { DriftFinding(name: $0, reason: $0.hasPrefix("control_request:") ? .refused : .unrecognized) }
        let subject = names.count > 1 && type != "assistant" && type != "user" ? names[1] : names[0]
        if !decoded, !isSubagentLine, findings.isEmpty, mustDecode.contains(subject) {
            findings.append(DriftFinding(name: subject, reason: .unreadable))
        }
        return findings
    }
}
