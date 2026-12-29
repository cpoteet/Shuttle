import Foundation
import ShuttleCore
import Synchronization
import Testing
@testable import ClaudeEngine

@Suite struct ClaudeContextTests {
    // MARK: - Reading a reply

    /// A captured reply, decoded as the answer to one of Shuttle's own requests.
    private static func payload(_ fixture: String, _ requestID: String,
                                change: (inout [String: Any]) -> Void = { _ in }) throws -> JSONValue {
        var line = try FixtureLine.object(type: "control_response", fixture: fixture) {
            ($0["response"] as? [String: Any])?["request_id"] as? String == requestID
        }
        var body = try #require(line["response"] as? [String: Any])
        var response = try #require(body["response"] as? [String: Any])
        change(&response)
        body["response"] = response
        body["request_id"] = ClaudeContext.requestIDPrefix + "1"
        line["response"] = body
        guard case let .controlResponse(_, .success(payload?)) = try #require(ClaudeWireEvent.decode(
            try FixtureLine.data(line))) else {
            Issue.record("not a successful control response")
            throw CancellationError()
        }
        return payload
    }

    private static func usage(_ fixture: String, _ requestID: String,
                              change: (inout [String: Any]) -> Void = { _ in }) throws -> ContextUsage {
        try #require(ClaudeContext.usage(from: try payload(fixture, requestID, change: change)))
    }

    private static let smallWindow = "claude-p7-context-usage-200k-and-auto-compact-off"

    @Test func requestIsOneControlLine() throws {
        let line = try ClaudeContext.requestLine(id: "shuttle-context-1")
        #expect(line.last == 0x0A)
        let object = try JSONSerialization.jsonObject(with: line) as? NSDictionary
        #expect(object == ["type": "control_request", "request_id": "shuttle-context-1",
                           "request": ["subtype": "get_context_usage"]])
    }

    @Test func readsTotalsAndCategories() throws {
        let usage = try Self.usage("claude-p7-context-usage", "ctx-at-start")
        #expect(usage.usedTokens == 28153)
        #expect(usage.windowTokens == 1_000_000)
        #expect(usage.autoCompactTokens == 967_000)
        let categories = try #require(usage.breakdown).categories
        #expect(categories.map(\.id) == ["system_prompt", "system_tools", "mcp_tools_deferred", "system_tools_deferred",
                                         "custom_agents", "memory_files", "skills", "messages", "autocompact_buffer",
                                         "free_space"])
        #expect(categories.map(\.kind)
            == [.used, .used, .deferred, .deferred, .used, .used, .used, .used, .buffer, .free])
        #expect(categories.first == .init(id: "system_prompt", name: "System prompt", tokens: 2583, kind: .used))
        #expect(categories.filter { $0.kind == .used }.map(\.tokens).reduce(0, +) == usage.usedTokens)
    }

    @Test func unknownKindIsSkipped() throws {
        let usage = try Self.usage("claude-p7-context-usage", "ctx-at-start") { response in
            response["categories"] = [["id": "a", "name": "A", "tokens": 1, "kind": "used"],
                                      ["id": "b", "name": "B", "tokens": 2, "kind": "something_new"],
                                      ["id": "c", "name": "C", "kind": "used"], "odd"]
        }
        #expect(usage.breakdown?.categories.map(\.id) == ["a"])
    }

    @Test func listsAreSortedAndNamed() throws {
        let lists = try #require(try Self.usage("claude-p7-context-usage", "ctx-before-message").breakdown).lists
        #expect(lists.map(\.title) == ["MCP tools", "Memory files", "Custom agents", "Skills"])
        #expect(Set(lists.map(\.id)).count == 4)
        #expect(lists[0].items == [.init(name: "mcp__example-server__tool_0", detail: "example-server", tokens: 1098)])
        #expect(lists[1].items == [
            .init(name: "/Users/me/Documents/Claude/Shuttle/CLAUDE.md", detail: "Project", tokens: 661),
            .init(name: "/Users/me/.claude/CLAUDE.md", detail: "User", tokens: 600),
            .init(name: "/Users/me/Documents/Claude/Shuttle/.superpowers/spikes/runs/p7a-fx-context/CLAUDE.md",
                  detail: "Project", tokens: 33),
        ])
        #expect(lists[2].items == [.init(name: "example-agent-0", detail: "userSettings", tokens: 50),
                                   .init(name: "scratch-reviewer", detail: "projectSettings", tokens: 30)])
        #expect(lists[3].items.map(\.tokens) == [482, 282, 99, 30, 16, 15, 8])
        #expect(lists[3].items.first == .init(name: "example-skill", detail: "built-in", tokens: 482))
    }

    @Test func deferredToolsAreLeftOut() throws {
        let lists = try #require(try Self.usage("claude-p7-context-usage", "ctx-at-start").breakdown).lists
        #expect(lists.map(\.title) == ["Memory files", "Custom agents", "Skills"])
    }

    @Test func noAutoCompactPointWhenOff() throws {
        let on = try Self.usage(Self.smallWindow, "ctx-200k-model")
        #expect(on.windowTokens == 200_000)
        #expect(on.autoCompactTokens == 167_000)
        let off = try Self.usage(Self.smallWindow, "ctx-auto-compact-off")
        #expect(off.windowTokens == 200_000)
        #expect(off.autoCompactTokens == nil)
        #expect(off.breakdown?.categories.first { $0.kind == .buffer }?.name == "Compact buffer")
        let offWithThreshold = try Self.usage(Self.smallWindow, "ctx-auto-compact-off") {
            $0["autoCompactThreshold"] = 167_000
        }
        #expect(offWithThreshold.autoCompactTokens == nil)
    }

    @Test func missingTotalsGiveNothing() {
        #expect(ClaudeContext.usage(from: [:]) == nil)
        #expect(ClaudeContext.usage(from: ["totalTokens": 10]) == nil)
        #expect(ClaudeContext.usage(from: ["maxTokens": 10]) == nil)
        #expect(ClaudeContext.usage(from: ["totalTokens": 10, "maxTokens": 0]) == nil)
        #expect(ClaudeContext.usage(from: ["totalTokens": "10", "maxTokens": 100]) == nil)
        #expect(ClaudeContext.usage(from: ["totalTokens": 10, "maxTokens": 100])
            == ContextUsage(usedTokens: 10, windowTokens: 100))
    }

    @Test func replyIsDecodedOnlyInPart() throws {
        let payload = try Self.payload("claude-p7-context-usage", "ctx-before-message")
        #expect(payload.objectValue.map { Set($0.keys) }
            == ["totalTokens", "maxTokens", "autoCompactThreshold", "isAutoCompactEnabled", "categories", "mcpTools",
                "mcpInstructions", "memoryFiles", "agents", "skills"])
        let described = String(describing: payload)
        for absent in ["gridRows", "messageBreakdown", "pluginId", "pluginName", "color", "claude-haiku", "SKILL.md",
                       "scratch-reviewer.md", "slashCommands", "apiUsage"] {
            #expect(!described.contains(absent), "\(absent) was decoded")
        }
    }

    // MARK: - When a session asks

    private final class TestClock: Sendable {
        private let instant = Mutex(ContinuousClock.now)
        var now: ContinuousClock.Instant { instant.withLock { $0 } }
        func advance(_ duration: Duration) { instant.withLock { $0 += duration } }
    }

    /// Reading n has n thousand tokens; with FAKE_HOLD the readings wait for the text `release`.
    private static let cli = #"""
        ok() {
            body=$(printf '{"subtype":"success","request_id":"%s","response":%s}' "$1" "$2")
            printf '{"type":"control_response","response":%s}\n' "$body"
        }
        tool_result() {
            content='[{"type":"tool_result","tool_use_id":"t"}]'
            printf '{"type":"user","message":{"content":%s},"parent_tool_use_id":%s}\n' "$content" "$1"
        }
        reading() { ok "$1" "{\"totalTokens\":${2}000,\"maxTokens\":100000}"; }
        n=0; held=
        while IFS= read -r line; do
            printf '%s\n' "$line" >> stdin.log
            id=$(printf '%s\n' "$line" | sed -n 's/.*"request_id":"\([^"]*\)".*/\1/p')
            case "$line" in
                *'"subtype":"initialize"'*) ok "$id" '{}' ;;
                *'"subtype":"get_context_usage"'*)
                    n=$((n + 1))
                    if [ -n "$FAKE_HOLD" ]; then held="$held $id:$n"; else reading "$id" "$n"; fi ;;
                *'"subtype":"set_model"'*) ok "$id" '{"model":"other"}' ;;
                *'"subtype":"apply_flag_settings"'*) ok "$id" null ;;
                *'"content":"tool"'*) tool_result null ;;
                *'"content":"subagent"'*) tool_result '"p"' ;;
                *'"content":"autocompact"'*) echo '{"type":"system","subtype":"compact_boundary"}' ;;
                *'"content":"result"'*) echo '{"type":"result","is_error":false}' ;;
                *'"content":"/compact"'*)
                    echo '{"type":"system","subtype":"compact_boundary"}'; echo '{"type":"result","is_error":false}' ;;
                *'"content":"release"'*)
                    waiting=$held; held=
                    for item in $waiting; do reading "${item%:*}" "${item#*:}"; done ;;
            esac
        done
        """#

    private static func session(hold: Bool = false, contextTimeout: Duration = .seconds(30),
                                clock: TestClock = TestClock(),
                                _ body: (ClaudeLiveSession, EventLog, URL) async throws -> Void) async throws {
        try await withTempFolder { folder in
            var environment = ["PATH": "/usr/bin:/bin"]
            if hold { environment["FAKE_HOLD"] = "1" }
            let session = try ClaudeLiveSession(
                executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", cli], environment: environment,
                folder: folder, initializes: true, fastMode: false,
                contextTimeout: contextTimeout, contextClock: { clock.now })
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

    private static func readings(_ events: [EngineEvent]) -> [Int] {
        events.compactMap { if case let .contextUsage(usage) = $0 { usage.usedTokens / 1000 } else { nil } }
    }

    private static func requestIDs(_ folder: URL) -> [String] {
        let text = (try? String(contentsOf: folder.appendingPathComponent("stdin.log"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").compactMap { line in
            let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? NSDictionary
            let subtype = (object?["request"] as? NSDictionary)?["subtype"] as? String
            return subtype == "get_context_usage" ? object?["request_id"] as? String : nil
        }
    }

    private static func waitForRequests(_ count: Int, _ folder: URL) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if requestIDs(folder).count >= count { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    /// Sends `text`; its output, and a reading that asked for, have been handled once two controls are answered.
    private static func say(_ text: String, _ session: ClaudeLiveSession) async throws {
        try await session.send(UserInput(text: text))
        for _ in 0..<2 { try await session.perform(.setEffort("low")) }
    }

    @Test(.timeLimit(.minutes(1)))
    func contextAskedAfterInitializeAndEachResult() async throws {
        try await Self.session { session, log, folder in
            #expect(await log.wait { Self.readings($0) == [1] }, "\(log.events.map(EventLog.summary))")
            try await Self.say("result", session)
            #expect(await log.wait { Self.readings($0) == [1, 2] })
            try await Self.say("result", session)
            #expect(await log.wait { Self.readings($0) == [1, 2, 3] })
            #expect(Self.requestIDs(folder) == ["shuttle-context-1", "shuttle-context-2", "shuttle-context-3"])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func contextReadAgainAfterCompactAndModelChange() async throws {
        try await Self.session { session, log, _ in
            #expect(await log.wait { Self.readings($0) == [1] })
            try await Self.say("autocompact", session)
            #expect(await log.wait { Self.readings($0) == [1, 2] })
            try await session.perform(.setModel("other"))
            #expect(await log.wait { Self.readings($0) == [1, 2, 3] })
            let order = log.events.compactMap { event -> String? in
                switch event {
                case .contextUsage, .compacted, .modelChanged: EventLog.summary(event)
                default: nil
                }
            }
            #expect(order == ["contextUsage 1000/100000", "compacted", "contextUsage 2000/100000", "modelChanged other",
                              "contextUsage 3000/100000"])
        }
    }

    /// The end of `/compact` prints the boundary and a result, so one more reading follows the first new one.
    @Test(.timeLimit(.minutes(1)))
    func compactCommandEndsOnTheLatestReading() async throws {
        try await Self.session { session, log, _ in
            #expect(await log.wait { Self.readings($0) == [1] })
            try await Self.say("/compact", session)
            #expect(await log.wait { Self.readings($0) == [1, 2, 3] }, "\(Self.readings(log.events))")
        }
    }

    @Test(.timeLimit(.minutes(1)), arguments: ["autocompact", "model"])
    func lateContextReplyIsDropped(after change: String) async throws {
        try await Self.session(hold: true) { session, log, folder in
            #expect(await Self.waitForRequests(1, folder))
            if change == "model" {
                try await session.perform(.setModel("other"))
            } else {
                try await Self.say(change, session)
            }
            // A later trigger that outdates nothing does not make the old answer right again.
            try await Self.say("result", session)
            #expect(Self.requestIDs(folder).count == 1)
            try await Self.say("release", session)
            #expect(Self.requestIDs(folder).count == 2)
            #expect(Self.readings(log.events).isEmpty)
            try await Self.say("release", session)
            #expect(Self.readings(log.events) == [2])
            #expect(Self.requestIDs(folder).count == 2)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func anAnswerOvertakenByMoreWorkIsShownAndAskedAgain() async throws {
        let clock = TestClock()
        try await Self.session(hold: true, clock: clock) { session, log, folder in
            #expect(await Self.waitForRequests(1, folder))
            clock.advance(.seconds(10))
            try await Self.say("tool", session)
            try await Self.say("release", session)
            #expect(Self.readings(log.events) == [1])
            #expect(Self.requestIDs(folder).count == 2)
            try await Self.say("result", session)
            try await Self.say("release", session)
            #expect(Self.readings(log.events) == [1, 2])
            #expect(Self.requestIDs(folder).count == 3)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func midTurnRequestsAreSpaced() async throws {
        let clock = TestClock()
        try await Self.session(clock: clock) { session, log, folder in
            #expect(await log.wait { Self.readings($0) == [1] })
            try await Self.say("tool", session)
            clock.advance(.seconds(9))
            try await Self.say("tool", session)
            #expect(Self.requestIDs(folder).count == 1)
            clock.advance(.seconds(1))
            try await Self.say("subagent", session)
            #expect(Self.requestIDs(folder).count == 1)
            try await Self.say("tool", session)
            #expect(Self.requestIDs(folder).count == 2)
            try await Self.say("tool", session)
            #expect(Self.requestIDs(folder).count == 2)
            try await Self.say("result", session)
            #expect(Self.requestIDs(folder).count == 3)
            #expect(await log.wait { Self.readings($0) == [1, 2, 3] })
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func anOvertakenRequestWithNoAnswerIsAskedAgainAtTheLimit() async throws {
        try await Self.session(hold: true, contextTimeout: .milliseconds(300)) { session, _, folder in
            #expect(await Self.waitForRequests(1, folder))
            try await session.send(UserInput(text: "result"))
            #expect(await Self.waitForRequests(2, folder))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aMissingContextAnswerHoldsNothingUp() async throws {
        try await Self.session(hold: true) { session, log, folder in
            #expect(await Self.waitForRequests(1, folder))
            let started = ContinuousClock.now
            try await Self.say("result", session)
            #expect(await log.wait { $0.turnFinishedCount == 1 })
            await session.close()
            #expect(ContinuousClock.now - started < .seconds(4))
            #expect(log.events.last == .ended(exitCode: 0))
        }
    }

    @Test func anAnswerAfterItsLimitIsDropped() {
        var requests = ClaudeContextRequests()
        let start = ContinuousClock.now
        #expect(requests.trigger(.growth, at: start) == "shuttle-context-1")
        let givenUp = requests.finish("shuttle-context-1", at: start + .seconds(30))
        #expect(givenUp.next == nil)
        #expect(requests.trigger(.growth, at: start + .seconds(31)) == "shuttle-context-2")
        let late = requests.finish("shuttle-context-1", at: start + .seconds(32))
        #expect(!late.isShown && late.next == nil)
        let answer = requests.finish("shuttle-context-2", at: start + .seconds(33))
        #expect(answer.isShown && answer.next == nil)
    }
}
