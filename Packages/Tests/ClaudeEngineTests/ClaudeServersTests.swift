import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@Suite struct ClaudeServersTests {
    /// The recorded reply as it comes out of the decoder.
    private static func payload() throws -> JSONValue {
        let url = try #require(Bundle.module.url(forResource: "claude-mcp-status", withExtension: "json",
                                                 subdirectory: "Fixtures"))
        let reply = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "\n", with: "")
        let line = #"{"type":"control_response","response":{"subtype":"success","request_id":"shuttle-server-list-1","response":"#
            + reply + "}}"
        guard case .controlResponse(_, .success(let payload?))? = ClaudeWireEvent.decode(Data(line.utf8)) else {
            throw ClaudeEngineError.catalogUnavailable
        }
        return payload
    }

    private static func servers(instructions: [String: Int] = [:]) throws -> [String: ToolServer] {
        let list = ClaudeToolServers.list(from: try payload(), instructionTokens: instructions)
        return Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
    }

    @Test func eachSourceHasItsRule() throws {
        let servers = try Self.servers()
        func rule(_ id: String) -> [String] {
            guard let server = servers[id] else { return [] }
            return [server.name, server.source.rawValue, server.startsOn ? "on" : "off",
                    server.staysOnUnchosen ? "stays" : "", server.canSwitch ? "switch" : ""]
        }
        #expect(rule("scratch") == ["Scratch", "project", "on", "", "switch"])
        #expect(rule("context7") == ["Context7", "user", "on", "", "switch"])
        #expect(rule("plugin:mobbin:mobbin") == ["Mobbin", "plugin", "on", "", "switch"])
        #expect(rule("claude-artifacts") == ["Artifacts", "agent", "off", "stays", "switch"])
        #expect(rule("claude.ai Gmail") == ["Gmail", "account", "off", "", "switch"])
        #expect(servers["shuttle"] == nil)
    }

    @Test func eachServerHasItsIcon() throws {
        let line = #"{"type":"control_response","response":{"subtype":"success","request_id":"shuttle-server-list-1","response":"#
            + #"{"mcpServers":[{"name":"vmpal","status":"connected","source":"user","serverInfo":{"name":"vmpal"},"#
            + #""config":{"type":"stdio","command":"/Applications/VMPal.app/Contents/x","args":["secret"]}},"#
            + #"{"name":"claude.ai Monarch","status":"connected","source":"claudeai","serverInfo":{"name":"Monarch Money"},"#
            + #""config":{"url":"https://api.monarch.com/secret?key=secret"}},"#
            + #"{"name":"context7","status":"connected","source":"user","serverInfo":{"name":"Context7","websiteUrl":"https://context7.com","#
            + #""icons":[{"src":"https://context7.com/a.svg","mimeType":"image/svg+xml"},{"src":"https://context7.com/a.png"}]}}]}}}"#
        guard case .controlResponse(_, .success(let payload))? = ClaudeWireEvent.decode(Data(line.utf8)) else {
            Issue.record("not a reply")
            return
        }
        #expect(!String(describing: payload).contains("secret"))
        let servers = ClaudeToolServers.list(from: payload)
        #expect(servers.map(\.name) == ["VMPal", "Monarch", "Context7"])
        #expect(servers.map(\.icon) == [.app(path: "/Applications/VMPal.app"), .site("monarch.com"),
                                        .image(try #require(URL(string: "https://context7.com/a.png")))])
        #expect(ClaudeToolServers.publishing.icon == .site("claude.ai"))
    }

    // MARK: - Connectors turned off

    @Test(arguments: [
        ("{\n  \"a\": 1,\n  \"disableClaudeAiConnectors\": true,\n  \"b\": [1, 2]\n}\n", "{\n  \"a\": 1,\n  \"b\": [1, 2]\n}\n"),
        ("{\n  \"a\": 1,\n  \"disableClaudeAiConnectors\": true\n}\n", "{\n  \"a\": 1\n}\n"),
        ("{\"disableClaudeAiConnectors\":true}", "{}"),
        ("{\"a\":{\"disableClaudeAiConnectors\":true}}", nil), ("{\"a\": 1}", nil), ("not json", nil), ("", nil),
    ] as [(String, String?)])
    func onlyTheKeyIsTakenOut(text: String, edited: String?) {
        #expect(ClaudeConnectorSetting.removing(from: text) == edited)
    }

    @Test func turningConnectorsOnEditsTheFileThroughItsLink() async throws {
        try await withTempFolder { root in
            let file = root.appendingPathComponent("real.json"), link = root.appendingPathComponent("settings.json")
            try Data("{\"disableClaudeAiConnectors\": true, \"model\": \"opus\"}".utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
            let engine = ClaudeEngine(projectsRoot: root, tasksRoot: root, settingsFile: link)
            try await engine.turnOnAccountServers(exceptInTerminal: false)
            #expect(try String(contentsOf: file, encoding: .utf8) == "{\"model\": \"opus\"}")
            #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == file.path)
            await #expect(throws: ClaudeConnectorSetting.NotThere()) { try await engine.turnOnAccountServers(exceptInTerminal: false) }
        }
    }

    @Test(arguments: [
        (nil, "export ENABLE_CLAUDEAI_MCP_SERVERS=false\n"), ("", "export ENABLE_CLAUDEAI_MCP_SERVERS=false\n"),
        ("alias a=b", "alias a=b\nexport ENABLE_CLAUDEAI_MCP_SERVERS=false\n"),
        ("alias a=b\n", "alias a=b\nexport ENABLE_CLAUDEAI_MCP_SERVERS=false\n"),
        ("export ENABLE_CLAUDEAI_MCP_SERVERS=false\nalias a=b", "export ENABLE_CLAUDEAI_MCP_SERVERS=false\nalias a=b"),
        ("# export ENABLE_CLAUDEAI_MCP_SERVERS=false\n",
         "# export ENABLE_CLAUDEAI_MCP_SERVERS=false\nexport ENABLE_CLAUDEAI_MCP_SERVERS=false\n"),
    ] as [(String?, String)])
    func terminalKeepsConnectorsOutByOneLine(before: String?, after: String) async throws {
        try await withTempFolder { home in
            let profile = home.appendingPathComponent(".zshrc"), settings = home.appendingPathComponent("settings.json")
            if let before { try Data(before.utf8).write(to: profile) }
            try Data("{\"disableClaudeAiConnectors\": true}".utf8).write(to: settings)
            let engine = ClaudeEngine(projectsRoot: home, tasksRoot: home, settingsFile: settings, home: home)
            try await engine.turnOnAccountServers(exceptInTerminal: true)
            #expect(try String(contentsOf: profile, encoding: .utf8) == after)
            #expect(try String(contentsOf: settings, encoding: .utf8) == "{}")
        }
    }

    @Test func theProfileStaysAsItIsWhenConnectorsCannotBeTurnedOn() async throws {
        try await withTempFolder { home in
            let settings = home.appendingPathComponent("settings.json")
            try Data("{}".utf8).write(to: settings)
            let engine = ClaudeEngine(projectsRoot: home, tasksRoot: home, settingsFile: settings, home: home)
            await #expect(throws: ClaudeConnectorSetting.NotThere()) { try await engine.turnOnAccountServers(exceptInTerminal: true) }
            #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".zshrc").path))
        }
    }

    @Test func terminalIsOnlyOfferedWhereItsProfileIsKnown() async throws {
        try await withTempFolder { home in
            #expect(ClaudeTerminalSetting(home: home, shell: "/bin/zsh").startupFile()?.lastPathComponent == ".zshrc")
            #expect(ClaudeTerminalSetting(home: home, shell: "/opt/homebrew/bin/fish").startupFile() == nil)
            try Data("export ZDOTDIR=~/.config/zsh".utf8).write(to: home.appendingPathComponent(".zshenv"))
            #expect(ClaudeTerminalSetting(home: home, shell: "/bin/zsh").startupFile() == nil)
        }
    }

    @Test func eachStatusHasItsState() throws {
        let servers = try Self.servers()
        #expect(servers["scratch"]?.state == .ready)
        #expect(servers["claude.ai Siolon"]?.state == .connecting)
        #expect(servers["plugin:mobbin:mobbin"]?.state == .needsSignIn)
        #expect(servers["broken"]?.state == .failed("Connection closed"))
        #expect(servers["paused"]?.state == .offInAgent)
        #expect(servers["paused"]?.canSwitch == false)
        #expect(servers["scratch"]?.toolCount == 1)
        #expect(servers["claude.ai Siolon"]?.toolCount == nil)
    }

    @Test func nothingElseIsKept() throws {
        let kept = String(describing: try Self.payload())
        for secret in ["secret", "http", "Authorization", "command", "/private/tool", "127.0.0.1"] {
            #expect(!kept.contains(secret), "\(secret) was kept")
        }
        #expect(kept.contains("Gmail"))
    }

    @Test(arguments: [
        ("401 from https://x.test/?token=abc\nstack", "401 from …"),
        ("TypeError dialing https://127.0.0.1:9[redacted]?token=REDACTED (ECONNREFUSED)", "TypeError dialing … (ECONNREFUSED)"),
        ("  Connection closed  ", "Connection closed"),
        (String(repeating: "x", count: 500), String(repeating: "x", count: 200)),
    ])
    func anErrorIsOneSafeLine(raw: String, shown: String) {
        #expect(ToolServer.safeLine(raw) == shown)
    }

    @Test func anEmptyErrorIsNone() { #expect(ToolServer.safeLine(" \n ") == nil) }

    @Test func theEstimate() throws {
        let names = ["mcp__claude_ai_Gmail__a", "mcp__claude_ai_Gmail__bb"].map { $0.count + 1 }.reduce(0, +)
        let expected = Int((Double(names) * 0.6).rounded())
        #expect(try Self.servers()["claude.ai Gmail"]?.estimatedTokens == expected)
        #expect(try Self.servers(instructions: ["claude.ai Gmail": 59])["claude.ai Gmail"]?.estimatedTokens == expected + 59)
        #expect(try Self.servers()["claude-artifacts"]?.estimatedTokens == 7900)
        #expect(try Self.servers()["broken"]?.estimatedTokens == nil)
    }

    @Test func aListWithoutPublishingStillOffersIt() {
        let empty = ToolServerList.claude(from: ["mcpServers": []], connectorsAreOff: false)
        #expect(empty.servers.map(\.name) == ["Artifacts"])
        #expect(!empty.accountServersAreOff)
    }

    @Test func connectorsTurnedOffIsSaid() throws {
        let line = #"{"type":"control_response","response":{"subtype":"success","request_id":"shuttle-settings-1","response":"#
            + #"{"effective":{"disableClaudeAiConnectors":true,"env":{"KEY":"secret"}}}}}"#
        guard case .controlResponse(_, .success(let payload))? = ClaudeWireEvent.decode(Data(line.utf8)) else {
            Issue.record("not a reply")
            return
        }
        #expect(ClaudeSettings.turnsConnectorsOff(payload))
        #expect(!ClaudeSettings.turnsConnectorsOff(["effective": ["fastMode": true]]))
        #expect(!String(describing: payload).contains("secret"))
        #expect(ToolServerList.claude(from: nil, connectorsAreOff: true).accountServersAreOff)
    }

    // MARK: - Asking a real process

    @Test func theListsLaunch() throws {
        let request = SessionRequest(folder: URL(fileURLWithPath: "/tmp/project"))
        let args = ClaudeArguments.build(request, purpose: .servers, newSessionID: "abc", extra: [])
        let flag = try #require(args.firstIndex(of: "--settings"))
        #expect(args[flag + 1] == #"{"disableAllHooks":true}"#)
        #expect(args.contains("--no-session-persistence"))
        #expect(!args.contains("--strict-mcp-config"))
        let environment = ClaudeEngine.launchEnvironment(["ENABLE_CLAUDEAI_MCP_SERVERS": "false"], purpose: .servers,
                                                         servers: ClaudeServerChoices(request))
        #expect(environment["ENABLE_CLAUDEAI_MCP_SERVERS"] == nil)
        #expect(environment["CLAUDE_CODE_ARTIFACT"] == "1")
    }

    /// Answers `mcp_status` with the lines of `$FAKE_LISTS` in order, the last one again and again.
    private static let script = #"""
        #!/bin/sh
        echo run >> "$FAKE_RUNS"
        asked=0
        total=$(wc -l < "$FAKE_LISTS")
        while IFS= read -r line; do
            id=$(printf '%s' "$line" | sed -n 's/.*"request_id":"\([^"]*\)".*/\1/p')
            answer='{}'
            case "$line" in
                *mcp_status*)
                    if [ "$asked" -lt "$total" ]; then asked=$((asked + 1)); fi
                    answer=$(sed -n "${asked}p" "$FAKE_LISTS") ;;
            esac
            printf '{"type":"control_response","response":{"subtype":"success","request_id":"%s","response":%s}}\n' "$id" "$answer"
        done
        """#

    @Test(.timeLimit(.minutes(1)))
    func theListWaitsForConnectorsToBeNamedAndToConnect() async throws {
        func list(_ entries: String...) -> String { #"{"mcpServers":["# + entries.joined(separator: ",") + "]}" }
        let own = #"{"name":"own","status":"connected","source":"user","tools":[{"name":"t"}]}"#
        let lists = [list(), list(own), list(own, #"{"name":"claude.ai Gmail","status":"pending","source":"claudeai"}"#),
                     list(own, #"{"name":"claude.ai Gmail","status":"connected","source":"claudeai","tools":[{"name":"t"}]}"#)]
        try await withTempFolder { root in
            let script = root.appendingPathComponent("claude.sh")
            try Self.script.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            let answers = root.appendingPathComponent("lists")
            try (lists.joined(separator: "\n") + "\n").write(to: answers, atomically: true, encoding: .utf8)
            let engine = ClaudeEngine(locator: CLILocator(shell: NoLoginShell()), executableOverride: script,
                                      extraEnvironment: ["FAKE_LISTS": answers.path,
                                                         "FAKE_RUNS": root.appendingPathComponent("runs").path],
                                      projectsRoot: root, tasksRoot: root)
            let read = try await engine.toolServers(in: root)
            #expect(Set(read.servers.map(\.name)) == ["Own", "Gmail", "Artifacts"])
            #expect(read.servers.allSatisfy { $0.state == .ready })
        }
    }
}
