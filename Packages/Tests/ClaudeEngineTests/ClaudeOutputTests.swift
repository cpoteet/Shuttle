import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

/// Shapes of saved sessions of the Claude app from September to December 2026.
@Suite struct ClaudeOutputTests {
    private static let page = "https://claude.ai/artifact/ExampleExampleExample1"

    private static func outputs(_ name: String, input: JSONValue, content: JSONValue, result: JSONValue = .null,
                                isError: Bool = false) throws -> [ToolOutput] {
        func line(_ type: String, _ block: JSONValue) throws -> Data {
            try JSONEncoder().encode(["type": .string(type), "message": ["id": "m", "content": [block]],
                                      "tool_use_result": result] as JSONValue)
        }
        var mapper = ClaudeEventMapper()
        _ = mapper.map(line: try line("assistant", ["type": "tool_use", "id": "a", "name": .string(name), "input": input]))
        let events = mapper.map(line: try line("user", [
            "type": "tool_result", "tool_use_id": "a", "is_error": .bool(isError), "content": content]))
        return events.flatMap { if case .toolResult(let result) = $0 { result.outputs } else { [ToolOutput]() } }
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

    @Test func lookingAnArtifactUpHandsNothingOver() throws {
        let answer = #"{"title":"Gmail test","url":"\#(Self.page)"}"#
        #expect(try Self.outputs("mcp__claude-artifacts__get_artifact", input: [:],
                                 content: [["type": "text", "text": .string(answer)]]) == [])
    }

    @Test func sentFilesAreFiles() throws {
        let input: JSONValue = ["files": ["/a/report.md", "/a/b.png"], "status": "normal"]
        #expect(try Self.outputs("SendUserFile", input: input, content: "Sent")
            == [.file(path: "/a/report.md"), .file(path: "/a/b.png")])
        #expect(try Self.outputs("SendUserFile", input: input, content: "No such file", isError: true) == [])
    }
}
