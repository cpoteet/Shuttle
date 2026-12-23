import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@Suite struct ClaudeResultImageTests {
    private static let bytes = Data([0x89, 0x50, 0x4E, 0x47, 7, 8, 9])
    private static let picture: JSONValue = [
        "type": "image", "source": ["type": "base64", "media_type": "image/png",
                                    "data": .string(bytes.base64EncodedString())],
    ]

    private static func line(_ type: String, _ content: JSONValue) throws -> Data {
        try JSONEncoder().encode(["type": .string(type), "message": ["id": "m", "content": content]] as JSONValue)
    }

    @Test func aToolsPictureReachesItsRow() throws {
        var mapper = ClaudeEventMapper()
        _ = mapper.map(line: try Self.line("assistant", [
            ["type": "tool_use", "id": "a", "name": "mcp__screen__shot", "input": [:]]]))
        let events = mapper.map(line: try Self.line("user", [
            ["type": "tool_result", "tool_use_id": "a", "content": [["type": "text", "text": "Here"], Self.picture]]]))
        let results = events.compactMap { event -> ToolResult? in
            if case .toolResult(let result) = event { result } else { nil }
        }
        let result = try #require(results.first)
        #expect(result.text == "Here")
        let file = try #require(result.images.first?.fileURL)
        #expect(try Data(contentsOf: file) == Self.bytes)
    }

    @Test func theSamePictureTwiceIsShownOnce() {
        #expect(ClaudeTools.resultImages([Self.picture, Self.picture]).count == 1)
        #expect(ClaudeTools.resultImages("text").isEmpty)
    }

    private static func findings(_ type: String, _ content: JSONValue) throws -> [String] {
        let line = try line(type, content)
        return ClaudeWireDrift.findings(in: line, decoded: true).map(\.name)
    }

    @Test func aNewTypeInsideAToolResultIsReportedOnce() throws {
        func result(_ content: JSONValue) -> JSONValue {
            [["type": "tool_result", "tool_use_id": "a", "content": content]]
        }
        #expect(try Self.findings("user", result([Self.picture, ["type": "text", "text": "a"]])) == [])
        #expect(try Self.findings("user", result("plain")) == [])
        #expect(try Self.findings("user", result([["type": "hologram"], ["type": "hologram"]])) == ["result:hologram"])
    }

    @Test func aPictureInAReplyIsReportedButASentOneIsNot() throws {
        #expect(try Self.findings("user", [Self.picture]) == [])
        #expect(try Self.findings("assistant", [Self.picture]) == ["reply:image"])
    }
}
