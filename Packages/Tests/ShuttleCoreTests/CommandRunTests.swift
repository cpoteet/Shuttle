import Foundation
import Testing
@testable import ShuttleCore

@MainActor
@Suite struct CommandRunTests {
    private let base = FileManager.default.temporaryDirectory
        .appending(path: "shuttle-command-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let runs: CommandRuns
    private let folder: URL

    init() throws {
        folder = base.appending(path: "a folder", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        runs = CommandRuns(logs: base.appending(path: "logs", directoryHint: .isDirectory))
    }

    private func run(_ command: String) -> CommandRun { runs.run(command, in: folder, session: "s") }

    private func finished(_ command: String) async -> CommandRun {
        let run = run(command)
        await end(of: run)
        return run
    }

    private func end(of run: CommandRun) async {
        for _ in 0..<2_000 where run.isRunning { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(!run.isRunning)
    }

    private func output(_ run: CommandRun) -> String {
        (try? String(contentsOf: run.log, encoding: .utf8)) ?? "no log"
    }

    @Test func itsOutputAndErrorsAreKeptInOrder() async {
        let run = await finished("echo one; echo two >&2; echo three # a comment")
        #expect(output(run) == "one\ntwo\nthree\n")
        #expect(run.state == .exited(0))
        #expect(run.endedAt != nil)
    }

    @Test func itRunsInTheFolder() async {
        let run = await finished("pwd -P; echo $#")
        #expect(output(run).hasSuffix("/a folder\n0\n"))
    }

    @Test func theCommandReachesTheShellAsWritten() async {
        let run = await finished(#"echo "it's" 'a $HOME "b"' \$x `echo c`"#)
        #expect(output(run) == "it's a $HOME \"b\" $x c\n")
    }

    @Test func aFailureKeepsItsExitCode() async {
        #expect(await finished("exit 3").state == .exited(3))
        let missing = await finished("no-such-command-here")
        #expect(missing.state == .exited(127))
        #expect(output(missing).contains("command not found"))
    }

    @Test func aSyntaxErrorIsShown() async {
        let run = await finished("((; echo")
        #expect(run.state == .exited(1))
        #expect(output(run).contains("parse error"))
    }

    @Test func aCommandThatAsksGetsNoAnswer() async {
        #expect(await finished("cat").state == .exited(0))
        #expect(await finished("read answer").state == .exited(1))
    }

    @Test func aClosedPipeIsNoError() async {
        #expect(output(await finished("yes | head -1")) == "y\n")
    }

    @Test func aFolderThatIsGoneFails() async throws {
        try FileManager.default.removeItem(at: folder)
        let run = run("echo hi")
        #expect(run.state == .notStarted)
        #expect(output(run).contains("a folder"))
        #expect(run.task.status == .failed)
    }

    @Test(arguments: ["sleep 30", "sleep 30; echo after", "seq 3 | while read l; do sleep 30; echo $l; done",
                      "trap '' HUP; sleep 30", "nohup sleep 30", "nohup sleep 30; echo after"])
    func stopEndsAllOfIt(_ command: String) async {
        let run = run("echo started; " + command)
        for _ in 0..<1_000 where output(run) != "started\n" { try? await Task.sleep(for: .milliseconds(10)) }
        run.stop()
        #expect(run.isStopping)
        await end(of: run)
        #expect(run.state == .stopped)
        #expect(run.task.status == .stopped)
        #expect(output(run) == "started\n")
        #expect(kill(-(run.group ?? 0), 0) != 0)
        #expect(Date().timeIntervalSince(run.startedAt) < 25)
    }

    @Test func aRunningCommandIsNotStartedTwice() async {
        let first = run("sleep 30")
        #expect(run("sleep 30") === first)
        #expect(runs.latest("sleep 30", in: folder, session: "s") === first)
        #expect(runs.latest("sleep 30", in: folder, session: "other") == nil)
        #expect(runs.runningCount == 1)
        first.stop()
        await end(of: first)
        #expect(runs.runningCount == 0)
        let second = run("sleep 30")
        #expect(second !== first)
        #expect(!FileManager.default.fileExists(atPath: first.log.path))
        runs.discard(session: "s")
        await end(of: second)
        #expect(runs.latest("sleep 30", in: folder, session: "s") == nil)
    }

    @Test func theSameCommandInAnotherFolderIsAnotherRun() async {
        let first = run("sleep 30")
        let other = folder.deletingLastPathComponent()
        #expect(runs.latest("sleep 30", in: other, session: "s") == nil)
        let second = runs.run("sleep 30", in: other, session: "s")
        #expect(second !== first)
        #expect(runs.running(session: "s").count == 2)
        runs.discard(session: "s")
        await end(of: first)
        await end(of: second)
        #expect(runs.runningCount == 0)
    }

    @Test func quittingStopsEveryCommandAndLeavesNoOutput() async {
        let one = run("sleep 30")
        let other = runs.run("sleep 31", in: folder, session: "other")
        runs.terminateAllNow()
        await end(of: one)
        await end(of: other)
        #expect(!FileManager.default.fileExists(atPath: one.log.path))
    }

    @Test func quittingEndsACommandThatIgnoresTheHangUp() async {
        let run = run("trap '' HUP; echo started; sleep 30")
        for _ in 0..<1_000 where output(run) != "started\n" { try? await Task.sleep(for: .milliseconds(10)) }
        let start = Date()
        runs.terminateAllNow()
        #expect(Date().timeIntervalSince(start) < 2)
        await end(of: run)
        #expect(run.state == .exited(128 + SIGKILL))
    }

    @Test func quittingEndsAProgramItsShellLeftBehind() async {
        let run = run("echo started; nohup sleep 30")
        for _ in 0..<1_000 where output(run) != "started\n" { try? await Task.sleep(for: .milliseconds(10)) }
        try? await Task.sleep(for: .milliseconds(200))
        runs.terminateAllNow()
        await end(of: run)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(kill(-(run.group ?? 0), 0) != 0)
    }

    @Test func runningCommandsAreListedNewestFirst() async {
        let one = run("sleep 30")
        let two = run("sleep 31")
        _ = runs.run("sleep 32", in: folder, session: "other")
        #expect(runs.running(session: "s") == [two, one])
        two.stop()
        await end(of: two)
        #expect(runs.running(session: "s") == [one])
        runs.terminateAllNow()
    }

    @Test func outputOfAnEarlierLaunchIsRemoved() throws {
        let logs = base.appending(path: "earlier", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let old = logs.appending(path: "old.log")
        try Data("secret".utf8).write(to: old)
        _ = CommandRuns(logs: logs)
        #expect(!FileManager.default.fileExists(atPath: old.path))
    }
}
