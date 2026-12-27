import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@Suite struct ClaudeForkAndEditTests {
    private static let first = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    private static let second = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    private static let third = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!

    // MARK: - Where a copy ends

    private static func line(_ type: String, _ uuid: String, after parent: String?, _ more: [String: Any] = [:])
        -> [String: Any] {
        ["type": type, "uuid": uuid, "parentUuid": parent ?? NSNull()].merging(more) { $1 }
    }

    private static func file(_ lines: [[String: Any]]) throws -> Data {
        try lines.reduce(into: Data()) { file, line in
            file += try JSONSerialization.data(withJSONObject: line) + Data("\n".utf8)
        }
    }

    private static func id(_ message: UUID) -> String { message.uuidString.lowercased() }

    /// As recorded with Claude Code 2.1.358: what a hook adds comes before the first message, notes after each reply.
    private static var session: [[String: Any]] { [
        line("attachment", "hook", after: nil), line("user", id(first), after: "hook"),
        line("attachment", "date", after: id(first)), line("assistant", "reply-1", after: "date"),
        line("attachment", "snapshot", after: "reply-1"), line("user", id(second), after: "snapshot"),
        line("assistant", "call", after: id(second)), line("user", "stopped", after: "call"),
        line("user", id(third), after: "stopped"),
    ] }

    @Test func aCopyEndsWithTheLastThingSaidBeforeTheMessage() throws {
        let file = try Self.file(Self.session)
        #expect(ClaudeCutPoint.find(before: Self.second, in: file) == .after("reply-1"))
        #expect(ClaudeCutPoint.find(before: Self.third, in: file) == .after("stopped"))
    }

    @Test func nothingWasSaidBeforeTheFirstMessage() throws {
        #expect(ClaudeCutPoint.find(before: Self.first, in: try Self.file(Self.session)) == .start)
    }

    @Test func aMessageTheFileDoesNotHoldIsUnknown() throws {
        #expect(ClaudeCutPoint.find(before: UUID(), in: try Self.file(Self.session)) == .unknown)
    }

    @Test func aCompactionIsNoStart() throws {
        let file = try Self.file([
            Self.line("assistant", "reply", after: nil),
            Self.line("system", "boundary", after: nil, ["logicalParentUuid": "reply"]),
            Self.line("user", Self.id(Self.second), after: "boundary"),
        ])
        #expect(ClaudeCutPoint.find(before: Self.second, in: file) == .after("reply"))
    }

    /// As recorded: after a reopen Claude counts a command and the note above it, which Shuttle doesn't list.
    @Test func theLinesOfACommandAreSteps() throws {
        let note = UUID(), command = UUID()
        func user(_ id: UUID, _ content: Any) -> [String: Any] {
            Self.line("user", Self.id(id), after: "x", ["message": ["role": "user", "content": content]])
        }
        let file = try Self.file([
            user(Self.first, "one"), user(Self.second, "two"), Self.line("assistant", "reply", after: "x"),
            user(UUID(), [["type": "tool_result", "tool_use_id": "t", "content": "ok"]]),
            user(note, "<local-command-caveat>Note</local-command-caveat>"),
            user(command, "<command-name>/context</command-name>"), user(Self.third, "three"),
        ])
        #expect(ClaudeCutPoint.userLines(after: Self.second, in: file) == [Self.third, command, note])
    }

    @Test func aCopyWithAnEndNamesItsLastLine() {
        let request = SessionRequest(folder: URL(fileURLWithPath: "/p"), copiedSessionID: "old")
        let arguments = ClaudeArguments.build(request, newSessionID: "new", copyEndsAt: "line", extra: [])
        #expect(arguments.joined(separator: " ")
            .contains("--resume old --fork-session --resume-session-at line --session-id new"))
        let fresh = SessionRequest(folder: URL(fileURLWithPath: "/p"))
        #expect(!ClaudeArguments.build(fresh, newSessionID: "new", copyEndsAt: "line", extra: [])
            .contains("--resume-session-at"))
    }

    // MARK: - Going back

    private static let done = #"{"rewound":true}"#
    private static let busy = #"{"rewound":false,"error":"turn running","reason":"turn_running"}"#
    private static let stale = #"{"rewound":false,"error":"stale target","reason":"stale_target"}"#

    /// The result, and the messages Claude was asked to go back to, in order.
    private static func goBack(before message: UUID, past later: [UUID], answers: [String]) async throws
        -> (result: WentBack, asked: [String]) {
        let script = try #require(Bundle.module.url(forResource: "fake-claude-control", withExtension: "sh",
                                                    subdirectory: "Fixtures"))
        var found: (WentBack, [String])?
        try await withTempFolder { folder in
            var environment = ProcessInfo.processInfo.environment
            environment["FAKE_CONTROL"] = "ok"
            environment["FAKE_REPLIES"] = folder.path
            environment["FAKE_STDIN_LOG"] = folder.appendingPathComponent("stdin").path
            try Data((answers.joined(separator: "\n") + "\n").utf8)
                .write(to: folder.appendingPathComponent("rewind_conversation"))
            let session = try ClaudeLiveSession(executable: script, arguments: [], environment: environment,
                                                folder: folder, closeGrace: .seconds(2), killGrace: .seconds(2))
            let result = await Task { try await session.goBack(before: message, past: later) }.result
            await session.close()
            let written = try String(contentsOf: folder.appendingPathComponent("stdin"), encoding: .utf8)
            let asked = written.matches(of: /"target_message_uuid":"([^"]+)"/).map { String($0.1) }
            found = (try result.get(), asked)
        }
        return try #require(found)
    }

    @Test(.timeLimit(.minutes(1)))
    func theLatestMessageTakesOneStep() async throws {
        let (result, asked) = try await Self.goBack(before: Self.third, past: [], answers: [Self.done])
        #expect(result == WentBack(reached: Self.third))
        #expect(asked == [Self.id(Self.third)])
    }

    @Test(.timeLimit(.minutes(1)))
    func anEarlierMessageIsReachedStepByStep() async throws {
        let (result, asked) = try await Self.goBack(before: Self.first, past: [Self.third, Self.second],
                                                    answers: [Self.stale, Self.done, Self.done, Self.done])
        #expect(result == WentBack(reached: Self.first))
        #expect(asked == [Self.first, Self.third, Self.second, Self.first].map(Self.id))
    }

    @Test(.timeLimit(.minutes(1)))
    func aStepClaudeDoesNotCountIsPassed() async throws {
        let (result, _) = try await Self.goBack(before: Self.first, past: [Self.third, Self.second],
                                                answers: [Self.stale, Self.stale, Self.done, Self.done])
        #expect(result == WentBack(reached: Self.first))
    }

    @Test(.timeLimit(.minutes(1)))
    func aReplyThatHasJustEndedIsWaitedFor() async throws {
        let (result, asked) = try await Self.goBack(before: Self.third, past: [], answers: [Self.busy, Self.done])
        #expect(result == WentBack(reached: Self.third) && asked.count == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func aStopHalfWaySaysHowFarItGot() async throws {
        let (result, _) = try await Self.goBack(before: Self.first, past: [Self.third, Self.second],
                                                answers: [Self.stale, Self.done, Self.stale, Self.stale])
        #expect(result.reached == Self.third)
        #expect(result.problem != nil)
    }

    /// Nothing may be lost for a message that can't be reached.
    @Test(.timeLimit(.minutes(1)))
    func aMessageClaudeNoLongerHasIsRefusedBeforeAnyStep() async throws {
        let gone = #"{"rewound":false,"error":"target not found","reason":"target_not_found"}"#
        let (result, asked) = try await Self.goBack(before: Self.first, past: [Self.third, Self.second],
                                                    answers: [gone, Self.done])
        #expect(result.reached == nil && result.problem?.contains("fork") == true)
        #expect(asked == [Self.id(Self.first)])
    }
}
