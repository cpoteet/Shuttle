import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@Suite struct ClaudeUserLineTests {
    private static func object(_ line: Data) throws -> NSDictionary {
        #expect(line.last == 0x0A && line.filter { $0 == 0x0A }.count == 1)
        return try #require(try JSONSerialization.jsonObject(with: line) as? NSDictionary)
    }

    private static func content(_ line: Data) throws -> Any? {
        (try object(line)["message"] as? NSDictionary)?["content"]
    }

    @Test func plainTextIsAString() throws {
        let input = UserInput(text: "/context")
        let object = try Self.object(try ClaudeUserLine.line(for: input))
        let expected: NSDictionary = ["type": "user", "uuid": input.id.uuidString.lowercased(),
                                      "message": ["role": "user", "content": "/context"]]
        #expect(object == expected)
    }

    @Test func userLineWithImageAndPDF() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0xFF])
        let pdf = Data("%PDF-1.4\n%âãÏÓ\n".utf8)
        let input = UserInput(text: "What is this?", attachments: [
            Attachment(kind: .document, name: "a.pdf", mediaType: "application/pdf", fileURL: nil, data: pdf),
            Attachment(kind: .image, name: "a.png", mediaType: "image/png", fileURL: nil, data: png),
        ])
        let blocks = try #require(try Self.content(try ClaudeUserLine.line(for: input)) as? [NSDictionary])
        #expect(blocks.map { $0["type"] as? String } == ["image", "document", "text"])
        #expect(blocks[2] == ["type": "text", "text": "What is this?"])
        let image = try #require(blocks[0]["source"] as? NSDictionary)
        #expect(image["type"] as? String == "base64")
        #expect(image["media_type"] as? String == "image/png")
        #expect(Data(base64Encoded: try #require(image["data"] as? String)) == png)
        let document = try #require(blocks[1]["source"] as? NSDictionary)
        #expect(document["type"] as? String == "base64")
        #expect(document["media_type"] as? String == "application/pdf")
        #expect(Data(base64Encoded: try #require(document["data"] as? String)) == pdf)
    }

    /// The capture sent text first; the text goes last so its mentions are read (spike Q12 §1).
    @Test func imageBlockMatchesTheCapture() throws {
        let sent = try #require(Bundle.module.url(forResource: "claude-user-attachments.sent", withExtension: "ndjson",
                                                  subdirectory: "Fixtures"))
        let first = try #require(try String(contentsOf: sent, encoding: .utf8).split(separator: "\n").first)
        let captured = try #require(try JSONSerialization.jsonObject(with: Data(first.utf8)) as? NSDictionary)
        let blocks = try #require((captured["message"] as? NSDictionary)?["content"] as? [NSDictionary])
        let base64 = try #require((blocks[1]["source"] as? NSDictionary)?["data"] as? String)
        let input = UserInput(text: "What color is the square? One word.", attachments: [
            Attachment(kind: .image, name: "red.png", mediaType: "image/png", fileURL: nil,
                       data: Data(base64Encoded: base64)),
        ])
        #expect(try Self.content(try ClaudeUserLine.line(for: input)) as? [NSDictionary] == blocks.reversed())
    }

    @Test func fileWithMention() throws {
        try withTempFolderSync { folder in
            let plain = folder.appendingPathComponent("a.txt")
            let spaced = folder.appendingPathComponent("b c.md")
            try Data("a".utf8).write(to: plain)
            try Data("b".utf8).write(to: spaced)
            let input = UserInput(text: "Read these", attachments: [
                Attachment(kind: .file, name: "a.txt", mediaType: nil, fileURL: plain, data: nil),
                Attachment(kind: .image, name: "a.png", mediaType: "image/png", fileURL: nil, data: Data([1])),
                Attachment(kind: .file, name: "b c.md", mediaType: nil, fileURL: spaced, data: nil),
            ])
            let blocks = try #require(try Self.content(try ClaudeUserLine.line(for: input)) as? [NSDictionary])
            #expect(blocks.map { $0["type"] as? String } == ["image", "text"])
            let text = "Read these\n@\"\(plain.standardizedFileURL.path)\"\n@\"\(spaced.standardizedFileURL.path)\""
            #expect(blocks.last == ["type": "text", "text": text])
        }
    }

    @Test func unreadableMentionedFileThrows() {
        let input = UserInput(text: "look", attachments: [
            Attachment(kind: .file, name: "gone.txt", mediaType: nil,
                       fileURL: URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString).txt"), data: nil),
        ])
        #expect(throws: ClaudeEngineError.writeFailed("gone.txt could not be read")) {
            try ClaudeUserLine.line(for: input)
        }
    }

    @Test func bytesAreReadFromTheFileAtSend() throws {
        try withTempFolderSync { folder in
            let url = folder.appendingPathComponent("shot.png")
            let bytes = Data([1, 2, 3, 4])
            try bytes.write(to: url)
            let input = UserInput(text: "look", attachments: [
                Attachment(kind: .image, name: "shot.png", mediaType: "image/png", fileURL: url, data: nil),
            ])
            let blocks = try #require(try Self.content(try ClaudeUserLine.line(for: input)) as? [NSDictionary])
            let source = try #require(blocks.first?["source"] as? NSDictionary)
            #expect(Data(base64Encoded: try #require(source["data"] as? String)) == bytes)
        }
    }

    @Test func emptyTextSendsNoTextBlock() throws {
        let input = UserInput(text: "", attachments: [
            Attachment(kind: .image, name: "a.png", mediaType: "image/png", fileURL: nil, data: Data([1])),
        ])
        let blocks = try #require(try Self.content(try ClaudeUserLine.line(for: input)) as? [NSDictionary])
        #expect(blocks.map { $0["type"] as? String } == ["image"])
    }

    @Test func unreadableFileThrows() {
        let input = UserInput(text: "look", attachments: [
            Attachment(kind: .image, name: "gone.png", mediaType: "image/png",
                       fileURL: URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString).png"), data: nil),
        ])
        #expect(throws: ClaudeEngineError.writeFailed("gone.png could not be read")) {
            try ClaudeUserLine.line(for: input)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func unreadableFileThrowsBeforeWriting() async throws {
        let script = try #require(Bundle.module.url(forResource: "fake-claude-control", withExtension: "sh",
                                                    subdirectory: "Fixtures"))
        try await withTempFolder { folder in
            var environment = ProcessInfo.processInfo.environment
            environment["FAKE_CONTROL"] = "ok"
            environment["FAKE_STDIN_LOG"] = "stdin.log"
            let session = try ClaudeLiveSession(executable: script, arguments: [], environment: environment,
                                                folder: folder, closeGrace: .seconds(2), killGrace: .seconds(2))
            let log = EventLog(session.events)
            let input = UserInput(text: "look", attachments: [
                Attachment(kind: .document, name: "gone.pdf", mediaType: "application/pdf",
                           fileURL: folder.appendingPathComponent("gone.pdf"), data: nil),
            ])
            await #expect(throws: ClaudeEngineError.writeFailed("gone.pdf could not be read")) {
                try await session.send(input)
            }
            let mention = UserInput(text: "look", attachments: [
                Attachment(kind: .file, name: "gone.txt", mediaType: nil,
                           fileURL: folder.appendingPathComponent("gone.txt"), data: nil),
            ])
            await #expect(throws: ClaudeEngineError.writeFailed("gone.txt could not be read")) {
                try await session.send(mention)
            }
            try await session.send(UserInput(text: "next"))
            await session.close()
            #expect(await log.waitUntilFinished())
            let written = (try? String(contentsOf: folder.appendingPathComponent("stdin.log"), encoding: .utf8)) ?? ""
            #expect(written.split(separator: "\n").count == 1)
            #expect(!written.contains("look"))
            #expect(log.events.filter { $0 == .turnStarted(.user) }.count == 1)
        }
    }
}

private func withTempFolderSync(_ body: (URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("shuttle-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try body(folder)
}
