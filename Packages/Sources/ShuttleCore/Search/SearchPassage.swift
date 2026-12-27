import Foundation

// See docs/notes/implementation-notes.md#search
/// Something said in a conversation.
public struct SearchPassage: Equatable, Sendable {
    public enum Speaker: Equatable, Sendable {
        case user, agent
        /// By its name.
        case session(String)
    }

    /// The `ThreadItem`'s id.
    public let itemID: String
    public let speaker: Speaker
    public let text: String

    public init(itemID: String, speaker: Speaker, text: String) {
        self.itemID = itemID
        self.speaker = speaker
        self.text = text
    }

    /// In the order they were first said.
    public static func all(in entries: [HistoryEntry]) -> [SearchPassage] {
        var collected = Collected()
        for entry in entries {
            switch entry {
            case .userMessage(let message):
                collected.set(.user(message), .user, message.text)
            case .event(let event):
                collected.add(event)
            }
        }
        return collected.passages
    }

    private struct Collected {
        private var order: [String] = []
        private var found: [String: SearchPassage] = [:]
        private var asked: [String: ToolCall] = [:]

        var passages: [SearchPassage] {
            order.compactMap { found[$0] }.filter { !$0.text.allSatisfy(\.isWhitespace) }
        }

        mutating func set(_ item: ThreadItem, _ speaker: Speaker, _ text: String) {
            if found[item.id] == nil { order.append(item.id) }
            found[item.id] = SearchPassage(itemID: item.id, speaker: speaker, text: text)
        }

        mutating func add(_ event: EngineEvent) {
            switch event {
            case .assistantText(let id, let text):
                set(.assistant(id: id, text: text), .agent, text)
            case .commandOutput(let id, let text):
                set(.commandOutput(id: id, text: text), .agent, text)
            case .sessionLine(let line):
                set(.session(line), line.isIncoming ? .session(line.name) : .agent, line.text)
            case .toolCall(let call) where call.kind == .question || call.kind == .plan:
                asked[call.id] = call
                set(.tool(call: call, result: nil), .agent, call.input ?? "")
            case .toolResult(let result):
                guard let call = asked[result.toolCallID] else { return }
                let text = [call.input, result.text].compactMap(\.self).joined(separator: "\n")
                set(.tool(call: call, result: result), .agent, text)
            default:
                break
            }
        }
    }
}
