import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@Suite struct ClaudeTurnTests {
    private static func sentIDs(_ fixture: String) throws -> [String] {
        try FixtureLine.lines(fixture + ".sent").compactMap {
            (try JSONSerialization.jsonObject(with: $0) as? [String: Any])?["uuid"] as? String
        }
    }

    /// Each id is sent just before the first line naming it (the first before any line), as in the capture.
    private static func replay(_ fixture: String, sends: [String]? = nil,
                               interruptReply: String? = nil) throws -> [EngineEvent] {
        var mapper = ClaudeEventMapper()
        var ids = try sends ?? sentIDs(fixture)
        if ids.isEmpty { ids = [UUID().uuidString.lowercased()] }
        var events = mapper.userMessageSent(id: ids.removeFirst())
        for line in try FixtureLine.lines(fixture) {
            let text = String(decoding: line, as: UTF8.self)
            if let next = ids.first, text.contains(next) {
                events += mapper.userMessageSent(id: ids.removeFirst())
            }
            if let interruptReply, text.contains(#""request_id":"\#(interruptReply)""#),
               text.contains(#""control_response""#) {
                mapper.noteInterruptSent()
            }
            events += mapper.map(line: line)
        }
        return events
    }

    private static func outcomes(_ events: [EngineEvent]) -> [TurnOutcome] {
        events.compactMap { if case let .turnFinished(usage) = $0 { usage.outcome } else { nil } }
    }

    private static func count(_ events: [EngineEvent], _ event: EngineEvent) -> Int {
        events.filter { $0 == event }.count
    }

    private static func uuid(_ text: String) throws -> UUID { try #require(UUID(uuidString: text)) }

    @Test func midTurnDuringTextOpensUserTurn() throws {
        let fixture = "claude-midturn-message-during-text"
        let ids = try Self.sentIDs(fixture)
        try #require(ids.count == 2)
        let events = try Self.replay(fixture)
        #expect(Self.count(events, .turnStarted(.user)) == 2)
        #expect(Self.count(events, .turnStarted(.agent)) == 0)
        #expect(Self.outcomes(events) == [.completed, .completed])
        let second = try Self.uuid(ids[1])
        let opened = try #require(events.lastIndex(of: .turnStarted(.user)))
        let started = try #require(events.firstIndex(of: .userMessage(id: second, delivery: .started)))
        let firstResult = try #require(events.firstIndex { if case .turnFinished = $0 { true } else { false } })
        #expect(firstResult < opened && opened < started)
        let queued = try #require(events.firstIndex(of: .userMessage(id: second, delivery: .queued)))
        #expect(queued < firstResult)
        #expect(events.contains(.userMessage(id: try Self.uuid(ids[0]), delivery: .completed)))
        #expect(events.contains(.userMessage(id: second, delivery: .completed)))
    }

    @Test func midTurnDuringToolStaysOneTurn() throws {
        let fixture = "claude-midturn-message-during-tool"
        let ids = try Self.sentIDs(fixture)
        try #require(ids.count == 2)
        let events = try Self.replay(fixture)
        #expect(Self.count(events, .turnStarted(.user)) == 1)
        #expect(Self.count(events, .turnStarted(.agent)) == 0)
        #expect(Self.outcomes(events) == [.completed])
        for id in ids {
            #expect(events.contains(.userMessage(id: try Self.uuid(id), delivery: .queued)))
            #expect(events.contains(.userMessage(id: try Self.uuid(id), delivery: .completed)))
        }
    }

    @Test func lifecycleOfAnUnsentIDIsIgnored() throws {
        let events = try Self.replay("claude-midturn-message-during-text", sends: ["not-sent"])
        #expect(!events.contains { if case .userMessage = $0 { true } else { false } })
    }

    @Test func interruptedResultIsNotAnError() throws {
        let events = try Self.replay("claude-control-mode-model-effort-interrupt")
        #expect(Self.outcomes(events) == [.completed, .completed, .interrupted, .completed])
        #expect(events.failures.isEmpty)
    }

    @Test func interruptedDuringTextToo() throws {
        let fixture = "claude-interrupt-during-text"
        let events = try Self.replay(fixture, interruptReply: "int1")
        #expect(Self.outcomes(events) == [.interrupted])
        #expect(events.failures.isEmpty)
        #expect(events.contains { if case let .assistantText(_, text) = $0 { text.hasPrefix("**The Last Watch**") } else { false } })
        let id = try Self.uuid(try #require(try Self.sentIDs(fixture).first))
        #expect(events.last == .userMessage(id: id, delivery: .completed))
    }

    @Test func interruptNotedWhileOpenMarksAFailedTurnInterrupted() {
        var mapper = ClaudeEventMapper()
        mapper.noteInterruptSent()
        _ = mapper.userMessageSent(id: "a")
        let failed = #"{"type":"result","is_error":true,"result":"boom","terminal_reason":"api_error"}"#
        #expect(mapper.map(line: Data(failed.utf8)).first.flatMap(Self.outcome) == .failed(message: "boom"))
        _ = mapper.userMessageSent(id: "b")
        mapper.noteInterruptSent()
        #expect(mapper.map(line: Data(failed.utf8)).first.flatMap(Self.outcome) == .interrupted)
        _ = mapper.userMessageSent(id: "c")
        #expect(mapper.map(line: Data(failed.utf8)).first.flatMap(Self.outcome) == .failed(message: "boom"))
    }

    private static func outcome(_ event: EngineEvent) -> TurnOutcome? {
        if case let .turnFinished(usage) = event { usage.outcome } else { nil }
    }

    @Test func failedTurnsCarryTheCLIText() throws {
        #expect(Self.outcomes(try Self.replay("claude-error-max-turns", sends: []))
            == [.failed(message: "Reached maximum number of turns (1)")])
        #expect(Self.outcomes(try Self.replay("claude-error-max-budget", sends: []))
            == [.failed(message: "Reached maximum budget ($0.000001)")])
        let badModel = Self.outcomes(try Self.replay("claude-error-bad-model", sends: []))
        guard case let .failed(message) = badModel.first else {
            Issue.record("bad model turn did not fail: \(badModel)")
            return
        }
        #expect(message.hasPrefix("There's an issue with the selected model"))
    }

    @Test func diagnosticErrorsAreNotShown() {
        var mapper = ClaudeEventMapper()
        _ = mapper.userMessageSent(id: "a")
        let line = #"{"type":"result","is_error":true,"subtype":"error_during_execution","terminal_reason":"x","#
            + #""errors":["[ede_diagnostic] result_type=user","Disk full"]}"#
        #expect(mapper.map(line: Data(line.utf8)).first.flatMap(Self.outcome) == .failed(message: "Disk full"))
        _ = mapper.userMessageSent(id: "b")
        let onlyDiagnostic = #"{"type":"result","is_error":true,"subtype":"error_during_execution","#
            + #""errors":["[ede_diagnostic] result_type=user"]}"#
        #expect(mapper.map(line: Data(onlyDiagnostic.utf8)).first.flatMap(Self.outcome)
            == .failed(message: "The turn ended with an error (error_during_execution)."))
    }

    @Test func statusAndInitReportMode() throws {
        let events = try Self.replay("claude-interrupt-pending-prompt", sends: [])
        let modes = events.compactMap { if case let .permissionModeChanged(mode) = $0 { mode } else { nil } }
        #expect(modes == ["plan", "default", "default"])
        let started = try #require(events.firstIndex { if case .sessionStarted = $0 { true } else { false } })
        #expect(events[started + 1] == .permissionModeChanged("default"))
    }

    @Test func onlyTheFirstInitReportsMode() throws {
        let events = try Self.replay("claude-control-mode-model-effort-interrupt", sends: [])
        let modes = events.compactMap { if case let .permissionModeChanged(mode) = $0 { mode } else { nil } }
        #expect(modes == ["acceptEdits", "acceptEdits"])
    }

    @Test func permissionDeniedFromFixture() throws {
        let events = try Self.replay("claude-permission-prompts-no-tool", sends: [])
        let denials = events.compactMap { event -> (String?, String, String)? in
            if case let .permissionDenied(id, name, message) = event { (id, name, message) } else { nil }
        }
        #expect(denials.count == 4)
        #expect(denials.allSatisfy { $0.1 == "Bash" && !$0.2.isEmpty })
        #expect(denials.first?.0 == "toolu_014FdxEzeuKmj3XVngcZUH56")
        #expect(denials.first?.2.hasPrefix("touch in '") == true)
    }

    @Test func userLineCarriesLowercaseUUID() throws {
        let id = UUID()
        let line = try ClaudeLiveSession.userMessageLine(UserInput(id: id, text: "hi"))
        let object = try #require(try JSONSerialization.jsonObject(with: line) as? [String: Any])
        #expect(object["uuid"] as? String == id.uuidString.lowercased())
        #expect(object["type"] as? String == "user")
    }

    @Test func replayedUserLineOpensNoTurn() throws {
        var replay = try FixtureLine.object(type: "user", fixture: "claude-set-model-mid-turn") {
            $0["isReplay"] as? Bool == true
        }
        var mapper = ClaudeEventMapper()
        #expect(mapper.map(line: try FixtureLine.data(replay)).isEmpty)
        replay["message"] = ["role": "user", "content": [["type": "tool_result", "tool_use_id": "toolu_x", "content": "x"]]]
        #expect(mapper.map(line: try FixtureLine.data(replay)).isEmpty)

        let events = try Self.replay("claude-set-model-mid-turn")
        #expect(Self.count(events, .turnStarted(.user)) == 1)
        #expect(Self.outcomes(events) == [.completed])
    }

    @MainActor
    @Test func foregroundInterruptFixture() throws {
        let fixture = "claude-interrupt-foreground-command"
        let model = SessionModel(now: { Date(timeIntervalSince1970: 0) })
        let events = try Self.replay(fixture, interruptReply: "int1")
        events.forEach(model.apply)
        #expect(!model.tasks.isEmpty)
        #expect(!model.tasks.contains { $0.status == .running })
        #expect(!model.isTurnRunning)
        #expect(model.queuedMessageIDs.isEmpty)
        #expect(Self.outcomes(events) == [.interrupted])
    }
}
