// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Tests/ClarcChatKitTests/TurnWorkSummaryTests.swift, Apache License 2.0. Changed: counts by ToolKind and FileChange, Shuttle headline.

import Foundation
import ShuttleCore
import Testing
@testable import ShuttleUI

@MainActor
struct WorkSummaryTests {
    private static func change(_ path: String, added: Int, removed: Int) -> FileChange {
        let lines = Array(repeating: DiffLine(kind: .removed, text: "old"), count: removed)
            + Array(repeating: DiffLine(kind: .added, text: "new"), count: added)
        return FileChange(path: path, isNewFile: false, hunks: [
            DiffHunk(oldStart: 1, oldLines: removed, newStart: 1, newLines: added, lines: lines),
        ])
    }

    private static func tool(_ id: String, _ kind: ToolKind, path: String? = nil, change: FileChange? = nil,
                             isError: Bool = false, denied: Bool = false) -> ThreadItem {
        .tool(call: ToolCall(id: id, name: "Tool", kind: kind, summary: id, filePath: path),
              result: ToolResult(toolCallID: id, isError: isError, refusedBy: denied ? .user : nil, fileChange: change))
    }

    @Test func headlineReadsLikeTheSpec() {
        let summary = WorkSummary(
            durationMs: 252_000,
            edited: [Self.change("/a", added: 200, removed: 30), Self.change("/b", added: 10, removed: 8),
                     Self.change("/c", added: 4, removed: 0)],
            reads: 0, commands: 6, searches: 0, fetches: 0, subagents: 2, other: 0, failures: 0)
        #expect(summary.headline == "Worked 4m 12s · Edited 3 files +214 \u{2212}38 · 6 commands · 2 subagents")
    }

    @Test func headlineSingularsAndPlurals() {
        let one = WorkSummary(durationMs: nil, edited: [Self.change("/a", added: 3, removed: 1)], reads: 1,
                              commands: 1, searches: 1, fetches: 1, subagents: 1, other: 1, failures: 0)
        #expect(one.headline
            == "Edited 1 file +3 \u{2212}1 · Read 1 file · 1 command · 1 search · 1 fetch · 1 subagent · 1 other tool")
        let two = WorkSummary(durationMs: nil, edited: [], reads: 2, commands: 2, searches: 2, fetches: 2,
                              subagents: 2, other: 2, failures: 0)
        #expect(two.headline
            == "Read 2 files · 2 commands · 2 searches · 2 fetches · 2 subagents · 2 other tools")
        #expect(WorkSummary(items: [], durationMs: nil).headline == "")
    }

    @Test func countsByKindAndDistinctPaths() {
        let a1 = Self.change("/p/a.swift", added: 3, removed: 1)
        let a2 = Self.change("/p/a.swift", added: 1, removed: 0)
        let b = Self.change("/p/b.swift", added: 2, removed: 2)
        let summary = WorkSummary(items: [
            .thinking(id: "t", text: "Planning", durationMs: nil),
            .assistant(id: "m", text: "Looking"),
            Self.tool("r1", .read, path: "/p/a.swift"),
            Self.tool("r2", .read, path: "/p/a.swift"),
            Self.tool("r3", .read, path: "/p/b.swift"),
            Self.tool("r4", .read),
            Self.tool("e1", .edit, path: "/p/a.swift", change: a1),
            Self.tool("e2", .edit, path: "/p/a.swift", change: a2),
            Self.tool("e3", .edit, path: "/p/b.swift", change: b),
            Self.tool("c1", .command),
            Self.tool("c2", .command, isError: true),
            Self.tool("s1", .search),
            Self.tool("f1", .fetch),
            Self.tool("a1", .subagent),
            Self.tool("o1", .other, denied: true),
            Self.tool("q1", .question),
            Self.tool("p1", .plan),
        ], durationMs: 38_000)
        #expect(summary.durationMs == 38_000)
        #expect(summary.edited.map(\.path) == ["/p/a.swift", "/p/b.swift"])
        #expect(summary.reads == 3)
        #expect(summary.commands == 2)
        #expect(summary.searches == 1)
        #expect(summary.fetches == 1)
        #expect(summary.subagents == 1)
        #expect(summary.other == 1)
        #expect(summary.failures == 2)
        #expect(summary.headline == "Worked 38s · Edited 2 files +6 \u{2212}3 · Read 3 files · 2 commands · 1 search"
            + " · 1 fetch · 1 subagent · 1 other tool")
    }

    private static func git(_ actions: GitAction...) -> ThreadItem {
        .tool(call: ToolCall(id: "g", name: "Bash", kind: .command, summary: "git"),
              result: ToolResult(toolCallID: "g", isError: false, gitActions: actions))
    }

    private static func headline(_ items: ThreadItem...) -> String { WorkSummary(items: items, durationMs: nil).headline }

    @Test func gitActionsEndTheHeadline() {
        #expect(Self.headline(Self.git(.committed)) == "1 command · Committed")
        #expect(Self.headline(Self.git(.merged("side"), .committed), Self.git(.committed, .pushed(to: "main")))
            == "2 commands · 2 commits · Merged side · Pushed to main")
        #expect(Self.headline(Self.git(.merged(nil), .pushed(to: nil))) == "1 command · Merged · Pushed")
    }

    @Test func aSubagentsGitActionsCount() {
        var call = ToolCall(id: "a", name: "Agent", kind: .subagent, summary: "x")
        call.subagentGitActions = [.committed, .pushed(to: "main")]
        #expect(Self.headline(Self.git(.committed), .tool(call: call, result: nil))
            == "1 command · 1 subagent · 2 commits · Pushed to main")
    }

    @Test func aRowSaysWhatItsCommandOrSubagentDid() {
        var agent = ToolCall(id: "a", name: "Agent", kind: .subagent, summary: "x")
        #expect(ToolRowView.outcome(of: agent, result: nil) == nil)
        agent.subagentGitActions = [.committed]
        #expect(ToolRowView.outcome(of: agent, result: ToolResult(toolCallID: "a", isError: true)) == "Committed")
        let command = ToolCall(id: "c", name: "Bash", kind: .command, summary: "git")
        let result = ToolResult(toolCallID: "c", isError: true, gitActions: [.committed, .pushed(to: "main")])
        #expect(ToolRowView.outcome(of: command, result: result) == "Committed · Pushed to main")
    }

    @Test func theAgentsTitleLeadsTheHeadline() {
        func call(_ id: String, title: String?) -> ThreadItem {
            var call = ToolCall(id: id, name: "screen.look", kind: .other, summary: "look")
            call.workTitle = title
            return .tool(call: call, result: ToolResult(toolCallID: id, isError: false))
        }
        let items = [call("a", title: nil), call("b", title: "Reached Amazon’s check")]
        #expect(WorkSummary(items: items, durationMs: 42_000).headline
            == "Reached Amazon’s check · Worked 42s · 2 other tools")
        guard case .tool(let last, let result) = items[1] else { return }
        #expect(ToolRowView.outcome(of: last, result: result) == "Reached Amazon’s check")
    }

    @Test func eachBranchIsNamedOnce() {
        #expect(Self.headline(Self.git(.pushed(to: "main"), .pushed(to: nil), .pushed(to: "main"), .pushed(to: "dev")))
            == "1 command · Pushed to main, dev")
        #expect(Self.headline(Self.git(.merged("a"), .merged("b"))) == "1 command · Merged a, b")
    }

    @Test func failedEditIsNotCounted() {
        let change = Self.change("/a/X.swift", added: 1, removed: 1)
        let summary = WorkSummary(items: [Self.tool("e1", .edit, path: "/a/X.swift", isError: true),
                                          Self.tool("e2", .edit, path: "/a/X.swift", change: change)],
                                  durationMs: nil)
        #expect(summary.edited == [change])
        #expect(summary.failures == 1)
        #expect(summary.headline == "Edited 1 file +1 \u{2212}1")
    }

    @Test func checklistCallsAreNotCounted() {
        let summary = WorkSummary(items: [
            Self.tool("k1", .checklist),
            Self.tool("k2", .checklist, isError: true),
            Self.tool("k3", .checklist, denied: true),
            Self.tool("c1", .command),
        ], durationMs: nil)
        #expect(summary.commands == 1)
        #expect(summary.other == 0)
        #expect(summary.failures == 0)
        #expect(summary.headline == "1 command")
    }

    @Test func durations() {
        #expect(DurationText.format(milliseconds: 38_000) == "38s")
        #expect(DurationText.format(milliseconds: 252_000) == "4m 12s")
        #expect(DurationText.format(milliseconds: 3_720_000) == "1h 2m")
        #expect(DurationText.format(milliseconds: 400) == "<1s")
        #expect(DurationText.format(milliseconds: 1_000) == "1s")
        #expect(DurationText.format(milliseconds: 59_999) == "59s")
        #expect(DurationText.format(milliseconds: 60_000) == "1m 0s")
        #expect(DurationText.format(milliseconds: 3_600_000) == "1h 0m")
    }
}
