import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@Suite struct PlanUsageTests {
    private static func date(_ text: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: text))
    }

    /// The `response` of the fixture's first `get_usage` reply.
    private static func getUsagePayload() throws -> JSONValue {
        let line = try FixtureLine.object(type: "control_response", fixture: "claude-p5-get-usage")
        let reply = try JSONDecoder().decode(WireControlResponse.self, from: try FixtureLine.data(line))
        guard case let .success(payload?) = reply.reply else {
            Issue.record("no payload in \(reply)")
            throw CancellationError()
        }
        return payload
    }

    private static func usages(_ events: [EngineEvent]) -> [PlanUsage] {
        events.compactMap { if case let .planUsage(usage) = $0 { usage } else { nil } }
    }

    @Test func getUsageMapsLimits() throws {
        let readAt = Date(timeIntervalSince1970: 1_797_000_000)
        let usage = try #require(ClaudeUsage.planUsage(fromGetUsage: try Self.getUsagePayload(), readAt: readAt))
        #expect(usage.planName == "Max")
        #expect(usage.isComplete)
        #expect(usage.readAt == readAt)
        #expect(usage.windows.map(\.key) == ["session", "weekly_all", "weekly_scoped:fable"])
        #expect(usage.windows.map(\.title) == ["5-hour limit", "Weekly · all models", "Weekly · Fable"])
        #expect(usage.windows.map(\.severity) == [.warning, .normal, .normal])
        #expect(abs(usage.windows[0].fraction - 0.755) < 1e-12)
        #expect(abs(usage.windows[1].fraction - 0.513) < 1e-12)
        #expect(abs(usage.windows[2].fraction - 0.148) < 1e-12)
        #expect(usage.windows[0].resetsAt == (try Self.date("2026-12-20T17:40:00Z")))
        #expect(usage.windows[2].resetsAt == (try Self.date("2026-12-25T15:00:00Z")))
    }

    @Test func getUsageFallsBackToPercentAndScopeName() throws {
        let payload: JSONValue = ["subscription_type": "Claude Pro", "rate_limits": ["limits": [
            ["kind": "session", "percent": 40, "severity": "critical"],
            ["kind": "weekly_scoped", "percent": 5, "scope": ["model": ["display_name": "Opus"]]],
            ["kind": "monthly", "percent": 5],
            ["kind": "weekly_all"],
        ]]]
        let usage = try #require(ClaudeUsage.planUsage(fromGetUsage: payload, readAt: Date()))
        #expect(usage.planName == "Pro")
        #expect(usage.windows.map(\.key) == ["session", "weekly_scoped:opus"])
        #expect(usage.windows.map(\.title) == ["5-hour limit", "Weekly · Opus"])
        #expect(usage.windows.map(\.fraction) == [0.4, 0.05])
        #expect(usage.windows.map(\.severity) == [.critical, .normal])
        #expect(usage.windows[0].resetsAt == nil)
    }

    @Test func getUsageWithNoReadableLimitIsNil() {
        #expect(ClaudeUsage.planUsage(fromGetUsage: ["subscription_type": "max"], readAt: Date()) == nil)
        #expect(ClaudeUsage.planUsage(fromGetUsage: ["subscription_type": "max", "rate_limits": ["limits": []]],
                                      readAt: Date()) == nil)
    }

    @Test func planNamesAreDisplayCased() {
        #expect(ClaudeUsage.planName("max") == "Max")
        #expect(ClaudeUsage.planName("Claude Max") == "Max")
        #expect(ClaudeUsage.planName("pro") == "Pro")
        #expect(ClaudeUsage.planName("claude team") == "Team")
        #expect(ClaudeUsage.planName("  ") == nil)
        #expect(ClaudeUsage.planName(nil) == nil)
    }

    @Test func rateLimitIsPartial() throws {
        var mapper = ClaudeEventMapper()
        var events = mapper.userMessageSent(id: UUID().uuidString.lowercased())
        for line in try FixtureLine.lines() { events += mapper.map(line: line) }
        let usage = try #require(Self.usages(events).first)
        #expect(!usage.isComplete)
        #expect(usage.planName == nil)
        #expect(usage.windows.map(\.key) == ["session", "weekly_all"])
        #expect(usage.windows.map(\.title) == ["5-hour limit", "Weekly · all models"])
        #expect(usage.windows.map(\.fraction) == [0.0, 0.05])
        #expect(usage.windows.map(\.severity) == [.normal, .normal])
        #expect(usage.windows[1].resetsAt == Date(timeIntervalSince1970: 1798210800))
        let written = (try Self.date("2026-12-19T13:06:11Z")).addingTimeInterval(0.505)
        #expect(abs(usage.readAt.timeIntervalSince(written)) < 0.001)
    }

    @Test func rateLimitSeverityFromStatus() throws {
        var line = try FixtureLine.object(type: "rate_limit_event")
        var info = try #require(line["rate_limit_info"] as? [String: Any])
        info["unifiedWindows"] = [
            "five_hour": ["utilization": 0.8, "resetsAt": 1797703200, "status": "allowed_warning"],
            "seven_day": ["utilization": 1.0, "resetsAt": 1798210800, "status": "rejected"],
            "seven_day_opus": ["utilization": 0.2, "resetsAt": 1798210800, "status": "allowed"],
        ]
        line["rate_limit_info"] = info
        var mapper = ClaudeEventMapper()
        let usage = try #require(Self.usages(mapper.map(line: try FixtureLine.data(line))).first)
        #expect(usage.windows.map(\.key) == ["session", "weekly_all"])
        #expect(usage.windows.map(\.severity) == [.warning, .critical])
    }

    @Test func subscriptionTypeOnly() throws {
        let payload: JSONValue = [
            "models": [["value": "opus", "resolvedModel": "claude-opus-5-5", "displayName": "Opus"]],
            "account": ["subscriptionType": "Claude Max", "email": "someone@example.com",
                        "organization": "Example Org", "apiProvider": "firstParty"],
            "stored_login_organization_uuid": "00000000-1111-2222-3333-444444444444",
        ]
        var mapper = ClaudeEventMapper()
        var events = mapper.initialized(payload)
        let named = try #require(Self.usages(events).first)
        #expect(named == PlanUsage(planName: "Max", windows: [], readAt: named.readAt, isComplete: false))

        events += mapper.map(line: try FixtureLine.data(try FixtureLine.object(type: "rate_limit_event")))
        #expect(Self.usages(events).last?.planName == "Max")
        events += mapper.usageReplied(["rate_limits": ["limits": [["kind": "session", "percent": 1]]]])
        #expect(Self.usages(events).last?.planName == "Max")
        #expect(Self.usages(events).last?.isComplete == true)

        let described = events.map { String(describing: $0) }.joined(separator: "\n")
        for secret in ["someone@example.com", "Example Org", "firstParty", "00000000-1111"] {
            #expect(!described.contains(secret), "\(secret) reached an event")
        }
    }

    private static func decodedPayload(_ line: [String: Any]) throws -> JSONValue {
        guard case let .controlResponse(_, .success(payload?)) = try #require(ClaudeWireEvent.decode(
            try FixtureLine.data(line))) else {
            Issue.record("not a successful control response")
            throw CancellationError()
        }
        return payload
    }

    @Test func initializeReplyIsDecodedOnlyInPart() throws {
        let response: [String: Any] = [
            "models": [["value": "opus", "resolvedModel": "claude-opus-5-5"]],
            "commands": [["name": "compact", "description": "Free up context"]],
            "fast_mode_state": "off",
            "account": ["subscriptionType": "Claude Max", "email": "someone@example.com",
                        "organization": "Example Org", "apiProvider": "firstParty"],
            "stored_login_organization_uuid": "00000000-1111-2222-3333-444444444444",
            "pid": 4242,
        ]
        let payload = try Self.decodedPayload(["type": "control_response", "response": [
            "subtype": "success", "request_id": ClaudeInitialize.requestID, "response": response]])
        #expect(payload == [
            "models": [["value": "opus", "resolvedModel": "claude-opus-5-5"]],
            "commands": [["name": "compact", "description": "Free up context"]],
            "fast_mode_state": "off",
            "account": ["subscriptionType": "Claude Max"],
        ])
    }

    @Test func usageReplyIsDecodedOnlyInPart() throws {
        var line = try FixtureLine.object(type: "control_response", fixture: "claude-p5-get-usage")
        var body = try #require(line["response"] as? [String: Any])
        var response = try #require(body["response"] as? [String: Any])
        response["behaviors"] = ["advice": "fake-behaviors-text"]
        body["response"] = response
        body["request_id"] = ClaudeUsage.requestIDPrefix + "1"
        line["response"] = body

        let payload = try Self.decodedPayload(line)
        #expect(payload.objectValue.map { Set($0.keys) } == ["subscription_type", "rate_limits"])
        #expect(payload["rate_limits"]?.objectValue.map { Set($0.keys) } == ["limits"])
        let described = String(describing: payload)
        for absent in ["fake-behaviors-text", "dollars", "total_cost_usd", "is_active", "meter", "group"] {
            #expect(!described.contains(absent), "\(absent) was decoded")
        }
        let readAt = Date(timeIntervalSince1970: 1_797_000_000)
        #expect(ClaudeUsage.planUsage(fromGetUsage: payload, readAt: readAt)
            == ClaudeUsage.planUsage(fromGetUsage: try Self.getUsagePayload(), readAt: readAt))
    }

    @Test func initializeWithoutAccountNamesNoPlan() {
        var mapper = ClaudeEventMapper()
        let events = mapper.initialized(["models": [["value": "opus", "resolvedModel": "claude-opus-5-5"]]])
        #expect(Self.usages(events).isEmpty)
    }

    // MARK: - Through a live session

    private static func controlScript() throws -> URL {
        let url = try #require(Bundle.module.url(forResource: "fake-claude-control", withExtension: "sh",
                                                 subdirectory: "Fixtures"))
        try #require(FileManager.default.isExecutableFile(atPath: url.path))
        return url
    }

    private static func stdinObjects(_ folder: URL) -> [NSDictionary] {
        guard let text = try? String(contentsOf: folder.appendingPathComponent("stdin.log"), encoding: .utf8) else {
            return []
        }
        // get_context_usage goes out beside get_usage; ClaudeContextTests covers it.
        return text.split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? NSDictionary
        }.filter { subtype($0) != "get_context_usage" }
    }

    private static func subtype(_ object: NSDictionary) -> String? {
        (object["request"] as? NSDictionary)?["subtype"] as? String
    }

    private static func waitForStdin(_ folder: URL, until condition: ([NSDictionary]) -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if condition(stdinObjects(folder)) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition(stdinObjects(folder))
    }

    private static func open(_ environment: [String: String],
                             _ body: (any LiveSession, EventLog, URL) async throws -> Void) async throws {
        try await withTempFolder { root in
            let folder = root.appendingPathComponent("work", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let engine = ClaudeEngine(locator: CLILocator(shell: NoLoginShell()),
                                      executableOverride: try controlScript(),
                                      extraEnvironment: environment.merging(["FAKE_STDIN_LOG": "stdin.log"]) { $1 },
                                      projectsRoot: root.appendingPathComponent("projects", isDirectory: true),
                                      tasksRoot: root.appendingPathComponent("tasks", isDirectory: true))
            let session = try await engine.open(SessionRequest(folder: folder))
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

    private static func usageRequests(_ lines: [NSDictionary]) -> [NSDictionary] {
        lines.filter { subtype($0) == "get_usage" }
    }

    @Test(.timeLimit(.minutes(1)))
    func getUsageIsSentAfterInitializeAndResult() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "claude-p5-get-usage", withExtension: "ndjson",
                                                     subdirectory: "Fixtures"))
        try await Self.open(["FAKE_CONTROL": "ok", "FAKE_USAGE": "silent", "FAKE_FIXTURE": fixture.path]) {
            session, log, folder in
            // The fake prints the fixture (two results) at the first line after initialize.
            #expect(await Self.waitForStdin(folder) { Self.usageRequests($0).count == 3 },
                    "\(Self.stdinObjects(folder))")
            #expect(await log.wait { $0.turnFinishedCount == 2 })
            let lines = Self.stdinObjects(folder)
            #expect(lines.compactMap(Self.subtype).filter { $0 != "get_settings" }.prefix(2) == ["initialize", "get_usage"])
            let ids = Self.usageRequests(lines).compactMap { $0["request_id"] as? String }
            #expect(Set(ids).count == 3)
            #expect(ids.allSatisfy { $0.hasPrefix("shuttle-usage-") })

            try await session.send(UserInput(text: "next"))
            #expect(await Self.waitForStdin(folder) { $0.last?["type"] as? String == "user" })
            #expect(Self.usageRequests(Self.stdinObjects(folder)).count == 3)
            #expect(!Self.usages(log.events).contains { $0.isComplete }, "a get_usage reply arrived")
            try await session.perform(.setEffort("low"))
            #expect(Self.stdinObjects(folder).last?["request_id"] as? String == "shuttle-1")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func anOlderReadingThatComesLateIsLeftOut() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "claude-p5-get-usage", withExtension: "ndjson",
                                                     subdirectory: "Fixtures"))
        try await Self.open(["FAKE_CONTROL": "ok", "FAKE_USAGE": "backwards", "FAKE_FIXTURE": fixture.path]) {
            session, log, folder in
            #expect(await log.wait { Self.usages($0).contains { $0.isComplete } })
            // Answered after both readings.
            try await session.perform(.setEffort("low"))
            #expect(Self.usages(log.events).filter(\.isComplete).flatMap(\.windows).map(\.fraction) == [0.2])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func getUsageReplyBecomesPlanUsage() async throws {
        try await Self.open(["FAKE_CONTROL": "ok"]) { _, log, _ in
            #expect(await log.wait { Self.usages($0).contains { $0.isComplete } },
                    "\(log.events.map(EventLog.summary))")
            let usage = try #require(Self.usages(log.events).first { $0.isComplete })
            #expect(usage.planName == "Pro")
            #expect(usage.windows.map(\.key) == ["session"])
            #expect(usage.windows.first?.fraction == 0.105)
            let described = log.events.map { String(describing: $0) }.joined(separator: "\n")
            #expect(!described.contains("fake-behaviors-text"))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func failedInitializeSendsNoUsageRequest() async throws {
        try await Self.open(["FAKE_CONTROL": "error"]) { session, _, folder in
            try await session.send(UserInput(text: "hi"))
            #expect(await Self.waitForStdin(folder) { $0.count == 2 })
            try await Task.sleep(for: .milliseconds(200))
            #expect(Self.stdinObjects(folder).compactMap(Self.subtype) == ["initialize"])
        }
    }

    @Test func theRequestLeavesOutTheScanOfTranscripts() throws {
        let line = try JSONDecoder().decode(JSONValue.self, from: ClaudeUsage.requestLine(id: "u"))
        #expect(line["request"] == ["subtype": "get_usage", "skip_behaviors": true, "detached": true])
    }
}
