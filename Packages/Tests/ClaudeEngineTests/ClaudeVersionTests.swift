import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@Suite struct ClaudeVersionTests {
    private static func warning(_ version: String, advice: String = "Update Claude Code.") -> String {
        "Claude Code \(version) is older than 2.1.345. Auto mode stops working in older versions on February 16, 2027. "
            + advice
    }

    @Test(arguments: ["2.1.344", "2.0.999", "1.9.400", "2.1.9"])
    func olderVersionWarns(_ version: String) {
        #expect(ClaudeVersion.advisory(for: CLIVersion("\(version) (Claude Code)\n"), updateCommand: nil)
            == Self.warning(version))
    }

    @Test func warningNamesTheUpgradeCommand() {
        #expect(ClaudeVersion.advisory(for: CLIVersion("2.1.300"), updateCommand: "brew upgrade --cask claude-code")
            == Self.warning("2.1.300", advice: "Run “brew upgrade --cask claude-code”."))
    }

    @Test(arguments: ["2.1.345", "2.10.0", "2.1.353 (Claude Code)\n", "3.0.0", "2.1.1000"])
    func currentVersionDoesNotWarn(_ output: String) {
        #expect(ClaudeVersion.advisory(for: CLIVersion(output), updateCommand: nil) == nil)
    }

    @Test func missingClaudeNamesTheLatestCask() {
        #expect(ClaudeEngineError.cliMissing.errorDescription
            == "Claude Code was not found in Homebrew. Run “brew install --cask claude-code@latest”, then try again.")
    }

    /// A reminder with a date; see docs/notes/implementation-notes.md#cli-assumptions
    @Test func autoModeDateStillAhead() throws {
        let calendar = Calendar(identifier: .gregorian)
        let reviewBy = try #require(calendar.date(from: DateComponents(timeZone: .gmt, year: 2027, month: 2, day: 1)))
        #expect(Date.now < reviewBy, """
            Auto mode's cutoff (February 16, 2027) is two weeks away or past. Re-check the oldest supported version \
            and the warning's wording in ClaudeVersion, then move this date or remove the test.
            """)
    }

    @Test func unreadableVersionDoesNotWarn() {
        #expect(ClaudeVersion.advisory(for: nil, updateCommand: nil) == nil)
    }

    // MARK: - Asking the CLI

    private static func script(_ body: String, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent("claude")
        try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private static func engine(_ executable: URL) -> ClaudeEngine {
        ClaudeEngine(locator: CLILocator(shell: NoLoginShell()), executableOverride: executable)
    }

    @Test(.timeLimit(.minutes(1)))
    func engineAsksTheInstalledCLI() async throws {
        try await withTempFolder { folder in
            let old = try Self.script(#"[ "$1" = --version ] && echo "2.1.300 (Claude Code)""#, in: folder)
            #expect(await Self.engine(old).advisory() == Self.warning("2.1.300"))
            let current = try Self.script(#"echo "2.1.345 (Claude Code)""#, in: folder)
            #expect(await Self.engine(current).advisory() == nil)
            #expect(await Self.engine(folder.appendingPathComponent("missing")).advisory() == nil)
        }
        let missing = ClaudeEngine(locator: CLILocator(shell: NoLoginShell(), homebrewPrefixes: []))
        #expect(await missing.advisory() == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func installationDescribesTheCLIInUse() async throws {
        try await withTempFolder { folder in
            let script = try Self.script(#"echo "2.1.300 (Claude Code)""#, in: folder)
            let installation = try #require(await Self.engine(script).installation())
            #expect(installation.productName == "Claude Code")
            #expect(installation.version?.description == "2.1.300")
            #expect(installation.executable == script)
            #expect(installation.source == nil)
            #expect(installation.testedVersion == ClaudeTestedVersion.version.flatMap { CLIVersion($0) })
        }
        let missing = ClaudeEngine(locator: CLILocator(shell: NoLoginShell(), homebrewPrefixes: []))
        #expect(await missing.installation() == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aCLIThatHangsIsKilledAtTheLimit() async throws {
        try await withTempFolder { folder in
            let pidFile = folder.appendingPathComponent("pid")
            let hanging = try Self.script("echo $$ > '\(pidFile.path)'; exec sleep 60", in: folder)
            let started = ContinuousClock.now
            let output = await CLIVersion.output(of: hanging, environment: [:], limit: .seconds(1))
            #expect(output == nil)
            #expect(ContinuousClock.now - started < .seconds(10))
            let text = try String(contentsOf: pidFile, encoding: .utf8)
            let pid = try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
            #expect(await LiveClaudeTests.waitUntilGone([pid], timeout: .seconds(5)))
        }
    }
}
