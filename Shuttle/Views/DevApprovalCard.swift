import ShuttleCore
import SwiftUI

struct DevApprovalCard: View {
    let request: ApprovalRequest
    let respond: (ApprovalDecision) -> Void

    @State private var picked: [Int: Set<String>] = [:]
    @State private var otherText: [Int: String] = [:]
    @State private var feedback = ""

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                ViewThatFits(in: .vertical) {
                    content
                    ScrollView { content }
                }
                .frame(maxHeight: 240)
                actions
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch request.kind {
            case .tool(let name, let summary, let detail, _):
                toolContent(name: name, summary: summary, detail: detail)
            case .questions(let questions):
                questionsContent(questions)
            case .plan(let text):
                planContent(text)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var actions: some View {
        switch request.kind {
        case .tool(_, _, _, let canAllowForSession):
            toolActions(canAllowForSession: canAllowForSession)
        case .questions(let questions):
            questionsActions(questions)
        case .plan:
            planActions
        }
    }

    // MARK: - Tool

    @ViewBuilder
    private func toolContent(name: String, summary: String, detail: String?) -> some View {
        Text(verbatim: name).font(.headline)
        Text(verbatim: summary)
            .font(.system(.body, design: .monospaced))
            .textSelection(.enabled)
        if let detail {
            Text(verbatim: detail)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    private func toolActions(canAllowForSession: Bool) -> some View {
        HStack {
            Button("Allow") { respond(.allow) }
            if canAllowForSession {
                Button("Allow for session") { respond(.allowForSession) }
            }
            Button("Deny") { respond(.deny(message: "The user denied this.")) }
        }
    }

    // MARK: - Questions

    private func questionsContent(_ questions: [AgentQuestion]) -> some View {
        ForEach(questions.indices, id: \.self) { index in
            questionView(questions[index], at: index)
        }
    }

    private func questionsActions(_ questions: [AgentQuestion]) -> some View {
        HStack {
            Button("Send answers") { respond(.answer(answers(for: questions))) }
                .disabled(!questions.indices.allSatisfy { !answer(for: questions[$0], at: $0).isEmpty })
            Button("Skip") { respond(.deny(message: "The user skipped the question.")) }
        }
    }

    private func questionView(_ question: AgentQuestion, at index: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let header = question.header {
                Text(verbatim: header).font(.caption).foregroundStyle(.secondary)
            }
            Text(verbatim: question.question).font(.headline)
            ForEach(question.options.indices, id: \.self) { optionIndex in
                let option = question.options[optionIndex]
                VStack(alignment: .leading, spacing: 0) {
                    Toggle(isOn: isPicked(option.label, at: index, allowsMultiple: question.allowsMultiple)) {
                        Text(verbatim: option.label)
                    }
                    if let detail = option.detail {
                        Text(verbatim: detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            TextField("Other", text: Binding(
                get: { otherText[index] ?? "" },
                set: { text in
                    otherText[index] = text
                    if !question.allowsMultiple, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        picked[index] = []
                    }
                }
            ))
        }
    }

    private func isPicked(_ label: String, at index: Int, allowsMultiple: Bool) -> Binding<Bool> {
        Binding(
            get: { picked[index]?.contains(label) ?? false },
            set: { isOn in
                var labels = allowsMultiple ? picked[index] ?? [] : []
                if isOn { labels.insert(label) } else { labels.remove(label) }
                picked[index] = labels
                if isOn, !allowsMultiple { otherText[index] = "" }
            }
        )
    }

    /// Single-choice sends the pick or the typed text; multi-select sends the picked labels then the typed text.
    private func answer(for question: AgentQuestion, at index: Int) -> [String] {
        let typed = (otherText[index] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let labels = question.options.map(\.label).filter { picked[index]?.contains($0) ?? false }
        if question.allowsMultiple { return typed.isEmpty ? labels : labels + [typed] }
        return typed.isEmpty ? Array(labels.prefix(1)) : [typed]
    }

    private func answers(for questions: [AgentQuestion]) -> [String: [String]] {
        Dictionary(
            questions.indices.map { (questions[$0].question, answer(for: questions[$0], at: $0)) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    // MARK: - Plan

    @ViewBuilder
    private func planContent(_ text: String) -> some View {
        Text("Plan").font(.headline)
        Text(verbatim: text)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var planActions: some View {
        Button("Approve") { respond(.allow) }
        HStack {
            TextField("Feedback", text: $feedback)
            Button("Keep planning") {
                let message = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
                respond(.deny(message: message.isEmpty ? "Keep planning; do not start yet." : message))
            }
        }
    }
}
