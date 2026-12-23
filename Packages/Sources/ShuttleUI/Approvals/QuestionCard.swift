import ShuttleCore
import SwiftUI

struct QuestionCard: View {
    let id: String
    /// Set when another agent than the session's own asks.
    let requester: String?
    let keys: ApprovalKeyRouter?
    let respond: (ApprovalDecision) -> Void

    private enum Field { case card, other }

    @State private var flow: QuestionFlow
    @State private var otherOpenSteps: Set<Int> = []
    @State private var focusesOtherWhenShown = false
    @State private var isAnswered = false
    @State private var gate = KeyEventGate()
    @Environment(\.panelBack) private var panelBack
    @FocusState private var focus: Field?

    init(id: String, questions: [AgentQuestion], requester: String? = nil, keys: ApprovalKeyRouter?,
         respond: @escaping (ApprovalDecision) -> Void) {
        self.id = id
        self.requester = requester
        self.keys = keys
        self.respond = respond
        _flow = State(initialValue: QuestionFlow(questions))
    }

    private var questions: [AgentQuestion] { flow.questions }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let requester {
                Text(verbatim: ApprovalLook.askedBy(requester))
                    .font(ApprovalLook.detailFont)
                    .foregroundStyle(ShuttleTheme.secondaryText)
            }
            if flow.hasSubmitStep {
                tabs
            } else if let header = questions.first?.header, !header.isEmpty {
                Text(verbatim: header)
                    .font(ApprovalLook.detailFont.weight(.medium))
                    .foregroundStyle(ShuttleTheme.secondaryText)
            }
            if flow.isOnSubmitStep {
                submitStep
            } else if questions.indices.contains(flow.step) {
                questionStep(flow.step)
            }
            HStack {
                Spacer()
                Button("Decline") { send(ApprovalChoices.decline) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(ShuttleTheme.secondaryText)
                    .font(ApprovalLook.detailFont)
            }
        }
        .approvalCard()
        .approvalKeys(id: id, router: keys, focus: $focus, card: .card, handle: handle)
    }

    // MARK: - Tabs

    private var tabs: some View {
        HStack(spacing: 4) {
            ForEach(questions.indices, id: \.self) { index in
                tab(title(of: index), isAnswered: flow.draft.isAnswered(index), step: index)
            }
            tab("Submit", isAnswered: false, step: questions.count)
            Spacer(minLength: 0)
        }
    }

    private func tab(_ title: String, isAnswered: Bool, step: Int) -> some View {
        Button {
            flow.go(to: step)
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: title)
                if isAnswered {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                        .foregroundStyle(ShuttleTheme.added)
                }
            }
            .font(.system(size: 12.5, weight: flow.step == step ? .semibold : .regular))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(flow.step == step ? Color.primary.opacity(0.07) : .clear,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func title(of index: Int) -> String {
        guard let header = questions[index].header, !header.isEmpty else { return "Question \(index + 1)" }
        return header
    }

    // MARK: - A question

    private func questionStep(_ index: Int) -> some View {
        let question = questions[index]
        let otherKey = ApprovalChoices.key(for: question.options.count + 1)
        let isOtherOpen = question.options.isEmpty || otherOpenSteps.contains(index)
            || !flow.draft.other(in: index).isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                ApprovalScrollBlock(limits: ApprovalLook.question) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: question.question)
                            .font(ApprovalLook.titleFont)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if question.isOptional {
                            Text("Optional")
                                .font(ApprovalLook.detailFont)
                                .foregroundStyle(ShuttleTheme.secondaryText)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(question.options.indices, id: \.self) { optionIndex in
                                optionRow(question.options[optionIndex],
                                          key: ApprovalChoices.key(for: optionIndex + 1), in: index,
                                          allowsMultiple: question.allowsMultiple)
                            }
                        }
                    }
                }
                if question.allowsOther, !question.options.isEmpty {
                    ApprovalChoiceRow(key: otherKey, title: AttributedString("Other")) { openOther() }
                }
                if isOtherOpen {
                    ApprovalNoteField(placeholder: "Your answer", text: otherBinding(index), isSecret: question.isSecret)
                        .focused($focus, equals: .other)
                        .onAppear(perform: takeRequestedFocus)
                        .onSubmit { _ = handle(.confirm, editingOther: true) }
                        .onExitCommand { _ = handle(.cancel) }
                        .padding(.leading, question.options.isEmpty ? 0 : 38)
                }
            }
            if question.allowsMultiple || question.isOptional || isOtherOpen {
                HStack {
                    Spacer()
                    Button(flow.hasSubmitStep ? "Next" : "Submit") { _ = handle(.confirm) }
                        .disabled(!flow.hasSubmitStep && !flow.draft.isComplete)
                }
            }
        }
    }

    private func optionRow(_ option: AgentQuestion.Option, key: Character?, in index: Int,
                           allowsMultiple: Bool) -> some View {
        let isPicked = flow.draft.isPicked(option.label, in: index)
        return ApprovalChoiceRow(key: key, title: AttributedString(option.label), subtitle: option.detail, action: {
            if let decision = flow.choose(option.label) { send(decision) }
        }) {
            Group {
                if allowsMultiple {
                    Image(systemName: isPicked ? "checkmark.square.fill" : "square")
                        .foregroundStyle(isPicked ? ShuttleTheme.accent : ShuttleTheme.tertiaryText)
                } else if isPicked {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(ShuttleTheme.accent)
                }
            }
            .padding(.horizontal, 10)
        }
    }

    private func otherBinding(_ index: Int) -> Binding<String> {
        Binding(get: { flow.draft.other(in: index) }, set: { flow.setOther($0, in: index) })
    }

    private func isFreeText(_ step: Int) -> Bool {
        questions.indices.contains(step) && questions[step].options.isEmpty
    }

    private func openOther() {
        otherOpenSteps.insert(flow.step)
        focusesOtherWhenShown = true
        focus = .other
    }

    /// A field added in the same update that asks for its focus misses the request, so it asks again on appearing.
    private func takeRequestedFocus() {
        guard focusesOtherWhenShown else { return }
        focusesOtherWhenShown = false
        focus = .other
    }

    // MARK: - Submit

    private var submitStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
                ForEach(questions.indices, id: \.self) { index in
                    GridRow {
                        Text(verbatim: title(of: index) + ":")
                            .foregroundStyle(ShuttleTheme.secondaryText)
                        let answer = flow.draft.shownAnswer(in: index)
                        Text(verbatim: answer.isEmpty ? "Not answered" : answer)
                            .foregroundStyle(answer.isEmpty ? ShuttleTheme.tertiaryText : .primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .font(ApprovalLook.bodyFont)
            VStack(alignment: .leading, spacing: 2) {
                ApprovalChoiceRow(key: "1", title: AttributedString("Submit answers"),
                                  isDefault: flow.draft.isComplete, isEnabled: flow.draft.isComplete) {
                    if let decision = flow.draft.decision { send(decision) }
                }
                ApprovalChoiceRow(key: "2", title: AttributedString("Cancel")) {
                    flow.go(to: flow.step - 1)
                }
            }
        }
    }

    // MARK: - Keys

    private func handle(_ key: ApprovalKey) -> Bool {
        handle(key, editingOther: focus == .other)
    }

    private func handle(_ key: ApprovalKey, editingOther: Bool) -> Bool {
        guard gate.admits() else { return true }
        if key == .cancel, !EscapeOrder.isForTheCard(panelBack: panelBack) { return true }
        switch flow.key(key, editingOther: editingOther) {
        case .respond(let decision):
            send(decision)
            return true
        case .openNote:
            openOther()
            return true
        case .handled, .chooseFolder:
            if focus == .other { focus = isFreeText(flow.step) ? .other : .card }
            return true
        case .ignored:
            return false
        }
    }

    private func send(_ decision: ApprovalDecision) {
        guard !isAnswered else { return }
        isAnswered = true
        respond(decision)
    }
}
