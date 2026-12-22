import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#reading-the-clis-session-history
enum ClaudeTitle {
    static func requestLine(id: String, message: String) throws -> Data {
        try ClaudeControl.requestLine(id: id, request: [
            "subtype": "generate_session_title", "description": .string(message), "persist": true,
        ])
    }

    static func title(from payload: JSONValue?) -> String? {
        let title = payload?["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? nil : title
    }
}
