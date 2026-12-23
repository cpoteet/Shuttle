import Foundation

// See docs/notes/implementation-notes.md#tool-server-questions
package struct ServerQuestion: Equatable, Sendable {
    private enum Body: Equatable, Sendable {
        case approval
        case link(String)
        case form([Field])
    }

    private struct Field: Equatable, Sendable {
        let key: String
        let type: String?
        let question: AgentQuestion
        /// By the label the card shows.
        let values: [String: JSONValue]
    }

    package let message: String
    /// Named by the agent, unlike the message, which is the tool server's own.
    package let asker: String
    private let body: Body

    /// nil for what Shuttle can't show. `order`: the form's fields as the server lists them, when the agent says.
    package init?(message: String?, server: String?, mode: String?, schema: JSONValue?, order: [String] = [],
                  link: String?) {
        guard let message, !message.isEmpty else { return nil }
        self.message = message
        let asker = "Asked by the \(server ?? "unnamed") tool server"
        self.asker = asker
        switch mode ?? "form" {
        case "form":
            let properties = schema?["properties"]?.objectValue ?? [:]
            let required = schema?["required"]?.arrayValue?.compactMap(\.stringValue) ?? []
            var seen: Set<String> = []
            let keys = (order.filter { properties[$0] != nil } + required + properties.keys.sorted())
                .filter { seen.insert($0).inserted }
            body = keys.isEmpty ? .approval : .form(keys.map {
                Self.field($0, properties[$0] ?? .null, isRequired: required.contains($0),
                           message: "\(asker)\n\(message)")
            })
        case "url":
            guard let link, !link.isEmpty else { return nil }
            body = .link(link)
        default:
            return nil
        }
    }

    package var isApproval: Bool { body == .approval }
    package var isForm: Bool { if case .form = body { true } else { false } }

    /// The address a click may open: only the web, never a file or another app's scheme.
    package var link: URL? {
        guard case .link(let link) = body, let url = URL(string: link), url.host()?.isEmpty == false,
              ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
        return url
    }

    package var card: ApprovalRequest.Kind {
        switch body {
        case .approval:
            .tool(name: message, summary: message, detail: asker, sessionRule: nil, switchMode: nil)
        case .link(let address):
            .tool(name: message, summary: link?.absoluteString ?? address,
                  detail: asker + "\n" + (link == nil ? "Shuttle doesn't open this kind of address."
                      : "Open this link in your browser, then choose Allow."),
                  sessionRule: nil, switchMode: nil)
        case .form(let fields):
            .questions(fields.map(\.question))
        }
    }

    /// MCP's `action`, and `content` when there is any.
    package func answer(_ decision: ApprovalDecision) -> [String: JSONValue] {
        switch (decision, body) {
        case (.answer(let answers), .form(let fields)):
            let content = fields.compactMap { field in
                answers[field.question.question].flatMap { $0.isEmpty ? nil : (field.key, Self.value($0, for: field)) }
            }
            return ["action": "accept", "content": .object(Dictionary(content) { first, _ in first })]
        case (.allow, .approval), (.allowForSession, .approval), (.allowAndSetMode, .approval):
            return ["action": "accept", "content": [:]]
        case (.allow, .link), (.allowForSession, .link), (.allowAndSetMode, .link):
            return ["action": "accept"]
        default:
            return ["action": "decline"]
        }
    }

    package static func text(_ value: JSONValue) -> String {
        if let text = value.stringValue { return text }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    // MARK: - Forms

    private static func field(_ key: String, _ property: JSONValue, isRequired: Bool, message: String) -> Field {
        let type = property["type"]?.stringValue
        let choices = type == "boolean" ? [("Yes", true), ("No", false)]
            : distinct(choices(in: property["items"] ?? property))
        let title = property["title"]?.stringValue ?? key
        let label = title == key ? key : "\(title) (\(key))"
        let standard = property["default"].flatMap { $0.isNull ? nil : "Suggested: \(shown($0, among: choices))" }
        let lines = [message, label, property["description"]?.stringValue, standard].compactMap { $0 }
        let question = AgentQuestion(question: lines.joined(separator: "\n"), header: title,
                                     options: choices.map { AgentQuestion.Option(label: $0.0, detail: nil) },
                                     allowsMultiple: type == "array", isOptional: !isRequired,
                                     allowsOther: choices.isEmpty)
        return Field(key: key, type: type, question: question,
                     values: Dictionary(choices) { first, _ in first })
    }

    private static func shown(_ value: JSONValue, among choices: [(String, JSONValue)]) -> String {
        (value.arrayValue ?? [value]).map { part in choices.first { $0.1 == part }?.0 ?? text(part) }
            .joined(separator: ", ")
    }

    /// Choices that read the same show their values too, or picking one could send another.
    private static func distinct(_ choices: [(String, JSONValue)]) -> [(String, JSONValue)] {
        let counts = Dictionary(choices.map { ($0.0, 1) }, uniquingKeysWith: +)
        return choices.map { counts[$0.0] == 1 ? $0 : ("\($0.0) (\(text($0.1)))", $0.1) }
    }

    private static func choices(in property: JSONValue) -> [(String, JSONValue)] {
        if let options = (property["oneOf"] ?? property["anyOf"])?.arrayValue {
            return options.compactMap { option in
                option["const"].map { (option["title"]?.stringValue ?? text($0), $0) }
            }
        }
        let names = property["enumNames"]?.arrayValue ?? []
        return (property["enum"]?.arrayValue ?? []).enumerated().map { index, value in
            (names.indices.contains(index) ? names[index].stringValue ?? text(value) : text(value), value)
        }
    }

    private static func value(_ answers: [String], for field: Field) -> JSONValue {
        let values = answers.map { answer -> JSONValue in
            if let known = field.values[answer] { return known }
            // JSON has no infinity and no "not a number", so the answer could not be sent at all.
            guard field.type == "number" || field.type == "integer", let number = Double(answer), number.isFinite else {
                return .string(answer)
            }
            return .number(number)
        }
        return field.type == "array" ? .array(values) : values.first ?? .null
    }
}
