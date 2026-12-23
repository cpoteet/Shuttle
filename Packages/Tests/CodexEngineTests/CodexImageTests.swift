import Foundation
import ShuttleCore
import Testing
@testable import CodexEngine

@Suite struct CodexImageTests {
    private static let bytes = Data([0x89, 0x50, 0x4E, 0x47, 4, 5, 6])

    private static func generation(savedPath: String? = nil, result: String = "", failure: JSONValue = .null,
                                   status: String = "completed")
        -> JSONValue {
        ["id": "exec-1", "type": "imageGeneration", "status": .string(status), "result": .string(result),
         "savedPath": savedPath.map(JSONValue.string) ?? .null, "failure": failure]
    }

    private static func mapper() -> CodexEventMapper {
        var mapper = CodexEventMapper(threadID: "t")
        _ = mapper.map(.notification(method: "turn/started", params: ["threadId": "t", "turn": ["id": "u"]]))
        return mapper
    }

    private static func params(_ item: JSONValue) -> JSONValue { ["threadId": "t", "turnId": "u", "item": item] }

    private static func result(of item: JSONValue) throws -> ToolResult {
        try #require(CodexItems.results(item).first)
    }

    @Test func aGeneratedImageHasItsRowFromTheStart() {
        var mapper = Self.mapper()
        let started = mapper.map(.notification(method: "item/started", params: Self.params(Self.generation())))
        guard case .toolCall(let call)? = started.first else {
            Issue.record("no row for the image being made")
            return
        }
        #expect(call.kind == .image)
        let done = mapper.map(.notification(method: "item/completed", params: Self.params(
            Self.generation(result: Self.bytes.base64EncodedString()))))
        #expect(done.count == 1)
        guard case .toolResult(let result)? = done.first else {
            Issue.record("no result for the image")
            return
        }
        #expect(result.toolCallID == call.id)
        #expect(result.images.count == 1)
        #expect(!result.isError)
    }

    @Test func theSavedFileIsPreferredToTheBytes() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "shuttle-image-\(UUID()).png")
        try Self.bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let result = try Self.result(of: Self.generation(savedPath: file.path, result: "AAAA"))
        #expect(result.images.first?.fileURL?.path == file.path)
    }

    @Test func aDeletedFileFallsBackToTheBytes() throws {
        let result = try Self.result(of: Self.generation(savedPath: "/nowhere/a.png",
                                                         result: Self.bytes.base64EncodedString()))
        let file = try #require(result.images.first?.fileURL)
        #expect(try Data(contentsOf: file) == Self.bytes)
    }

    @Test func aFailureSaysWhy() throws {
        let limit = try Self.result(of: Self.generation(failure: ["type": "usageLimitExceeded", "limitId": "images"]))
        #expect(limit.isError)
        #expect(limit.text == "You've reached your image limit.")
        let unknown = try Self.result(of: Self.generation(status: "failed"))
        #expect(unknown.isError)
        #expect(unknown.text == "The image couldn't be generated.")
    }

    @Test func aFinishedImageThatIsGoneDidNotFail() throws {
        let result = try Self.result(of: Self.generation(savedPath: "/nowhere/a.png"))
        #expect(!result.isError)
        #expect(result.images.isEmpty)
        #expect(result.text == "This image can't be shown.")
    }

    @Test func aGeneratedImageIsInHistory() {
        let turn: JSONValue = ["id": "u", "status": "completed",
                               "items": [Self.generation(result: Self.bytes.base64EncodedString())]]
        let images = CodexEventMapper.historyEntries(turns: [turn]).compactMap { entry -> Int? in
            if case .event(.toolResult(let result)) = entry { result.images.count } else { nil }
        }
        #expect(images == [1])
    }

    @Test func anImageCodexOpenedIsAReadWithThePicture() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "shuttle-image-\(UUID()).png")
        try Self.bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let item: JSONValue = ["id": "v", "type": "imageView", "path": .string(file.path)]
        let call = try #require(CodexItems.calls(item).first)
        #expect(call.kind == .read)
        #expect(call.filePath == file.path)
        #expect(try Self.result(of: item).images.first?.fileURL?.path == file.path)
    }

    private static func toolCall(_ content: JSONValue) -> JSONValue {
        ["id": "m", "type": "mcpToolCall", "server": "s", "tool": "shot", "status": "completed",
         "result": ["content": content]]
    }

    @Test func aToolsPictureIsAPictureAndNotText() throws {
        let encoded = Self.bytes.base64EncodedString()
        let picture: JSONValue = ["type": "image", "data": .string(encoded), "mimeType": "image/png"]
        let alone = try Self.result(of: Self.toolCall([picture]))
        #expect(alone.images.count == 1)
        #expect(alone.text == nil)
        let mixed = try Self.result(of: Self.toolCall([["type": "text", "text": "Done"], picture]))
        #expect(mixed.images.count == 1)
        #expect(mixed.text?.contains("Done") == true)
        #expect(mixed.text?.contains(encoded) == false)
    }

    @Test func thePictureTypesAreKnownAndANewResultTypeIsReported() {
        func findings(_ item: JSONValue) -> [String] {
            CodexWireDrift.findings(in: .notification(method: "item/completed", params: Self.params(item))).map(\.name)
        }
        #expect(findings(Self.generation()) == [])
        #expect(findings(["id": "v", "type": "imageView", "path": "/a.png"]) == [])
        #expect(findings(Self.toolCall([["type": "text", "text": "a"], ["type": "image"]])) == [])
        #expect(findings(Self.toolCall([["type": "hologram"], ["type": "hologram"]])) == ["result:hologram"])
    }
}
