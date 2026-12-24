import Foundation
import ShuttleCore
import Synchronization
@testable import CodexEngine

/// Collects a session's `events` until they finish.
actor EventLog {
    private(set) var events: [EngineEvent] = []
    private(set) var finished = false

    init(_ session: CodexLiveSession) {
        let stream = session.events
        Task { [weak self] in
            for await event in stream { await self?.append(event) }
            await self?.finish()
        }
    }

    private func append(_ event: EngineEvent) { events.append(event) }
    private func finish() { finished = true }

    /// True once `condition` holds; false after `timeout`.
    func wait(timeout: Duration = .seconds(5), until condition: @Sendable ([EngineEvent]) -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition(events) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition(events)
    }

    func wait(for event: EngineEvent) async -> Bool {
        await wait { $0.contains(event) }
    }

    func waitUntilFinished() async -> Bool {
        for _ in 0..<500 {
            if finished { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return finished
    }
}

extension JSONValue {
    /// `everyThreadOpensWithThePlanToolOn` and `theUsersOwnInstructionsAreKept` pin what this leaves out.
    var withoutWhatEveryOpenCarries: JSONValue {
        guard case .object(var fields) = self, fields["config"] == ["tools": ["update_plan": ["enabled": true]]] else {
            return self
        }
        fields["config"] = nil
        if fields["developerInstructions"] == .string(AgentInstructions.shownFiles) {
            fields["developerInstructions"] = nil
        }
        return .object(fields)
    }
}

/// A session on a server that answers every request; the test plays the turns.
struct CodexSessionHarness {
    static let threadID = "01a2953a-e303-7772-925c-000000000001"
    static let folder = "/tmp/shuttle-codex-tests"

    let transport: ScriptedTransport
    let session: CodexLiveSession
    let log: EventLog

    /// `thread` overrides fields of the `thread/start` and `thread/resume` answer, `answers` whole answers by method.
    static func open(_ request: SessionRequest? = nil, thread: [String: JSONValue] = [:],
                     exitCode: Int32 = 0, stderrTail: String = "", scratch: CodexScratchThread? = nil,
                     drift: DriftRecorder? = nil,
                     answers: @escaping ScriptedTransport.Answer = { _, _ in nil }) async throws -> CodexSessionHarness {
        let standard = try standardAnswers(thread: thread)
        let transport = ScriptedTransport(exitCode: exitCode, stderrTail: stderrTail) { method, params in
            answers(method, params) ?? standard(method, params)
        }
        let session = try await CodexLiveSession.open(request ?? SessionRequest(folder: URL(fileURLWithPath: folder)),
                                                      connection: CodexConnection(transport: transport,
                                                                                  requestTimeout: .seconds(5)),
                                                      scratch: scratch, drift: drift)
        return CodexSessionHarness(transport: transport, session: session, log: EventLog(session))
    }

    static func threadAnswer(_ overrides: [String: JSONValue] = [:]) -> JSONValue {
        let fields: [String: JSONValue] = [
            "thread": ["id": .string(threadID)], "model": "gpt-6.3-astra", "reasoningEffort": "medium",
            "serviceTier": "default", "cwd": .string(folder), "runtimeWorkspaceRoots": [.string(folder)],
            "approvalPolicy": "on-request", "approvalsReviewer": "user", "activePermissionProfile": nil,
            "sandbox": ["type": "readOnly", "networkAccess": false],
        ]
        return .object(fields.merging(overrides) { $1 })
    }

    private static func standardAnswers(thread: [String: JSONValue]) throws -> ScriptedTransport.Answer {
        let models = try MapperHarness.result("codex-model-list", line: 5)
        let skills = try MapperHarness.result("codex-skills", line: 5)
        let profiles = try MapperHarness.result("codex-permission-profiles-and-modes", line: 6)
        let modes = try MapperHarness.result("codex-permission-profiles-and-modes", line: 8)
        let opened = threadAnswer(thread)
        let turns = Mutex(0)
        return { method, _ in
            switch method {
            case "model/list": return ["result": models]
            case "skills/list": return ["result": skills]
            case "permissionProfile/list": return ["result": profiles]
            case "collaborationMode/list": return ["result": modes]
            case "config/read":
                return ["result": ["config": ["model": "secret", "sandbox_workspace_write": [
                    "network_access": true, "writable_roots": ["/tmp/configured"], "exclude_slash_tmp": false,
                ]]]]
            case "thread/start", "thread/resume": return ["result": opened]
            case "turn/start":
                let number = turns.withLock { $0 += 1; return $0 }
                return ["result": ["turn": ["id": .string("turn-\(number)")]]]
            case "thread/prepareApprovedPlan": return ["result": ["prompt": "Implement the plan."]]
            default: return ["result": [:]]
            }
        }
    }

    // MARK: - What the session wrote

    /// The params of every request of `method`, in order.
    func requests(_ method: String) async -> [JSONValue] {
        await transport.written.filter { $0["method"]?.stringValue == method }
            .map { ($0["params"] ?? .null).withoutWhatEveryOpenCarries }
    }

    /// The `count`th request of `method`, once it was written; nil after 5 s.
    func request(_ method: String, _ count: Int = 1) async -> JSONValue? {
        for _ in 0..<500 {
            let found = await requests(method)
            if found.count >= count { return found[count - 1] }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    /// What the session answered to the server's request `id`; nil after 5 s.
    func reply(to id: JSONValue) async -> JSONValue? {
        for _ in 0..<500 {
            if let found = await transport.written.first(where: { $0["method"] == nil && $0["id"] == id }) {
                return found
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    // MARK: - What the server does

    func notify(_ method: String, _ params: [String: JSONValue]) {
        transport.send(["method": .string(method),
                        "params": .object(params.merging(["threadId": .string(Self.threadID)]) { mine, _ in mine })])
    }

    /// Returns once the session has seen it.
    func startTurn(_ id: String) async {
        let before = await log.events.filter(\.turnStarted).count
        notify("turn/started", ["turn": ["id": .string(id)]])
        _ = await log.wait { $0.filter(\.turnStarted).count > before }
    }

    func finishTurn(_ id: String, status: String = "completed") async {
        let before = await log.events.compactMap(\.turnFinished).count
        notify("turn/completed", ["turn": ["id": .string(id), "status": .string(status)]])
        _ = await log.wait { $0.compactMap(\.turnFinished).count > before }
    }

    func item(_ item: JSONValue, turn: String, completed: Bool) {
        notify(completed ? "item/completed" : "item/started", ["turnId": .string(turn), "item": item])
    }

    func request(id: JSONValue, _ method: String, _ params: [String: JSONValue]) {
        transport.send(["id": id, "method": .string(method),
                        "params": .object(params.merging(["threadId": .string(Self.threadID)]) { mine, _ in mine })])
    }

    /// The request's id once its card is up; nil after 5 s.
    func card(where matches: @escaping @Sendable (ApprovalRequest) -> Bool = { _ in true }) async -> String? {
        _ = await log.wait { $0.compactMap(\.approval).contains(where: matches) }
        return await log.events.compactMap(\.approval).last(where: matches)?.id
    }
}

extension JSONValue {
    var keys: Set<String> { Set(objectValue?.keys.map { $0 } ?? []) }
}
