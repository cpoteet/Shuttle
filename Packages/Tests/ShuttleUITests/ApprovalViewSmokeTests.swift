import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor
struct ApprovalViewSmokeTests {
    private static func host(_ view: some View) -> CGSize {
        let host = NSHostingView(rootView: view.frame(width: 680))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    private static let questions = [
        AgentQuestion(question: "Which season?", header: "Season",
                      options: [.init(label: "Spring", detail: "Mild."), .init(label: "Summer", detail: nil)],
                      allowsMultiple: false),
        AgentQuestion(question: "Which weekend things?", header: nil,
                      options: [.init(label: "Reading", detail: "Books.")], allowsMultiple: true),
    ]

    @Test func everyKindLaysOut() {
        let kinds: [ApprovalRequest.Kind] = [
            .tool(name: "Bash", summary: "touch one.txt", detail: "Create a file", sessionRule: "`touch *`",
                  switchMode: nil),
            .tool(name: "Write", summary: "/tmp/a.md", detail: nil, sessionRule: nil, switchMode: ApprovalTestData.acceptEdits),
            .questions(Self.questions),
            .questions(Array(Self.questions.prefix(1))),
            .plan(text: "# Plan\n\n1. Create hello.txt", approvals: ApprovalTestData.plan(offersAuto: true)),
            .subSession(title: "Read the notes", brief: "Read `docs/notes` and list what is out of date.",
                        model: "some-model"),
        ]
        for kind in kinds {
            let view = ApprovalView(request: ApprovalRequest(id: "r", toolCallID: nil, kind: kind), agentName: "Agent",
                                    call: ToolCall(id: "t", name: "x", kind: .other, summary: "x", input: "{}"),
                                    keys: ApprovalKeyRouter(settleTime: .zero)) { _ in }
            #expect(Self.host(view).height > 40)
        }
    }

    private static func toolCard(requester: String?) -> ApprovalView {
        ApprovalView(request: ApprovalRequest(id: "r", toolCallID: nil,
                                              kind: .tool(name: "Bash", summary: "touch one.txt", detail: nil,
                                                          sessionRule: nil, switchMode: nil),
                                              requester: requester),
                     agentName: "Agent", keys: ApprovalKeyRouter(settleTime: .zero)) { _ in }
    }

    @Test func aChangeTakesThePlaceOfThePath() {
        func height(_ places: [[DiffLine]]?) -> CGFloat {
            let changes = places.map { [ProposedChange(path: "/tmp/a.md", effect: .create, places: $0)] } ?? []
            return Self.host(ApprovalView(request: ApprovalRequest(
                id: "r", toolCallID: nil, kind: .tool(name: "Write", summary: "/tmp/a.md", detail: nil,
                                                      sessionRule: nil, switchMode: nil),
                toolKind: .edit, changes: changes), agentName: "Agent",
                                          keys: ApprovalKeyRouter(settleTime: .zero)) { _ in }).height
        }
        let lines = Array(repeating: DiffLine(kind: .added, text: "a"), count: 5)
        #expect(height([lines]) - height([[lines[0]]]) >= 50)
        #expect(height([lines]) > height(nil))
    }

    /// A subagent's edit comes without its call, but the request still says what it is.
    @Test func aCardShowsWhatKindOfToolAsks() {
        func symbol(_ call: ToolKind?, _ request: ToolKind?) -> String {
            PermissionCard.symbol(call: call.map { ToolCall(id: "t", name: "x", kind: $0, summary: "x") }, toolKind: request)
        }
        #expect(symbol(.read, .edit) == ToolRowView.symbol(for: .read))
        #expect(symbol(nil, .edit) == ToolRowView.symbol(for: .edit))
        #expect(symbol(nil, nil) == "terminal")
    }

    @Test func requesterLineShows() {
        #expect(Self.host(Self.toolCard(requester: "Atlas")).height > Self.host(Self.toolCard(requester: nil)).height)
        #expect(ApprovalLook.askedBy("Atlas") == "Asked by Atlas")
    }

    @Test func requesterCardTakesNoNote() {
        let choices = ApprovalChoices.forTool(name: "Bash", sessionRule: "`touch *`", switchMode: nil,
                                              takesNote: false)
        #expect(choices.map(\.id) == ["allow", "allowForSession", "deny"])
        #expect(choices.allSatisfy { !$0.takesNote })
        #expect(ApprovalChoices.toolKey(.tab, choices: choices, note: nil) == .handled)
        #expect(ApprovalChoices.toolKey(.digit(3), choices: choices, note: nil) == .respond(ApprovalChoices.bareDeny))
        #expect(ApprovalChoices.toolKey(.cancel, choices: choices, note: nil) == .respond(ApprovalChoices.bareDeny))
    }

    @Test func routerReachesNothingWithoutACard() {
        #expect(!ApprovalKeyRouter(settleTime: .zero).handle(.confirm, isRepeat: false))
        #expect(!ApprovalKeyRouter(settleTime: .zero).handle(.confirm, isRepeat: true))
    }

    @Test func inlineCodeKeepsTheText() {
        let text = ApprovalLook.inlineCode("Allow for this session: `python3 *`, Bash(ls)")
        #expect(String(text.characters) == "Allow for this session: python3 *, Bash(ls)")
        #expect(text.runs.count == 3)
    }
}

/// Keys from the message box reach a card on screen through the router.
@MainActor
struct ApprovalRouterTests {
    private final class Box {
        var decisions: [ApprovalDecision] = []
    }

    private static func show(_ kind: ApprovalRequest.Kind,
                             requester: String? = nil) -> (ApprovalKeyRouter, Box, NSWindow) {
        let router = ApprovalKeyRouter(settleTime: .zero)
        let box = Box()
        let view = ApprovalView(request: ApprovalRequest(id: UUID().uuidString, toolCallID: nil, kind: kind,
                                                         requester: requester),
                                agentName: "Agent", keys: router) { box.decisions.append($0) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 700), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: 680))
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        return (router, box, window)
    }

    private static func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    private static let bash = ApprovalRequest.Kind.tool(name: "Bash", summary: "touch a", detail: nil,
                                                        sessionRule: nil, switchMode: nil)

    @Test func returnAllows() {
        let (router, box, window) = Self.show(Self.bash)
        defer { window.close() }
        #expect(router.handle(.confirm, isRepeat: false))
        #expect(box.decisions == [.allow])
        #expect(router.handle(.digit(1), isRepeat: false))
        #expect(box.decisions == [.allow])
    }

    @Test func tabThenReturnIsABareDeny() {
        let (router, box, window) = Self.show(Self.bash)
        defer { window.close() }
        #expect(router.handle(.tab, isRepeat: false))
        Self.settle()
        #expect(router.handle(.confirm, isRepeat: false))
        #expect(box.decisions == [.deny(message: nil, interrupt: true)])
    }

    @Test func tabOpensNoNoteOnARequestersCard() {
        let (router, box, window) = Self.show(Self.bash, requester: "Atlas")
        defer { window.close() }
        let height = window.contentView?.fittingSize.height
        #expect(router.handle(.tab, isRepeat: false))
        Self.settle()
        #expect(window.contentView?.fittingSize.height == height)
        #expect(router.handle(.digit(2), isRepeat: false))
        #expect(box.decisions == [.deny(message: nil, interrupt: true)])
    }

    @Test func unusedKeyIsNotTaken() {
        let (router, box, window) = Self.show(Self.bash)
        defer { window.close() }
        #expect(!router.handle(.digit(7), isRepeat: false))
        #expect(box.decisions.isEmpty)
    }

    @Test func digitAnswersASingleQuestion() {
        let question = AgentQuestion(question: "Which?", header: nil,
                                     options: [.init(label: "A", detail: nil), .init(label: "B", detail: nil)],
                                     allowsMultiple: false)
        let (router, box, window) = Self.show(.questions([question]))
        defer { window.close() }
        #expect(router.handle(.digit(2), isRepeat: false))
        #expect(box.decisions == [.answer(["Which?": ["B"]])])
    }

    @Test func escOnAPlanKeepsPlanning() {
        let (router, box, window) = Self.show(.plan(text: "1. Do it",
                                                    approvals: ApprovalTestData.plan(offersAuto: false)))
        defer { window.close() }
        #expect(router.handle(.cancel, isRepeat: false))
        #expect(box.decisions == [.deny(message: "Keep planning.", interrupt: false)])
    }

    @Test func heldKeyRepeatsAreSwallowed() {
        let (router, box, window) = Self.show(Self.bash)
        defer { window.close() }
        #expect(router.handle(.confirm, isRepeat: true))
        #expect(router.handle(.digit(2), isRepeat: true))
        #expect(box.decisions.isEmpty)
        #expect(router.handle(.confirm, isRepeat: false))
        #expect(box.decisions == [.allow])
    }

    @Test func cardGoneLeavesTheRouterEmpty() {
        let (router, box, window) = Self.show(Self.bash)
        window.contentView = nil
        window.close()
        Self.settle()
        #expect(!router.handle(.confirm, isRepeat: false))
        #expect(box.decisions.isEmpty)
    }
}

@MainActor
struct ApprovalRouterSettleTests {
    private final class Clock {
        var now = ContinuousClock.now
    }

    private final class Keys {
        var taken: [ApprovalKey] = []
    }

    @Test func aNewCardIgnoresRoutedKeysAtFirst() {
        let clock = Clock()
        let keys = Keys()
        let router = ApprovalKeyRouter(now: { clock.now })
        router.attach("a") { keys.taken.append($0); return true }
        #expect(!router.handle(.confirm, isRepeat: false))
        #expect(!router.handle(.digit(1), isRepeat: false))
        #expect(router.handle(.confirm, isRepeat: true))
        clock.now += .milliseconds(999)
        #expect(!router.handle(.confirm, isRepeat: false))
        #expect(!router.handle(.digit(1), isRepeat: false))
        #expect(!router.handle(.digit(2), isRepeat: false))
        #expect(keys.taken.isEmpty)
        clock.now += .milliseconds(1)
        #expect(router.handle(.digit(2), isRepeat: false))
        #expect(router.handle(.confirm, isRepeat: false))
        #expect(keys.taken == [.digit(2), .confirm])
    }

    @Test func aCardRightAfterADigitTakesTheNextDigitSooner() {
        let clock = Clock()
        let keys = Keys()
        let router = ApprovalKeyRouter(now: { clock.now })
        router.attach("a") { keys.taken.append($0); return true }
        clock.now += .seconds(1)
        #expect(router.handle(.digit(1), isRepeat: false))

        clock.now += .milliseconds(20)
        router.attach("b") { keys.taken.append($0); return true }
        clock.now += .milliseconds(299)
        #expect(!router.handle(.digit(1), isRepeat: false))
        clock.now += .milliseconds(1)
        #expect(!router.handle(.confirm, isRepeat: false))
        #expect(router.handle(.digit(1), isRepeat: false))
        #expect(keys.taken == [.digit(1), .digit(1)])
    }

    @Test func aCardThatComesAfterAPauseWaitsTheFullSecondAgain() {
        let clock = Clock()
        let router = ApprovalKeyRouter(now: { clock.now })
        router.attach("a") { _ in true }
        clock.now += .seconds(1)
        #expect(router.handle(.digit(1), isRepeat: false))
        router.detach("a")

        clock.now += .milliseconds(500)
        router.attach("b") { _ in true }
        clock.now += .milliseconds(999)
        #expect(!router.handle(.digit(1), isRepeat: false))
        clock.now += .milliseconds(1)
        #expect(router.handle(.digit(1), isRepeat: false))
    }

    @Test func escapeAndTabReachANewCardSooner() {
        let clock = Clock()
        let router = ApprovalKeyRouter(now: { clock.now })
        router.attach("a") { _ in true }
        clock.now += .milliseconds(300)
        #expect(router.takes(.cancel) && router.takes(.tab))
    }
}
