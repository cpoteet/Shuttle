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
        let reading = try #require(all.compactMap { if case let .planUsage(u) = $0 { u } else { nil } }.first)
        let usage = reading.windows
        #expect(usage.map(\.key) == ["session", "weekly_all"])
        #expect(usage[0].fraction == 0.0)
        #expect(usage[1].fraction == 0.05)
        #expect(usage[1].resetsAt == Date(timeIntervalSince1970: 1798210800))
        #expect(reading.isComplete == false)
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
    // MARK: - Plan 4 lines

    private func commandOutputs(_ events: [EngineEvent]) -> [(id: String, text: String)] {
        events.compactMap { if case let .commandOutput(id, text) = $0 { (id, text) } else { nil } }
    }

    private func assistantTexts(_ events: [EngineEvent]) -> [String] {
        events.compactMap { if case let .assistantText(_, text) = $0 { text } else { nil } }
    }

    @Test func syntheticAssistantBecomesCommandOutput() throws {
        let all = try events(fixture: "claude-slash-commands")
        let outputs = commandOutputs(all)
        #expect(outputs.count == 9)
        #expect(outputs.first?.id == "75b0865a-0b6e-4529-b8bb-a91f02293b38")
        #expect(outputs.first?.text.hasPrefix("## Context Usage") == true)
        let texts = outputs.map(\.text)
        #expect(texts.contains("/help isn't available in this environment."))
        #expect(texts.contains { $0.hasPrefix("Current model: `Haiku 5.5`") })
        #expect(texts.contains("Set model to `Sonnet 5.5` for this session only"))
        #expect(texts.contains { $0.hasPrefix("Usage: /config key=value") })
        #expect(!texts.contains { $0.contains("local-command-stdout") })

        let replies = assistantTexts(all)
        #expect(replies.contains("HELLO world"))
        #expect(replies.contains("ECHO BANANA"))
        for output in texts { #expect(!replies.contains(output), "\(output.prefix(40))") }
        #expect(!replies.contains { $0.contains("Compacted") })
    }

    @Test func commandOutputTagsAreRemoved() {
        var mapper = ClaudeEventMapper()
        let line = #"{"type":"assistant","message":{"id":"m1","model":"<synthetic>","content":[{"type":"text","text":"<local-command-stdout>Done</local-command-stdout>"}]},"local_command_source":"<local-command-stdout>Done</local-command-stdout>"}"#
        #expect(mapper.map(line: Data(line.utf8)) == [.turnStarted(.agent), .commandOutput(id: "m1", text: "Done")])
        let plain = #"{"type":"assistant","message":{"id":"m2","model":"<synthetic>","content":[{"type":"text","text":"Not a command"}]}}"#
        #expect(mapper.map(line: Data(plain.utf8)) == [.assistantText(messageID: "m2#0", text: "Not a command")])
    }

    @Test func fastModeStateFromInit() throws {
        let all = try events(fixture: "claude-fast-mode-flag-settings")
        let states = all.compactMap { event -> String? in
            if case let .fastModeChanged(isOn, reason) = event { "\(isOn) \(reason ?? "-")" } else { nil }
        }
        #expect(all.contains(.fastModeChanged(isOn: false,
                                              unavailableReason: "Fast mode needs extra usage turned on for this account.")))
        #expect(states == ["false -", "true -", "false Fast mode needs extra usage turned on for this account.",
                           "false -"])
    }

    @Test func initListsFoldersAndCommands() {
        var mapper = ClaudeEventMapper()
        _ = mapper.userMessageSent(id: UUID().uuidString.lowercased())
        let first = #"{"type":"system","subtype":"init","session_id":"s1","model":"claude-opus-5-5","additional_directories":["/tmp/b2"],"slash_commands":["compact","context","plug:skill","brand-new"],"fast_mode_state":"on"}"#
        let events = mapper.map(line: Data(first.utf8))
        #expect(events.contains(.sessionStarted(id: "s1", model: "claude-opus-5-5")))
        #expect(events.contains(.extraFoldersChanged([URL(fileURLWithPath: "/tmp/b2")])))
        #expect(events.contains(.fastModeChanged(isOn: true, unavailableReason: nil)))
        let catalog = events.compactMap { if case let .catalog(c) = $0 { c } else { nil } }.first
        let bundled = ClaudeBundledCatalog.catalog
        #expect(catalog?.current == bundled.current)
        #expect(catalog?.commands.map(\.name) == ["help", "status", "permissions", "memory", "mcp", "add-dir", "btw", "compact",
                                                  "context", "plug:skill", "brand-new"])
        #expect(catalog?.commands.first == bundled.commands.first)
        #expect(catalog?.commands.last == SlashCommand(name: "brand-new", summary: "", argumentHint: nil, aliases: [],
                                                       isAvailable: true))

        let again = mapper.map(line: Data(first.utf8))
        #expect(again.isEmpty, "\(again)")
        let moved = #"{"type":"system","subtype":"init","session_id":"s1","additional_directories":[]}"#
        #expect(mapper.map(line: Data(moved.utf8)) == [.extraFoldersChanged([])])
    }

    @Test func qualifiedNameKeepsTheBareCommandsSummary() throws {
        var mapper = ClaudeEventMapper()
        let payload: JSONValue = [
            "models": [["value": "opus", "resolvedModel": "claude-opus-5-5", "displayName": "Opus 5.5"]],
            "commands": [["name": "skill", "description": "Does the skill", "argumentHint": "[x]"]],
        ]
        _ = mapper.initialized(payload)
        let line = #"{"type":"system","subtype":"init","session_id":"s1","slash_commands":["plug:skill"]}"#
        let catalog = mapper.map(line: Data(line.utf8)).compactMap { if case let .catalog(c) = $0 { c } else { nil } }.first
        #expect(catalog?.commands.first == SlashCommand(name: "plug:skill", summary: "Does the skill",
                                                        argumentHint: "[x]", aliases: [], isAvailable: true,
                                                        group: .plugin))
        #expect(catalog?.commands.map(\.name) == ["plug:skill", "help", "status", "permissions", "memory", "mcp", "add-dir",
                                                  "btw"])
        #expect(catalog?.commands.dropFirst().dropLast().filter(\.isAvailable).map(\.name) == ["mcp"])
        #expect(catalog?.current.map(\.id) == ["opus"])
    }

    @Test func controlEventsUpdateWhatInitComparesWith() {
        var mapper = ClaudeEventMapper()
        let line = #"{"type":"system","subtype":"init","session_id":"s1","additional_directories":["/tmp/b2"]}"#
        #expect(mapper.map(line: Data(line.utf8)).contains(.extraFoldersChanged([URL(fileURLWithPath: "/tmp/b2")])))
        #expect(mapper.applied([.extraFoldersChanged([])]) == [.extraFoldersChanged([])])
        #expect(mapper.map(line: Data(line.utf8)) == [.extraFoldersChanged([URL(fileURLWithPath: "/tmp/b2")])])
    }

    @Test func fastStateFromResultLine() {
        var mapper = ClaudeEventMapper()
        _ = mapper.userMessageSent(id: UUID().uuidString.lowercased())
        let result = #"{"type":"result","is_error":false,"fast_mode_state":"off","fast_mode_disabled_reason":"extra_usage_disabled"}"#
        let events = mapper.map(line: Data(result.utf8))
        #expect(events.contains(.fastModeChanged(isOn: false,
                                                 unavailableReason: "Fast mode needs extra usage turned on for this account.")))
        #expect(events.contains { if case .turnFinished = $0 { true } else { false } })
    }
}
