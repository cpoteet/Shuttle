import Foundation
import Testing
@testable import ShuttleCore

@Suite struct ToolServerIdentityTests {
    @Test(arguments: [
        ("context7", ["Context7", "Context7"], nil, "Context7"),
        ("vmpal", ["vmpal"], "/Applications/VMPal.app", "VMPal"),
        ("vmpal-c628b481-cd81-4141-a9ce-38b0e245f5a7", ["vmpal"], "/Applications/VMPal.app", "VMPal (c628b481)"),
        ("node_repl", ["rmcp"], "/Applications/ChatGPT.app", "Node REPL"),
        ("computer-use", [], nil, "Computer Use"),
        ("openaiDeveloperDocs", ["openai-docs-mcp"], nil, "OpenAI Developer Docs"),
        ("event-stream", ["Record & Replay"], nil, "Record & Replay"),
        ("mobbin", ["mobbin"], nil, "Mobbin"),
        ("github", ["github-mcp-server"], nil, "GitHub"),
        ("my_api_tools", [], nil, "My API Tools"),
        ("XcodeBuildMCP", [], nil, "Xcode Build MCP"),
        ("Linear", ["linear mcp"], nil, "Linear"),
        ("-", [], nil, "-"),
    ] as [(String, [String], String?, String)])
    func aNameReadsLikeOne(id: String, reported: [String], app: String?, shown: String) {
        #expect(ToolServer.shownName(id: id, reported: reported, app: app) == shown)
    }

    @Test(arguments: [
        ("api.monarch.com", ToolServerIcon.site("monarch.com")), ("www.siolon.com", .site("siolon.com")),
        ("mcp.tripsy.app", .site("tripsy.app")), ("public-api.wordpress.com", .site("wordpress.com")),
        ("tools.example.vercel.app", .site("tools.example.vercel.app")), ("api.anthropic.com", .site("anthropic.com")),
        ("gmailmcp.googleapis.com", .site("gmailmcp.googleapis.com")),
        ("127.0.0.1", nil), ("[::1]", nil), ("localhost", nil), ("server.local", nil), ("intranet", nil), ("", nil),
        ("api.com", .site("api.com")),
    ] as [(String, ToolServerIcon?)])
    func aHostLeadsToItsCompanysSite(host: String, icon: ToolServerIcon?) {
        #expect(ToolServerIcon.of(host: host) == icon)
    }

    @Test func aCommandInAnAppHasTheApp() {
        #expect(ToolServerIcon.app(inCommand: "/Applications/VMPal.app/Contents/Helpers/A.app/Contents/MacOS/x")
            == "/Applications/VMPal.app")
        #expect(ToolServerIcon.app(inCommand: "./Codex Computer Use.app/Contents/x") == nil)
        #expect(ToolServerIcon.app(inCommand: "/usr/bin/python3") == nil)
        #expect(ToolServerIcon.app(inCommand: "/tmp/not.application/x") == nil)
    }
}
