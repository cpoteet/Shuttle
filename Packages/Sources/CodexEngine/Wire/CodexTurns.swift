import Foundation
import ShuttleCore

/// Finds turns by the message that began them; `turns` is oldest first, with full items.
enum CodexTurns {
    static func beginning(with messageID: UUID, in turns: [JSONValue]) throws -> String {
        guard let turn = turns.first(where: { opening($0) == messageID }), let id = turn["id"]?.stringValue else {
            throw CodexError.messageNotFound
        }
        return id
    }

    /// nil when the message began the first turn.
    static func last(before messageID: UUID, in turns: [JSONValue]) throws -> String? {
        guard let index = turns.firstIndex(where: { opening($0) == messageID }) else {
            throw CodexError.messageNotFound
        }
        return index == 0 ? nil : turns[index - 1]["id"]?.stringValue
    }

    private static func opening(_ turn: JSONValue) -> UUID? {
        turn["items"]?.arrayValue?.first { $0["type"]?.stringValue == "userMessage" }.flatMap(CodexItems.messageID)
    }
}
