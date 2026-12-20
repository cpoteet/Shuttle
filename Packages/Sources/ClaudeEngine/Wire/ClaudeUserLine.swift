import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#attachments-on-the-wire
enum ClaudeUserLine {
    /// One line ending in a newline; throws `writeFailed` when an attachment's bytes can't be read.
    static func line(for input: UserInput) throws -> Data {
        let content: JSONValue = input.attachments.isEmpty ? .string(input.text) : .array(try blocks(for: input))
        let message: JSONValue = [
            "type": "user",
            "message": ["role": "user", "content": content],
            "uuid": .string(input.id.uuidString.lowercased()),
        ]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var line = try encoder.encode(message)
        line.append(0x0A)
        return line
    }

    private static func blocks(for input: UserInput) throws -> [JSONValue] {
        let mentions = try input.attachments.filter { $0.kind == .file }.map { attachment in
            guard let path = attachment.fileURL?.standardizedFileURL.path,
                  FileManager.default.isReadableFile(atPath: path) else {
                throw ClaudeEngineError.writeFailed("\(attachment.name) could not be read")
            }
            return "@\"" + path + "\""
        }
        var blocks: [JSONValue] = []
        for attachment in input.attachments where attachment.kind == .image {
            blocks.append(["type": "image", "source": try source(attachment, defaultType: "image/png")])
        }
        for attachment in input.attachments where attachment.kind == .document {
            blocks.append(["type": "document", "source": try source(attachment, defaultType: "application/pdf")])
        }
        let text = ([input.text].filter { !$0.isEmpty } + mentions).joined(separator: "\n")
        if !text.isEmpty { blocks.append(["type": "text", "text": .string(text)]) }
        return blocks
    }

    private static func source(_ attachment: Attachment, defaultType: String) throws -> JSONValue {
        [
            "type": "base64",
            "media_type": .string(attachment.mediaType ?? defaultType),
            "data": .string(try bytes(of: attachment).base64EncodedString()),
        ]
    }

    private static func bytes(of attachment: Attachment) throws -> Data {
        if let data = attachment.data { return data }
        guard let url = attachment.fileURL, let data = try? Data(contentsOf: url) else {
            throw ClaudeEngineError.writeFailed("\(attachment.name) could not be read")
        }
        return data
    }
}
