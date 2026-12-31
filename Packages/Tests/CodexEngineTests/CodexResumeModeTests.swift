import Foundation
import ShuttleCore
import Synchronization
import Testing
@testable import CodexEngine

/// Saved sessions opened without a mode of their own. See docs/notes/implementation-notes.md#codex-resume-mode
@Suite struct CodexResumeModeTests {
    private static let folder = URL(fileURLWithPath: CodexSessionHarness.folder)
    private static let threadID = CodexSessionHarness.threadID
    private static let fullAccess: JSONValue = [
        "model": "secret", "sandbox_mode": "danger-full-access", "approval_policy": "never",
        "approvals_reviewer": "user",
    ]

    // MARK: - A thread's saved file

    private static func context(_ sandbox: String, approval: JSONValue = "on-request", reviewer: String = "user")
        -> JSONValue {
        ["timestamp": "2026-12-21T00:00:00Z", "type": "turn_context", "payload": [
            "turn_id": "t", "approval_policy": approval, "approvals_reviewer": .string(reviewer),
            "sandbox_policy": ["type": .string(sandbox)],
        ]]
    }

    private static let readable: JSONValue = ["path": ["type": "special"], "access": "read"]
    private static let writable: JSONValue = ["path": ["type": "path", "path": "/p"], "access": "write"]
    private static let disabled: JSONValue = ["type": "disabled"]

    private static func managed(_ entries: JSONValue...) -> JSONValue {
        ["type": "managed", "network": "restricted", "file_system": ["type": "restricted", "entries": .array(entries)]]
    }

    private static func applied(_ permissions: JSONValue, approval: JSONValue = "on-request", mode: String = "default",
                                profile: String? = nil) -> JSONValue {
        ["type": "event_msg", "payload": ["type": "thread_settings_applied", "thread_settings": [
            "approval_policy": approval, "approvals_reviewer": "user", "permission_profile": permissions,
            "collaboration_mode": ["mode": .string(mode)],
            "active_permission_profile": profile.map { ["id": .string($0)] } ?? .null,
        ]]]
    }

    private static let message: JSONValue = ["type": "response_item", "payload": [
        "type": "message", "text": #"a "turn_context" line, {"type":"turn_context"}"#,
    ]]

    private static func withRollout<Value>(_ lines: [JSONValue], name: String = "rollout-a.jsonl",
                                           _ body: (URL) async throws -> Value) async throws -> Value {
        let text = lines.map { String(decoding: FixtureReplay.encode($0), as: UTF8.self) + "\n" }.joined()
        return try await withFile(Data(text.utf8), name: name, body)
    }

    private static func withFile<Value>(_ data: Data, name: String = "rollout-a.jsonl",
                                        _ body: (URL) async throws -> Value) async throws -> Value {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-rollout-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent(name)
        try data.write(to: file)
        return try await body(file)
    }

    // MARK: - A server that resumes as Codex does

    /// Without `sandbox` in the params the thread takes the config's (spike C20).
    private final class Servers: Sendable {
        private let made = Mutex<[ScriptedTransport]>([])
        let path: String?
        let config: JSONValue?
        let reported: String?
        let approval: JSONValue

        init(path: String?, config: JSONValue?, reported: String? = nil, approval: JSONValue = "on-request") {
            self.path = path
            self.config = config
            self.reported = reported
            self.approval = approval
        }

        func next() -> ScriptedTransport {
            let server = ScriptedTransport { [self] method, params in answer(method, params) }
            made.withLock { $0.append(server) }
            return server
        }

        private func answer(_ method: String, _ params: JSONValue) -> [String: JSONValue] {
            let types = ["read-only": "readOnly", "workspace-write": "workspaceWrite",
                         "danger-full-access": "dangerFullAccess"]
            switch method {
            case "thread/read":
                return ["result": ["thread": ["id": .string(threadID), "path": path.map(JSONValue.string) ?? .null,
                                              "model": "gpt-6-luna", "reasoningEffort": "low"]]]
            case "config/read":
                return config.map { ["result": ["config": $0]] } ?? ["error": ["code": -32603, "message": "no"]]
            case "thread/start", "thread/resume":
                let name = params["sandbox"]?.stringValue ?? config?["sandbox_mode"]?.stringValue ?? ""
                return ["result": CodexSessionHarness.threadAnswer([
                    "sandbox": ["type": .string(reported ?? types[name] ?? "dangerFullAccess")],
                    "approvalPolicy": params["approvalPolicy"] ?? approval,
                    "approvalsReviewer": params["approvalsReviewer"] ?? "user",
                ])]
            case "turn/start":
                return ["result": ["turn": ["id": "t"]]]
            default:
                return ["result": ["data": []]]
            }
        }

        var last: ScriptedTransport? { made.withLock { $0.last } }

        func written() async -> [[JSONValue]] {
            var all: [[JSONValue]] = []
            for server in made.withLock({ $0 }) { all.append(await server.written) }
            return all
        }

        func requests(_ method: String) async -> [JSONValue] {
            await written().joined().filter { $0["method"]?.stringValue == method }
                .map { ($0["params"] ?? .null).withoutWhatEveryOpenCarries }
        }
    }

    private static func engine(_ servers: Servers) -> CodexEngine {
        CodexEngine(codexHome: CodexEngineTests.home, transport: { _ in servers.next() })
    }

    private static func open(_ servers: Servers, resume: String? = threadID, mode: String? = nil,
                             previous: String? = nil, hasNoFolder: Bool = false) async throws -> CodexLiveSession {
        let opened = try await engine(servers).open(SessionRequest(
            folder: folder, resumeSessionID: resume, permissionMode: mode, previousPermissionMode: previous,
            hasNoFolder: hasNoFolder))
        return try #require(opened as? CodexLiveSession)
    }

    private struct Opened {
        let shown: String?
        let params: JSONValue
        /// The first mode the session reported.
        let mode: String?
    }

    /// What the engine shows before opening, then what it opens.
    private static func reopen(_ servers: Servers, mode: String? = nil) async throws -> Opened {
        let engine = engine(servers)
        let shown = await engine.resumeSettings(of: threadID, in: folder)?.permissionMode
        let opened = try await engine.open(SessionRequest(folder: folder, resumeSessionID: threadID,
                                                          permissionMode: mode))
        let log = EventLog(try #require(opened as? CodexLiveSession))
        _ = await log.wait { $0.contains { $0.permissionMode != nil } }
        let reported = await log.events.compactMap(\.permissionMode).first
        await opened.close()
        return Opened(shown: shown, params: try #require(await servers.requests("thread/resume").first), mode: reported)
    }

    private static let bare: JSONValue = ["threadId": .string(threadID), "excludeTurns": true]

    @Test(arguments: [nil, threadID], [nil, "Be brief."])
    func theUsersOwnInstructionsAreKept(resume: String?, own: String?) async throws {
        var config: [String: JSONValue] = ["sandbox_mode": "read-only"]
        config["developer_instructions"] = own.map(JSONValue.string)
        let servers = Servers(path: nil, config: .object(config))
        try await Self.open(servers, resume: resume).close()
        let method = resume == nil ? "thread/start" : "thread/resume"
        let opening = try #require(await servers.written().joined().first { $0["method"]?.stringValue == method })
        #expect(opening["params"]?["developerInstructions"]
            == .string((own.map { $0 + "\n\n" } ?? "") + CodexInstructions.everySession))
    }

    // MARK: - Context of a saved thread

    private static func tokens(_ used: Int, window: Int = 258_400) -> JSONValue {
        ["type": "event_msg", "payload": ["type": "token_count", "info": [
            "total_token_usage": ["total_tokens": 999_999],
            "last_token_usage": ["total_tokens": .number(Double(used))],
            "model_context_window": .number(Double(window)),
        ]]]
    }

    private static func ran(on model: String) -> JSONValue {
        ["type": "turn_context", "payload": ["model": .string(model)]]
    }

    private static let limitsOnly: JSONValue = ["type": "event_msg", "payload": ["type": "token_count", "info": .null]]

    @Test func theLastReadingIsTheContext() async throws {
        let quoted: JSONValue = ["type": "response_item", "payload": ["text": #"a "token_count" line"#]]
        let usage = try await Self.withRollout([Self.tokens(100), Self.tokens(43_892), Self.limitsOnly, quoted]) {
            CodexRollout.contextUsage(at: $0, for: nil)
        }
        #expect(usage == ContextUsage(usedTokens: 43_892, windowTokens: 258_400))
    }

    @Test func aThreadWithoutAReadingHasNoContext() async throws {
        for lines in [[Self.context("read-only")], [Self.limitsOnly], [Self.tokens(5, window: 0)]] {
            #expect(try await Self.withRollout(lines) { CodexRollout.contextUsage(at: $0, for: nil) } == nil)
        }
        #expect(CodexRollout.contextUsage(at: URL(fileURLWithPath: "/tmp/no-such-rollout.jsonl"), for: nil) == nil)
    }

    /// GPT-6.3-Astra has 258K and GPT-6.2-Sol 475K, and only a turn's own line says so.
    @Test func aReadingCountsOnlyForTheModelItWasTakenOn() async throws {
        let lines = [Self.ran(on: "sol"), Self.tokens(100, window: 475_000), Self.ran(on: "astra"), Self.tokens(200)]
        try await Self.withRollout(lines) { file in
            #expect(CodexRollout.contextUsage(at: file, for: "astra")?.usedTokens == 200)
            #expect(CodexRollout.contextUsage(at: file, for: "sol") == nil)
        }
        try await Self.withRollout(lines + [Self.ran(on: "sol")]) { file in
            #expect(CodexRollout.contextUsage(at: file, for: "sol") == nil)
        }
    }

    @Test func aPickedModelGoesBeforeTheThreadsOwn() async throws {
        try await Self.withRollout([Self.ran(on: "gpt-6-luna"), Self.tokens(5)]) { file in
            let engine = Self.engine(Servers(path: file.path, config: nil))
            for (picked, used) in [(nil, 5), ("gpt-6-luna", 5), ("gpt-6.2-sol", nil)] as [(String?, Int?)] {
                let usage = await engine.savedContextUsage(of: Self.threadID, in: Self.folder, runFolder: Self.folder,
                                                           model: picked)
                #expect(usage?.usedTokens == used, "picked \(picked ?? "nothing")")
            }
        }
    }

    @Test func theEngineReadsTheThreadsFile() async throws {
        try await Self.withRollout([Self.ran(on: "gpt-6-luna"), Self.tokens(43_892)]) { file in
            let servers = Servers(path: file.path, config: nil)
            let usage = await Self.engine(servers).savedContextUsage(of: Self.threadID, in: Self.folder,
                                                                     runFolder: Self.folder, model: nil)
            #expect(usage?.usedTokens == 43_892)
            #expect(await servers.requests("thread/resume").isEmpty)
        }
    }

    // MARK: - Reading the file

    @Test func readsTheLastTurnContext() async throws {
        let settings = try await Self.withRollout([
            Self.context("read-only"), Self.message, Self.context("workspace-write", reviewer: "auto_review"),
            Self.message,
        ]) { CodexRollout.lastSettings(at: $0) }
        #expect(settings?.sandboxType == "workspaceWrite")
        #expect(settings?.policyName == "on-request")
        #expect(settings?.approvalsReviewer == "auto_review")

        let captured = CodexRollout.lastSettings(at: try FixtureReplay.url("codex-history-rollout"))
        #expect(captured.map { CodexModes.id(for: $0) } == CodexModes.workspace)
    }

    @Test func aLongRolloutIsReadFromItsEnd() async throws {
        let other = #"{"type":"response_item","payload":{"text":"0123456789"}}"# + "\n"
        let filler = String(repeating: other, count: 400_000)
        let last = String(decoding: FixtureReplay.encode(Self.context("read-only")), as: UTF8.self)
        try await Self.withFile(Data((filler + last + "\n").utf8)) { file in
            let start = ContinuousClock.now
            #expect(CodexRollout.lastSettings(at: file)?.sandboxType == "readOnly")
            #expect(ContinuousClock.now - start < .seconds(2))
        }
    }

    @Test func compressedRolloutIsUnknown() async throws {
        let lines = [Self.context("read-only")]
        #expect(try await Self.withRollout(lines, name: "rollout-a.jsonl.zst") {
            CodexRollout.lastSettings(at: $0)
        } == nil)
        #expect(CodexRollout.lastSettings(at: URL(fileURLWithPath: "/tmp/no-such-rollout.jsonl")) == nil)
        #expect(try await Self.withFile(Data()) { CodexRollout.lastSettings(at: $0) } == nil)
    }

    @Test func anUnexpectedTurnContextIsUnknown() async throws {
        let strange: [JSONValue] = [
            Self.context("a-sandbox-of-tomorrow"),
            ["type": "turn_context", "payload": ["approval_policy": "never"]],
            ["type": "turn_context"],
        ]
        for line in strange {
            #expect(try await Self.withRollout([Self.context("read-only"), line]) {
                CodexRollout.lastSettings(at: $0)
            } == nil, "\(line)")
        }
        let cut = FixtureReplay.encode(Self.context("read-only")) + Data("\n{\"type\":\"turn_context\",\"pay".utf8)
        #expect(try await Self.withFile(cut) { CodexRollout.lastSettings(at: $0) } == nil)
    }

    /// The sandbox alone can still be restored; without a policy there is no mode to show.
    @Test func aMissingPolicyKeepsTheSandbox() async throws {
        for policy in [nil, .null] as [JSONValue?] {
            var payload: [String: JSONValue] = ["sandbox_policy": ["type": "read-only"]]
            payload["approval_policy"] = policy
            try await Self.withRollout([["type": "turn_context", "payload": .object(payload)]]) { file in
                let opened = try await Self.reopen(Servers(path: file.path, config: Self.fullAccess))
                #expect(opened.params["sandbox"] == "read-only")
                #expect(opened.shown == nil)

                let looser = Servers(path: file.path, config: Self.fullAccess, reported: "workspaceWrite")
                await #expect(throws: CodexError.looserSandbox) { _ = try await Self.open(looser) }
            }
        }
    }

    /// Codex alone would resume this thread read only: sending the last turn's Workspace would loosen it.
    @Test func readOnlySetAfterTheLastTurnCounts() async throws {
        let settings = try await Self.withRollout([
            Self.context("workspace-write"), Self.applied(Self.managed(Self.readable, Self.writable)),
            Self.applied(Self.managed(Self.readable)),
        ]) { CodexRollout.lastSettings(at: $0) }
        #expect(settings?.sandboxType == "readOnly")
    }

    @Test(arguments: [disabled, ["type": "managed"], ["type": "of-tomorrow"], .null, managed(readable, writable)])
    func settingsAfterTheLastTurnNeverLoosen(_ permissions: JSONValue) async throws {
        for (sandbox, type) in [("read-only", "readOnly"), ("workspace-write", "workspaceWrite")] {
            let settings = try await Self.withRollout([Self.context(sandbox), Self.applied(permissions)]) {
                CodexRollout.lastSettings(at: $0)
            }
            #expect(settings?.sandboxType == type, "\(sandbox)")
        }
    }

    // MARK: - Reopening

    @Test func stricterSandboxIsRestored() async throws {
        try await Self.withRollout([Self.context("workspace-write"), Self.applied(Self.disabled)]) { file in
            let servers = Servers(path: file.path, config: Self.fullAccess)
            let opened = try await Self.reopen(servers)
            #expect(opened.params == ["threadId": .string(Self.threadID), "excludeTurns": true,
                                      "sandbox": "workspace-write"])
            #expect(opened.shown == CodexModes.workspace && opened.mode == CodexModes.workspace)
            #expect(await servers.requests("thread/read").first == ["threadId": .string(Self.threadID)])
            #expect(await servers.requests("config/read").allSatisfy { $0 == ["cwd": .string(Self.folder.path)] })
            // The first server is the utility connection.
            #expect(await servers.written().first?.contains { $0["method"] == "thread/resume" } == false)
        }
    }

    @Test func readOnlyIsRestored() async throws {
        for config in ["workspace-write", "danger-full-access"] {
            try await Self.withRollout([Self.context("read-only")]) { file in
                let servers = Servers(path: file.path, config: [
                    "sandbox_mode": .string(config), "approval_policy": "never",
                ])
                let opened = try await Self.reopen(servers)
                #expect(opened.params["sandbox"] == "read-only")
                #expect(opened.shown == CodexModes.readOnly && opened.mode == CodexModes.readOnly)
            }
        }
    }

    @Test func looserSandboxIsNot() async throws {
        try await Self.withRollout([Self.context("danger-full-access")]) { file in
            let servers = Servers(path: file.path, config: ["sandbox_mode": "workspace-write"])
            let opened = try await Self.reopen(servers)
            #expect(opened.params == Self.bare)
            #expect(opened.shown == CodexModes.workspace && opened.mode == CodexModes.workspace)
        }
    }

    @Test func sameSandboxIsNotSent() async throws {
        try await Self.withRollout([Self.context("danger-full-access", approval: "never")]) { file in
            let opened = try await Self.reopen(Servers(path: file.path, config: Self.fullAccess, approval: "never"))
            #expect(opened.params == Self.bare)
            #expect(opened.shown == CodexModes.fullAccess && opened.mode == CodexModes.fullAccess)
        }
    }

    @Test func unknownLastModeShowsTheConfigs() async throws {
        for path in [nil, "/tmp/no-such-rollout.jsonl", "/tmp/rollout.jsonl.zst"] {
            let opened = try await Self.reopen(Servers(path: path, config: Self.fullAccess, approval: "never"))
            #expect(opened.params == Self.bare)
            #expect(opened.shown == CodexModes.fullAccess && opened.mode == CodexModes.fullAccess)
        }
        let engine = Self.engine(Servers(path: nil, config: nil))
        #expect(await engine.resumeSettings(of: Self.threadID, in: Self.folder)?.permissionMode == nil)
        let partial = Self.engine(Servers(path: nil, config: ["approval_policy": "never"]))
        #expect(await partial.resumeSettings(of: Self.threadID, in: Self.folder)?.permissionMode == nil)
    }

    @Test func theThreadsModelAndEffortAreShownWithItsMode() async throws {
        let engine = Self.engine(Servers(path: nil, config: Self.fullAccess))
        #expect(await engine.resumeSettings(of: Self.threadID, in: Self.folder)
            == ResumeSettings(model: "gpt-6-luna", effort: "low", permissionMode: CodexModes.fullAccess))
        let modeless = Self.engine(Servers(path: nil, config: nil))
        #expect(await modeless.resumeSettings(of: Self.threadID, in: Self.folder)
            == ResumeSettings(model: "gpt-6-luna", effort: "low"))
    }

    /// What the config allows is unknown then, so it counts as everything.
    @Test(arguments: [nil, ["approval_policy": "never"]] as [JSONValue?])
    func anUnreadableConfigStillRestores(_ config: JSONValue?) async throws {
        for (sandbox, mode) in [("read-only", CodexModes.readOnly), ("workspace-write", CodexModes.workspace)] {
            try await Self.withRollout([Self.context(sandbox)]) { file in
                let opened = try await Self.reopen(Servers(path: file.path, config: config))
                #expect(opened.params["sandbox"] == .string(sandbox))
                #expect(opened.shown == mode && opened.mode == mode)
            }
        }
        try await Self.withRollout([Self.context("danger-full-access")]) { file in
            let opened = try await Self.reopen(Servers(path: file.path, config: config))
            #expect(opened.params == Self.bare)
            #expect(opened.shown == nil)
        }
    }

    private static func openShown(_ servers: Servers, _ shown: String, beneath: String? = nil) async throws
        -> JSONValue {
        let session = try await engine(servers).open(SessionRequest(
            folder: folder, resumeSessionID: threadID, previousPermissionMode: beneath, shownPermissionMode: shown))
        await session.close()
        return try #require(await servers.requests("thread/resume").first)
    }

    /// Between the reading that was shown and the open, another client can loosen the thread or its file can go.
    @Test(arguments: [
        ("workspace-write", CodexModes.readOnly, "read-only"), ("danger-full-access", CodexModes.readOnly, "read-only"),
        ("danger-full-access", CodexModes.workspace, "workspace-write"),
        ("danger-full-access", CodexModes.autoReview, "workspace-write"),
        ("danger-full-access", "custom:readOnly:never", "read-only"),
        (nil, CodexModes.workspace, "workspace-write"), (nil, CodexModes.readOnly, "read-only"),
        ("read-only", CodexModes.workspace, "read-only"), ("read-only", CodexModes.fullAccess, "read-only"),
        ("danger-full-access", CodexModes.fullAccess, nil), (nil, CodexModes.fullAccess, nil),
        (nil, "custom:unknown:never", nil), (nil, "profile:reviewers", nil),
    ] as [(String?, String, String?)])
    func aSessionOpensNoLooserThanShown(last: String?, shown: String, sent: String?) async throws {
        try await Self.withRollout(last.map { [Self.context($0)] } ?? []) { file in
            let params = try await Self.openShown(Servers(path: file.path, config: Self.fullAccess), shown)
            #expect(params["sandbox"] == sent.map(JSONValue.string))
            #expect(params["approvalPolicy"] == nil)
        }
    }

    @Test func theShownModeLooserThanTheConfigIsNotSent() async throws {
        let config: JSONValue = ["sandbox_mode": "read-only"]
        #expect(try await Self.openShown(Servers(path: nil, config: config), CodexModes.workspace) == Self.bare)
    }

    @Test func aShownPlanCountsAsTheModeBeneathIt() async throws {
        try await Self.withRollout([Self.context("workspace-write")]) { file in
            let servers = Servers(path: file.path, config: Self.fullAccess)
            let params = try await Self.openShown(servers, CodexModes.plan, beneath: CodexModes.readOnly)
            #expect(params["sandbox"] == "read-only")
        }
    }

    /// The profile stays unless it allows more than was shown.
    @Test func aShownModeReplacesOnlyALooserProfile() async throws {
        let profiled = Self.applied(Self.managed(Self.writable), profile: ":workspace")
        try await Self.withRollout([Self.context("workspace-write"), profiled]) { file in
            for (shown, sent) in [(CodexModes.workspace, nil), (CodexModes.readOnly, "read-only")] as [(String, String?)] {
                let servers = Servers(path: file.path, config: Self.fullAccess,
                                      reported: sent == nil ? "workspaceWrite" : "readOnly")
                let params = try await Self.openShown(servers, shown)
                #expect(params["sandbox"] == sent.map(JSONValue.string))
            }
        }
    }

    @Test func anAnswerLooserThanShownRefusesToOpen() async throws {
        for config in [Self.fullAccess, nil] {
            let servers = Servers(path: nil, config: config, reported: "dangerFullAccess")
            await #expect(throws: CodexError.looserSandbox) {
                _ = try await Self.openShown(servers, CodexModes.workspace)
            }
        }
    }

    @Test func requestedModeWins() async throws {
        try await Self.withRollout([Self.context("workspace-write")]) { file in
            let servers = Servers(path: file.path, config: Self.fullAccess)
            let opened = try await Self.reopen(servers, mode: CodexModes.readOnly)
            #expect(opened.params["sandbox"] == "read-only")
            #expect(opened.params["approvalPolicy"] == "on-request")
            #expect(opened.mode == CodexModes.readOnly)
        }
        let servers = Servers(path: "/tmp/no-such-rollout.jsonl", config: Self.fullAccess)
        let session = try await Self.engine(servers).open(SessionRequest(
            folder: Self.folder, resumeSessionID: Self.threadID, permissionMode: CodexModes.workspace))
        await session.close()
        #expect(await servers.requests("thread/read").isEmpty)
        #expect(await servers.requests("thread/resume").first?["sandbox"] == "workspace-write")
    }

    /// Plan names no sandbox, and approving the plan goes back to the one below it.
    @Test func planKeepsTheRestoredSandbox() async throws {
        try await Self.withRollout([Self.context("workspace-write")]) { file in
            let opened = try await Self.reopen(Servers(path: file.path, config: Self.fullAccess), mode: CodexModes.plan)
            #expect(opened.params["sandbox"] == "workspace-write")
            #expect(opened.mode == CodexModes.plan)
        }
    }

    /// The params of the open, and the mode "Yes, implement this plan" would go back to.
    private static func plan(_ servers: Servers, resume: String?, previous: String?, hasNoFolder: Bool = false)
        async throws -> (params: JSONValue, implementsIn: String?, turn: JSONValue) {
        let session = try await open(servers, resume: resume, mode: CodexModes.plan, previous: previous,
                                     hasNoFolder: hasNoFolder)
        let log = EventLog(session)
        try await session.send(UserInput(text: "plan it"))
        let server = try #require(servers.last)
        server.send(["method": "turn/started", "params": ["threadId": .string(threadID), "turn": ["id": "t"]]])
        server.send(["method": "item/completed", "params": [
            "threadId": .string(threadID), "turnId": "t", "item": ["type": "plan", "id": "p", "text": "# Plan"],
        ]])
        _ = await log.wait { $0.contains { $0.approval != nil } }
        #expect(await log.events.compactMap(\.permissionMode).allSatisfy { $0 == CodexModes.plan })
        var offered: String?
        if case .plan(_, let approvals) = await log.events.compactMap(\.approval).first?.kind {
            offered = approvals.first?.modeID
        }
        await session.close()
        let turn = try #require(await servers.requests("turn/start").first)
        #expect(turn["collaborationMode"]?["mode"] == "plan")
        let method = resume == nil ? "thread/start" : "thread/resume"
        return (try #require(await servers.requests(method).first), offered, turn)
    }

    private static func modeFields(_ params: JSONValue) -> [String: JSONValue] {
        (params.objectValue ?? [:]).filter { ["sandbox", "approvalPolicy", "approvalsReviewer"].contains($0.key) }
    }

    @Test(arguments: [nil, threadID], [CodexModes.readOnly, CodexModes.workspace, CodexModes.autoReview,
                                       CodexModes.fullAccess, "custom:workspaceWrite:never"])
    func planRunsInTheModeBeforeIt(resume: String?, previous: String) async throws {
        let servers = Servers(path: "/tmp/no-such-rollout.jsonl", config: Self.fullAccess)
        let plan = try await Self.plan(servers, resume: resume, previous: previous)
        #expect(Self.modeFields(plan.params) == CodexModes.openFields(for: previous, profiles: nil))
        #expect(plan.implementsIn == previous)
        #expect(plan.turn["sandboxPolicy"] == nil)
        #expect(await servers.requests("thread/read").isEmpty)
    }

    /// The previous mode is what the user had, so a different last sandbox does not count, nor refuse the open.
    @Test func theModeBeforePlanWinsOverTheLastOne() async throws {
        try await Self.withRollout([Self.context("read-only")]) { file in
            let plan = try await Self.plan(Servers(path: file.path, config: Self.fullAccess), resume: Self.threadID,
                                           previous: CodexModes.fullAccess)
            #expect(plan.params["sandbox"] == "danger-full-access")
        }
    }

    @Test(arguments: [nil, threadID], [nil, CodexModes.plan, "acceptEdits", "profile:gone"])
    func planWithNothingKnownRunsInWorkspace(resume: String?, previous: String?) async throws {
        for config in [Self.fullAccess, nil] {
            let servers = Servers(path: "/tmp/no-such-rollout.jsonl", config: config, approval: "never")
            let plan = try await Self.plan(servers, resume: resume, previous: previous)
            #expect(Self.modeFields(plan.params) == [
                "sandbox": "workspace-write", "approvalPolicy": "on-request", "approvalsReviewer": "user",
            ])
            #expect(plan.implementsIn == CodexModes.workspace)
        }
        for sandbox in ["read-only", "workspace-write"] {
            let servers = Servers(path: nil, config: ["sandbox_mode": .string(sandbox)])
            let plan = try await Self.plan(servers, resume: resume, previous: previous)
            #expect(Self.modeFields(plan.params).isEmpty)
        }
    }

    @Test func planOfASessionLastInFullAccessKeepsIt() async throws {
        try await Self.withRollout([Self.context("danger-full-access", approval: "never")]) { file in
            let servers = Servers(path: file.path, config: Self.fullAccess, approval: "never")
            let plan = try await Self.plan(servers, resume: Self.threadID, previous: nil)
            #expect(plan.params == Self.bare)
            #expect(plan.implementsIn == CodexModes.fullAccess)
        }
    }

    /// Its sandbox can be sent on the open, but Codex has no policy to correct the rest with.
    @Test func aModeBeforePlanThatCannotBeReappliedDoesNotBlockTheTurn() async throws {
        let plan = try await Self.plan(Servers(path: nil, config: Self.fullAccess), resume: nil,
                                       previous: "custom:readOnly:on-failure")
        #expect(plan.params["sandbox"] == "read-only")
        #expect(plan.turn["sandboxPolicy"] == nil)
    }

    // MARK: - Without a folder

    private static let asking: [String: JSONValue] = [
        "sandbox": "read-only", "approvalPolicy": "on-request", "approvalsReviewer": "user",
        "developerInstructions": .string(CodexNoFolder.instruction + "\n\n" + CodexInstructions.everySession),
    ]

    private static func noFolderOpening(_ resume: String?) -> JSONValue {
        let start: [String: JSONValue] = resume == nil ? ["cwd": .string(folder.path)] : bare.objectValue ?? [:]
        return .object(start.merging(asking) { $1 })
    }

    @Test(arguments: [nil, threadID], [nil, CodexModes.readOnly, CodexModes.workspace, CodexModes.autoReview,
                                       CodexModes.fullAccess, "custom:dangerFullAccess:never", "profile:gone",
                                       "default"])
    func noFolderOpensReadOnly(resume: String?, mode: String?) async throws {
        try await Self.withRollout([Self.context("danger-full-access", approval: "never")]) { file in
            let servers = Servers(path: file.path, config: Self.fullAccess, approval: "never")
            let session = try await Self.engine(servers).open(SessionRequest(
                folder: Self.folder, resumeSessionID: resume, permissionMode: mode,
                previousPermissionMode: CodexModes.fullAccess, extraFolders: [URL(fileURLWithPath: "/tmp/extra")],
                droppedFolders: [URL(fileURLWithPath: "/tmp/dropped")], shownPermissionMode: CodexModes.fullAccess,
                hasNoFolder: true))
            let log = EventLog(try #require(session as? CodexLiveSession))
            #expect(await log.wait(for: .permissionModeChanged(CodexModes.readOnly)))
            try await session.send(UserInput(text: "hi"))
            await session.close()

            let method = resume == nil ? "thread/start" : "thread/resume"
            #expect(await servers.requests(method) == [Self.noFolderOpening(resume)])
            #expect(await servers.requests("thread/read").isEmpty)
            #expect(await servers.requests("thread/settings/update").isEmpty)
            #expect(await servers.requests("turn/start").first?.keys == ["threadId", "input", "clientUserMessageId"])
        }
    }

    @Test(arguments: [nil, threadID], [nil, CodexModes.fullAccess, CodexModes.workspace, CodexModes.plan])
    func planWithoutAFolderIsReadOnlyUnderneath(resume: String?, previous: String?) async throws {
        let servers = Servers(path: nil, config: Self.fullAccess, approval: "never")
        let plan = try await Self.plan(servers, resume: resume, previous: previous, hasNoFolder: true)
        #expect(plan.params == Self.noFolderOpening(resume))
        #expect(plan.implementsIn == CodexModes.readOnly)
    }

    @Test func aShownPlanOpensAsPlanWithoutAFolder() async throws {
        let servers = Servers(path: nil, config: Self.fullAccess)
        let session = try await Self.engine(servers).open(SessionRequest(
            folder: Self.folder, resumeSessionID: Self.threadID, shownPermissionMode: CodexModes.plan,
            hasNoFolder: true))
        let log = EventLog(try #require(session as? CodexLiveSession))
        #expect(await log.wait(for: .permissionModeChanged(CodexModes.plan)))
        await session.close()
        #expect(await servers.requests("thread/resume") == [Self.noFolderOpening(Self.threadID)])
    }

    @Test(arguments: [CodexModes.readOnly, CodexModes.plan], ["workspaceWrite", "dangerFullAccess", "of-tomorrow"])
    func anAnswerLooserThanReadOnlyIsRefused(mode: String, reported: String) async throws {
        for resume in [nil, Self.threadID] {
            let servers = Servers(path: nil, config: Self.fullAccess, reported: reported)
            let error = await #expect(throws: CodexError.notReadOnly) {
                _ = try await Self.open(servers, resume: resume, mode: mode, hasNoFolder: true)
            }
            #expect(error?.localizedDescription
                == "Codex would not open this session read-only, so Shuttle closed it.")
        }
    }

    @Test func theNoFolderInstructionIsTheTestedOne() {
        #expect(CodexNoFolder.instruction == """
            This conversation has no project folder. Only a new file needs a place: before you create one, ask the \
            user where to save it and wait for the answer; never pick a place yourself. Running commands, reading \
            files and changing files that already exist need no folder, so do those without asking where. The sandbox \
            starts read-only. To write in a folder the user has given, or to a file that already exists, request \
            escalated permissions for that command or edit, so the user can approve it. Do not refuse because the \
            sandbox is read-only.
            """)
        #expect(CodexEngine().descriptor.capabilities.noFolderModes == [CodexModes.readOnly, CodexModes.plan])
    }

    @Test func theReasonOfAnUnreadModeReadsAsASentence() {
        let text = CodexError.lastModeUnread(reason: CodexError.timedOut.localizedDescription).localizedDescription
        #expect(text.contains("in time. Choose"))
    }

    /// An answer that is not what was sent is corrected before the plan is made.
    @Test func theModeBeforePlanGoesWithTheFirstTurnToo() async throws {
        let servers = Servers(path: nil, config: Self.fullAccess, reported: "dangerFullAccess")
        let plan = try await Self.plan(servers, resume: nil, previous: CodexModes.readOnly)
        #expect(plan.turn["sandboxPolicy"] == ["type": "readOnly"])
        #expect(plan.turn["approvalPolicy"] == "on-request")
    }

    @Test func aThreadLeftInPlanShowsPlan() async throws {
        try await Self.withRollout([
            Self.context("workspace-write"), Self.applied(Self.managed(Self.writable), mode: "plan"),
        ]) { file in
            let engine = Self.engine(Servers(path: file.path, config: Self.fullAccess))
            let shown = await engine.resumeSettings(of: Self.threadID, in: Self.folder)
            #expect(shown?.permissionMode == CodexModes.plan)
            #expect(shown?.previousPermissionMode == CodexModes.workspace)
        }
    }

    /// A resume keeps a named profile (spike C20), and a sandbox sent with it would replace the profile.
    @Test func anActiveProfileIsLeftAlone() async throws {
        let cases: [(JSONValue, String, String, String)] = [
            (Self.managed(Self.writable), "reviewers", "profile:reviewers", "workspaceWrite"),
            (Self.managed(Self.writable), ":workspace", CodexModes.workspace, "workspaceWrite"),
            (Self.disabled, ":danger-full-access", "custom:dangerFullAccess:on-request", "dangerFullAccess"),
        ]
        for (permissions, profile, shown, reported) in cases {
            try await Self.withRollout([
                Self.context("read-only"), Self.applied(permissions, profile: profile),
            ]) { file in
                let servers = Servers(path: file.path, config: Self.fullAccess, reported: reported)
                let opened = try await Self.reopen(servers)
                #expect(opened.params == Self.bare, "\(profile)")
                #expect(opened.shown == shown)
            }
        }
    }

    @Test func aNewSessionReadsNothing() async throws {
        let servers = Servers(path: nil, config: Self.fullAccess)
        await (try Self.engine(servers).open(SessionRequest(folder: Self.folder))).close()
        #expect(await servers.requests("thread/read").isEmpty)
        #expect(await servers.requests("thread/start") == [["cwd": .string(Self.folder.path)]])
    }

    // MARK: - Failing closed

    @Test func aLooserAnswerRefusesToOpen() async throws {
        for lines in [[Self.context("workspace-write")], [Self.context("danger-full-access")]] {
            try await Self.withRollout(lines) { file in
                let servers = Servers(path: file.path, config: ["sandbox_mode": "workspace-write"],
                                      reported: "dangerFullAccess")
                await #expect(throws: CodexError.looserSandbox) {
                    _ = try await Self.engine(servers).open(SessionRequest(folder: Self.folder,
                                                                           resumeSessionID: Self.threadID))
                }
            }
        }
    }

    @Test func aFailedReadingRefusesToOpen() async throws {
        let resumes = Mutex(0)
        let engine = CodexEngine(codexHome: CodexEngineTests.home, transport: { _ in
            ScriptedTransport { method, _ in
                if method == "thread/resume" { resumes.withLock { $0 += 1 } }
                return method == "thread/read" ? ["error": ["code": -32600, "message": "no"]] : ["result": [:]]
            }
        })
        #expect(await engine.resumeSettings(of: Self.threadID, in: Self.folder)?.permissionMode == nil)
        let refused = CodexError.lastModeUnread(reason: "Codex did not accept the request: no")
        await #expect(throws: refused) {
            _ = try await engine.open(SessionRequest(folder: Self.folder, resumeSessionID: Self.threadID))
        }
        #expect(CodexError.looserSandbox.localizedDescription
            == "Codex would have opened this session with more access than Shuttle showed. "
            + "Choose a permission mode other than Plan, and the session opens in it.")
        for error in [refused, .looserSandbox] {
            #expect(error.localizedDescription.hasSuffix(
                "Choose a permission mode other than Plan, and the session opens in it."))
        }
        #expect(resumes.withLock { $0 } == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSlowAnswerIsNoAnswer() async throws {
        let silent: ScriptedTransport.Answer = { method, _ in method == "initialize" ? ["result": [:]] : nil }
        let engine = CodexEngine(codexHome: CodexEngineTests.home, resumeLimit: .milliseconds(100),
                                 transport: { _ in ScriptedTransport(answer: silent) })
        let start = ContinuousClock.now
        #expect(await engine.resumeSettings(of: Self.threadID, in: Self.folder)?.permissionMode == nil)
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func aServerThatCannotStartSaysWhy() async throws {
        let engine = CodexEngine(codexHome: CodexEngineTests.home, transport: { _ in
            let server = ScriptedTransport(exitCode: 1, stderrTail: "config.toml is not valid\n")
            server.terminateNow()
            return server
        })
        await #expect(throws: CodexError.exited(message: "config.toml is not valid")) {
            _ = try await engine.open(SessionRequest(folder: Self.folder, resumeSessionID: Self.threadID))
        }
    }
}

extension EngineEvent {
    var extraFolders: [URL]? { if case .extraFoldersChanged(let folders) = self { folders } else { nil } }
    var permissionMode: String? { if case .permissionModeChanged(let mode) = self { mode } else { nil } }
}
