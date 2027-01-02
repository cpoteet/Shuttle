import Foundation
import ShuttleCore
import Synchronization
import Testing
@testable import ClaudeEngine

/// Apps the test plays by hand: each step shows `card` first when there is one.
private final class FakeApps: AppControl, AppControlSession {
    struct State {
        var card: ApprovalRequest.Kind?
        var steps: [AppControlStep] = []
        var decisions: [ApprovalDecision] = []
        var rests = 0, stops = 0
        var cancelled: [String] = []
        /// The step ends while its card is still up, as when the connection is lost.
        var endsUnasked = false
    }

    let usage = "Write code like this."
    let seen = Mutex(State())

    init(card: ApprovalRequest.Kind? = nil) { seen.withLock { $0.card = card } }

    func state() async -> AppControlState { .ready }
    func makeSession() -> any AppControlSession { self }
    func rest() async { seen.withLock { $0.rests += 1 } }
    func stop() async { seen.withLock { $0.stops += 1 } }

    func run(_ step: AppControlStep, ask: @escaping AskForApp) async -> AppControlAnswer {
        let (card, endsUnasked) = seen.withLock { $0.steps.append(step); return ($0.card, $0.endsUnasked) }
        if let card {
            let asking = Task {
                let decision = await ask(card)
                seen.withLock { $0.decisions.append(decision) }
            }
            if endsUnasked { try? await Task.sleep(for: .milliseconds(100)) } else { await asking.value }
        }
        if Task.isCancelled { seen.withLock { $0.cancelled.append(step.title) } }
        return AppControlAnswer(parts: [.text("Calculator"), .picture(base64: "AAAA", mimeType: "image/jpeg")])
    }

    func wait(_ condition: @Sendable (State) -> Bool) async -> Bool {
        for _ in 0..<500 {
            if seen.withLock({ condition($0) }) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }
}

// See docs/notes/implementation-notes.md#mac-apps-for-claude
@Suite(.timeLimit(.minutes(1))) struct ClaudeMacAppsTests {
    private static let card = ApprovalRequest.Kind.tool(name: "Allow?", summary: "Allow?", detail: nil,
                                                        sessionRule: "everything in Calculator", switchMode: nil)
    private static let script = """
        #!/bin/sh
        while IFS= read -r line; do
            printf '%s\\n' "$line" >> stdin.log
            case "$line" in *'"subtype":"initialize"'*) cat lines.ndjson ;; esac
            case "$line" in *print-more*) cat more.ndjson ;; esac
        done
        cat last.ndjson
        """

    private static func message(_ requestID: String, _ message: String) -> String {
        #"{"type":"control_request","request_id":"\#(requestID)","request":{"subtype":"mcp_message","server_name":"shuttle","message":\#(message)}}"#
    }

    private static let list = message("list", #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
    private static let step = message("step", #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"use_mac_apps","arguments":{"title":"Opening Calculator","code":"var app = 1;"},"_meta":{"claudecode/toolUseId":"toolu_1"}}}"#)
    private static let secondStep = message("step2", #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"use_mac_apps","arguments":{"title":"Second","code":"2"}}}"#)
    private static let cancelStep = message("cancel", #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":2}}"#)
    private static let result = #"{"type":"result","subtype":"success","is_error":false,"duration_ms":1,"num_turns":1,"result":"","session_id":"s","total_cost_usd":0,"usage":{"input_tokens":1,"output_tokens":1}}"#

    private static func answer(to requestID: String, in folder: URL) async -> JSONValue? {
        for _ in 0..<500 {
            let text = (try? String(contentsOf: folder.appendingPathComponent("stdin.log"), encoding: .utf8)) ?? ""
            for line in text.split(separator: "\n") {
                if let value = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)),
                   value["response"]?["request_id"] == .string(requestID) {
                    return value["response"]?["response"]?["mcp_response"]
                }
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    private static func withSession(_ apps: FakeApps?, printing lines: [String], then more: [String] = [],
                                    atTheEnd last: [String] = [],
                                    _ body: (ClaudeLiveSession, EventLog, URL) async throws -> Void) async throws {
        try await withTempFolder { folder in
            let executable = folder.appendingPathComponent("claude")
            try Data(script.utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            for (name, lines) in [("lines", lines), ("more", more), ("last", last)] {
                try Data(lines.map { $0 + "\n" }.joined().utf8).write(to: folder.appendingPathComponent(name + ".ndjson"))
            }
            let session = try ClaudeLiveSession(
                executable: executable, arguments: [], environment: ProcessInfo.processInfo.environment, folder: folder,
                closeGrace: .seconds(2), holdLimit: .milliseconds(50), initializes: true, appControl: apps)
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

    private static func shown(_ events: [EngineEvent]) -> [ApprovalRequest] {
        events.compactMap { if case .approvalRequested(let request) = $0 { request } else { nil } }
    }

    // MARK: - The tool

    @Test(arguments: [nil, FamilyRole.parent, .child])
    func withoutTheSwitchNothingChanges(role: FamilyRole?) throws {
        func list(_ tools: ClaudeShuttleTools) throws -> [JSONValue] {
            var tools = tools
            let line = try #require(tools.receive(["id": 1, "method": "tools/list"], requestID: "r",
                                                  checklist: { _, _ in FamilyAnswer(text: "") }).reply)
            let reply = try JSONDecoder().decode(JSONValue.self, from: line)
            return try #require(reply["response"]?["response"]?["mcp_response"]?["result"]?["tools"]?.arrayValue)
        }
        let without = try list(ClaudeShuttleTools(role: role))
        #expect(!without.contains { $0["name"] == "use_mac_apps" })
        let with = try list(ClaudeShuttleTools(role: role, appUsage: "Write code like this."))
        #expect(with.filter { $0["name"] != "use_mac_apps" } == without)
        let tool = try #require(with.first { $0["name"] == "use_mac_apps" })
        #expect(tool["_meta"]?["anthropic/alwaysLoad"] == true && tool["inputSchema"]?["required"] == ["title", "code"])
        #expect(tool["description"]?.stringValue?.contains("\n\nWrite code like this.\n\n") == true)
    }

    @Test func withoutTheSwitchACallIsUnknown() async throws {
        try await Self.withSession(nil, printing: [Self.step]) { _, _, folder in
            #expect(await Self.answer(to: "step", in: folder)?["error"]?["code"] == -32602)
        }
    }

    @Test func aCallReturnsItsPicture() async throws {
        let apps = FakeApps()
        try await Self.withSession(apps, printing: [Self.step]) { _, _, folder in
            let answer = try #require(await Self.answer(to: "step", in: folder))
            #expect(answer["id"] == 2)
            #expect(answer["result"] == ["isError": false, "content": [
                ["type": "text", "text": "Calculator"], ["type": "image", "data": "AAAA", "mimeType": "image/jpeg"],
            ]])
            #expect(apps.seen.withLock { $0.steps } == [AppControlStep(title: "Opening Calculator", code: "var app = 1;")])
        }
    }

    @Test func aStepGoesByItsTitle() {
        let call = ClaudeTools.call(id: "1", name: "mcp__shuttle__use_mac_apps",
                                    input: ["title": "Opening Calculator\nnow", "code": "var app = 1;"])
        #expect(call == ToolCall(id: "1", name: "Computer use", kind: .other, summary: "Opening Calculator",
                                 input: "var app = 1;"))
        #expect(ClaudeTools.call(id: "1", name: "mcp__shuttle__use_mac_apps", input: [:]).summary == "Computer use")
    }

    // MARK: - The card

    @Test func theCardIsAnsweredOnce() async throws {
        let apps = FakeApps(card: Self.card)
        try await Self.withSession(apps, printing: [Self.step]) { session, log, folder in
            #expect(await log.wait { !Self.shown($0).isEmpty })
            let request = try #require(Self.shown(log.events).first)
            #expect(request.kind == Self.card && request.toolCallID == "toolu_1" && !request.takesNote)
            try await session.respond(to: request.id, with: .allowForSession)
            #expect(await Self.answer(to: "step", in: folder)?["result"]?["isError"] == false)
            #expect(apps.seen.withLock { $0.decisions } == [.allowForSession])
            await #expect(throws: ApprovalNotPending.self) { try await session.respond(to: request.id, with: .allow) }
            #expect(Self.shown(log.events).count == 1)
        }
    }

    @Test(arguments: [cancelStep, #"{"type":"control_cancel_request","request_id":"step"}"#])
    func aCancelTakesTheCardAway(line: String) async throws {
        let apps = FakeApps(card: Self.card)
        try await Self.withSession(apps, printing: [Self.step], then: [line]) { session, log, folder in
            #expect(await log.wait { !Self.shown($0).isEmpty })
            let request = try #require(Self.shown(log.events).first)
            try await session.send(UserInput(text: "print-more"))
            #expect(await log.wait { $0.contains(.approvalWithdrawn(id: request.id)) })
            #expect(await apps.wait { $0.cancelled == ["Opening Calculator"] && $0.stops == 0
                && $0.decisions == [.deny(message: nil, interrupt: false)] })
            await #expect(throws: ApprovalNotPending.self) { try await session.respond(to: request.id, with: .allow) }
            let text = try String(contentsOf: folder.appendingPathComponent("stdin.log"), encoding: .utf8)
            #expect(!text.contains(#""request_id":"step""#))
        }
    }

    @Test func aCancelLeavesTheOtherStepsAndTheirCards() async throws {
        let apps = FakeApps(card: Self.card)
        try await Self.withSession(apps, printing: [Self.step, Self.secondStep], then: [Self.cancelStep]) { session, log, folder in
            #expect(await log.wait { Self.shown($0).count == 2 })
            let first = try #require(Self.shown(log.events).first { $0.toolCallID == "toolu_1" })
            let second = try #require(Self.shown(log.events).first { $0.toolCallID == nil })
            try await session.send(UserInput(text: "print-more"))
            #expect(await log.wait { $0.contains(.approvalWithdrawn(id: first.id)) })
            #expect(await apps.wait { $0.cancelled == ["Opening Calculator"] })
            try await session.respond(to: second.id, with: .allow)
            #expect(await Self.answer(to: "step2", in: folder)?["result"]?["isError"] == false)
            #expect(!log.events.contains(.approvalWithdrawn(id: second.id)))
            #expect(apps.seen.withLock { $0.stops == 0 && $0.cancelled == ["Opening Calculator"] })
        }
    }

    @Test func aStepThatEndsTakesItsCardAway() async throws {
        let apps = FakeApps(card: Self.card)
        apps.seen.withLock { $0.endsUnasked = true }
        try await Self.withSession(apps, printing: [Self.step]) { session, log, folder in
            #expect(await log.wait { !Self.shown($0).isEmpty })
            let request = try #require(Self.shown(log.events).first)
            #expect(await Self.answer(to: "step", in: folder) != nil)
            #expect(await log.wait { $0.contains(.approvalWithdrawn(id: request.id)) })
            #expect(await apps.wait { $0.decisions == [.deny(message: nil, interrupt: false)] })
            await #expect(throws: ApprovalNotPending.self) { try await session.respond(to: request.id, with: .allow) }
        }
    }

    // MARK: - The end

    @Test func aTurnsEndRests() async throws {
        let apps = FakeApps()
        try await Self.withSession(apps, printing: [Self.step, Self.result]) { _, _, _ in
            #expect(await apps.wait { $0.rests == 1 && $0.stops == 0 })
        }
    }

    @Test func closingStopsAndTakesTheCardAway() async throws {
        let apps = FakeApps(card: Self.card)
        try await Self.withSession(apps, printing: [Self.step]) { session, log, _ in
            #expect(await log.wait { !Self.shown($0).isEmpty })
            await session.close()
            #expect(await log.wait { $0.contains { if case .approvalWithdrawn = $0 { true } else { false } } })
            #expect(await apps.wait { $0.stops > 0 })
        }
    }

    /// The CLI finishes its turn after its input has closed.
    @Test func aClosingSessionTakesNoMoreSteps() async throws {
        let apps = FakeApps()
        try await Self.withSession(apps, printing: [], atTheEnd: [Self.step]) { session, log, _ in
            await session.close()
            #expect(await log.wait { $0.contains { if case .ended = $0 { true } else { false } } })
            #expect(apps.seen.withLock { $0.steps.isEmpty && $0.stops > 0 })
        }
    }

    @Test func theEngineAsksWhoeverWorksTheApps() async {
        #expect(await ClaudeEngine(appControl: FakeApps()).appControlState() == .ready)
        #expect(await ClaudeEngine().appControlState() == nil)
    }
}
