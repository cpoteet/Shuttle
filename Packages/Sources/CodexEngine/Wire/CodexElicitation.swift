import Foundation
import ShuttleCore

/// What a tool server asks the user. See docs/notes/implementation-notes.md#codex-app-access
struct CodexElicitation: Equatable, Sendable {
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

    private let message: String
    /// Named by Codex, unlike the message, which is the tool server's own.
    private let asker: String
    private let meta: JSONValue
    private let body: Body

    /// nil for what Shuttle can't show, such as a confirmation with this device.
    init?(_ params: JSONValue) {
        guard let message = params["message"]?.stringValue, !message.isEmpty else { return nil }
        self.message = message
        let asker = "Asked by the \(params["serverName"]?.stringValue ?? "unnamed") tool server"
        self.asker = asker
        meta = params["_meta"] ?? .null
        switch params["mode"]?.stringValue {
        case let mode? where mode.lowercased().hasSuffix("form"):
            let schema = params["requestedSchema"] ?? .null
            let required = schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? []
            body = required.isEmpty ? .approval : .form(required.map {
                Self.field($0, schema["properties"]?[$0] ?? .null, message: "\(asker)\n\(message)")
            })
        case "url":
            guard let link = params["url"]?.stringValue else { return nil }
            body = .link(link)
        default:
            return nil
        }
    }

    var isForm: Bool { if case .form = body { true } else { false } }

    var card: ApprovalRequest.Kind {
        switch body {
        case .approval:
            let subtitle = meta["subtitle"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            let input = app == nil ? inputLines : ""
            return .tool(name: message, summary: input.isEmpty ? message : input,
                         detail: [asker, subtitle].compactMap { $0 }.joined(separator: "\n"),
                         sessionRule: sessionRule, switchMode: nil)
        case .link(let link):
            return .tool(name: message, summary: link, detail: "\(asker)\nOpen this link in your browser, then choose Allow.",
                         sessionRule: nil, switchMode: nil)
        case .form(let fields):
            return .questions(fields.map(\.question))
        }
    }

    func answer(_ decision: ApprovalDecision) -> JSONValue {
        switch decision {
        case .allow, .allowAndSetMode:
            return ["action": "accept", "content": body == .approval ? [:] : .null]
        case .allowForSession:
            return ["action": "accept", "content": [:], "_meta": ["persist": "session"]]
        case .answer(let answers):
            guard case .form(let fields) = body else { return ["action": "decline"] }
            let content = fields.map { ($0.key, Self.value(answers[$0.question.question] ?? [], for: $0)) }
            return ["action": "accept", "content": .object(Dictionary(content) { first, _ in first })]
        case .deny:
            return ["action": "decline"]
        }
    }

    // MARK: - Approvals

    private var offersSession: Bool {
        meta["persist"] == "session" || meta["persist"]?.arrayValue?.contains("session") == true
    }

    private var app: String? {
        guard meta["connector_id"] == "computer-use" else { return nil }
        return shownParameters.first { $0["name"] == "app" }?["value"]?.stringValue
    }

    private var sessionRule: String? {
        guard offersSession else { return nil }
        if let app { return "everything in \(app)" }
        return meta["tool_name"]?.stringValue.map { "every \($0) call" }
    }

    private var shownParameters: [JSONValue] { meta["tool_params_display"]?.arrayValue ?? [] }

    private var inputLines: String {
        let shown = shownParameters.compactMap { parameter in
            (parameter["display_name"] ?? parameter["name"])?.stringValue.map { ($0, parameter["value"] ?? .null) }
        }
        let all = shown.isEmpty ? (meta["tool_params"]?.objectValue ?? [:]).sorted { $0.key < $1.key } : shown
        return all.map { "\($0.0): \(Self.text($0.1))" }.joined(separator: "\n")
    }

    private static func text(_ value: JSONValue) -> String {
        if let text = value.stringValue { return text }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    // MARK: - Forms

    private static func field(_ key: String, _ property: JSONValue, message: String) -> Field {
        let type = property["type"]?.stringValue
        let choices = type == "boolean" ? [("Yes", true), ("No", false)] : choices(in: property["items"] ?? property)
        let title = property["title"]?.stringValue ?? key
        let label = title == key ? key : "\(title) (\(key))"
        let lines = [message, label, property["description"]?.stringValue].compactMap { $0 }
        let question = AgentQuestion(question: lines.joined(separator: "\n"), header: title,
                                     options: choices.map { AgentQuestion.Option(label: $0.0, detail: nil) },
                                     allowsMultiple: type == "array")
        return Field(key: key, type: type, question: question,
                     values: Dictionary(choices) { first, _ in first })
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
            guard field.type == "number" || field.type == "integer", let number = Double(answer) else {
                return .string(answer)
            }
            return .number(number)
        }
        return field.type == "array" ? .array(values) : values.first ?? .null
    }
}
