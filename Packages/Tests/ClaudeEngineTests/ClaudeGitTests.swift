import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

/// See docs/notes/implementation-notes.md#git-in-the-work-line
@Suite struct ClaudeGitTests {
    private static let call = #"{"type":"assistant","uuid":"a1","timestamp":"2026-12-26T13:00:00.000Z","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"git commit -q -m x && git push -q origin main"}}]}}"#

    private static func result(_ content: String, isError: Bool = false, saved: Bool = false,
                               details: String = "{}") -> String {
        #"{"type":"user","uuid":"u2","timestamp":"2026-12-26T13:00:01.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","is_error":\#(isError),"content":"\#(content)"}]},"\#(saved ? "toolUseResult" : "tool_use_result")":\#(details)}"#
    }

    private static func live(_ result: String) -> [GitAction]? {
        var mapper = ClaudeEventMapper()
        return actions([call, result].flatMap { mapper.map(line: Data($0.utf8)) })
    }

    private static func actions(_ events: [EngineEvent]) -> [GitAction]? {
        events.compactMap { if case .toolResult(let result) = $0 { result.gitActions } else { nil } }.first
    }

    @Test func aCommandsCommitAndPushAreReported() {
        #expect(Self.live(Self.result("(Bash completed with no output)")) == [.committed, .pushed(to: "main")])
    }

    @Test func aFailedCommandReportsNone() {
        #expect(Self.live(Self.result("Exit code 1\\nnothing to commit, working tree clean", isError: true)) == [])
    }

    @Test func aCommandStillRunningReportsNone() {
        #expect(Self.live(Self.result("Command running in background with ID: b5flak5mn.",
                                      details: #"{"backgroundTaskId":"b5flak5mn"}"#)) == [])
    }

    @Test func aSavedSessionReportsTheSame() {
        let user = #"{"type":"user","uuid":"u1","timestamp":"2026-12-26T12:59:59.000Z","message":{"role":"user","content":"Commit it"}}"#
        let lines = [user, Self.call, Self.result("(Bash completed with no output)", saved: true)]
        let entries = ClaudeHistoryReader.entries(from: Data(lines.joined(separator: "\n").utf8))
        let events = entries.compactMap { if case .event(let event) = $0 { event } else { nil } }
        #expect(Self.actions(events) == [.committed, .pushed(to: "main")])
    }
}
