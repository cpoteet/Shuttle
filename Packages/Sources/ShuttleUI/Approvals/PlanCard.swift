import ShuttleCore
import SwiftUI

struct PlanCard: View {
    let id: String
    let text: String
    let approvals: [ModeSwitch]
    let agentName: String
    let keys: ApprovalKeyRouter?
    let respond: (ApprovalDecision) -> Void

    private enum Field { case card, note }

    @State private var note = ""
    @State private var isAnswered = false
    @State private var gate = KeyEventGate()
    @Environment(\.panelBack) private var panelBack
    @FocusState private var focus: Field?

    private var choices: [ApprovalChoice] { ApprovalChoices.forPlan(approvals: approvals) }
    private var approvalChoices: [ApprovalChoice] { choices.filter { $0.decision != nil } }
    private var keepPlanning: ApprovalChoice? { choices.first { $0.takesNote } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Plan").font(ApprovalLook.titleFont)
            plan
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
        .approvalKeys(id: id, router: keys, focus: $focus, card: .card, handle: handle)
    }

    private var plan: some View {
        ApprovalScrollBlock(limits: ApprovalLook.plan) { planText }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(ShuttleTheme.rowBackground, in: ApprovalLook.blockShape)
            .overlay(ApprovalLook.blockShape.strokeBorder(ApprovalLook.border.opacity(0.6), lineWidth: 1))
    }

    private var planText: some View {
        MarkdownView(text)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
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
        guard !isAnswered else { return }
        isAnswered = true
        respond(decision)
    }
}
