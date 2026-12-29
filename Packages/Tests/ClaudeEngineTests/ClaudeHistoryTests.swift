import Foundation
@testable import ShuttleCore
import Synchronization
import Testing
@testable import ClaudeEngine

/// Every test works in a temp `projectsRoot` holding copies of the history fixture.
@MainActor
@Suite struct ClaudeHistoryTests {
    nonisolated static let sessionID = "7aa7b0c7-0f80-42c6-99a2-257011da2d7c"
    nonisolated static let otherID = "0b0b0b0b-1111-4222-8333-444455556666"
    nonisolated static let fixtureCWD = "/Users/me/Documents/Claude/Shuttle/.superpowers/spikes/runs/p3-history"
    nonisolated static let fixtureDirectory = "-Users-me-Documents-Claude-Shuttle--superpowers-spikes-runs-p3-history"
    nonisolated static let firstUUID = "db046eb3-31a6-4202-af6a-0935631a5b7e"
    nonisolated static let firstRequest =
        "Use the Write tool to create a.txt containing these two lines: one, two. Do nothing else."

    private static func withRoot(_ body: (URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shuttle-history-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(root)
    }

    private static func fixture() throws -> String {
        let url = try #require(Bundle.module.url(forResource: "claude-history-session", withExtension: "jsonl",
                                                 subdirectory: "Fixtures"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    private static func fixtureLines() throws -> [String] {
        try fixture().split(separator: "\n").map(String.init)
    }

    private static func fixture(cwd: String) throws -> String {
        let escaped = String(decoding: try JSONSerialization.data(withJSONObject: [cwd], options: .withoutEscapingSlashes), as: UTF8.self)
            .dropFirst().dropLast()
        return try fixture().replacingOccurrences(of: #""cwd":"\#(fixtureCWD)""#, with: #""cwd":\#(escaped)"#)
    }

    @discardableResult
    private static func write(_ text: String, id: String = sessionID, directory: String = fixtureDirectory,
                              root: URL) throws -> URL {
        let folder = root.appendingPathComponent(directory, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(id + ".jsonl")
        try Data(text.utf8).write(to: file)
        return file
    }

    private static func engine(_ root: URL,
                               trash: @escaping @Sendable (URL) throws -> Void = { _ in Issue.record("trash called") })
        -> ClaudeEngine {
        ClaudeEngine(projectsRoot: root, tasksRoot: root.appendingPathComponent("no-tasks", isDirectory: true),
                     desktopSessionsRoot: root.appendingPathComponent("no-desktop", isDirectory: true), trash: trash)
    }

    private static var fixtureFolder: URL { URL(fileURLWithPath: fixtureCWD) }

    private static func loaded(_ entries: [HistoryEntry]) -> SessionModel {
        let model = SessionModel(now: { Date(timeIntervalSince1970: 0) })
        model.loadHistory(entries)
        return model
    }

    private static func userTexts(_ model: SessionModel) -> [String] {
        model.items.compactMap { if case let .user(message) = $0 { message.text } else { nil } }
    }

    private static func text(of item: ThreadItem) -> String? {
        switch item {
        case .user(let message): message.text
        case .assistant(_, let text), .thinking(_, let text, _), .notice(_, _, let text), .commandOutput(_, let text):
            text
        case .tool(let call, let result): (call.input ?? "") + (result?.text ?? "")
        case .session(let line): line.text
        }
    }

    private static func change(_ model: SessionModel, tool name: String) -> FileChange? {
        model.items.lazy.compactMap { item -> FileChange? in
            guard case let .tool(call, result) = item, call.name == name else { return nil }
            return result?.fileChange
        }.first
    }

    @Test func historyDirectoriesAreTheConfirmedOnesElseTheRootAndItsOwn() async throws {
        try await Self.withRoot { root in
            #expect(Self.engine(root).historyDirectories(for: Self.fixtureFolder)
                == [root, root.appendingPathComponent(Self.fixtureDirectory, isDirectory: true)])
            let file = try Self.write(try Self.fixture(), root: root)
            #expect(Self.engine(root).historyDirectories(for: Self.fixtureFolder)
                .map(\.standardizedFileURL.path) == [file.deletingLastPathComponent().standardizedFileURL.path])
        }
    }

    // MARK: - Loading

    @Test func historyFixtureMapsToThread() async throws {
        try await Self.withRoot { root in
            try Self.write(try Self.fixture(), root: root)
            let model = Self.loaded(try await Self.engine(root).history(of: Self.sessionID, in: Self.fixtureFolder))

            #expect(Self.userTexts(model) == [
                Self.firstRequest,
                "Use the Edit tool to change two to three in a.txt, then run this Bash command: printf x > b.txt. "
                    + "Then reply with a short markdown list naming both files.",
                "/context",
                "Use the Bash tool with run_in_background=true to run: sleep 3 && echo bg-done. "
                    + "Then reply with the single word started.",
                "/compact",
                "Reply with exactly: after compact",
            ])
            #expect(model.turns.map(\.origin) == [.user, .user, .user, .user, .agent, .user, .user])
            #expect(model.turns[4].userMessageID == nil)

            let write = try #require(Self.change(model, tool: "Write"))
            #expect(write.isNewFile && write.added == 2 && write.removed == 0)
            let edit = try #require(Self.change(model, tool: "Edit"))
            #expect(!edit.isNewFile && edit.added == 1 && edit.removed == 1)

            let compacted = model.items.filter { if case .notice(_, .compacted, _) = $0 { true } else { false } }
            #expect(compacted.count == 1)
            for marker in ["This session is being continued", "<local-command-caveat>", "<local-command-stdout>",
                           "Compacted ", "<command-name>", "<task-notification>"] {
                #expect(!model.items.contains { Self.text(of: $0)?.contains(marker) == true }, "\(marker)")
            }
            #expect(model.items(of: model.turns[2]).contains {
                if case .commandOutput(_, "## Context Usage (trimmed)") = $0 { true } else { false }
            })

            let thinkings = model.items.compactMap { if case let .thinking(_, text, ms) = $0 { (text, ms) } else { nil } }
            #expect(thinkings.count == 2)
            #expect(thinkings.allSatisfy { !$0.0.isEmpty && $0.1 != nil })

            #expect(model.turns.allSatisfy { ($0.durationMs ?? -1) >= 0 && $0.outcome == .completed })
            #expect(!model.isTurnRunning)
            guard case let .user(first) = try #require(model.items.first) else {
                Issue.record("first item is not a user message")
                return
            }
            #expect(first.id == UUID(uuidString: Self.firstUUID))
            #expect(model.turns[0].userMessageID == first.id)
        }
    }

    private static func startsSession(_ entry: HistoryEntry) -> Bool {
        if case .event(.sessionStarted) = entry { true } else { false }
    }

    private static func startsTurn(_ entry: HistoryEntry) -> Bool {
        if case .event(.turnStarted) = entry { true } else { false }
    }

    private static func finishesTurn(_ entry: HistoryEntry) -> Bool {
        if case .event(.turnFinished) = entry { true } else { false }
    }

    @Test func historyNeverStartsASession() async throws {
        try await Self.withRoot { root in
            try Self.write(try Self.fixture(), root: root)
            let entries = try await Self.engine(root).history(of: Self.sessionID, in: Self.fixtureFolder)
            #expect(!entries.contains(where: Self.startsSession))
            #expect(entries.filter(Self.startsTurn).count == 7)
            #expect(entries.filter(Self.finishesTurn).count == 7)
        }
    }

    /// The live capture of the same session, replayed as `SessionController` would (Plan 2 Ruling R2).
    private static func liveModel() throws -> SessionModel {
        let model = SessionModel(now: { Date(timeIntervalSince1970: 0) })
        var mapper = ClaudeEventMapper()
        var sends: [(id: String, text: String)] = try FixtureLine.lines("claude-history-session-live.sent").compactMap {
            guard let object = try JSONSerialization.jsonObject(with: $0) as? [String: Any],
                  object["type"] as? String == "user", let id = object["uuid"] as? String,
                  let text = (object["message"] as? [String: Any])?["content"] as? String else { return nil }
            return (id, text)
        }
        for line in try FixtureLine.lines("claude-history-session-live") {
            if let next = sends.first, String(decoding: line, as: UTF8.self).contains(next.id) {
                model.recordUserMessage(UserMessage(id: try #require(UUID(uuidString: next.id)), text: next.text))
                mapper.userMessageSent(id: next.id).forEach(model.apply)
                sends.removeFirst()
            }
            mapper.map(line: line).forEach(model.apply)
        }
        #expect(sends.isEmpty)
        return model
    }

    private struct TurnView: Equatable {
        var origin: TurnOrigin
        var user: String?
        var assistant: [String] = []
        var thinking: [String] = []
        var tools: [String] = []
        var fileChanges: [FileChange?] = []
    }

    /// Turns opened by a `/` command are left out: live and history record their output differently.
    private static func turnViews(_ model: SessionModel) -> [TurnView] {
        model.turns.compactMap { turn in
            let user = turn.userMessageID.flatMap { id in
                model.items.lazy.compactMap { if case let .user(message) = $0, message.id == id { message.text } else { nil } }
                    .first
            }
            if user?.hasPrefix("/") == true { return nil }
            var view = TurnView(origin: turn.origin, user: user)
            for item in model.items(of: turn) {
                switch item {
                case .assistant(_, let text): view.assistant.append(text)
                case .thinking(_, let text, _): view.thinking.append(text)
                case .tool(let call, let result):
                    view.tools.append("\(call.id) \(call.kind)")
                    view.fileChanges.append(result?.fileChange)
                case .user, .notice, .commandOutput, .session: break
                }
            }
            return view
        }
    }

    @Test func liveAndHistoryGiveTheSameThread() async throws {
        try await Self.withRoot { root in
            try Self.write(try Self.fixture(), root: root)
            let history = Self.loaded(try await Self.engine(root).history(of: Self.sessionID, in: Self.fixtureFolder))
            let live = try Self.liveModel()
            #expect(live.turns.count == history.turns.count)
            let liveViews = Self.turnViews(live)
            let historyViews = Self.turnViews(history)
            #expect(liveViews.count == 5)
            #expect(liveViews == historyViews)
            #expect(historyViews.contains { $0.fileChanges.contains { $0 != nil } })
            #expect(historyViews.contains { !$0.thinking.isEmpty })
        }
    }

    private static func userText(of turn: TurnRecord?, in model: SessionModel) -> String? {
        guard let id = turn?.userMessageID else { return nil }
        return model.items.lazy
            .compactMap { if case let .user(message) = $0, message.id == id { message.text } else { nil } }.first
    }

    @Test func compactionNoticeSitsInTheCompactTurn() async throws {
        try await Self.withRoot { root in
            try Self.write(try Self.fixture(), root: root)
            let history = Self.loaded(try await Self.engine(root).history(of: Self.sessionID, in: Self.fixtureFolder))
            for model in [history, try Self.liveModel()] {
                let notices = model.items.filter { if case .notice(_, .compacted, _) = $0 { true } else { false } }
                #expect(notices.count == 1)
                let turn = notices.first.flatMap { model.turn(containingItem: $0.id) }
                #expect(Self.userText(of: turn, in: model) == "/compact")
                let command = model.items.firstIndex { if case .user(let message) = $0 { message.text == "/compact" } else { false } }
                let notice = notices.first.flatMap { found in model.items.firstIndex { $0.id == found.id } }
                #expect(command != nil && notice != nil && command! < notice!)
            }
        }
    }

    @Test func turnDurationsCountOnlyTheTurnsOwnLines() async throws {
        try await Self.withRoot { root in
            try Self.write(try Self.fixture(), root: root)
            let model = Self.loaded(try await Self.engine(root).history(of: Self.sessionID, in: Self.fixtureFolder))
            #expect(model.turns.map(\.durationMs) == [
                43_032 - 40_352,
                46_417 - 43_054,
                46_803 - 46_430,
                47_991 - 46_846,
                51_256 - 50_562,
                59_435 - 51_277,
                59_789 - 59_355,
            ])
        }
    }

    @Test func interruptionMarksTheTurnStopped() async throws {
        var lines = try Self.fixtureLines()
        var marker = try #require(try JSONSerialization.jsonObject(with: Data(lines[12].utf8)) as? [String: Any])
        marker["uuid"] = "9dc642cc-89ff-46cc-8603-fc43baf5bc38"
        marker.removeValue(forKey: "toolUseResult")
        marker["message"] = ["role": "user",
                             "content": [["type": "text", "text": "[Request interrupted by user for tool use]"]]]
        lines.insert(String(decoding: try JSONSerialization.data(withJSONObject: marker), as: UTF8.self), at: 13)
        try await Self.withRoot { root in
            try Self.write(lines.joined(separator: "\n") + "\n", root: root)
            let model = Self.loaded(try await Self.engine(root).history(of: Self.sessionID, in: Self.fixtureFolder))
            #expect(Self.userTexts(model).count == 6)
            #expect(model.turns.map(\.outcome) == [.completed, .interrupted, .completed, .completed, .completed,
                                                    .completed, .completed])
            #expect(model.items(of: model.turns[1]).contains {
                if case .notice(_, .interrupted, "Stopped") = $0 { true } else { false }
            })
        }
    }

    @Test func userLineWithTextBlocksIsAUserMessage() async throws {
        var lines = try Self.fixtureLines()
        var first = try #require(try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any])
        first["message"] = ["role": "user", "content": [["type": "text", "text": Self.firstRequest]]]
        lines[0] = String(decoding: try JSONSerialization.data(withJSONObject: first), as: UTF8.self)
        var interrupt = first
        interrupt["uuid"] = UUID().uuidString.lowercased()
        interrupt["message"] = ["role": "user", "content": [["type": "text", "text": "[Request interrupted by user]"]]]
        lines.insert(String(decoding: try JSONSerialization.data(withJSONObject: interrupt), as: UTF8.self), at: 5)
        try await Self.withRoot { root in
            try Self.write(lines.joined(separator: "\n") + "\n", root: root)
            let model = Self.loaded(try await Self.engine(root).history(of: Self.sessionID, in: Self.fixtureFolder))
            #expect(Self.userTexts(model).first == Self.firstRequest)
            #expect(Self.userTexts(model).count == 6)
            #expect(model.turns.count == 7)
        }
    }

    /// The CLI saves a message sent mid-turn as an attachment of the turn, next to notices of its own.
    @Test func aMessageSentDuringATurnShowsInIt() async throws {
        func attachment(_ fields: String) -> String {
            #"{"type":"attachment","uuid":"\#(UUID())","timestamp":"2026-12-24T02:48:28.286Z","attachment":{"type":"queued_command",\#(fields)}}"#
        }
        let sent = UUID()
        var lines = try Self.fixtureLines()
        let result = try #require(lines.firstIndex { $0.contains(#""tool_result""#) })
        lines.insert(contentsOf: [
            attachment(#""commandMode":"prompt","prompt":"how are you doing?","source_uuid":"\#(sent)""#),
            attachment(#""commandMode":"prompt","origin":{"kind":"human"},"prompt":[{"type":"text","text":"Look"},{"type":"image","source":{"type":"base64","media_type":"image/png","data":"iVBORw0KGgo="}}]"#),
            attachment(#""commandMode":"prompt","origin":{"kind":"peer"},"isMeta":true,"prompt":"<agent-message>hidden</agent-message>""#),
            attachment(#""commandMode":"prompt","origin":{"kind":"task-notification"},"prompt":"<relay>hidden</relay>""#),
            attachment(#""commandMode":"task-notification","prompt":"<task-notification>hidden</task-notification>""#),
        ], at: result + 1)
        try await Self.withRoot { root in
            try Self.write(try Self.fixture(), id: Self.otherID, root: root)
            try Self.write(lines.joined(separator: "\n") + "\n", root: root)
            let engine = Self.engine(root)
            let before = Self.loaded(try await engine.history(of: Self.otherID, in: Self.fixtureFolder))
            let model = Self.loaded(try await engine.history(of: Self.sessionID, in: Self.fixtureFolder))
            #expect(model.turns.map(\.itemIDs.count) == before.turns.map(\.itemIDs.count), "it starts no turn")
            let added = Self.userTexts(model).filter { !Self.userTexts(before).contains($0) }
            #expect(added == ["how are you doing?", "Look"])
            let messages = model.items.compactMap { if case .user(let message) = $0 { message } else { nil } }
            #expect(messages.contains { $0.id == sent && $0.sentAt != nil })
            #expect(messages.first { $0.text == "Look" }?.attachments.map(\.kind) == [.image])
        }
    }

    @Test func truncatedLastLineIsSkipped() async throws {
        let text = try Self.fixture()
        let lastLong = try #require(try Self.fixtureLines().last { $0.count > 200 })
        try await Self.withRoot { root in
            try Self.write(text, root: root)
            try Self.write(text + lastLong.prefix(lastLong.count / 2), id: Self.otherID, root: root)
            let engine = Self.engine(root)
            let whole = try await engine.history(of: Self.sessionID, in: Self.fixtureFolder)
            let cut = try await engine.history(of: Self.otherID, in: Self.fixtureFolder)
            #expect(!whole.isEmpty)
            #expect(cut == whole)
        }
    }

    /// The seconds `work` keeps its own thread busy: other work on the Mac can make it wait, but not count.
    private static func processorTime<Result>(_ work: () -> Result) -> (result: Result, seconds: Double) {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let result = work()
        return (result, Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9)
    }

    @Test(.timeLimit(.minutes(1)))
    func largeHistoryLoadsInBoundedTime() throws {
        let text = try Self.fixture()
        let copies = 20_000_000 / text.utf8.count + 1
        let data = Data(String(repeating: text, count: copies).utf8)
        let (entries, seconds) = Self.processorTime { ClaudeHistoryReader.entries(from: data) }
        #expect(seconds < 5, "\(seconds) s")
        #expect(entries.count > copies * 10)
    }

    @Test func unknownSessionThrows() async throws {
        try await Self.withRoot { root in
            try Self.write(try Self.fixture(), root: root)
            let engine = Self.engine(root)
            await #expect(throws: (any Error).self) { try await engine.history(of: Self.otherID, in: Self.fixtureFolder) }
            await #expect(throws: (any Error).self) { try await engine.history(of: "../x", in: Self.fixtureFolder) }
        }
    }

    // MARK: - Listing and titles

    @Test func linesAreReadAcrossChunks() async throws {
        let lines = ["", "a", String(repeating: "b", count: 40_000), "", "c", String(repeating: "d", count: 16_384), "e"]
        try await Self.withRoot { root in
            let file = root.appendingPathComponent("lines.jsonl")
            for (text, trailing) in [(lines.joined(separator: "\n") + "\n", true),
                                     (lines.joined(separator: "\n"), false)] {
                try Data(text.utf8).write(to: file)
                var read: [String] = []
                JSONLines.forEachLine(of: file, limit: 100) { read.append(String(decoding: $0, as: UTF8.self)); return true }
                #expect(read == lines, "trailing newline: \(trailing)")
                var limited: [String] = []
                JSONLines.forEachLine(of: file, limit: 4) { limited.append(String(decoding: $0, as: UTF8.self)); return true }
                #expect(limited == Array(lines.prefix(4)))
                var stopped = 0
                JSONLines.forEachLine(of: file, limit: 100) { _ in stopped += 1; return stopped < 2 }
                #expect(stopped == 2)
            }
        }
    }

    @Test func linesAreReadFromTheEndAcrossSteps() async throws {
        let lines = ["a", String(repeating: "b", count: 200_000), "", "c", String(repeating: "d", count: 65_536), "e"]
        let expected = lines.filter { !$0.isEmpty }.reversed()
        try await Self.withRoot { root in
            let file = root.appendingPathComponent("lines.jsonl")
            for text in [lines.joined(separator: "\n") + "\n", lines.joined(separator: "\n")] {
                try Data(text.utf8).write(to: file)
                var read: [String] = []
                JSONLines.forEachLineFromTheEnd(of: file) { read.append(String(decoding: $0, as: UTF8.self)); return true }
                #expect(read == Array(expected))
                var stopped = 0
                JSONLines.forEachLineFromTheEnd(of: file) { _ in stopped += 1; return stopped < 2 }
                #expect(stopped == 2)
            }
            try Data().write(to: file)
            JSONLines.forEachLineFromTheEnd(of: file) { _ in Issue.record("An empty file has no line"); return true }
        }
    }

    private static func listingTime(firstLineBytes: Int) async throws -> Double {
        var time = 0.0
        try await withRoot { root in
            let padding = String(repeating: "x", count: firstLineBytes)
            let big = #"{"type":"file-history-snapshot","snapshot":{"padding":"\#(padding)"}}"#
            try write(big + "\n" + (try fixture()), root: root)
            let (sessions, seconds) = processorTime {
                ClaudeHistoryReader.sessions(from: ClaudeProjectDirectory.sessionFiles(for: fixtureFolder, root: root),
                                             folder: fixtureFolder)
            }
            #expect(sessions.map(\.title) == ["Renamed by host"])
            time = seconds
        }
        return time
    }

    @Test(.timeLimit(.minutes(1)))
    func longFirstLineIsReadInLinearTime() async throws {
        let short = try await Self.listingTime(firstLineBytes: 1_000_000)
        let long = try await Self.listingTime(firstLineBytes: 16_000_000)
        #expect(long < short * 40, "\(long / short) times the time for 16 times the length")
    }

    @Test func titleOrder() async throws {
        let lines = try Self.fixtureLines()
        let untitled = lines.filter { !$0.contains(#""custom-title""#) }
        #expect(untitled.count == lines.count - 1)
        try await Self.withRoot { root in
            let engine = Self.engine(root)
            let file = try Self.write(lines.joined(separator: "\n") + "\n", root: root)
            #expect(try await engine.sessions(in: Self.fixtureFolder).map(\.title) == ["Renamed by host"])

            try Data((untitled.joined(separator: "\n") + "\n").utf8).write(to: file)
            #expect(try await engine.sessions(in: Self.fixtureFolder).map(\.title)
                == [String(Self.firstRequest.prefix(80))])

            let aiTitle = #"{"type":"ai-title","aiTitle":"Named by the CLI","sessionId":"\#(Self.sessionID)"}"#
            try Data((untitled.joined(separator: "\n") + "\n" + aiTitle + "\n").utf8).write(to: file)
            #expect(try await engine.sessions(in: Self.fixtureFolder).map(\.title) == ["Named by the CLI"])

            try Data((lines.joined(separator: "\n") + "\n" + aiTitle + "\n").utf8).write(to: file)
            #expect(try await engine.sessions(in: Self.fixtureFolder).map(\.title) == ["Renamed by host"])

            let bookkeeping = lines.filter { !$0.contains(#""type":"user""#) && !$0.contains(#""custom-title""#) }
            try Data((bookkeeping.joined(separator: "\n") + "\n").utf8).write(to: file)
            #expect(try await engine.sessions(in: Self.fixtureFolder).map(\.title) == ["New session"])
        }
    }

    @Test func onlyAGivenNameCountsAsATitle() async throws {
        let lines = try Self.fixtureLines()
        let untitled = lines.filter { !$0.contains(#""custom-title""#) && !$0.contains(#""ai-title""#) }
        let aiTitle = #"{"type":"ai-title","aiTitle":"Named by the CLI","sessionId":"\#(Self.sessionID)"}"#
        let blank = #"{"type":"ai-title","aiTitle":" ","sessionId":"\#(Self.sessionID)"}"#
        for (content, hasTitle) in [(lines, true), (untitled + [aiTitle], true), (untitled, false),
                                    (untitled + [blank], false)] {
            try await Self.withRoot { root in
                try Self.write(content.joined(separator: "\n") + "\n", root: root)
                let sessions = try await Self.engine(root).sessions(in: Self.fixtureFolder)
                #expect(sessions.map(\.hasTitle) == [hasTitle], "\(sessions)")
            }
        }
    }

    private static func messageLine(_ type: String, at timestamp: String, text: String, extra: String = "") -> String {
        #"{"type":"\#(type)","timestamp":"\#(timestamp)","cwd":"\#(fixtureCWD)","message":{"content":"\#(text)"}\#(extra)}"#
    }

    @Test func listingIsNewestFirstByLastMessageNotFileDate() async throws {
        let bookkeeping = [#"{"type":"mode"}"#, #"{"type":"cost-state"}"#]
        let older = [Self.messageLine("user", at: "2026-11-17T20:22:00.000Z", text: "hi"),
                     Self.messageLine("assistant", at: "2026-11-17T20:23:00.000Z", text: "hello")] + bookkeeping
        let newer = [Self.messageLine("user", at: "2026-12-22T15:28:00.000Z", text: "hi")]
        try await Self.withRoot { root in
            let touched = try Self.write(older.joined(separator: "\n") + "\n", root: root)
            let untouched = try Self.write(newer.joined(separator: "\n") + "\n", id: Self.otherID, root: root)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2_000_000)],
                                                  ofItemAtPath: touched.path)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)],
                                                  ofItemAtPath: untouched.path)
            try Data("x".utf8).write(to: touched.deletingLastPathComponent().appendingPathComponent("notes.jsonl"))
            let sessions = try await Self.engine(root).sessions(in: Self.fixtureFolder)
            #expect(sessions.map(\.id) == [Self.otherID, Self.sessionID])
            #expect(sessions.map(\.updatedAt) == [WireTimestamp.parse("2026-12-22T15:28:00.000Z"),
                                                  WireTimestamp.parse("2026-11-17T20:23:00.000Z")])
            #expect(sessions.allSatisfy { $0.engine == .claude && $0.folder == Self.fixtureFolder })
        }
    }

    @Test func onlyMessagesAndRepliesDateASession() async throws {
        let reply = Self.messageLine("assistant", at: "2026-12-05T14:40:00.000Z", text: "done")
        let later = "2026-12-19T01:09:00.000Z"
        let ignored = [
            Self.messageLine("user", at: later, text: "<command-name>/context</command-name>"),
            Self.messageLine("user", at: later, text: "<local-command-caveat>x", extra: #","isMeta":true"#),
            Self.messageLine("user", at: later, text: "<local-command-stdout>x</local-command-stdout>"),
            Self.messageLine("assistant", at: later, text: "from a subagent", extra: #","isSidechain":true"#),
            #"{"type":"assistant","timestamp":"\#(later)","message":{"model":"<synthetic>","content":[]}}"#,
            #"{"type":"system","subtype":"local_command","timestamp":"\#(later)","content":"x"}"#,
            #"{"type":"cost-state","padding":"\#(String(repeating: "x", count: 1_500_000))"}"#,
        ]
        try await Self.withRoot { root in
            try Self.write(([reply] + ignored).joined(separator: "\n") + "\n", root: root)
            let sessions = try await Self.engine(root).sessions(in: Self.fixtureFolder)
            #expect(sessions.map(\.updatedAt) == [WireTimestamp.parse("2026-12-05T14:40:00.000Z")])
        }
    }

    @Test func sessionOfOnlyCommandsHasItsLastCommandsDate() async throws {
        let lines = ["2026-10-31T10:00:00.000Z", "2026-10-31T11:00:00.000Z"].map {
            Self.messageLine("user", at: $0, text: "<command-name>/advisor</command-name>")
        }
        let help = #"{"type":"system","subtype":"local_command","timestamp":"2026-10-31T12:00:00.000Z","content":"/help"}"#
        let output = #"{"type":"system","subtype":"local_command","timestamp":"2026-10-31T13:00:00.000Z","content":"x"}"#
        try await Self.withRoot { root in
            try Self.write((lines + [help, output, #"{"type":"cost-state"}"#]).joined(separator: "\n") + "\n", root: root)
            #expect(try await Self.engine(root).sessions(in: Self.fixtureFolder).map(\.updatedAt)
                == [WireTimestamp.parse("2026-10-31T12:00:00.000Z")])
        }
    }

    @Test func sessionWithoutMessagesHasItsFileDate() async throws {
        try await Self.withRoot { root in
            let file = try Self.write(#"{"type":"mode","cwd":"\#(Self.fixtureCWD)"}"# + "\n", root: root)
            let date = Date(timeIntervalSince1970: 1_000_000)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
            #expect(try await Self.engine(root).sessions(in: Self.fixtureFolder).map(\.updatedAt) == [date])
        }
    }

    // MARK: - Folder to history directory

    @Test func directoryConfirmedByCwd() async throws {
        try await Self.withRoot { root in
            try Self.write(try Self.fixture(cwd: "/tmp/a b.c"), directory: "-tmp-a-b-c", root: root)
            try Self.write(try Self.fixture(cwd: "/tmp/a/b/c"), id: Self.otherID, directory: "-tmp-a-b-c.9f8e7d",
                           root: root)
            let engine = Self.engine(root)
            #expect(try await engine.sessions(in: URL(fileURLWithPath: "/tmp/a b.c")).map(\.id) == [Self.sessionID])
            #expect(try await engine.sessions(in: URL(fileURLWithPath: "/tmp/a/b/c")).map(\.id) == [Self.otherID])
            #expect(ClaudeProjectDirectory.directories(for: URL(fileURLWithPath: "/tmp/a b.c"), root: root)
                .map(\.lastPathComponent) == ["-tmp-a-b-c"])
        }
    }

    @Test func sharedDirectoryListsEachFolderItsOwnSessions() async throws {
        let noCWD = "1c1c1c1c-2222-4333-8444-555566667777"
        try await Self.withRoot { root in
            try Self.write(try Self.fixture(cwd: "/tmp/a b.c"), directory: "-tmp-a-b-c", root: root)
            let theirs = try Self.fixture(cwd: "/tmp/a/b/c").replacingOccurrences(of: "2026-12-19T", with: "2026-12-21T")
            try Self.write(theirs, id: Self.otherID, directory: "-tmp-a-b-c", root: root)
            let untraced = try Self.write(#"{"type":"custom-title","customTitle":"No cwd"}"# + "\n", id: noCWD,
                                          directory: "-tmp-a-b-c", root: root)
            let between = try #require(WireTimestamp.parse("2026-12-20T12:00:00.000Z"))
            try FileManager.default.setAttributes([.modificationDate: between], ofItemAtPath: untraced.path)
            let engine = Self.engine(root)
            let a = URL(fileURLWithPath: "/tmp/a b.c")
            let abc = URL(fileURLWithPath: "/tmp/a/b/c")
            #expect(try await engine.sessions(in: a).map(\.id) == [noCWD, Self.sessionID])
            #expect(try await engine.sessions(in: abc).map(\.id) == [Self.otherID, noCWD])
            let both = try await engine.sessions(in: [abc, a])
            #expect(both.map(\.id) == [Self.otherID, noCWD, noCWD, Self.sessionID])
            #expect(both.map(\.folder) == [abc, abc, a, a])
            await #expect(throws: (any Error).self) { try await engine.history(of: Self.otherID, in: a) }
            await #expect(throws: (any Error).self) { try await engine.deleteSession(Self.sessionID, in: abc) }
            #expect(!(try await engine.history(of: Self.otherID, in: abc)).isEmpty)
        }
    }

    @Test func suffixedDirectoryFound() async throws {
        try await Self.withRoot { root in
            try Self.write(try Self.fixture(cwd: "/tmp/x"), directory: "-tmp-x.1a2b", root: root)
            #expect(try await Self.engine(root).sessions(in: URL(fileURLWithPath: "/tmp/x")).map(\.id)
                == [Self.sessionID])
        }
    }

    @Test func directoryWithAnotherNameFoundByCwd() async throws {
        try await Self.withRoot { root in
            try Self.write(try Self.fixture(cwd: "/tmp/caf\u{e9}"), directory: "renamed-by-someone", root: root)
            try Self.write(try Self.fixture(cwd: "/tmp/other"), id: Self.otherID, directory: "-tmp-caf-", root: root)
            #expect(try await Self.engine(root).sessions(in: URL(fileURLWithPath: "/tmp/caf\u{e9}")).map(\.id)
                == [Self.sessionID])
        }
    }

    /// The CLI moves a session's file when the session changes folders; its first lines keep the folder it began in.
    private static func movedSession(from start: String, to end: String) throws -> String {
        try fixture(cwd: start) + #"{"type":"mode","cwd":"\#(end)"}"# + "\n"
    }

    @Test func sessionInAWorktreeStaysWithItsProject() async throws {
        let worktree = "/tmp/a/.claude/worktrees/w"
        let trashed = Mutex<[String]>([])
        try await Self.withRoot { root in
            try Self.write(try Self.fixture(cwd: "/tmp/a"), directory: "-tmp-a", root: root)
            try Self.write(try Self.movedSession(from: "/tmp/a", to: worktree), id: Self.otherID,
                           directory: "-tmp-a--claude-worktrees-w", root: root)
            let engine = Self.engine(root) { file in trashed.withLock { $0.append(file.lastPathComponent) } }
            let project = URL(fileURLWithPath: "/tmp/a")
            #expect(Set(try await engine.sessions(in: project).map(\.id)) == [Self.sessionID, Self.otherID])
            #expect(!(try await engine.history(of: Self.otherID, in: project)).isEmpty)
            #expect(Set(engine.historyDirectories(for: project).map(\.lastPathComponent))
                == ["-tmp-a", "-tmp-a--claude-worktrees-w"])
            try await engine.deleteSession(Self.otherID, in: project)
            #expect(trashed.withLock { $0 } == [Self.otherID + ".jsonl"])
        }
    }

    @Test func sessionMovedToAnotherProjectStaysWithItsFirst() async throws {
        let moved = "2d2d2d2d-2222-4333-8444-555566667777"
        let noCWD = "1c1c1c1c-2222-4333-8444-555566667777"
        try await Self.withRoot { root in
            try Self.write(try Self.fixture(cwd: "/tmp/a"), directory: "-tmp-a", root: root)
            try Self.write(try Self.fixture(cwd: "/tmp/b"), id: Self.otherID, directory: "-tmp-b", root: root)
            try Self.write(try Self.movedSession(from: "/tmp/a", to: "/tmp/b"), id: moved, directory: "-tmp-b",
                           root: root)
            try Self.write(#"{"type":"custom-title","customTitle":"No cwd"}"# + "\n", id: noCWD, directory: "-tmp-b",
                           root: root)
            let engine = Self.engine(root)
            #expect(Set(try await engine.sessions(in: URL(fileURLWithPath: "/tmp/a")).map(\.id))
                == [Self.sessionID, moved])
            #expect(Set(try await engine.sessions(in: URL(fileURLWithPath: "/tmp/b")).map(\.id))
                == [Self.otherID, noCWD])
        }
    }

    /// The moved session makes the first project watch the second one's directory too.
    @Test func firstSessionShowsWhereAnotherProjectsSessionMoved() async throws {
        try await Self.withRoot { root in
            let projects = root.appendingPathComponent("projects", isDirectory: true)
            try Self.write(try Self.fixture(cwd: "/tmp/a"), directory: "-tmp-a", root: projects)
            try Self.write(try Self.movedSession(from: "/tmp/a", to: "/tmp/b"), directory: "-tmp-b", root: projects)
            let workspace = Workspace(engines: [Self.engine(projects)],
                                      storage: root.appendingPathComponent("storage", isDirectory: true),
                                      sleep: { _ in try await Task.sleep(for: .milliseconds(50)) })
            _ = workspace.addProject(URL(fileURLWithPath: "/tmp/a"))
            let second = workspace.addProject(URL(fileURLWithPath: "/tmp/b"))
            workspace.startWatchingHistory(streamingEvents: false)
            await workspace.refresh()
            await workspace.historyDirectoriesResolved()

            let file = try Self.write(try Self.fixture(cwd: "/tmp/b"), id: Self.otherID, directory: "-tmp-b",
                                      root: projects)
            await workspace.historyChanged(paths: [HistoryWatcher.canonicalPath(file)])
            for refresh in workspace.pendingHistoryRefreshes { await refresh.value }
            #expect(workspace.sessions[second.id]?.map(\.ref.sessionID) == [Self.otherID])
            workspace.terminateAllNow()
        }
    }

    @Test func noHistoryListsNothing() async throws {
        try await Self.withRoot { root in
            try Self.write(try Self.fixture(), root: root)
            let engine = Self.engine(root)
            #expect(try await engine.sessions(in: URL(fileURLWithPath: "/tmp/never-used-\(UUID().uuidString)")).isEmpty)
            let missingRoot = Self.engine(root.appendingPathComponent("missing", isDirectory: true))
            #expect(try await missingRoot.sessions(in: Self.fixtureFolder).isEmpty)
        }
    }

    @Test func candidateNameReplacesEveryOtherCharacter() {
        #expect(ClaudeProjectDirectory.candidateName(for: URL(fileURLWithPath: "/Users/me/a b.c_d"))
            == "-Users-me-a-b-c-d")
        #expect(ClaudeProjectDirectory.candidateName(for: URL(fileURLWithPath: "/tmp/caf\u{e9}/\u{1F600}"))
            == "-tmp-caf----")
    }

    /// The CLI records the real path of Shuttle's own folder, whatever led to it.
    @Test func noFolderSessionsAreFoundThroughALink() async throws {
        try await Self.withRoot { root in
            let storage = root.appendingPathComponent("Application Support", isDirectory: true)
            let folder = storage.appendingPathComponent("No Folder", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let link = root.appendingPathComponent("link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: storage)
            let resolved = try #require(realpath(folder.path, nil))
            defer { free(resolved) }
            let cwd = String(cString: resolved)
            let directory = String(cwd.map { $0.isLetter || $0.isNumber ? $0 : "-" })
            let projects = root.appendingPathComponent("projects", isDirectory: true)
            try Self.write(try Self.fixture(cwd: cwd), directory: directory, root: projects)

            for storage in [storage, link] {
                let workspace = Workspace(engines: [Self.engine(projects)], storage: storage)
                await workspace.refresh()
                #expect(workspace.sessions[Project.noFolderID]?.map(\.ref.sessionID) == [Self.sessionID])
            }
        }
    }

    // MARK: - Delete

    @Test func failedFolderTrashKeepsTheSessionWhole() async throws {
        struct TrashFailed: Error {}
        try await Self.withRoot { root in
            let file = try Self.write(try Self.fixture(), root: root)
            let folder = file.deletingPathExtension()
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("subagents"),
                                                    withIntermediateDirectories: true)
            let engine = Self.engine(root) { url in
                if url.pathExtension != "jsonl" { throw TrashFailed() }
                Issue.record("the session file was trashed before its folder")
            }
            await #expect(throws: TrashFailed.self) { try await engine.deleteSession(Self.sessionID, in: Self.fixtureFolder) }
            #expect(FileManager.default.fileExists(atPath: file.path))
            #expect(FileManager.default.fileExists(atPath: folder.path))
            #expect(try await engine.sessions(in: Self.fixtureFolder).map(\.id) == [Self.sessionID])
        }
    }

    @Test func deleteTrashesOnlyThatSession() async throws {
        try await Self.withRoot { root in
            let trashed = root.appendingPathComponent("Trash", isDirectory: true)
            try FileManager.default.createDirectory(at: trashed, withIntermediateDirectories: true)
            let projects = root.appendingPathComponent("projects", isDirectory: true)
            let file = try Self.write(try Self.fixture(), root: projects)
            try Self.write(try Self.fixture(), id: Self.otherID, root: projects)
            let directory = file.deletingLastPathComponent()
            let subagents = directory.appendingPathComponent(Self.sessionID + "/subagents", isDirectory: true)
            try FileManager.default.createDirectory(at: subagents, withIntermediateDirectories: true)
            try Data("{}\n".utf8).write(to: subagents.appendingPathComponent("agent-1.jsonl"))
            try FileManager.default.createDirectory(at: directory.appendingPathComponent(Self.otherID),
                                                    withIntermediateDirectories: true)
            try Data("keep".utf8).write(to: directory.appendingPathComponent("notes.txt"))

            let engine = Self.engine(projects) { url in
                try FileManager.default.moveItem(at: url, to: trashed.appendingPathComponent(url.lastPathComponent))
            }
            #expect(try await engine.sessions(in: Self.fixtureFolder).count == 2)
            await #expect(throws: (any Error).self) { try await engine.deleteSession("notes", in: Self.fixtureFolder) }
            await #expect(throws: (any Error).self) {
                try await engine.deleteSession(UUID().uuidString.lowercased(), in: Self.fixtureFolder)
            }
            try await engine.deleteSession(Self.sessionID, in: Self.fixtureFolder)

            let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
            #expect(remaining == [Self.otherID, Self.otherID + ".jsonl", "notes.txt"].sorted())
            #expect(try FileManager.default.contentsOfDirectory(atPath: trashed.path).sorted()
                == [Self.sessionID, Self.sessionID + ".jsonl"])
            #expect(try await engine.sessions(in: Self.fixtureFolder).map(\.id) == [Self.otherID])
        }
    }

    @Test func onlyASessionsOwnFileCanChangeTheList() async throws {
        try await Self.withRoot { root in
            let engine = ClaudeEngine(projectsRoot: root, tasksRoot: root.appending(path: "tasks"))
            let base = HistoryWatcher.canonicalPath(root)
            #expect(engine.canChangeSessions("\(base)/-tmp-a"))
            #expect(engine.canChangeSessions("\(base)/-tmp-a/\(Self.sessionID).jsonl"))
            #expect(!engine.canChangeSessions("\(base)/-tmp-a/\(Self.sessionID)/subagents/agent-1.jsonl"))
            #expect(engine.canChangeSessions("/somewhere/else/a/b/c"))
        }
    }
}
