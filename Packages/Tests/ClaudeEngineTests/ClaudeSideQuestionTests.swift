import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@Suite struct ClaudeSideQuestionTests {
    @Test func theRequestCarriesTheEarlierAnswers() throws {
        let decode = { (line: Data) in try JSONDecoder().decode(JSONValue.self, from: line) }
        #expect(try decode(ClaudeSideQuestion.requestLine(id: "a", question: "Why?", earlier: []))
            == ["type": "control_request", "request_id": "a",
                "request": ["subtype": "side_question", "question": "Why?"]])
        let line = try ClaudeSideQuestion.requestLine(id: "b", question: "And?",
                                                      earlier: [SideExchange(question: "Why?", answer: "So.")])
        #expect(line.filter { $0 == 0x0A }.count == 1 && line.last == 0x0A)
        #expect(try decode(line)["request"]?["history"] == [["question": "Why?", "response": "So."]])
        #expect(try decode(ClaudeSideQuestion.cancelLine(id: "b"))
            == ["type": "control_cancel_request", "request_id": "b"])
    }

    @Test func onlyAnAnswerCounts() throws {
        #expect(try ClaudeSideQuestion.answer(from: ["response": " Yes.\n", "synthetic": false]) == "Yes.")
        #expect(throws: SideQuestionRefused("(No answer)")) {
            try ClaudeSideQuestion.answer(from: ["response": "(No answer)", "synthetic": true])
        }
        for payload in [nil, [:], ["response": nil]] as [JSONValue?] {
            #expect(throws: SideQuestionRefused.self) { try ClaudeSideQuestion.answer(from: payload) }
        }
    }

    private static func withSession(silent: Bool, _ body: (ClaudeLiveSession, URL) async throws -> Void) async throws {
        let script = try #require(Bundle.module.url(forResource: "fake-claude-control", withExtension: "sh",
                                                    subdirectory: "Fixtures"))
        try await withTempFolder { folder in
            var environment = ProcessInfo.processInfo.environment
            environment["FAKE_CONTROL"] = "ok"
            environment["FAKE_REPLIES"] = folder.path
            environment["FAKE_STDIN_LOG"] = folder.appendingPathComponent("stdin").path
            if silent { environment["FAKE_SILENT"] = "side_question" }
            try Data(#"{"response":"Yes.","synthetic":false}"#.utf8 + [0x0A])
                .write(to: folder.appendingPathComponent("side_question"))
            let session = try ClaudeLiveSession(executable: script, arguments: [], environment: environment,
                                                folder: folder, closeGrace: .seconds(2), killGrace: .seconds(2))
            let log = EventLog(session.events)
            let result: Result<Void, any Error>
            do { result = .success(try await body(session, folder)) } catch { result = .failure(error) }
            #expect(log.events.isEmpty)
            await session.close()
            try result.get()
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func theSessionAsksAndReportsNothing() async throws {
        try await Self.withSession(silent: false) { session, _ in
            let answer = try await session.askSideQuestion("Ready?", after: [])
            #expect(answer == "Yes.")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingTellsClaude() async throws {
        try await Self.withSession(silent: true) { session, folder in
            let asking = Task { try await session.askSideQuestion("Ready?", after: []) }
            let log = folder.appendingPathComponent("stdin")
            let sent = { (text: String) in ((try? String(contentsOf: log, encoding: .utf8)) ?? "").contains(text) }
            let deadline = ContinuousClock.now + .seconds(10)
            while !sent("side_question"), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            asking.cancel()
            await #expect(throws: CancellationError.self) { try await asking.value }
            while !sent("control_cancel_request"), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(sent("control_cancel_request"))
        }
    }

    @Test func aCopyIsResumedAsAForkUnderItsOwnID() {
        let request = SessionRequest(folder: URL(fileURLWithPath: "/p"), copiedSessionID: "old")
        let arguments = ClaudeArguments.build(request, newSessionID: "new", extra: []).joined(separator: " ")
        #expect(arguments.contains("--resume old --fork-session --session-id new"))
        let resumed = SessionRequest(folder: URL(fileURLWithPath: "/p"), resumeSessionID: "own", copiedSessionID: "old")
        let again = ClaudeArguments.build(resumed, newSessionID: nil, extra: []).joined(separator: " ")
        #expect(again.contains("--resume own") && !again.contains("--fork-session"))
    }
}
