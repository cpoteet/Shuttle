import ShuttleCore
import Testing
@testable import ShuttleUI

@MainActor
struct QuestionDraftTests {
    private static func question(_ text: String, multiple: Bool = false, header: String? = nil) -> AgentQuestion {
        AgentQuestion(question: text, header: header,
                      options: ["A", "B", "C"].map { AgentQuestion.Option(label: $0, detail: nil) },
                      allowsMultiple: multiple)
    }

    @Test func singlePickReplaces() {
        var draft = QuestionDraft([Self.question("Q")])
        draft.pick("A", in: 0)
        draft.pick("B", in: 0)
        #expect(draft.decision == .answer(["Q": ["B"]]))
    }

    private static func optional(_ text: String, options: [String] = ["A", "B"]) -> AgentQuestion {
        AgentQuestion(question: text, header: nil, options: options.map { .init(label: $0, detail: nil) },
                      allowsMultiple: false, isOptional: true, allowsOther: options.isEmpty)
    }

    @Test func anOptionalQuestionCanBeLeftOut() {
        var flow = QuestionFlow([Self.question("Q"), Self.optional("O"), Self.optional("T", options: [])])
        #expect(!flow.draft.isComplete)
        _ = flow.choose("A")
        #expect(flow.key(.confirm, editingOther: false) == .handled)
        #expect(flow.key(.confirm, editingOther: false) == .handled)
        #expect(flow.isOnSubmitStep)
        #expect(flow.key(.confirm, editingOther: false) == .respond(.answer(["Q": ["A"]])))
    }

    @Test func aSecondClickTakesAnOptionalPickBack() {
        var flow = QuestionFlow([Self.optional("O")])
        #expect(flow.choose("A") == .answer(["O": ["A"]]))
        #expect(flow.choose("A") == nil)
        #expect(flow.draft.decision == .answer([:]))
    }

    @Test func otherIsOfferedOnlyWhereItIsTaken() {
        var flow = QuestionFlow([Self.optional("O")])
        #expect(flow.key(.digit(3), editingOther: false) == .ignored)
        var typed = QuestionFlow([Self.optional("T", options: [])])
        #expect(typed.key(.digit(1), editingOther: false) == .openNote)
    }

    @Test func aSecretIsNeverShown() {
        var draft = QuestionDraft([AgentQuestion(question: "Key?", header: nil, options: [], allowsMultiple: false,
                                                 isSecret: true)])
        #expect(draft.shownAnswer(in: 0) == "")
        draft.setOther(" hunter 2 ", in: 0)
        #expect(draft.shownAnswer(in: 0) == "••••••")
        #expect(draft.decision == .answer(["Key?": [" hunter 2 "]]))
    }

    @Test func multiPickToggles() {
        var draft = QuestionDraft([Self.question("Q", multiple: true)])
        draft.pick("C", in: 0)
        draft.pick("A", in: 0)
        draft.pick("B", in: 0)
        draft.pick("C", in: 0)
        #expect(draft.decision == .answer(["Q": ["A", "B"]]))
        draft.pick("A", in: 0)
        draft.pick("B", in: 0)
        #expect(!draft.isComplete)
        #expect(draft.decision == nil)
    }

    @Test func otherReplacesSinglePick() {
        var draft = QuestionDraft([Self.question("Q")])
        draft.pick("A", in: 0)
        draft.setOther("Winter", in: 0)
        #expect(draft.decision == .answer(["Q": ["Winter"]]))
        draft.pick("B", in: 0)
        #expect(draft.decision == .answer(["Q": ["B"]]))
        #expect(draft.other(in: 0) == "")
    }

    @Test func otherJoinsMultiPicks() {
        var draft = QuestionDraft([Self.question("Q", multiple: true)])
        draft.pick("A", in: 0)
        draft.setOther("my text", in: 0)
        #expect(draft.decision == .answer(["Q": ["A", "my text"]]))
    }

    @Test func blankOtherIsIncomplete() {
        var draft = QuestionDraft([Self.question("Q")])
        draft.setOther("   ", in: 0)
        #expect(!draft.isComplete)
        #expect(draft.decision == nil)
        draft.setOther(" Winter ", in: 0)
        #expect(draft.decision == .answer(["Q": ["Winter"]]))
    }

    @Test func blankOtherKeepsSinglePick() {
        var draft = QuestionDraft([Self.question("Q")])
        draft.pick("A", in: 0)
        draft.setOther(" ", in: 0)
        #expect(draft.decision == .answer(["Q": ["A"]]))
    }

    @Test func decisionKeysAreQuestionTexts() {
        var draft = QuestionDraft([Self.question("Which season?", header: "Season"),
                                   Self.question("Which weekend things?", multiple: true, header: "Weekend")])
        draft.pick("A", in: 0)
        #expect(!draft.isComplete)
        draft.pick("B", in: 1)
        draft.pick("C", in: 1)
        #expect(draft.decision == .answer(["Which season?": ["A"], "Which weekend things?": ["B", "C"]]))
    }

    @Test func duplicateQuestionTextsKeepTheFirstAnswer() {
        var draft = QuestionDraft([Self.question("Q"), Self.question("Q")])
        draft.pick("A", in: 0)
        draft.pick("B", in: 1)
        #expect(draft.decision == .answer(["Q": ["A"]]))
    }

    @Test func outOfRangeIndexIsIgnored() {
        var draft = QuestionDraft([Self.question("Q")])
        draft.pick("A", in: 3)
        draft.setOther("x", in: -1)
        #expect(!draft.isComplete)
    }

    // MARK: - Flow

    @Test func singleQuestionAnswersOnFirstPick() {
        var flow = QuestionFlow([Self.question("Q")])
        #expect(!flow.hasSubmitStep)
        #expect(flow.key(.digit(2), editingOther: false) == .respond(.answer(["Q": ["B"]])))
    }

    @Test func singleMultiSelectNeedsConfirm() {
        var flow = QuestionFlow([Self.question("Q", multiple: true)])
        #expect(flow.key(.digit(1), editingOther: false) == .handled)
        #expect(flow.key(.digit(3), editingOther: false) == .handled)
        #expect(flow.key(.confirm, editingOther: false) == .respond(.answer(["Q": ["A", "C"]])))
    }

    @Test func pickMovesToNextTabThenSubmit() {
        var flow = QuestionFlow([Self.question("Q1"), Self.question("Q2", multiple: true)])
        #expect(flow.key(.digit(1), editingOther: false) == .handled)
        #expect(flow.step == 1)
        #expect(flow.key(.digit(2), editingOther: false) == .handled)
        #expect(flow.step == 1)
        #expect(flow.key(.confirm, editingOther: false) == .handled)
        #expect(flow.isOnSubmitStep)
        #expect(flow.key(.digit(1), editingOther: false) == .respond(.answer(["Q1": ["A"], "Q2": ["B"]])))
    }

    @Test func submitStepCancelGoesBack() {
        var flow = QuestionFlow([Self.question("Q1"), Self.question("Q2")])
        flow.go(to: 2)
        #expect(flow.isOnSubmitStep)
        #expect(flow.key(.digit(1), editingOther: false) == .ignored)
        #expect(flow.key(.digit(2), editingOther: false) == .handled)
        #expect(flow.step == 1)
    }

    @Test func lastDigitOpensOther() {
        var flow = QuestionFlow([Self.question("Q1"), Self.question("Q2")])
        #expect(flow.key(.digit(4), editingOther: false) == .openNote)
        flow.setOther("Winter", in: 0)
        #expect(flow.key(.digit(1), editingOther: true) == .ignored)
        #expect(flow.key(.confirm, editingOther: true) == .handled)
        #expect(flow.step == 1)
        #expect(flow.draft.decision == nil)
    }

    @Test func otherWritesOnlyItsOwnQuestion() {
        var flow = QuestionFlow([Self.question("Q1"), Self.question("Q2")])
        flow.go(to: 1)
        flow.setOther("Winter", in: 0)
        #expect(flow.draft.other(in: 0) == "Winter")
        #expect(flow.draft.other(in: 1) == "")
        #expect(!flow.draft.isAnswered(1))
    }

    @Test func twelveOptionsKeyOnlyTheFirstNine() {
        let labels = (1...12).map { "O\($0)" }
        var flow = QuestionFlow([AgentQuestion(question: "Q", header: nil,
                                               options: labels.map { .init(label: $0, detail: nil) },
                                               allowsMultiple: true)])
        #expect(flow.key(.digit(9), editingOther: false) == .handled)
        #expect(flow.draft.isPicked("O9", in: 0))
        #expect(flow.key(.digit(13), editingOther: false) == .ignored)
        #expect(flow.key(.digit(10), editingOther: false) == .ignored)
    }

    @Test func blankOtherFallsThroughToNext() {
        var flow = QuestionFlow([Self.question("Q1", multiple: true), Self.question("Q2")])
        #expect(flow.key(.confirm, editingOther: true) == .handled)
        #expect(flow.step == 1)
        #expect(flow.key(.confirm, editingOther: true) == .ignored)
        #expect(flow.step == 1)
    }

    @Test func escDeclinesAnywhere() {
        var flow = QuestionFlow([Self.question("Q1"), Self.question("Q2")])
        let decline = ApprovalDecision.deny(message: "The user declined to answer.", interrupt: true)
        #expect(flow.key(.cancel, editingOther: false) == .respond(decline))
        #expect(flow.key(.cancel, editingOther: true) == .respond(decline))
        flow.go(to: 2)
        #expect(flow.key(.cancel, editingOther: false) == .respond(decline))
    }

    @Test func arrowsMoveBetweenTabs() {
        var flow = QuestionFlow([Self.question("Q1"), Self.question("Q2")])
        #expect(flow.key(.previous, editingOther: false) == .handled)
        #expect(flow.step == 0)
        #expect(flow.key(.next, editingOther: false) == .handled)
        #expect(flow.key(.next, editingOther: false) == .handled)
        #expect(flow.isOnSubmitStep)
        #expect(flow.key(.next, editingOther: false) == .handled)
        #expect(flow.step == 2)
    }
}
