import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#the-checklist-tool
enum ClaudeChecklistTool {
    static let name = "update_checklist"
    static let fullName = "mcp__\(ClaudeShuttleTools.server)__\(name)"

    enum Change: Equatable {
        case replace([ChecklistItem])
        /// Counted from 1.
        case start(Int)
    }

    static func change(_ arguments: JSONValue?) -> Change? {
        if let items = arguments?["items"]?.arrayValue {
            return .replace(items.compactMap(title).enumerated().map { index, item in
                ChecklistItem(id: String(index + 1), title: item.title, activeTitle: nil, status: item.status,
                              owner: nil, blockedBy: [])
            })
        }
        return arguments?["start"]?.numberValue.flatMap { Int(exactly: $0) }.map(Change.start)
    }

    private static func title(_ item: JSONValue) -> (title: String, status: ChecklistStatus)? {
        guard let title = item["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return nil }
        let status: ChecklistStatus = switch item["status"]?.stringValue {
        case "in_progress": .active
        case "completed": .done
        default: .pending
        }
        return (title, status)
    }

    static let definition: JSONValue = [
        "name": .string(name),
        "description": .string(description),
        "inputSchema": [
            "type": "object",
            "properties": [
                "items": [
                    "type": "array", "description": "The whole list, in order. Replaces the one before.",
                    "items": [
                        "type": "object",
                        "properties": ["title": ["type": "string"],
                                       "status": ["type": "string", "enum": ["pending", "in_progress", "completed"]]],
                        "required": ["title", "status"],
                    ],
                ],
                "start": ["type": "integer", "minimum": 1,
                          "description": "The number of the step you begin now. Leave out items."],
            ],
            "additionalProperties": false,
        ],
        "annotations": ["readOnlyHint": true],
        "_meta": ["anthropic/alwaysLoad": true],
    ]

    private static let description = """
        Keep the checklist that Shuttle shows beside the conversation. The user follows your progress there, \
        so keeping it is part of the work.

        Every request that edits files, runs more than one command or reads more than one file gets one, \
        also when you only look something up. Only conversation and an answer that takes a single command or \
        file get none. This is the list to use whenever a skill or an instruction asks for a todo, a task \
        list or a checklist.

        Never spend a message on this tool alone: send it in the same message as another tool call, so it \
        costs no time. The list never sets the pace either: work that fits in one message stays in one \
        message, also when it covers several steps.
        - With the very first tool call of the request, send the whole plan as items: a short title per step \
        (at most about 7 words), in order. The steps this message works on are in_progress, the rest \
        pending. If you must look around first, make that the first step. Every step has tool calls of its \
        own: leave out what only your reply does, such as comparing, summing up or reporting, also when a \
        skill lists it.
        - With the calls of a later step, send only {"start": n}, the number of that step counted from 1: \
        every step before it is then completed, and one past the last step completes the list. When a \
        message covers several steps, send the number of the last one.
        - When the plan changes, or the user asks for something new, send the whole new list as items.

        Before you send a message with tool calls, think about whether you will need another one after it. \
        If not, no step may stay pending: send the first list with every step in_progress, or start with the \
        last step's number. When you finish, Shuttle checks off what is in_progress and shows what is \
        pending as not done.

        If you are a subagent, don't use this tool: the list belongs to the main conversation.
        """
}

/// The list as the main thread's calls leave it.
struct ClaudeChecklist {
    private var items: [ChecklistItem] = []
    /// False once a turn stopped short; a later turn says nothing about what that one left.
    private var isUnderWay = false

    /// nil when nothing changed.
    mutating func apply(_ change: ClaudeChecklistTool.Change) -> Checklist? {
        isUnderWay = true
        switch change {
        case .replace(let items):
            self.items = items
        case .start(let step):
            guard hasStep(step) else { return nil }
            let before = items
            for index in items.indices {
                if index < step - 1 {
                    items[index] = items[index].with(.done)
                } else if index == step - 1 {
                    items[index] = items[index].with(.active)
                } else if items[index].status == .active {
                    items[index] = items[index].with(.pending)
                }
            }
            guard items != before else { return nil }
        }
        return Checklist(items: items, updatedAt: nil)
    }

    /// One past the last step completes the list.
    func hasStep(_ step: Int) -> Bool {
        !items.isEmpty && (1...items.count + 1).contains(step)
    }

    /// The steps still in progress are done, unless others wait: then the agent stopped before the end.
    mutating func finish() -> Checklist? {
        guard isUnderWay, items.contains(where: { $0.status == .active }),
              items.allSatisfy({ $0.status == .active || $0.status == .done }) else { return nil }
        return apply(.start(items.count + 1))
    }

    mutating func stop() { isUnderWay = false }
}

private extension ChecklistItem {
    func with(_ status: ChecklistStatus) -> ChecklistItem {
        ChecklistItem(id: id, title: title, activeTitle: activeTitle, status: status, owner: owner,
                      blockedBy: blockedBy)
    }
}
