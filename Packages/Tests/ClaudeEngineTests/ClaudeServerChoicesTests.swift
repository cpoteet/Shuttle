import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@Suite struct ClaudeServerChoicesTests {
    private let folder = URL(fileURLWithPath: "/tmp/project")

    static func choices(on: [String] = [], off: [String] = []) -> ToolServerChoices {
        func server(_ id: String, startsOn: Bool) -> ToolServer {
            ToolServer(id: id, name: id, source: .user, startsOn: startsOn)
        }
        var choices = ToolServerChoices()
        for id in on { choices.set(server(id, startsOn: false), on: true) }
        for id in off { choices.set(server(id, startsOn: true), on: false) }
        return choices
    }

    private func settings(_ request: SessionRequest, purpose: ClaudeLiveSession.Purpose = .session) throws -> [JSONValue] {
        let args = ClaudeArguments.build(request, purpose: purpose, newSessionID: "abc", extra: [])
        return try args.indices.filter { args[$0] == "--settings" }.map {
            try JSONDecoder().decode(JSONValue.self, from: Data(args[$0 + 1].utf8))
        }
    }

    // MARK: - Arguments

    @Test func oneSettingsValue() throws {
        let request = SessionRequest(folder: folder, hasNoFolder: true,
                                     toolServers: Self.choices(on: ["claude.ai Gmail"], off: ["context7"]),
                                     offToolServers: ["claude.ai Siolon", "context7", ClaudeServerChoices.publishing])
        #expect(try settings(request) == [[
            "permissions": ["allow": ["WebSearch", "WebFetch"]],
            "deniedMcpServers": [["serverName": "claude.ai Siolon"], ["serverName": "context7"]],
        ]])
    }

    @Test func nothingDeniedAddsNoFlag() throws {
        for toolServers in [nil, ToolServerChoices(), Self.choices(on: ["claude.ai Gmail"])] {
            #expect(try settings(SessionRequest(folder: folder, toolServers: toolServers)).isEmpty)
        }
    }

    @Test func connectorsThatAreNotFetchedNeedNoDenial() throws {
        let request = SessionRequest(folder: folder, toolServers: Self.choices(off: ["context7"]),
                                     offToolServers: ["claude.ai Siolon"])
        #expect(try settings(request) == [["deniedMcpServers": [["serverName": "context7"]]]])
    }

    @Test func aReadingDeniesNothing() throws {
        let request = SessionRequest(folder: folder, toolServers: Self.choices(off: ["context7"]))
        #expect(try settings(request, purpose: .catalog).isEmpty)
        #expect(try settings(request, purpose: .mode) == [["disableAllHooks": true]])
    }

    // MARK: - Environment

    private func environment(_ choices: ToolServerChoices?, purpose: ClaudeLiveSession.Purpose = .session,
                             inherited: [String: String] = [:]) -> [String: String] {
        ClaudeEngine.launchEnvironment(inherited, purpose: purpose,
                                       servers: ClaudeServerChoices(SessionRequest(folder: folder, toolServers: choices)))
    }

    private static let fetch = "ENABLE_CLAUDEAI_MCP_SERVERS"
    private static let artifact = "CLAUDE_CODE_ARTIFACT"

    @Test func noConnectorMeansNoneFetched() {
        for choices in [nil, ToolServerChoices(), Self.choices(off: ["context7"])] {
            #expect(environment(choices)[Self.fetch] == "false")
        }
        let gmail = Self.choices(on: ["claude.ai Gmail"])
        #expect(environment(gmail, inherited: [Self.fetch: "false"])[Self.fetch] == nil)
        for purpose in [ClaudeLiveSession.Purpose.catalog, .defaults, .mode] {
            #expect(environment(gmail, purpose: purpose)[Self.fetch] == "false")
        }
    }

    @Test func publishingFollowsTheChoice() {
        let on = Self.choices(on: [ClaudeServerChoices.publishing])
        #expect(environment(nil)[Self.artifact] == "1")
        #expect(environment(on)[Self.artifact] == "1")
        var kept = ToolServerChoices.unchosen
        kept.set(ToolServer(id: "context7", name: "c", source: .user, startsOn: true), on: false)
        #expect(environment(kept)[Self.artifact] == "1", "a session from before keeps it with its first change")
        kept.set(ClaudeToolServers.publishing, on: false)
        #expect(environment(kept)[Self.artifact] == nil)
        #expect(environment(ToolServerChoices(), inherited: [Self.artifact: "1"])[Self.artifact] == nil)
        for purpose in [ClaudeLiveSession.Purpose.catalog, .defaults, .mode] {
            #expect(environment(on, purpose: purpose, inherited: [Self.artifact: "1"])[Self.artifact] == nil)
        }
    }

    // MARK: - A connector nobody has seen

    /// Names its connectors from the second question on, without `claude.ai New` where that is denied.
    private static let script = #"""
        #!/bin/sh
        n=1
        while [ -e "$FAKE_LOGS/args$n" ]; do n=$((n + 1)); done
        printf '%s\n' "$@" > "$FAKE_LOGS/args$n"
        asked=0
        list='{"name":"claude.ai Gmail","status":"connected","source":"claudeai"}'
        case "$*" in
            *'claude.ai New'*) ;;
            *) list="$list"',{"name":"claude.ai New","status":"pending","source":"claudeai"}' ;;
        esac
        if [ -n "$FAKE_NAMES_NONE" ]; then list=''; fi
        while IFS= read -r line; do
            printf '%s\n' "$line" >> "$FAKE_LOGS/stdin$n"
            id=$(printf '%s' "$line" | sed -n 's/.*"request_id":"\([^"]*\)".*/\1/p')
            answer='{}'
            case "$line" in
                *mcp_status*)
                    asked=$((asked + 1))
                    if [ "$asked" -gt 1 ]; then answer='{"mcpServers":['"$list"']}'; else answer='{"mcpServers":[]}'; fi ;;
            esac
            case "$line" in
                *control_request*) printf '{"type":"control_response","response":{"subtype":"success","request_id":"%s","response":%s}}\n' "$id" "$answer" ;;
            esac
        done
        """#

    private func withEngine(_ environment: [String: String] = [:], connectorLimit: Duration = .seconds(3),
                            _ body: (ClaudeEngine, URL, (String) -> [String]) async throws -> Void) async throws {
        try await withTempFolder { root in
            let script = root.appendingPathComponent("claude.sh")
            try Self.script.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            let logs = root.appendingPathComponent("logs", isDirectory: true)
            try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
            let engine = ClaudeEngine(locator: CLILocator(shell: NoLoginShell()), executableOverride: script,
                                      extraEnvironment: ["FAKE_LOGS": logs.path].merging(environment) { $1 },
                                      projectsRoot: root.appendingPathComponent("projects", isDirectory: true),
                                      tasksRoot: root.appendingPathComponent("tasks", isDirectory: true),
                                      connectorLimit: connectorLimit)
            try await body(engine, root) { name in
                let text = try? String(contentsOf: logs.appendingPathComponent(name), encoding: .utf8)
                return (text ?? "").split(separator: "\n").map(String.init)
            }
        }
    }

    private func wait(until condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnseenConnectorIsDeniedInASecondProcess() async throws {
        try await withEngine { engine, root, log in
            let request = SessionRequest(folder: root, newSessionID: "abc", toolServers: Self.choices(on: ["claude.ai Gmail"]))
            let session = try await engine.open(request)
            try await session.send(UserInput(text: "the message"))
            await wait { log("stdin2").contains { $0.contains("the message") } }
            await session.close()
            #expect(!log("args1").joined().contains("claude.ai New"))
            #expect(log("args2").contains { $0.contains(#""deniedMcpServers":[{"serverName":"claude.ai New"}]"#) })
            #expect(log("args2").contains("abc"))
            #expect(log("args3").isEmpty)
            #expect(!log("stdin1").joined().contains("the message"))
            var asked = 0
            for line in log("stdin2") {
                if line.contains("the message") { break }
                if line.contains("mcp_status") { asked += 1 }
            }
            #expect(asked >= 2, "the second process, too, names its connectors before it gets a message")
            #expect(log("stdin2").filter { $0.contains("the message") }.count == 1)

            let next = try await engine.open(request)
            await next.close()
            #expect(log("args3").joined().contains("claude.ai New"), "remembered for the app's run")
            #expect(log("args4").isEmpty)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func noConnectorNamedInTimeOpensAnyway() async throws {
        try await withEngine(["FAKE_NAMES_NONE": "1"], connectorLimit: .milliseconds(400)) { engine, root, log in
            let session = try await engine.open(SessionRequest(folder: root,
                                                               toolServers: Self.choices(on: ["claude.ai Gmail"])))
            await session.close()
            #expect(!log("args1").isEmpty)
            #expect(log("args2").isEmpty)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func withoutAConnectorNothingIsAskedAtTheOpen() async throws {
        try await withEngine { engine, root, log in
            let session = try await engine.open(SessionRequest(folder: root, toolServers: ToolServerChoices()))
            await wait { log("stdin1").contains { $0.contains("get_settings") } }
            await session.close()
            #expect(!log("stdin1").joined().contains("mcp_status"))
        }
    }
}
