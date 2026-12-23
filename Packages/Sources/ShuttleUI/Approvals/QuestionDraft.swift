import Foundation
import ShuttleCore

struct QuestionDraft {
    let questions: [AgentQuestion]
    private var picks: [Set<String>]
    private var others: [String]

    init(_ questions: [AgentQuestion]) {
        self.questions = questions
        picks = Array(repeating: [], count: questions.count)
        others = Array(repeating: "", count: questions.count)
    }

    mutating func pick(_ label: String, in question: Int) {
        guard questions.indices.contains(question) else { return }
        if questions[question].allowsMultiple {
            if picks[question].contains(label) { picks[question].remove(label) } else { picks[question].insert(label) }
        } else if questions[question].isOptional, picks[question].contains(label) {
            picks[question] = []
        } else {
            picks[question] = [label]
            others[question] = ""
        }
    }

    mutating func setOther(_ text: String, in question: Int) {
        guard questions.indices.contains(question) else { return }
        others[question] = text
        if !questions[question].allowsMultiple, !Self.isBlank(text) { picks[question] = [] }
    }

    func isPicked(_ label: String, in question: Int) -> Bool {
        questions.indices.contains(question) && picks[question].contains(label)
    }

    func other(in question: Int) -> String {
        questions.indices.contains(question) ? others[question] : ""
    }

    func answer(in question: Int) -> [String] {
        guard questions.indices.contains(question) else { return [] }
        if questions[question].isSecret, picks[question].isEmpty {
            return others[question].isEmpty ? [] : [others[question]]
        }
        let labels = questions[question].options.map(\.label).filter { picks[question].contains($0) }
        let other = others[question].trimmingCharacters(in: .whitespacesAndNewlines)
        return other.isEmpty ? labels : labels + [other]
    }

    func isAnswered(_ question: Int) -> Bool { !answer(in: question).isEmpty }

    var isComplete: Bool { questions.indices.allSatisfy { isAnswered($0) || questions[$0].isOptional } }

    /// The answer as the card may show it.
    func shownAnswer(in question: Int) -> String {
        let answer = answer(in: question)
        guard questions.indices.contains(question), questions[question].isSecret else {
            return answer.joined(separator: ", ")
        }
        return answer.isEmpty ? "" : "••••••"
    }

    var decision: ApprovalDecision? {
        guard isComplete else { return nil }
        return .answer(Dictionary(questions.indices.filter(isAnswered).map { (questions[$0].question, answer(in: $0)) },
                                  uniquingKeysWith: { first, _ in first }))
    }

    private static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// The question card's tabs: one step per question, then a Submit step when there is more than one question.
struct QuestionFlow {
    private(set) var draft: QuestionDraft
    private(set) var step = 0

    init(_ questions: [AgentQuestion]) {
        draft = QuestionDraft(questions)
    }

    var questions: [AgentQuestion] { draft.questions }
    var hasSubmitStep: Bool { questions.count > 1 }
    var isOnSubmitStep: Bool { hasSubmitStep && step == questions.count }
    private var lastStep: Int { hasSubmitStep ? questions.count : max(questions.count - 1, 0) }

    mutating func go(to step: Int) {
        self.step = min(max(step, 0), lastStep)
    }

    /// A single-choice pick moves on, and answers at once when it is the only question.
    mutating func choose(_ label: String) -> ApprovalDecision? {
        guard !isOnSubmitStep, questions.indices.contains(step) else { return nil }
        draft.pick(label, in: step)
        return questions[step].allowsMultiple || !draft.isAnswered(step) ? nil : advance()
    }

    mutating func setOther(_ text: String, in question: Int) {
        draft.setOther(text, in: question)
    }

    mutating func advance() -> ApprovalDecision? {
        if !hasSubmitStep { return draft.decision }
        go(to: step + 1)
        return nil
    }

    mutating func key(_ key: ApprovalKey, editingOther: Bool) -> ApprovalKeyOutcome {
        if key == .cancel { return .respond(ApprovalChoices.decline) }
        if editingOther, key != .confirm { return .ignored }
        if isOnSubmitStep {
            switch key {
            case .digit(1), .confirm: return draft.decision.map(ApprovalKeyOutcome.respond) ?? .ignored
            case .digit(2), .previous:
                go(to: step - 1)
                return .handled
            case .next: return .handled
            default: return .ignored
            }
        }
        guard questions.indices.contains(step) else { return .ignored }
        switch key {
        case .digit(let digit):
            guard ApprovalChoices.key(for: digit) != nil else { return .ignored }
            let options = questions[step].options
            if digit == options.count + 1 { return questions[step].allowsOther ? .openNote : .ignored }
            guard options.indices.contains(digit - 1) else { return .ignored }
            return choose(options[digit - 1].label).map(ApprovalKeyOutcome.respond) ?? .handled
        case .confirm:
            guard questions[step].allowsMultiple || questions[step].isOptional || draft.isAnswered(step) else {
                return .ignored
            }
            guard hasSubmitStep || draft.isComplete else { return .ignored }
            return advance().map(ApprovalKeyOutcome.respond) ?? .handled
        case .previous:
            go(to: step - 1)
            return .handled
        case .next:
            go(to: step + 1)
            return .handled
        case .cancel, .tab:
            return .ignored
        }
    }
}
