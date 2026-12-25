import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#side-chat
enum ClaudeSideQuestion {
    static func requestLine(id: String, question: String, earlier: [SideExchange]) throws -> Data {
        var request: [String: JSONValue] = ["subtype": "side_question", "question": .string(question)]
        if !earlier.isEmpty {
            request["history"] = .array(earlier.map {
                ["question": .string($0.question), "response": .string($0.answer)]
            })
        }
        return try ClaudeControl.requestLine(id: id, request: .object(request))
    }

    static func cancelLine(id: String) throws -> Data {
        var line = try JSONEncoder().encode(["type": "control_cancel_request", "request_id": id])
        line.append(0x0A)
        return line
    }

    /// `synthetic` marks a text the CLI wrote in place of an answer.
    static func answer(from payload: JSONValue?) throws -> String {
        let text = payload?["response"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else { throw SideQuestionRefused("Claude Code gave no answer. Try again.") }
        guard payload?["synthetic"]?.boolValue != true else { throw SideQuestionRefused(text) }
        return text
    }
}
