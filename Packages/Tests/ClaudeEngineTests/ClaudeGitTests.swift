import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

/// See docs/notes/implementation-notes.md#git-in-the-work-line
@Suite struct ClaudeGitTests {
    private static let call = #"{"type":"assistant","uuid":"a1","timestamp":"2026-12-26T13:00:00.000Z","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"git commit -q -m x && git push -q origin main"}}]}}"#

    private static func result(_ content: String, isError: Bool = false, saved: Bool = false,
                               details: String = "{}") -> String {
        #"{"type":"user","uuid":"u2","timestamp":"2026-12-26T13:00:01.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","is_error":\#(isError),"content":"\#(content)"}]},"\#(saved ? "toolUseResult" : "tool_use_result")":\#(details)}"#
    }

    private static func live(_ result: String) -> [GitAction]? {
        var mapper = ClaudeEventMapper()
        return actions([call, result].flatMap { mapper.map(line: Data($0.utf8)) })
    }

    private static func actions(_ events: [EngineEvent]) -> [GitAction]? {
        events.compactMap { if case .toolResult(let result) = $0 { result.gitActions } else { nil } }.first
    }

    @Test func aCommandsCommitAndPushAreReported() {
        #expect(Self.live(Self.result("(Bash completed with no output)")) == [.committed, .pushed(to: "main")])
    }

    @Test func aFailedCommandReportsNone() {
        #expect(Self.live(Self.result("Exit code 1\\nnothing to commit, working tree clean", isError: true)) == [])
    }

    @Test func aCommandStillRunningReportsNone() {
        #expect(Self.live(Self.result("Command running in background with ID: b5flak5mn.",
                                      details: #"{"backgroundTaskId":"b5flak5mn"}"#)) == [])
    }

    // MARK: - Subagents

    private static func use(_ id: String, _ name: String, _ input: String, parent: String? = nil,
                            uuid: String = UUID().uuidString.lowercased()) -> String {
        let parent = parent.map { "\"\($0)\"" } ?? "null"
        return #"{"type":"assistant","uuid":"\#(uuid)","timestamp":"2026-12-26T13:00:00.000Z","cwd":"/tmp/git-project","parent_tool_use_id":\#(parent),"message":{"id":"m-\#(id)","role":"assistant","content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]}}"#
    }

    private static func done(_ id: String, _ content: String, parent: String? = nil) -> String {
        let parent = parent.map { "\"\($0)\"" } ?? "null"
        return #"{"type":"user","uuid":"\#(UUID().uuidString.lowercased())","timestamp":"2026-12-26T13:00:01.000Z","cwd":"/tmp/git-project","parent_tool_use_id":\#(parent),"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","is_error":false,"content":"\#(content)"}]}}"#
    }

    private static let agent = use("agent", "Agent", #"{"prompt":"Commit it"}"#)
    private static let commit = #"{"command":"git commit -q -m x"}"#
    private static let push = #"{"command":"git push origin main"}"#
    private static let pushed = "To ../gr\\n   3bc99e8..1084c55  main -> main"

    private struct Found: Equatable {
        let call: String
        let actions: [GitAction]
    }

    private static func found(_ events: [EngineEvent]) -> [Found] {
        events.compactMap { if case .gitActions(let id, let actions) = $0 { Found(call: id, actions: actions) } else { nil } }
    }

    @Test func aSubagentsCommitIsReportedUnderItsCall() {
        var mapper = ClaudeEventMapper()
        let events = [Self.agent, Self.use("s1", "Bash", Self.commit, parent: "agent"), Self.done("s1", "", parent: "agent"),
                      Self.use("s2", "Bash", #"{"command":"ls"}"#, parent: "agent"), Self.done("s2", "a", parent: "agent"),
                      Self.done("agent", "done")].flatMap { mapper.map(line: Data($0.utf8)) }
        #expect(Self.found(events) == [Found(call: "agent", actions: [.committed])])
    }

    @Test func aSubagentsOwnSubagentCountsForTheFirst() {
        var mapper = ClaudeEventMapper()
        let events = [Self.agent, Self.use("inner", "Agent", "{}", parent: "agent"),
                      Self.use("s1", "Bash", Self.push, parent: "inner"), Self.done("s1", Self.pushed, parent: "inner")]
            .flatMap { mapper.map(line: Data($0.utf8)) }
        #expect(Self.found(events) == [Found(call: "agent", actions: [.pushed(to: "main")])])
    }

    @Test func aSubagentThatOutlivesTheTurnOpensNone() {
        var mapper = ClaudeEventMapper()
        _ = [Self.agent, Self.done("agent", "launched"), #"{"type":"result","subtype":"success","is_error":false}"#]
            .flatMap { mapper.map(line: Data($0.utf8)) }
        let events = [Self.use("s1", "Bash", Self.commit, parent: "agent"), Self.done("s1", "", parent: "agent")]
            .flatMap { mapper.map(line: Data($0.utf8)) }
        #expect(events == [.gitActions(toolCallID: "agent", [.committed])])
    }

    @Test func aSavedSessionReportsItsSubagents() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = "11111111-2222-4333-8444-555555555555"
        let project = root.appendingPathComponent("-tmp-git-project", isDirectory: true)
        let subagents = project.appendingPathComponent(id + "/subagents", isDirectory: true)
        try FileManager.default.createDirectory(at: subagents, withIntermediateDirectories: true)
        func write(_ name: String, _ lines: [String]) throws {
            try Data(lines.joined(separator: "\n").utf8).write(to: subagents.appendingPathComponent(name))
        }
        let user = #"{"type":"user","uuid":"u1","timestamp":"2026-12-26T12:59:59.000Z","cwd":"/tmp/git-project","message":{"role":"user","content":"Commit it"}}"#
        try Data([user, Self.agent, Self.done("agent", "done")].joined(separator: "\n").utf8)
            .write(to: project.appendingPathComponent(id + ".jsonl"))
        try write("agent-a1.meta.json", [#"{"agentType":"general-purpose","toolUseId":"agent","spawnDepth":1}"#])
        try write("agent-a1.jsonl", [Self.use("s1", "Bash", Self.commit), Self.done("s1", ""), Self.use("inner", "Agent", "{}")])
        try write("agent-a2.meta.json", [#"{"agentType":"general-purpose","toolUseId":"inner","spawnDepth":2}"#])
        try write("agent-a2.jsonl", [Self.use("s2", "Bash", Self.push), Self.done("s2", Self.pushed)])
        try write("agent-a3.meta.json", ["{}"])
        try write("agent-a4.jsonl", ["not json"])

        let engine = ClaudeEngine(projectsRoot: root, tasksRoot: root.appendingPathComponent("no-tasks"),
                                  desktopSessionsRoot: root.appendingPathComponent("no-desktop"), trash: { _ in })
        let entries = try await engine.history(of: id, in: URL(fileURLWithPath: "/tmp/git-project"))
        let events = entries.compactMap { if case .event(let event) = $0 { event } else { nil } }
        #expect(Self.found(events).flatMap(\.actions) == [.committed, .pushed(to: "main")])
        #expect(Set(Self.found(events).map(\.call)) == ["agent"])
    }

    @Test func aSavedSessionReportsTheSame() {
        let user = #"{"type":"user","uuid":"u1","timestamp":"2026-12-26T12:59:59.000Z","message":{"role":"user","content":"Commit it"}}"#
        let lines = [user, Self.call, Self.result("(Bash completed with no output)", saved: true)]
        let entries = ClaudeHistoryReader.entries(from: Data(lines.joined(separator: "\n").utf8))
        let events = entries.compactMap { if case .event(let event) = $0 { event } else { nil } }
        #expect(Self.actions(events) == [.committed, .pushed(to: "main")])
    }
}
