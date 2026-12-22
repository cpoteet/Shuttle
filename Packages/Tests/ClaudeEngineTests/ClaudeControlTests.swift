import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@Suite struct ClaudeControlTests {
    private static func fakeScript() throws -> URL {
        let url = try #require(Bundle.module.url(forResource: "fake-claude-control", withExtension: "sh",
                                                 subdirectory: "Fixtures"))
        try #require(FileManager.default.isExecutableFile(atPath: url.path),
                     "fake-claude-control.sh lost its executable bit")
        return url
    }

    /// A session on `fake-claude-control.sh` that answers per `control`, logging stdin to `stdin.log`; always closed.
    private func withControlSession(_ control: String, controlTimeout: Duration = .seconds(30),
                                    hasNoFolder: Bool = false, fixture: String? = nil,
                                    _ body: (ClaudeLiveSession, EventLog, URL) async throws -> Void) async throws {
        try await withTempFolder { folder in
            var environment = ProcessInfo.processInfo.environment
            environment["FAKE_CONTROL"] = control
            environment["FAKE_STDIN_LOG"] = "stdin.log"
            if let fixture {
                try Data(fixture.utf8).write(to: folder.appendingPathComponent("fixture.ndjson"))
                environment["FAKE_FIXTURE"] = "fixture.ndjson"
            }
            let session = try ClaudeLiveSession(
                executable: try Self.fakeScript(), arguments: [], environment: environment, folder: folder,
                closeGrace: .seconds(2), killGrace: .seconds(2), controlTimeout: controlTimeout,
                hasNoFolder: hasNoFolder)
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

    private static func stdinObjects(_ folder: URL) -> [NSDictionary] {
        guard let text = try? String(contentsOf: folder.appendingPathComponent("stdin.log"), encoding: .utf8) else {
            return []
        }
        return text.split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? NSDictionary
        }
    }

    private static func waitForStdin(_ folder: URL, timeout: Duration = .seconds(10),
                                     until condition: ([NSDictionary]) -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition(stdinObjects(folder)) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition(stdinObjects(folder))
    }

    private static func messageText(_ object: NSDictionary) -> String? {
        (object["message"] as? NSDictionary)?["content"] as? String
    }

    private static func requestIDs(_ objects: [NSDictionary]) -> [String] {
        objects.compactMap { $0["request_id"] as? String }
    }

    // MARK: - Wire shapes

    @Test func requestLinesMatchTheSpike() throws {
        let cases: [(SessionControl, NSDictionary)] = [
            (.interrupt, ["subtype": "interrupt"]),
            (.setModel("sonnet"), ["subtype": "set_model", "model": "sonnet"]),
            (.setEffort("low"), ["subtype": "apply_flag_settings", "settings": ["effortLevel": "low"]]),
            (.setPermissionMode("plan"), ["subtype": "set_permission_mode", "mode": "plan"]),
            (.setPermissionMode("default"), ["subtype": "set_permission_mode", "mode": "default"]),
            (.stopTask(id: "bur4x3daf"), ["subtype": "stop_task", "task_id": "bur4x3daf"]),
            (.setFastMode(true), ["subtype": "apply_flag_settings", "settings": ["fastMode": true]]),
            (.setFastMode(false), ["subtype": "apply_flag_settings", "settings": ["fastMode": false]]),
            (.setExtraFolders([URL(fileURLWithPath: "/a/B2"), URL(fileURLWithPath: "/b/B 3")]),
             ["subtype": "apply_flag_settings", "settings": ["permissions": ["additionalDirectories": ["/a/B2", "/b/B 3"]]]]),
            (.setExtraFolders([]), ["subtype": "apply_flag_settings", "settings": ["permissions": ["additionalDirectories": []]]]),
        ]
        for (control, request) in cases {
            let line = try ClaudeControl.requestLine(id: "shuttle-7", control)
            #expect(line.last == 0x0A)
            #expect(!line.dropLast().contains(0x0A))
            let object = try JSONSerialization.jsonObject(with: line) as? NSDictionary
            let expected: NSDictionary = ["type": "control_request", "request_id": "shuttle-7", "request": request]
            #expect(object == expected, "\(control)")
        }
    }

    /// The real CLI answers `apply_flag_settings` with no `response` key.
    @Test func replyWithoutPayloadIsSuccess() throws {
        let line = Data(#"{"type":"control_response","response":{"subtype":"success","request_id":"ef1"}}"#.utf8)
        guard case let .controlResponse(id, reply) = try #require(ClaudeWireEvent.decode(line)) else {
            Issue.record("not decoded as a control response")
            return
        }
        #expect(id == "ef1")
        #expect(reply == .success(nil))
    }

    // MARK: - Replies

    @Test(.timeLimit(.minutes(1)))
    func setModelYieldsResolvedModel() async throws {
        try await withControlSession("ok") { session, log, folder in
            try await session.perform(.setModel("sonnet"))
            #expect(await log.wait { $0.contains(.modelChanged("claude-sonnet-5-5")) }, "\(log.events)")
            #expect(Self.requestIDs(Self.stdinObjects(folder)) == ["shuttle-1"])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func effortAndModeYieldTheirEvents() async throws {
        try await withControlSession("ok") { session, log, _ in
            try await session.perform(.setEffort("low"))
            try await session.perform(.setPermissionMode("plan"))
            await session.close()
            #expect(await log.waitUntilFinished())
            // The fake answers every mode change with "default", so the event follows the reply.
            #expect(log.events == [.effortChanged("low"), .permissionModeChanged("default"), .ended(exitCode: 0)])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func rejectedControlThrowsItsText() async throws {
        try await withControlSession("error") { session, log, _ in
            await #expect(throws: ClaudeEngineError.controlRejected(
                "Unsupported control request subtype: apply_flag_settings")) {
                try await session.perform(.setEffort("low"))
            }
            await session.close()
            #expect(await log.waitUntilFinished())
            #expect(log.events == [.ended(exitCode: 0)])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func stopTaskReplyChangesNoRow() async throws {
        try await withControlSession("ok") { session, log, _ in
            try await session.perform(.stopTask(id: "b1"))
            await session.close()
            #expect(await log.waitUntilFinished())
            #expect(log.events == [.ended(exitCode: 0)])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func unmatchedReplyIsIgnored() async throws {
        try await withTempFolder { folder in
            let reply = #"{"type":"control_response","response":{"subtype":"success","request_id":"shuttle-9","response":{}}}"#
            let session = try ClaudeLiveSession(
                executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "echo '\(reply)'"],
                environment: ProcessInfo.processInfo.environment, folder: folder)
            let log = EventLog(session.events)
            #expect(await log.waitUntilFinished())
            #expect(log.events == [.ended(exitCode: 0)])
            await session.close()
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func fastControlSendsFlagSettings() async throws {
        try await withControlSession("ok") { session, log, folder in
            try await session.perform(.setFastMode(true))
            try await session.perform(.setFastMode(false))
            await session.close()
            #expect(await log.waitUntilFinished())
            let settings = Self.stdinObjects(folder).map { ($0["request"] as? NSDictionary)?["settings"] as? NSDictionary }
            #expect(settings == [["fastMode": true], ["fastMode": false]])
            #expect(log.events == [.ended(exitCode: 0)])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func extraFoldersControlSendsWholeList() async throws {
        let folders = [URL(fileURLWithPath: "/tmp/B2"), URL(fileURLWithPath: "/tmp/B3")]
        try await withControlSession("ok") { session, log, folder in
            try await session.perform(.setExtraFolders(folders))
            await session.close()
            #expect(await log.waitUntilFinished())
            let objects = Self.stdinObjects(folder)
            #expect(objects.count == 1)
            let request = objects.first?["request"] as? NSDictionary
            #expect(request == ["subtype": "apply_flag_settings",
                                "settings": ["permissions": ["additionalDirectories": ["/tmp/B2", "/tmp/B3"]]]])
            #expect(log.events == [.extraFoldersChanged(folders), .ended(exitCode: 0)])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func rejectedFolderChangeYieldsNothing() async throws {
        try await withControlSession("error") { session, log, _ in
            await #expect(throws: ClaudeEngineError.self) {
                try await session.perform(.setExtraFolders([URL(fileURLWithPath: "/tmp/B2")]))
            }
            await session.close()
            #expect(await log.waitUntilFinished())
            #expect(log.events == [.ended(exitCode: 0)])
        }
    }

    // MARK: - Without a folder

    @Test(.timeLimit(.minutes(1)))
    func withoutAFolderOnlyItsModesAndNoFoldersReachTheCLI() async throws {
        try await withControlSession("ok", hasNoFolder: true) { session, log, folder in
            for mode in ["acceptEdits", "auto", "dontAsk", "bypassPermissions", ""] {
                await #expect(throws: ClaudeNoFolder.noSuchMode) {
                    try await session.perform(.setPermissionMode(mode))
                }
            }
            await #expect(throws: ClaudeNoFolder.takesNoFolders) {
                try await session.perform(.setExtraFolders([URL(fileURLWithPath: "/tmp/B2")]))
            }
            try await session.perform(.setExtraFolders([]))
            #expect(Self.stdinObjects(folder).isEmpty)
            #expect(log.events.isEmpty)

            try await session.perform(.setPermissionMode("plan"))
            try await session.perform(.setPermissionMode("default"))
            let modes = Self.stdinObjects(folder).map { ($0["request"] as? NSDictionary)?["mode"] as? String }
            #expect(modes == ["plan", "default"])
        }
    }

    private static func prompt(_ tool: String, _ input: String, suggestions: String = "[]") -> String {
        #"{"type":"control_request","request_id":"p1","request":{"subtype":"can_use_tool","tool_name":""# + tool
            + #"","auto_mode_offered":true,"permission_suggestions":"# + suggestions + #","input":"# + input + "}}\n"
    }

    /// The `updatedPermissions` of the reply to a prompt that is answered with `decision`.
    private func permissions(for decision: ApprovalDecision, on prompt: String, hasNoFolder: Bool = true) async throws
        -> NSArray? {
        var sent: NSArray?
        try await withControlSession("ok", hasNoFolder: hasNoFolder, fixture: prompt) { session, log, folder in
            try await session.send(UserInput(text: "go"))
            #expect(await log.wait { $0.contains { if case .approvalRequested = $0 { true } else { false } } })
            try await session.respond(to: "p1", with: decision)
            #expect(await Self.waitForStdin(folder) { $0.last?["type"] as? String == "control_response" })
            let response = (Self.stdinObjects(folder).last?["response"] as? NSDictionary)?["response"] as? NSDictionary
            #expect(response?["behavior"] as? String == "allow")
            sent = response?["updatedPermissions"] as? NSArray
        }
        return sent
    }

    /// A plain allow would go back to the mode the CLI held before Plan, which Shuttle doesn't know.
    @Test(.timeLimit(.minutes(1)), arguments: [
        .allow, .allowForSession, .allowAndSetMode("default"), .allowAndSetMode("acceptEdits"),
        .allowAndSetMode("auto"), .allowAndSetMode("bypassPermissions"),
    ] as [ApprovalDecision])
    func anApprovedPlanAsksWithoutAFolder(_ decision: ApprovalDecision) async throws {
        // The CLI sends no plan when the agent wrote no plan file.
        for input in [#"{"plan":"1. Go"}"#, "{}"] {
            let sent = try await permissions(for: decision, on: Self.prompt("ExitPlanMode", input))
            #expect(sent == [["type": "setMode", "mode": "default", "destination": "session"]], "\(input)")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func allowingAToolSwitchesNoModeWithoutAFolder() async throws {
        let write = Self.prompt("Write", #"{"file_path":"/tmp/a.txt","content":"a"}"#)
        #expect(try await permissions(for: .allowAndSetMode("acceptEdits"), on: write) == nil)
        #expect(try await permissions(for: .allowAndSetMode("acceptEdits"), on: write, hasNoFolder: false)
            == [["type": "setMode", "mode": "acceptEdits", "destination": "session"]])
    }

    @Test(.timeLimit(.minutes(1)))
    func allowingAToolForTheSessionAllowsItOnceWithoutAFolder() async throws {
        let touch = Self.prompt("Bash", #"{"command":"touch /tmp/a"}"#, suggestions: #"[{"type":"addRules","# +
            #""behavior":"allow","rules":[{"toolName":"Bash","ruleContent":"touch /tmp/a"}]}]"#)
        #expect(try await permissions(for: .allowForSession, on: touch) == nil)
        #expect(try await permissions(for: .allowForSession, on: touch, hasNoFolder: false)
            == [["type": "addRules", "rules": [["toolName": "Bash", "ruleContent": "touch /tmp/a"]],
                 "behavior": "allow", "destination": "session"]])
    }

    // MARK: - Failing a waiter

    @Test(.timeLimit(.minutes(1)))
    func pendingControlFailsWhenSessionEnds() async throws {
        try await withControlSession("exit") { session, log, folder in
            let started = ContinuousClock.now
            await #expect(throws: ClaudeEngineError.sessionNotRunning) { try await session.perform(.interrupt) }
            #expect(ContinuousClock.now - started < .seconds(5))
            #expect(Self.requestIDs(Self.stdinObjects(folder)) == ["shuttle-1"])
            #expect(await log.waitUntilFinished())
            await #expect(throws: ClaudeEngineError.sessionNotRunning) { try await session.perform(.setModel("x")) }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func pendingControlFailsOnClose() async throws {
        try await withControlSession("silent") { session, log, folder in
            let performing = Task { try await session.perform(.interrupt) }
            #expect(await Self.waitForStdin(folder) { Self.requestIDs($0) == ["shuttle-1"] })
            await session.close()
            await #expect(throws: ClaudeEngineError.sessionNotRunning) { try await performing.value }
            #expect(await log.waitUntilFinished())
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func failedWriteFailsTheWaiter() async throws {
        let ready = #"{"type":"system","subtype":"init","session_id":"ready"}"#
        try await withTempFolder { folder in
            let session = try ClaudeLiveSession(
                executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "exec 0<&-; echo '\(ready)'; exec sleep 30"],
                environment: ProcessInfo.processInfo.environment, folder: folder,
                closeGrace: .milliseconds(200), killGrace: .seconds(5))
            let log = EventLog(session.events)
            #expect(await log.wait { $0.contains(.sessionStarted(id: "ready", model: nil)) })
            let started = ContinuousClock.now
            await #expect(throws: ClaudeEngineError.sessionNotRunning) { try await session.perform(.interrupt) }
            #expect(ContinuousClock.now - started < .seconds(5))
            await session.close()
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func unansweredControlTimesOut() async throws {
        try await withControlSession("silent", controlTimeout: .milliseconds(300)) { session, log, folder in
            let started = ContinuousClock.now
            await #expect(throws: ClaudeEngineError.controlTimedOut) { try await session.perform(.setModel("sonnet")) }
            #expect(ContinuousClock.now - started >= .milliseconds(300))
            #expect(Self.requestIDs(Self.stdinObjects(folder)) == ["shuttle-1"])
            #expect(log.events.isEmpty)
        }
    }

    // MARK: - Ordering

    @Test(.timeLimit(.minutes(1)))
    func controlsKeepOrderWithMessages() async throws {
        try await withControlSession("ok") { session, _, folder in
            try await session.send(UserInput(text: "one"))
            try await session.perform(.interrupt)
            try await session.send(UserInput(text: "two"))
            try await session.perform(.setEffort("low"))
            await session.close()
            let objects = Self.stdinObjects(folder)
            #expect(objects.map { $0["type"] as? String } == ["user", "control_request", "user", "control_request"])
            #expect(objects.map(Self.messageText) == ["one", nil, "two", nil])
            #expect(Self.requestIDs(objects) == ["shuttle-1", "shuttle-2"])
        }
    }
}
