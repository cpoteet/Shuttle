import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#signing-in-to-a-tool-server
enum ClaudeSignIn {
    static let requestIDPrefix = "shuttle-sign-in-"

    struct Page: Equatable {
        /// nil when the CLI needs nothing from the user.
        let address: URL?
        /// False for a connector: claude.ai takes the answer, and the CLI hears nothing of it.
        let reportsBack: Bool

        init(_ payload: JSONValue?) {
            address = payload?["authUrl"]?.stringValue.flatMap(URL.init(string:))
            reportsBack = payload?["callbackExpected"]?.boolValue ?? false
        }
    }

    static func requestLine(id: String, server: String) throws -> Data {
        try ClaudeControl.requestLine(id: id, request: ["subtype": "mcp_authenticate", "serverName": .string(server)])
    }

    static func reconnectLine(id: String, server: String) throws -> Data {
        try ClaudeControl.requestLine(id: id, request: ["subtype": "mcp_reconnect", "serverName": .string(server)])
    }
}
