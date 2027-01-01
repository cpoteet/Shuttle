import Foundation
import Testing
@testable import ShuttleCore

// See docs/notes/implementation-notes.md#agent-states-and-setup
@MainActor
final class AgentSignInTests {
    private let storage = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleAgentSignInTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let folder = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleAgentSignInScripts-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let engine = AgentsFakeEngine(id: .fake, assignsSessionIDs: false)
    private let sleeps = Gate()
    private let workspace: Workspace

    init() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        sleeps.hold()
        engine.setState(.signedOut)
        let sleeps = sleeps
        workspace = Workspace(engines: [engine], storage: storage, sleep: { _ in
            await sleeps.pass()
            try Task.checkCancellation()
        })
        await workspace.refreshCatalogs()
        // The launch's own timer, which nothing waits for any more.
        await waitUntil { sleeps.waiting == 1 }
        passSleeps()
    }

    deinit {
        workspaceEnd()
        for url in [storage, folder] { try? FileManager.default.removeItem(at: url) }
    }

    private nonisolated func workspaceEnd() {
        let workspace = workspace
        Task { @MainActor in workspace.terminateAllNow() }
    }

    /// Each run adds its process to `pids`, and that of the child it starts.
    private static let child = "sleep 60 & echo $! >> pids; "

    private func command(_ script: String) {
        engine.setSignInCommand(CLICommand(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "cd '\(folder.path)'; echo $$ >> pids; echo run >> runs; \(script)"],
            environment: ["PATH": "/usr/bin:/bin"]))
    }

    private func lines(_ name: String) -> [String] {
        ((try? String(contentsOf: folder.appending(path: name), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    private var runningPids: [pid_t] { lines("pids").compactMap { pid_t($0) }.filter { kill($0, 0) == 0 } }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition() && ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private func passSleeps() {
        sleeps.release()
        sleeps.hold()
    }

    private func signIn() { workspace.signIn(toAgent: .fake) }
    private var signInState: AgentSignInState? { workspace.agentSignIns[.fake] }

    // MARK: - How it ends

    @Test(arguments: [0, 1])
    func theCheckDecidesAndNotTheExitCode(status: Int) async {
        command("while [ ! -f go ]; do sleep 0.02; done; exit \(status)")
        signIn()
        #expect(signInState == .waiting)
        engine.setState(.ready)
        FileManager.default.createFile(atPath: folder.appending(path: "go").path, contents: nil)
        await waitUntil { signInState == nil }
        #expect(signInState == nil && workspace.isShown(.fake))
    }

    @Test func aCommandThatEndsWithoutASignInFailed() async {
        command("exit 0")
        signIn()
        await waitUntil { signInState == .failed }
        #expect(signInState == .failed && !workspace.isShown(.fake))
    }

    @Test func itIsDoneOnceTheCheckSaysSo() async {
        command(Self.child + "sleep 60")
        signIn()
        await waitUntil { runningPids.count == 2 && sleeps.waiting == 1 }
        engine.setState(.ready)
        passSleeps()
        await waitUntil { signInState == nil }
        #expect(signInState == nil && workspace.isShown(.fake))
        await waitUntil { sleeps.waiting == 1 }
        #expect(runningPids.count == 2, "it gets a moment to end by itself")
        passSleeps()
        await waitUntil { runningPids.isEmpty }
        #expect(runningPids.isEmpty)
    }

    @Test func overTheLimitItFailedAndNothingIsLeft() async {
        workspace.agentSignInLimit = .milliseconds(300)
        command(Self.child + "sleep 60")
        signIn()
        await waitUntil { signInState == .failed }
        #expect(signInState == .failed)
        #expect(lines("pids").count == 2 && runningPids.isEmpty)
    }

    @Test func withoutACommandItFailed() async {
        signIn()
        await waitUntil { signInState == .failed }
        #expect(signInState == .failed)
        engine.setSignInCommand(CLICommand(executable: URL(fileURLWithPath: "/nonexistent"), arguments: [], environment: [:]))
        signIn()
        #expect(signInState == .waiting)
        await waitUntil { signInState == .failed }
        #expect(signInState == .failed)
    }

    @Test func aSignInElsewhereClearsTheFailure() async {
        signIn()
        await waitUntil { signInState == .failed }
        engine.setState(.ready)
        await workspace.checkAgents()
        #expect(signInState == nil)
    }

    // MARK: - Pressing

    @Test func pressedTwiceItRunsOnce() async {
        command("sleep 60")
        signIn()
        signIn()
        await waitUntil { !lines("runs").isEmpty }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(lines("runs").count == 1)
        workspace.cancelSignIn(toAgent: .fake)
        await waitUntil { runningPids.isEmpty }
    }

    @Test func canceledNothingIsLeftAndItWorksAgain() async {
        command(Self.child + "trap '' TERM; while :; do sleep 0.1; done")
        signIn()
        await waitUntil { runningPids.count == 2 }
        workspace.cancelSignIn(toAgent: .fake)
        #expect(signInState == nil)

        command("while [ ! -f go ]; do sleep 0.02; done")
        signIn()
        #expect(signInState == .waiting)
        await waitUntil { lines("runs").count == 2 }
        #expect(runningPids.count == 1, "the first is gone before the second runs")
        engine.setState(.ready)
        FileManager.default.createFile(atPath: folder.appending(path: "go").path, contents: nil)
        await waitUntil { signInState == nil && runningPids.isEmpty }
        #expect(signInState == nil && workspace.isShown(.fake) && runningPids.isEmpty)
    }

    /// Its Cancel button goes with the step.
    @Test func usingItAnywayCancelsTheSignIn() async {
        command(Self.child + "sleep 60")
        signIn()
        await waitUntil { runningPids.count == 2 }
        workspace.useAnyway(.fake)
        #expect(signInState == nil && workspace.isShown(.fake))
        await waitUntil { runningPids.isEmpty }
        #expect(runningPids.isEmpty)
    }

    @Test func quittingEndsItWithoutWaiting() async {
        command(Self.child + "sleep 60")
        signIn()
        await waitUntil { runningPids.count == 2 }
        workspace.terminateAllNow()
        await waitUntil { runningPids.isEmpty }
        #expect(runningPids.isEmpty)
    }

    // MARK: - What it prints

    @Test func whatItPrintsIsKeptNowhere() async throws {
        let address = "https://sign-in.example/\(UUID().uuidString)"
        command("echo '\(address)'; echo '\(address)' >&2; [ -t 0 ] && echo tty > input; read -r line; echo done >> ended")
        signIn()
        await waitUntil { signInState == .failed }
        #expect(lines("ended") == ["done"] && lines("input").isEmpty)
        await workspace.activityWritten()
        let files = FileManager.default.enumerator(at: storage, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        #expect(!files.isEmpty)
        for file in files {
            guard let data = try? Data(contentsOf: file) else { continue }
            #expect(data.range(of: Data(address.utf8)) == nil, "\(file.lastPathComponent)")
        }
    }
}
