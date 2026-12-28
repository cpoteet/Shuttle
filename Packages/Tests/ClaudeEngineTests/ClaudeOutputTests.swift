import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

/// Shapes of saved sessions of the Claude app from September to December 2026.
@Suite struct ClaudeOutputTests {
    private static let page = "https://claude.ai/artifact/ExampleExampleExample1"

    private static func outputs(_ name: String, input: JSONValue, content: JSONValue, result: JSONValue = .null,
                                isError: Bool = false) throws -> [ToolOutput] {
        try results(name, input: input, content: content, result: result, isError: isError).flatMap(\.outputs)
    }

    private static func results(_ name: String, input: JSONValue, content: JSONValue, result: JSONValue = .null,
                                isError: Bool = false) throws -> [ToolResult] {
        func line(_ type: String, _ block: JSONValue) throws -> Data {
            try JSONEncoder().encode(["type": .string(type), "message": ["id": "m", "content": [block]],
                                      "tool_use_result": result] as JSONValue)
        }
        var mapper = ClaudeEventMapper()
        _ = mapper.map(line: try line("assistant", ["type": "tool_use", "id": "a", "name": .string(name), "input": input]))
        let events = mapper.map(line: try line("user", [
            "type": "tool_result", "tool_use_id": "a", "is_error": .bool(isError), "content": content]))
        return events.compactMap { if case .toolResult(let result) = $0 { result } else { nil } }
    }

    @Test func aWebSearchNamesThePagesItFound() throws {
        let page = try #require(URL(string: "https://example.com/plans"))
        let found: JSONValue = ["query": "plans", "results": [
            "I'll look for the plans.",
            ["tool_use_id": "s", "content": [["title": "Plans and pricing", "url": "https://example.com/plans"],
                                             ["title": "No address"], ["url": "https://example.com/untitled"],
                                             ["title": "Not a page", "url": "javascript:alert(1)"]]],
        ]]
        let results = try Self.results("WebSearch", input: ["query": "plans"], content: "Web search results", result: found)
        #expect(results.map(\.pageTitles) == [[page: "Plans and pricing"]])
        #expect(results.map(\.outputs) == [[]])
    }

    @Test func aPublishedArtifactIsAPage() throws {
        let url = try #require(URL(string: Self.page))
        #expect(try Self.outputs("Artifact", input: ["file_path": "/a.html"], content: "Published",
                                 result: ["url": .string(Self.page), "title": "Directions"])
            == [.page(url, title: "Directions")])
        let answer = #"{"slug":"s","title":"Gmail test","url":"\#(Self.page)"}"#
        #expect(try Self.outputs("mcp__claude-artifacts__publish_files", input: [:],
                                 content: [["type": "text", "text": .string(answer)]])
            == [.page(url, title: "Gmail test")])
    }

    /// From 2.1.358 under `-p`: the answer, then a note for Claude as a text of its own.
    @Test func aNoteAfterTheAnswerHidesNoPage() throws {
        let url = try #require(URL(string: Self.page))
        let answer = #"{"read":"owner","seq":1,"slug":"s","title":"Test page","url":"\#(Self.page)"}"#
        #expect(try Self.outputs("mcp__claude-artifacts__publish_files", input: [:], content: [
            ["type": "text", "text": .string(answer)],
            ["type": "text", "text": "When you tell the user, say you created or updated the artifact."],
        ]) == [.page(url, title: "Test page")])
    }

    @Test func lookingAnArtifactUpHandsNothingOver() throws {
        let answer = #"{"title":"Gmail test","url":"\#(Self.page)"}"#
        #expect(try Self.outputs("mcp__claude-artifacts__get_artifact", input: [:],
                                 content: [["type": "text", "text": .string(answer)]]) == [])
    }

    private static func sent(lookedAtSize: Int, sentSize: Int) throws -> ToolResult {
        func line(_ type: String, _ block: JSONValue, _ result: JSONValue = .null) throws -> Data {
            try JSONEncoder().encode(["type": .string(type), "message": ["id": "m", "content": [block]],
                                      "tool_use_result": result] as JSONValue)
        }
        let bytes = Data([0x89, 0x50, 0x4E, 0x47, 21]).base64EncodedString()
        var mapper = ClaudeEventMapper()
        _ = mapper.map(line: try line("assistant", ["type": "tool_use", "id": "r", "name": "Read",
                                                    "input": ["file_path": "/gone/sheet.png"]]))
        _ = mapper.map(line: try line("user", ["type": "tool_result", "tool_use_id": "r", "content": [
            ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": .string(bytes)]],
        ]], ["file": ["originalSize": .number(Double(lookedAtSize))]]))
        _ = mapper.map(line: try line("assistant", ["type": "tool_use", "id": "s", "name": "SendUserFile", "input": [
            "files": ["/gone/sheet.png", "/gone/notes.pdf"], "caption": "Six directions"]]))
        let events = mapper.map(line: try line("user", ["type": "tool_result", "tool_use_id": "s", "content": "Sent"], [
            "attachments": [["path": "/gone/sheet.png", "size": .number(Double(sentSize))]],
        ]))
        return try #require(events.compactMap { if case .toolResult(let result) = $0 { result } else { nil } }.first)
    }

    @Test func aSentPictureKeepsTheAgentsLastLookAtIt() throws {
        let outputs = try Self.sent(lookedAtSize: 500, sentSize: 500).outputs
        guard case .file("/gone/sheet.png", let copy?) = outputs.first else {
            Issue.record("no copy: \(outputs)")
            return
        }
        #expect(!copy.isEarlier)
        #expect(copy.picture.fileURL != nil)
        #expect(outputs.last == .file(path: "/gone/notes.pdf"))
    }

    @Test func aPictureDrawnAgainSinceIsAnEarlierVersion() throws {
        guard case .file(_, let copy?) = try Self.sent(lookedAtSize: 500, sentSize: 501).outputs.first else {
            Issue.record("no copy")
            return
        }
        #expect(copy.isEarlier)
    }

    @Test func sendingFilesIsACallOfItsOwnKind() {
        let call = ClaudeTools.call(id: "a", name: "SendUserFile", input: ["files": ["/a.png"], "caption": "Six directions"])
        #expect(call.kind == .sentFiles)
        #expect(call.summary == "Six directions")
        #expect(call.input?.contains("/a.png") == true, "a failed send still says which file")
    }

    private static let widget: JSONValue = ["title": "edit_card_mockup", "widget_code": "<p>Hi</p>",
                                            "loading_messages": ["Drawing"]]

    @Test func aDrawingIsNamedAndKeepsItsCode() throws {
        let tool = "mcp__visualize__show_widget"
        let call = ClaudeTools.call(id: "a", name: tool, input: Self.widget)
        #expect(call.kind == .drawing && call.name == "Drawing" && call.summary == "Edit card mockup")
        #expect(call.input == "<p>Hi</p>")
        #expect(try Self.outputs(tool, input: Self.widget, content: "Shown")
            == [.drawing(title: "Edit card mockup", code: "<p>Hi</p>")])
        #expect(try Self.outputs(tool, input: Self.widget, content: "Too long", isError: true) == [])
    }

    @Test(arguments: [("show_widget", ["widget_code": "<p>"]), ("mcp__a__show_widget", ["title": "x"]),
                      ("mcp__a__show_widget", ["widget_code": " "])] as [(String, JSONValue)])
    func anythingElseByThatNameIsAnOrdinaryTool(tool: String, input: JSONValue) throws {
        #expect(ClaudeTools.call(id: "a", name: tool, input: input).kind == .other)
        #expect(try Self.outputs(tool, input: input, content: "Done") == [])
    }

    @Test func aDrawingWithoutATitleIsADrawing() {
        #expect(ClaudeTools.call(id: "a", name: "mcp__a__show_widget", input: ["widget_code": "<p>"]).summary == "Drawing")
    }

    @Test func sentFilesAreFiles() throws {
        let input: JSONValue = ["files": ["/a/report.md", "/a/b.png"], "status": "normal"]
        #expect(try Self.outputs("SendUserFile", input: input, content: "Sent")
            == [.file(path: "/a/report.md"), .file(path: "/a/b.png")])
        #expect(try Self.outputs("SendUserFile", input: input, content: "No such file", isError: true) == [])
    }
}
