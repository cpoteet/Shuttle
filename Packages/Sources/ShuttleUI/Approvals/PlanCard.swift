import ShuttleCore
import SwiftUI

struct PlanCard: View {
    let text: String
    let approvals: [ModeSwitch]
    let agentName: String
    let keys: ApprovalKeyRouter?
    let respond: (ApprovalDecision) -> Void

    private enum Field { case card, note }

    @State private var isFolded = false
    @State private var note = ""
    @State private var isAnswered = false
    @State private var gate = KeyEventGate()
    @Environment(\.panelBack) private var panelBack
    @Environment(\.isCardLeaving) private var isLeaving
    @FocusState private var focus: Field?

    private var choices: [ApprovalChoice] { ApprovalChoices.forPlan(approvals: approvals) }
    private var approvalChoices: [ApprovalChoice] { choices.filter { $0.decision != nil } }
    private var keepPlanning: ApprovalChoice? { choices.first { $0.takesNote } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardHeader(symbol: "list.bullet.rectangle", thread: 0, title: "Plan") { foldButton }
            if !isFolded { CardDocument(text: text) }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(approvalChoices) { choice in
                    ApprovalChoiceRow(key: choice.key, title: AttributedString(choice.title),
                                      isDefault: choice.id == approvalChoices.first?.id) {
                        if let decision = choice.decision { send(decision) }
                    }
                }
            }
            feedback
        }
        .approvalCard()
        .approvalKeys(router: keys, focus: $focus, card: .card, handle: handle)
    }

    private var foldButton: some View {
        Button { isFolded.toggle() } label: {
            Image(systemName: isFolded ? "chevron.right" : "chevron.down")
                .font(.symbol(10, .semibold))
                .foregroundStyle(ShuttleTheme.secondaryText)
                .frame(width: 28, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isFolded ? "Show plan" : "Fold plan")
        .accessibilityLabel(Text(isFolded ? "Show plan" : "Fold plan"))
    }

    private var feedback: some View {
        HStack(spacing: 8) {
            KeyBadge(key: keepPlanning?.key)
                .padding(.leading, 10)
            ApprovalNoteField(placeholder: ApprovalChoices.planNotePrompt(agentName: agentName), text: $note)
                .focused($focus, equals: .note)
                .onSubmit { _ = handle(.confirm, isEditingNote: true) }
                .onExitCommand { _ = handle(.cancel) }
            Button("Keep planning") { send(ApprovalChoices.planFeedback(note)) }
        }
    }

    private func handle(_ key: ApprovalKey) -> Bool {
        handle(key, isEditingNote: focus == .note)
    }

    private func handle(_ key: ApprovalKey, isEditingNote: Bool) -> Bool {
        guard gate.admits() else { return true }
        if key == .cancel, !EscapeOrder.isForTheCard(panelBack: panelBack) { return true }
        switch ApprovalChoices.planKey(key, choices: choices, note: note, isEditingNote: isEditingNote) {
        case .respond(let decision):
            send(decision)
            return true
        case .openNote:
            focus = .note
            return true
        case .handled, .chooseFolder:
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

/// A plan or a brief to read before the answer.
struct CardDocument: View {
    let text: String

    var body: some View {
        ApprovalScrollBlock(limits: ApprovalLook.plan) {
            MarkdownView(text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(ShuttleTheme.rowBackground, in: ApprovalLook.blockShape)
        .overlay(ApprovalLook.blockShape.strokeBorder(ApprovalLook.border.opacity(0.6), lineWidth: 1))
    }
}
