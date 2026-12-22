import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@Suite struct ClaudeTitleTests {
    @Test func theRequestCarriesTheMessage() throws {
        let line = try ClaudeTitle.requestLine(id: "shuttle-3", message: "Fix the\n\"login\" page")
        #expect(line.last == 0x0A && line.filter { $0 == 0x0A }.count == 1)
        let sent = try JSONDecoder().decode(JSONValue.self, from: line)
        #expect(sent == ["type": "control_request", "request_id": "shuttle-3", "request": [
            "subtype": "generate_session_title", "description": "Fix the\n\"login\" page", "persist": true,
        ]])
    }

    @Test func anAnswerWithoutATitleGivesNone() {
        #expect(ClaudeTitle.title(from: ["title": "Fix the login page"]) == "Fix the login page")
        #expect(ClaudeTitle.title(from: ["title": " Fix the login page\n"]) == "Fix the login page")
        #expect(ClaudeTitle.title(from: ["title": nil]) == nil)
        #expect(ClaudeTitle.title(from: ["title": " \n"]) == nil)
        #expect(ClaudeTitle.title(from: [:]) == nil)
        #expect(ClaudeTitle.title(from: nil) == nil)
    }

    /// A session on `fake-claude-control.sh`; `reply` is what it answers to the title request.
    private static func makeTitle(_ control: String, reply: String? = nil) async throws
        -> (title: Result<String?, any Error>, events: [EngineEvent]) {
        let script = try #require(Bundle.module.url(forResource: "fake-claude-control", withExtension: "sh",
                                                    subdirectory: "Fixtures"))
        var answer: (Result<String?, any Error>, [EngineEvent])?
        try await withTempFolder { folder in
            var environment = ProcessInfo.processInfo.environment
            environment["FAKE_CONTROL"] = control
            if let reply {
                environment["FAKE_REPLIES"] = folder.path
                try Data((reply + "\n").utf8).write(to: folder.appendingPathComponent("generate_session_title"))
            }
            let session = try ClaudeLiveSession(executable: script, arguments: [], environment: environment,
                                                folder: folder, closeGrace: .seconds(2), killGrace: .seconds(2))
            let log = EventLog(session.events)
            let live: any LiveSession = session
            let title: Result<String?, any Error>
            do {
                title = .success(try await live.makeTitle(for: "Fix the login page"))
            } catch {
                title = .failure(error)
            }
            let events = log.events
            await session.close()
            answer = (title, events)
        }
        let (title, events) = try #require(answer)
        return (title, events)
    }

    @Test(.timeLimit(.minutes(1)))
    func theSessionAsksClaudeAndReportsNothing() async throws {
        let named = try await Self.makeTitle("ok", reply: #"{"title":"Login page fix"}"#)
        #expect(try named.title.get() == "Login page fix")
        #expect(named.events.isEmpty)
        #expect(try await Self.makeTitle("ok", reply: #"{"title":null}"#).title.get() == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusalIsThrownAndReportsNothing() async throws {
        let refused = try await Self.makeTitle("error")
        #expect(throws: ClaudeEngineError.self) { try refused.title.get() }
        #expect(refused.events.isEmpty)
    }
}
