import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

/// Stats and the checklist a session gets from its history file (spike Q13 §7–§9).
@MainActor
@Suite struct HistoryStatsTests {
    nonisolated static let checklistSessionID = "e394f11e-2986-470d-b1a0-f1ee960ceabd"

    private struct Tokens: Equatable {
        var input = 0, output = 0, cacheCreation = 0, cacheRead = 0
    }

    private static func fixtureURL(_ name: String, _ ext: String?) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
    }

    private static func fixtureLines(_ name: String, _ ext: String) throws -> [String] {
        try String(contentsOf: fixtureURL(name, ext), encoding: .utf8).split(separator: "\n").map(String.init)
    }

    private static func data(_ lines: some Sequence<String>) -> Data {
        Data(lines.map { $0 + "\n" }.joined().utf8)
    }

    private static func object(_ line: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    }

    private static func lines(_ objects: [[String: Any]]) throws -> Data {
        var data = Data()
        for object in objects {
            data += try JSONSerialization.data(withJSONObject: object)
            data.append(0x0A)
        }
        return data
    }

    private static func usages(_ entries: [HistoryEntry]) -> [TurnUsage] {
        entries.compactMap { if case .event(.turnFinished(let usage)) = $0 { usage } else { nil } }
    }

    private static func tokens(_ usage: TurnUsage) -> Tokens {
        Tokens(input: usage.inputTokens, output: usage.outputTokens, cacheCreation: usage.cacheCreationTokens,
               cacheRead: usage.cacheReadTokens)
    }

    private static func loaded(_ entries: [HistoryEntry]) -> SessionModel {
        let model = SessionModel(now: { Date(timeIntervalSince1970: 0) })
        model.loadHistory(entries)
        return model
    }

    // MARK: - Tokens

    /// The history's lines up to its first `cost-state`, which the CLI writes when the live run's process exits.
    private static func firstProcessHistory(_ name: String = "claude-p5-history-usage") throws -> [String] {
        let lines = try fixtureLines(name, "jsonl")
        let end = try #require(try lines.firstIndex { try object($0)["type"] as? String == "cost-state" })
        return Array(lines[..<end])
    }

    /// A live capture and the history file the same session wrote.
    nonisolated struct Pair: Sendable, CustomTestStringConvertible {
        let live: String
        let history: String
        let turns: Int
        let hasEdits: Bool
        var testDescription: String { history }
    }

    nonisolated static let pairs = [
        Pair(live: "claude-p5-usage-turns", history: "claude-p5-history-usage", turns: 3, hasEdits: false),
        Pair(live: "claude-p5-checklist", history: "claude-p5-history-checklist", turns: 5, hasEdits: true),
    ]

    @Test(arguments: pairs)
    func historyStatsMatchLiveResults(_ pair: Pair) throws {
        let liveLines = try Self.fixtureLines(pair.live, "ndjson")
        var expected: [Tokens] = []
        var liveDurations: [Int] = []
        for line in liveLines {
            let object = try Self.object(line)
            guard object["type"] as? String == "result" else { continue }
            let usage = try #require(object["usage"] as? [String: Any])
            expected.append(Tokens(input: usage["input_tokens"] as? Int ?? 0,
                                   output: usage["output_tokens"] as? Int ?? 0,
                                   cacheCreation: usage["cache_creation_input_tokens"] as? Int ?? 0,
                                   cacheRead: usage["cache_read_input_tokens"] as? Int ?? 0))
            liveDurations.append(try #require(object["duration_ms"] as? Int))
        }
        #expect(expected.count == pair.turns)

        let historyEntries = ClaudeHistoryReader.entries(from: Self.data(try Self.firstProcessHistory(pair.history)))
        let history = Self.usages(historyEntries)
        #expect(history.map(Self.tokens) == expected)
        #expect(history.map(\.tokensKnown) == Array(repeating: true, count: pair.turns))
        for (turn, live) in zip(history, liveDurations) {
            #expect(abs((turn.durationMs ?? 0) - live) < 1000, "history \(turn.durationMs ?? -1) ms, live \(live) ms")
        }

        let liveModel = SessionModel(now: { Date(timeIntervalSince1970: 0) })
        var mapper = ClaudeEventMapper()
        mapper.userMessageSent(id: UUID().uuidString.lowercased()).forEach(liveModel.apply)
        for line in liveLines { mapper.map(line: Data(line.utf8)).forEach(liveModel.apply) }
        let historyModel = Self.loaded(historyEntries)

        let live = liveModel.stats
        let loaded = historyModel.stats
        #expect(live.totalTokens == expected.reduce(0) { $0 + $1.input + $1.output + $1.cacheCreation + $1.cacheRead })
        #expect(loaded.inputTokens == live.inputTokens)
        #expect(loaded.outputTokens == live.outputTokens)
        #expect(loaded.cacheCreationTokens == live.cacheCreationTokens)
        #expect(loaded.cacheReadTokens == live.cacheReadTokens)
        #expect(loaded.tokensKnown && live.tokensKnown)
        #expect(loaded.cacheHitFraction == live.cacheHitFraction)
        #expect(loaded.linesAdded == live.linesAdded)
        #expect(loaded.linesRemoved == live.linesRemoved)
        #expect((live.linesAdded + live.linesRemoved > 0) == pair.hasEdits, "live lines \(live.linesAdded)")
        #expect(abs(loaded.activeMs - live.activeMs) < 1000, "history \(loaded.activeMs) ms, live \(live.activeMs) ms")
    }

    /// A captured message's second line moved past a typed message, which opens a turn between its two lines.
    @Test func messageSplitAcrossTurnsCountedOnce() throws {
        let lines = try Self.firstProcessHistory()
        let firstMessage = try Self.object(lines[1])["message"] as? [String: Any]
        #expect(firstMessage?["id"] as? String == (try Self.object(lines[2])["message"] as? [String: Any])?["id"] as? String)
        #expect(try Self.object(lines[9])["type"] as? String == "user")
        let original = Self.usages(ClaudeHistoryReader.entries(from: Self.data(lines[...8])))
        let split = Self.usages(ClaudeHistoryReader.entries(from: Self.data([lines[0], lines[1], lines[9]]
            + lines[2...8])))
        #expect(original.count == 1)
        #expect(split.count == 2)
        func total(_ turns: [TurnUsage]) -> Tokens {
            turns.map(Self.tokens).reduce(into: Tokens()) {
                $0.input += $1.input
                $0.output += $1.output
                $0.cacheCreation += $1.cacheCreation
                $0.cacheRead += $1.cacheRead
            }
        }
        #expect(total(split) == total(original))
        #expect(split.map(\.tokensKnown) == [true, true])
    }

    private static func assistant(id messageID: String?, usage: [String: Any]?, text: String,
                                  at time: String, sidechain: Bool = false,
                                  model: String = "claude-haiku-5-5") -> [String: Any] {
        var message: [String: Any] = ["role": "assistant", "model": model,
                                      "content": [["type": "text", "text": text]]]
        if let messageID { message["id"] = messageID }
        if let usage { message["usage"] = usage }
        return ["type": "assistant", "uuid": UUID().uuidString.lowercased(), "isSidechain": sidechain,
                "timestamp": time, "message": message]
    }

    private static func user(_ text: String, at time: String) -> [String: Any] {
        ["type": "user", "uuid": UUID().uuidString.lowercased(), "isSidechain": false, "timestamp": time,
         "message": ["role": "user", "content": text]]
    }

    private static func usage(_ input: Int, _ output: Int, _ creation: Int, _ read: Int) -> [String: Any] {
        ["input_tokens": input, "output_tokens": output, "cache_creation_input_tokens": creation,
         "cache_read_input_tokens": read]
    }

    @Test func splitMessageCountedOnce() throws {
        let data = try Self.lines([
            Self.user("hi", at: "2026-12-20T10:00:00.000Z"),
            Self.assistant(id: "msg_a", usage: Self.usage(2, 50, 100, 1000), text: "thinking", at: "2026-12-20T10:00:01.000Z"),
            Self.assistant(id: "msg_a", usage: Self.usage(2, 50, 100, 1000), text: "one", at: "2026-12-20T10:00:01.100Z"),
            Self.assistant(id: "msg_b", usage: Self.usage(3, 7, 0, 1100), text: "two", at: "2026-12-20T10:00:02.000Z"),
            Self.assistant(id: "msg_c", usage: nil, text: "three", at: "2026-12-20T10:00:03.000Z"),
            Self.assistant(id: "msg_c", usage: Self.usage(1, 1, 1, 1), text: "four", at: "2026-12-20T10:00:03.100Z"),
            Self.assistant(id: "msg_d", usage: Self.usage(500, 500, 500, 500), text: "subagent",
                           at: "2026-12-20T10:00:03.200Z", sidechain: true),
        ])
        let turns = Self.usages(ClaudeHistoryReader.entries(from: data))
        #expect(turns.count == 1)
        #expect(turns.map(Self.tokens) == [Tokens(input: 6, output: 58, cacheCreation: 101, cacheRead: 2101)])
        #expect(turns.first?.tokensKnown == true)
    }

    @Test func missingUsageMarksTokensUnknown() throws {
        let data = try Self.lines([
            Self.user("first", at: "2026-12-20T10:00:00.000Z"),
            Self.assistant(id: "msg_a", usage: Self.usage(2, 5, 0, 10), text: "a", at: "2026-12-20T10:00:01.000Z"),
            Self.assistant(id: "msg_b", usage: nil, text: "b", at: "2026-12-20T10:00:02.000Z"),
            Self.user("second", at: "2026-12-20T10:00:03.000Z"),
            Self.assistant(id: nil, usage: ["service_tier": "standard"], text: "c", at: "2026-12-20T10:00:04.000Z"),
            Self.user("third", at: "2026-12-20T10:00:05.000Z"),
            Self.assistant(id: "msg_d", usage: Self.usage(1, 2, 3, 4), text: "d", at: "2026-12-20T10:00:06.000Z"),
            Self.assistant(id: "msg_e", usage: nil, text: "API Error", at: "2026-12-20T10:00:06.500Z",
                           model: "<synthetic>"),
            Self.user("fourth, unanswered", at: "2026-12-20T10:00:07.000Z"),
        ])
        let turns = Self.usages(ClaudeHistoryReader.entries(from: data))
        #expect(turns.map(\.tokensKnown) == [false, false, true, true])
        #expect(turns.map(Self.tokens)[2] == Tokens(input: 1, output: 2, cacheCreation: 3, cacheRead: 4))
        #expect(turns.map(Self.tokens)[3] == Tokens())

        let stats = Self.loaded(ClaudeHistoryReader.entries(from: data)).stats
        #expect(stats.tokensKnown == false)
    }

    /// A session whose background subagent's handback opens the reply's turn; its live Active was 24 s.
    @Test func peerHandbackStartsItsOwnTurn() throws {
        let entries = ClaudeHistoryReader.entries(
            from: Self.data(try Self.fixtureLines("claude-p5-history-peer-handback", "jsonl")))
        let origins = entries.compactMap { if case .event(.turnStarted(let origin)) = $0 { origin } else { nil } }
        #expect(origins == [.user, .agent, .agent, .agent, .user])
        let durations = Self.usages(entries).map { $0.durationMs ?? -1 }
        try #require(durations.count == 5)
        #expect(abs(durations[0] - 4_842) < 10, "turn 1 ends at its text: \(durations[0]) ms")
        #expect(abs(durations[1] - 3_054) < 10, "the handback reply: \(durations[1]) ms")
        let total = durations.reduce(0, +)
        #expect(abs(total - 24_000) < 1_000, "history \(total) ms, live 24 s")
        #expect(abs(Self.loaded(entries).stats.activeMs - total) < 1)

        let messages = entries.compactMap { if case .userMessage(let message) = $0 { message.text } else { nil } }
        #expect(messages.count == 2)
        #expect(!messages.contains { $0.contains("agent-message") || $0.contains("system-reminder") })
        let handbackTurn = try #require(entries.indices.filter {
            if case .event(.turnStarted(.agent)) = entries[$0] { true } else { false }
        }.first)
        let reply = entries[handbackTurn...].first { if case .event(.assistantText) = $0 { true } else { false } }
        guard case .event(.assistantText(_, let text)) = reply else { Issue.record("no reply text"); return }
        #expect(text.hasPrefix("The subagent finished."))
    }

    @Test func sidechainPeerMessageOpensNoTurn() throws {
        let lines = try Self.fixtureLines("claude-p5-history-peer-handback", "jsonl")
        var prompt = try Self.object(lines[2])
        var peer = try Self.object(try #require(lines.first { $0.contains(#""turnOrigin":"peer""#) }))
        prompt["isSidechain"] = true
        peer["isSidechain"] = true
        let entries = ClaudeHistoryReader.transcriptEntries(from: try Self.lines([prompt, peer]))
        let origins = entries.compactMap { if case .event(.turnStarted(let origin)) = $0 { origin } else { nil } }
        #expect(origins == [.agent])
    }

    // MARK: - Checklist at load

    private static func withTempFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("shuttle-history-stats-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }

    private static func withRoots(_ body: (_ projects: URL, _ tasks: URL) async throws -> Void) async throws {
        try await Self.withTempFolder { root in
            let projects = root.appendingPathComponent("projects", isDirectory: true)
            let tasks = root.appendingPathComponent("tasks", isDirectory: true)
            try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: tasks, withIntermediateDirectories: true)
            try await body(projects, tasks)
        }
    }

    private static let checklistFolder = URL(fileURLWithPath: "/tmp/shuttle-p5u-checklist")

    /// The checklist history as the CLI would file it for `checklistFolder`; the fixture's lines carry no `cwd`.
    private static func writeChecklistHistory(projects: URL) throws {
        let cwd = checklistFolder.standardizedFileURL.path
        let text = try fixtureLines("claude-p5-history-checklist", "jsonl")
            .map { $0.replacingOccurrences(of: #""sessionId":"#, with: #""cwd":"\#(cwd)","sessionId":"#) }
        let directory = projects.appendingPathComponent(ClaudeProjectDirectory.candidateName(for: checklistFolder),
                                                        isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data(text).write(to: directory.appendingPathComponent(checklistSessionID + ".jsonl"))
    }

    private static func checklist(_ entries: [HistoryEntry]) -> Checklist? {
        if case .event(.checklist(let checklist)) = entries.last { checklist } else { nil }
    }

    @Test func checklistLoadsFromStore() async throws {
        try await Self.withRoots { projects, tasks in
            try Self.writeChecklistHistory(projects: projects)
            let source = try Self.fixtureURL("claude-p5-task-store", nil)
                .appendingPathComponent(Self.checklistSessionID, isDirectory: true)
            try FileManager.default.copyItem(at: source,
                                             to: tasks.appendingPathComponent(Self.checklistSessionID, isDirectory: true))
            let stored = try #require(ClaudeChecklistStore.read(sessionID: Self.checklistSessionID, root: tasks))

            let engine = ClaudeEngine(projectsRoot: projects, tasksRoot: tasks)
            let entries = try await engine.history(of: Self.checklistSessionID, in: Self.checklistFolder)
            #expect(Self.checklist(entries) == stored)
            #expect(stored.items.map(\.id) == ["1", "2", "4", "5"])
            #expect(entries.filter { if case .event(.checklist) = $0 { true } else { false } }.count == 1)
        }
    }

    @Test func checklistFallsBackToHistoryReplay() async throws {
        try await Self.withRoots { projects, tasks in
            try Self.writeChecklistHistory(projects: projects)
            let engine = ClaudeEngine(projectsRoot: projects, tasksRoot: tasks)
            let entries = try await engine.history(of: Self.checklistSessionID, in: Self.checklistFolder)
            let checklist = try #require(Self.checklist(entries))

            #expect(checklist.items.map(\.id) == ["1", "2", "4", "5"])
            #expect(checklist.items.map(\.status) == [.done, .done, .pending, .pending])
            let fourth = checklist.items[2]
            #expect(fourth.title == "List all files with ls -la")
            #expect(fourth.activeTitle == "Listing files")
            #expect(fourth.owner == "main")
            #expect(fourth.blockedBy == ["1"])
            #expect(checklist.items[3].title == "Subagent task")
            #expect(checklist.updatedAt == WireTimestamp.parse("2026-12-20T16:38:50.443Z"))

            let source = try Self.fixtureURL("claude-p5-task-store", nil)
                .appendingPathComponent(Self.checklistSessionID, isDirectory: true)
            let store = try #require(ClaudeChecklistStore.read(sessionID: Self.checklistSessionID,
                                                               root: source.deletingLastPathComponent()))
            #expect(checklist.items == store.items)
        }
    }

    @Test func checklistReplayMatchesResultsByCallID() throws {
        let lines = try Self.fixtureLines("claude-p5-history-checklist", "jsonl")
        let bothStarted = try #require(Self.checklist(ClaudeHistoryReader.entries(from: Self.data(lines[...20]))))
        #expect(bothStarted.items.map(\.id) == ["1", "2", "3", "4"])
        #expect(bothStarted.items.map(\.status) == [.active, .active, .pending, .pending])
        #expect(bothStarted.updatedAt == WireTimestamp.parse("2026-12-20T16:38:29.222Z"))

        let beforeUnknown = Self.checklist(ClaudeHistoryReader.entries(from: Self.data(lines[...42])))
        let afterUnknown = Self.checklist(ClaudeHistoryReader.entries(from: Self.data(lines[...44])))
        #expect(beforeUnknown != nil)
        #expect(afterUnknown == beforeUnknown)
    }

    private static func calls(_ uses: [(id: String, name: String, input: [String: Any])], at time: String)
        -> [String: Any] {
        ["type": "assistant", "uuid": UUID().uuidString.lowercased(), "isSidechain": false, "timestamp": time,
         "message": ["role": "assistant", "id": "msg_" + uses[0].id,
                     "content": uses.map { ["type": "tool_use", "id": $0.id, "name": $0.name, "input": $0.input] }]]
    }

    private static func result(of callID: String, _ toolUseResult: [String: Any], at time: String) -> [String: Any] {
        ["type": "user", "uuid": UUID().uuidString.lowercased(), "isSidechain": false, "timestamp": time,
         "toolUseResult": toolUseResult,
         "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": callID, "content": "ok"]]]]
    }

    @Test func checklistUpdateTakesItsOwnCallsInput() throws {
        let data = try Self.lines([
            Self.user("plan", at: "2026-12-20T10:00:00.000Z"),
            Self.calls([("toolu_c1", "TaskCreate", ["subject": "One", "description": "d"]),
                        ("toolu_c2", "TaskCreate", ["subject": "Two", "description": "d"])],
                       at: "2026-12-20T10:00:01.000Z"),
            Self.result(of: "toolu_c1", ["task": ["id": "1", "subject": "One"]], at: "2026-12-20T10:00:01.100Z"),
            Self.result(of: "toolu_c2", ["task": ["id": "2", "subject": "Two"]], at: "2026-12-20T10:00:01.200Z"),
            Self.calls([("toolu_u1", "TaskUpdate", ["taskId": "1", "subject": "First renamed"]),
                        ("toolu_u2", "TaskUpdate", ["taskId": "2", "subject": "Second renamed"])],
                       at: "2026-12-20T10:00:02.000Z"),
            Self.result(of: "toolu_u2", ["success": true, "taskId": "2", "updatedFields": ["subject"]],
                        at: "2026-12-20T10:00:02.100Z"),
            Self.result(of: "toolu_u1", ["success": true, "taskId": "1", "updatedFields": ["subject"]],
                        at: "2026-12-20T10:00:02.200Z"),
        ])
        let checklist = try #require(Self.checklist(ClaudeHistoryReader.entries(from: data)))
        #expect(checklist.items.map(\.title) == ["First renamed", "Second renamed"])
        #expect(checklist.updatedAt == WireTimestamp.parse("2026-12-20T10:00:02.200Z"))
    }

    @Test func failedUpdateOfAKnownStepChangesNothing() throws {
        let created = [
            Self.user("plan", at: "2026-12-20T10:00:00.000Z"),
            Self.calls([("toolu_c1", "TaskCreate", ["subject": "One", "description": "d"])],
                       at: "2026-12-20T10:00:01.000Z"),
            Self.result(of: "toolu_c1", ["task": ["id": "1", "subject": "One"]], at: "2026-12-20T10:00:01.100Z"),
        ]
        let failed = created + [
            Self.calls([("toolu_u1", "TaskUpdate", ["taskId": "1", "subject": "Renamed", "status": "completed"])],
                       at: "2026-12-20T10:00:02.000Z"),
            Self.result(of: "toolu_u1", ["success": false, "taskId": "1", "updatedFields": ["subject"],
                                         "statusChange": ["from": "pending", "to": "completed"]],
                        at: "2026-12-20T10:00:02.100Z"),
        ]
        let before = try #require(Self.checklist(ClaudeHistoryReader.entries(from: try Self.lines(created))))
        let after = Self.checklist(ClaudeHistoryReader.entries(from: try Self.lines(failed)))
        #expect(before.items.map(\.title) == ["One"])
        #expect(after == before)
    }

    @Test func noChecklistCallsNoChecklist() throws {
        let entries = ClaudeHistoryReader.entries(from: Self.data(try Self.firstProcessHistory()))
        #expect(!entries.contains { if case .event(.checklist) = $0 { true } else { false } })
        let searchOnly = try Self.fixtureLines("claude-p5-history-checklist", "jsonl")[...3]
        #expect(Self.checklist(ClaudeHistoryReader.entries(from: Self.data(searchOnly))) == nil)
    }
}
