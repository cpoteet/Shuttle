import Foundation

enum WireStreamEvent: Equatable {
    case messageStart(messageID: String?)
    case blockStart(index: Int, type: String)
    case textDelta(index: Int, text: String)
    case thinkingDelta(index: Int, text: String)

    static func decode(_ line: Data, _ decoder: JSONDecoder) -> WireStreamEvent? {
        guard let event = (try? decoder.decode(Line.self, from: line))?.event else { return nil }
        switch event.type {
        case "message_start":
            return .messageStart(messageID: event.message?.id)
        case "content_block_start":
            guard let index = event.index, let type = event.content_block?.type else { return nil }
            return .blockStart(index: index, type: type)
        case "content_block_delta":
            guard let index = event.index, let delta = event.delta else { return nil }
            switch delta.type {
            case "text_delta": return delta.text.map { .textDelta(index: index, text: $0) }
            case "thinking_delta": return delta.thinking.map { .thinkingDelta(index: index, text: $0) }
            default: return nil
            }
        default:
            return nil
        }
    }

    private struct Line: Decodable { let event: Event }

    private struct Event: Decodable {
        struct Message: Decodable {
            let id: String?
            init(from decoder: Decoder) throws {
                id = try decoder.container(keyedBy: CodingKeys.self).lenient(String.self, forKey: .id)
            }
            enum CodingKeys: String, CodingKey { case id }
        }
        struct Block: Decodable { let type: String }
        struct Delta: Decodable {
            let type: String
            let text: String?
            let thinking: String?
            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                type = try container.decode(String.self, forKey: .type)
                text = container.lenient(String.self, forKey: .text)
                thinking = container.lenient(String.self, forKey: .thinking)
            }
            enum CodingKeys: String, CodingKey { case type, text, thinking }
        }
        let type: String
        let index: Int?
        let message: Message?
        let content_block: Block?
        let delta: Delta?
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = try container.decode(String.self, forKey: .type)
            index = container.lenient(Int.self, forKey: .index)
            message = container.lenient(Message.self, forKey: .message)
            content_block = container.lenient(Block.self, forKey: .content_block)
            delta = container.lenient(Delta.self, forKey: .delta)
        }
        enum CodingKeys: String, CodingKey { case type, index, message, content_block, delta }
    }
}

// See docs/notes/implementation-notes.md#message-ids-for-split-assistant-lines
struct StreamedBlocks {
    private struct Block {
        let apiIndex: Int
        let type: String
        let row: Int
        var buffer = ""
        var matched = false
        var hasDeltas = false
    }

    private(set) var openMessage: String?
    private var blocks: [String: [Block]] = [:]

    /// nil when the message has no id: its blocks then stream nothing.
    mutating func messageStarted(_ id: String?) {
        openMessage = id
    }

    mutating func blockStarted(apiIndex: Int, type: String, row: Int, in message: String) {
        blocks[message, default: []].append(Block(apiIndex: apiIndex, type: type, row: row))
    }

    /// The block's row and its text so far, or nil when the block is unknown or not of `type`.
    mutating func append(_ text: String, apiIndex: Int, type: String) -> (row: Int, text: String)? {
        guard let message = openMessage,
              let position = blocks[message]?.lastIndex(where: { $0.apiIndex == apiIndex }),
              var block = blocks[message]?[position], block.type == type else { return nil }
        block.buffer += text
        block.hasDeltas = true
        blocks[message]?[position] = block
        return (block.row, block.buffer)
    }

    mutating func claim(type: String, in message: String, finalText: String?) -> Int? {
        guard let position = blocks[message]?.firstIndex(where: { !$0.matched && $0.type == type }) else { return nil }
        blocks[message]?[position].matched = true
        if let finalText { blocks[message]?[position].buffer = finalText }
        return blocks[message]?[position].row
    }

    func hasStreamed(row: Int, in message: String?) -> Bool {
        message.flatMap { blocks[$0] }?.contains { $0.row == row && $0.hasDeltas } ?? false
    }

    mutating func reset() {
        openMessage = nil
        blocks.removeAll()
    }
}
