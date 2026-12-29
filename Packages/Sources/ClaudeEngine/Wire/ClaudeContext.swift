import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#context-from-the-cli
enum ClaudeContext {
    /// `get_context_usage` requests use ids of their own, outside the `shuttle-<n>` counter.
    static let requestIDPrefix = "shuttle-context-"

    static func requestLine(id: String) throws -> Data {
        try ClaudeControl.requestLine(id: id, request: ["subtype": "get_context_usage"])
    }

    /// nil without a total or a window.
    static func usage(from payload: JSONValue) -> ContextUsage? {
        guard let used = tokens(payload["totalTokens"]), let window = tokens(payload["maxTokens"]), window > 0 else {
            return nil
        }
        let compactsItself = payload["isAutoCompactEnabled"]?.boolValue == true
        return ContextUsage(usedTokens: used, windowTokens: window,
                            autoCompactTokens: compactsItself ? tokens(payload["autoCompactThreshold"]) : nil,
                            breakdown: breakdown(from: payload))
    }

    /// What each server's instructions take, by its name.
    static func instructionTokens(from payload: JSONValue) -> [String: Int] {
        (payload["mcpInstructions"]?.arrayValue ?? []).reduce(into: [:]) { all, entry in
            if let name = entry["serverName"]?.stringValue { all[name] = tokens(entry["tokens"]) }
        }
    }

    // MARK: - Helpers

    private static func breakdown(from payload: JSONValue) -> ContextBreakdown? {
        let categories = (payload["categories"]?.arrayValue ?? []).compactMap(category)
        let loadedTools = (payload["mcpTools"]?.arrayValue ?? []).filter { $0["isLoaded"]?.boolValue == true }
        let lists = [
            list("mcp_tools", "MCP tools", loadedTools, name: "name", detail: "serverName"),
            list("memory_files", "Memory files", payload["memoryFiles"]?.arrayValue, name: "path", detail: "type"),
            list("custom_agents", "Custom agents", payload["agents"]?.arrayValue, name: "agentType", detail: "source"),
            list("skills", "Skills", payload["skills"]?["skillFrontmatter"]?.arrayValue, name: "name",
                 detail: "source"),
        ].compactMap { $0 }
        guard !categories.isEmpty || !lists.isEmpty else { return nil }
        return ContextBreakdown(categories: categories, lists: lists)
    }

    private static func category(_ entry: JSONValue) -> ContextBreakdown.Category? {
        guard let id = entry["id"]?.stringValue, let name = entry["name"]?.stringValue,
              let tokens = tokens(entry["tokens"]),
              let kind = entry["kind"]?.stringValue.flatMap(ContextBreakdown.Category.Kind.init(rawValue:)) else {
            return nil
        }
        return ContextBreakdown.Category(id: id, name: name, tokens: tokens, kind: kind)
    }

    /// Largest first, in the reported order when equal; nil when empty.
    private static func list(_ id: String, _ title: String, _ entries: [JSONValue]?, name: String,
                             detail: String) -> ContextBreakdown.ItemList? {
        let items = (entries ?? []).compactMap { entry -> ContextBreakdown.Item? in
            guard let name = entry[name]?.stringValue, let tokens = tokens(entry["tokens"]) else { return nil }
            return ContextBreakdown.Item(name: name, detail: entry[detail]?.stringValue, tokens: tokens)
        }
        guard !items.isEmpty else { return nil }
        let sorted = items.enumerated().sorted { ($1.element.tokens, $0.offset) < ($0.element.tokens, $1.offset) }
        return ContextBreakdown.ItemList(id: id, title: title, items: sorted.map(\.element))
    }

    private static func tokens(_ value: JSONValue?) -> Int? {
        value?.numberValue.flatMap { Int(exactly: $0.rounded()) }.flatMap { $0 >= 0 ? $0 : nil }
    }
}

/// Which `get_context_usage` request is in flight and when the next may go out.
struct ClaudeContextRequests {
    /// `replacement` makes an answer asked for before it wrong; the others only make it less complete.
    enum Trigger { case replacement, growth, toolResult }

    private static let toolResultSpacing: Duration = .seconds(10)

    private var asked = 0
    private var lastAskedAt: ContinuousClock.Instant?
    private var inFlight: String?
    private var isOutdated = false
    private var asksAgain = false

    /// The id to ask with; nil when nothing is to be sent.
    mutating func trigger(_ trigger: Trigger, at now: ContinuousClock.Instant) -> String? {
        if trigger == .toolResult, let lastAskedAt, now - lastAskedAt < Self.toolResultSpacing { return nil }
        guard inFlight == nil else {
            asksAgain = true
            if trigger == .replacement { isOutdated = true }
            return nil
        }
        return ask(at: now)
    }

    /// `id` was answered or given up on. `next` is the id to ask again with.
    mutating func finish(_ id: String, at now: ContinuousClock.Instant) -> (isShown: Bool, next: String?) {
        guard id == inFlight else { return (false, nil) }
        inFlight = nil
        let isShown = !isOutdated
        return (isShown, asksAgain ? ask(at: now) : nil)
    }

    private mutating func ask(at now: ContinuousClock.Instant) -> String {
        asked += 1
        let id = ClaudeContext.requestIDPrefix + String(asked)
        inFlight = id
        isOutdated = false
        asksAgain = false
        lastAskedAt = now
        return id
    }
}

// MARK: - The reply, decoded only in part

/// The `get_context_usage` keys Shuttle reads; the rest of the reply describes the user's setup.
struct NarrowContextReply: Decodable {
    let value: JSONValue

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var object: [String: JSONValue] = [:]
        for key in [CodingKeys.totalTokens, .maxTokens, .autoCompactThreshold, .isAutoCompactEnabled] {
            if let value = container.lenient(JSONValue.self, forKey: key) { object[key.rawValue] = value }
        }
        object["categories"] = Self.entries(of: CategoryKeys.self, in: container, forKey: .categories)
        object["mcpTools"] = Self.entries(of: ToolKeys.self, in: container, forKey: .mcpTools)
        object["mcpInstructions"] = Self.entries(of: InstructionKeys.self, in: container, forKey: .mcpInstructions)
        object["memoryFiles"] = Self.entries(of: MemoryFileKeys.self, in: container, forKey: .memoryFiles)
        object["agents"] = Self.entries(of: AgentKeys.self, in: container, forKey: .agents)
        if let skills = try? container.nestedContainer(keyedBy: SkillsKeys.self, forKey: .skills),
           let entries = Self.entries(of: SkillKeys.self, in: skills, forKey: .skillFrontmatter) {
            object["skills"] = ["skillFrontmatter": entries]
        }
        value = .object(object)
    }

    private static func entries<Keys: CodingKey & CaseIterable, Outer>(
        of keys: Keys.Type, in container: KeyedDecodingContainer<Outer>, forKey key: Outer) -> JSONValue? {
        container.lossyArray(of: Entry<Keys>.self, forKey: key).map { .array($0.elements.map(\.value)) }
    }

    private struct Entry<Keys: CodingKey & CaseIterable>: Decodable {
        let value: JSONValue

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            var object: [String: JSONValue] = [:]
            for key in Keys.allCases {
                if let value = container.lenient(JSONValue.self, forKey: key) { object[key.stringValue] = value }
            }
            value = .object(object)
        }
    }

    enum CodingKeys: String, CodingKey {
        case totalTokens, maxTokens, autoCompactThreshold, isAutoCompactEnabled, categories, mcpTools,
             mcpInstructions, memoryFiles, agents, skills
    }
    private enum CategoryKeys: String, CodingKey, CaseIterable { case id, name, tokens, kind }
    private enum ToolKeys: String, CodingKey, CaseIterable { case name, serverName, tokens, isLoaded }
    private enum InstructionKeys: String, CodingKey, CaseIterable { case serverName, tokens }
    private enum MemoryFileKeys: String, CodingKey, CaseIterable { case path, type, tokens }
    private enum AgentKeys: String, CodingKey, CaseIterable { case agentType, source, tokens }
    private enum SkillsKeys: String, CodingKey { case skillFrontmatter }
    private enum SkillKeys: String, CodingKey, CaseIterable { case name, source, tokens }
}
