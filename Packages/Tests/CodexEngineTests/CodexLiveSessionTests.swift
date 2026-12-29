import Foundation
import ShuttleCore
import Synchronization
import Testing
@testable import CodexEngine

@Suite struct CodexLiveSessionTests {
    private typealias Harness = CodexSessionHarness

    private static let folder = URL(fileURLWithPath: CodexSessionHarness.folder)

    private static func request(resume: String? = nil, _ edit: (inout SessionRequest) -> Void = { _ in })
        -> SessionRequest {
        var request = SessionRequest(folder: folder, resumeSessionID: resume, newSessionID: "ignored")
        edit(&request)
        return request
    }

    private static func message(_ text: String) -> UserInput { UserInput(text: text) }

    private static func replay(_ lines: [FixtureLine], _ request: SessionRequest = request()) async throws
        -> (session: CodexLiveSession, transport: ReplayTransport, log: EventLog) {
        let transport = ReplayTransport(lines)
        let session = try await CodexLiveSession.open(request, connection: CodexConnection(
            transport: transport, requestTimeout: .seconds(5)))
        return (session, transport, EventLog(session))
    }

    private static func written(_ transport: ReplayTransport, _ method: String) async -> [JSONValue] {
        await transport.written.filter { $0["method"]?.stringValue == method }
            .map { ($0["params"] ?? .null).withoutWhatEveryOpenCarries }
    }

    /// A capture that starts mid-session, behind the open it left out.
    private static func opened(_ name: String, thread: String) throws -> [FixtureLine] {
        let start = CodexEventMapperTests.withOpenedThread(name, id: thread)
        return try Array(FixtureReplay.load("codex-initialize").prefix(3)) + start
    }

    // MARK: - Opening

    @Test func threadStartOmitsUnchosenSettings() async throws {
        let (session, transport, log) = try await Self.replay(
            try FixtureReplay.load("codex-config-read-omitted-defaults"))
        let starts = await Self.written(transport, "thread/start")
        #expect(starts == [["cwd": .string(Harness.folder)]])
        #expect(await log.wait(for: .permissionModeChanged(CodexModes.fullAccess)))
        let events = await log.events
        #expect(events.contains(.sessionStarted(id: "01a29537-b3ba-7fd0-9c6c-1aaf0e6c7033", model: "gpt-6.3-astra")))
        #expect(events.contains(.modelChanged("gpt-6.3-astra")))
        #expect(events.contains(.effortChanged("medium")))

        try await session.send(Self.message("hi"))
        let turn = try #require(await Self.written(transport, "turn/start").first)
        #expect(turn.keys == ["threadId", "input", "clientUserMessageId", "sandboxPolicy", "approvalPolicy",
                              "approvalsReviewer", "collaborationMode"])
        #expect(turn["approvalPolicy"] == CodexModes.fullAccessPolicy)
        await session.close()
    }

    @Test func pickedSettingsGoWithTheStartOrTheFirstTurn() async throws {
        let harness = try await Harness.open(Self.request {
            $0.model = "gpt-6-luna"; $0.effort = "high"; $0.fastMode = true; $0.permissionMode = CodexModes.autoReview
            $0.extraFolders = [URL(fileURLWithPath: "/tmp/extra")]
        }, thread: ["model": "gpt-6-luna", "serviceTier": "priority", "approvalsReviewer": "auto_review",
                    "sandbox": ["type": "workspaceWrite", "networkAccess": true],
                    "runtimeWorkspaceRoots": [.string(Harness.folder), "/tmp/extra"]])
        #expect(await harness.requests("thread/start") == [[
            "cwd": .string(Harness.folder), "model": "gpt-6-luna", "serviceTier": "priority",
            "sandbox": "workspace-write", "approvalPolicy": "on-request", "approvalsReviewer": "auto_review",
            "runtimeWorkspaceRoots": [.string(Harness.folder), "/tmp/extra"],
        ]])
        #expect(await harness.log.wait(for: .effortChanged("high")))
        #expect(await !harness.log.events.contains(.effortChanged("medium")))

        try await harness.session.send(Self.message("one"))
        let turn = try #require(await harness.request("turn/start"))
        #expect(turn["effort"] == "high")
        #expect(turn.keys == ["threadId", "input", "clientUserMessageId", "effort"])
    }

    @Test func planPickGoesWithTheFirstTurn() async throws {
        let harness = try await Harness.open(Self.request {
            $0.permissionMode = CodexModes.plan; $0.previousPermissionMode = CodexModes.readOnly; $0.effort = "low"
        })
        #expect(await harness.requests("thread/start") == [[
            "cwd": .string(Harness.folder), "sandbox": "read-only", "approvalPolicy": "on-request",
            "approvalsReviewer": "user",
        ]])
        #expect(await harness.log.wait(for: .permissionModeChanged(CodexModes.plan)))

        try await harness.session.send(Self.message("one"))
        let turn = try #require(await harness.request("turn/start"))
        #expect(turn["collaborationMode"] == ["mode": "plan", "settings": [
            "model": "gpt-6.3-astra", "reasoning_effort": "low", "developer_instructions": nil,
        ]])
        #expect(turn["sandboxPolicy"] == nil)
    }

    @Test func resumedPlanThreadLeavesPlanWhenAnotherModeIsPicked() async throws {
        let harness = try await Harness.open(Self.request(resume: Harness.threadID) {
            $0.permissionMode = CodexModes.readOnly
        }, thread: ["collaborationMode": ["mode": "plan"]])
        try await harness.session.send(Self.message("one"))
        let turn = try #require(await harness.request("turn/start"))
        #expect(turn["collaborationMode"]?["mode"] == "default")
    }

    @Test func fastOffIsSentOnlyWhenTheConfigTurnsItOn() async throws {
        let off = try await Harness.open(Self.request { $0.fastMode = false })
        try await off.session.send(Self.message("one"))
        #expect(await off.request("turn/start")?.keys.contains("serviceTier") == false)

        let config = try await Harness.open(Self.request { $0.fastMode = false }, thread: ["serviceTier": "priority"])
        #expect(await config.requests("thread/start").first?["serviceTier"] == nil)
        try await config.session.send(Self.message("one"))
        #expect(await config.request("turn/start")?["serviceTier"] == .null)
    }

    /// Codex 0.180.0 reviews by itself where the config names no reviewer.
    @Test func aProfileCodexReviewsByItselfSaysSo() async throws {
        let reviewed = "auto-review:custom:workspaceWrite:granular"
        let harness = try await Harness.open(Self.request { $0.permissionMode = "custom:workspaceWrite:granular" },
                                             thread: ["sandbox": ["type": "workspaceWrite"],
                                                      "approvalPolicy": ["granular": ["rules": true]],
                                                      "approvalsReviewer": "auto_review"])
        #expect(await harness.log.wait(for: .permissionModeChanged(reviewed)))
        #expect(await harness.log.events.compactMap(\.permissionMode) == ["custom:workspaceWrite:granular", reviewed],
                "core takes the first report for what was asked, and keeps only a change")
        let catalogs = await harness.log.events.compactMap { if case .catalog(let value) = $0 { value } else { nil } }
        #expect(catalogs.last?.permissionModes.last == CodexModes.option(for: reviewed))
        try await harness.session.send(Self.message("one"))
        #expect(await harness.request("turn/start")?.keys == ["threadId", "input", "clientUserMessageId"],
                "Codex's own reviewer is shown, not replaced")
    }

    /// The thread keeps its reviewer unless told, and the pick is all that says the review should end.
    @Test func aModePickedWhileSuspendedEndsTheReview() async throws {
        let profiles: [String: JSONValue] = ["result": ["data": [["id": "dev", "allowed": true]]]]
        func reviewer(_ mode: String, resume: String?) async throws -> JSONValue? {
            let harness = try await Harness.open(Self.request(resume: resume) { $0.permissionMode = mode },
                                                 answers: { method, _ in
                method == "permissionProfile/list" ? profiles : nil
            })
            return await harness.request(resume == nil ? "thread/start" : "thread/resume")?["approvalsReviewer"]
        }
        for mode in ["profile:dev", "custom:workspaceWrite:granular"] {
            #expect(try await reviewer(mode, resume: Harness.threadID) == "user")
            #expect(try await reviewer(mode, resume: nil) == nil)
            #expect(try await reviewer("auto-review:" + mode, resume: Harness.threadID) == "auto_review")
        }
        #expect(try await reviewer("custom:workspaceWrite:never", resume: Harness.threadID) == nil)
    }

    /// Plan hides the mode beneath it, and a resume in the plain one would send the user as reviewer.
    @Test func theReviewerBeneathPlanIsKept() async throws {
        let opened = Harness.threadAnswer(["sandbox": ["type": "workspaceWrite"], "approvalsReviewer": "auto_review",
                                           "approvalPolicy": ["granular": ["rules": true]]])
        let engine = CodexEngine(codexHome: CodexEngineTests.home, transport: { _ in
            ScriptedTransport { method, _ in ["result": method == "thread/start" ? opened : [:]] }
        })
        let controller = await SessionController(engine: engine, request: Self.request {
            $0.permissionMode = CodexModes.plan; $0.previousPermissionMode = "custom:workspaceWrite:granular"
        })
        let reviewed = "auto-review:custom:workspaceWrite:granular"
        await controller.start()
        for _ in 0..<200 where await controller.request.previousPermissionMode != reviewed {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await controller.request.previousPermissionMode == reviewed)
        #expect(await controller.request.permissionMode == CodexModes.plan)
        #expect(await controller.permissionMode == CodexModes.plan)
        await controller.close()
    }

    @Test func customModeIsOfferedAndSentAtOpen() async throws {
        let custom = "custom:workspaceWrite:never"
        let harness = try await Harness.open(Self.request { $0.permissionMode = custom }, thread: [
            "sandbox": ["type": "workspaceWrite"], "approvalPolicy": "never",
        ])
        #expect(await harness.requests("thread/start") == [[
            "cwd": .string(Harness.folder), "sandbox": "workspace-write", "approvalPolicy": "never",
        ]])
        #expect(await harness.log.wait(for: .permissionModeChanged(custom)))
        let catalogs = await harness.log.events.compactMap { if case .catalog(let value) = $0 { value } else { nil } }
        #expect(catalogs.count == 1)
        #expect(catalogs.first?.permissionModes.last == CodexModes.option(forCustom: custom))
        try await harness.session.send(Self.message("one"))
        #expect(await harness.request("turn/start")?.keys == ["threadId", "input", "clientUserMessageId"])
    }

    @Test(arguments: ["acceptEdits", "custom:externalSandbox:never", "profile:not-listed"])
    func unknownModeRefusesToOpen(_ mode: String) async throws {
        for resume in [nil, Harness.threadID] {
            let transport = ScriptedTransport { _, _ in ["result": [:]] }
            await #expect(throws: CodexError.rejected(code: 0, message: "this session has no such permission mode")) {
                _ = try await CodexLiveSession.open(Self.request(resume: resume) { $0.permissionMode = mode },
                                                    connection: CodexConnection(transport: transport))
            }
            let methods = await transport.written.compactMap { $0["method"]?.stringValue }
            #expect(!methods.contains("thread/start") && !methods.contains("thread/resume"))
            await #expect(throws: CodexError.closed) { try await transport.write(Data("{}".utf8)) }
        }
    }

    @Test func modelPagesAreAllRead() async throws {
        let first = try MapperHarness.result("codex-model-list", line: 11)
        let harness = try await Harness.open(answers: { method, params in
            guard method == "model/list" else { return nil }
            guard params["cursor"] != nil else { return ["result": first] }
            return ["result": ["data": [["id": "gpt-9-last", "model": "gpt-9-last"]], "nextCursor": nil]]
        })
        _ = await harness.log.wait { $0.contains { if case .catalog = $0 { true } else { false } } }
        let catalog = await harness.log.events.lazy.compactMap { if case .catalog(let value) = $0 { value } else { nil } }
            .first
        #expect(await harness.requests("model/list").map { $0["cursor"] } == [nil, "2"])
        #expect(catalog?.current.contains { $0.id == "gpt-9-last" } == true)
        #expect(catalog?.current.contains { $0.id == "gpt-6.3-astra" } == true)
    }

    @Test func unansweredListsDoNotStopTheOpen() async throws {
        let lists: Set = ["model/list", "skills/list", "permissionProfile/list", "collaborationMode/list",
                          "config/read", "account/rateLimits/read"]
        let harness = try await Harness.open(answers: { method, _ in
            lists.contains(method) ? ["error": ["code": -32600, "message": "no"]] : nil
        })
        #expect(await harness.log.wait(for: .effortChanged("medium")))
        #expect(await !harness.log.events.contains { if case .catalog = $0 { true } else { false } })
        #expect(await !harness.log.events.contains { if case .failure = $0 { true } else { false } })
    }

    @Test func failedOpenEndsTheServerAndSaysWhy() async throws {
        let transport = ScriptedTransport(exitCode: 1, stderrTail: "config.toml is not valid\n")
        await transport.end()
        await #expect(throws: CodexError.exited(message: "config.toml is not valid")) {
            _ = try await CodexLiveSession.open(Self.request(), connection: CodexConnection(transport: transport))
        }

        let rejecting = ScriptedTransport { method, _ in
            method == "thread/resume" ? ["error": ["code": -32600, "message": "thread not found: x"]] : ["result": [:]]
        }
        await #expect(throws: CodexError.rejected(code: -32600, message: "thread not found: x")) {
            _ = try await CodexLiveSession.open(Self.request(resume: "x"),
                                                connection: CodexConnection(transport: rejecting))
        }
        await #expect(throws: CodexError.closed) { try await rejecting.write(Data("{}".utf8)) }
    }

    @Test func resumeExcludesTurns() async throws {
        let thread = "01a29537-b3ba-7fd0-9c6c-1aaf0e6c7033"
        let (session, transport, log) = try await Self.replay(
            try FixtureReplay.load("codex-resume-omitted-defaults"), Self.request(resume: thread))
        #expect(await Self.written(transport, "thread/resume") == [["threadId": .string(thread), "excludeTurns": true]])
        #expect(await Self.written(transport, "thread/start").isEmpty)

        try await session.send(Self.message("hi"))
        #expect(await log.wait { $0.contains { $0.turnFinished != nil } })
        let expected = try MapperHarness.run("codex-resume-omitted-defaults").events.compactMap(\.turnFinished).first
        #expect(await log.events.compactMap(\.turnFinished).first == expected)
        await session.close()
    }

    @Test func planUsageIsReadOnceAfterOpening() async throws {
        let usage = try MapperHarness.result("codex-rate-limits", line: 8)
        let harness = try await Harness.open(answers: { method, _ in
            method == "account/rateLimits/read" ? ["result": usage] : nil
        })
        #expect(await harness.log.wait { $0.contains { if case .planUsage = $0 { true } else { false } } })
        #expect(await harness.requests("account/rateLimits/read").count == 1)
        #expect(await harness.requests("account/read").isEmpty)
    }

    @Test func changedSkillsRefreshTheCatalog() async throws {
        let harness = try await Harness.open()
        _ = await harness.log.wait { $0.contains { if case .catalog = $0 { true } else { false } } }
        harness.transport.send(["method": "skills/changed", "params": [:]])
        #expect(await harness.request("skills/list", 2) == ["cwds": [.string(Harness.folder)]])
        try await Task.sleep(for: .milliseconds(50))
        let catalogs = await harness.log.events.filter { if case .catalog = $0 { true } else { false } }
        #expect(catalogs.count == 1)
    }

    // MARK: - Sending

    @Test func sendWhileRunningSteers() async throws {
        // Lines 18 and 19 are the capture's deliberate wrong turn id.
        let lines = try FixtureReplay.load("codex-steer-midturn-queue").enumerated()
            .filter { ![18, 19].contains($0.offset + 1) }.map(\.element)
        let (session, transport, log) = try await Self.replay(lines)
        try await session.send(Self.message("first"))
        #expect(await log.wait { $0.contains(where: \.turnStarted) })
        let second = Self.message("second")
        try await session.send(second)
        #expect(await Self.written(transport, "turn/start").count == 1)
        #expect(await Self.written(transport, "turn/steer") == [[
            "threadId": "01a2953d-6846-7392-88b8-f103feeeb2b6", "expectedTurnId": "01a2953d-6877-7710-89b7-874f271ca514",
            "input": [["type": "text", "text": "second"]], "clientUserMessageId": .string(second.id.uuidString),
        ]])
        await session.close()
    }

    @Test func aTurnIsRunningFromItsAnswerOn() async throws {
        let harness = try await Harness.open()
        try await harness.session.send(Self.message("one"))
        try await harness.session.send(Self.message("two"))
        #expect(await harness.requests("turn/steer").map { $0["expectedTurnId"] } == ["turn-1"])
    }

    @Test func steerAfterTheTurnEndedStartsATurn() async throws {
        let harness = try await Harness.open(answers: { method, _ in
            method == "turn/steer" ? ["error": ["code": -32600, "message": "no active turn to steer"]] : nil
        })
        try await harness.session.send(Self.message("one"))
        try await harness.session.perform(.setEffort("high"))
        try await harness.session.send(Self.message("two"))
        let turns = await harness.requests("turn/start")
        #expect(turns.count == 2)
        #expect(turns.last?["input"] == [["type": "text", "text": "two"]])
        #expect(turns.last?["effort"] == "high")
    }

    @Test func imagesGoAsLocalImages() async throws {
        let harness = try await Harness.open()
        let image = Attachment(kind: .image, name: "a.png", mediaType: "image/png",
                               fileURL: URL(fileURLWithPath: "/tmp/a.png"), data: Data([1]))
        try await harness.session.send(UserInput(text: "look", attachments: [image]))
        #expect(await harness.request("turn/start")?["input"]
            == [["type": "text", "text": "look"], ["type": "localImage", "path": "/tmp/a.png"]])
        await harness.startTurn("turn-1")
        await harness.finishTurn("turn-1")
        try await harness.session.send(UserInput(text: "", attachments: [image]))
        #expect(await harness.request("turn/start", 2)?["input"] == [["type": "localImage", "path": "/tmp/a.png"]])
    }

    @Test func slashCompactAndReviewUseMethods() async throws {
        let thread = "01a2953e-d9d3-77a3-95db-6c5adbbea3a2"
        let (session, transport, log) = try await Self.replay(
            try Self.opened("codex-compact", thread: thread) + FixtureReplay.load("codex-review"))
        try await session.send(Self.message("/compact"))
        #expect(await log.wait { $0.contains(.compacted) && $0.compactMap(\.turnFinished).count == 1 })
        try await session.send(Self.message("/review"))
        #expect(await log.wait { $0.compactMap(\.turnFinished).count == 2 })
        #expect(await Self.written(transport, "thread/compact/start") == [["threadId": .string(thread)]])
        #expect(await Self.written(transport, "review/start")
            == [["threadId": .string(thread), "target": ["type": "uncommittedChanges"]]])
        #expect(await Self.written(transport, "turn/start").isEmpty)
        await session.close()

        let harness = try await Harness.open()
        try await harness.session.send(Self.message("/review only the parser"))
        #expect(await harness.request("review/start")?["target"]
            == ["type": "custom", "instructions": "only the parser"])
    }

    @Test func pendingSettingsReachAReview() async throws {
        let harness = try await Harness.open(Self.request { $0.effort = "high" })
        try await harness.session.send(Self.message("/review"))
        #expect(await harness.requests("thread/settings/update").first?["effort"] == "high")
    }

    @Test func skillCommandSendsSkillItem() async throws {
        let captured = try #require(try FixtureReplay.load("codex-skill-invocation").first?.params["input"])
        let skill = try #require(captured[1])
        let harness = try await Harness.open(answers: { method, _ in
            method == "skills/list" ? ["result": ["data": [["cwd": .string(Harness.folder), "skills": [
                ["name": "shout-word", "description": "", "path": skill["path"] ?? .null, "enabled": true],
            ]]]]] : nil
        })
        try await harness.session.send(Self.message("/shout-word"))
        #expect(await harness.request("turn/start")?["input"] == captured)
        await harness.startTurn("turn-1")
        await harness.finishTurn("turn-1")
        try await harness.session.send(Self.message("/shout-word loudly, please"))
        #expect(await harness.request("turn/start", 2)?["input"]
            == [["type": "text", "text": "$shout-word loudly, please"], skill])
        await harness.startTurn("turn-2")
        await harness.finishTurn("turn-2")
        try await harness.session.send(Self.message("/no-such-skill x"))
        #expect(await harness.request("turn/start", 3)?["input"] == [["type": "text", "text": "/no-such-skill x"]])
    }

    private static func withSkills(_ names: [String]) async throws -> Harness {
        try await Harness.open(answers: { method, _ in
            method == "skills/list" ? ["result": ["data": [["cwd": .string(Harness.folder), "skills": .array(names.map {
                ["name": .string($0), "description": "", "path": .string("/skills/\($0)/SKILL.md"), "enabled": true]
            })]]]] : nil
        })
    }

    private static func skillItem(_ name: String) -> JSONValue {
        ["type": "skill", "name": .string(name), "path": .string("/skills/\(name)/SKILL.md")]
    }

    /// The input of the turn that `text` starts on a server with the skills `probe`, `probe-word` and `review`.
    private static func sentInput(_ text: String, attachments: [ShuttleCore.Attachment] = []) async throws
        -> JSONValue? {
        let harness = try await withSkills(["probe", "probe-word", "review"])
        try await harness.session.send(UserInput(text: text, attachments: attachments))
        let input = await harness.request("turn/start")?["input"]
        await harness.session.close()
        return input
    }

    @Test func aSkillInMidSentenceIsNamedToTheServer() async throws {
        #expect(try await Self.sentInput("fix it with /probe please")
            == [["type": "text", "text": "fix it with $probe please"], Self.skillItem("probe")])
    }

    @Test func twoSkillsGiveTwoItems() async throws {
        #expect(try await Self.sentInput("first /probe-word,\nthen  /probe.")
            == [["type": "text", "text": "first $probe-word,\nthen  $probe."],
                Self.skillItem("probe-word"), Self.skillItem("probe")])
    }

    @Test func oneSkillTwiceGivesOneItem() async throws {
        #expect(try await Self.sentInput("/probe this and /probe that")
            == [["type": "text", "text": "$probe this and $probe that"], Self.skillItem("probe")])
    }

    @Test func anUnknownNameIsLeftAlone() async throws {
        for text in ["look at /Users/chris/probe and /probes", "then /review it", "then /compact it"] {
            #expect(try await Self.sentInput(text) == [["type": "text", "text": .string(text)]])
        }
    }

    @Test func anAttachedPathIsNoSkill() async throws {
        let file = ShuttleCore.Attachment(kind: .file, name: "probe", mediaType: nil,
                                          fileURL: URL(fileURLWithPath: "/probe"), data: nil)
        #expect(try await Self.sentInput("read it", attachments: [file])
            == [["type": "text", "text": "read it\n/probe"]])
    }

    // MARK: - Commands while a turn runs

    /// A server that answers `turn/start` with ids of its own; the commands name no turn, as `thread/compact/start`.
    private static func running(_ answers: @escaping ScriptedTransport.Answer = { _, _ in nil }) async throws -> Harness {
        let harness = try await Harness.open(answers: answers)
        try await harness.session.send(message("one"))
        await harness.startTurn("turn-1")
        return harness
    }

    private static func sentTexts(_ harness: Harness) async -> [String] {
        await harness.transport.written.compactMap { line in
            switch line["method"]?.stringValue {
            case "thread/compact/start": "/compact"
            case "review/start": "/review"
            case "turn/start", "turn/steer": line["params"]?["input"]?[0]?["text"]?.stringValue
            default: nil
            }
        }
    }

    @Test func commandsWaitForTheRunningTurn() async throws {
        for text in ["/compact", "/review"] {
            let harness = try await Self.running()
            let command = Self.message(text)
            try await harness.session.send(command)
            #expect(await harness.log.wait(for: .userMessage(id: command.id, delivery: .queued)))
            #expect(await Self.sentTexts(harness) == ["one"])
            await harness.finishTurn("turn-1")
            #expect(await harness.request(text == "/compact" ? "thread/compact/start" : "review/start") != nil)
            let events = await harness.log.events
            let finished = try #require(events.firstIndex { $0.turnFinished?.outcome == .completed })
            let started = try #require(events.firstIndex(of: .userMessage(id: command.id, delivery: .started)))
            #expect(finished < started)
        }
    }

    @Test func messagesBehindAHeldCommandKeepTheirOrder() async throws {
        let harness = try await Self.running()
        for text in ["/compact", "two", "three", "/review", "four"] {
            try await harness.session.send(Self.message(text))
        }
        #expect(await Self.sentTexts(harness) == ["one"])
        await harness.finishTurn("turn-1")
        _ = await harness.request("thread/compact/start")
        // Sent before the compaction's turn has started, so nothing may steer or start one yet.
        try await Task.sleep(for: .milliseconds(50))
        #expect(await Self.sentTexts(harness) == ["one", "/compact"])
        await harness.startTurn("compaction")
        await harness.finishTurn("compaction")
        #expect(await harness.request("turn/steer") != nil)
        #expect(await Self.sentTexts(harness) == ["one", "/compact", "two", "three"])
        await harness.startTurn("turn-2")
        await harness.finishTurn("turn-2")
        _ = await harness.request("review/start")
        await harness.startTurn("review")
        #expect(await Self.sentTexts(harness) == ["one", "/compact", "two", "three", "/review"])
        await harness.finishTurn("review")
        #expect(await harness.request("turn/start", 3) != nil)
        #expect(await Self.sentTexts(harness) == ["one", "/compact", "two", "three", "/review", "four"])
    }

    @Test func aMessageDuringACommandsTurnWaitsForIt() async throws {
        let harness = try await Harness.open()
        try await harness.session.send(Self.message("/compact"))
        let input = Self.message("two")
        try await harness.session.send(input)
        #expect(await harness.log.wait(for: .userMessage(id: input.id, delivery: .queued)))
        await harness.startTurn("compaction")
        #expect(await Self.sentTexts(harness) == ["/compact"])
        await harness.finishTurn("compaction")
        #expect(await harness.request("turn/start") != nil)
    }

    @MainActor @Test func aTurnOfSeveralHeldMessagesBelongsToTheFirst() async throws {
        let harness = try await Self.running { method, _ in method == "turn/steer" ? [:] : nil }
        try await harness.session.send(Self.message("/compact"))
        let held = ["two", "three", "four"].map(Self.message)
        for input in held { try await harness.session.send(input) }
        await harness.finishTurn("turn-1")
        _ = await harness.request("thread/compact/start")
        await harness.startTurn("compaction")
        await harness.finishTurn("compaction")

        #expect(await harness.request("turn/steer") != nil)
        await harness.startTurn("turn-2")
        for count in 1...2 {
            #expect(await harness.request("turn/steer", count) != nil)
            let id = await harness.transport.written.last { $0["method"] == "turn/steer" }?["id"]
            harness.transport.send(["id": id ?? .null, "result": [:]])
        }
        for input in held {
            harness.item(["type": "userMessage", "id": .string(UUID().uuidString),
                          "clientId": .string(input.id.uuidString)], turn: "turn-2", completed: false)
            #expect(await harness.log.wait(for: .userMessage(id: input.id, delivery: .started)))
        }
        await harness.finishTurn("turn-2")

        let model = SessionModel()
        for event in await harness.log.events { model.apply(event) }
        #expect(model.turns.last?.userMessageID == held[0].id)
        #expect(model.queuedMessageIDs.isEmpty)
    }

    @Test func aHeldCommandGoesOutAfterAnInterrupt() async throws {
        let harness = try await Self.running()
        try await harness.session.send(Self.message("/compact"))
        try await harness.session.perform(.interrupt)
        #expect(await harness.requests("thread/compact/start").isEmpty)
        await harness.finishTurn("turn-1", status: "interrupted")
        #expect(await harness.request("thread/compact/start") != nil)
    }

    @Test func heldMessagesEndWithTheSession() async throws {
        let closed = try await Self.running()
        try await closed.session.send(Self.message("/compact"))
        await closed.session.close()
        #expect(await closed.requests("thread/compact/start").isEmpty)

        let ended = try await Self.running()
        try await ended.session.send(Self.message("/compact"))
        await ended.transport.end()
        #expect(await ended.log.waitUntilFinished())
        #expect(await ended.requests("thread/compact/start").isEmpty)
        #expect(await ended.log.events.last == .ended(exitCode: 0))
    }

    @Test func aRejectedHeldCommandLetsTheNextOneGo() async throws {
        let harness = try await Self.running { method, _ in
            method == "thread/compact/start" ? ["error": ["code": -32600, "message": "no"]] : nil
        }
        try await harness.session.send(Self.message("/compact"))
        try await harness.session.send(Self.message("two"))
        await harness.finishTurn("turn-1")
        #expect(await harness.log.wait(for: .failure(message: "Codex did not accept the request: no")))
        #expect(await harness.request("turn/start", 2)?["input"] == [["type": "text", "text": "two"]])
    }

    @Test func anAnswerWaitsForACommandAndOutlivesItsRejection() async throws {
        let harness = try await Harness.open(answers: { method, _ in method == "thread/compact/start" ? [:] : nil })
        let card = try await Self.askQuestions(harness)
        let session = harness.session
        let command = Task { try await session.send(Self.message("/compact")) }
        _ = await harness.request("thread/compact/start")
        let answer = Task { try await session.respond(to: card, with: .answer(["Greeting word": ["Howdy"]])) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await harness.requests("turn/start").count == 1)
        let id = await harness.transport.written.last { $0["method"] == "thread/compact/start" }?["id"]
        harness.transport.send(["id": id ?? .null, "error": ["code": -32600, "message": "no"]])
        await #expect(throws: CodexError.rejected(code: -32600, message: "no")) { try await command.value }
        try await answer.value
        #expect(await harness.request("turn/start", 2)?["toolOutput"] != nil)
    }

    /// The approved plan's turn starts first; the command would end it.
    @Test func aHeldCommandWaitsForAnApprovedPlan() async throws {
        let harness = try await Harness.open(thread: ["collaborationMode": ["mode": "plan"]])
        let card = try await Self.showPlan(harness)
        let session = harness.session
        try await session.send(Self.message("/compact"))
        let approval = Task { try await session.respond(to: card, with: .allow) }
        try await Task.sleep(for: .milliseconds(50))
        await harness.finishTurn("turn-1")
        try await approval.value
        #expect(await Self.sentTexts(harness) == ["plan it", "Implement the plan."])
        await harness.startTurn("turn-2")
        await harness.finishTurn("turn-2")
        #expect(await harness.request("thread/compact/start") != nil)
    }

    // MARK: - Settings

    @Test func settingsWaitForTheNextTurnWhileRunning() async throws {
        let harness = try await Harness.open()
        try await harness.session.send(Self.message("one"))
        await harness.startTurn("turn-1")
        try await harness.session.perform(.setModel("gpt-6-luna"))
        try await harness.session.perform(.setEffort("high"))
        try await harness.session.perform(.setFastMode(true))
        try await harness.session.perform(.setPermissionMode(CodexModes.workspace))
        try await harness.session.perform(.setExtraFolders([URL(fileURLWithPath: "/tmp/extra")]))
        #expect(await harness.requests("thread/settings/update").isEmpty)
        #expect(await harness.log.wait(for: .permissionModeChanged(CodexModes.workspace)))
        #expect(await harness.log.events.contains(.effortChanged("high")))
        await harness.finishTurn("turn-1")

        try await harness.session.send(Self.message("two"))
        let turn = try #require(await harness.request("turn/start", 2))
        #expect(turn["model"] == "gpt-6-luna")
        #expect(turn["effort"] == "high")
        #expect(turn["serviceTier"] == "priority")
        #expect(turn["runtimeWorkspaceRoots"] == [.string(Harness.folder), "/tmp/extra"])
        #expect(turn["approvalPolicy"] == "on-request")
        #expect(turn["sandboxPolicy"] == ["type": "workspaceWrite", "networkAccess": true,
                                          "writableRoots": ["/tmp/configured", "/tmp/extra"]])
        #expect(turn["collaborationMode"]?["settings"]?["model"] == "gpt-6-luna")
        #expect(turn["collaborationMode"]?["settings"]?["reasoning_effort"] == "high")

        await harness.startTurn("turn-2")
        await harness.finishTurn("turn-2")
        try await harness.session.send(Self.message("three"))
        #expect(await harness.request("turn/start", 3)?.keys == ["threadId", "input", "clientUserMessageId"])
    }

    @Test func rejectedTurnKeepsTheSettingsForTheNextOne() async throws {
        let harness = try await Harness.open(Self.request { $0.effort = "high" }, answers: { method, params in
            method == "turn/start" && params["input"]?[0]?["text"] == "bad"
                ? ["error": ["code": -32600, "message": "no"]] : nil
        })
        await #expect(throws: CodexError.rejected(code: -32600, message: "no")) {
            try await harness.session.send(Self.message("bad"))
        }
        try await harness.session.send(Self.message("good"))
        #expect(await harness.requests("turn/start").map { $0["effort"] } == ["high", "high"])
    }

    @Test func idleSettingsUpdateAtOnce() async throws {
        let harness = try await Harness.open()
        try await harness.session.perform(.setModel("gpt-6-luna"))
        try await harness.session.perform(.setPermissionMode(CodexModes.workspace))
        try await harness.session.perform(.setFastMode(false))
        let updates = await harness.requests("thread/settings/update")
        #expect(updates.count == 3)
        #expect(updates[0] == ["threadId": .string(Harness.threadID), "model": "gpt-6-luna"])
        // The server has not reported the new model yet; the mode must not bring the old one back.
        #expect(updates[1]["collaborationMode"]?["settings"]?["model"] == "gpt-6-luna")
        #expect(updates[1]["sandboxPolicy"]?["networkAccess"] == true)
        #expect(updates[2] == ["threadId": .string(Harness.threadID), "serviceTier": .null])
    }

    private static func environments(_ extras: String...) -> JSONValue {
        [["environmentId": "local", "cwd": .string(Harness.folder),
          "runtimeWorkspaceRoots": .array([.string(Harness.folder)] + extras.map(JSONValue.string))]]
    }

    private static func workspaceThread(_ extras: String..., roots: [String]? = nil) -> [String: JSONValue] {
        ["sandbox": ["type": "workspaceWrite", "networkAccess": true,
                     "writableRoots": .array((roots ?? extras).map(JSONValue.string))],
         "runtimeWorkspaceRoots": .array([.string(Harness.folder)] + extras.map(JSONValue.string))]
    }

    private static func folders(_ paths: String...) -> [URL] { paths.map { URL(fileURLWithPath: $0) } }

    @Test func idleFolderChangeIsSentAtOnce() async throws {
        let harness = try await Harness.open()
        try await harness.session.perform(.setExtraFolders(Self.folders("/tmp/extra")))
        // Read only has no writable roots to change.
        #expect(await harness.requests("thread/settings/update") == [[
            "threadId": .string(Harness.threadID), "environments": Self.environments("/tmp/extra"),
        ]])
        try await harness.session.send(Self.message("one"))
        #expect(await harness.request("turn/start")?.keys == ["threadId", "input", "clientUserMessageId"])
    }

    @Test func removedFolderLeavesThePolicy() async throws {
        let harness = try await Harness.open(thread: Self.workspaceThread(
            "/tmp/a", "/tmp/b", roots: ["/tmp/configured", "/tmp/a", "/tmp/b"]))
        // Neither is reported between the two, so the second builds on what the first sent.
        try await harness.session.perform(.setExtraFolders(Self.folders("/tmp/b", "/tmp/c")))
        try await harness.session.perform(.setExtraFolders([]))
        #expect(await harness.requests("thread/settings/update") == [
            ["threadId": .string(Harness.threadID), "environments": Self.environments("/tmp/b", "/tmp/c"),
             "sandboxPolicy": ["type": "workspaceWrite", "networkAccess": true,
                               "writableRoots": ["/tmp/configured", "/tmp/b", "/tmp/c"]]],
            ["threadId": .string(Harness.threadID), "environments": Self.environments(),
             "sandboxPolicy": ["type": "workspaceWrite", "networkAccess": true, "writableRoots": ["/tmp/configured"]]],
        ])
        // The reported policy goes back with a mode of the same sandbox and must not bring them along.
        try await harness.session.perform(.setPermissionMode(CodexModes.autoReview))
        #expect(await harness.requests("thread/settings/update").last?["sandboxPolicy"]?["writableRoots"]
            == ["/tmp/configured"])
    }

    @Test func aFolderRemovedDuringATurnLeavesThePolicyWithTheNextOne() async throws {
        for mode in [nil, CodexModes.autoReview] {
            let harness = try await Harness.open(thread: Self.workspaceThread("/tmp/a", "/tmp/b"))
            try await harness.session.send(Self.message("one"))
            await harness.startTurn("turn-1")
            try await harness.session.perform(.setExtraFolders(Self.folders("/tmp/b")))
            if let mode { try await harness.session.perform(.setPermissionMode(mode)) }
            #expect(await harness.requests("thread/settings/update").isEmpty)
            #expect(await harness.log.wait(for: .extraFoldersChanged(Self.folders("/tmp/b"))))
            await harness.finishTurn("turn-1")
            try await harness.session.send(Self.message("two"))
            let turn = try #require(await harness.request("turn/start", 2))
            #expect(turn["runtimeWorkspaceRoots"] == [.string(Harness.folder), "/tmp/b"])
            #expect(turn["sandboxPolicy"] == ["type": "workspaceWrite", "networkAccess": true,
                                              "writableRoots": ["/tmp/b"]])
            #expect(turn["environments"] == nil)
        }
    }

    /// Plan alone would say nothing of the sandbox picked just before it.
    @Test func planPickedAfterAnotherModeKeepsThatMode() async throws {
        let running = try await Harness.open(thread: Self.workspaceThread("/tmp/a"))
        try await running.session.send(Self.message("one"))
        await running.startTurn("turn-1")
        try await running.session.perform(.setPermissionMode(CodexModes.readOnly))
        try await running.session.perform(.setPermissionMode(CodexModes.plan))
        #expect(await running.log.wait(for: .permissionModeChanged(CodexModes.plan)))
        await running.finishTurn("turn-1")
        try await running.session.send(Self.message("two"))
        let turn = try #require(await running.request("turn/start", 2))
        #expect(turn["collaborationMode"]?["mode"] == "plan")
        #expect(turn["sandboxPolicy"] == ["type": "readOnly"])
        #expect(turn["approvalPolicy"] == "on-request")

        // Idle, and neither pick is reported yet when the folder goes out.
        let idle = try await Harness.open(thread: Self.workspaceThread("/tmp/a"))
        try await idle.session.perform(.setPermissionMode(CodexModes.readOnly))
        try await idle.session.perform(.setPermissionMode(CodexModes.plan))
        try await idle.session.perform(.setExtraFolders([]))
        #expect(await idle.requests("thread/settings/update").map(\.keys).suffix(2)
            == [["threadId", "collaborationMode"], ["threadId", "environments"]])
    }

    @Test func aPlanIsImplementedInTheModePickedUnderIt() async throws {
        let harness = try await Harness.open(thread: Self.workspaceThread("/tmp/a").merging([
            "collaborationMode": ["mode": "plan"],
        ]) { $1 })
        let card = try await Self.showPlan(harness)
        await harness.finishTurn("turn-1")
        try await harness.session.perform(.setPermissionMode(CodexModes.readOnly))
        try await harness.session.perform(.setPermissionMode(CodexModes.plan))
        try await harness.session.respond(to: card, with: .allowAndSetMode(CodexModes.workspace))
        let turn = try #require(await harness.request("turn/start", 2))
        #expect(turn["sandboxPolicy"]?["type"] == "readOnly")
        #expect(turn["collaborationMode"]?["mode"] == "default")
    }

    @Test func aPlanIsImplementedInTheReportedModeUnderIt() async throws {
        let harness = try await Harness.open(thread: Self.workspaceThread("/tmp/a").merging([
            "collaborationMode": ["mode": "plan"],
        ]) { $1 })
        let card = try await Self.showPlan(harness)
        await harness.finishTurn("turn-1")
        harness.notify("thread/settings/updated", ["threadSettings": CodexSessionHarness.threadAnswer([
            "collaborationMode": ["mode": "plan"], "model": "reported",
        ])])
        #expect(await harness.log.wait(for: .modelChanged("reported")))
        try await harness.session.respond(to: card, with: .allowAndSetMode(CodexModes.workspace))
        #expect(await harness.request("turn/start", 2)?["sandboxPolicy"]?["type"] == "readOnly")
    }

    // MARK: - Folders removed while the session was closed

    private static func reopen(dropped: [String], extra: [String] = [], thread: [String: JSONValue],
                               answers: @escaping ScriptedTransport.Answer = { _, _ in nil }) async throws -> Harness {
        try await Harness.open(request(resume: Harness.threadID) {
            $0.droppedFolders = dropped.map { URL(fileURLWithPath: $0) }
            $0.extraFolders = extra.map { URL(fileURLWithPath: $0) }
        }, thread: thread, answers: answers)
    }

    /// Only the folders named on a resume last; an empty list without a removal says nothing.
    @Test func aDroppedFolderIsLeftOutOfTheResume() async throws {
        for (dropped, extra, roots) in [
            (["/tmp/b"], ["/tmp/a"], [.string(Harness.folder), "/tmp/a"]),
            (["/tmp/b"], [], [.string(Harness.folder)]), ([], [], nil),
        ] as [([String], [String], JSONValue?)] {
            let harness = try await Self.reopen(dropped: dropped, extra: extra, thread: [:])
            #expect(await harness.requests("thread/resume").map { $0["runtimeWorkspaceRoots"] } == [roots])
            #expect(await harness.requests("thread/settings/update").isEmpty)
        }
    }

    /// Without the `cwd` the thread comes back in the folder that is gone.
    @Test func aThreadWhoseWorktreeIsGoneResumesInTheMainFolder() async throws {
        let harness = try await Harness.open(Self.request(resume: Harness.threadID) {
            $0.standInFolder = URL(fileURLWithPath: "/tmp/main")
        }, thread: [:])
        #expect(await harness.requests("thread/resume").map { $0["cwd"] } == ["/tmp/main"])
    }

    /// For what the resume leaves behind.
    @Test func aDroppedFolderTheAnswerStillHasIsTakenOut() async throws {
        let harness = try await Self.reopen(dropped: ["/tmp/b/"], thread: Self.workspaceThread(
            "/tmp/a", "/tmp/b", roots: ["/tmp/configured", "/tmp/a", "/tmp/b"]))
        #expect(await harness.requests("thread/settings/update") == [[
            "threadId": .string(Harness.threadID), "environments": Self.environments("/tmp/a"),
            "sandboxPolicy": ["type": "workspaceWrite", "networkAccess": true,
                              "writableRoots": ["/tmp/configured", "/tmp/a"]],
        ]])
        #expect(await harness.log.wait(for: .extraFoldersChanged(Self.folders("/tmp/a"))))
        #expect(await harness.log.events.compactMap(\.extraFolders).count == 1)
        // What follows builds on the shorter list.
        try await harness.session.perform(.setPermissionMode(CodexModes.autoReview))
        #expect(await harness.requests("thread/settings/update").last?["sandboxPolicy"]?["writableRoots"]
            == ["/tmp/configured", "/tmp/a"])
    }

    /// The resume already narrowed the folders to the requested ones; the policy still names the other.
    @Test func aDroppedFolderLeavesAPinnedPolicyToo() async throws {
        let harness = try await Self.reopen(dropped: ["/tmp/b"], extra: ["/tmp/a"],
                                            thread: Self.workspaceThread("/tmp/a", roots: ["/tmp/a", "/tmp/b"]))
        #expect(await harness.requests("thread/settings/update").map { $0["sandboxPolicy"]?["writableRoots"] }
            == [["/tmp/a"]])
        #expect(await harness.requests("thread/settings/update").first?["environments"]
            == Self.environments("/tmp/a"))
    }

    @Test func aDroppedFolderTheThreadDoesNotHaveSendsNothing() async throws {
        for (dropped, extra) in [(["/tmp/b"], [String]()), (["/tmp/a"], ["/tmp/a"])] {
            let harness = try await Self.reopen(dropped: dropped, extra: extra,
                                                thread: Self.workspaceThread("/tmp/a"))
            #expect(await harness.requests("thread/settings/update").isEmpty)
        }
    }

    @Test func aDroppedFolderWithoutAWorkspacePolicySendsOnlyTheFolders() async throws {
        let readOnly: [String: JSONValue] = ["runtimeWorkspaceRoots": [.string(Harness.folder), "/tmp/b"]]
        let profile = Self.workspaceThread("/tmp/b").merging(["activePermissionProfile": ["id": "reviewers"]]) { $1 }
        for thread in [readOnly, profile] {
            let harness = try await Self.reopen(dropped: ["/tmp/b"], thread: thread)
            #expect(await harness.requests("thread/settings/update") == [[
                "threadId": .string(Harness.threadID), "environments": Self.environments(),
            ]])
        }
    }

    @Test func aDroppedFolderThatStaysFailsTheOpen() async throws {
        await #expect(throws: CodexError.rejected(code: -32600, message: "no")) {
            _ = try await Self.reopen(dropped: ["/tmp/b"], thread: Self.workspaceThread("/tmp/b")) { method, _ in
                method == "thread/settings/update" ? ["error": ["code": -32600, "message": "no"]] : nil
            }
        }
    }

    /// The reported policy is still Workspace's when the folder goes out.
    @Test func aFolderChangeNeverUndoesAnUnreportedMode() async throws {
        let harness = try await Harness.open(thread: Self.workspaceThread("/tmp/a"))
        try await harness.session.perform(.setPermissionMode(CodexModes.readOnly))
        try await harness.session.perform(.setExtraFolders([]))
        #expect(await harness.requests("thread/settings/update").last?.keys == ["threadId", "environments"])
    }

    /// A sandbox policy would take the place of the user's own profile.
    @Test func aFolderChangeKeepsTheActiveProfile() async throws {
        let harness = try await Harness.open(thread: Self.workspaceThread("/tmp/a").merging([
            "activePermissionProfile": ["id": "reviewers"],
        ]) { $1 })
        try await harness.session.perform(.setExtraFolders([]))
        #expect(await harness.requests("thread/settings/update").last?.keys == ["threadId", "environments"])
    }

    @Test func reportedEnvironmentsKeepTheirIDs() async throws {
        let harness = try await Harness.open(thread: ["thread": [
            "id": .string(Harness.threadID), "environments": [
                ["environmentId": "box", "cwd": .string(Harness.folder),
                 "runtimeWorkspaceRoots": [.string(Harness.folder)]],
                ["environmentId": "second", "cwd": "/srv", "runtimeWorkspaceRoots": ["/srv"]],
            ],
        ]])
        try await harness.session.perform(.setExtraFolders(Self.folders("/tmp/extra")))
        #expect(await harness.requests("thread/settings/update").first?["environments"] == [
            ["environmentId": "box", "cwd": .string(Harness.folder),
             "runtimeWorkspaceRoots": [.string(Harness.folder), "/tmp/extra"]],
            ["environmentId": "second", "cwd": "/srv", "runtimeWorkspaceRoots": ["/srv"]],
        ])
    }

    @Test func unknownModeIsRefused() async throws {
        let harness = try await Harness.open()
        await #expect(throws: CodexError.self) {
            try await harness.session.perform(.setPermissionMode("acceptEdits"))
        }
        #expect(await harness.requests("thread/settings/update").isEmpty)
    }

    // MARK: - Interrupt and tasks

    @Test func interruptNamesTheRunningTurn() async throws {
        let harness = try await Harness.open()
        try await harness.session.perform(.interrupt)
        #expect(await harness.requests("turn/interrupt").isEmpty)
        try await harness.session.send(Self.message("one"))
        try await harness.session.perform(.interrupt)
        #expect(await harness.requests("turn/interrupt")
            == [["threadId": .string(Harness.threadID), "turnId": "turn-1"]])
    }

    @Test func stopInterruptsRunningChildren() async throws {
        let harness = try await Harness.open(answers: { method, params in
            method == "turn/interrupt" && params["threadId"] == "gone"
                ? ["error": ["code": -32600, "message": "no active turn to interrupt"]] : nil
        })
        try await harness.session.send(Self.message("one"))
        await harness.startTurn("turn-1")
        for child in ["gone", "kid", "done"] { await CodexSubagentApprovalTests.startChild(child, harness) }
        harness.notify("turn/completed", ["threadId": "done", "turn": ["id": "done-turn", "status": "completed"]])
        harness.request(id: 3, "item/commandExecution/requestApproval", ["threadId": "kid", "command": "ls"])
        _ = await harness.card { $0.id == "3" }

        try await harness.session.perform(.interrupt)
        let interrupts = await harness.requests("turn/interrupt")
        #expect(interrupts.first == ["threadId": .string(Harness.threadID), "turnId": "turn-1"])
        #expect(Set(interrupts.dropFirst()) == [["threadId": "gone", "turnId": "gone-turn"],
                                                ["threadId": "kid", "turnId": "kid-turn"]])
        #expect(interrupts.count == 3)

        await harness.finishTurn("turn-1", status: "interrupted")
        harness.notify("turn/completed", ["threadId": "kid", "turn": ["id": "kid-turn", "status": "interrupted"]])
        #expect(await harness.log.wait(for: .approvalWithdrawn(id: "3")))
    }

    @Test func aFailedStopOfTheTurnStillStopsTheChildren() async throws {
        let harness = try await Harness.open(answers: { method, params in
            method == "turn/interrupt" && params["threadId"] != "kid"
                ? ["error": ["code": -32600, "message": "busy"]] : nil
        })
        try await harness.session.send(Self.message("one"))
        await harness.startTurn("turn-1")
        await CodexSubagentApprovalTests.startChild("kid", harness)
        await #expect(throws: CodexError.rejected(code: -32600, message: "busy")) {
            try await harness.session.perform(.interrupt)
        }
        #expect(await harness.requests("turn/interrupt").last?["threadId"] == "kid")
    }

    @Test func stopTaskTerminatesProcess() async throws {
        let (session, transport, log) = try await Self.replay(
            try FixtureReplay.load("codex-background-terminal-terminate-one"))
        try await session.send(Self.message("start two"))
        #expect(await log.wait { $0.compactMap(\.taskStarted).count == 2 })
        let task = "exec-7ae5a687-35b0-4c7b-ad93-4471837e9bda"
        try await session.perform(.stopTask(id: task))
        #expect(await Self.written(transport, "thread/backgroundTerminals/terminate")
            == [["threadId": "01a29553-e16e-7673-a493-16acc27f6de9", "processId": "22206"]])
        #expect(await log.wait { $0.contains { $0.taskFinished?.id == task } })
        let events = await log.events
        #expect(events.compactMap(\.taskFinished).filter { $0.id == task }.map(\.status) == [.stopped])
        #expect(events.compactMap(\.toolResult).filter { $0.toolCallID == task }.map(\.isError) == [false])
        // The capture's second answer is `terminated: false`.
        try await session.perform(.stopTask(id: task))
        await #expect(throws: CodexError.self) { try await session.perform(.stopTask(id: "no-such-task")) }
        await session.close()
    }

    @Test(arguments: [(["result": ["terminated": true]], TaskStatus.stopped),
                      (["result": ["terminated": false]], .failed),
                      (["error": ["code": -32600, "message": "no"]], .failed)] as [([String: JSONValue], TaskStatus)])
    func completionReadBeforeTheStopAnswerWaitsForIt(answer: [String: JSONValue], status: TaskStatus) async throws {
        let harness = try await Harness.open { method, _ in
            method == "thread/backgroundTerminals/terminate" ? [:] : nil
        }
        let command: [String: JSONValue] = ["type": "commandExecution", "id": "exec-1", "processId": "11",
                                            "command": "sleep 60"]
        try await harness.session.send(Self.message("one"))
        await harness.startTurn("turn-1")
        harness.item(.object(command), turn: "turn-1", completed: false)
        await harness.finishTurn("turn-1")

        let session = harness.session
        let stop = Task { try await session.perform(.stopTask(id: "exec-1")) }
        #expect(await harness.request("thread/backgroundTerminals/terminate") != nil)
        harness.item(.object(command.merging(["status": "failed", "exitCode": 137]) { $1 }), turn: "turn-1",
                     completed: true)
        await harness.startTurn("turn-2")
        #expect(await harness.log.events.compactMap(\.taskFinished).isEmpty)

        let id = try #require(await harness.transport.written.last {
            $0["method"] == "thread/backgroundTerminals/terminate"
        }?["id"])
        harness.transport.send(.object(answer.merging(["id": id]) { $1 }))
        _ = await stop.result
        #expect(await harness.log.wait { $0.contains { $0.taskFinished != nil } })
        let events = await harness.log.events
        #expect(events.compactMap(\.taskFinished).map(\.status) == [status])
        #expect(events.compactMap(\.toolResult).map(\.isError) == [status == .failed])
    }

    // MARK: - Approvals

    private static let command: [String: JSONValue] = ["itemId": "exec-1", "command": "/bin/zsh -lc 'touch a'"]

    @Test func approvalDecisionsMapToWire() async throws {
        let decisions: [(ApprovalDecision, JSONValue)] = [
            (.allow, "accept"), (.allowForSession, "acceptForSession"),
            (.deny(message: nil, interrupt: false), "decline"), (.deny(message: nil, interrupt: true), "cancel"),
        ]
        let harness = try await Harness.open()
        for (index, (decision, wire)) in decisions.enumerated() {
            for (offset, method) in ["item/commandExecution/requestApproval", "item/fileChange/requestApproval"]
                .enumerated() {
                let id = index * 2 + offset
                harness.request(id: .number(Double(id)), method, Self.command)
                #expect(await harness.card { $0.id == String(id) } == String(id))
                try await harness.session.respond(to: String(id), with: decision)
                #expect(await harness.reply(to: .number(Double(id)))?["result"] == ["decision": wire])
            }
        }
        await #expect(throws: ApprovalNotPending.self) { try await harness.session.respond(to: "0", with: .allow) }
        await #expect(throws: ApprovalNotPending.self) { try await harness.session.respond(to: "99", with: .allow) }
        #expect(await harness.requests("turn/start").isEmpty)
    }

    @Test func permissionRequestsAreGrantedAsAsked() async throws {
        let harness = try await Harness.open()
        let asked: JSONValue = ["network": ["enabled": true], "fileSystem": nil]
        let decisions: [(ApprovalDecision, JSONValue)] = [
            (.allow, ["permissions": asked, "scope": "turn"]),
            (.allowForSession, ["permissions": asked, "scope": "session"]),
            (.deny(message: nil, interrupt: false), ["permissions": [:], "scope": "turn"]),
        ]
        for (id, (decision, result)) in decisions.enumerated() {
            harness.request(id: .number(Double(id)), "item/permissions/requestApproval",
                            ["itemId": "exec-1", "permissions": asked])
            _ = await harness.card { $0.id == String(id) }
            try await harness.session.respond(to: String(id), with: decision)
            #expect(await harness.reply(to: .number(Double(id)))?["result"] == result)
        }
    }

    private static func openWithoutFolder() async throws -> Harness {
        try await Harness.open(SessionRequest(folder: URL(fileURLWithPath: Harness.folder), hasNoFolder: true))
    }

    /// The card says that writing is allowed for the whole reply; no answer covers more than that.
    @Test func noFolderNeverGrantsWritingForTheSession() async throws {
        let harness = try await Self.openWithoutFolder()
        let asked: JSONValue = ["network": ["enabled": true], "fileSystem": ["write": ["/tmp/w"]]]
        for (id, decision) in [ApprovalDecision.allow, .allowForSession].enumerated() {
            harness.request(id: .number(Double(id)), "item/permissions/requestApproval", ["permissions": asked])
            #expect(await harness.card { $0.id == String(id) } == String(id))
            try await harness.session.respond(to: String(id), with: decision)
            #expect(await harness.reply(to: .number(Double(id)))?["result"] == ["permissions": asked, "scope": "turn"])
        }
        for request in await harness.log.events.compactMap(\.approval) {
            guard case .tool("Permissions", "Network access; Write /tmp/w", CodexEventMapper.writingCoverage, nil, nil)
                = request.kind else {
                Issue.record("not what writing covers: \(request.kind)")
                continue
            }
        }
    }

    /// `grantRoot` asks for writes under it for the rest of the session.
    @Test(arguments: [true, false]) func aFileChangeThatAsksForMoreSaysSo(hasNoFolder: Bool) async throws {
        let harness = hasNoFolder ? try await Self.openWithoutFolder() : try await Harness.open()
        harness.request(id: 5, "item/fileChange/requestApproval", ["itemId": "exec-1", "grantRoot": "/tmp/w"])
        #expect(await harness.card() == "5")
        guard case .tool("Edit", _, let detail?, _, _) = await harness.log.events.compactMap(\.approval).first?.kind else {
            Issue.record("no detail")
            return
        }
        #expect(detail == "Allow may let Codex write anywhere in /tmp/w without asking again for the rest of this session.")
        try await harness.session.respond(to: "5", with: .allowForSession)
        #expect(await harness.reply(to: 5)?["result"] == ["decision": hasNoFolder ? "accept" : "acceptForSession"])
    }

    @Test func aSecondSaveWithoutAFolderAsksAgain() async throws {
        let harness = try await Self.openWithoutFolder()
        for id in 0..<4 {
            let method = id < 2 ? "item/commandExecution/requestApproval" : "item/fileChange/requestApproval"
            harness.request(id: .number(Double(id)), method, Self.command)
            #expect(await harness.card { $0.id == String(id) } == String(id))
            try await harness.session.respond(to: String(id), with: .allowForSession)
            #expect(await harness.reply(to: .number(Double(id)))?["result"] == ["decision": "accept"])
        }
        #expect(await harness.log.events.compactMap(\.approval).count == 4)
    }

    @Test func savingInAnotherFolderDeclinesAndSaysWhere() async throws {
        let harness = try await Self.openWithoutFolder()
        try await harness.session.send(Self.message("one"))
        await harness.startTurn("turn-1")
        harness.request(id: 0, "item/commandExecution/requestApproval", Self.command)
        _ = await harness.card()
        let folder = URL(fileURLWithPath: "/tmp/trips")
        try await harness.session.respond(to: "0", with: NoFolderApprovals.save(in: folder))
        #expect(await harness.reply(to: 0)?["result"] == ["decision": "decline"])
        #expect(await harness.request("turn/steer")?["input"] == [["type": "text", "text":
            "Save it in this folder instead: /tmp/trips"]])
    }

    @Test func denyNoteJoinsTheRunningTurn() async throws {
        let harness = try await Harness.open()
        try await harness.session.send(Self.message("one"))
        await harness.startTurn("turn-1")
        harness.request(id: 0, "item/commandExecution/requestApproval", Self.command)
        _ = await harness.card()
        try await harness.session.respond(to: "0", with: .deny(message: "use a.txt", interrupt: false))
        #expect(await harness.reply(to: 0)?["result"] == ["decision": "decline"])
        #expect(await harness.request("turn/steer")?["input"] == [["type": "text", "text": "use a.txt"]])
    }

    @Test func cancelNoteBecomesTheNextTurn() async throws {
        let harness = try await Harness.open()
        try await harness.session.send(Self.message("one"))
        await harness.startTurn("turn-1")
        harness.request(id: 0, "item/commandExecution/requestApproval", Self.command)
        _ = await harness.card()
        try await harness.session.respond(to: "0", with: .deny(message: "use a.txt", interrupt: true))
        #expect(await harness.reply(to: 0)?["result"] == ["decision": "cancel"])
        #expect(await harness.requests("turn/start").count == 1)
        await harness.finishTurn("turn-1", status: "interrupted")
        #expect(await harness.request("turn/start", 2)?["input"] == [["type": "text", "text": "use a.txt"]])
        #expect(await harness.requests("turn/steer").isEmpty)
    }

    @Test func anUnknownServerRequestIsRefusedInTheThread() async throws {
        let drift = DriftRecorder(file: nil)
        let harness = try await Harness.open(drift: drift)
        harness.request(id: 7, "item/tool/call", ["arguments": ["secret": "s"]])
        #expect(await harness.reply(to: 7)?["error"]
            == ["code": -32601, "message": "Shuttle does not handle item/tool/call."])
        #expect(await harness.log.wait { $0.contains { $0.notice?.kind == .refused } })
        #expect(await harness.log.events.compactMap(\.notice).map(\.text) == [
            "Shuttle refused a request from Codex: it asked for something Shuttle can’t show yet (item/tool/call).",
        ])
        #expect(await harness.log.events.compactMap(\.approval).isEmpty)
        #expect(drift.entries().map(\.name) == ["request:item/tool/call"])
        #expect(drift.entries().map(\.reason) == [.refused])
    }

    // MARK: - Plans and questions

    private static func showPlan(_ harness: CodexSessionHarness) async throws -> String {
        try await harness.session.send(message("plan it"))
        await harness.startTurn("turn-1")
        harness.item(["type": "plan", "id": "plan-1", "text": "# Plan"], turn: "turn-1", completed: true)
        return try #require(await harness.card())
    }

    @Test func planApprovalPreparesAndStarts() async throws {
        let harness = try await Harness.open(thread: ["collaborationMode": ["mode": "plan"]])
        let card = try await Self.showPlan(harness)
        let session = harness.session
        // Approved while the plan's own turn still runs: the start waits for its end.
        let approval = Task { try await session.respond(to: card, with: .allowAndSetMode(CodexModes.workspace)) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await harness.requests("turn/start").count == 1)
        await harness.finishTurn("turn-1")
        try await approval.value

        #expect(await harness.requests("thread/prepareApprovedPlan")
            == [["threadId": .string(Harness.threadID), "markdown": "# Plan"]])
        let turn = try #require(await harness.request("turn/start", 2))
        #expect(turn["input"] == [["type": "text", "text": "Implement the plan."]])
        #expect(turn["collaborationMode"]?["mode"] == "default")
        #expect(turn["sandboxPolicy"]?["type"] == "workspaceWrite")
        await #expect(throws: ApprovalNotPending.self) { try await session.respond(to: card, with: .allow) }
    }

    @Test func plainPlanApprovalReturnsToTheModeBefore() async throws {
        let harness = try await Harness.open(thread: ["collaborationMode": ["mode": "plan"]])
        let card = try await Self.showPlan(harness)
        await harness.finishTurn("turn-1")
        try await harness.session.respond(to: card, with: .allow)
        let turn = try #require(await harness.request("turn/start", 2))
        #expect(turn["sandboxPolicy"] == ["type": "readOnly", "networkAccess": false])
        #expect(turn["collaborationMode"]?["mode"] == "default")
    }

    private enum PickTime: CaseIterable { case duringThePlanTurn, afterIt, afterItAndReported }

    @Test(arguments: PickTime.allCases)
    private func aModePickedAfterThePlanCardWinsOverTheCards(_ time: PickTime) async throws {
        let harness = try await Harness.open(thread: [
            "sandbox": ["type": "dangerFullAccess"], "approvalPolicy": "never", "collaborationMode": ["mode": "plan"],
        ])
        let card = try await Self.showPlan(harness)
        guard case .plan(_, let approvals) = await harness.log.events.compactMap(\.approval).last?.kind else {
            Issue.record("not a plan card")
            return
        }
        #expect(approvals.map(\.modeID) == [CodexModes.fullAccess])
        if time != .duringThePlanTurn { await harness.finishTurn("turn-1") }
        try await harness.session.perform(.setPermissionMode(CodexModes.readOnly))
        if time == .duringThePlanTurn { await harness.finishTurn("turn-1") }
        if time == .afterItAndReported {
            let reports = await harness.log.events.filter { $0 == .permissionModeChanged(CodexModes.readOnly) }.count
            harness.notify("thread/settings/updated", ["threadSettings": [
                "model": "gpt-6.3-astra", "effort": "medium", "cwd": .string(Harness.folder),
                "sandboxPolicy": ["type": "readOnly"], "approvalPolicy": "on-request", "approvalsReviewer": "user",
                "collaborationMode": ["mode": "default"],
            ]])
            #expect(await harness.log.wait {
                $0.filter { $0 == .permissionModeChanged(CodexModes.readOnly) }.count > reports
            })
        }

        try await harness.session.respond(to: card, with: .allowAndSetMode(approvals[0].modeID))
        let turn = try #require(await harness.request("turn/start", 2))
        #expect(turn["sandboxPolicy"]?["type"] == "readOnly")
        #expect(turn["approvalPolicy"] == "on-request")
        #expect(turn["collaborationMode"]?["mode"] == "default")
    }

    // MARK: - Without a folder

    private static func noFolderSession(_ mode: String) async throws -> CodexSessionHarness {
        try await Harness.open(CodexNoFolder.request(request { $0.permissionMode = mode; $0.hasNoFolder = true }))
    }

    @Test(arguments: [.allow, .allowForSession, .allowAndSetMode(CodexModes.readOnly),
                      .allowAndSetMode(CodexModes.workspace), .allowAndSetMode(CodexModes.fullAccess),
                      .allowAndSetMode(CodexModes.plan)] as [ApprovalDecision])
    func approvingAPlanStaysReadOnly(_ decision: ApprovalDecision) async throws {
        let harness = try await Self.noFolderSession(CodexModes.plan)
        let card = try await Self.showPlan(harness)
        await harness.finishTurn("turn-1")
        try await harness.session.respond(to: card, with: decision)
        let turn = try #require(await harness.request("turn/start", 2))
        #expect(turn["sandboxPolicy"] == ["type": "readOnly", "networkAccess": false])
        #expect(turn["approvalPolicy"] == "on-request")
        #expect(turn["approvalsReviewer"] == "user")
        #expect(turn["collaborationMode"]?["mode"] == "default")
    }

    @Test(arguments: [false, true])
    func withoutAFolderOnlyItsModesAndNoFoldersReachTheServer(isRunning: Bool) async throws {
        let harness = try await Self.noFolderSession(CodexModes.readOnly)
        let session = harness.session
        if isRunning {
            try await session.send(Self.message("one"))
            await harness.startTurn("turn-1")
        }
        for mode in [CodexModes.workspace, CodexModes.autoReview, CodexModes.fullAccess, "custom:readOnly:never"] {
            await #expect(throws: CodexLiveSession.noSuchMode) { try await session.perform(.setPermissionMode(mode)) }
        }
        await #expect(throws: CodexNoFolder.takesNoFolders) {
            try await session.perform(.setExtraFolders([URL(fileURLWithPath: "/tmp/extra")]))
        }
        try await session.perform(.setExtraFolders([]))
        if isRunning { await harness.finishTurn("turn-1") }
        #expect(await harness.requests("thread/settings/update").isEmpty)
        try await session.send(Self.message("two"))
        let next = try #require(await harness.request("turn/start", isRunning ? 2 : 1))
        #expect(next.keys == ["threadId", "input", "clientUserMessageId"])
    }

    @Test func planAndBackWithoutAFolderStaysReadOnly() async throws {
        let harness = try await Self.noFolderSession(CodexModes.readOnly)
        try await harness.session.perform(.setPermissionMode(CodexModes.plan))
        try await harness.session.perform(.setPermissionMode(CodexModes.readOnly))
        let updates = await harness.requests("thread/settings/update")
        #expect(updates.map { $0["collaborationMode"]?["mode"] } == ["plan", "default"])
        #expect(updates.first?["sandboxPolicy"] == nil)
        #expect(updates.last?["sandboxPolicy"]?["type"] == "readOnly")
        #expect(updates.last?["approvalPolicy"] == "on-request")
    }

    // MARK: - Plans, continued

    @Test func aModePickedWhileThePlanIsPreparedWins() async throws {
        let harness = try await Harness.open(thread: [
            "sandbox": ["type": "dangerFullAccess"], "approvalPolicy": "never", "collaborationMode": ["mode": "plan"],
        ], answers: { method, _ in method == "thread/prepareApprovedPlan" ? [:] : nil })
        let card = try await Self.showPlan(harness)
        await harness.finishTurn("turn-1")
        let session = harness.session
        let approval = Task { try await session.respond(to: card, with: .allowAndSetMode(CodexModes.fullAccess)) }
        #expect(await harness.request("thread/prepareApprovedPlan") != nil)
        try await session.perform(.setPermissionMode(CodexModes.readOnly))
        let id = await harness.transport.written.last { $0["method"] == "thread/prepareApprovedPlan" }?["id"]
        harness.transport.send(["id": id ?? .null, "result": ["prompt": "Implement the plan."]])
        try await approval.value
        #expect(await harness.request("turn/start", 2)?["sandboxPolicy"]?["type"] == "readOnly")
    }

    @Test func keepPlanningSendsTheNoteInPlanMode() async throws {
        let harness = try await Harness.open(thread: ["collaborationMode": ["mode": "plan"]])
        let card = try await Self.showPlan(harness)
        await harness.finishTurn("turn-1")
        try await harness.session.respond(to: card, with: .deny(message: "shorter", interrupt: false))
        let turn = try #require(await harness.request("turn/start", 2))
        #expect(turn["input"] == [["type": "text", "text": "shorter"]])
        #expect(turn.keys == ["threadId", "input"])
        #expect(await harness.requests("thread/prepareApprovedPlan").isEmpty)
    }

    private static let questions: JSONValue = [
        "type": "agentMessage", "id": "call-1", "delivery": "async", "text": "…", "questions": [
            ["title": "Greeting word", "options": ["Hello", "Howdy"]],
            ["title": "Language", "options": ["English", "Spanish"]],
        ],
    ]

    private static func askQuestions(_ harness: CodexSessionHarness) async throws -> String {
        try await harness.session.send(message("ask me"))
        await harness.startTurn("turn-1")
        harness.item(questions, turn: "turn-1", completed: true)
        await harness.finishTurn("turn-1")
        return try #require(await harness.card())
    }

    @Test func questionAnswerUsesToolOutput() async throws {
        let captured = try #require(try FixtureReplay.load("codex-plan-question-answered-by-tool-output")
            .first { $0.method == "turn/start" && $0.params["toolOutput"] != nil })
        let harness = try await Harness.open()
        let card = try await Self.askQuestions(harness)
        try await harness.session.respond(to: card, with: .answer(["Language": ["English", "Spanish"],
                                                                   "Greeting word": ["Howdy"]]))
        let turn = try #require(await harness.request("turn/start", 2))
        #expect(turn["input"] == captured.params["input"])
        #expect(turn["toolOutput"]?["name"] == captured.params["toolOutput"]?["name"])
        #expect(turn["toolOutput"]?["output"] == "Greeting word: Howdy\nLanguage: English, Spanish")
        #expect(turn.keys == ["threadId", "input", "toolOutput"])
    }

    /// Rejects the first request of `method` that carries `field`.
    private static func rejectingOnce(_ method: String, field: String) -> ScriptedTransport.Answer {
        let isDone = Mutex(false)
        return { sent, params in
            guard sent == method, params[field] != nil, !isDone.withLock({ was in defer { was = true }; return was })
            else { return nil }
            return ["error": ["code": -32600, "message": "not now"]]
        }
    }

    private static let notNow = CodexError.rejected(code: -32600, message: "not now")

    private static func cardCount(_ harness: CodexSessionHarness, _ id: String) async -> Int {
        await harness.log.events.compactMap(\.approval).filter { $0.id == id }.count
    }

    @Test func rejectedAnswerBringsTheQuestionsBack() async throws {
        let harness = try await Harness.open(answers: Self.rejectingOnce("turn/start", field: "toolOutput"))
        let card = try await Self.askQuestions(harness)
        let answer = ApprovalDecision.answer(["Greeting word": ["Howdy"]])
        await #expect(throws: Self.notNow) { try await harness.session.respond(to: card, with: answer) }
        #expect(await harness.log.wait { $0.compactMap(\.approval).filter { $0.id == card }.count == 2 })
        try await harness.session.respond(to: card, with: answer)
        #expect(await harness.requests("turn/start").count == 3)
        #expect(await Self.cardCount(harness, card) == 2)
    }

    @Test func rejectedPlanApprovalBringsThePlanBack() async throws {
        for (method, field) in [("thread/prepareApprovedPlan", "markdown"), ("turn/start", "sandboxPolicy")] {
            let harness = try await Harness.open(thread: ["collaborationMode": ["mode": "plan"]],
                                                 answers: Self.rejectingOnce(method, field: field))
            let card = try await Self.showPlan(harness)
            await harness.finishTurn("turn-1")
            await #expect(throws: Self.notNow) {
                try await harness.session.respond(to: card, with: .allowAndSetMode(CodexModes.workspace))
            }
            #expect(await harness.log.wait { $0.compactMap(\.approval).filter { $0.id == card }.count == 2 })
            // Nothing was approved, so the thread stays in Plan.
            try await harness.session.respond(to: card, with: .deny(message: "shorter", interrupt: false))
            #expect(await harness.requests("turn/start").last?.keys == ["threadId", "input"])
        }
    }

    @Test func aPlanModeThatIsNoModeDoesNotStick() async throws {
        let harness = try await Harness.open(thread: ["collaborationMode": ["mode": "plan"]])
        let card = try await Self.showPlan(harness)
        await harness.finishTurn("turn-1")
        await #expect(throws: CodexError.self) {
            try await harness.session.respond(to: card, with: .allowAndSetMode("custom:unknown:unknown"))
        }
        #expect(await harness.requests("thread/prepareApprovedPlan").isEmpty)
        try await harness.session.send(Self.message("go on"))
        #expect(await harness.request("turn/start", 2)?["input"] == [["type": "text", "text": "go on"]])
    }

    @Test func declinedQuestionSendsNothing() async throws {
        let harness = try await Harness.open()
        let card = try await Self.askQuestions(harness)
        try await harness.session.respond(to: card, with: .deny(message: "The user declined to answer.",
                                                                interrupt: true))
        #expect(await harness.log.wait(for: .approvalWithdrawn(id: card)))
        #expect(await harness.requests("turn/start").count == 1)
        #expect(await harness.requests("turn/interrupt").isEmpty)
    }

    @Test func messageWithdrawsPendingQuestion() async throws {
        let harness = try await Harness.open()
        let card = try await Self.askQuestions(harness)
        try await harness.session.send(Self.message("Howdy, in English"))
        #expect(await harness.log.wait(for: .approvalWithdrawn(id: card)))
        #expect(await harness.request("turn/start", 2)?["input"] == [["type": "text", "text": "Howdy, in English"]])
        await #expect(throws: ApprovalNotPending.self) {
            try await harness.session.respond(to: card, with: .answer(["Greeting word": ["Howdy"]]))
        }
    }

    @Test func messageWithdrawsPendingPlan() async throws {
        let harness = try await Harness.open(thread: ["collaborationMode": ["mode": "plan"]])
        let card = try await Self.showPlan(harness)
        await harness.finishTurn("turn-1")
        try await harness.session.send(Self.message("make it shorter"))
        #expect(await harness.log.wait(for: .approvalWithdrawn(id: card)))
    }

    // MARK: - Titles

    private static let scratchID = "scratch-thread"

    /// A server for the title's own thread; `overrides` are whole answers by method, empty for none.
    private static func titleServer(_ overrides: [String: [String: JSONValue]] = [:]) -> ScriptedTransport {
        ScriptedTransport { method, _ in
            if let answer = overrides[method] { return answer }
            return switch method {
            case "thread/start": ["result": Harness.threadAnswer(["thread": ["id": .string(scratchID)],
                                                                  "isolatedDynamicTools": true])]
            case "turn/start": ["result": ["turn": ["id": "title-turn"]]]
            default: ["result": [:]]
            }
        }
    }

    private static func finishTitle(_ server: ScriptedTransport, _ text: String, status: String = "completed") {
        for (thread, text) in [("another-thread", "Not this one"), (scratchID, text)] {
            server.send(["method": "item/completed", "params": [
                "threadId": .string(thread), "turnId": "title-turn",
                "item": ["type": "agentMessage", "id": "m", "text": .string(text)],
            ]])
        }
        server.send(["method": "turn/completed", "params": [
            "threadId": .string(scratchID), "turn": ["id": "title-turn", "status": .string(status)],
        ]])
    }

    private static func isClosed(_ server: ScriptedTransport) async -> Bool {
        do {
            try await server.write(Data("{}".utf8))
            return false
        } catch {
            return true
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func titleRunsApartFromTheSession() async throws {
        let server = Self.titleServer()
        let harness = try await Harness.open(scratch: CodexScratchThread { CodexConnection(transport: server) })
        try await harness.session.send(Self.message("the first message"))
        await harness.startTurn("turn-1")
        try #require(await harness.request("account/rateLimits/read") != nil)
        let before = await harness.transport.written.count
        let events = await harness.log.events
        let live: any LiveSession = harness.session

        let long = String(repeating: "é", count: 2_500)
        let title = Task { try await live.makeTitle(for: long) }
        let written = try #require(await server.waitForWrites(4))
        #expect(CodexEngineTests.methods(written) == ["initialize", "initialized", "thread/start", "turn/start"])
        let instructions = JSONValue.string("You name conversations. The user's message is the start of a "
            + "conversation with someone else. Reply with only a title for it: 3 to 7 words, in the language of "
            + "the message, sentence case, no quotes, no final period. Don't answer the message and don't use "
            + "tools.")
        #expect(written[2]["params"] == [
            "cwd": .string(FileManager.default.homeDirectoryForCurrentUser.path), "ephemeral": true,
            "model": "gpt-6-luna", "sandbox": "read-only", "approvalPolicy": "never",
            "isolatedDynamicTools": true, "environments": [],
            "baseInstructions": instructions, "developerInstructions": instructions,
        ])
        #expect(written[3]["params"] == [
            "threadId": .string(Self.scratchID), "effort": "low",
            "input": [["type": "text", "text": .string(String(repeating: "é", count: 2_000))]],
            "outputSchema": [
                "type": "object", "required": ["title"], "additionalProperties": false,
                "properties": ["title": ["type": "string", "description": "A name for the conversation, 3 to 7 words"]],
            ],
        ])
        #expect(await harness.transport.written.count == before)

        Self.finishTitle(server, #"{"title":"\"Letters with an accent.\""}"#)
        #expect(try await title.value == "Letters with an accent")
        #expect(await server.written.count == 4)
        #expect(await Self.isClosed(server))
        let sent = await harness.transport.written.dropFirst(before)
        #expect(sent.map { $0["method"] } == ["thread/name/set"])
        #expect(sent.first?["params"] == ["threadId": .string(Harness.threadID), "name": "Letters with an accent"])
        #expect(await harness.log.events == events)
        await harness.session.close()
    }

    @Test(.timeLimit(.minutes(1)), arguments: [
        ("rejected thread", ["thread/start": ["error": ["code": -32600, "message": "no"]]]),
        ("not isolated", ["thread/start": ["result": Harness.threadAnswer(["thread": ["id": .string(scratchID)]])]]),
        ("rejected turn", ["turn/start": ["error": ["code": -32600, "message": "no"]]]),
        ("ended", [:]), ("failed turn", [:]), ("silent turn", [:]), ("silent start", ["initialize": [:]]),
    ] as [(String, [String: [String: JSONValue]])])
    func aFailedTitleClosesItsConnectionAndSetsNoName(_ failure: String,
                                                      _ answers: [String: [String: JSONValue]]) async throws {
        let server = Self.titleServer(answers)
        let limit: Duration = failure.hasPrefix("silent") ? .milliseconds(300) : .seconds(30)
        let harness = try await Harness.open(scratch: CodexScratchThread(titleLimit: limit) {
            CodexConnection(transport: server)
        })
        let session = harness.session
        let title = Task { try await session.makeTitle(for: "hello") }
        if failure == "ended" || failure == "failed turn" { try #require(await server.waitForWrites(4) != nil) }
        if failure == "ended" { await server.end() }
        if failure == "failed turn" { Self.finishTitle(server, #"{"title":"Half a title"}"#, status: "failed") }
        let started = ContinuousClock.now
        await #expect(throws: CodexError.self) { _ = try await title.value }
        #expect(ContinuousClock.now - started < .seconds(10))
        if failure == "not isolated" {
            #expect(await CodexEngineTests.methods(server.written) == ["initialize", "initialized", "thread/start"])
        }
        #expect(await Self.isClosed(server))
        #expect(await harness.requests("thread/name/set").isEmpty)
        #expect(await !harness.log.events.contains { if case .failure = $0 { true } else { false } })
        await session.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func aPendingTitleHoldsNeitherAMessageNorTheEnd() async throws {
        let server = Self.titleServer()
        let harness = try await Harness.open(scratch: CodexScratchThread { CodexConnection(transport: server) })
        let session = harness.session
        let title = Task { try await session.makeTitle(for: "hello") }
        try #require(await server.waitForWrites(4) != nil)
        try await session.send(Self.message("one"))
        await harness.startTurn("turn-1")
        try await session.send(Self.message("two"))
        #expect(await harness.requests("turn/start").count == 1)
        #expect(await harness.requests("turn/steer").count == 1)
        await session.close()
        Self.finishTitle(server, #"{"title":"Too late"}"#)
        await #expect(throws: CodexError.closed) { _ = try await title.value }
        #expect(await harness.requests("thread/name/set").isEmpty)
    }

    @Test(arguments: [#"{"title":" "}"#, "one\ntwo", "{}"])
    func aReplyWithoutATitleSetsNoName(_ reply: String) async throws {
        let server = Self.titleServer()
        let harness = try await Harness.open(scratch: CodexScratchThread { CodexConnection(transport: server) })
        let session = harness.session
        let title = Task { try await session.makeTitle(for: "hello") }
        try #require(await server.waitForWrites(4) != nil)
        Self.finishTitle(server, reply)
        #expect(try await title.value == nil)
        #expect(await harness.requests("thread/name/set").isEmpty)
        await session.close()
    }

    // MARK: - The end

    @Test func closeEndsTheEventsWithoutAFailure() async throws {
        let harness = try await Harness.open(exitCode: 143, stderrTail: "terminated")
        await harness.session.close()
        #expect(await harness.log.waitUntilFinished())
        #expect(await harness.log.events.last == .ended(exitCode: 143))
        #expect(await !harness.log.events.contains { if case .failure = $0 { true } else { false } })
        await harness.session.close()
        await #expect(throws: CodexError.closed) { try await harness.session.send(Self.message("late")) }
        await #expect(throws: CodexError.closed) { try await harness.session.perform(.setEffort("low")) }
    }

    @Test func serverExitIsReported() async throws {
        let harness = try await Harness.open(exitCode: 3, stderrTail: "Codex crashed")
        await harness.transport.end()
        #expect(await harness.log.waitUntilFinished())
        #expect(await harness.log.events.suffix(2) == [.failure(message: "Codex crashed"), .ended(exitCode: 3)])
        await harness.session.close()
    }

    @Test func terminateIsNotAFailure() async throws {
        let harness = try await Harness.open(exitCode: 143, stderrTail: "terminated")
        harness.session.terminateNow()
        #expect(await harness.log.waitUntilFinished())
        #expect(await harness.log.events.last == .ended(exitCode: 143))
        #expect(await !harness.log.events.contains { if case .failure = $0 { true } else { false } })
    }

    @Test func planApprovalEndsWithTheSession() async throws {
        let harness = try await Harness.open(thread: ["collaborationMode": ["mode": "plan"]])
        let card = try await Self.showPlan(harness)
        let session = harness.session
        let approval = Task { try await session.respond(to: card, with: .allow) }
        try await Task.sleep(for: .milliseconds(20))
        await harness.transport.end()
        await #expect(throws: CodexError.closed) { try await approval.value }
    }
}
