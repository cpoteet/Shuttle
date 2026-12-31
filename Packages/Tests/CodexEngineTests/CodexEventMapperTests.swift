import Foundation
import ShuttleCore
import Testing
@testable import CodexEngine

@Suite struct CodexEventMapperTests {
    @Test func commandEditTurn() throws {
        let run = try MapperHarness.run("codex-turn-command-edit-plan")
        #expect(run.events.filter(\.turnStarted).count == 1)
        let finishes = run.events.compactMap(\.turnFinished)
        #expect(finishes.count == 1)

        let command = try #require(run.events.compactMap(\.toolCall).first { $0.id.hasPrefix("exec-38225d1c") })
        #expect(command.kind == .command)
        #expect(command.summary == "for i in 1 2 3 4 5; do echo tick $i; sleep 0.4; done")
        let commandResult = try #require(run.events.compactMap(\.toolResult).first { $0.toolCallID == command.id })
        #expect(!commandResult.isError)
        #expect(commandResult.text == "tick 1\ntick 2\ntick 3\ntick 4\ntick 5\n")

        let changes = run.events.compactMap(\.toolResult).compactMap(\.fileChange)
        let data = try #require(changes.first { $0.path.hasSuffix("/data.txt") })
        #expect(!data.isNewFile && data.added == 1 && data.removed == 1)
        let hello = try #require(changes.first { $0.path.hasSuffix("/hello.txt") })
        #expect(hello.isNewFile && hello.added == 1 && hello.removed == 0)
        #expect(hello.hunks.first?.lines == [DiffLine(kind: .added, text: "hi")])
        #expect(run.events.compactMap(\.toolCall).filter { $0.kind == .edit }.count == 2)

        let finalText = run.events.compactMap(\.assistantText)
            .last { $0.id == "msg_071f93637353cd32016b2840a3303887d2ba25113bed52056d" }?.text
        #expect(finalText == "The counter command ran and printed `tick 1` through `tick 5`. I changed the first line of "
            + "`data.txt` to `beta` and added `hello.txt` containing `hi`.")

        let usage = try #require(finishes.first)
        #expect(usage.outcome == .completed)
        #expect(usage.durationMs == 26677)
        #expect(usage.inputTokens == 137_643 - 116_955)
        #expect(usage.cacheReadTokens == 116_955)
        #expect(usage.cacheCreationTokens == 0)
        #expect(usage.outputTokens == 525)
        #expect(usage.tokensKnown)
    }

    @Test func streamedTextAccumulatesUnderTheItemID() throws {
        let run = try MapperHarness.run("codex-turn-command-edit-plan")
        let texts = run.events.compactMap(\.assistantText)
            .filter { $0.id == "msg_071f93637353cd32016b284090100c87d2bae84ef03f744f3e" }.map(\.text)
        #expect(texts.count > 2)
        #expect(texts.first == "I")
        for (earlier, later) in zip(texts, texts.dropFirst()) { #expect(later.hasPrefix(earlier)) }
    }

    @Test func liveAndHistoryAgree() throws {
        let live = try MapperHarness.run("codex-turns-live")
        let turns = try #require(MapperHarness.result("codex-thread-read", line: 12)["data"]?.arrayValue)
        let history = CodexEventMapper.historyEntries(turns: turns)

        let historyEvents = history.compactMap { entry -> EngineEvent? in
            if case .event(let event) = entry { event } else { nil }
        }
        #expect(Rows.of(live.events) == Rows.of(historyEvents))
        #expect(Rows.of(live.events).count == 10)
        #expect(live.events.compactMap(\.turnFinished).map(\.durationMs)
            == historyEvents.compactMap(\.turnFinished).map(\.durationMs))
        #expect(historyEvents.filter(\.turnStarted).count == 2)
        #expect(historyEvents.compactMap(\.turnFinished).allSatisfy { !$0.tokensKnown })

        let messages = history.compactMap { entry -> UserMessage? in
            if case .userMessage(let message) = entry { message } else { nil }
        }
        #expect(messages.map(\.id) == [UUID(uuidString: "01a29538-7d32-7ac1-9020-97074ba55769"),
                                       UUID(uuidString: "01a29538-8e97-71b2-8152-fc90e3d0e5ec")])
        #expect(messages.last?.text == "In notes.txt change the line beta to BETA using apply_patch, then reply with "
            + "one word: done.")
    }

    @Test func historyHasNoTaskEvents() {
        let turn: JSONValue = ["id": "t1", "status": "completed", "durationMs": 10, "items": [
            ["type": "subAgentActivity", "id": "c1", "kind": "started", "agentThreadId": "kid", "agentPath": "/root/w"],
            ["type": "subAgentActivity", "id": "c2", "kind": "completed", "agentThreadId": "kid", "agentPath": "/root/w"],
        ]]
        let events = CodexEventMapper.historyEntries(turns: [turn]).compactMap { entry -> EngineEvent? in
            if case .event(let event) = entry { event } else { nil }
        }
        #expect(!events.contains { event in
            switch event {
            case .taskStarted, .taskFinished, .taskProgress, .taskUpdated, .runningTasks: true
            default: false
            }
        })
        #expect(events.compactMap(\.toolCall).map(\.kind) == [.subagent])
        #expect(events.compactMap(\.toolResult).map(\.toolCallID) == ["c1"])
    }

    @Test func historyUserMessageKeepsImagesAndSkills() {
        let turn: JSONValue = ["id": "t1", "status": "completed", "durationMs": 10, "items": [
            ["type": "userMessage", "id": "01a29547-0000-7000-8000-000000000001", "clientId": nil, "content": [
                ["type": "localImage", "path": "/tmp/red.png"],
                ["type": "text", "text": "What colour?"],
            ]],
            ["type": "userMessage", "id": "01a29547-0000-7000-8000-000000000002", "clientId": nil, "content": [
                ["type": "skill", "name": "shout-word", "path": "/x/SKILL.md"],
            ]],
        ]]
        let messages = CodexEventMapper.historyEntries(turns: [turn]).compactMap { entry -> UserMessage? in
            if case .userMessage(let message) = entry { message } else { nil }
        }
        #expect(messages.count == 2)
        #expect(messages.first?.text == "What colour?")
        #expect(messages.first?.attachments.map(\.kind) == [.image])
        #expect(messages.first?.attachments.first?.fileURL == URL(fileURLWithPath: "/tmp/red.png"))
        #expect(messages.last?.text == "$shout-word")
    }

    @Test func historyShowsWhatWasTyped() {
        func shown(_ text: String, skills: [String]) -> String? {
            let skillParts: [JSONValue] = skills.map {
                ["type": "skill", "name": .string($0), "path": .string("/skills/\($0)/SKILL.md")]
            }
            let content: [JSONValue] = [["type": "text", "text": .string(text)]] + skillParts
            return CodexItems.userMessage(["type": "userMessage", "id": "01a29547-0000-7000-8000-000000000003",
                                           "content": .array(content)])?.text
        }
        #expect(shown("fix it with $probe please", skills: ["probe"]) == "fix it with /probe please")
        #expect(shown("$probe,\nthen $probe-word and $probe.", skills: ["probe", "probe-word"])
            == "/probe,\nthen /probe-word and /probe.")
        #expect(shown("echo $HOME with $probe", skills: ["probe"]) == "echo $HOME with /probe")
        #expect(shown("echo $HOME", skills: []) == "echo $HOME")
    }

    private static func sentAtMs(_ turns: [JSONValue]) -> [Int?] {
        CodexEventMapper.historyEntries(turns: turns).compactMap { entry -> UserMessage? in
            if case .userMessage(let message) = entry { message } else { nil }
        }.map { $0.sentAt.map { Int(($0.timeIntervalSince1970 * 1_000).rounded()) } }
    }

    @Test func userMessagesCarryTheirStart() throws {
        let turns = try #require(MapperHarness.result("codex-thread-read", line: 12)["data"]?.arrayValue)
        #expect(Self.sentAtMs(turns) == [1_797_799_836_979, 1_797_799_841_431])
    }

    @Test func aMessageWithoutAStartTakesItsTurns() {
        func message(_ last: Int) -> JSONValue {
            ["type": "userMessage", "id": .string("01a29547-0000-7000-8000-00000000000\(last)"),
             "content": [["type": "text", "text": "Go"]]]
        }
        let turn: JSONValue = ["id": "t1", "status": "completed", "durationMs": 10, "startedAt": 1_797_799_841,
                               "items": [message(1), message(2)]]
        let without: JSONValue = ["id": "t2", "status": "completed", "durationMs": 10, "items": [message(3)]]
        #expect(Self.sentAtMs([turn, without]) == [1_797_799_841_000, nil, nil])
    }

    @Test func childThreadEventsOnlyUpdateTheSubagentTask() throws {
        let run = try MapperHarness.run("codex-subagent")
        let child = "01a2953f-7726-71e0-854e-a9caedda59eb"
        #expect(run.events.filter(\.turnStarted).count == 1)
        #expect(run.events.compactMap(\.turnFinished).count == 1)
        #expect(!run.events.compactMap(\.assistantText).contains { $0.id.hasPrefix("msg_00abc1135b1a520c") })
        #expect(run.events.compactMap(\.contextUsage).map(\.usedTokens) == [16721, 16764, 16831])
        #expect(run.events.compactMap(\.approval).isEmpty)

        let task = try #require(run.events.compactMap(\.taskStarted).first)
        #expect(task.id == child && task.kind == .subagent && task.description == "child")
        #expect(!task.canStop)
        #expect(task.model == "gpt-6-luna")
        let progress = run.events.compactMap(\.taskProgress).filter { $0.id == child }
        #expect(progress.contains { $0.output == .conversation(child) })
        #expect(progress.compactMap(\.activity) == ["child-ok"])
        #expect(run.events.compactMap(\.taskFinished).map(\.id) == [child])
        #expect(run.events.compactMap(\.taskFinished).first?.status == .completed)

        let usage = try #require(run.events.compactMap(\.turnFinished).first)
        #expect(usage.inputTokens == 50244 - 45061 && usage.cacheReadTokens == 45061 && usage.outputTokens == 72)

        // Line 32 is the child's own turn/completed; line 28 its token usage.
        #expect(run.eventsByLine[32] == nil)
        #expect(run.eventsByLine[28] == nil)
    }

    @Test func childProgressIsThrottledToOnePerSecond() {
        var mapper = CodexEventMapper(threadID: "parent")
        _ = mapper.map(.notification(method: "turn/started", params: ["threadId": "parent", "turn": ["id": "t1"]]))
        _ = mapper.map(.notification(method: "item/completed", params: [
            "threadId": "parent", "turnId": "t1",
            "item": ["type": "subAgentActivity", "id": "c1", "kind": "started", "agentThreadId": "kid",
                     "agentPath": "/root/worker"],
        ]))
        func childCommand(_ id: String, at ms: Double) -> [EngineEvent] {
            mapper.map(.notification(method: "item/started", params: [
                "threadId": "kid", "turnId": "kt", "emittedAtMs": .number(ms),
                "item": ["type": "commandExecution", "id": .string(id), "command": .string("/bin/zsh -lc 'ls \(id)'"),
                         "status": "inProgress", "commandActions": []],
            ]))
        }
        #expect(childCommand("a", at: 1000).compactMap(\.taskProgress).map(\.activity) == ["ls a"])
        #expect(childCommand("b", at: 1500).isEmpty)
        #expect(childCommand("c", at: 2100).compactMap(\.taskProgress).map(\.activity) == ["ls c"])
    }

    @Test func lastChildActivityIsKept() {
        var mapper = CodexEventMapper(threadID: "parent")
        _ = mapper.map(.notification(method: "turn/started", params: ["threadId": "parent", "turn": ["id": "t1"]]))
        _ = mapper.map(.notification(method: "item/completed", params: [
            "threadId": "parent", "turnId": "t1",
            "item": ["type": "subAgentActivity", "id": "c1", "kind": "started", "agentThreadId": "kid",
                     "agentPath": "/root/worker"],
        ]))
        func child(_ method: String, at ms: Double, _ params: [String: JSONValue]) -> [String?] {
            mapper.map(.notification(method: method, params: .object(params.merging([
                "threadId": "kid", "turnId": "kt", "emittedAtMs": .number(ms),
            ]) { $1 }))).compactMap(\.taskProgress).map(\.activity)
        }
        func message(_ text: String) -> [String: JSONValue] {
            ["item": ["type": "agentMessage", "id": "m", "text": .string(text)]]
        }
        let turn: [String: JSONValue] = ["turn": ["id": "kt", "rootTurnId": "t1", "status": "completed"]]
        #expect(child("turn/started", at: 900, turn).isEmpty)
        #expect(child("item/completed", at: 1000, message("first")) == ["first"])
        #expect(child("item/completed", at: 1200, message("second")).isEmpty)
        #expect(child("item/completed", at: 1300, message("last")).isEmpty)
        #expect(child("turn/completed", at: 1400, turn) == ["last"])
        #expect(child("turn/completed", at: 1500, turn).isEmpty)
    }

    @Test func otherThreadsNeverReachTheSession() {
        var mapper = CodexEventMapper(threadID: "mine")
        let stranger: [CodexIncoming] = [
            .notification(method: "turn/started", params: ["threadId": "other", "turn": ["id": "t"]]),
            .notification(method: "thread/settings/updated", params: ["threadId": "other",
                                                                      "threadSettings": ["model": "x"]]),
            .notification(method: "thread/tokenUsage/updated", params: [
                "threadId": "other",
                "tokenUsage": ["total": ["totalTokens": 5], "last": ["totalTokens": 5], "modelContextWindow": 10],
            ]),
            .notification(method: "serverRequest/resolved", params: ["threadId": "other", "requestId": 3]),
            .notification(method: "turn/completed", params: ["threadId": "other", "turn": ["id": "t"]]),
        ]
        for incoming in stranger { #expect(mapper.map(incoming).isEmpty) }
    }

    @Test func lateCommandCompletionFinishesTaskOnly() throws {
        let run = try MapperHarness.run("codex-interrupt-command-completes-late")
        let item = "exec-fda0ad1e-b5b3-44f4-be67-4aa454629adf"
        let atTurnEnd = try #require(run.eventsByLine[23])
        let task = try #require(atTurnEnd.compactMap(\.taskStarted).first)
        #expect(task.id == item && task.kind == .command && task.description == "sleep 6")
        #expect(task.toolCallID == item && task.isBackground)
        #expect(task.startedAt.map { ($0.timeIntervalSince1970 * 1000).rounded() } == 1_797_801_377_095)
        #expect(atTurnEnd.compactMap(\.turnFinished).first?.outcome == .interrupted)

        let late = try #require(run.eventsByLine[24])
        #expect(!late.contains { $0.turnStarted || $0.turnFinished != nil })
        #expect(late.compactMap(\.taskFinished).map(\.status) == [.completed])
        #expect(late.compactMap(\.toolResult).map(\.toolCallID) == [item])
        #expect(run.events.filter(\.turnStarted).count == 1)
    }

    @MainActor @Test func lateCommandCompletionFinishesTaskOnlyInALaterTurn() throws {
        let run = try MapperHarness.run("codex-background-process")
        #expect(run.events.filter(\.turnStarted).count == 4)
        #expect(run.events.compactMap(\.turnFinished).count == 4)
        #expect(run.events.compactMap(\.taskStarted).map(\.id) == [
            "exec-4fccdc51-e2ae-441c-b86b-88ca7d12cbd8", "exec-c4b245cd-2629-468d-879c-39ff6c06eaeb",
            "exec-a3e2a116-e02f-42cf-a65f-5e19da4ba23c",
        ])
        #expect(run.events.compactMap(\.taskFinished).map(\.id) == [
            "exec-4fccdc51-e2ae-441c-b86b-88ca7d12cbd8", "exec-c4b245cd-2629-468d-879c-39ff6c06eaeb",
        ])
        #expect(run.events.compactMap(\.taskFinished).map(\.status) == [.completed, .failed])
        #expect(run.events.compactMap(\.taskStarted).allSatisfy { $0.kind == .command && $0.isBackground && $0.canStop })
        #expect(run.events.compactMap(\.taskStarted).first?.description == "sleep 27.31; echo done > bg.txt")

        let model = SessionModel()
        for event in run.events { model.apply(event) }
        #expect(model.turns.count == 4)
        let third = model.items(of: model.turns[2]).map(\.id)
        #expect(!third.contains("tool-exec-c4b245cd-2629-468d-879c-39ff6c06eaeb"))
        #expect(model.tasks.map(\.status) == [.completed, .failed, .running])
    }

    @Test func killedCommandFailsWhenTheMapperIsNotToldOfTheStop() throws {
        let run = try MapperHarness.run("codex-background-terminal-terminate-one")
        let finished = run.events.compactMap(\.taskFinished)
        #expect(finished.map(\.id) == ["exec-7ae5a687-35b0-4c7b-ad93-4471837e9bda",
                                       "exec-323e57a6-c921-4ab6-bb2c-d75609eedffe"])
        #expect(finished.map(\.status) == [.failed, .completed])
        #expect(run.mapper.processID(ofItem: "exec-323e57a6-c921-4ab6-bb2c-d75609eedffe") == "55670")
    }

    @Test func steerEchoMapsToClientID() throws {
        let run = try MapperHarness.run("codex-steer-midturn-queue")
        let ids = run.events.compactMap(\.userMessageID)
        #expect(ids.count == 6)
        let steered = try #require(UUID(uuidString: "01a2953d-7b52-7f53-a1a9-0f4881b244d3"))
        #expect(ids[1] == steered)
        #expect(run.eventsByLine[24]?.filter(\.turnStarted).isEmpty == true)
        // The queued echo's clientId "p6a-queued-1" is not a UUID, so its item id is used.
        #expect(ids.last == UUID(uuidString: "01a2953e-014a-7df3-8cc7-9673f740b783"))

        var lines = try FixtureReplay.load("codex-steer-midturn-queue")
        let sent = UUID()
        lines[23] = Self.replacingClientID(in: lines[23], with: sent.uuidString)
        let synthetic = try MapperHarness.run("", lines: lines)
        #expect(synthetic.eventsByLine[24]?.compactMap(\.userMessageID) == [sent])
    }

    @Test func approvalsMapToToolRequests() throws {
        let command = try MapperHarness.run("codex-approval-command-accept")
        #expect(command.events.compactMap(\.approval) == [ApprovalRequest(
            id: "0", toolCallID: "exec-715c9675-0da3-49e7-ad36-870332d66c21",
            kind: .tool(name: "Command", summary: "touch a1.txt",
                        detail: "May I create the required a1.txt file in the workspace?",
                        sessionRule: "this exact command", switchMode: nil),
            toolKind: .command)])
        #expect(!command.events.contains { if case .approvalWithdrawn = $0 { true } else { false } })

        let file = try MapperHarness.run("codex-approval-file-change-accept-held")
        #expect(file.events.compactMap(\.approval) == [ApprovalRequest(
            id: "0", toolCallID: "exec-84042688-cdd2-45f9-a708-5a68ceaafcea",
            kind: .tool(name: "Edit", summary: "note.txt", detail: nil, sessionRule: "edits to these files",
                        switchMode: nil),
            toolKind: .edit, files: ["/Users/user/Documents/Claude/Shuttle/.superpowers/spikes/runs/"
                + "p6a-approve-patch-accept-hold/note.txt"],
            changes: [ProposedChange(path: "/Users/user/Documents/Claude/Shuttle/.superpowers/spikes/runs/"
                + "p6a-approve-patch-accept-hold/note.txt", effect: .create,
                                     places: [[DiffLine(kind: .added, text: "hello")]])])])

        let permissions = try MapperHarness.run("codex-approval-permissions-request")
        #expect(permissions.events.compactMap(\.approval) == [ApprovalRequest(
            id: "0", toolCallID: "exec-0f4be75c-3640-4f24-b639-bb753db795fa",
            kind: .tool(name: "Permissions", summary: "Network access",
                        detail: "Network access is required for the requested task.", sessionRule: nil,
                        switchMode: nil),
            toolKind: .other)])
    }

    @Test func aFileChangeNamesEveryFileItTouches() throws {
        var mapper = CodexEventMapper(threadID: "t")
        _ = mapper.threadOpened(["cwd": "/tmp/work"])
        _ = mapper.map(.notification(method: "turn/started", params: ["threadId": "t", "turn": ["id": "turn-1"]]))
        _ = mapper.map(.notification(method: "item/started", params: ["threadId": "t", "turnId": "turn-1", "item": [
            "type": "fileChange", "id": "exec-1", "changes": [
                ["path": "/tmp/work/a.md", "kind": ["type": "add"], "diff": "a"],
                ["path": "/tmp/b.md", "kind": ["type": "update", "move_path": "/tmp/work/c.md"], "diff": ""],
            ],
        ]]))
        let events = mapper.map(.serverRequest(id: 3, method: "item/fileChange/requestApproval",
                                               params: ["threadId": "t", "itemId": "exec-1"]))
        let request = try #require(events.compactMap(\.approval).first)
        #expect(request.toolKind == .edit)
        #expect(request.files == ["/tmp/work/a.md", "/tmp/b.md", "/tmp/work/c.md"])
        guard case .tool(_, "a.md, /tmp/b.md", _, _, _) = request.kind else {
            Issue.record("not today's summary: \(request.kind)")
            return
        }
    }

    // MARK: - Permissions without a folder

    private static func askForPermissions(_ permissions: JSONValue, hasNoFolder: Bool = true)
        -> (kind: ApprovalRequest.Kind?, pending: CodexPendingRequest?) {
        var mapper = CodexEventMapper(threadID: "t", hasNoFolder: hasNoFolder)
        let events = mapper.map(.serverRequest(id: 0, method: "item/permissions/requestApproval",
                                               params: ["threadId": "t", "permissions": permissions]))
        return (events.compactMap(\.approval).first?.kind, mapper.pendingRequest("0"))
    }

    private static let read: JSONValue = ["access": "read", "path": ["type": "path", "path": "/tmp/r"]]
    private static let write: JSONValue = ["access": "write", "path": ["type": "path", "path": "/tmp/w"]]
    private static let writeAnywhere: JSONValue = [
        "access": "write", "path": ["type": "special", "value": ["kind": "root"]],
    ]

    @Test func withoutAFolderACardSaysWhatWritingCovers() {
        let network: JSONValue = ["enabled": true]
        let cases: [(asked: JSONValue, summary: String, writes: Bool)] = [
            (["network": network, "fileSystem": ["write": ["/tmp/w"]]], "Network access; Write /tmp/w", true),
            (["fileSystem": ["entries": [Self.writeAnywhere]]], "Write anywhere on this Mac", true),
            (["fileSystem": ["entries": [Self.read, Self.write]]], "Read /tmp/r; Write /tmp/w", true),
            (["future": ["write": true]], "More permissions", true),
            (["fileSystem": ["entries": [
                ["access": "write", "path": ["type": "special", "value": ["kind": "project_roots", "subpath": "docs"]]],
                ["access": "write", "path": ["type": "special", "value": ["kind": "slash_tmp"]]],
                ["access": "write", "path": ["type": "special", "value": ["kind": "new_kind"]]],
            ]]], "Write in the session’s folders, under docs; Write in temporary folders; "
                + "Write a place Shuttle doesn’t know", true),
            (["network": network, "fileSystem": nil], "Network access", false),
            (["fileSystem": ["read": ["/tmp/r"], "write": [], "entries": [Self.read], "globScanMaxDepth": 3]],
             "Read /tmp/r; Read /tmp/r", false),
        ]
        for (asked, summary, writes) in cases {
            let result = Self.askForPermissions(asked)
            #expect(result.pending == .permissions(rpcID: 0, requested: asked))
            #expect(result.kind == .tool(name: "Permissions", summary: summary,
                                         detail: writes ? CodexEventMapper.writingCoverage : nil, sessionRule: nil,
                                         switchMode: nil))
            #expect(Self.askForPermissions(asked, hasNoFolder: false).kind == .tool(
                name: "Permissions", summary: summary, detail: nil, sessionRule: nil, switchMode: nil))
        }
    }

    @Test func pendingRequestsCarryWhatTheReplyNeeds() throws {
        let incoming = try MapperHarness.incoming("codex-approval-permissions-request", line: 21)
        var mapper = CodexEventMapper(threadID: "01a29544-ad9a-7730-8cb4-7a1b12ae086d")
        _ = mapper.map(incoming)
        guard case .permissions(let rpcID, let requested) = mapper.pendingRequest("0") else {
            Issue.record("no pending permissions request")
            return
        }
        #expect(rpcID == 0)
        #expect(requested["network"]?["enabled"] == true)
        #expect(mapper.noteAnswered(requestID: "0") != nil)
        #expect(mapper.pendingRequest("0") == nil)
        #expect(mapper.map(.notification(method: "serverRequest/resolved", params: [
            "threadId": "01a29544-ad9a-7730-8cb4-7a1b12ae086d", "requestId": 0,
        ])).isEmpty)
    }

    @Test func resolvedWithdraws() throws {
        let run = try MapperHarness.run("codex-interrupt-while-approval-pending")
        #expect(run.events.compactMap(\.approval).map(\.id) == ["0"])
        #expect(run.eventsByLine[27] == [.approvalWithdrawn(id: "0")])
        let declined = try #require(run.events.compactMap(\.toolResult).first)
        #expect(declined.refusedBy == .unknown && declined.isError)
    }

    @Test func planItemBecomesPlanCard() throws {
        let run = try MapperHarness.run("codex-plan-mode-answer-then-plan-item")
        let item = "01a29546-c9e5-7f82-b311-ebd46851c6bb"
        let plan = try #require(run.events.compactMap(\.approval).first { $0.id == "plan:" + item })
        let text = try #require(run.eventsByLine[161]?.compactMap(\.toolCall).first?.input)
        #expect(text.hasPrefix("# Add a Greeting Script\n\n## Summary"))
        #expect(plan == ApprovalRequest(id: "plan:" + item, toolCallID: item, kind: .plan(
            text: text, approvals: [ModeSwitch(title: "Yes, implement this plan", modeID: "read-only")])))
        #expect(run.eventsByLine[161]?.compactMap(\.toolCall).first?.kind == .plan)
        #expect(run.mapper.pendingRequest("plan:" + item) == .plan(text: text))
    }

    @Test func asyncQuestionsBecomeQuestionCard() throws {
        let run = try MapperHarness.run("codex-plan-mode-answer-then-plan-item")
        let item = "call_f20102a9faef4f69bda04f035e2fd014"
        let card = try #require(run.events.compactMap(\.approval).first { $0.id == item })
        #expect(card == ApprovalRequest(id: item, toolCallID: item, kind: .questions([
            AgentQuestion(question: "Greeting word", header: nil,
                          options: ["Hello", "Hi", "Howdy"].map { .init(label: $0, detail: nil) },
                          allowsMultiple: false),
            AgentQuestion(question: "Comment language", header: nil,
                          options: ["English", "Spanish", "French"].map { .init(label: $0, detail: nil) },
                          allowsMultiple: false),
        ])))
        #expect(!run.events.compactMap(\.assistantText).contains { $0.id == item })
        #expect(run.events.compactMap(\.toolCall).first { $0.id == item }?.kind == .question)
    }

    @Test func settingsUpdatesReportModelEffortFastMode() throws {
        let turns = try MapperHarness.run("codex-turns-settings-per-turn")
        #expect(Settings.models(turns.events) == ["gpt-6-luna", "gpt-5.6-luna", "gpt-6-luna"])
        #expect(Settings.efforts(turns.events) == ["medium", "low", "medium", "low"])
        #expect(Settings.modes(turns.events) == ["workspace", "read-only"])
        #expect(Settings.fast(turns.events) == [false])

        let misc = try MapperHarness.run("codex-image-extra-folders-fast-tier")
        #expect(Settings.fast(misc.events) == [false, true, false])
        let extra = URL(fileURLWithPath: "/Users/user/Documents/Claude/Shuttle/.superpowers/spikes/runs/p6a-misc-extra-b")
        #expect(Settings.folders(misc.events) == [[], [extra]])
        #expect(misc.mapper.settings?["model"] == "gpt-6-luna")
    }

    @Test func threadOpenedStartsTheSession() throws {
        let response = try MapperHarness.result("codex-turns-settings-per-turn", line: 6)
        var mapper = CodexEventMapper(threadID: "01a2953a-3456-77b1-a5fd-ff7b2d385903")
        let events = mapper.threadOpened(response)
        #expect(events.first == .sessionStarted(id: "01a2953a-3456-77b1-a5fd-ff7b2d385903", model: "gpt-6-luna"))
        #expect(events.contains(.permissionModeChanged("workspace")))
        #expect(events.contains(.extraFoldersChanged([])))
    }

    @Test func resumeReplayIsTheFirstTurnsBaseline() throws {
        let run = try MapperHarness.run("codex-resume-omitted-defaults")
        #expect(run.events.compactMap(\.contextUsage).first == ContextUsage(usedTokens: 14980, windowTokens: 258_400))
        let usage = try #require(run.events.compactMap(\.turnFinished).first)
        #expect(usage.inputTokens == (29976 - 14975) - (26492 - 11520))
        #expect(usage.cacheReadTokens == 26492 - 11520)
        #expect(usage.outputTokens == 5)
    }

    @Test func resumeAnswerReportsTheThreadsOwnSettings() throws {
        let run = try MapperHarness.run("codex-resume-settings-persisted")
        #expect(Settings.modes(run.events) == ["read-only"])
        #expect(Settings.efforts(run.events) == ["low"])
        #expect(run.mapper.settings?["collaborationMode"]?["mode"] == "default")
    }

    @Test func customModeIsReportedAsIs() throws {
        let response = try MapperHarness.result("codex-permission-profiles-and-modes", line: 17)
        var mapper = CodexEventMapper(threadID: "01a29538-6a1d-76c1-9ea4-ea12af1396f4")
        #expect(mapper.threadOpened(response).contains(.permissionModeChanged("custom:workspaceWrite:never")))
    }

    @Test func emptyReasoningIsSkipped() throws {
        let run = try MapperHarness.run("codex-turn-command-edit-plan")
        #expect(!run.events.contains { if case .thinking = $0 { true } else { false } })

        var mapper = CodexEventMapper(threadID: "t")
        _ = mapper.map(.notification(method: "turn/started", params: ["threadId": "t", "turn": ["id": "u"]]))
        let events = mapper.map(.notification(method: "item/completed", params: [
            "threadId": "t", "turnId": "u",
            "item": ["type": "reasoning", "id": "rs", "summary": ["Weighing options"], "content": [],
                     "startedAtMs": 1000, "completedAtMs": 1600],
        ]))
        #expect(events == [.thinking(id: "rs", text: "Weighing options", durationMs: 600)])
    }

    @Test func failedTurnCarriesMessage() throws {
        let run = try MapperHarness.run("codex-interrupt-command-and-text-errors")
        let outcomes = run.events.compactMap(\.turnFinished).map(\.outcome)
        #expect(outcomes.last == .failed(message: "The 'no-such-model-p6a' model is not supported when using Codex "
            + "with a ChatGPT account."))
        #expect(outcomes.prefix(2) == [.interrupted, .interrupted])
        #expect(!run.events.contains { if case .failure = $0 { true } else { false } })
    }

    @Test func compactionAndReviewRows() throws {
        let compact = try MapperHarness.run("", threadID: "01a2953e-d9d3-77a3-95db-6c5adbbea3a2",
                                            lines: Self.withOpenedThread("codex-compact",
                                                                         id: "01a2953e-d9d3-77a3-95db-6c5adbbea3a2"))
        #expect(compact.events.contains(.compacted))
        #expect(compact.events.filter(\.turnStarted).count == 1)
    }

    /// The review's `turn/started` names its inner turn; the items and `turn/completed` carry the root turn's id.
    @Test func reviewTurnShowsItsRowsAndFinishes() throws {
        let thread = "01a2953e-d9d3-77a3-95db-6c5adbbea3a2"
        let run = try MapperHarness.run("", threadID: thread, lines: Self.withOpenedThread("codex-review", id: thread))
        #expect(run.events.filter(\.turnStarted).count == 1)
        #expect(run.events.compactMap(\.turnFinished).count == 1)
        #expect(run.mapper.openTurnID == nil)
        let outputs = run.events.compactMap { if case .commandOutput(_, let text) = $0 { text } else { nil } }
        #expect(outputs.first == "Reviewing current changes")
        #expect(run.events.compactMap(\.toolCall).count == 1)
    }

    /// The capture's review text comes as `exitedReviewMode` and again as the last message.
    @Test func reviewFindingsShowOnce() throws {
        let thread = "01a2953e-d9d3-77a3-95db-6c5adbbea3a2"
        let lines = Self.withOpenedThread("codex-review", id: thread)
        let run = try MapperHarness.run("", threadID: thread, lines: lines)
        #expect(Self.findings(in: run.events).count == 1)
        #expect(run.events.compactMap(\.assistantText).count == 1)

        let turns = try #require(try MapperHarness.result("codex-fork", line: 11)["data"]?.arrayValue)
        let history = CodexEventMapper.historyEntries(turns: turns).compactMap {
            if case .event(let event) = $0 { event } else { nil }
        }
        #expect(Self.findings(in: history).count == 1)

        let withoutMessage = lines.filter { $0.params["item"]?["type"] != "agentMessage" }
        let alone = try MapperHarness.run("", threadID: thread, lines: withoutMessage).events
        #expect(Self.findings(in: alone).count == 1)
        let shown = try #require(alone.firstIndex { !Self.findings(in: [$0]).isEmpty })
        #expect(shown < (alone.firstIndex { $0.turnFinished != nil } ?? 0))
    }

    @Test func reviewFindingsOutliveACutOffTurn() {
        let mine: [String: JSONValue] = ["threadId": "mine"]
        func reviewing() -> CodexEventMapper {
            var mapper = CodexEventMapper(threadID: "mine")
            _ = mapper.map(.notification(method: "turn/started", params: .object(mine.merging(["turn": ["id": "t1"]]) { $1 })))
            let held = mapper.map(.notification(method: "item/completed", params: .object(mine.merging([
                "turnId": "t1", "item": ["type": "exitedReviewMode", "id": "r", "review": "Findings"],
            ]) { $1 })))
            #expect(held.isEmpty)
            return mapper
        }
        let findings = EngineEvent.commandOutput(id: "r", text: "Findings")
        var ended = reviewing()
        #expect(ended.map(.ended(exitCode: 1, stderrTail: "boom"))
            == [findings, .failure(message: "boom"), .ended(exitCode: 1)])
        var next = reviewing()
        #expect(next.map(.notification(method: "turn/started", params: .object(mine.merging(["turn": ["id": "t2"]]) { $1 })))
            == [findings, .turnStarted(.user)])
    }

    private static func findings(in events: [EngineEvent]) -> [String] {
        events.compactMap { event in
            switch event {
            case .assistantText(_, let text), .commandOutput(_, let text): text
            default: nil
            }
        }.filter { $0.hasPrefix("The change replaces the addition") }
    }

    @Test func rateLimitsBecomePlanUsage() throws {
        let run = try MapperHarness.run("codex-subagent")
        let usage = run.events.compactMap { if case .planUsage(let usage) = $0 { usage } else { nil } }
        #expect(!usage.isEmpty)
        #expect(usage.first?.planName == "Plus")
    }

    @Test func requestKeyIsAnIntegerString() {
        #expect(CodexEventMapper.requestKey(0) == "0")
        #expect(CodexEventMapper.requestKey(12) == "12")
        #expect(CodexEventMapper.requestKey("abc") == "abc")
    }

    // MARK: - Helpers

    static func replacingClientID(in line: FixtureLine, with clientID: String) -> FixtureLine {
        guard case .object(var message) = line.message, case .object(var params)? = message["params"],
              case .object(var item)? = params["item"] else { return line }
        item["clientId"] = .string(clientID)
        params["item"] = .object(item)
        message["params"] = .object(params)
        return FixtureLine(direction: line.direction, milliseconds: line.milliseconds, message: .object(message))
    }

    /// The capture starts after its thread opened; a synthetic `thread/start` answer is put in front.
    static func withOpenedThread(_ name: String, id: String) -> [FixtureLine] {
        let start = FixtureLine(direction: .client, milliseconds: 0,
                                message: ["id": 900, "method": "thread/start", "params": [:]])
        let answer = FixtureLine(direction: .server, milliseconds: 0, message: [
            "id": 900, "result": ["thread": ["id": .string(id)], "model": "gpt-6-luna"],
        ])
        return [start, answer] + ((try? FixtureReplay.load(name)) ?? [])
    }
}

/// Item-level rows, compared between a live run and history.
enum Rows: Equatable {
    case user(UUID)
    case assistant(String, String)
    case call(ToolCall)
    case result(ToolResult)

    static func of(_ events: [EngineEvent]) -> [Rows] {
        var rows: [Rows] = []
        var assistantIndex: [String: Int] = [:]
        for event in events {
            switch event {
            case .userMessage(let id, _): rows.append(.user(id))
            case .assistantText(let id, let text):
                if let index = assistantIndex[id] { rows[index] = .assistant(id, text) } else {
                    assistantIndex[id] = rows.count
                    rows.append(.assistant(id, text))
                }
            case .toolCall(let call): rows.append(.call(call))
            case .toolResult(let result): rows.append(.result(result))
            default: break
            }
        }
        return rows
    }
}

enum Settings {
    static func models(_ events: [EngineEvent]) -> [String] {
        events.compactMap { if case .modelChanged(let value) = $0 { value } else { nil } }.collapsed
    }

    static func efforts(_ events: [EngineEvent]) -> [String] {
        events.compactMap { if case .effortChanged(let value) = $0 { value } else { nil } }.collapsed
    }

    static func modes(_ events: [EngineEvent]) -> [String] {
        events.compactMap { if case .permissionModeChanged(let value) = $0 { value } else { nil } }.collapsed
    }

    static func fast(_ events: [EngineEvent]) -> [Bool] {
        events.compactMap { if case .fastModeChanged(let isOn, _) = $0 { isOn } else { nil } }.collapsed
    }

    static func folders(_ events: [EngineEvent]) -> [[URL]] {
        events.compactMap { if case .extraFoldersChanged(let value) = $0 { value } else { nil } }.collapsed
    }
}

@MainActor @Suite struct CodexHistoryModelTests {
    @Test func whatASearchFindsIsAnItemOfTheThread() throws {
        let recorded = try #require(MapperHarness.result("codex-thread-read", line: 12)["data"]?.arrayValue)
        let made: JSONValue = ["id": "p", "status": "completed", "durationMs": 5, "items": [
            ["id": "01a29547-0000-7000-8000-0000000000a1", "type": "userMessage", "content": [["type": "text", "text": "Plan it"]]],
            ["id": "p1", "type": "plan", "text": "1. Read the code"],
        ]]
        let entries = CodexEventMapper.historyEntries(turns: recorded + [made])
        let passages = SearchPassage.all(in: entries)
        let model = SessionModel()
        model.loadHistory(entries)
        #expect(Set(passages.map(\.itemID)).isSubset(of: model.items.map(\.id)))
        #expect(passages.contains { $0.speaker == .user && $0.text == "Plan it" })
        #expect(passages.contains { $0.speaker == .agent && $0.text == "1. Read the code" })
        #expect(passages.count > 4)
    }

    @Test func failedTurnInHistoryLeavesNoError() {
        let turns: [JSONValue] = [
            ["id": "a", "status": "failed", "durationMs": 5, "error": ["message": "model not found"], "items": []],
            ["id": "b", "status": "completed", "durationMs": 5, "items": []],
        ]
        let model = SessionModel()
        model.loadHistory(CodexEventMapper.historyEntries(turns: turns))
        #expect(model.lastError == nil)
        #expect(model.turns.count == 2)
    }
}
