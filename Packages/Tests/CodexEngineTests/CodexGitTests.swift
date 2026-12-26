import ShuttleCore
import Testing
@testable import CodexEngine

/// See docs/notes/implementation-notes.md#git-in-the-work-line
@Suite struct CodexGitTests {
    private static func actions(_ command: String, output: JSONValue = "", exitCode: JSONValue = 0,
                                status: JSONValue = "completed", isStopped: Bool = false) -> [GitAction] {
        CodexItems.results([
            "type": "commandExecution", "id": "c1", "command": .string(command), "status": status,
            "aggregatedOutput": output, "exitCode": exitCode,
        ], isStopped: isStopped).flatMap(\.gitActions)
    }

    @Test func aCommitAndPushAreReported() {
        #expect(Self.actions("/bin/zsh -lc \"git commit -m 'It works' && git push origin main\"",
                             output: "[main 3bc99e8] It works\nTo ../gr\n   3bc99e8..1084c55  main -> main\n")
            == [.committed, .pushed(to: "main")])
        #expect(Self.actions("/bin/zsh -lc 'git push -q origin main'") == [.pushed(to: "main")])
    }

    @Test func aFailedDeclinedOrStoppedCommandReportsNone() {
        let push = "/bin/zsh -lc 'git push -q origin main'"
        #expect(Self.actions(push, output: "fatal: no remote", exitCode: 128, status: "failed") == [])
        #expect(Self.actions(push, output: .null, exitCode: .null, status: "declined") == [])
        #expect(Self.actions(push, output: .null, exitCode: .null, isStopped: true) == [])
    }
}
