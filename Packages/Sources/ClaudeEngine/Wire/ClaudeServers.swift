import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#the-first-message-waits-for-the-tools
enum ClaudeServers {
    static let requestIDPrefix = "shuttle-servers-"
    /// For a question whose answer only its caller reads.
    static let listRequestIDPrefix = "shuttle-server-list-"

    static func requestLine(id: String) throws -> Data {
        try ClaudeControl.requestLine(id: id, request: ["subtype": "mcp_status"])
    }

    /// Whether a server is still connecting; one that failed or needs a sign-in is not.
    static func areConnecting(_ payload: JSONValue?) -> Bool {
        (payload?["mcpServers"]?.arrayValue ?? []).contains { $0["status"]?.stringValue == "pending" }
    }

    static func connectorNames(_ payload: JSONValue?) -> [String] {
        (payload?["mcpServers"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }
            .filter(ClaudeServerChoices.isConnector)
    }
}

/// Of each server what Shuttle shows: the reply also holds its configuration, which can name secrets.
struct NarrowServersReply: Decodable {
    let value: JSONValue

    init(from decoder: Decoder) throws {
        let servers = try decoder.container(keyedBy: CodingKeys.self)
            .lossyArray(of: Server.self, forKey: .mcpServers)?.elements ?? []
        value = ["mcpServers": .array(servers.map(\.value))]
    }

    private struct Server: Decodable {
        let name: String?
        let status: String
        let source: String?
        let error: String?
        let toolNames: [String]
        /// What the server calls itself, and where its icon comes from.
        let titles: [String]
        let image: String?
        let host: String?
        let app: String?

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = container.lenient(String.self, forKey: .name)
            status = try container.decode(String.self, forKey: .status)
            source = container.lenient(String.self, forKey: .source)
            error = container.lenient(String.self, forKey: .error).flatMap(ToolServer.safeLine)
            toolNames = container.lossyArray(of: Tool.self, forKey: .tools)?.elements.map(\.name) ?? []
            let info = container.lenient(Info.self, forKey: .serverInfo)
            titles = [info?.title, info?.name].compactMap { $0 }
            image = info?.image
            let config = container.lenient(Config.self, forKey: .config)
            host = (info?.websiteUrl ?? config?.url).flatMap { URL(string: $0)?.host() }
                .flatMap { ToolServerIcon.of(host: $0) == nil ? nil : $0 }
            app = config?.command.flatMap(ToolServerIcon.app(inCommand:))
        }

        var value: JSONValue {
            var object = ["name": name, "status": status, "source": source, "error": error, "image": image,
                          "host": host, "app": app]
                .compactMapValues { $0.map(JSONValue.string) }
            if !titles.isEmpty { object["titles"] = .array(titles.map(JSONValue.string)) }
            if !toolNames.isEmpty { object["toolNames"] = .array(toolNames.map(JSONValue.string)) }
            return .object(object)
        }

        private struct Tool: Decodable { let name: String }
        private struct Config: Decodable { let url: String?, command: String? }
        private struct Info: Decodable {
            let name: String?, title: String?, websiteUrl: String?
            private let icons: [Icon]?

            private struct Icon: Decodable { let src: String, mimeType: String? }

            var image: String? {
                let icons = (icons ?? []).filter { $0.src.hasPrefix("https://") }
                return (icons.first { $0.mimeType != "image/svg+xml" } ?? icons.first)?.src
            }
        }
        private enum CodingKeys: String, CodingKey { case name, status, source, error, tools, serverInfo, config }
    }

    enum CodingKeys: String, CodingKey { case mcpServers }
}
