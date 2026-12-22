import Foundation
import Testing
@testable import ShuttleCore

@Suite struct EngineInstallationTests {
    private struct Prefix {
        let root: URL
        let prefix: URL
        let claude: URL

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-install-\(UUID().uuidString)")
            prefix = root.appendingPathComponent("brew")
            let target = prefix.appendingPathComponent("Caskroom/claude-code/2.1.352/claude")
            claude = prefix.appendingPathComponent("bin/claude")
            for folder in [target.deletingLastPathComponent(), claude.deletingLastPathComponent()] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            try "#!/bin/sh\n".write(to: target, atomically: true, encoding: .utf8)
            try FileManager.default.createSymbolicLink(at: claude, withDestinationURL: target)
        }

        func installation(_ output: String?, tested: String?) -> EngineInstallation {
            EngineInstallation(productName: "Claude Code", executable: claude, versionOutput: output,
                               testedVersion: tested, homebrewPrefixes: [prefix.path])
        }

        func cleanup() { try? FileManager.default.removeItem(at: root) }
    }

    @Test func testedVersionSaysTested() throws {
        let box = try Prefix()
        defer { box.cleanup() }
        let installation = box.installation("2.1.352 (Claude Code)\n", tested: "2.1.352")
        #expect(installation.summary == "Claude Code 2.1.352 · Homebrew · Tested")
        #expect(installation.source == "Homebrew")
        #expect(installation.homebrew?.name == "claude-code")
        #expect(installation.updateCommand == "brew upgrade --cask claude-code")
        #expect(installation.version?.description == "2.1.352")
    }

    @Test func newerVersionNamesTheTestedOne() throws {
        let box = try Prefix()
        defer { box.cleanup() }
        #expect(box.installation("2.1.360 (Claude Code)", tested: "2.1.352").summary
            == "Claude Code 2.1.360 · Homebrew · Newer than the last tested version (2.1.352)")
    }

    @Test func olderVersionNamesTheTestedOne() throws {
        let box = try Prefix()
        defer { box.cleanup() }
        #expect(box.installation("2.1.340 (Claude Code)", tested: "2.1.352").summary
            == "Claude Code 2.1.340 · Homebrew · Older than the last tested version (2.1.352)")
    }

    @Test func noTestedVersionSaysNotTestedYet() throws {
        let box = try Prefix()
        defer { box.cleanup() }
        #expect(box.installation("2.1.352 (Claude Code)", tested: nil).summary
            == "Claude Code 2.1.352 · Homebrew · Not tested yet")
        #expect(box.installation("2.1.352 (Claude Code)", tested: "soon").summary
            == "Claude Code 2.1.352 · Homebrew · Not tested yet")
    }

    @Test(arguments: [nil, "", "unknown"] as [String?])
    func unreadableVersionSaysSo(_ output: String?) throws {
        let box = try Prefix()
        defer { box.cleanup() }
        let installation = box.installation(output, tested: "2.1.352")
        #expect(installation.summary == "Claude Code · Homebrew · Version not readable")
        #expect(installation.version == nil)
    }

    @Test func aCopyOutsideHomebrewShowsItsPath() throws {
        let box = try Prefix()
        defer { box.cleanup() }
        let other = box.root.appendingPathComponent("other/codex")
        let installation = EngineInstallation(productName: "Codex", executable: other,
                                              versionOutput: "codex-cli 0.179.0\n", versionPrefix: "codex-cli ",
                                              testedVersion: "0.179.0", homebrewPrefixes: [box.prefix.path])
        #expect(installation.summary == "Codex 0.179.0 · \(other.path) · Tested")
        #expect(installation.source == nil)
        #expect(installation.homebrew == nil)
        #expect(installation.updateCommand == nil)
    }

    @Test func aPathUnderHomeIsShortened() {
        let executable = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/claude")
        let installation = EngineInstallation(productName: "Claude Code", executable: executable,
                                              versionOutput: "2.1.354", testedVersion: nil, homebrewPrefixes: [])
        #expect(installation.summary == "Claude Code 2.1.354 · ~/.local/bin/claude · Not tested yet")
    }
}
