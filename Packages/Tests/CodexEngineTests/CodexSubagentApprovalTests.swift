import Foundation
import ShuttleCore
import Testing
@testable import CodexEngine

/// What a subagent asks for. See docs/notes/implementation-notes.md#codex-approvals-and-questions
@Suite struct CodexSubagentApprovalTests {
    private typealias Harness = CodexSessionHarness

    private static let accepted = "codex-p7-subagent-approval-accept"
    private static let captures = [accepted, "codex-p7-subagent-approval-declined",
                                   "codex-p7-subagent-approval-cancelled"]

    // MARK: - Captures

    /// Line 14 and 15 name the child, 23 is its request.
    @Test(arguments: captures)
    func childApprovalShowsCardOnly(_ name: String) throws {
        let run = try MapperHarness.run(name)
        let child = try #require(run.events.compactMap(\.taskStarted).first?.id)
        let requests = run.events.compactMap(\.approval)
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(run.eventsByLine[23] == [.approvalRequested(request)])
        #expect(request.id == "0" && request.toolCallID == nil)
        #expect(["outside_touch", "cmd_decline"].contains(request.requester))
        guard case .tool("Command", let summary, let detail?, "this exact command", nil) = request.kind else {
            Issue.record("not a command: \(request.kind)")
            return
        }
        #expect(summary.hasPrefix("touch ../p7b-sub-outside/"))
        #expect(detail == "May I create the requested file outside the workspace?")

        let lines = try FixtureReplay.load(name)
        for (offset, line) in lines.enumerated() where line.params["threadId"]?.stringValue == child {
            for event in run.eventsByLine[offset + 1] ?? [] {
                switch event {
                case .approvalRequested, .taskProgress, .taskFinished: break
                default: Issue.record("line \(offset + 1): \(event)")
                }
            }
        }
        #expect(run.events.filter(\.turnStarted).count == 1)
        #expect(run.events.compactMap(\.turnFinished).map(\.outcome) == [.completed])
    }

    @Test func childFileChangeNamesItsPaths() throws {
        let run = try MapperHarness.run("codex-p7-subagent-file-approval-accept")
        let request = try #require(run.events.compactMap(\.approval).first)
        #expect(request.requester == "outside_file" && request.toolCallID == nil)
        guard case .tool("Edit", let summary, _, _, _) = request.kind else {
            Issue.record("not an edit: \(request.kind)")
            return
        }
        #expect(summary.hasSuffix("/p7b-sub-outside/file-accept.txt"))
        #expect(run.events.compactMap(\.toolCall).allSatisfy { $0.kind != .edit })
        // The child's own item/started.
        #expect(run.eventsByLine[21]?.allSatisfy { $0.taskProgress != nil } != false)
    }

    // MARK: - Live

    /// A turn of the session with one running subagent; the child's own turn is `child-turn`.
    private static func withChild(nickname: String? = nil) async throws -> Harness {
        let harness = try await Harness.open()
        try await harness.session.send(UserInput(text: "one"))
        await harness.startTurn("turn-1")
        await startChild("kid", harness, nickname: nickname)
        return harness
    }

    static func startChild(_ child: String, _ harness: CodexSessionHarness, nickname: String? = nil) async {
        harness.item(["type": "subAgentActivity", "id": .string("call-" + child), "kind": "started",
                      "agentThreadId": .string(child), "agentPath": .string("/root/path_" + child),
                      "agentNickname": nickname.map(JSONValue.string) ?? .null], turn: "turn-1", completed: true)
        harness.notify("turn/started", ["threadId": .string(child), "turn": [
            "id": .string(child + "-turn"), "rootTurnId": "turn-1",
        ]])
        _ = await harness.log.wait { $0.contains { $0.taskStarted?.id == child } }
    }

    private static func ask(_ harness: Harness, id: Double, _ method: String = "item/commandExecution/requestApproval",
                            thread: String = "kid", _ params: [String: JSONValue] = [:]) async {
        harness.request(id: .number(id), method, [
            "threadId": .string(thread), "turnId": "kid-turn", "itemId": "exec-1", "command": "/bin/zsh -lc 'touch a'",
        ].merging(params) { $1 })
        _ = await harness.card { $0.id == String(Int(id)) }
    }

    @Test func theNicknameNamesTheRequester() async throws {
        let harness = try await Self.withChild(nickname: "Planck")
        await Self.ask(harness, id: 0)
        #expect(await harness.log.events.compactMap(\.approval).first?.requester == "Planck")
    }

    @Test func childAnswersMapToWire() async throws {
        let decisions: [(ApprovalDecision, JSONValue)] = [
            (.allow, "accept"), (.allowForSession, "acceptForSession"),
            (.deny(message: "no", interrupt: false), "decline"), (.deny(message: "no", interrupt: true), "decline"),
        ]
        let harness = try await Self.withChild()
        for (index, (decision, wire)) in decisions.enumerated() {
            for (offset, method) in ["item/commandExecution/requestApproval", "item/fileChange/requestApproval"]
                .enumerated() {
                let id = Double(index * 2 + offset)
                await Self.ask(harness, id: id, method)
                try await harness.session.respond(to: String(Int(id)), with: decision)
                #expect(await harness.reply(to: .number(id))?["result"] == ["decision": wire])
            }
        }
        await #expect(throws: ApprovalNotPending.self) { try await harness.session.respond(to: "0", with: .allow) }
    }

    @Test func childDenyLeavesParentTurn() async throws {
        let harness = try await Self.withChild()
        await Self.ask(harness, id: 0)
        try await harness.session.respond(to: "0", with: .deny(message: "use a.txt", interrupt: true))
        await Self.ask(harness, id: 1)
        try await harness.session.respond(to: "1", with: .deny(message: "use a.txt", interrupt: false))
        await Self.ask(harness, id: 2, "item/permissions/requestApproval",
                       ["permissions": ["network": ["enabled": true]]])
        try await harness.session.respond(to: "2", with: .deny(message: "use a.txt", interrupt: true))
        #expect(await harness.reply(to: 2)?["result"] == ["permissions": [:], "scope": "turn"])

        await harness.finishTurn("turn-1")
        try await Task.sleep(for: .milliseconds(50))
        #expect(await harness.requests("turn/interrupt").isEmpty)
        #expect(await harness.requests("turn/steer").isEmpty)
        #expect(await harness.requests("turn/start").count == 1)
    }

    @Test func resolvedChildRequestIsWithdrawn() async throws {
        let harness = try await Self.withChild()
        await Self.ask(harness, id: 0)
        harness.notify("serverRequest/resolved", ["threadId": "kid", "requestId": 0])
        #expect(await harness.log.wait(for: .approvalWithdrawn(id: "0")))
        await #expect(throws: ApprovalNotPending.self) { try await harness.session.respond(to: "0", with: .allow) }
    }

    /// A subagent's own subagent, which nothing announces on the session's thread.
    @Test func aNestedSubagentGetsACard() async throws {
        let harness = try await Self.withChild()
        harness.notify("item/started", ["threadId": "stranger", "item": [
            "type": "fileChange", "id": "exec-9", "changes": [["path": "/tmp/nested.md", "kind": ["type": "add"]]],
        ]])
        await Self.ask(harness, id: 5, "item/fileChange/requestApproval", thread: "stranger", ["itemId": "exec-9"])
        await Self.ask(harness, id: 6, thread: "stranger")
        let requests = await harness.log.events.compactMap(\.approval)
        #expect(requests.map(\.requester) == ["a subagent", "a subagent"])
        #expect(requests.first?.files == ["/tmp/nested.md"])
        try await harness.session.respond(to: "5", with: .deny(message: "use a.txt", interrupt: true))
        #expect(await harness.reply(to: 5)?["result"] == ["decision": "decline"])
        #expect(await harness.requests("turn/interrupt").isEmpty)

        harness.notify("turn/completed", ["threadId": "stranger", "turn": ["id": "s-turn", "status": "completed"]])
        #expect(await harness.log.wait(for: .approvalWithdrawn(id: "6")))
        await Self.ask(harness, id: 7, thread: "stranger")
        harness.notify("serverRequest/resolved", ["threadId": "stranger", "requestId": 7])
        #expect(await harness.log.wait(for: .approvalWithdrawn(id: "7")))
        #expect(await harness.log.events.compactMap(\.taskFinished).isEmpty)
    }

    /// Codex says nothing on the session's own thread about a child that was interrupted.
    @Test func anInterruptedChildEndsItsTaskInTheCapture() throws {
        let run = try MapperHarness.run("codex-p7-subagent-approval-parent-interrupted")
        #expect(run.eventsByLine[28]?.compactMap(\.turnFinished).map(\.outcome) == [.interrupted])
        #expect(run.eventsByLine[34]?.compactMap(\.taskFinished).map(\.status) == [.stopped])
        #expect(run.events.filter { $0 == .approvalWithdrawn(id: "0") }.count == 1)
        #expect(run.mapper.openChildTurns.isEmpty && run.mapper.pendingRequest("0") == nil)
    }

    @Test(arguments: [("failed", [TaskStatus.failed]), ("completed", [])])
    func onlyAChildThatDidNotCompleteEndsItsTaskItself(status: String, ends: [TaskStatus]) async throws {
        let harness = try await Self.withChild()
        harness.notify("turn/completed", ["threadId": "kid", "turn": ["id": "kid-turn", "status": .string(status)]])
        await harness.finishTurn("turn-1")
        #expect(await harness.log.events.compactMap(\.taskFinished).map(\.status) == ends)
    }

    /// Codex ends only the session's own turn with it.
    @Test func aStoppingNoToTheSessionsOwnRequestStopsTheChildren() async throws {
        for note in [nil, "use a.txt"] {
            let harness = try await Self.withChild()
            await Self.ask(harness, id: 0, thread: Harness.threadID)
            try await harness.session.respond(to: "0", with: .deny(message: note, interrupt: true))
            #expect(await harness.reply(to: 0)?["result"] == ["decision": "cancel"])
            #expect(await harness.requests("turn/interrupt") == [["threadId": "kid", "turnId": "kid-turn"]])
        }
        let harness = try await Self.withChild()
        await Self.ask(harness, id: 0, thread: Harness.threadID)
        try await harness.session.respond(to: "0", with: .deny(message: nil, interrupt: false))
        #expect(await harness.requests("turn/interrupt").isEmpty)
    }

    @Test func anInterruptedChildEndsItsTask() async throws {
        let harness = try await Self.withChild()
        await Self.ask(harness, id: 0)
        harness.notify("turn/completed", ["threadId": "kid", "turn": ["id": "kid-turn", "status": "interrupted"]])
        #expect(await harness.log.wait { $0.contains { $0.taskFinished != nil } })
        let events = await harness.log.events
        #expect(events.compactMap(\.taskFinished).map(\.status) == [.stopped])
        #expect(events.contains(.approvalWithdrawn(id: "0")))
        #expect(events.compactMap(\.turnFinished).isEmpty)
    }
}
