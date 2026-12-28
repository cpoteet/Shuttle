import Foundation
import ShuttleCore
import Testing
@testable import CodexEngine

/// Shapes from Codex 0.180.0 with the Sites plugin 1.1.7.
@Suite struct CodexSiteTests {
    private static let address = "https://example-site.example.chatgpt.site"

    private static func outputs(_ tool: String, server: String = "codex_apps", itemStatus: String = "completed",
                                deployment: String = "succeeded", url: JSONValue = .string(address)) throws
        -> [ToolOutput] {
        try #require(CodexItems.results([
            "id": "exec-1", "type": "mcpToolCall", "server": .string(server), "tool": .string(tool),
            "status": .string(itemStatus), "error": .null,
            "result": ["content": [["type": "text", "text": .string("Site URL: \(address)")]],
                       "structuredContent": ["id": "d", "title": "Example site", "type": "publish",
                                             "status": .string(deployment), "url": url]],
        ]).first).outputs
    }

    @Test(arguments: ["sites.save_version_and_deploy_private", "sites.deploy_private_site_version",
                      "sites.deploy_site_version", "sites.get_deployment_status"])
    func aPublishedSiteIsAPage(tool: String) throws {
        let url = try #require(URL(string: Self.address))
        #expect(try Self.outputs(tool) == [.page(url, title: "Example site")])
    }

    @Test func aSiteThatIsNotUpYetHandsNothingOver() throws {
        let tool = "sites.deploy_site_version"
        #expect(try Self.outputs(tool, deployment: "publishing") == [])
        #expect(try Self.outputs(tool, itemStatus: "failed") == [])
        #expect(try Self.outputs(tool, url: .null) == [])
        #expect(try Self.outputs(tool, url: "javascript:alert(1)") == [])
    }

    @Test func otherToolsHandNothingOver() throws {
        #expect(try Self.outputs("sites.get_site") == [])
        #expect(try Self.outputs("sites.deploy_site_version", server: "another") == [])
    }
}
