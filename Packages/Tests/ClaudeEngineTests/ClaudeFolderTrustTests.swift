import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

/// A state file that trusts every folder, for tests that run the real CLI in a scratch project.
let everythingTrusted: URL = {
    let file = FileManager.default.temporaryDirectory.appending(path: "shuttle-trusted-\(UUID().uuidString).json")
    try? Data(#"{"projects":{"/":{"hasTrustDialogAccepted":true}}}"#.utf8).write(to: file)
    return file
}()

// See docs/notes/implementation-notes.md#folders-nobody-trusted-yet
@Suite struct ClaudeFolderTrustTests {
    private static func bench(_ body: (_ root: URL, _ trust: () -> ClaudeFolderTrust) throws -> Void) async throws {
        try await withTempFolder { root in
            let root = URL(fileURLWithPath: HistoryWatcher.canonicalPath(root))
            let trusted = root.appending(path: "trusted")
            for folder in ["trusted/inner", "new/.claude", "plain", "home/.claude"] {
                try FileManager.default.createDirectory(at: root.appending(path: folder),
                                                        withIntermediateDirectories: true)
            }
            let state = #"{"projects":{"\#(trusted.path)":{"hasTrustDialogAccepted":true},"#
                + #""\#(root.appending(path: "new").path)":{"hasTrustDialogAccepted":false}}}"#
            try Data(state.utf8).write(to: root.appending(path: "state.json"))
            try Data("{}".utf8).write(to: root.appending(path: "new/.claude/settings.json"))
            try Data("{}".utf8).write(to: root.appending(path: "home/.claude/settings.json"))
            try body(root) {
                ClaudeFolderTrust(stateFile: root.appending(path: "state.json"),
                                  userSettings: root.appending(path: "home/.claude/settings.json"),
                                  answersFile: root.appending(path: "answers.json"))
            }
        }
    }

    @Test func claudesOwnAnswerCountsForTheFolderAndWhatIsInIt() async throws {
        try await Self.bench { root, trust in
            #expect(trust().isTrusted(root.appending(path: "trusted")))
            #expect(trust().isTrusted(root.appending(path: "trusted/inner")))
            #expect(!trust().isTrusted(root.appending(path: "new")))
            #expect(!trust().isTrusted(root.appending(path: "plain")))
        }
    }

    @Test func onlyAFolderWithSettingsOfItsOwnIsAskedAbout() async throws {
        try await Self.bench { root, trust in
            #expect(trust().asks(about: root.appending(path: "new")))
            #expect(!trust().asks(about: root.appending(path: "plain")))
            #expect(!trust().asks(about: root.appending(path: "trusted")))
            #expect(!trust().asks(about: root.appending(path: "home")))
            try Data("{}".utf8).write(to: root.appending(path: "plain/.mcp.json"))
            #expect(trust().asks(about: root.appending(path: "plain")))
            #expect(!trust().asks(about: root.appending(path: "trusted/inner")))
            try FileManager.default.createDirectory(at: root.appending(path: "other/.claude/skills"),
                                                    withIntermediateDirectories: true)
            #expect(trust().asks(about: root.appending(path: "other")))
        }
    }

    @Test func anAnswerIsKeptAndNeverAskedForAgain() async throws {
        try await Self.bench { root, trust in
            let new = root.appending(path: "new")
            trust().answer(false, for: new)
            #expect(!trust().asks(about: new))
            #expect(!trust().isTrusted(new))
            trust().answer(true, for: new)
            #expect(!trust().asks(about: new))
            #expect(trust().isTrusted(new))
        }
    }

    @Test func aStateFileThatCannotBeReadTrustsNothing() async throws {
        try await Self.bench { root, _ in
            let trust = ClaudeFolderTrust(stateFile: root.appending(path: "missing.json"),
                                          userSettings: root.appending(path: "home/.claude/settings.json"),
                                          answersFile: nil)
            #expect(!trust.isTrusted(root.appending(path: "trusted")))
        }
    }
}
