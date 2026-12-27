import ShuttleCore
import Testing
@testable import ShuttleUI

@MainActor
struct ApprovalChoicesTests {
    @Test func toolWithRuleOffersFourChoices() {
        let choices = ApprovalChoices.forTool(name: "Write", sessionRule: "`python3 *`", switchMode: ApprovalTestData.acceptEdits)
        #expect(choices.map(\.title) == [
            "Allow",
            "Allow for this session: `python3 *`",
            "Allow and switch to Accept edits",
            "Deny",
        ])
        #expect(choices.map(\.key) == ["1", "2", "3", "4"])
        #expect(choices.map(\.decision) == [
            .allow,
            .allowForSession,
            .allowAndSetMode("acceptEdits"),
            .deny(message: nil, interrupt: true),
        ])
        #expect(choices.map(\.takesNote) == [false, false, false, true])
        #expect(Set(choices.map(\.id)).count == 4)
    }

    @Test func modeChoicesShowTheEngineWording() {
        let tool = ApprovalChoices.forTool(name: "Edit", sessionRule: nil,
                                           switchMode: ModeSwitch(title: "Allow and go", modeID: "go"))
        #expect(tool.map(\.title) == ["Allow", "Allow and go", "Deny"])
        #expect(tool[1].decision == .allowAndSetMode("go"))
        let plan = ApprovalChoices.forPlan(approvals: [ModeSwitch(title: "Approve into A", modeID: "a"),
                                                       ModeSwitch(title: "Approve into B", modeID: "b")])
        #expect(plan.map(\.title) == ["Approve into A", "Approve into B", "Keep planning"])
        #expect(plan.map(\.decision) == [.allowAndSetMode("a"), .allowAndSetMode("b"), nil])
    }

    @Test func toolWithoutRuleHasNoSessionChoice() {
        let choices = ApprovalChoices.forTool(name: "Bash", sessionRule: nil, switchMode: nil)
        #expect(choices.map(\.title) == ["Allow", "Deny"])
        #expect(choices.map(\.key) == ["1", "2"])
        #expect(!choices.contains { $0.decision == .allowForSession })
    }

    @Test func fileToolWithoutRuleKeepsAcceptEditsSecond() {
        let choices = ApprovalChoices.forTool(name: "Edit", sessionRule: nil, switchMode: ApprovalTestData.acceptEdits)
        #expect(choices.map(\.title) == ["Allow", "Allow and switch to Accept edits", "Deny"])
        #expect(choices.map(\.key) == ["1", "2", "3"])
    }

    // MARK: - Sub-sessions

    @Test func aSubSessionStartsOrNot() {
        let choices = ApprovalChoices.forSubSession
        #expect(choices.map(\.title) == ["Start", "Not now"])
        #expect(choices.map(\.key) == ["1", "2"])
        #expect(choices.map(\.decision) == [.allow, .deny(message: nil, interrupt: false)])
        #expect(ApprovalChoices.notNow(note: " Later \n") == .deny(message: "Later", interrupt: false))
        #expect(ApprovalChoices.notNow(note: " ") == .deny(message: nil, interrupt: false))
    }

    @Test func subSessionKeysNeverDropANote() {
        let notNow = ApprovalKeyOutcome.respond(.deny(message: nil, interrupt: false))
        let noted = ApprovalKeyOutcome.respond(.deny(message: "Later", interrupt: false))
        let closed: [(ApprovalKey, ApprovalKeyOutcome)] = [
            (.confirm, .respond(.allow)), (.digit(1), .respond(.allow)), (.digit(2), notNow), (.digit(3), .ignored),
            (.cancel, notNow), (.tab, .openNote), (.next, .ignored),
        ]
        for (key, outcome) in closed { #expect(ApprovalChoices.subSessionKey(key, note: nil) == outcome) }
        let open: [(ApprovalKey, ApprovalKeyOutcome)] = [
            (.confirm, noted), (.cancel, noted), (.digit(1), .ignored), (.tab, .ignored),
        ]
        for (key, outcome) in open { #expect(ApprovalChoices.subSessionKey(key, note: "Later") == outcome) }
        #expect(ApprovalChoices.subSessionKey(.confirm, note: "") == notNow)
    }

    // MARK: - Without a folder

    @Test func aFileElsewhereOrACommandCanGoToAnotherFolder() {
        for place in [SavePlace.file, .command] {
            let choices = ApprovalChoices.forTool(name: "Write", sessionRule: nil, switchMode: nil, place: place)
            #expect(choices.map(\.title) == ["Allow", "Choose another folder…", "Deny"])
            #expect(choices.map(\.key) == ["1", "2", "3"])
            #expect(choices.map(\.decision) == [.allow, nil, .deny(message: nil, interrupt: true)])
            #expect(choices.map(\.picksFolder) == [false, true, false])
            #expect(choices.map(\.takesNote) == [false, false, true])
            #expect(ApprovalChoices.highlightedChoiceID(in: choices, isNoteOpen: false) == "allow")
            #expect(ApprovalChoices.toolKey(.confirm, choices: choices, note: nil) == .respond(.allow))
            #expect(ApprovalChoices.toolKey(.digit(2), choices: choices, note: nil) == .chooseFolder)
            #expect(ApprovalChoices.toolKey(.digit(3), choices: choices, note: nil)
                == .respond(ApprovalChoices.bareDeny))
        }
    }

    @Test func aFileInShuttlesOwnFolderAsksForAFolderFirst() {
        let choices = ApprovalChoices.forTool(name: "Write", sessionRule: nil, switchMode: nil, place: .ownFolder)
        #expect(choices.map(\.title) == ["Choose a folder…", "Allow", "Deny"])
        #expect(choices.map(\.key) == ["1", "2", "3"])
        #expect(choices.map(\.picksFolder) == [true, false, false])
        #expect(ApprovalChoices.highlightedChoiceID(in: choices, isNoteOpen: false) == choices.first?.id)
        #expect(ApprovalChoices.toolKey(.confirm, choices: choices, note: nil) == .chooseFolder)
        #expect(ApprovalChoices.toolKey(.digit(1), choices: choices, note: nil) == .chooseFolder)
        #expect(ApprovalChoices.toolKey(.digit(2), choices: choices, note: nil) == .respond(.allow))
        #expect(ApprovalChoices.toolKey(.cancel, choices: choices, note: nil) == .respond(ApprovalChoices.bareDeny))
        #expect(ApprovalChoices.toolKey(.tab, choices: choices, note: nil) == .openNote)
        #expect(ApprovalChoices.toolKey(.confirm, choices: choices, note: "to trips")
            == .respond(.deny(message: "to trips", interrupt: false)))
        #expect(ApprovalChoices.toolKey(.digit(1), choices: choices, note: "to trips") == .ignored)
    }

    @Test func anEditOfAFileThatExistsHasNoFolderChoice() {
        let choices = ApprovalChoices.forTool(name: "Edit", sessionRule: nil, switchMode: nil, place: .existingFile)
        #expect(choices.map(\.title) == ["Allow", "Deny"])
        #expect(choices.map(\.takesNote) == [false, true])
    }

    @Test func aSubagentsRequestHasNoFolderChoice() {
        for place in [SavePlace.file, .command, .ownFolder] {
            let choices = ApprovalChoices.forTool(name: "Write", sessionRule: nil, switchMode: nil, takesNote: false,
                                                  place: place)
            #expect(choices.map(\.title) == ["Allow", "Deny"])
            #expect(ApprovalChoices.toolKey(.confirm, choices: choices, note: nil) == .respond(.allow))
        }
    }

    @Test func emptyNoteDenyInterrupts() {
        #expect(ApprovalChoices.deny(note: "") == .deny(message: nil, interrupt: true))
        #expect(ApprovalChoices.deny(note: "  \n ") == .deny(message: nil, interrupt: true))
    }

    @Test func noteDenyContinues() {
        #expect(ApprovalChoices.deny(note: " use two.txt instead ")
            == .deny(message: "use two.txt instead", interrupt: false))
    }

    @Test func planWithoutAutoHasThreeApprovals() {
        let choices = ApprovalChoices.forPlan(approvals: ApprovalTestData.plan(offersAuto: false))
        #expect(choices.map(\.title) == ["Approve and accept edits", "Approve, ask before edits", "Keep planning"])
        #expect(choices.map(\.decision) == [.allowAndSetMode("acceptEdits"), .allowAndSetMode("default"), nil])
        #expect(choices.map(\.key) == ["1", "2", "3"])
        #expect(choices.last?.takesNote == true)
    }

    @Test func planWithAutoLeadsWithAuto() {
        let choices = ApprovalChoices.forPlan(approvals: ApprovalTestData.plan(offersAuto: true))
        #expect(choices.map(\.title) == [
            "Approve and use Auto", "Approve and accept edits", "Approve, ask before edits", "Keep planning",
        ])
        #expect(choices.map(\.decision) == [
            .allowAndSetMode("auto"), .allowAndSetMode("acceptEdits"), .allowAndSetMode("default"), nil,
        ])
        #expect(choices.map(\.key) == ["1", "2", "3", "4"])
    }

    @Test func planFeedbackIsDenyWithoutInterrupt() {
        #expect(ApprovalChoices.planFeedback("Use the line: goodbye")
            == .deny(message: "Use the line: goodbye", interrupt: false))
        #expect(ApprovalChoices.planFeedback("   ") == .deny(message: "Keep planning.", interrupt: false))
    }

    // MARK: - Keys

    @Test func keysReadFromCharacters() {
        #expect(ApprovalKey(characters: "3") == .digit(3))
        #expect(ApprovalKey(characters: "\r") == .confirm)
        #expect(ApprovalKey(characters: "\u{1B}") == .cancel)
        #expect(ApprovalKey(characters: "\t") == .tab)
        #expect(ApprovalKey(characters: "0") == nil)
        #expect(ApprovalKey(characters: "a") == nil)
        #expect(ApprovalKey(characters: "12") == nil)
    }

    @Test func toolDigitsAnswerAtOnce() {
        let choices = ApprovalChoices.forTool(name: "Write", sessionRule: "`x`", switchMode: ApprovalTestData.acceptEdits)
        #expect(ApprovalChoices.toolKey(.digit(2), choices: choices, note: nil) == .respond(.allowForSession))
        #expect(ApprovalChoices.toolKey(.digit(4), choices: choices, note: nil)
            == .respond(.deny(message: nil, interrupt: true)))
        #expect(ApprovalChoices.toolKey(.digit(5), choices: choices, note: nil) == .ignored)
        #expect(ApprovalChoices.toolKey(.confirm, choices: choices, note: nil) == .respond(.allow))
        #expect(ApprovalChoices.toolKey(.cancel, choices: choices, note: nil)
            == .respond(.deny(message: nil, interrupt: true)))
        #expect(ApprovalChoices.toolKey(.tab, choices: choices, note: nil) == .openNote)
    }

    @Test func toolKeysWhileWritingANote() {
        let choices = ApprovalChoices.forTool(name: "Bash", sessionRule: nil, switchMode: nil)
        #expect(ApprovalChoices.toolKey(.confirm, choices: choices, note: "use b.md")
            == .respond(.deny(message: "use b.md", interrupt: false)))
        #expect(ApprovalChoices.toolKey(.confirm, choices: choices, note: "")
            == .respond(.deny(message: nil, interrupt: true)))
        #expect(ApprovalChoices.toolKey(.cancel, choices: choices, note: "use b.md")
            == .respond(.deny(message: nil, interrupt: true)))
        #expect(ApprovalChoices.toolKey(.digit(1), choices: choices, note: "use b.md") == .ignored)
        #expect(ApprovalChoices.toolKey(.tab, choices: choices, note: "use b.md") == .ignored)
    }

    @Test func planKeys() {
        let choices = ApprovalChoices.forPlan(approvals: ApprovalTestData.plan(offersAuto: true))
        func key(_ key: ApprovalKey, _ note: String = "", editing: Bool = false) -> ApprovalKeyOutcome {
            ApprovalChoices.planKey(key, choices: choices, note: note, isEditingNote: editing)
        }
        #expect(key(.digit(1)) == .respond(.allowAndSetMode("auto")))
        #expect(key(.digit(4)) == .openNote)
        #expect(key(.confirm) == .respond(.allowAndSetMode("auto")))
        #expect(key(.tab) == .openNote)
        #expect(key(.cancel) == .respond(.deny(message: "Keep planning.", interrupt: false)))
        #expect(key(.confirm, "smaller steps", editing: true)
            == .respond(.deny(message: "smaller steps", interrupt: false)))
        #expect(key(.confirm, " ", editing: true) == .ignored)
        #expect(key(.digit(2), "x", editing: true) == .ignored)
        #expect(key(.cancel, " ", editing: true) == .respond(.deny(message: "Keep planning.", interrupt: false)))
    }

    @Test func planEscapeSendsTypedFeedback() {
        let choices = ApprovalChoices.forPlan(approvals: ApprovalTestData.plan(offersAuto: true))
        for editing in [true, false] {
            #expect(ApprovalChoices.planKey(.cancel, choices: choices, note: " smaller steps ", isEditingNote: editing)
                == .respond(.deny(message: "smaller steps", interrupt: false)))
        }
    }

    @Test func planDigitWithTypedFeedbackFocusesTheNote() {
        let choices = ApprovalChoices.forPlan(approvals: ApprovalTestData.plan(offersAuto: true))
        for digit in 1...4 {
            #expect(ApprovalChoices.planKey(.digit(digit), choices: choices, note: "smaller steps", isEditingNote: false)
                == .openNote)
        }
        #expect(ApprovalChoices.planKey(.digit(1), choices: choices, note: "  ", isEditingNote: false)
            == .respond(.allowAndSetMode("auto")))
    }

    @Test func allowIsHighlightedOnlyWhileTheNoteIsClosed() {
        let choices = ApprovalChoices.forTool(name: "Bash", sessionRule: nil, switchMode: nil)
        #expect(ApprovalChoices.highlightedChoiceID(in: choices, isNoteOpen: false) == "allow")
        #expect(ApprovalChoices.highlightedChoiceID(in: choices, isNoteOpen: true) == nil)
    }

    @Test func planReturnSendsTypedFeedbackWhenTheFieldLostFocus() {
        let choices = ApprovalChoices.forPlan(approvals: ApprovalTestData.plan(offersAuto: true))
        #expect(ApprovalChoices.planKey(.confirm, choices: choices, note: "smaller steps", isEditingNote: false)
            == .respond(.deny(message: "smaller steps", interrupt: false)))
        #expect(ApprovalChoices.planKey(.confirm, choices: choices, note: "  ", isEditingNote: false)
            == .respond(.allowAndSetMode("auto")))
    }

    @Test func notePromptsNameTheAgent() {
        #expect(ApprovalChoices.denyNotePrompt(agentName: "Codex") == "Tell Codex what to do differently")
        #expect(ApprovalChoices.planNotePrompt(agentName: "Claude") == "Tell Claude what to change")
    }

    @Test func numbersPastNineHaveNoKey() {
        #expect(ApprovalChoices.key(for: 9) == "9")
        #expect(ApprovalChoices.key(for: 10) == nil)
        #expect(ApprovalChoices.key(for: 0) == nil)
        let choices = ApprovalChoices.forTool(name: "Bash", sessionRule: nil, switchMode: nil)
        #expect(ApprovalChoices.toolKey(.digit(12), choices: choices, note: nil) == .ignored)
    }
}
