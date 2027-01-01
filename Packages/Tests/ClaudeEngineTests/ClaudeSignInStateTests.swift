import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

// See docs/notes/implementation-notes.md#agent-states-and-setup
@Suite struct ClaudeSignInStateTests {
    private static let signedOut = #"{"loggedIn":false,"authMethod":"none","apiProvider":"firstParty"}"#

    /// `settings`: the text of a settings file; nil for one that doesn't exist.
    private static func state(_ answer: String?, environment: [String: String] = [:], settings: String? = nil) throws
        -> AgentState {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("settings.json")
        try settings.map { try Data($0.utf8).write(to: file) }
        return ClaudeSignInState.state(answer: answer.map { Data($0.utf8) }, environment: environment, settings: [file])
    }

    private static func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-claude-state-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test(arguments: [#"{"loggedIn":true,"authMethod":"claude.ai"}"#,
                      #"{"loggedIn":true,"authMethod":"third_party","apiProvider":"bedrock"}"#])
    func aSignInOrAnotherProviderIsReady(_ answer: String) throws {
        #expect(try Self.state(answer) == .ready)
    }

    @Test func aClearNoIsSignedOut() throws {
        #expect(try Self.state(Self.signedOut) == .signedOut)
        #expect(try Self.state(Self.signedOut, environment: ["ANTHROPIC_AUTH_TOKEN": ""]) == .signedOut)
        #expect(try Self.state(Self.signedOut, settings: #"{"env":{"OTHER":"x"},"model":"opus"}"#) == .signedOut)
    }

    /// It works, and `auth status` says no all the same.
    @Test(arguments: ["ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL"])
    func aGatewayIsUnknown(_ variable: String) throws {
        #expect(try Self.state(Self.signedOut, environment: [variable: "x"]) == .unknown)
        #expect(try Self.state(Self.signedOut, settings: #"{"env":{"\#(variable)":"x"}}"#) == .unknown)
    }

    @Test(arguments: ["{\"env\": ", "// mine\n{\"env\":{}}", "[]"])
    func settingsThatCannotBeReadAreUnknown(_ settings: String) throws {
        #expect(try Self.state(Self.signedOut, settings: settings) == .unknown)
        #expect(try Self.state(#"{"loggedIn":true}"#, settings: settings) == .ready)
    }

    @Test(arguments: [#"{"loggedIn":"no"}"#, "not json", "{}", "", nil])
    func anAnswerThatCannotBeReadIsUnknown(_ answer: String?) throws {
        #expect(try Self.state(answer) == .unknown)
    }

    // MARK: - On the engine

    private struct NoLoginShell: ShellRunner {
        func run(_ script: String) async throws -> String {
            Issue.record("the login shell was asked")
            return ""
        }
    }

    private static func engine(_ script: String?, in folder: URL, limit: Duration = .seconds(5)) throws -> ClaudeEngine {
        let executable = folder.appendingPathComponent("claude")
        if let script {
            try "#!/bin/sh\n\(script)\n".write(to: executable, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        }
        return ClaudeEngine(locator: CLILocator(shell: NoLoginShell(), home: folder.path, homebrewPrefixes: [folder.path]),
                            executableOverride: script == nil ? nil : executable,
                            extraEnvironment: ["ANTHROPIC_AUTH_TOKEN": "", "ANTHROPIC_BASE_URL": ""],
                            settingsFile: folder.appendingPathComponent("settings.json"),
                            managedSettings: folder.appendingPathComponent("managed.json"), stateLimit: limit)
    }

    @Test func theAnswerCountsAndNotTheExitCode() async throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = try Self.engine("[ \"$1 $2\" = 'auth status' ] && echo '\(Self.signedOut)'; exit 1", in: folder)
        #expect(await engine.state() == .signedOut)
        try Data(#"{"env":{"ANTHROPIC_AUTH_TOKEN":"x"}}"#.utf8).write(to: folder.appendingPathComponent("managed.json"))
        #expect(await engine.state() == .unknown)
    }

    @Test(.timeLimit(.minutes(1)))
    func noAnswerInTimeIsUnknown() async throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(await (try Self.engine("sleep 30", in: folder, limit: .milliseconds(300))).state() == .unknown)
    }

    @Test func withoutACopyInHomebrewItIsNotInstalled() async throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = try Self.engine(nil, in: folder)
        #expect(await engine.state() == .notInstalled)
        #expect(await engine.signInCommand() == nil)
        #expect(await !engine.hasCopyElsewhere())

        let copy = folder.appendingPathComponent(".local/bin/claude")
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\necho ran > '\(folder.path)/ran'\n".write(to: copy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: copy.path)
        #expect(await engine.hasCopyElsewhere())
        #expect(await engine.state() == .notInstalled)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("ran").path))
    }

    @Test func signingInRunsInTheSessionsEnvironment() async throws {
        let engine = ClaudeEngine(locator: CLILocator(shell: EmptyShell()),
                                  executableOverride: URL(fileURLWithPath: "/opt/claude"),
                                  extraEnvironment: ["CLAUDE_CONFIG_DIR": "/tmp/elsewhere"])
        let command = try #require(await engine.signInCommand())
        #expect(command.executable.path == "/opt/claude")
        #expect(command.arguments == ["auth", "login"])
        #expect(command.environment["CLAUDE_CONFIG_DIR"] == "/tmp/elsewhere")
        #expect(command.environment["PATH"]?.contains("/opt/homebrew/bin") == true)
        #expect(engine.descriptor.setup == AgentSetup(installCommand: "brew install --cask claude-code@latest",
                                                      signInCommand: "claude auth login"))
    }

    private struct EmptyShell: ShellRunner {
        func run(_ script: String) async throws -> String { "" }
    }
}
