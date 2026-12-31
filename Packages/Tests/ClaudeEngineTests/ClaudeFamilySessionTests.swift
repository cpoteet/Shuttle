import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

/// Shuttle's tools over a process that asks for them as the CLI does.
@Suite struct ClaudeFamilySessionTests {
    /// Logs its input, and prints `lines.ndjson` once it is initialized. It never answers a request of Shuttle's.
    private static let script = """
        #!/bin/sh
        printf '%s' "$CLAUDE_CODE_SDK_MCP_TOOL_IDLE_TIMEOUT" > idle.log
        while IFS= read -r line; do
            printf '%s\\n' "$line" >> stdin.log
            case "$line" in *'"subtype":"initialize"'*) cat lines.ndjson ;; esac
        done
        """

    private static func message(_ requestID: String, _ message: String) -> String {
        #"{"type":"control_request","request_id":"\#(requestID)","request":{"subtype":"mcp_message","server_name":"shuttle","message":\#(message)}}"#
    }

    private static let handshake = message("hello", #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#)
    private static let start = message("start", #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"start_session","arguments":{"title":"T","prompt":"P","asked_by_user":true},"_meta":{"claudecode/toolUseId":"toolu_1"}}}"#)
    private static let family = message("family", #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"family","arguments":{}}}"#)
    private static let cancelStart = message("cancel", #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":2}}"#)
    private static let withdrawFamily = #"{"type":"control_cancel_request","request_id":"family"}"#

    private static let startRequested = EngineEvent.familyRequested(FamilyRequest(
        id: "start", toolCallID: "toolu_1", kind: .start(title: "T", brief: "P", model: nil, isAskedFor: true)))

    private static func written(_ folder: URL) -> [JSONValue] {
        let text = (try? String(contentsOf: folder.appendingPathComponent("stdin.log"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").compactMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
    }

    private static func answer(to requestID: String, in folder: URL) async -> JSONValue? {
        for _ in 0..<500 {
            if let line = written(folder).first(where: { $0["response"]?["request_id"] == .string(requestID) }) {
                return line["response"]
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    private static func prepare(_ folder: URL, printing lines: [String]) throws -> URL {
        let executable = folder.appendingPathComponent("claude")
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: folder.appendingPathComponent("lines.ndjson"))
        return executable
    }

    private static func withSession(_ role: FamilyRole?, printing lines: [String], holdLimit: Duration = .seconds(60),
                                    _ body: (ClaudeLiveSession, EventLog, URL) async throws -> Void) async throws {
        try await withTempFolder { folder in
            let session = try ClaudeLiveSession(
                executable: try prepare(folder, printing: lines), arguments: [],
                environment: ProcessInfo.processInfo.environment, folder: folder, closeGrace: .seconds(2),
                holdLimit: holdLimit, initializes: true, familyRole: role)
            let log = EventLog(session.events)
            do {
                try await body(session, log, folder)
            } catch {
                await session.close()
                throw error
            }
            await session.close()
        }
    }

    /// The one who waits may only then forget what the message carried.
    @Test(.timeLimit(.minutes(1)))
    func aMessageThatMustArriveIsNotSentWhileItIsHeld() async throws {
        try await Self.withSession(nil, printing: [], holdLimit: .milliseconds(400)) { session, _, folder in
            var input = UserInput(text: "report", isFromUser: false)
            input.waitsUntilWritten = true
            let start = ContinuousClock.now
            try await session.send(input)
            #expect(ContinuousClock.now - start >= .milliseconds(350))
            for _ in 0..<200 where !Self.written(folder).contains(where: { $0["type"] == "user" }) {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(Self.written(folder).contains { $0["type"] == "user" })
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aHeldMessageThatNeverArrivedThrows() async throws {
        try await Self.withSession(nil, printing: []) { session, _, _ in
            var input = UserInput(text: "report", isFromUser: false)
            input.waitsUntilWritten = true
            let held = input
            let sent = Task { try await session.send(held) }
            try await Task.sleep(for: .milliseconds(200))
            session.terminateNow()
            await #expect(throws: (any Error).self) { try await sent.value }
        }
    }

    /// The CLI doesn't answer `initialize` before its own questions are answered, so neither may wait for the other.
    @Test(.timeLimit(.minutes(1)))
    func answersNeverWaitBehindAHeldMessage() async throws {
        try await Self.withSession(.parent, printing: [Self.handshake, Self.start]) { session, log, folder in
            try await session.send(UserInput(text: "held"))
            #expect(await Self.answer(to: "hello", in: folder)?["response"]?["mcp_response"]?["id"] == 0)
            #expect(await log.wait { $0.contains(Self.startRequested) })
            try await session.answer("start", with: FamilyAnswer(text: "Started T."))
            let answer = try #require(await Self.answer(to: "start", in: folder)?["response"]?["mcp_response"])
            #expect(answer["id"] == 2 && answer["result"]?["content"]?[0]?["text"] == "Started T.")
            let written = Self.written(folder)
            #expect(written.first?["request"]?["sdkMcpServers"] == ["shuttle"])
            #expect(!written.contains { $0["type"] == "user" }, "the message was not held")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aCallTheCLIGivesUpIsWithdrawn() async throws {
        let lines = [Self.start, Self.family, Self.cancelStart, Self.withdrawFamily]
        try await Self.withSession(.parent, printing: lines) { session, log, folder in
            #expect(await log.wait { $0.contains(.familyRequestWithdrawn(id: "family")) })
            let withdrawn = log.events.filter { if case .familyRequestWithdrawn = $0 { true } else { false } }
            #expect(withdrawn == [.familyRequestWithdrawn(id: "start"), .familyRequestWithdrawn(id: "family")])
            #expect(await Self.answer(to: "cancel", in: folder)?["subtype"] == "success")
            try await session.answer("start", with: FamilyAnswer(text: "late"))
            try await session.answer("family", with: FamilyAnswer(text: "late"))
            try await Task.sleep(for: .milliseconds(100))
            #expect(!Self.written(folder).contains { ["start", "family"].contains($0["response"]?["request_id"]) })
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func closingDropsWhatWaits() async throws {
        try await Self.withSession(.parent, printing: [Self.start]) { session, log, folder in
            #expect(await log.wait { $0.contains(Self.startRequested) })
            await session.close()
            #expect(await log.waitUntilFinished())
            #expect(Array(log.events.suffix(2)) == [.familyRequestWithdrawn(id: "start"), .ended(exitCode: 0)])
            try await session.answer("start", with: FamilyAnswer(text: "late"))
            #expect(!Self.written(folder).contains { $0["response"]?["request_id"] == "start" })
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func withoutARoleAStartIsRefused() async throws {
        try await Self.withSession(nil, printing: [Self.start]) { _, log, folder in
            let answer = await Self.answer(to: "start", in: folder)?["response"]?["mcp_response"]
            #expect(answer?["error"]?["code"] == -32602)
            #expect(!log.events.contains(Self.startRequested))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aChecklistCallShowsTheListAndIsAnswered() async throws {
        func used(_ id: String, _ input: String, parent: String = "null") -> String {
            #"{"type":"assistant","parent_tool_use_id":\#(parent),"message":{"id":"m-\#(id)","role":"assistant","content":[{"type":"tool_use","id":"\#(id)","name":"mcp__shuttle__update_checklist","input":\#(input)}]}}"#
        }
        func call(_ id: String, _ input: String) -> String {
            Self.message(id, #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"update_checklist","arguments":\#(input),"_meta":{"claudecode/toolUseId":"\#(id)"}}}"#)
        }
        let items = #"{"items":[{"title":"One","status":"in_progress"},{"title":"Two","status":"pending"}]}"#
        let lines = [call("early", #"{"start":2}"#), used("a", items), call("a", items),
                     used("b", #"{"start":2}"#), call("b", #"{"start":2}"#),
                     used("c", items, parent: #""toolu_agent""#), call("c", items)]
        try await Self.withSession(nil, printing: lines) { _, log, folder in
            func answer(_ id: String) async -> JSONValue? {
                await Self.answer(to: id, in: folder)?["response"]?["mcp_response"]?["result"]
            }
            #expect(await answer("early")?["content"]?[0]?["text"]?.stringValue?.contains("whole list") == true)
            #expect(await answer("a")?["isError"] == false)
            #expect(await answer("b")?["isError"] == false)
            #expect(await answer("c")?["isError"] == true)
            func lists(_ events: [EngineEvent]) -> [[ChecklistStatus]] {
                events.compactMap { if case .checklist(let list) = $0 { list.items.map(\.status) } else { nil } }
            }
            #expect(await log.wait { lists($0) == [[.active, .pending], [.done, .active]] }, "\(lists(log.events))")
        }
    }

    // MARK: - Through the engine

    private static func opened(_ make: (URL) -> SessionRequest) async throws
        -> (idle: String, offers: Bool, arguments: [String]) {
        try await withTempFolder { folder in
            let engine = ClaudeEngine(locator: CLILocator(shell: NoLoginShell()),
                                      executableOverride: try prepare(folder, printing: []),
                                      projectsRoot: folder.appendingPathComponent("projects", isDirectory: true),
                                      tasksRoot: folder.appendingPathComponent("tasks", isDirectory: true))
            let session = try await engine.open(make(folder))
            for _ in 0..<500 where written(folder).isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            await session.close()
            let idle = try String(contentsOf: folder.appendingPathComponent("idle.log"), encoding: .utf8)
            return (idle, written(folder).first?["request"]?["sdkMcpServers"] != nil,
                    try #require(session as? ClaudeLiveSession).launchArguments)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func everySessionGetsTheToolsAndOnlyAFamilyNoIdleLimit() async throws {
        let parent = try await Self.opened { SessionRequest(folder: $0, familyRole: .parent, name: "Named") }
        #expect(parent.idle == "0" && parent.offers)
        #expect(parent.arguments.contains("mcp__shuttle") && parent.arguments.contains("Named"))
        let alone = try await Self.opened { SessionRequest(folder: $0) }
        #expect(alone.idle.isEmpty && alone.offers && alone.arguments.contains("mcp__shuttle"))
        let noFolder = try await Self.opened { SessionRequest(folder: $0, hasNoFolder: true, familyRole: .parent) }
        #expect(noFolder.idle.isEmpty && noFolder.offers && noFolder.arguments.contains("mcp__shuttle"))
    }

    @Test func theEngineSaysItHasSubSessions() {
        #expect(ClaudeEngine().descriptor.capabilities.hasSubSessions)
    }
}
