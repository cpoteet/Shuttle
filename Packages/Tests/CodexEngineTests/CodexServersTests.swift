import Foundation
import ShuttleCore
import Synchronization
import Testing
@testable import CodexEngine

@Suite struct CodexServersTests {
    private static let plan: JSONValue = ["update_plan": ["enabled": true]]

    private static func config(_ servers: [String: Bool]) -> [String: CodexServers.Configured] {
        servers.mapValues { CodexServers.Configured(isOn: $0) }
    }

    private static func choices(on: [String] = [], off: [String] = []) -> ToolServerChoices {
        func server(_ id: String, startsOn: Bool) -> ToolServer {
            ToolServer(id: id, name: id, source: .user, startsOn: startsOn)
        }
        var choices = ToolServerChoices()
        for id in on { choices.set(server(id, startsOn: false), on: true) }
        for id in off { choices.set(server(id, startsOn: true), on: false) }
        return choices
    }

    // MARK: - What a thread opens with

    @Test func onlyNamesInTheConfigAreSent() {
        #expect(CodexServers.config(for: Self.choices(on: ["paused"], off: ["vmpal", "gone"]),
                                    config: Self.config(["vmpal": true, "paused": false, "other": true]))
            == ["tools": Self.plan, "mcp_servers": ["vmpal": ["enabled": false], "paused": ["enabled": true]]])
    }

    @Test func appsAreTheirOwnSwitch() {
        #expect(CodexServers.config(for: Self.choices(off: [CodexServers.apps]), config: Self.config(["vmpal": true]))
            == ["tools": Self.plan, "features.apps": false])
    }

    @Test func nothingChosenSendsTodaysConfig() {
        #expect(CodexServers.config(for: nil, config: Self.config(["vmpal": true])) == CodexLiveSession.threadConfig)
        #expect(CodexServers.config(for: ToolServerChoices(), config: Self.config(["vmpal": true])) == CodexLiveSession.threadConfig)
        #expect(CodexServers.config(for: Self.choices(off: ["vmpal"]), config: nil) == CodexLiveSession.threadConfig)
    }

    @Test(arguments: ["thread/start", "thread/resume", "thread/fork"])
    func openSendsIt(method: String) async throws {
        var request = SessionRequest(folder: URL(fileURLWithPath: CodexSessionHarness.folder),
                                     toolServers: Self.choices(off: ["vmpal", "gone"]))
        if method == "thread/resume" { request.resumeSessionID = "old" }
        if method == "thread/fork" { request.copiedSessionID = "old" }
        let harness = try await CodexSessionHarness.open(request) { asked, _ in
            switch asked {
            case "config/read":
                ["result": ["config": ["mcp_servers": ["vmpal": ["command": "secret", "enabled": true]]]]]
            case "thread/fork": ["result": CodexSessionHarness.threadAnswer()]
            default: nil
            }
        }
        let sent = try #require(await harness.request(method))
        #expect(sent["config"] == ["tools": Self.plan, "mcp_servers": ["vmpal": ["enabled": false]]])
        await harness.session.close()
    }

    // MARK: - The list

    private static let status: [JSONValue] = [
        ["name": "vmpal", "pluginId": nil, "authStatus": "unsupported", "tools": ["a": [:], "b": [:]]],
        ["name": "paused", "pluginId": nil, "authStatus": "unsupported", "tools": [:]],
        ["name": "local", "pluginId": nil, "authStatus": "unsupported", "tools": ["a": [:]]],
        ["name": "mail", "pluginId": nil, "authStatus": "notLoggedIn", "tools": [:]],
        ["name": "cua_repl", "pluginId": "computer@x", "authStatus": "unsupported", "tools": ["a": [:]]],
        ["name": "idle", "pluginId": "idle@x", "authStatus": "unsupported", "tools": [:]],
        ["name": "codex_apps", "pluginId": nil, "authStatus": "bearerToken", "tools": ["a": [:], "b": [:], "c": [:]]],
    ]

    private static func servers(states: [String: ToolServer.State] = [:]) -> [String: ToolServer] {
        let list = CodexServers.list(status: status, config: config(["vmpal": true, "paused": false, "local": true, "mail": true]),
                                     home: ["vmpal", "paused", "mail"], states: states)
        return Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
    }

    @Test func theConfigDecidesTheRule() {
        let servers = Self.servers()
        #expect(servers["vmpal"]?.startsOn == true)
        #expect(servers["paused"]?.startsOn == false)
        #expect(servers["paused"]?.canSwitch == true)
        #expect(servers["vmpal"]?.toolCount == 2)
        #expect(servers["paused"]?.toolCount == nil)
        #expect(servers.values.allSatisfy { $0.estimatedTokens == nil })
    }

    @Test func aPluginsServerIsFixed() {
        let servers = Self.servers()
        #expect(servers["cua_repl"]?.canSwitch == false)
        #expect(servers["cua_repl"]?.source == .plugin)
        #expect(servers["cua_repl"]?.startsOn == true)
        #expect(servers["idle"] == nil, "a plugin's server that is off has no tools and can't be switched")
        let apps = servers[CodexServers.apps]
        #expect(apps?.name == "ChatGPT apps")
        #expect(apps?.source == .account)
        #expect(apps?.startsOn == true)
        #expect(apps?.canSwitch == true)
    }

    @Test func aProjectsServerIsNotInTheHomeConfig() {
        let servers = Self.servers()
        #expect(servers["local"]?.source == .project)
        #expect(servers["vmpal"]?.source == .user)
    }

    @Test func namesAndIconsComeFromTheConfigAndTheServer() {
        let configured = CodexServers.configured(in: ["config": ["mcp_servers": [
            "vmpal": ["command": "/Applications/VMPal.app/Contents/x", "args": ["secret"]],
            "openaiDeveloperDocs": ["url": "https://developers.openai.com/mcp?key=secret"], "off": ["enabled": false],
        ]]])
        #expect(!String(describing: configured).contains("secret"))
        let list = CodexServers.list(status: [
            ["name": "event-stream", "pluginId": "r@x", "serverInfo": ["name": "Record & Replay"], "tools": ["a": [:]]],
        ], config: configured ?? [:], home: ["vmpal", "openaiDeveloperDocs", "off"], states: [:])
        #expect(Set(list.map(\.name)) == ["VMPal", "OpenAI Developer Docs", "Off", "Record & Replay"])
        #expect(list.first { $0.id == "vmpal" }?.icon == .app(path: "/Applications/VMPal.app"))
        #expect(list.first { $0.id == "openaiDeveloperDocs" }?.icon == .site("developers.openai.com"))
        #expect(CodexServers.configured(in: nil) == nil)
        #expect(CodexServers.configured(in: ["config": [:]]) == [:])
    }

    @Test func startupDecidesTheState() {
        let servers = Self.servers(states: ["vmpal": .failed("No such file"), "local": .connecting])
        #expect(servers["vmpal"]?.state == .failed("No such file"))
        #expect(servers["local"]?.state == .connecting)
        #expect(servers["mail"]?.state == .needsSignIn)
        #expect(servers["cua_repl"]?.state == .ready)
    }

    @Test func aConfigServerTheStatusLeavesOutIsStillListed() {
        let list = CodexServers.list(status: [], config: Self.config(["vmpal": true]), home: ["vmpal"], states: [:])
        #expect(list.map(\.id) == ["vmpal"])
    }

    // MARK: - From a session

    @Test func aSessionSaysWhatItsServersDo() async throws {
        let request = SessionRequest(folder: URL(fileURLWithPath: CodexSessionHarness.folder),
                                     toolServers: Self.choices(off: ["mail"]))
        let harness = try await CodexSessionHarness.open(request) { asked, _ in
            switch asked {
            case "config/read": ["result": ["config": ["mcp_servers": [
                "vmpal": ["command": "secret"], "paused": ["enabled": false], "local": [:], "mail": [:],
            ]]]]
            case "mcpServerStatus/list": ["result": ["data": .array(Self.status)]]
            default: nil
            }
        }
        for (name, fields) in [("vmpal", ["status": "failed", "error": "MCP client for `vmpal` failed to start: see https://x.test/?key=1 now\nmore"]),
                               ("local", ["status": "starting"])] as [(String, [String: JSONValue])] {
            harness.notify("mcpServer/startupStatus/updated", fields.merging(["name": .string(name)]) { $1 })
        }
        try await Task.sleep(for: .milliseconds(100))
        let servers = try #require(try await harness.session.toolServers())
        #expect(Set(servers.map(\.id)) == ["vmpal", "local", "cua_repl", CodexServers.apps])
        #expect(servers.first { $0.id == "vmpal" }?.state == .failed("see … now"))
        #expect(servers.first { $0.id == "local" }?.state == .connecting)
        let asked = try #require(await harness.request("mcpServerStatus/list"))
        #expect(asked == ["threadId": .string(CodexSessionHarness.threadID), "limit": 100, "detail": "toolsAndAuthOnly"])

        harness.notify("mcpServer/startupStatus/updated", ["name": "local", "status": "ready"])
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await harness.session.toolServers()?.first { $0.id == "local" }?.state == .ready)
        harness.notify("mcpServer/startupStatus/updated",
                       ["name": "local", "status": "failed", "failureReason": "reauthenticationRequired"])
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await harness.session.toolServers()?.first { $0.id == "local" }?.state == .needsSignIn)
        await harness.session.close()
    }

    @Test func aSubagentsServersAreItsOwn() async throws {
        let harness = try await CodexSessionHarness.open(answers: { asked, _ in
            switch asked {
            case "config/read": ["result": ["config": ["mcp_servers": ["vmpal": [:]]]]]
            case "mcpServerStatus/list": ["result": ["data": .array(Self.status)]]
            default: nil
            }
        })
        harness.notify("mcpServer/startupStatus/updated", ["name": "vmpal", "status": "ready"])
        for status in ["starting", "failed"] {
            harness.transport.send(["method": "mcpServer/startupStatus/updated",
                                    "params": ["threadId": "another", "name": "vmpal", "status": .string(status)]])
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await harness.session.toolServers()?.first { $0.id == "vmpal" }?.state == .ready)
        await harness.session.close()
    }

    @Test func aSideQuestionLeavesOutAServerThatIsGone() async throws {
        let isGone = Mutex(false)
        let config: @Sendable () -> [String: JSONValue] = {
            let servers: JSONValue = isGone.withLock { $0 } ? [:] : ["vmpal": [:]]
            return ["result": ["config": ["mcp_servers": servers]]]
        }
        let connections = (0..<2).map { _ in
            ScriptedTransport { method, _ in
                method == "thread/fork" ? ["error": ["code": -32600, "message": "seen"]] : ["result": [:]]
            }
        }
        let scratch = CodexScratchThread {
            CodexConnection(transport: connections[isGone.withLock { $0 } ? 1 : 0], requestTimeout: .seconds(5))
        }
        let request = SessionRequest(folder: URL(fileURLWithPath: CodexSessionHarness.folder),
                                     toolServers: Self.choices(off: ["vmpal"]))
        let harness = try await CodexSessionHarness.open(request, scratch: scratch) { method, _ in
            method == "config/read" ? config() : nil
        }
        for gone in [false, true] {
            isGone.withLock { $0 = gone }
            _ = try? await harness.session.askSideQuestion("why?", after: [])
        }
        var written: [JSONValue] = []
        for connection in connections { written += await connection.written }
        let forks: [JSONValue?] = written.filter { $0["method"] == "thread/fork" }.map { $0["params"]?["config"] }
        let off: JSONValue = ["tools": Self.plan, "mcp_servers": ["vmpal": ["enabled": false]]]
        let plain: JSONValue = ["tools": Self.plan]
        #expect(forks == [off, plain])
        await harness.session.close()
    }

    @Test func theFullListAsksWithoutAThread() async throws {
        let transport = ScriptedTransport { method, params in
            switch method {
            case "config/read":
                let isProject = params["cwd"]?.stringValue == "/tmp/project"
                let own: JSONValue = ["vmpal": ["command": "secret"]]
                return ["result": ["config": ["mcp_servers": isProject ? ["vmpal": [:], "local": [:]] : own]]]
            case "mcpServerStatus/list": return ["result": ["data": .array(Self.status)]]
            default: return ["result": [:]]
            }
        }
        let engine = CodexEngine(transport: { _ in transport })
        let list = try await engine.toolServers(in: URL(fileURLWithPath: "/tmp/project"))
        #expect(!list.accountServersAreOff)
        #expect(list.servers.first { $0.id == "local" }?.source == .project)
        #expect(list.servers.first { $0.id == "vmpal" }?.source == .user)
        #expect(!String(describing: list).contains("secret"))
        let asked = await transport.written.filter { $0["method"] == "mcpServerStatus/list" }
        #expect(asked.map { $0["params"] } == [["limit": 100, "detail": "toolsAndAuthOnly"]])
    }
}
