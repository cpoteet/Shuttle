import Foundation

// See docs/notes/implementation-notes.md#stream-coalescing
struct StreamCoalescer {
    private var held: [EngineEvent] = []
    private var heldIndex: [String: Int] = [:]

    var hasPending: Bool { !held.isEmpty }

    /// The events to apply now, in order.
    mutating func add(_ event: EngineEvent) -> [EngineEvent] {
        guard let key = Self.rowKey(event) else { return flush() + [event] }
        if let index = heldIndex[key] {
            held[index] = event
        } else {
            heldIndex[key] = held.count
            held.append(event)
        }
        return []
    }

    mutating func flush() -> [EngineEvent] {
        defer {
            held = []
            heldIndex = [:]
        }
        return held
    }

    private static func rowKey(_ event: EngineEvent) -> String? {
        switch event {
        case .assistantText(let id, _): "assistant-" + id
        case .thinking(let id, _, _): "thinking-" + id
        default: nil
        }
    }
}
