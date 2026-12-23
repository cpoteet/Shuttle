import Foundation
import ShuttleCore

/// `item/tool/requestUserInput`: questions that hold up the reply until they are answered.
struct CodexUserInput: Equatable, Sendable {
    private struct Entry: Equatable, Sendable {
        let id: String
        let question: AgentQuestion
    }

    /// Whether the reply stands still for the answer.
    let isBlocking: Bool
    private let entries: [Entry]

    /// nil unless every question reads: one left out would go back without an answer.
    init?(_ params: JSONValue) {
        isBlocking = params["isBlocking"]?.boolValue ?? true
        let list = params["questions"]?.arrayValue ?? []
        var texts: Set<String> = []
        entries = list.compactMap { entry in
            guard let id = entry["id"]?.stringValue, let text = entry["question"]?.stringValue,
                  texts.insert(text).inserted else { return nil }
            let options = (entry["options"]?.arrayValue ?? []).compactMap { option in
                option["label"]?.stringValue.map {
                    AgentQuestion.Option(label: $0, detail: option["description"]?.stringValue)
                }
            }
            return Entry(id: id, question: AgentQuestion(
                question: text, header: entry["header"]?.stringValue, options: options, allowsMultiple: false,
                isSecret: entry["isSecret"]?.boolValue == true,
                allowsOther: options.isEmpty || entry["isOther"]?.boolValue == true))
        }
        guard !entries.isEmpty, entries.count == list.count else { return nil }
    }

    var questions: [AgentQuestion] { entries.map(\.question) }

    /// No answer to any question for a no.
    func answer(_ decision: ApprovalDecision) -> JSONValue {
        guard case .answer(let answers) = decision else { return ["answers": [:]] }
        let given = entries.compactMap { entry in
            answers[entry.question.question].map { picked -> (String, JSONValue) in
                let labels = Set(entry.question.options.map(\.label))
                // Codex's own client marks words typed beside the options this way.
                let texts = picked.map { labels.isEmpty || labels.contains($0) ? $0 : "user_note: \($0)" }
                return (entry.id, ["answers": .array(texts.map(JSONValue.string))])
            }
        }
        return ["answers": .object(Dictionary(given) { first, _ in first })]
    }
}
