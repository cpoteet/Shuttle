import Foundation
import ShuttleCore
import Testing
@testable import CodexEngine

// See docs/notes/implementation-notes.md#codex-command-requests
@Suite struct CodexCommandRequestTests {
    private static func card(_ params: [String: JSONValue]) throws -> ApprovalRequest {
        var mapper = CodexEventMapper(threadID: "t")
        _ = mapper.threadOpened(["cwd": "/tmp/work"])
        let fields = params.merging(["threadId": "t", "itemId": "exec-1"]) { given, _ in given }
        let events = mapper.map(.serverRequest(id: 3, method: "item/commandExecution/requestApproval",
                                               params: .object(fields)))
        return try #require(events.compactMap(\.approval).first)
    }

    // MARK: - The command as it runs

    @Test(arguments: [
        ("/bin/zsh -lc 'touch a.txt'", "touch a.txt"),
        ("/bin/zsh -lc ls", "ls"),
        (#"/bin/zsh -lc "grep '\\.png' \"a b\"""#, #"grep '\.png' "a b""#),
        (#"/bin/zsh -lc "echo '\$HOME' \`pwd\`""#, "echo '$HOME' `pwd`"),
        (#"/bin/zsh -lc 'grep "'"^a'b"'$c"'"#, #"grep "^a'b$c""#),
        ("/bin/bash -c 'a\nb'", "a\nb"),
    ])
    func aCommandIsShownAsItRuns(joined: String, script: String) {
        #expect(CodexItems.displayCommand(joined) == script)
    }

    @Test(arguments: ["git status", "/bin/zsh -lc 'open quote", "/bin/zsh -lc a b", "/bin/zsh -lc", ""])
    func anythingElseStaysAsSent(_ command: String) {
        #expect(CodexItems.displayCommand(command) == command)
    }

    // MARK: - What it asks

    private static let cleanup = """
        cd Production && python3 - <<'PY'
        import re
        if re.fullmatch(r'k?[0-9.]+\\.png', name): f.unlink()
        PY
        rm -f base.yuv start.sh; ls -lh
        """
    private static let joinedCleanup = "/bin/zsh -lc \""
        + cleanup.replacingOccurrences(of: "\\", with: "\\\\") + "\""

    @Test func aForcedDeleteWithoutAReasonIsNamed() throws {
        let card = try Self.card(["command": .string(Self.joinedCleanup), "reason": nil])
        #expect(card.kind == .tool(name: "Command", summary: Self.cleanup,
                                   detail: "Codex asks before it force-deletes files: rm -f base.yuv start.sh",
                                   sessionRule: "this exact command", switchMode: nil))
    }

    @Test func codexsOwnReasonIsKept() throws {
        let card = try Self.card(["command": "/bin/zsh -lc 'rm -f a'", "reason": "May I clean up?"])
        guard case .tool(_, "rm -f a", "May I clean up?", _, _) = card.kind else {
            Issue.record("another card: \(card.kind)")
            return
        }
    }

    @Test func aMissingReasonIsSaid() throws {
        let card = try Self.card(["command": "/bin/zsh -lc 'touch a'"])
        guard case .tool(_, "touch a", "Codex didn’t say why it asks.", _, _) = card.kind else {
            Issue.record("another card: \(card.kind)")
            return
        }
    }

    @Test(arguments: [
        ("rm -rf build", ["rm -rf build"]),
        ("rm --force a && /bin/rm -fr b", ["rm --force a", "/bin/rm -fr b"]),
        ("for f in *; do rm -f \"$f\" 2>&1; done", ["rm -f \"$f\" 2>&1"]),
        ("sudo rm -f a \\\n  b\nls", ["rm -f a \\\n  b"]),
        ("rm a", []), ("rm -r a", []), ("rm -- -f", []), ("rm --verbose --one-file-system a", []),
        ("echo rm -f a", []), ("farm -f a", []),
    ])
    func forcedDeletesAreFound(script: String, deletes: [String]) {
        #expect(CodexCommandRequest.forcedDeletes(in: script) == deletes)
    }

    @Test func aNetworkRequestNamesTheHost() throws {
        let card = try Self.card(["kind": "command", "networkApprovalContext": ["host": "example.com", "protocol": "https"]])
        #expect(card.kind == .tool(name: "Network access", summary: "https://example.com",
                                   detail: "A command wants to connect to this host.", sessionRule: "this host",
                                   switchMode: nil))
        #expect(card.toolKind == .other)
    }

    @Test func inputNamesTheCommandItGoesTo() throws {
        var mapper = CodexEventMapper(threadID: "t")
        _ = mapper.threadOpened(["cwd": "/tmp/work"])
        _ = mapper.map(.notification(method: "turn/started", params: ["threadId": "t", "turn": ["id": "turn-1"]]))
        _ = mapper.map(.notification(method: "item/started", params: ["threadId": "t", "turnId": "turn-1", "item": [
            "type": "commandExecution", "id": "exec-1", "processId": "7", "command": "/bin/zsh -lc 'npm init'",
        ]]))
        let events = mapper.map(.serverRequest(id: 3, method: "item/commandExecution/requestApproval", params: [
            "threadId": "t", "kind": "writeStdin", "reason": "Go on?", "command": "write_stdin --session-id 7 y",
        ]))
        guard case .tool(_, _, "Go on?\nIt goes to: npm init", _, _)? = events.compactMap(\.approval).first?.kind else {
            Issue.record("another card: \(events)")
            return
        }
    }

    @Test func inputToARunningCommandIsShownWithItsControlCharacters() throws {
        let card = try Self.card(["kind": "writeStdin", "command": "write_stdin --session-id 7 'yes\u{3}\n'"])
        #expect(card.kind == .tool(name: "Input to a running command", summary: #""yes\u{03}\n""#,
                                   detail: "Codex wants to type this into a command that is still running.\n"
                                       + "It goes to: terminal 7",
                                   sessionRule: "this exact input", switchMode: nil))
        #expect(card.isInput)
        #expect(try !Self.card(["command": "git push"]).isInput)
    }
}
