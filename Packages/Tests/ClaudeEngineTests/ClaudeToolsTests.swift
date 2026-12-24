import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@Suite struct ClaudeToolsTests {
    private static let runFolder = "/Users/me/Documents/Claude/Shuttle/.superpowers/spikes/runs/p3-rewind-bash-edit/"

    private static func results(_ fixture: String) throws -> [ToolResult] {
        var mapper = ClaudeEventMapper()
        var events = mapper.userMessageSent(id: UUID().uuidString.lowercased())
        for line in try FixtureLine.lines(fixture) { events += mapper.map(line: line) }
        return events.compactMap { if case let .toolResult(result) = $0 { result } else { nil } }
    }

    private static func map(_ lines: [String]) -> [EngineEvent] {
        var mapper = ClaudeEventMapper()
        var events = mapper.userMessageSent(id: UUID().uuidString.lowercased())
        for line in lines { events += mapper.map(line: Data(line.utf8)) }
        return events
    }

    private static func json(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    private static func toolUse(_ id: String, _ name: String, input: String) -> String {
        #"{"type":"assistant","message":{"id":"m-\#(id)","content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]}}"#
    }

    // MARK: - File changes

    @Test func editResultFromFixture() throws {
        let result = try #require(try Self.results("claude-rewind-files-bash-edit")
            .first { $0.toolCallID == "toolu_01Lgu9ZSZGSVXzhvbhKfYVqu" })
        let change = try #require(result.fileChange)
        #expect(change.path == Self.runFolder + "notes.txt")
        #expect(!change.isNewFile)
        #expect(change.added == 1)
        #expect(change.removed == 1)
        #expect(change.hunks.flatMap(\.lines).allSatisfy { !$0.text.hasPrefix("\\") })
        #expect(change.hunks.flatMap(\.lines) == [DiffLine(kind: .removed, text: "v2"), DiffLine(kind: .added, text: "v3")])
    }

    @Test func writeCreateFromFixture() throws {
        let result = try #require(try Self.results("claude-rewind-files-bash-edit")
            .first { $0.toolCallID == "toolu_01HFM5jaimegQsSGk8Cdw2zg" })
        let change = try #require(result.fileChange)
        #expect(change.path == Self.runFolder + "notes.txt")
        #expect(change.isNewFile)
        #expect(change.added == 1)
        #expect(change.removed == 0)
        #expect(!result.isError)
        #expect(result.text?.hasPrefix("File created successfully at:") == true)
    }

    @Test func writeCreateWithTrailingNewlineCountsItsLines() throws {
        let result = try Self.json(#"{"type":"create","filePath":"/p/a.txt","content":"one\ntwo\n","structuredPatch":[]}"#)
        let change = try #require(ClaudeTools.fileChange(toolName: "Write", input: nil, result: result))
        #expect(change.hunks == [DiffHunk(oldStart: 0, oldLines: 0, newStart: 1, newLines: 2,
                                          lines: [DiffLine(kind: .added, text: "one"), DiffLine(kind: .added, text: "two")])])
    }

    @Test func crlfLinesAreSplit() throws {
        let result = try Self.json(#"{"type":"create","filePath":"/p/a.txt","content":"one\r\ntwo\r\n","structuredPatch":[]}"#)
        let change = try #require(ClaudeTools.fileChange(toolName: "Write", input: nil, result: result))
        #expect(change.added == 2)
        #expect(change.hunks.flatMap(\.lines).map(\.text) == ["one", "two"])
        #expect(ClaudeTools.call(id: "1", name: "Bash", input: ["command": "a\r\nb"]).summary == "a")
    }

    @Test func writeCreateOfEmptyFileHasNoHunk() throws {
        let result = try Self.json(#"{"type":"create","filePath":"/p/empty.txt","content":""}"#)
        let change = try #require(ClaudeTools.fileChange(toolName: "Write", input: nil, result: result))
        #expect(change.isNewFile)
        #expect(change.hunks.isEmpty)
    }

    @Test func writeUpdateCountsPatch() throws {
        let result = try Self.json(#"""
            {"type":"update","filePath":"/p/a.txt","content":"a\nc","originalFile":"a\nb",
             "structuredPatch":[{"oldStart":1,"oldLines":2,"newStart":1,"newLines":2,"lines":[" a","-b","+c"]}],
             "userModified":false}
            """#)
        let change = try #require(ClaudeTools.fileChange(toolName: "Write", input: nil, result: result))
        #expect(change.path == "/p/a.txt")
        #expect(!change.isNewFile)
        #expect(change.added == 1)
        #expect(change.removed == 1)
        #expect(change.hunks.flatMap(\.lines).filter { $0.kind == .context } == [DiffLine(kind: .context, text: "a")])
        #expect(change.hunks.first.map { [$0.oldStart, $0.oldLines, $0.newStart, $0.newLines] } == [1, 2, 1, 2])
    }

    @Test func pathFallsBackToInput() throws {
        let result = try Self.json(#"{"structuredPatch":[{"oldStart":1,"oldLines":1,"newStart":1,"newLines":1,"lines":["-x","+y"]}]}"#)
        let change = ClaudeTools.fileChange(toolName: "Edit", input: ["file_path": "/p/in.txt"], result: result)
        #expect(change?.path == "/p/in.txt")
    }

    @Test func oddResultsHaveNoFileChange() throws {
        #expect(ClaudeTools.fileChange(toolName: "Edit", input: nil, result: "Error: String to replace not found") == nil)
        #expect(ClaudeTools.fileChange(toolName: "Edit", input: nil, result: try Self.json(#"{"filePath":"/p/a.txt"}"#)) == nil)
        #expect(ClaudeTools.fileChange(toolName: "Edit", input: nil, result: nil) == nil)
        #expect(ClaudeTools.fileChange(toolName: "Write", input: nil,
                                       result: try Self.json(#"{"type":"other","filePath":"/p/a.txt"}"#)) == nil)
    }

    @Test func bashHasNoFileChange() throws {
        let results = try Self.results("claude-rewind-files-bash-edit")
        let bash = try #require(results.first { $0.toolCallID == "toolu_01GEbKprzjE1ejo1v8P39jeA" })
        #expect(bash.fileChange == nil)
        #expect(bash.text == "(Bash completed with no output)")
        let patch = try Self.json(#"{"filePath":"/p/a.txt","structuredPatch":[{"oldStart":1,"oldLines":1,"newStart":1,"newLines":1,"lines":["-x","+y"]}]}"#)
        #expect(ClaudeTools.fileChange(toolName: "Bash", input: nil, result: patch) == nil)
    }

    @Test func aCommandReportsWhatItChanged() throws {
        let result = try Self.json(#"""
        {"stdout":"","bashEditDiff":{"files":[
          {"filePath":"/p/a.txt","hunks":[{"oldStart":1,"oldLines":1,"newStart":1,"newLines":1,"lines":["-x","+y"]}]},
          {"filePath":"/p/new.txt","created":true,"hunks":[{"oldStart":0,"oldLines":0,"newStart":1,"newLines":1,"lines":["+n"]}]},
          {"filePath":"/p/old.txt","deleted":true,"hunks":[{"oldStart":1,"oldLines":1,"newStart":0,"newLines":0,"lines":["-o"]}]}],
          "moreFiles":1,"changedFiles":["/p/a.txt","/p/new.txt","/p/old.txt","/p/big.txt"],
          "changedLines":[{"added":1,"removed":1},{"added":1,"removed":0},{"added":0,"removed":1},{"added":217,"removed":220}]}}
        """#)
        let changes = ClaudeTools.commandChanges(toolName: "Bash", result: result)
        #expect(changes.map(\.path) == ["/p/a.txt", "/p/new.txt", "/p/old.txt", "/p/big.txt"])
        #expect(changes.map(\.isNewFile) == [false, true, false, false])
        #expect(changes.map(\.isDeleted) == [false, false, true, false])
        #expect(changes.map(\.added) == [1, 1, 0, 217] && changes.map(\.removed) == [1, 0, 1, 220])
        #expect(changes.allSatisfy { $0.isFromCommand })
    }

    @Test func aCommandsFilesWithoutCountsSayTheyAreUnknown() throws {
        let named = try Self.json(#"{"bashEditDiff":{"files":[],"moreFiles":1,"changedFiles":["/p/i.icns"]}}"#)
        #expect(ClaudeTools.commandChanges(toolName: "Bash", result: named)
            == [FileChange(path: "/p/i.icns", isNewFile: false, isFromCommand: true, hunks: [], lineCount: .unknown)])
        let unavailable = try Self.json(#"{"bashEditDiff":{"files":[],"moreFiles":0,"shared":true,"unavailable":true}}"#)
        #expect(ClaudeTools.commandChanges(toolName: "Bash", result: unavailable).isEmpty)
        #expect(ClaudeTools.commandChanges(toolName: "Bash", result: "Error: Exit code 1").isEmpty)
    }

    @Test func failedEditHasNoFileChange() {
        let events = Self.map([
            Self.toolUse("t1", "Edit", input: #"{"file_path":"/p/a.txt","old_string":"x","new_string":"y"}"#),
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","is_error":true,"content":"failed"}]},"tool_use_result":{"filePath":"/p/a.txt","structuredPatch":[{"oldStart":1,"oldLines":1,"newStart":1,"newLines":1,"lines":["-x","+y"]}]}}"#,
        ])
        #expect(events.last == .toolResult(ToolResult(toolCallID: "t1", isError: true, text: "failed")))
    }

    @Test func resultWithoutItsCallHasNoFileChange() {
        let events = Self.map([
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t9","content":"ok"}]},"tool_use_result":{"filePath":"/p/a.txt","structuredPatch":[]}}"#,
        ])
        #expect(events.last == .toolResult(ToolResult(toolCallID: "t9", isError: false, text: "ok")))
    }

    // MARK: - Calls

    @Test func kindsAndSummaries() {
        let call = ClaudeTools.call
        #expect(call("1", "Read", ["file_path": "/p/a.swift"])
            == ToolCall(id: "1", name: "Read", kind: .read, summary: "/p/a.swift", filePath: "/p/a.swift"))
        #expect(call("2", "Edit", ["file_path": "/p/b.swift", "old_string": "x", "new_string": "y"])
            == ToolCall(id: "2", name: "Edit", kind: .edit, summary: "/p/b.swift", filePath: "/p/b.swift"))
        #expect(call("3", "MultiEdit", ["file_path": "/p/c.swift", "edits": []])
            == ToolCall(id: "3", name: "MultiEdit", kind: .edit, summary: "/p/c.swift", filePath: "/p/c.swift"))
        #expect(call("4", "Write", ["file_path": "/p/d.txt", "content": "hi"])
            == ToolCall(id: "4", name: "Write", kind: .edit, summary: "/p/d.txt", filePath: "/p/d.txt"))
        #expect(call("5", "NotebookEdit", ["notebook_path": "/p/n.ipynb", "new_source": "x"])
            == ToolCall(id: "5", name: "NotebookEdit", kind: .edit, summary: "/p/n.ipynb", filePath: "/p/n.ipynb"))
        #expect(call("6", "Bash", ["command": "cd /p\nswift test", "description": "Run tests"])
            == ToolCall(id: "6", name: "Bash", kind: .command, summary: "cd /p", input: "cd /p\nswift test"))
        #expect(call("7", "Grep", ["pattern": "TODO", "path": "/p"])
            == ToolCall(id: "7", name: "Grep", kind: .search, summary: "TODO"))
        #expect(call("8", "Glob", ["pattern": "**/*.swift"])
            == ToolCall(id: "8", name: "Glob", kind: .search, summary: "**/*.swift"))
        #expect(call("9", "WebFetch", ["url": "https://example.com/a", "prompt": "Summarize"])
            == ToolCall(id: "9", name: "WebFetch", kind: .fetch, summary: "https://example.com/a"))
        #expect(call("10", "WebSearch", ["query": "swift testing"])
            == ToolCall(id: "10", name: "WebSearch", kind: .fetch, summary: "swift testing"))
        #expect(call("11", "Agent", ["description": "Find callers", "prompt": "Find every caller of f."])
            == ToolCall(id: "11", name: "Agent", kind: .subagent, summary: "Find callers", input: "Find every caller of f."))
        #expect(call("12", "Task", ["description": "Review", "prompt": "Review the diff."])
            == ToolCall(id: "12", name: "Task", kind: .subagent, summary: "Review", input: "Review the diff."))
        #expect(call("13", "AskUserQuestion", ["questions": []])
            == ToolCall(id: "13", name: "AskUserQuestion", kind: .question, summary: "AskUserQuestion"))
        #expect(call("14", "ExitPlanMode", ["plan": "1. Do it"])
            == ToolCall(id: "14", name: "ExitPlanMode", kind: .plan, summary: "ExitPlanMode"))
        #expect(call("15", "EnterPlanMode", [:])
            == ToolCall(id: "15", name: "EnterPlanMode", kind: .plan, summary: "EnterPlanMode"))
        #expect(call("16", "mcp__computer-use__screenshot", ["url": "https://a.b/c", "app": "Notes"])
            == ToolCall(id: "16", name: "mcp__computer-use__screenshot", kind: .other,
                        summary: "mcp__computer-use__screenshot",
                        input: "{\n  \"app\" : \"Notes\",\n  \"url\" : \"https://a.b/c\"\n}"))
        #expect(call("17", "ToolSearch", [:])
            == ToolCall(id: "17", name: "ToolSearch", kind: .other, summary: "ToolSearch"))
        #expect(call("18", "TaskCreate", nil)
            == ToolCall(id: "18", name: "TaskCreate", kind: .checklist, summary: "TaskCreate"))
    }

    @Test func missingKeysFallBackToTheName() {
        #expect(ClaudeTools.call(id: "1", name: "Read", input: nil)
            == ToolCall(id: "1", name: "Read", kind: .read, summary: "Read"))
        #expect(ClaudeTools.call(id: "2", name: "Bash", input: ["command": ""])
            == ToolCall(id: "2", name: "Bash", kind: .command, summary: "Bash", input: ""))
    }

    // MARK: - Results

    @Test func denialIsMarked() throws {
        let result = try #require(try Self.results("claude-permission-prompts-stdio")
            .first { $0.toolCallID == "toolu_01GnPU4PUFrEZfA8EySsMnan" })
        #expect(result.refusedBy == .user)
        #expect(result.isError)
        #expect(result.text == "No to this one.")
        #expect(result.fileChange == nil)
    }

    @Test func acceptedResultIsNotDenied() throws {
        let result = try #require(try Self.results("claude-permission-prompts-stdio")
            .first { $0.toolCallID == "toolu_0179GeWYMy1CwShJnvJUMWgh" })
        #expect(result.refusedBy != .user)
    }

    @Test func oddMetaIsNotADenial() {
        let events = Self.map([
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","is_error":true,"content":"no"}]},"tool_result_meta":{"id":"t1"}}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t2","is_error":true,"content":"no"}]},"tool_result_meta":[7,{"id":"t2","permission_decision":"reject"}]}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t3","is_error":true,"content":"no"}]},"tool_result_meta":[{"id":"other","permission_decision":{"decision":"reject","source":"user_reject"}}]}"#,
        ])
        #expect(events.suffix(3) == [
            .toolResult(ToolResult(toolCallID: "t1", isError: true, text: "no")),
            .toolResult(ToolResult(toolCallID: "t2", isError: true, text: "no")),
            .toolResult(ToolResult(toolCallID: "t3", isError: true, text: "no")),
        ])
    }

    /// A saved line carries the decision itself instead of `tool_result_meta`.
    private static func savedResult(_ id: String, decision: String?) -> String {
        let field = decision.map { #","permissionDecision":\#($0)"# } ?? ""
        return #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"\#(id)","is_error":true,"content":"no"}]}\#(field)}"#
    }

    @Test func theDecisionOnTheLineMarksADenial() {
        let events = Self.map([Self.savedResult(
            "t1", decision: #"{"decision":"reject","source":"user_reject","reasonCode":"workingDir"}"#)])
        #expect(events.last == .toolResult(ToolResult(toolCallID: "t1", isError: true, text: "no", refusedBy: .user)))
    }

    @Test(arguments: [
        #"{"decision":"accept","source":"user_reject"}"#,
        #""reject""#,
        nil,
    ] as [String?])
    func anyOtherDecisionOnTheLineIsNotADenial(decision: String?) {
        let events = Self.map([Self.savedResult("t1", decision: decision)])
        #expect(events.last == .toolResult(ToolResult(toolCallID: "t1", isError: true, text: "no")))
    }

    @Test(arguments: [("config", Refuser.agent), ("hook", .hook), ("user_abort", .unknown)])
    func theDecisionSaysWhoRefused(source: String, refuser: Refuser) {
        let events = Self.map([Self.savedResult("t1", decision: #"{"decision":"reject","source":"\#(source)"}"#)])
        #expect(events.last == .toolResult(ToolResult(toolCallID: "t1", isError: true, text: "no", refusedBy: refuser)))
    }

    /// Live, a line of its own says it; a saved session keeps only the decision.
    @Test func aSavedBlockGetsItsNoticeBack() {
        let call = #"{"type":"assistant","message":{"id":"m","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"ls"}}]}}"#
        for (source, blocked) in [("config", true), ("user_reject", false), ("hook", false)] {
            let events = Self.map([call, Self.savedResult("t1", decision: #"{"decision":"reject","source":"\#(source)"}"#)])
            #expect(events.contains(.permissionDenied(toolCallID: "t1", toolName: "Bash", message: "no")) == blocked)
        }
    }

    @Test func theLinesDecisionSaysNothingAboutSeveralResults() {
        let events = Self.map([
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","is_error":true,"content":"no"},{"type":"tool_result","tool_use_id":"t2","is_error":true,"content":"no"}]},"permissionDecision":{"decision":"reject","source":"user_reject"}}"#,
        ])
        #expect(events.suffix(2) == [
            .toolResult(ToolResult(toolCallID: "t1", isError: true, text: "no")),
            .toolResult(ToolResult(toolCallID: "t2", isError: true, text: "no")),
        ])
    }

    @Test func resultTextFromBlocks() {
        let events = Self.map([
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":[{"type":"text","text":"a"},{"type":"image","source":{}},{"type":"text","text":"b"}]}]}}"#,
        ])
        #expect(events.last == .toolResult(ToolResult(toolCallID: "t1", isError: false, text: "a\nb")))
    }

    @Test func resultTextIsCapped() {
        let long = String(repeating: "x", count: 100_050)
        let events = Self.map([
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"\#(long)"}]}}"#,
        ])
        guard case let .toolResult(result)? = events.last else { Issue.record("no result"); return }
        #expect(result.text?.count == 100_000)
    }

    @Test func severalResultsOnOneLineGetTextOnly() {
        let events = Self.map([
            Self.toolUse("t1", "Write", input: #"{"file_path":"/p/a.txt","content":"a"}"#),
            Self.toolUse("t2", "Write", input: #"{"file_path":"/p/b.txt","content":"b"}"#),
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"one"},{"type":"tool_result","tool_use_id":"t2","is_error":true,"content":"two"}]},"tool_use_result":{"type":"create","filePath":"/p/a.txt","content":"a"},"tool_result_meta":[{"id":"t2","permission_decision":{"decision":"reject","source":"user_reject"}}]}"#,
        ])
        #expect(events.suffix(2) == [
            .toolResult(ToolResult(toolCallID: "t1", isError: false, text: "one")),
            .toolResult(ToolResult(toolCallID: "t2", isError: true, text: "two")),
        ])
    }

    @Test func mapperUsesToolMapping() {
        let events = Self.map([Self.toolUse("t1", "Grep", input: #"{"pattern":"needle"}"#)])
        #expect(events.last == .toolCall(ToolCall(id: "t1", name: "Grep", kind: .search, summary: "needle")))
    }
}
