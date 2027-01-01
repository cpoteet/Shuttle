import Foundation
import ShuttleCore
import Synchronization
import Testing
@testable import CodexEngine

// See docs/notes/implementation-notes.md#agent-states-and-setup
@Suite struct CodexSignInStateTests {
    private static let signedOut: JSONValue = ["account": nil, "requiresOpenaiAuth": true]

    @Test func whatAccountReadMeans() {
        #expect(CodexSignInState.state(account: ["account": ["type": "chatgpt"], "requiresOpenaiAuth": true]) == .ready)
        #expect(CodexSignInState.state(account: ["account": ["type": "apiKey"], "requiresOpenaiAuth": true]) == .ready)
        #expect(CodexSignInState.state(account: ["account": nil, "requiresOpenaiAuth": false]) == .ready)
        #expect(CodexSignInState.state(account: Self.signedOut) == .signedOut)
        #expect(CodexSignInState.state(account: ["requiresOpenaiAuth": true]) == .unknown)
        #expect(CodexSignInState.state(account: [:]) == .unknown)
        #expect(CodexSignInState.state(account: nil) == .unknown)
    }

    // MARK: - On the engine

    private struct NoLoginShell: ShellRunner {
        func run(_ script: String) async throws -> String {
            Issue.record("the login shell was asked")
            return ""
        }
    }

    private final class Connections: Sendable {
        private let made = Mutex<[ScriptedTransport]>([])
        var all: [ScriptedTransport] { made.withLock { $0 } }
        let answers: Bool
        let account: JSONValue

        init(answers: Bool = true, account: JSONValue = CodexSignInStateTests.signedOut) {
            self.answers = answers
            self.account = account
        }

        func next() -> ScriptedTransport {
            let transport = ScriptedTransport { [answers, account] method, _ in
                guard answers else { return nil }
                return ["result": method == "account/read" ? account : [:]]
            }
            made.withLock { $0.append(transport) }
            return transport
        }
    }

    private static func withEngine(status: Int, _ connections: Connections, limit: Duration = .seconds(5),
                                   _ body: (CodexEngine) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-codex-state-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("codex")
        try "#!/bin/sh\n[ \"$1 $2\" = 'login status' ] && exit \(status)\nexit 9\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try await body(CodexEngine(locator: CLILocator(shell: NoLoginShell()), executableOverride: script,
                                   codexHome: folder, stateLimit: limit, transport: { _ in connections.next() }))
    }

    @Test func aSignInNeedsNoConnection() async throws {
        let connections = Connections()
        try await Self.withEngine(status: 0, connections) { #expect(await $0.state() == .ready) }
        #expect(connections.all.isEmpty)
    }

    /// A running app-server keeps its first answer.
    @Test func eachCheckAsksANewServerAndClosesIt() async throws {
        let connections = Connections()
        try await Self.withEngine(status: 1, connections) { engine in
            #expect(await engine.state() == .signedOut)
            #expect(await engine.state() == .signedOut)
        }
        #expect(connections.all.count == 2)
        for transport in connections.all {
            let methods = await transport.written.compactMap { $0["method"]?.stringValue }
            #expect(methods == ["initialize", "initialized", "account/read"])
            #expect(await transport.waitUntilEnded())
        }
    }

    @Test func aProviderOfOnesOwnIsReady() async throws {
        let connections = Connections(account: ["account": nil, "requiresOpenaiAuth": false])
        try await Self.withEngine(status: 1, connections) { #expect(await $0.state() == .ready) }
    }

    @Test(.timeLimit(.minutes(1)))
    func aServerThatNeverAnswersIsUnknown() async throws {
        let connections = Connections(answers: false)
        let start = ContinuousClock.now
        try await Self.withEngine(status: 1, connections, limit: .milliseconds(300)) {
            #expect(await $0.state() == .unknown)
        }
        #expect(ContinuousClock.now - start < .seconds(2))
        #expect(await connections.all.first?.waitUntilEnded() == true)
    }

    @Test func withoutACopyInHomebrewItIsNotInstalled() async {
        let nowhere = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-nowhere-\(UUID().uuidString)")
        let engine = CodexEngine(locator: CLILocator(shell: NoLoginShell(), home: nowhere.path, homebrewPrefixes: [nowhere.path]),
                                 codexHome: nowhere, transport: { _ in Connections().next() })
        #expect(await engine.state() == .notInstalled)
        #expect(await engine.signInCommand() == nil)
        #expect(await !engine.hasCopyElsewhere())
    }

    @Test func signingInRunsInTheServersEnvironment() async throws {
        struct EmptyShell: ShellRunner { func run(_ script: String) async throws -> String { "" } }
        let engine = CodexEngine(locator: CLILocator(shell: EmptyShell()),
                                 executableOverride: URL(fileURLWithPath: "/opt/codex"),
                                 codexHome: URL(fileURLWithPath: "/tmp/elsewhere"))
        let command = try #require(await engine.signInCommand())
        #expect(command.executable.path == "/opt/codex")
        #expect(command.arguments == ["login"])
        #expect(command.environment["CODEX_HOME"] == "/tmp/elsewhere")
        #expect(command.environment.keys.allSatisfy { !$0.hasPrefix("OPENAI_") })
        #expect(engine.descriptor.setup == AgentSetup(installCommand: "brew install --cask codex",
                                                      signInCommand: "codex login"))
    }
}
