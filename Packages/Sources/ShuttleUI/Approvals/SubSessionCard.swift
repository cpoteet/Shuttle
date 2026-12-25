import ShuttleCore
import SwiftUI

struct SubSessionCard: View {
    let title: String
    let brief: String
    let model: String?
    let agentName: String
    let keys: ApprovalKeyRouter?
    let respond: (ApprovalDecision) -> Void

    private enum Field { case card, note }

    @State private var isNoteOpen: Bool
    @State private var note = ""
    @State private var isAnswered = false
    @State private var gate = KeyEventGate()
    @State private var focusesNoteWhenShown = false
    @Environment(\.panelBack) private var panelBack
    @Environment(\.isCardLeaving) private var isLeaving
    @FocusState private var focus: Field?

    init(title: String, brief: String, model: String?, agentName: String, keys: ApprovalKeyRouter?,
         isNoteOpen: Bool = false, respond: @escaping (ApprovalDecision) -> Void) {
        self.title = title
        self.brief = brief
        self.model = model
        self.agentName = agentName
        self.keys = keys
        self.respond = respond
        _isNoteOpen = State(initialValue: isNoteOpen)
    }

    private let choices = ApprovalChoices.forSubSession

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardHeader(symbol: "arrow.turn.down.right", thread: 4, title: "Start a sub-session?")
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title)
                    .font(ApprovalLook.bodyFont.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if let model {
                    Text(verbatim: "Model: " + model)
                        .font(ApprovalLook.detailFont)
                        .foregroundStyle(ShuttleTheme.secondaryText)
                }
            }
            .textSelection(.enabled)
            CardDocument(text: brief)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(choices) { choice in row(for: choice) }
            }
            if isNoteOpen {
                ApprovalNoteField(placeholder: ApprovalChoices.denyNotePrompt(agentName: agentName), text: $note)
                    .focused($focus, equals: .note)
                    .onAppear(perform: takeRequestedFocus)
                    .onSubmit { _ = handle(.confirm) }
                    .onExitCommand { _ = handle(.cancel) }
            }
        }
        .approvalCard()
        .approvalKeys(router: keys, focus: $focus, card: .card, handle: handle)
    }

    @ViewBuilder
    private func row(for choice: ApprovalChoice) -> some View {
        if choice.takesNote {
            ApprovalChoiceRow(key: choice.key, title: AttributedString(choice.title),
                              action: { send(ApprovalChoices.notNow(note: isNoteOpen ? note : "")) }) {
                Button(action: toggleNote) {
                    Image(systemName: isNoteOpen ? "chevron.up" : "chevron.down")
                        .font(.symbol(10, .semibold))
                        .foregroundStyle(ShuttleTheme.secondaryText)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(ApprovalChoices.denyNotePrompt(agentName: agentName))
            }
        } else {
            ApprovalChoiceRow(key: choice.key, title: AttributedString(choice.title),
                              isDefault: choice.id == ApprovalChoices.highlightedChoiceID(
                                  in: choices, isNoteOpen: isNoteOpen)) {
                if let decision = choice.decision { send(decision) }
            }
        }
    }

    private func toggleNote() {
        isNoteOpen.toggle()
        focusesNoteWhenShown = isNoteOpen
        focus = isNoteOpen ? .note : .card
    }

    /// A field added in the same update that asks for its focus misses the request, so it asks again on appearing.
    private func takeRequestedFocus() {
        guard focusesNoteWhenShown else { return }
        focusesNoteWhenShown = false
        focus = .note
    }

    private func handle(_ key: ApprovalKey) -> Bool {
        guard gate.admits() else { return true }
        if key == .cancel, !EscapeOrder.isForTheCard(panelBack: panelBack) { return true }
        switch ApprovalChoices.subSessionKey(key, note: isNoteOpen ? note : nil) {
        case .respond(let decision):
            send(decision)
            return true
        case .openNote:
            toggleNote()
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
