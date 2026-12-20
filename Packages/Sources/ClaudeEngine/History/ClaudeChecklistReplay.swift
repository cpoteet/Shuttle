import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#reading-the-clis-session-history
struct ClaudeChecklistReplay {
    private static let tools = ClaudeTools.checklistChangingTools.union(["TaskList"])

    private struct Row: Equatable {
        let id: String
        var title: String
        var activeTitle: String?
        var status: ChecklistStatus
        var owner: String?
        var blockedBy: [String]

        var item: ChecklistItem {
            ChecklistItem(id: id, title: title, activeTitle: activeTitle, status: status, owner: owner,
                          blockedBy: blockedBy)
        }
    }

    private var calls: [String: (name: String, input: JSONValue)] = [:]
    private var rows: [Row] = []
    private var updatedAt: Date?
    private var sawCall = false
    private let decoder = JSONDecoder()

    /// nil while the history has no call that builds the list.
    var checklist: Checklist? {
        sawCall ? Checklist(items: rows.map(\.item), updatedAt: updatedAt) : nil
    }

    mutating func noteCalls(in line: Data) {
        guard line.range(of: Data("Task".utf8)) != nil, let shape = try? decoder.decode(LineShape.self, from: line)
        else { return }
        for block in shape.content where block["type"]?.stringValue == "tool_use" {
            guard let id = block["id"]?.stringValue, let name = block["name"]?.stringValue,
                  Self.tools.contains(name) else { continue }
            calls[id] = (name, block["input"] ?? .null)
            sawCall = true
        }
    }

    /// A line with several tool results can't say which one its `toolUseResult` belongs to, so it changes nothing.
    mutating func noteResult(in line: Data, at timestamp: Date?) {
        guard calls.keys.contains(where: { line.range(of: Data($0.utf8)) != nil }),
              let shape = try? decoder.decode(LineShape.self, from: line) else { return }
        let resultIDs = shape.content.compactMap { block in
            block["type"]?.stringValue == "tool_result" ? block["tool_use_id"]?.stringValue : nil
        }
        let matched = resultIDs.compactMap { calls.removeValue(forKey: $0) }
        guard resultIDs.count == 1, let call = matched.first, let result = shape.toolUseResult else { return }
        let before = rows
        switch call.name {
        case "TaskCreate": create(call.input, result)
        case "TaskUpdate": update(call.input, result)
        default: replace(with: result)
        }
        if rows != before, let timestamp { updatedAt = timestamp }
    }

    // MARK: - Changes

    private mutating func create(_ input: JSONValue, _ result: JSONValue) {
        guard let id = Self.id(result["task"]?["id"]) else { return }
        let row = Row(id: id, title: input["subject"]?.stringValue ?? result["task"]?["subject"]?.stringValue ?? "",
                      activeTitle: Self.nonEmpty(input["activeForm"]), status: .pending, owner: nil, blockedBy: [])
        if let index = rows.firstIndex(where: { $0.id == id }) { rows[index] = row } else { rows.append(row) }
    }

    private mutating func update(_ input: JSONValue, _ result: JSONValue) {
        guard result["success"]?.boolValue == true, let id = Self.id(result["taskId"]) ?? Self.id(input["taskId"]),
              let index = rows.firstIndex(where: { $0.id == id }) else { return }
        let fields = Set(result["updatedFields"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        let status = result["statusChange"]?["to"]?.stringValue
            ?? (fields.contains("status") ? input["status"]?.stringValue : nil)
        if status == "deleted" {
            rows.remove(at: index)
            return
        }
        var row = rows[index]
        if let status { row.status = Self.status(status) }
        if fields.contains("subject"), let subject = input["subject"]?.stringValue { row.title = subject }
        if fields.contains("activeForm") { row.activeTitle = Self.nonEmpty(input["activeForm"]) }
        if fields.contains("owner") { row.owner = Self.nonEmpty(input["owner"]) }
        if fields.contains("blockedBy") {
            row.blockedBy = Self.adding(Self.ids(input["addBlockedBy"]), to: row.blockedBy)
        }
        rows[index] = row
        guard fields.contains("blocks") else { return }
        for blocked in Self.ids(input["addBlocks"]) {
            guard let other = rows.firstIndex(where: { $0.id == blocked }) else { continue }
            rows[other].blockedBy = Self.adding([id], to: rows[other].blockedBy)
        }
    }

    /// The listed tasks in their order; what a listing leaves out (`activeForm`, finished blockers) is kept by id.
    private mutating func replace(with result: JSONValue) {
        guard let tasks = result["tasks"]?.arrayValue else { return }
        let known = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        rows = tasks.compactMap { task in
            guard let id = Self.id(task["id"]) else { return nil }
            let earlier = known[id]
            return Row(id: id, title: task["subject"]?.stringValue ?? earlier?.title ?? "",
                       activeTitle: earlier?.activeTitle,
                       status: task["status"]?.stringValue.map(Self.status) ?? earlier?.status ?? .pending,
                       owner: Self.nonEmpty(task["owner"]),
                       blockedBy: Self.adding(Self.ids(task["blockedBy"]), to: earlier?.blockedBy ?? []))
        }
    }

    // MARK: - Values

    private static func status(_ wire: String) -> ChecklistStatus {
        switch wire {
        case "pending": .pending
        case "in_progress": .active
        case "completed": .done
        default: .other(wire)
        }
    }

    private static func id(_ value: JSONValue?) -> String? {
        if let string = value?.stringValue, !string.isEmpty { return string }
        if let number = value?.numberValue, let integer = Int(exactly: number) { return String(integer) }
        return nil
    }

    private static func ids(_ value: JSONValue?) -> [String] {
        value?.arrayValue?.compactMap { id($0) } ?? []
    }

    private static func nonEmpty(_ value: JSONValue?) -> String? {
        value?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func adding(_ ids: [String], to list: [String]) -> [String] {
        ids.reduce(into: list) { list, id in if !list.contains(id) { list.append(id) } }
    }

    private struct LineShape: Decodable {
        let content: [JSONValue]
        let toolUseResult: JSONValue?

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            content = container.lenient(Message.self, forKey: .message)?.content ?? []
            toolUseResult = container.lenient(JSONValue.self, forKey: .toolUseResult)
        }
        enum CodingKeys: String, CodingKey { case message, toolUseResult }

        struct Message: Decodable {
            let content: [JSONValue]
            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                content = container.lenient([JSONValue].self, forKey: .content) ?? []
            }
            enum CodingKeys: String, CodingKey { case content }
        }
    }
}
