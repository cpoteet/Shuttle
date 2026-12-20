import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@Suite struct ClaudeEventMapperTests {
    private func events(fixture: String) throws -> [EngineEvent] {
        let url = try #require(Bundle.module.url(forResource: fixture, withExtension: "ndjson", subdirectory: "Fixtures"))
        var buffer = NDJSONLineBuffer()
        var lines = buffer.append(try Data(contentsOf: url))
        if let rest = buffer.finish() { lines.append(rest) }
        var mapper = ClaudeEventMapper()
        var result = mapper.userMessageSent(id: UUID().uuidString.lowercased())
        for line in lines { result += mapper.map(line: line) }
        return result
    }

    /// Each matcher must be satisfied by a distinct event, in order.
    private func expectInOrder(_ events: [EngineEvent], _ matchers: [(String, (EngineEvent) -> Bool)]) {
        var index = 0
        for (label, matches) in matchers {
            guard let found = events[index...].firstIndex(where: matches) else {
                Issue.record("Missing or out of order: \(label)")
                return
            }
            index = found + 1
        }
    }

    @Test func backgroundBashFixtureEvents() throws {
        let all = try events(fixture: "claude-background-bash-stdin-open")
        let taskID = "bdftg20uy"
        let sessionID = "af0eb387-90b8-487a-bb42-d636fb099523"
        let usage1 = TurnUsage(inputTokens: 4, outputTokens: 201, cacheCreationTokens: 48079,
                               cacheReadTokens: 43951, durationMs: 2223, outcome: .completed)
        expectInOrder(all, [
            ("turnStarted(.user)", { $0 == .turnStarted(.user) }),
            ("sessionStarted", { if case .sessionStarted(sessionID, _) = $0 { true } else { false } }),
            ("toolCall Bash", { $0 == .toolCall(ToolCall(id: "toolu_01LsUSCezQt6ag1VwKnfs6Hq", name: "Bash", kind: .command, summary: "sleep 8 && echo bg-done", input: "sleep 8 && echo bg-done")) }),
            ("runningTasks", { if case let .runningTasks(t) = $0 { t.map(\.id) == [taskID] } else { false } }),
            ("taskStarted", { if case let .taskStarted(t) = $0 { t.id == taskID && t.kind == .command } else { false } }),
            ("turnFinished 1", { $0 == .turnFinished(usage1) }),
            ("taskUpdated", { if case .taskUpdated(taskID, .completed, _?) = $0 { true } else { false } }),
            ("taskFinished", { if case let .taskFinished(id, status, out, summary) = $0 {
                id == taskID && status == .completed
                    && out == "/tmp/capture/\(sessionID)/tasks/\(taskID).output"
                    && summary == "Background command \"Sleep 8 seconds then echo bg-done in background\" completed (exit code 0)"
            } else { false } }),
            ("runningTasks []", { $0 == .runningTasks([]) }),
            ("turnStarted(.agent)", { $0 == .turnStarted(.agent) }),
            ("assistantText", { if case let .assistantText(_, text) = $0 { text.hasPrefix("The background command finished") } else { false } }),
            ("turnFinished 2", { if case let .turnFinished(u) = $0 { u.outputTokens == 41 } else { false } }),
        ])
        #expect(all.filter { if case .sessionStarted = $0 { true } else { false } }.count == 1)
        #expect(all.filter { if case .turnFinished = $0 { true } else { false } }.count == 2)
    }

    @Test func assistantTextIDsAreUniqueAcrossSplitLines() {
        var mapper = ClaudeEventMapper()
        _ = mapper.userMessageSent(id: UUID().uuidString.lowercased())
        let think = #"{"type":"assistant","message":{"id":"msg_1","content":[{"type":"thinking","thinking":""}]}}"#
        let text1 = #"{"type":"assistant","message":{"id":"msg_1","content":[{"type":"text","text":"a"}]}}"#
        let text2 = #"{"type":"assistant","message":{"id":"msg_1","content":[{"type":"text","text":"b"}]}}"#
        let out = [think, text1, text2].flatMap { mapper.map(line: Data($0.utf8)) }
        #expect(out == [.thinking(id: "msg_1#0", text: "", durationMs: nil),
                        .assistantText(messageID: "msg_1#1", text: "a"), .assistantText(messageID: "msg_1#2", text: "b")])
    }

    @Test func planUsageFromRateLimitEvent() throws {
        let all = try events(fixture: "claude-background-bash-stdin-open")
        let usage = try #require(all.compactMap { if case let .planUsage(w) = $0 { w } else { nil } }.first)
        #expect(usage.map(\.name) == ["five_hour", "seven_day"])
        #expect(usage[0].fraction == 0.0)
        #expect(usage[1].fraction == 0.05)
        #expect(usage[1].resetsAt == Date(timeIntervalSince1970: 1798210800))
    }

    @Test func stdinClosedFixtureAlsoFinishesTask() throws {
        let all = try events(fixture: "claude-background-bash-stdin-closed")
        #expect(all.contains { if case .taskFinished(_, .completed, _, _) = $0 { true } else { false } })
        #expect(all.filter { if case .turnFinished = $0 { true } else { false } }.count == 2)
    }

    @Test func malformedLineIsSkipped() {
        var mapper = ClaudeEventMapper()
        var out: [EngineEvent] = []
        for line in [#"{"type":"assistant""#, #"{"type":"mystery"}"#,
                     #"{"type":"result","usage":{"input_tokens":1,"output_tokens":2},"is_error":false}"#] {
            out += mapper.map(line: Data(line.utf8))
        }
        #expect(out == [.turnFinished(TurnUsage(inputTokens: 1, outputTokens: 2, cacheCreationTokens: 0,
                                                cacheReadTokens: 0, durationMs: nil, outcome: .completed))])
    }

    @Test func stdinOpenFixtureOpensOneAgentTurn() throws {
        let all = try events(fixture: "claude-background-bash-stdin-open")
        #expect(all.filter { $0 == .turnStarted(.agent) }.count == 1)
        #expect(all.filter { $0 == .turnStarted(.user) }.count == 1)
    }

    /// Only assistant lines (and sends) open a turn; tool results, task and status lines do not.
    @Test func userAndSystemLinesDoNotOpenATurn() throws {
        let lines = try FixtureLine.lines()
        let kinds = try lines.map { line -> (type: String, subtype: String?) in
            let object = try #require(try JSONSerialization.jsonObject(with: line) as? [String: Any])
            return (try #require(object["type"] as? String), object["subtype"] as? String)
        }
        let others = lines.indices.filter { kinds[$0].type != "assistant" && kinds[$0].type != "result" }
        #expect(Set(others.map { kinds[$0].type }) == ["system", "user", "rate_limit_event"])
        #expect(others.contains { kinds[$0].subtype == "task_started" } && others.contains { kinds[$0].subtype == "init" })

        var mapper = ClaudeEventMapper()
        let quiet = others.flatMap { mapper.map(line: lines[$0]) }
        #expect(!quiet.contains { if case .turnStarted = $0 { true } else { false } })
        #expect(quiet.contains { if case .toolResult = $0 { true } else { false } })

        let assistant = try #require(lines.indices.first { kinds[$0].type == "assistant" })
        #expect(mapper.map(line: lines[assistant]).first == .turnStarted(.agent))
    }

    @Test func taskStatusMapping() throws {
        let note = try FixtureLine.object(type: "system", subtype: "task_notification")
        let update = try FixtureLine.object(type: "system", subtype: "task_updated")
        let cases: [(String?, TaskStatus)] = [
            ("running", .running), ("completed", .completed), ("failed", .failed),
            ("killed", .stopped), ("stopped", .stopped), ("paused_forever", .ended), (nil, .ended),
        ]
        for (raw, expected) in cases {
            var line = note
            line["status"] = raw
            var mapper = ClaudeEventMapper()
            let finished = mapper.map(line: try FixtureLine.data(line))
            #expect(finished.count == 1)
            if case let .taskFinished(_, status, _, _) = finished.first { #expect(status == expected, "\(raw ?? "nil")") }
            else { Issue.record("no taskFinished for \(raw ?? "nil")") }

            guard let raw else { continue }
            var updateLine = update
            var patch = try #require(updateLine["patch"] as? [String: Any])
            patch["status"] = raw
            updateLine["patch"] = patch
            let updated = mapper.map(line: try FixtureLine.data(updateLine))
            #expect(updated.count == 1)
            if case let .taskUpdated(_, status, _) = updated.first { #expect(status == expected, "\(raw)") }
            else { Issue.record("no taskUpdated for \(raw)") }
        }
    }
}
