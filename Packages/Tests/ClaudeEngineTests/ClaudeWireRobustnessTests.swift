import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

/// Real fixture lines edited as JSON objects, so every test line keeps the CLI's real shape.
enum FixtureLine {
    static let openFixture = "claude-background-bash-stdin-open"

    static func lines(_ fixture: String = openFixture) throws -> [Data] {
        let url = try #require(Bundle.module.url(forResource: fixture, withExtension: "ndjson", subdirectory: "Fixtures"))
        return lines(try Data(contentsOf: url))
    }

    static func lines(_ data: Data) -> [Data] {
        var buffer = NDJSONLineBuffer()
        var lines = buffer.append(data)
        if let rest = buffer.finish() { lines.append(rest) }
        return lines
    }

    /// The `nth` line matching `type`, `subtype` and `where`, as a mutable JSON object.
    static func object(type: String, subtype: String? = nil, nth: Int = 0, fixture: String = openFixture,
                       where predicate: ([String: Any]) -> Bool = { _ in true }) throws -> [String: Any] {
        let matches = try lines(fixture).compactMap { line -> [String: Any]? in
            guard let object = try JSONSerialization.jsonObject(with: line) as? [String: Any],
                  object["type"] as? String == type,
                  subtype == nil || object["subtype"] as? String == subtype,
                  predicate(object) else { return nil }
            return object
        }
        return try #require(matches.indices.contains(nth) ? matches[nth] : nil, "no \(type)/\(subtype ?? "-") line #\(nth)")
    }

    static func data(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    static func firstBlockType(_ object: [String: Any]) -> String? {
        ((object["message"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["type"] as? String
    }
}

@Suite struct ClaudeWireRobustnessTests {
    /// Usage of the stdin-open fixture's first `result` line.
    private let firstResultUsage = (input: 4, output: 201, cacheCreation: 48079, cacheRead: 43951, durationMs: 2223)

    private func usage(outcome: TurnOutcome) -> TurnUsage {
        TurnUsage(inputTokens: firstResultUsage.input, outputTokens: firstResultUsage.output,
                  cacheCreationTokens: firstResultUsage.cacheCreation, cacheReadTokens: firstResultUsage.cacheRead,
                  durationMs: firstResultUsage.durationMs, outcome: outcome)
    }

    /// Without the fast mode state the fixture's `result` lines also carry.
    private func map(_ objects: [[String: Any]], into mapper: inout ClaudeEventMapper) throws -> [EngineEvent] {
        try objects.flatMap { mapper.map(line: try FixtureLine.data($0)) }
            .filter { if case .fastModeChanged = $0 { false } else { true } }
    }

    private func map(_ object: [String: Any]) throws -> [EngineEvent] {
        var mapper = ClaudeEventMapper()
        return try map([object], into: &mapper)
    }

    private func textLine() throws -> [String: Any] {
        try FixtureLine.object(type: "assistant") { FixtureLine.firstBlockType($0) == "text" }
    }

    // MARK: - Failed turns show why

    @Test func errorResultFailsTheTurnWithItsText() throws {
        var line = try FixtureLine.object(type: "result")
        line["is_error"] = true
        line["subtype"] = "error_during_execution"
        line["api_error_status"] = 529
        line["result"] = "API Error: 529 Overloaded"
        #expect(try map(line) == [.turnFinished(usage(outcome: .failed(message: "API Error: 529 Overloaded")))])
    }

    @Test func errorResultWithoutTextFallsBackToSubtype() throws {
        var empty = try FixtureLine.object(type: "result")
        empty["is_error"] = true
        empty["subtype"] = "error_max_turns"
        empty["result"] = ""
        let expected: [EngineEvent] = [
            .turnFinished(usage(outcome: .failed(message: "The turn ended with an error (error_max_turns).")))]
        #expect(try map(empty) == expected)

        var missing = empty
        missing.removeValue(forKey: "result")
        #expect(try map(missing) == expected)

        var whitespace = empty
        whitespace["result"] = "  \n"
        #expect(try map(whitespace) == expected)
    }

    @Test func errorResultWithNoDetailStillExplains() throws {
        var line = try FixtureLine.object(type: "result")
        line["is_error"] = true
        line.removeValue(forKey: "subtype")
        line.removeValue(forKey: "result")
        #expect(try map(line) == [.turnFinished(usage(outcome: .failed(message: "The turn ended with an error.")))])
        // `success` is not an error kind worth naming, even on a failed turn.
        line["subtype"] = "success"
        #expect(try map(line) == [.turnFinished(usage(outcome: .failed(message: "The turn ended with an error.")))])
    }

    @Test func successfulResultsEmitNoFailure() throws {
        #expect(try map(try FixtureLine.object(type: "result")) == [.turnFinished(usage(outcome: .completed))])
        for fixture in ["claude-background-bash-stdin-open", "claude-background-bash-stdin-closed"] {
            var mapper = ClaudeEventMapper()
            let all = try FixtureLine.lines(fixture).flatMap { mapper.map(line: $0) }
            #expect(!all.contains { if case .failure = $0 { true } else { false } }, "\(fixture)")
            #expect(all.contains { if case .turnFinished = $0 { true } else { false } }, "\(fixture)")
            #expect(all.allSatisfy { if case .turnFinished(let usage) = $0 { usage.outcome == .completed } else { true } },
                    "\(fixture)")
        }
    }

    // MARK: - A result always closes the turn

    @Test func resultWithBadFieldsStillClosesTurn() throws {
        var line = try FixtureLine.object(type: "result")
        line["usage"] = "oops"
        line["duration_ms"] = "x"
        var mapper = ClaudeEventMapper()
        _ = mapper.userMessageSent(id: UUID().uuidString.lowercased())
        #expect(try map([line], into: &mapper) == [.turnFinished(TurnUsage(
            inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0, durationMs: nil, outcome: .completed))])
        // The turn really closed: the next assistant line opens a new one.
        #expect(try map([textLine()], into: &mapper).first == .turnStarted(.agent))
    }

    @Test func resultFieldsDecodeIndependently() throws {
        var line = try FixtureLine.object(type: "result")
        var usageObject = try #require(line["usage"] as? [String: Any])
        usageObject["output_tokens"] = "many"
        line["usage"] = usageObject
        line["is_error"] = "yes"
        line["subtype"] = 42
        line["result"] = ["not", "a", "string"]
        #expect(try map(line) == [.turnFinished(TurnUsage(
            inputTokens: 4, outputTokens: 0, cacheCreationTokens: 48079, cacheReadTokens: 43951,
            durationMs: 2223, outcome: .completed))])

        var huge = try FixtureLine.object(type: "result")
        huge["duration_ms"] = 1e300
        #expect(try map(huge) == [.turnFinished(TurnUsage(
            inputTokens: 4, outputTokens: 201, cacheCreationTokens: 48079, cacheReadTokens: 43951,
            durationMs: nil, outcome: .completed))])
    }

    // MARK: - One bad element does not drop the line

    @Test func rateLimitSkipsOnlyTheBadWindow() throws {
        var line = try FixtureLine.object(type: "rate_limit_event")
        var info = try #require(line["rate_limit_info"] as? [String: Any])
        var windows = try #require(info["unifiedWindows"] as? [String: Any])
        var fiveHour = try #require(windows["five_hour"] as? [String: Any])
        fiveHour["utilization"] = NSNull()
        windows["five_hour"] = fiveHour
        var sevenDay = try #require(windows["seven_day"] as? [String: Any])
        sevenDay["resetsAt"] = "soon"
        windows["seven_day"] = sevenDay
        windows["overage"] = "not a window"
        windows["weekly_opus"] = ["resetsAt": 1798210800]
        info["unifiedWindows"] = windows
        line["rate_limit_info"] = info
        let events = try map(line)
        guard events.count == 1, case let .planUsage(usage) = events[0] else {
            Issue.record("expected one planUsage, got \(events)")
            return
        }
        #expect(usage.windows == [UsageWindow(key: "weekly_all", title: "Weekly · all models", fraction: 0.05,
                                              resetsAt: nil, severity: .normal)])
    }

    @Test func assistantLineSkipsOnlyTheBadBlock() throws {
        var line = try FixtureLine.object(type: "assistant") { FixtureLine.firstBlockType($0) == "tool_use" }
        var message = try #require(line["message"] as? [String: Any])
        let blocks = try #require(message["content"] as? [Any])
        message["content"] = ([42, ["type": 7], NSNull()] as [Any]) + blocks
        line["message"] = message
        let events = try map(line)
        #expect(events == [.turnStarted(.agent), .toolCall(ToolCall(id: "toolu_01LsUSCezQt6ag1VwKnfs6Hq", name: "Bash",
                                                                     kind: .command, summary: "sleep 8 && echo bg-done",
                                                                     input: "sleep 8 && echo bg-done"))])
    }

    @Test func userLineSkipsOnlyTheBadBlock() throws {
        var line = try FixtureLine.object(type: "user")
        var message = try #require(line["message"] as? [String: Any])
        let blocks = try #require(message["content"] as? [Any])
        message["content"] = (["oops", ["type": ["nested"]]] as [Any]) + blocks
        line["message"] = message
        let events = try map(line)
        #expect(events.count == 1)
        guard case let .toolResult(result)? = events.first else { Issue.record("no result"); return }
        #expect(result.toolCallID == "toolu_01LsUSCezQt6ag1VwKnfs6Hq")
        #expect(!result.isError)
        #expect(result.text?.hasPrefix("Command running in background with ID: bdftg20uy.") == true)
    }

    @Test func backgroundTasksSkipOnlyTheBadTask() throws {
        var line = try FixtureLine.object(type: "system", subtype: "background_tasks_changed")
        var tasks = try #require(line["tasks"] as? [[String: Any]])
        var odd = tasks[0]
        odd["task_id"] = "second"
        odd["start_time"] = "yesterday"
        odd["description"] = 99
        tasks.append(odd)
        line["tasks"] = ([["description": "no id"], 17] as [Any]) + tasks
        let expected: [EngineEvent] = [.runningTasks([
            TaskSnapshot(id: "bdftg20uy", kind: .command, description: "Sleep 8 seconds then echo bg-done in background",
                         toolCallID: nil, startedAt: Date(timeIntervalSince1970: 1797685571.546)),
            TaskSnapshot(id: "second", kind: .command, description: "", toolCallID: nil, startedAt: nil),
        ])]
        #expect(try map(line) == expected)
    }

    /// A list that cannot be read at all must not end every running task.
    @Test func unreadableBackgroundTaskListEmitsNothing() throws {
        let base = try FixtureLine.object(type: "system", subtype: "background_tasks_changed")
        for bad: Any in ["oops", [["description": "no id"]], NSNull()] {
            var line = base
            line["tasks"] = bad
            #expect(try map(line) == [], "tasks = \(bad)")
        }
        var missing = base
        missing.removeValue(forKey: "tasks")
        #expect(try map(missing) == [])

        var empty = base
        empty["tasks"] = [Any]()
        #expect(try map(empty) == [.runningTasks([])])
    }

    // MARK: - Unique ids when message.id is missing

    @Test func idlessAssistantLinesGetUniqueIDsAcrossTurns() throws {
        var line = try textLine()
        var message = try #require(line["message"] as? [String: Any])
        message.removeValue(forKey: "id")
        line["message"] = message
        var emptyID = line
        message["id"] = ""
        emptyID["message"] = message
        var numericID = line
        message["id"] = 7
        numericID["message"] = message
        let result = try FixtureLine.object(type: "result")

        var mapper = ClaudeEventMapper()
        var ids: [String] = []
        for variant in [line, emptyID, numericID] {
            for turn in 0..<2 {
                _ = mapper.userMessageSent(id: UUID().uuidString.lowercased())
                for event in try map([variant, result], into: &mapper) {
                    if case let .assistantText(id, text) = event {
                        #expect(text == "started", "turn \(turn)")
                        ids.append(id)
                    }
                }
            }
        }
        #expect(ids.count == 6)
        #expect(Set(ids).count == 6, "\(ids)")
    }

    /// A real `message.id` that looks like a synthetic one still gets its own row id.
    @Test func realIDsNeverCollideWithSyntheticOnes() throws {
        var idless = try textLine()
        var message = try #require(idless["message"] as? [String: Any])
        message.removeValue(forKey: "id")
        idless["message"] = message
        var ids: [String] = []
        var mapper = ClaudeEventMapper()
        _ = mapper.userMessageSent(id: UUID().uuidString.lowercased())
        for realID in ["anon-1", "0#anon-1", "1"] {
            var line = idless
            message["id"] = realID
            line["message"] = message
            for event in try map([idless, line], into: &mapper) {
                if case let .assistantText(id, _) = event { ids.append(id) }
            }
        }
        #expect(ids.count == 6)
        #expect(Set(ids).count == 6, "\(ids)")
    }

    // MARK: - Assistant lines without a content array

    @Test func assistantLineWithoutContentArrayOpensNoTurn() throws {
        let base = try textLine()
        for content: Any? in [nil, "plain text", NSNull(), ["type": "text"]] {
            var line = base
            var message = try #require(line["message"] as? [String: Any])
            message["content"] = content
            line["message"] = message
            #expect(try map(line) == [], "content = \(String(describing: content))")
        }
        var emptyMessage = base
        emptyMessage["message"] = [String: Any]()
        #expect(try map(emptyMessage) == [])
        // A real (even empty) array still opens the turn.
        var emptyArray = base
        var message = try #require(emptyArray["message"] as? [String: Any])
        message["content"] = [Any]()
        emptyArray["message"] = message
        #expect(try map(emptyArray) == [.turnStarted(.agent)])
    }

    // MARK: - Odd stream_event lines

    private static let streamFixture = "claude-partial-messages"

    private static func event(_ line: [String: Any]) -> [String: Any]? { line["event"] as? [String: Any] }

    @Test(arguments: ["delta without index", "event not an object", "block start without type"])
    func oddStreamEventYieldsNothing(_ oddity: String) throws {
        let lines = try FixtureLine.lines(Self.streamFixture)
        let objects = try lines.map { try #require(try JSONSerialization.jsonObject(with: $0) as? [String: Any]) }
        let position = try #require(objects.firstIndex {
            Self.event($0)?["type"] as? String == "content_block_delta"
                && (Self.event($0)?["delta"] as? [String: Any])?["type"] as? String == "text_delta"
        })
        var odd = objects[position]
        switch oddity {
        case "delta without index":
            var event = try #require(Self.event(odd))
            event.removeValue(forKey: "index")
            odd["event"] = event
        case "event not an object":
            odd["event"] = "content_block_delta"
        default:
            let start = try #require(objects.last { Self.event($0)?["type"] as? String == "content_block_start" })
            odd = start
            var event = try #require(Self.event(odd))
            var block = try #require(event["content_block"] as? [String: Any])
            block.removeValue(forKey: "type")
            event["content_block"] = block
            event["index"] = 99
            odd["event"] = event
        }

        var baseline = ClaudeEventMapper()
        _ = baseline.userMessageSent(id: UUID().uuidString.lowercased())
        let expected = lines.flatMap { baseline.map(line: $0) }

        var mapper = ClaudeEventMapper()
        _ = mapper.userMessageSent(id: UUID().uuidString.lowercased())
        var events = lines[..<position].flatMap { mapper.map(line: $0) }
        #expect(mapper.map(line: try FixtureLine.data(odd)) == [])
        events += lines[position...].flatMap { mapper.map(line: $0) }
        #expect(events == expected)
        #expect(events.contains { if case .assistantText = $0 { true } else { false } })
    }

    // MARK: - Task lines need only task_id

    /// `date` is within a millisecond of `seconds` since 1970.
    private static func close(_ date: Date?, _ seconds: TimeInterval) -> Bool {
        date.map { abs($0.timeIntervalSince1970 - seconds) < 0.001 } ?? false
    }

    private func startedAt(_ line: [String: Any]) throws -> Date? {
        guard case let .taskStarted(task)? = try map(line).first else {
            Issue.record("no taskStarted")
            return nil
        }
        return task.startedAt
    }

    @Test func taskLinesSurviveBadFields() throws {
        var started = try FixtureLine.object(type: "system", subtype: "task_started")
        started["description"] = 42
        started["start_time"] = "soon"
        started["tool_use_id"] = ["x"]
        let startedEvents = try map(started)
        #expect(startedEvents.count == 1)
        if case let .taskStarted(task) = startedEvents.first {
            #expect(task.id == "bdftg20uy")
            #expect(task.kind == .command)
            #expect(task.description == "")
            #expect(task.toolCallID == nil)
            // An unreadable start_time falls back to the line's written_at.
            #expect(Self.close(task.startedAt, 1797685571.546))
        } else { Issue.record("no taskStarted: \(startedEvents)") }

        // A readable start_time wins over written_at; neither readable gives no start.
        var timed = try FixtureLine.object(type: "system", subtype: "task_started")
        timed["start_time"] = 1797685570000
        #expect(Self.close(try startedAt(timed), 1797685570))
        started["written_at"] = 17
        #expect(try startedAt(started) == nil)
        started["written_at"] = "not a date"
        #expect(try startedAt(started) == nil)
        started.removeValue(forKey: "written_at")
        #expect(try startedAt(started) == nil)
        // written_at without fractional seconds still reads.
        started["written_at"] = "2026-12-19T13:06:11Z"
        #expect(Self.close(try startedAt(started), 1797685571))

        var updated = try FixtureLine.object(type: "system", subtype: "task_updated")
        var patch = try #require(updated["patch"] as? [String: Any])
        patch["end_time"] = "later"
        updated["patch"] = patch
        #expect(try map(updated) == [.taskUpdated(id: "bdftg20uy", status: .completed, endedAt: nil)])
        updated["patch"] = "garbage"
        #expect(try map(updated) == [])

        var note = try FixtureLine.object(type: "system", subtype: "task_notification")
        note["summary"] = 42
        note["output_file"] = false
        #expect(try map(note) == [.taskFinished(id: "bdftg20uy", status: .completed, outputFile: nil, summary: nil)])

        for subtype in ["task_started", "task_updated", "task_notification"] {
            var noID = try FixtureLine.object(type: "system", subtype: subtype)
            noID.removeValue(forKey: "task_id")
            #expect(try map(noID) == [], "\(subtype)")
        }
    }
}
