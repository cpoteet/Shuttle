import ShuttleCore
import SwiftUI

struct QuestionCard: View {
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
    @State private var sideways = Lag()
    /// The step of the last move, so a body that runs before the next one knows it is due.
    @State private var settledStep = 0
    @Environment(\.panelBack) private var panelBack
    @Environment(\.isCardLeaving) private var isLeaving
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @FocusState private var focus: Field?

    init(questions: [AgentQuestion], requester: String? = nil, keys: ApprovalKeyRouter?,
         respond: @escaping (ApprovalDecision) -> Void) {
        self.requester = requester
        self.keys = keys
        self.respond = respond
        _flow = State(initialValue: QuestionFlow(questions))
    }

    private var questions: [AgentQuestion] { flow.questions }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                CardHeader(symbol: "questionmark.circle", thread: 3, title: title, place: place)
                if let requester {
                    Text(verbatim: ApprovalLook.askedBy(requester))
                        .font(ApprovalLook.detailFont)
                        .foregroundStyle(ShuttleTheme.secondaryText)
                }
            }
            if flow.hasSubmitStep { tabs }
            step
            HStack {
                Spacer()
                Button("Decline") { send(ApprovalChoices.decline) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(ShuttleTheme.secondaryText)
                    .font(ApprovalLook.detailFont)
            }
        }
        .approvalCard()
        .approvalKeys(router: keys, focus: $focus, card: .card, handle: handle)
    }

    private var title: String {
        if flow.hasSubmitStep { return flow.isOnSubmitStep ? "Your answers" : "Question" }
        guard let header = questions.first?.header, !header.isEmpty else { return "Question" }
        return header
    }

    private var place: String? {
        flow.hasSubmitStep && !flow.isOnSubmitStep ? "\(flow.step + 1) of \(questions.count)" : nil
    }

    // MARK: - Moving between steps

    private var step: some View {
        Group {
            if flow.isOnSubmitStep {
                submitStep
            } else if questions.indices.contains(flow.step) {
                questionStep(flow.step)
            }
        }
        .geometryGroup()
        .animation(Motion.move.curve) {
            $0.modifier(StepSlide(scale: displayScale, moves: !reduceMotion, start: sideways.start + dueMove,
                                  done: sideways.end))
        }
        .clipShape(Rectangle().inset(by: -ApprovalLook.padding))
        .onChange(of: flow.step) {
            sideways.go(dueMove)
            settledStep = flow.step
        }
    }

    private var dueMove: CGFloat { CGFloat((flow.step - settledStep).signum()) }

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
                    Image(systemName: "checkmark").font(.symbol(9, .bold))
                        .foregroundStyle(ShuttleTheme.added)
                }
            }
            .font(.system(size: TypeSize.detail, weight: flow.step == step ? .semibold : .regular))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(flow.step == step ? ActivityPalette.hover : .clear,
                        in: Capsule())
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
                            .font(.system(size: TypeSize.body, weight: .semibold))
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
        return ApprovalChoiceRow(key: key, title: AttributedString(option.label), subtitle: option.detail,
                                 isPicked: isPicked, action: {
            if let decision = flow.choose(option.label) { send(decision) }
        }) {
            Group {
                if allowsMultiple {
                    Image(systemName: isPicked ? "checkmark.square.fill" : "square")
                        .foregroundStyle(isPicked ? ShuttleTheme.accent : ShuttleTheme.tertiaryText)
                } else if isPicked {
                    Image(systemName: "checkmark")
                        .font(.symbol(11, .semibold))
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
        guard !isAnswered, !isLeaving else { return }
        isAnswered = true
        respond(decision)
    }
}

/// Brings a step in from the side it is on; what is laid out, and takes clicks, is in place at once.
private struct StepSlide: ViewModifier, Animatable {
    private static let distance: CGFloat = 26

    let scale: CGFloat
    let moves: Bool
    let start: CGFloat
    var done: CGFloat

    nonisolated var animatableData: CGFloat {
        get { done }
        set { done = newValue }
    }

    func body(content: Content) -> some View {
        let left = min(max(start - done, -1), 1)
        content
            .opacity(1 - abs(left))
            // `done` is animated already; animated again, the fade would trail behind the move.
            .animation(nil, value: left)
            .modifier(Shift(scale: scale, start: moves ? left * Self.distance : 0, done: 0).ignoredByLayout())
    }
}
