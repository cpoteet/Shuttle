import Foundation
import Testing
@testable import ShuttleCore

@Suite struct HomebrewInstallTests {
    private static func withPrefix(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-brew-\(UUID().uuidString)")
        let prefix = root.appendingPathComponent("brew")
        try FileManager.default.createDirectory(at: prefix.appendingPathComponent("bin"),
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(prefix)
    }

    private static func script(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try "#!/bin/sh\nexit 0\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    /// `bin/<name>` linked to `target`, a path inside the prefix.
    private static func link(_ name: String, to target: String, in prefix: URL) throws -> URL {
        let destination = prefix.appendingPathComponent(target)
        try script(destination)
        let link = prefix.appendingPathComponent("bin/\(name)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: destination)
        return link
    }

    @Test func caskIsRecognized() throws {
        try Self.withPrefix { prefix in
            let claude = try Self.link("claude", to: "Caskroom/claude-code/2.1.352/claude", in: prefix)
            let install = try #require(HomebrewInstall(executable: claude, prefixes: [prefix.path]))
            #expect(install.name == "claude-code")
            #expect(install.isCask)
            #expect(install.upgradeCommand == "brew upgrade --cask claude-code")
        }
    }

    @Test func versionedCaskKeepsItsName() throws {
        try Self.withPrefix { prefix in
            let claude = try Self.link("claude", to: "Caskroom/claude-code@latest/2.1.353/claude", in: prefix)
            #expect(HomebrewInstall(executable: claude, prefixes: [prefix.path])?.name == "claude-code@latest")
        }
    }

    @Test func formulaIsRecognized() throws {
        try Self.withPrefix { prefix in
            let codex = try Self.link("codex", to: "Cellar/codex/0.179.0/bin/codex", in: prefix)
            let install = try #require(HomebrewInstall(executable: codex, prefixes: [prefix.path]))
            #expect(install.name == "codex")
            #expect(!install.isCask)
            #expect(install.upgradeCommand == "brew upgrade codex")
        }
    }

    @Test func aFileOutsideHomebrewIsNot() throws {
        try Self.withPrefix { prefix in
            let plain = prefix.appendingPathComponent("bin/plain")
            try Self.script(plain)
            #expect(HomebrewInstall(executable: plain, prefixes: [prefix.path]) == nil)

            let outside = prefix.deletingLastPathComponent().appendingPathComponent("elsewhere/claude")
            try Self.script(outside)
            let link = prefix.appendingPathComponent("bin/claude")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
            #expect(HomebrewInstall(executable: link, prefixes: [prefix.path]) == nil)
        }
    }

    @Test func aPrefixBehindALinkStillMatches() throws {
        try Self.withPrefix { prefix in
            let claude = try Self.link("claude", to: "Caskroom/claude-code/2.1.352/claude", in: prefix)
            let alias = prefix.deletingLastPathComponent().appendingPathComponent("alias")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: prefix)
            #expect(HomebrewInstall(executable: claude, prefixes: [alias.path])?.name == "claude-code")
        }
    }
}
