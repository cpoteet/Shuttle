import Foundation
import Testing
@testable import ShuttleCore

@Suite struct CLIVersionTests {
    @Test func readsAVersionAtTheStart() {
        #expect(CLIVersion("2.1.353 (Claude Code)\n")?.description == "2.1.353")
        #expect(CLIVersion("  3.0.0")?.description == "3.0.0")
    }

    @Test func readsAVersionAfterItsPrefix() {
        #expect(CLIVersion("codex-cli 0.179.0\n", after: "codex-cli ")?.description == "0.179.0")
        #expect(CLIVersion("0.179.0", after: "codex-cli ") == nil)
    }

    @Test(arguments: ["unknown", "", "2.1", "v2.1.3", "Claude 2.1.3"])
    func textThatStartsWithAnythingElseIsUnreadable(_ text: String) {
        #expect(CLIVersion(text) == nil)
    }

    @Test func comparesPartByPartAsNumbers() throws {
        let versions = try ["2.1.9", "2.1.345", "2.10.0", "3.0.0"].map { try #require(CLIVersion($0)) }
        #expect(versions == versions.sorted())
        #expect(try #require(CLIVersion("2.1.345")) == #require(CLIVersion("2.1.345 (Claude Code)")))
    }

    @Test(.timeLimit(.minutes(1)))
    func outputIsWhatTheCLIPrints() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-version-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("tool")
        try "#!/bin/sh\n[ \"$1\" = --version ] && echo \"tool 1.2.3\"\n".write(to: script, atomically: true,
                                                                                 encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        #expect(await CLIVersion.output(of: script, environment: [:]) == "tool 1.2.3\n")
        #expect(await CLIVersion.output(of: folder.appendingPathComponent("missing"), environment: [:]) == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func callersAtOnceRunTheCLIOnce() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-version-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("tool")
        try "#!/bin/sh\necho x >> \"$RUNS\"\nsleep 0.2\necho \"tool 1.2.3\"\n".write(to: script, atomically: true,
                                                                                    encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let runs = folder.appendingPathComponent("runs")
        let answers = await withTaskGroup(of: String?.self) { group in
            for _ in 0..<4 { group.addTask { await CLIVersion.output(of: script, environment: ["RUNS": runs.path]) } }
            return await group.reduce(into: [String?]()) { $0.append($1) }
        }
        #expect(answers == Array(repeating: "tool 1.2.3\n", count: 4))
        #expect(try String(contentsOf: runs, encoding: .utf8) == "x\n")
    }
}
