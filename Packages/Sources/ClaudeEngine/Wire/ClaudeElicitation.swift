import Foundation
import ShuttleCore

/// The CLI's `elicitation` request. See docs/notes/implementation-notes.md#tool-server-questions
enum ClaudeElicitation {
    static func question(in request: JSONValue) -> ServerQuestion? {
        ServerQuestion(message: request["message"]?.stringValue, server: request["mcp_server_name"]?.stringValue,
                       mode: request["mode"]?.stringValue, schema: request["requested_schema"],
                       order: (request["property_order"]?.arrayValue ?? []).compactMap(\.stringValue),
                       link: request["url"]?.stringValue)
    }
}
