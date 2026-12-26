import ShuttleCore
import Testing
@testable import CodexEngine

/// See docs/notes/implementation-notes.md#git-in-the-work-line
@Suite struct CodexGitTests {
    private static func actions(_ command: String, output: JSONValue = "", exitCode: JSONValue = 0,
                                status: JSONValue = "completed", isStopped: Bool = false) -> [GitAction] {
        CodexItems.results([
            "type": "commandExecution", "id": "c1", "command": .string(command), "status": status,
            "aggregatedOutput": output, "exitCode": exitCode,
        ], isStopped: isStopped).flatMap(\.gitActions)
    }

    @Test func aCommitAndPushAreReported() {
        #expect(Self.actions("/bin/zsh -lc \"git commit -m 'It works' && git push origin main\"",
                             output: "[main 3bc99e8] It works\nTo ../gr\n   3bc99e8..1084c55  main -> main\n")
            == [.committed, .pushed(to: "main")])
        #expect(Self.actions("/bin/zsh -lc 'git push -q origin main'") == [.pushed(to: "main")])
    }

    private static let started: JSONValue = [
        "type": "subAgentActivity", "id": "c1", "kind": "started", "agentThreadId": "kid", "agentPath": "/root/worker",
    ]

    private static func commit(_ id: JSONValue) -> JSONValue {
        ["type": "commandExecution", "id": id, "command": "/bin/zsh -lc 'git commit -q -m x'", "status": "completed",
         "aggregatedOutput": "", "exitCode": 0]
    }

    @Test func aSubagentsCommitIsReportedUnderItsRow() {
        var mapper = CodexEventMapper(threadID: "parent")
        _ = mapper.map(.notification(method: "turn/started", params: ["threadId": "parent", "turn": ["id": "t1"]]))
        _ = mapper.map(.notification(method: "item/completed", params: [
            "threadId": "parent", "turnId": "t1", "item": Self.started,
        ]))
        func events(_ method: String) -> [EngineEvent] {
            mapper.map(.notification(method: method, params: [
                "threadId": "kid", "turnId": "kt", "emittedAtMs": 1000, "item": Self.commit("k1"),
            ])).filter { if case .gitActions = $0 { true } else { false } }
        }
        #expect(events("item/started") == [])
        #expect(events("item/completed") == [.gitActions(toolCallID: "c1", [.committed])])
    }

    @Test func aSavedThreadReportsItsSubagents() async throws {
        let transport = ScriptedTransport { method, params in
            guard method == "thread/turns/list" else { return ["result": [:]] }
            let isChild = params["threadId"] == "kid"
            let items: JSONValue = isChild ? [Self.commit("k1")]
                : [Self.started, ["type": "subAgentActivity", "id": "c2", "kind": "started", "agentThreadId": "gone"]]
            return params["threadId"] == "gone" ? ["error": ["code": -32600, "message": "no such thread"]]
                : ["result": ["data": [["id": "t", "status": "completed", "items": items]]]]
        }
        let entries = try await CodexEngineTests.engine(transport).history(of: "parent", in: CodexEngineTests.folder)
        let found = entries.filter { if case .event(.gitActions) = $0 { true } else { false } }
        #expect(found == [.event(.gitActions(toolCallID: "c1", [.committed]))])
    }

    @Test func aFailedDeclinedOrStoppedCommandReportsNone() {
        let push = "/bin/zsh -lc 'git push -q origin main'"
        #expect(Self.actions(push, output: "fatal: no remote", exitCode: 128, status: "failed") == [])
        #expect(Self.actions(push, output: .null, exitCode: .null, status: "declined") == [])
        #expect(Self.actions(push, output: .null, exitCode: .null, isStopped: true) == [])
    }
}
