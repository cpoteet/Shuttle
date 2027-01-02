import Foundation
import ShuttleCore

/// What Codex calls its computer use, step by step and at the end. See docs/notes/implementation-notes.md#codex-work-titles
enum CodexWorkTitle {
    private static let opening = "::browser-complete{title=\""
    private static let closing = "\"}"

    static func isComputerUse(_ item: JSONValue) -> Bool {
        item["type"] == "mcpToolCall" && item["server"] == "cua_repl"
    }

    static func stepLabel(_ item: JSONValue) -> String? {
        guard isComputerUse(item) else { return nil }
        return item["arguments"]?["title"]?.stringValue.flatMap(CodexItems.firstLine)
    }

    /// nil unless the title is all the message says; an answer may quote the marker.
    static func title(_ message: JSONValue) -> String? {
        guard message["phase"] != "final_answer",
              let text = message["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              text.hasPrefix(opening), text.hasSuffix(closing), text.count > opening.count + closing.count,
              !text.contains(where: \.isNewline) else { return nil }
        return String(text.dropFirst(opening.count).dropLast(closing.count))
    }

    static func mayBecomeOne(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return opening.hasPrefix(text) || text.hasPrefix(opening) && !text.contains(where: \.isNewline)
    }
}
