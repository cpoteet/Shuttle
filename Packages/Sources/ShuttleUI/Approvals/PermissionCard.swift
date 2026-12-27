import ShuttleCore
import SwiftUI

struct PermissionCard: View {
    let name: String
    let summary: String
    let detail: String?
    let sessionRule: String?
    let switchMode: ModeSwitch?
    /// Set when another agent than the session's own asks.
    let requester: String?
    let call: ToolCall?
    let agentName: String
    let keys: ApprovalKeyRouter?
    let place: SavePlace?
    let link: URL?
    let changes: [ProposedChangeRows]
    let takesNote: Bool
    let toolKind: ToolKind?
    let chooseFolder: () async -> URL?
    let respond: (ApprovalDecision) -> Void

    private enum Field { case card, note }

    private struct FolderPick: Equatable {
        let id = UUID()
        /// The key that asked for the panel, which may still be down.
        let key: UInt16?
    }

    @State private var isNoteOpen = false
    @State private var note = ""
    @State private var isAnswered = false
    @State private var gate = KeyEventGate()
    @Environment(\.panelBack) private var panelBack
    @Environment(\.isCardLeaving) private var isLeaving
    @State private var showsInput = false
    @State private var focusesNoteWhenShown = false
    /// Set from the choice until the panel closes; the card takes no other answer meanwhile.
    @State private var folderPick: FolderPick?
    @Environment(\.heldKey) private var heldKey
    @Environment(\.openURL) private var openURL
    @FocusState private var focus: Field?

    private var choices: [ApprovalChoice] {
        ApprovalChoices.forTool(name: name, sessionRule: sessionRule, switchMode: switchMode,
                                takesNote: takesNote, place: place)
    }

    private var isCommand: Bool {
        switch place {
        case .command: true
        case .file, .existingFile, .ownFolder: false
        case nil: call.map { $0.kind == .command } ?? true
        }
    }

    private var fullInput: String? {
        guard let input = call?.input, call?.kind != .command,
              !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return input
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                CardHeader(symbol: Self.symbol(call: call, toolKind: toolKind), thread: 1, title: name)
                if let requester {
                    Text(verbatim: ApprovalLook.askedBy(requester))
                        .font(ApprovalLook.detailFont)
                        .foregroundStyle(ShuttleTheme.secondaryText)
                }
                if let detail, !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(ApprovalLook.detailFont)
                        .foregroundStyle(ShuttleTheme.secondaryText)
                        .textSelection(.enabled)
                }
            }
            if !changes.isEmpty {
                changesBlock
            } else if summary != name {
                summaryBlock
            }
            if let link {
                Button("Open in Browser") { openURL(link) }
                    .help(link.absoluteString)
            }
            if let fullInput { inputDisclosure(fullInput) }
            if place == .ownFolder {
                Text("No folder chosen yet").font(ApprovalLook.bodyFont.weight(.medium))
            }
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
        .task(id: folderPick) { await pickFolder() }
        .onChange(of: isLeaving) { if isLeaving { folderPick = nil } }
    }

    static func symbol(call: ToolCall?, toolKind: ToolKind?) -> String {
        ToolRowView.symbol(for: call?.kind ?? toolKind ?? .command)
    }

    private var summaryBlock: some View {
        ApprovalScrollBlock(limits: ApprovalLook.command, scrollHint: ApprovalLook.scrollHint(for: summary)) {
            summaryText
        }
            .background(ShuttleTheme.codeBackground, in: ApprovalLook.blockShape)
    }

    private var changesBlock: some View {
        ApprovalScrollBlock(limits: ApprovalLook.changes, scrollHint: ProposedChangeRows.scrollHint(changes)) {
            ProposedChangesView(files: changes)
        }
        .background(ShuttleTheme.codeBackground)
        .clipShape(ApprovalLook.blockShape)
    }

    private var summaryText: some View {
        Text(verbatim: summary)
            .font(isCommand ? ApprovalLook.codeFont : ApprovalLook.bodyFont)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
    }

    private func inputDisclosure(_ input: String) -> some View {
        DisclosureGroup(isExpanded: $showsInput) {
            ApprovalScrollBlock(limits: ApprovalLook.input) {
                Text(verbatim: input)
                    .font(ApprovalLook.codeFont)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .background(ShuttleTheme.codeBackground, in: ApprovalLook.blockShape)
        } label: {
            Text("Full input")
                .font(ApprovalLook.detailFont)
                .foregroundStyle(ShuttleTheme.secondaryText)
        }
    }

    @ViewBuilder
    private func row(for choice: ApprovalChoice) -> some View {
        if choice.takesNote {
            ApprovalChoiceRow(key: choice.key, title: ApprovalLook.inlineCode(choice.title),
                              action: { send(ApprovalChoices.deny(note: isNoteOpen ? note : "")) }) {
                Button {
                    toggleNote()
                } label: {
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
            ApprovalChoiceRow(key: choice.key, title: ApprovalLook.inlineCode(choice.title),
                              isDefault: choice.id == ApprovalChoices.highlightedChoiceID(
                                  in: choices, isNoteOpen: isNoteOpen)) {
                if choice.picksFolder {
                    openFolderPanel()
                } else if let decision = choice.decision {
                    send(decision)
                }
            }
        }
    }

    private func openFolderPanel() {
        guard !isAnswered, !isLeaving, folderPick == nil else { return }
        folderPick = FolderPick(key: heldKey.pressed())
    }

    /// Cancelled when the card goes; what the panel gives after that is for nobody.
    private func pickFolder() async {
        guard let folderPick else { return }
        let isReleased = await heldKey.release(of: folderPick.key)
        guard !Task.isCancelled else { return }
        let folder = isReleased ? await chooseFolder() : nil
        guard !Task.isCancelled else { return }
        self.folderPick = nil
        if let folder { send(NoFolderApprovals.save(in: folder)) }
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
        guard gate.admits(), folderPick == nil else { return true }
        if key == .cancel, !EscapeOrder.isForTheCard(panelBack: panelBack) { return true }
        switch ApprovalChoices.toolKey(key, choices: choices, note: isNoteOpen ? note : nil) {
        case .respond(let decision):
            send(decision)
            return true
        case .openNote:
            if !isNoteOpen { toggleNote() } else { focus = .note }
            return true
        case .chooseFolder:
            openFolderPanel()
            return true
        case .handled:
            return true
        case .ignored:
            return false
        }
    }

    private func send(_ decision: ApprovalDecision) {
        guard !isAnswered, !isLeaving, folderPick == nil else { return }
        isAnswered = true
        respond(decision)
    }
}
