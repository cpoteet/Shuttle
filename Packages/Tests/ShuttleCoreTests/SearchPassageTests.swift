import Foundation
import Testing
@testable import ShuttleCore

@Suite struct SearchPassageTests {
    private let messageID = UUID()

    private func passages(_ events: EngineEvent...) -> [SearchPassage] {
        SearchPassage.all(in: events.map(HistoryEntry.event))
    }

    private func tool(_ kind: ToolKind, input: String? = nil, result: String? = nil) -> [SearchPassage] {
        passages(.toolCall(ToolCall(id: "t", name: "Tool", kind: kind, summary: "summary", input: input)),
                 .toolResult(ToolResult(toolCallID: "t", isError: false, text: result)))
    }

    @Test func whatTheUserWroteAndTheAgentReplied() {
        let entries: [HistoryEntry] = [
            .userMessage(UserMessage(id: messageID, text: "Make it rise")),
            .event(.turnStarted(.user)),
            .event(.assistantText(messageID: "a", text: "It rises now.")),
        ]
        #expect(SearchPassage.all(in: entries) == [
            SearchPassage(itemID: messageID.uuidString, speaker: .user, text: "Make it rise"),
            SearchPassage(itemID: "assistant-a", speaker: .agent, text: "It rises now."),
        ])
    }

    @Test func aTextSentAgainUnderItsIDReplacesTheFirst() {
        #expect(passages(.assistantText(messageID: "a", text: "It"), .assistantText(messageID: "b", text: "Then"),
                         .assistantText(messageID: "a", text: "It rises")).map(\.text) == ["It rises", "Then"])
    }

    @Test func aCommandsAnswerIsTheAgents() {
        #expect(passages(.commandOutput(id: "c", text: "Two findings"))
            == [SearchPassage(itemID: "command-c", speaker: .agent, text: "Two findings")])
    }

    @Test func linesFromOtherSessionsNameThem() {
        let line = SessionLine(id: "l", kind: .brief, name: "Parent", text: "Look at the parser")
        #expect(passages(.sessionLine(line))
            == [SearchPassage(itemID: "session-l", speaker: .session("Parent"), text: "Look at the parser")])
        let sent = SessionLine(id: "m", kind: .sent(failure: nil), name: "Child", text: "Go on")
        #expect(passages(.sessionLine(sent)).map(\.speaker) == [.agent])
        let started = SessionLine(id: "n", kind: .started, name: "Child", text: "A brief")
        #expect(passages(.sessionLine(started)).map(\.speaker) == [.agent])
    }

    @Test func questionsAndPlansAreFoundInTheCallAndInItsResult() {
        #expect(tool(.question, input: "Which color?", result: "Blue")
            == [SearchPassage(itemID: "tool-t", speaker: .agent, text: "Which color?\nBlue")])
        #expect(tool(.plan, result: "1. Read the code") .map(\.text) == ["1. Read the code"])
        #expect(tool(.plan, input: "1. Read the code").map(\.text) == ["1. Read the code"])
    }

    @Test(arguments: [ToolKind.command, .read, .edit, .search, .fetch, .subagent, .checklist])
    func otherToolsAreLeftOut(kind: ToolKind) {
        #expect(tool(kind, input: "ls", result: "a file").isEmpty)
    }

    @Test func thinkingNoticesAndBlankTextAreLeftOut() {
        #expect(passages(.thinking(id: "h", text: "Hmm", durationMs: nil), .notice(id: "n", kind: .warning, text: "Careful"),
                         .assistantText(messageID: "a", text: " \n"), .compacted).isEmpty)
    }

    @MainActor @Test func everyIDIsAnItemsInTheThread() {
        let entries: [HistoryEntry] = [
            .userMessage(UserMessage(id: messageID, text: "Ask me")),
            .event(.turnStarted(.user)),
            .event(.assistantText(messageID: "a", text: "Sure")),
            .event(.toolCall(ToolCall(id: "q", name: "Ask", kind: .question, summary: "Ask", input: "Which?"))),
            .event(.toolResult(ToolResult(toolCallID: "q", isError: false, text: "This"))),
            .event(.toolCall(ToolCall(id: "s", name: "Send", kind: .other, summary: "Send"))),
            .event(.sessionLine(SessionLine(id: "s1", kind: .sent(failure: nil), name: "B", text: "Hi", toolCallID: "s"))),
            .event(.commandOutput(id: "c", text: "Done")),
        ]
        let model = SessionModel()
        model.loadHistory(entries)
        let passages = SearchPassage.all(in: entries)
        #expect(passages.count == 5)
        #expect(Set(passages.map(\.itemID)).isSubset(of: model.items.map(\.id)))
    }
}
