import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#the-first-message-waits-for-the-tools
enum ClaudeServers {
    static let requestIDPrefix = "shuttle-servers-"

    static func requestLine(id: String) throws -> Data {
        try ClaudeControl.requestLine(id: id, request: ["subtype": "mcp_status"])
    }

    /// Whether a server is still connecting; one that failed or needs a sign-in is not.
    static func areConnecting(_ payload: JSONValue?) -> Bool {
        (payload?["mcpServers"]?.arrayValue ?? []).contains { $0["status"]?.stringValue == "pending" }
    }
}

/// Each server's `status` alone: the reply also holds its configuration, which can name secrets.
struct NarrowServersReply: Decodable {
    let value: JSONValue

    init(from decoder: Decoder) throws {
        let servers = try decoder.container(keyedBy: CodingKeys.self)
            .lossyArray(of: Server.self, forKey: .mcpServers)?.elements ?? []
        value = ["mcpServers": .array(servers.map { ["status": .string($0.status)] })]
    }

    private struct Server: Decodable { let status: String }

    enum CodingKeys: String, CodingKey { case mcpServers }
}
