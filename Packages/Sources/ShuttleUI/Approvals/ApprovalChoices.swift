import Foundation
import ShuttleCore

struct ApprovalChoice: Equatable, Identifiable {
    let id: String
    let title: String
    let key: Character?
    /// nil: the choice needs the note field or the folder panel before it can answer.
    let decision: ApprovalDecision?
    let takesNote: Bool
    var picksFolder = false
}

enum ApprovalKeyOutcome: Equatable {
    case respond(ApprovalDecision)
    case openNote
    case chooseFolder
    case handled
    case ignored
}

// See docs/notes/implementation-notes.md#approval-cards
enum ApprovalChoices {
    static let keepPlanningNote = "Keep planning."
    static let decline = ApprovalDecision.deny(message: "The user declined to answer.", interrupt: true)
    static let bareDeny = ApprovalDecision.deny(message: nil, interrupt: true)

    static func forTool(name: String, sessionRule: String?, switchMode: ModeSwitch?,
                        takesNote: Bool = true, place: SavePlace? = nil) -> [ApprovalChoice] {
        var choices = [ApprovalChoice(id: "allow", title: "Allow", key: nil, decision: .allow, takesNote: false)]
        if let sessionRule {
            choices.append(ApprovalChoice(id: "allowForSession", title: "Allow for this session: \(sessionRule)",
                                          key: nil, decision: .allowForSession, takesNote: false))
        }
        if let switchMode {
            choices.append(ApprovalChoice(id: "allowAndSwitchMode", title: switchMode.title, key: nil,
                                          decision: .allowAndSetMode(switchMode.modeID), takesNote: false))
        }
        choices.append(ApprovalChoice(id: "deny", title: "Deny", key: nil, decision: bareDeny,
                                      takesNote: takesNote))
        // The chosen folder travels as a note.
        if let place, place != .existingFile, takesNote {
            let isFirst = place == .ownFolder
            choices.insert(ApprovalChoice(id: "chooseFolder",
                                          title: isFirst ? "Choose a folder…" : "Choose another folder…", key: nil,
                                          decision: nil, takesNote: false, picksFolder: true), at: isFirst ? 0 : 1)
        }
        return numbered(choices)
    }

    static func forPlan(approvals: [ModeSwitch]) -> [ApprovalChoice] {
        let choices = approvals.map { approval in
            ApprovalChoice(id: "approve-" + approval.modeID, title: approval.title, key: nil,
                           decision: .allowAndSetMode(approval.modeID), takesNote: false)
        }
        return numbered(choices + [ApprovalChoice(id: "keepPlanning", title: "Keep planning", key: nil,
                                                  decision: nil, takesNote: true)])
    }

    static let forSubSession = numbered([
        ApprovalChoice(id: "start", title: "Start", key: nil, decision: .allow, takesNote: false),
        ApprovalChoice(id: "notNow", title: "Not now", key: nil, decision: notNow(note: ""), takesNote: true),
    ])

    /// The agent goes on without the sub-session.
    static func notNow(note: String) -> ApprovalDecision {
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return .deny(message: note.isEmpty ? nil : note, interrupt: false)
    }

    static func deny(note: String) -> ApprovalDecision {
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return note.isEmpty ? bareDeny : .deny(message: note, interrupt: false)
    }

    static func denyNotePrompt(agentName: String) -> String { "Tell \(agentName) what to do differently" }
    static func planNotePrompt(agentName: String) -> String { "Tell \(agentName) what to change" }

    static func key(for number: Int) -> Character? {
        (1...9).contains(number) ? Character(String(number)) : nil
    }

    static func planFeedback(_ note: String) -> ApprovalDecision {
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return .deny(message: note.isEmpty ? keepPlanningNote : note, interrupt: false)
    }

    /// Return's choice; none while the Deny note is open, where Return sends the note.
    static func highlightedChoiceID(in choices: [ApprovalChoice], isNoteOpen: Bool) -> String? {
        isNoteOpen ? nil : choices.first?.id
    }

    // MARK: - Keys

    /// `note` is the open note field's text, or nil while it is closed.
    static func toolKey(_ key: ApprovalKey, choices: [ApprovalChoice], note: String?) -> ApprovalKeyOutcome {
        if let note {
            switch key {
            case .confirm: return .respond(deny(note: note))
            case .cancel: return .respond(bareDeny)
            default: return .ignored
            }
        }
        switch key {
        case .digit(let digit): return choose(digit, in: choices)
        case .confirm: return choices.first.map(outcome) ?? .ignored
        case .cancel: return .respond(bareDeny)
        case .tab: return choices.contains(where: \.takesNote) ? .openNote : .handled
        case .previous, .next: return .ignored
        }
    }

    /// Typed feedback is never dropped: Return and Esc send it, and a digit focuses it instead of approving.
    static func planKey(_ key: ApprovalKey, choices: [ApprovalChoice], note: String,
                        isEditingNote: Bool) -> ApprovalKeyOutcome {
        if key == .cancel { return .respond(planFeedback(note)) }
        let hasNote = !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if key == .confirm, hasNote { return .respond(planFeedback(note)) }
        if isEditingNote { return .ignored }
        if case .digit = key, hasNote { return .openNote }
        switch key {
        case .digit(let digit): return choose(digit, in: choices)
        case .confirm: return choices.first?.decision.map(ApprovalKeyOutcome.respond) ?? .ignored
        case .tab: return .openNote
        case .cancel, .previous, .next: return .ignored
        }
    }

    /// `note` is the open note field's text, or nil while it is closed. A typed note is never dropped.
    static func subSessionKey(_ key: ApprovalKey, note: String?) -> ApprovalKeyOutcome {
        switch key {
        case .cancel: .respond(notNow(note: note ?? ""))
        case .confirm: .respond(note.map(notNow) ?? .allow)
        case .digit(let digit): note == nil ? choose(digit, in: forSubSession) : .ignored
        case .tab: note == nil ? .openNote : .ignored
        case .previous, .next: .ignored
        }
    }

    private static func choose(_ digit: Int, in choices: [ApprovalChoice]) -> ApprovalKeyOutcome {
        guard let key = key(for: digit), let choice = choices.first(where: { $0.key == key }) else { return .ignored }
        return outcome(of: choice)
    }

    private static func outcome(of choice: ApprovalChoice) -> ApprovalKeyOutcome {
        if let decision = choice.decision { return .respond(decision) }
        if choice.picksFolder { return .chooseFolder }
        return choice.takesNote ? .openNote : .ignored
    }

    private static func numbered(_ choices: [ApprovalChoice]) -> [ApprovalChoice] {
        choices.enumerated().map { index, choice in
            ApprovalChoice(id: choice.id, title: choice.title, key: key(for: index + 1),
                           decision: choice.decision, takesNote: choice.takesNote, picksFolder: choice.picksFolder)
        }
    }
}
