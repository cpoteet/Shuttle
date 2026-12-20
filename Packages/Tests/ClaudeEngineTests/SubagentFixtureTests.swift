import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

/// Real subagent captures through the real line buffer, mapper and `SessionModel`.
@MainActor @Suite struct SubagentFixtureTests {
    private struct Step {
        let event: EngineEvent
        let tasks: [TaskItem]
    }

    /// Replays a fixture as one user-sent turn: `userMessageSent(id:)`, then every line.
    private func replay(_ fixture: String) throws -> [Step] {
        var mapper = ClaudeEventMapper()
        let model = SessionModel()
        var steps: [Step] = []
        func apply(_ events: [EngineEvent]) {
            for event in events {
                model.apply(event)
                steps.append(Step(event: event, tasks: model.tasks))
            }
        }
        apply(mapper.userMessageSent(id: UUID().uuidString.lowercased()))
        for line in try FixtureLine.lines(fixture) { apply(mapper.map(line: line)) }
        return steps
    }

    /// What the fixture's lines hold, split by whether they carry a `parent_tool_use_id`.
    private struct LineFacts {
        var mainTexts: [String] = []
        var subagentLineCount = 0
        var subagentTexts: [String] = []
        var subagentToolIDs: Set<String> = []
    }

    private func facts(_ fixture: String) throws -> LineFacts {
        var facts = LineFacts()
        for line in try FixtureLine.lines(fixture) {
            guard let object = try JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let type = object["type"] as? String, type == "assistant" || type == "user" else { continue }
            let isSubagent = object["parent_tool_use_id"].map { !($0 is NSNull) } ?? false
            let blocks = ((object["message"] as? [String: Any])?["content"] as? [[String: Any]]) ?? []
            if isSubagent { facts.subagentLineCount += 1 }
            for block in blocks {
                let text = block["text"] as? String
                switch (type, block["type"] as? String, isSubagent) {
                case ("assistant", "text", false): if let text, !text.isEmpty { facts.mainTexts.append(text) }
                case ("assistant", "text", true): if let text, !text.isEmpty { facts.subagentTexts.append(text) }
                case ("assistant", "tool_use", true): if let id = block["id"] as? String { facts.subagentToolIDs.insert(id) }
                case ("user", "tool_result", true):
                    if let id = block["tool_use_id"] as? String { facts.subagentToolIDs.insert(id) }
                default: break
                }
            }
        }
        return facts
    }

    private func status(_ id: String, in tasks: [TaskItem]) -> TaskStatus? {
        tasks.first { $0.id == id }?.status
    }

    /// Nothing from a subagent's own lines reaches the thread.
    private func expectNoSubagentLines(_ steps: [Step], _ facts: LineFacts, _ fixture: String) {
        let events = steps.map(\.event)
        let texts = events.compactMap { if case let .assistantText(_, text) = $0 { text } else { nil } }
        #expect(texts == facts.mainTexts, "\(fixture)")
        for event in events {
            switch event {
            case let .toolCall(call):
                #expect(!facts.subagentToolIDs.contains(call.id), "\(fixture): subagent tool \(call.id) reached the thread")
            case let .toolResult(result):
                #expect(!facts.subagentToolIDs.contains(result.toolCallID),
                        "\(fixture): subagent tool \(result.toolCallID) reached the thread")
            default: break
            }
        }
    }

    private func agentTurnCount(_ steps: [Step]) -> Int {
        steps.filter { $0.event == .turnStarted(.agent) }.count
    }

    @Test func foregroundSubagentSurvivesAnEmptyBackgroundList() throws {
        let fixture = "claude-foreground-subagent-with-background-bash"
        let agent = "ab7839a84dfee6b61"
        let background = "bosx88pf2"
        let nested = "b1m60lj8l"
        let steps = try replay(fixture)

        let emptyList = try #require(steps.firstIndex { $0.event == .runningTasks([]) })
        #expect(status(agent, in: steps[emptyList].tasks) == .running, "the empty list ended the foreground agent")
        #expect(status(background, in: steps[emptyList].tasks) == .completed)
        // No step before its own completion shows the agent as anything but running.
        let agentDone = try #require(steps.firstIndex {
            if case .taskUpdated(agent, .completed, _) = $0.event { true } else { false }
        })
        #expect(steps[..<agentDone].allSatisfy { status(agent, in: $0.tasks).map { $0 == .running } ?? true })

        let final = try #require(steps.last).tasks
        #expect(status(agent, in: final) == .completed)
        #expect(status(background, in: final) == .completed)
        #expect(status(nested, in: final) == nil, "a subagent's own command became a row")
        #expect(agentTurnCount(steps) == 0)
        let lineFacts = try facts(fixture)
        #expect(lineFacts.subagentLineCount > 0)
        expectNoSubagentLines(steps, lineFacts, fixture)
    }

    @Test func backgroundSubagentLinesOpenNoTurn() throws {
        let fixture = "claude-background-subagent"
        let agent = "a3073974658e1f7fb"
        let steps = try replay(fixture)

        // Only the CLI's real follow-up turn, after the agent's outcome.
        #expect(agentTurnCount(steps) == 1)
        let agentTurn = try #require(steps.firstIndex { $0.event == .turnStarted(.agent) })
        let agentFinished = try #require(steps.firstIndex {
            if case .taskFinished(agent, .completed, _, _) = $0.event { true } else { false }
        })
        #expect(agentTurn > agentFinished)

        let lineFacts = try facts(fixture)
        #expect(!lineFacts.subagentTexts.isEmpty)
        expectNoSubagentLines(steps, lineFacts, fixture)
        let final = try #require(steps.last).tasks
        #expect(status(agent, in: final) == .completed)
        #expect(final.allSatisfy { $0.status == .completed })
    }

    @Test func foregroundSubagentEndsOnlyFromItsOwnEvents() throws {
        let fixture = "claude-foreground-subagent"
        let agent = "ac553e0a13fffcf7a"
        let steps = try replay(fixture)
        let agentDone = try #require(steps.firstIndex {
            if case .taskUpdated(agent, .completed, _) = $0.event { true } else { false }
        })
        #expect(steps[..<agentDone].allSatisfy { status(agent, in: $0.tasks).map { $0 == .running } ?? true })
        #expect(status(agent, in: try #require(steps.last).tasks) == .completed)
        #expect(agentTurnCount(steps) == 0)
        let lineFacts = try facts(fixture)
        #expect(lineFacts.subagentLineCount > 0)
        expectNoSubagentLines(steps, lineFacts, fixture)
    }

    /// A foreground agent's start comes from `written_at`, so elapsed and duration can show.
    @Test func foregroundSubagentStartsAtItsTaskStartedLine() throws {
        let fixture = "claude-foreground-subagent"
        let agent = "ac553e0a13fffcf7a"
        let started = try FixtureLine.object(type: "system", subtype: "task_started", fixture: fixture)
        #expect(started["task_id"] as? String == agent)
        #expect(started["start_time"] == nil)
        let written = try #require(started["written_at"] as? String)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let expectedStart = try #require(formatter.date(from: written))

        let row = try #require(try replay(fixture).last?.tasks.first { $0.id == agent })
        #expect(row.status == .completed)
        let startedAt = try #require(row.startedAt)
        #expect(abs(startedAt.timeIntervalSince(expectedStart)) < 0.001)
        let endedAt = try #require(row.endedAt)
        #expect(endedAt > startedAt)
    }

    /// The decoder skips exactly the lines with a non-null `parent_tool_use_id`.
    @Test func onlyNonNullParentLinesAreSkipped() throws {
        var line = try FixtureLine.object(type: "assistant") { FixtureLine.firstBlockType($0) == "text" }
        var mapper = ClaudeEventMapper()
        #expect(!mapper.map(line: try FixtureLine.data(line)).isEmpty)
        line["parent_tool_use_id"] = NSNull()
        mapper = ClaudeEventMapper()
        #expect(!mapper.map(line: try FixtureLine.data(line)).isEmpty)
        line["parent_tool_use_id"] = "toolu_parent"
        mapper = ClaudeEventMapper()
        #expect(mapper.map(line: try FixtureLine.data(line)).isEmpty)

        var user = try FixtureLine.object(type: "user")
        user["parent_tool_use_id"] = "toolu_parent"
        #expect(mapper.map(line: try FixtureLine.data(user)).isEmpty)
    }
}
