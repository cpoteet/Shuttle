import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ClaudeEngine
@testable import ShuttleUI

@MainActor
@Suite struct SideChatPanelTests {
    private static let exchange = SideExchange(question: "Why this?\nReally", answer: "It is cheaper.")

    @Test func theCommandStaysAfterTheAgentsReport() {
        for commands in [ClaudeBundledCatalog.catalog.commands,
                         ClaudeInitialize.commands(named: ["compact"], over: ClaudeBundledCatalog.catalog.commands)] {
            #expect(CommandRouting.route("/btw", in: commands) == .openSideChat(question: ""))
            #expect(CommandRouting.route("/btw why this?", in: commands) == .openSideChat(question: "why this?"))
        }
    }

    @Test func theToolbarTogglesTheSideChat() {
        let details = PanelDetails()
        details.toggleSideChat()
        #expect(details.current == .sideChat)
        details.toggleSideChat()
        #expect(details.current == nil)
    }

    @Test func anAnswerGoesAfterWhatIsTyped() {
        let draft = ComposerDraft()
        draft.append(paragraph: SideChatText.quoted(Self.exchange))
        #expect(draft.text == "From a side chat:\n> Why this?\n> Really\n\nIt is cheaper.\n\n")
        draft.text = "Look at this.\n"
        draft.append(paragraph: "More")
        #expect(draft.text == "Look at this.\n\nMore")
    }

    @Test func aCopyIsNamedAfterTheFirstQuestion() {
        #expect(SideChatText.title([Self.exchange]) == "Side chat: Why this?")
        #expect(SideChatText.title([]) == "Side chat")
        #expect(SideChatText.opening([Self.exchange]).contains("Question: Why this?\nReally\nAnswer: It is cheaper."))
    }

    @Test func thePanelShowsInTheDetailPanel() {
        let controller = SessionController(engine: ClaudeEngine(projectsRoot: URL(fileURLWithPath: "/nonexistent"),
                                                                tasksRoot: URL(fileURLWithPath: "/nonexistent")),
                                           request: SessionRequest(folder: URL(fileURLWithPath: "/p")))
        let details = PanelDetails()
        details.show(.sideChat)
        for asks in [false, true] {
            if asks { controller.sideChat.send("Why?") }
            let panel = DetailPanel(details: details, currentTask: { _ in nil }, loadTranscript: { _ in nil },
                                    sideChat: SideChatPanel(chat: controller.sideChat, note: "It knows.", onAddToChat: { _ in },
                                                            onContinue: {}), onClose: {})
            let host = NSHostingView(rootView: panel.frame(width: 480, height: 560))
            host.frame = CGRect(x: 0, y: 0, width: 480, height: 560)
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize.width > 0)
        }
    }
}
