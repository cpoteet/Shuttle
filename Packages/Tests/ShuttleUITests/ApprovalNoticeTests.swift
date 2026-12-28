import Foundation
import ShuttleCore
import Testing
@testable import ShuttleUI

@MainActor
struct ApprovalNoticeTests {
    private func body(_ command: String, reason: String? = nil, requester: String? = nil,
                      toolKind: ToolKind? = .command, link: URL? = nil) -> String? {
        ApprovalNotice.body(for: ApprovalRequest(
            id: "0", toolCallID: nil,
            kind: .tool(name: "Run", summary: command, detail: reason, sessionRule: "this command", switchMode: nil),
            requester: requester, toolKind: toolKind, link: link))
    }

    @Test func aShortCommandShowsWithEverythingTheCardSays() {
        #expect(body("git push") == "git push")
        #expect(body("git push", reason: "Why it asks: a rule", requester: "Explore")
            == "git push\nWhy it asks: a rule\nAsked by Explore")
        #expect(body("git push", reason: "  ") == "git push")
        #expect(body("echo é 日本 100% 'a\\nb'") == "echo é 日本 100% 'a\\nb'")
    }

    @Test func onlyCommandsQualify() {
        for kind in [ToolKind.edit, .other, .fetch, .read, nil] { #expect(body("git push", toolKind: kind) == nil) }
        #expect(body("git push", link: URL(string: "https://example.com")) == nil)
        let input = ApprovalRequest(id: "0", toolCallID: nil,
                                    kind: .tool(name: "Input", summary: "\"y\"", detail: "It goes to: npm login",
                                                sessionRule: nil, switchMode: nil),
                                    toolKind: .command, isInput: true)
        #expect(ApprovalNotice.body(for: input) == nil)
        #expect(body("") == nil)
        #expect(body(" \n ") == nil)
        #expect(body("Run") == nil)
        let kinds: [ApprovalRequest.Kind] = [.questions([]), .plan(text: "Plan", approvals: []),
                                             .subSession(title: "Child", brief: "Do it", model: nil)]
        for kind in kinds {
            #expect(ApprovalNotice.body(for: ApprovalRequest(id: "0", toolCallID: nil, kind: kind,
                                                             toolKind: .command)) == nil)
        }
    }

    @Test func nothingIsCutOff() {
        #expect(body("a", reason: "b\nc") != nil)
        #expect(body("a", reason: "b\nc\nd") == nil)
        #expect(body("a", reason: "b\nc", requester: "Explore") == nil)
        #expect(body("ls" + String(repeating: " ", count: 400) + "; rm -rf build") == nil)
        #expect(body(String(repeating: "word ", count: 80)) == nil)
        #expect(body(String(repeating: "x", count: 400)) == nil)
    }

    @Test func aCommandOfSeveralLinesCouldReadAsAReason() {
        #expect(body("git status\nmake test") == nil)
        #expect(body("git status", reason: "make test") == "git status\nmake test")
    }

    /// The Options button covers the end of the last line and fades the one above.
    @Test func theCommandStaysClearOfTheOptionsButton() {
        let long = String(repeating: "n", count: 30)
        #expect(body("ls") == "ls")
        #expect(body(long) == long + "\n \n ")
        #expect(body(long, reason: "why") == long + "\nwhy\n ")
        #expect(body(long, reason: long) == long + "\n" + long + "\n ")
        #expect(body(long, reason: "why\nso") == long + "\nwhy\nso")
        #expect(body("ls", reason: long + "\n" + long) == "ls\n" + long + "\n" + long)
        let wrapped = String(repeating: "word ", count: 9) + long
        #expect(body(wrapped) == nil)
    }

    @Test(arguments: ["\t", "\u{200B}", "\u{202E}", "\u{A0}", "\u{2028}", "\u{1B}", "\r", "\u{E000}", "\u{34F}", "\u{FE00}", "\u{3164}"])
    func aCharacterThatCannotBeSeenGivesNoButtons(_ hidden: String) {
        #expect(body("git\(hidden)push") == nil)
    }

    @Test func answersAreTheCardsOwn() {
        let choices = ApprovalChoices.forTool(name: "Run", sessionRule: nil, switchMode: nil)
        #expect(choices.map(\.decision) == [ApprovalNotice.allow, ApprovalNotice.deny])
    }
}
