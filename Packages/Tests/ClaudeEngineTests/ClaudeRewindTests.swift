import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

// See docs/notes/implementation-notes.md#rewound-messages
@MainActor
@Suite struct ClaudeRewindTests {
    private static func entries(_ fixture: String) throws -> [HistoryEntry] {
        let url = try #require(Bundle.module.url(forResource: fixture, withExtension: "jsonl", subdirectory: "Fixtures"))
        return ClaudeHistoryReader.entries(from: try Data(contentsOf: url))
    }

    private static func entries(_ lines: [[String: Any]]) throws -> [HistoryEntry] {
        ClaudeHistoryReader.entries(from: try PeerLines.data(lines))
    }

    private static func sent(_ entries: [HistoryEntry]) -> [String] {
        entries.compactMap { if case .userMessage(let message) = $0 { message.text } else { nil } }
    }

    private static func replies(_ entries: [HistoryEntry]) -> [String] {
        entries.compactMap { if case .event(.assistantText(_, let text)) = $0 { text } else { nil } }
    }

    private static func results(_ entries: [HistoryEntry]) -> [ToolResult] {
        entries.compactMap { if case .event(.toolResult(let result)) = $0 { result } else { nil } }
    }

    private static func compactions(_ entries: [HistoryEntry]) -> Int {
        entries.filter { $0 == .event(.compacted) }.count
    }

    private static func loaded(_ entries: [HistoryEntry]) -> SessionModel {
        let model = SessionModel(now: { Date(timeIntervalSince1970: 0) })
        model.loadHistory(entries)
        return model
    }

    // MARK: - Recorded with Claude Code 2.1.358

    @Test func messagesRemovedByARewindAreNotShown() throws {
        let entries = try Self.entries("claude-rewind")
        #expect(Self.sent(entries) == ["Reply with only the word: alpha", "Reply with only the word: delta"])
        #expect(Self.replies(entries) == ["alpha", "delta"])
    }

    @Test func aRewindToTheFirstMessageLeavesOnlyWhatCameAfterIt() throws {
        let entries = try Self.entries("claude-rewind-to-first")
        #expect(Self.sent(entries) == ["Reply with only the word: delta"])
        #expect(Self.replies(entries) == ["delta"])
    }

    @Test func aRewindWithNoMessageAfterItCounts() throws {
        let entries = try Self.entries("claude-rewind-then-exit")
        #expect(Self.sent(entries) == ["Reply with only the word: alpha", "/exit"])
        #expect(Self.replies(entries) == ["alpha"])
    }

    @Test func aRewindFollowedByALocalCommandCounts() throws {
        let entries = try Self.entries("claude-rewind-then-context")
        #expect(Self.sent(entries) == ["Reply with only the word: alpha", "Reply with only the word: delta"])
        #expect(Self.replies(entries) == ["alpha", "delta"])
    }

    @Test func changedFilesAndStatsCoverOnlyTheRepliesShown() throws {
        let entries = try Self.entries("claude-rewind-edit")
        #expect(Self.results(entries).compactMap(\.fileChange).count == 1)
        let model = Self.loaded(entries)
        #expect(model.turns.count == 2)
        #expect(model.stats.inputTokens == 6)
        #expect(model.stats.outputTokens == 140)
        #expect(model.stats.cacheCreationTokens == 35_635)
        #expect(model.stats.cacheReadTokens == 60_856)
        #expect(model.stats.linesRemoved == 0)
    }

    @Test func aRewindBeforeClosingCounts() throws {
        let entries = try Self.entries("claude-rewind-then-close")
        #expect(Self.sent(entries) == ["Reply with only the word: alpha"])
        #expect(Self.replies(entries) == ["alpha"])
    }

    @Test func goingBackBehindACompactionRemovesIt() throws {
        let entries = try Self.entries("claude-rewind-before-compaction")
        #expect(Self.sent(entries) == ["alpha", "bravo", "delta"].map { "Reply with only the word: " + $0 })
        #expect(Self.replies(entries) == ["alpha", "bravo", "delta"])
        #expect(Self.compactions(entries) == 0)
    }

    /// Another CLI went back while this one ran a command; Claude knows the late reply and not the newer message.
    @Test func aBranchThatIsStillAnsweredIsNotRemoved() throws {
        let entries = try Self.entries("claude-rewind-while-running")
        #expect(Self.sent(entries).count == 3)
        #expect(Self.replies(entries) == ["alpha", "delta", "late"])
        #expect(Self.results(entries).count == 1)
    }

    // MARK: - Made-up lines

    private static func user(_ uuid: String, after parent: String?, _ text: String) -> [String: Any] {
        PeerLines.user(text, uuid: uuid, ["parentUuid": parent ?? NSNull()])
    }

    private static func reply(_ uuid: String, after parent: String, _ text: String) -> [String: Any] {
        assistant(uuid, after: parent, [["type": "text", "text": text]])
    }

    private static func call(_ uuid: String, after parent: String) -> [String: Any] {
        assistant(uuid, after: parent, [["type": "tool_use", "id": "tool-" + uuid, "name": "Bash",
                                         "input": ["command": "true"]]])
    }

    private static func assistant(_ uuid: String, after parent: String, _ content: [[String: Any]]) -> [String: Any] {
        ["type": "assistant", "uuid": uuid, "parentUuid": parent, "timestamp": PeerLines.time,
         "message": ["id": "msg-" + uuid, "role": "assistant", "model": "claude-haiku-5-5", "content": content]]
    }

    private static func result(_ uuid: String, of call: String) -> [String: Any] {
        ["type": "user", "uuid": uuid, "parentUuid": call, "timestamp": PeerLines.time,
         "message": ["role": "user",
                     "content": [["type": "tool_result", "tool_use_id": "tool-" + call, "content": "ok"]]]]
    }

    private static func boundary(_ uuid: String, after logicalParent: String) -> [String: Any] {
        ["type": "system", "subtype": "compact_boundary", "uuid": uuid, "parentUuid": NSNull(),
         "logicalParentUuid": logicalParent, "timestamp": PeerLines.time, "content": "Conversation compacted"]
    }

    private static func summary(_ uuid: String, after parent: String) -> [String: Any] {
        user(uuid, after: parent, "This session is being continued").merging(["isCompactSummary": true]) { $1 }
    }

    @Test func rewindingAgainRemovesBothAttempts() throws {
        let entries = try Self.entries([
            Self.user("u1", after: nil, "one"), Self.reply("a1", after: "u1", "first"),
            Self.user("u2", after: "a1", "two"), Self.reply("a2", after: "u2", "second"),
            Self.user("u3", after: "a1", "three"), Self.reply("a3", after: "u3", "third"),
            Self.user("u4", after: "a1", "four"), Self.reply("a4", after: "u4", "fourth"),
        ])
        #expect(Self.sent(entries) == ["one", "four"])
        #expect(Self.replies(entries) == ["first", "fourth"])
    }

    @Test func aCompactionInTheRemovedPartGoesWithIt() throws {
        let entries = try Self.entries([
            Self.user("u1", after: nil, "one"), Self.reply("a1", after: "u1", "first"),
            Self.user("u2", after: "a1", "two"), Self.reply("a2", after: "u2", "second"),
            Self.boundary("b", after: "a2"), Self.summary("s", after: "b"),
            Self.user("u3", after: "s", "three"), Self.reply("a3", after: "u3", "third"),
            Self.user("u4", after: "a1", "four"), Self.reply("a4", after: "u4", "fourth"),
        ])
        #expect(Self.sent(entries) == ["one", "four"])
        #expect(Self.compactions(entries) == 0)
    }

    @Test func whatIsSavedLateInARemovedPartStaysRemoved() throws {
        let entries = try Self.entries([
            Self.user("u1", after: nil, "one"), Self.reply("a1", after: "u1", "first"),
            Self.user("u2", after: "a1", "two"), Self.call("t2", after: "u2"),
            Self.user("u3", after: "a1", "three"), Self.result("r2", of: "t2"), Self.reply("a3", after: "u3", "third"),
        ])
        #expect(Self.sent(entries) == ["one", "three"])
        #expect(Self.results(entries).isEmpty)
    }

    /// The boundary and the `/compact` line both follow the last line before them.
    @Test func compactingIsNoRewind() throws {
        let entries = try Self.entries([
            Self.user("u1", after: nil, "one"), Self.reply("a1", after: "u1", "first"),
            Self.boundary("b", after: "a1"), Self.summary("s", after: "b"),
            Self.user("m", after: "a1", "<local-command-caveat>x</local-command-caveat>")
                .merging(["isMeta": true]) { $1 },
            Self.user("c", after: "m", "<command-name>/compact</command-name>"),
            Self.user("u2", after: "c", "two"), Self.reply("a2", after: "u2", "second"),
        ])
        #expect(Self.sent(entries) == ["one", "/compact", "two"])
        #expect(Self.compactions(entries) == 1)
    }

    @Test func toolCallsMadeTogetherKeepTheirResults() throws {
        let entries = try Self.entries([
            Self.user("u1", after: nil, "one"), Self.call("t1", after: "u1"), Self.call("t2", after: "t1"),
            Self.result("r1", of: "t1"), Self.result("r2", of: "t2"), Self.reply("a1", after: "r2", "done"),
            Self.user("u2", after: "a1", "two"),
        ])
        #expect(Self.sent(entries) == ["one", "two"])
        #expect(Self.results(entries).count == 2)
    }

    /// Two CLIs ran the session at once: the second took the call for lost while the first still answered it.
    @Test func aMessageBesideALateResultStays() throws {
        let entries = try Self.entries([
            Self.user("u1", after: nil, "one"), Self.call("t1", after: "u1"),
            Self.result("r1", of: "t1"), Self.user("u2", after: "r1", "two"), Self.reply("a2", after: "u2", "second"),
            Self.result("r1b", of: "t1"), Self.reply("a1", after: "r1b", "first"),
            Self.user("u3", after: "a1", "three"),
        ])
        #expect(Self.sent(entries) == ["one", "two", "three"])
        #expect(Self.replies(entries) == ["second", "first"])
    }

    @Test func anInterruptionBesideAnErrorIsNoRewind() throws {
        let error: [String: Any] = ["type": "system", "subtype": "api_error", "uuid": "e", "parentUuid": "u1",
                                    "timestamp": PeerLines.time]
        let entries = try Self.entries([
            Self.user("u1", after: nil, "one"), error, Self.user("u2", after: "e", "two"),
            Self.user("i", after: "u1", "[Request interrupted by user]"), Self.user("u3", after: "i", "three"),
        ])
        #expect(Self.sent(entries) == ["one", "two", "three"])
    }

    // MARK: - Title

    private static func title(_ lines: [[String: Any]]) throws -> String {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-rewind-\(UUID()).jsonl")
        try PeerLines.data(lines).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        return ClaudeHistoryReader.title(of: file).text
    }

    @Test(arguments: [nil, "hook"])
    func theTitleIsTheFirstMessageStillThere(parent: String?) throws {
        let start: [[String: Any]] = [
            ["type": "attachment", "uuid": "hook", "parentUuid": NSNull(), "attachment": ["type": "hook_success"]],
            Self.user("u1", after: parent, "one"), Self.reply("a1", after: "u1", "first"),
            Self.user("u2", after: "a1", "two"),
        ]
        #expect(try Self.title(start) == "one")
        #expect(try Self.title(start + [Self.user("u3", after: parent, "three")]) == "three")
    }
}
