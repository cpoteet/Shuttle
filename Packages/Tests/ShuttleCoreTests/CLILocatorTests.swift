import Foundation
import Synchronization
import Testing
@testable import ShuttleCore

final class FakeShell: ShellRunner {
    private let recorded = Mutex<[String]>([])
    private let answers: [String: String]
    private let delay: Duration

    init(_ answers: [String: String] = [:], delay: Duration = .zero) {
        self.answers = answers
        self.delay = delay
    }

    var calls: [String] { recorded.withLock { $0 } }

    /// Answers are matched by the command contained in the (marker-wrapped) script.
    func run(_ script: String) async throws -> String {
        recorded.withLock { $0.append(script) }
        try await Task.sleep(for: delay)
        for (command, raw) in answers where script.contains(command) { return raw }
        return ""
    }
}

/// What a login shell prints: rc-file noise around the marked answer.
func marked(_ value: String, noise: Bool = true) -> String {
    let body = "__SHUTTLE_BEGIN__\(value)__SHUTTLE_END__"
    return noise ? "Welcome banner\nnvm: using v20\n\(body)\ntrailing junk\n" : body
}

/// A shell whose call N waits until the test opens gate N (or opens all gates).
/// Call N answers `answers[N - 1]`; calls past the end answer the last entry.
final class GatedShell: ShellRunner {
    private struct State {
        var calls = 0
        var openThrough = 0
        var allOpen = false
        var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
    }

    private let answers: [String]
    private let state = Mutex(State())

    init(answers: [String]) { self.answers = answers }

    var calls: Int { state.withLock { $0.calls } }

    func run(_ script: String) async throws -> String {
        let number = state.withLock { state -> Int in
            state.calls += 1
            return state.calls
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let passNow = state.withLock { state -> Bool in
                if state.allOpen || number <= state.openThrough { return true }
                state.waiters[number] = continuation
                return false
            }
            if passNow { continuation.resume() }
        }
        return answers[min(number, answers.count) - 1]
    }

    func open(through number: Int) { resume { $0.openThrough = max($0.openThrough, number) } }
    func openAll() { resume { $0.allOpen = true } }

    private func resume(_ change: (inout State) -> Void) {
        let ready = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            change(&state)
            let numbers = state.waiters.keys.filter { state.allOpen || $0 <= state.openThrough }
            return numbers.compactMap { state.waiters.removeValue(forKey: $0) }
        }
        ready.forEach { $0.resume() }
    }
}

/// Polls `condition` every 5 ms, giving up after 2 s.
private func poll(until condition: () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(2)
    while !condition() && ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(5))
    }
}

private struct Sandbox {
    let root: URL
    let bin: URL
    let home: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shuttle-locator-\(UUID().uuidString)")
        bin = root.appendingPathComponent("bin")
        home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    @discardableResult
    func makeExecutable(_ name: String) throws -> URL {
        let url = bin.appendingPathComponent(name)
        try "#!/bin/sh\nexit 0\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }
}

@Suite struct CLILocatorTests {
    @Test func findsInCandidateFolder() async throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let claude = try box.makeExecutable("claude")
        let shell = FakeShell()
        let locator = CLILocator(shell: shell, home: box.home.path, candidateFolders: [box.bin.path])

        let found = await locator.locate("claude")

        #expect(found?.path == claude.path)
        #expect(shell.calls.isEmpty)
    }

    @Test func findsViaLoginShellWhenNotInCandidates() async throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let claude = try box.makeExecutable("claude")
        let shell = FakeShell(["whence -p -- 'claude'": marked(claude.path + "\n")])
        let locator = CLILocator(shell: shell, home: box.home.path, candidateFolders: [])

        let found = await locator.locate("claude")

        #expect(found?.path == claude.path)
        #expect(shell.calls.count == 1)
        #expect(shell.calls[0].contains("whence -p -- 'claude'"))
    }

    @Test func reportsMissing() async throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let shell = FakeShell(["whence -p -- 'claude'": marked("")])
        let locator = CLILocator(shell: shell, home: box.home.path, candidateFolders: [box.bin.path])

        #expect(await locator.locate("claude") == nil)
    }

    @Test func shellAnswerThatIsNotExecutableCountsAsMissing() async throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let shell = FakeShell(["whence -p -- 'claude'": marked(box.bin.appendingPathComponent("nope").path)])
        let locator = CLILocator(shell: shell, home: box.home.path, candidateFolders: [])

        #expect(await locator.locate("claude") == nil)
    }

    @Test func environmentPathPutsLoginShellFirst() async throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let shell = FakeShell(["print -rn -- $PATH": marked("/a:/b:/a")])
        let locator = CLILocator(shell: shell, home: box.home.path, candidateFolders: [])

        let first = await locator.environment()
        let second = await locator.environment()

        let path = try #require(first["PATH"])
        #expect(path.hasPrefix("/a:/b:"))
        let entries = path.split(separator: ":").map(String.init)
        #expect(entries.count == Set(entries).count)
        #expect(entries.contains("/opt/homebrew/bin"))
        #expect(entries.contains("\(box.home.path)/.local/bin"))
        #expect(second["PATH"] == path)
        #expect(shell.calls.count == 1)
    }

    @Test func environmentIncludesNewestNvmBin() async throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        for version in ["v18.2.0", "v20.10.0"] {
            let nodeBin = box.home.appendingPathComponent(".nvm/versions/node/\(version)/bin")
            try FileManager.default.createDirectory(at: nodeBin, withIntermediateDirectories: true)
            let node = nodeBin.appendingPathComponent("node")
            try "#!/bin/sh\n".write(to: node, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: node.path)
        }
        let locator = CLILocator(shell: FakeShell(), home: box.home.path, candidateFolders: [])

        let path = try #require(await locator.environment()["PATH"])
        let entries = path.split(separator: ":").map(String.init)
        #expect(entries.contains("\(box.home.path)/.nvm/versions/node/v20.10.0/bin"))
        #expect(!entries.contains("\(box.home.path)/.nvm/versions/node/v18.2.0/bin"))
    }

    @Test func shellOutputWithoutMarkersCountsAsMissing() async throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let claude = try box.makeExecutable("claude")
        let shell = FakeShell(["whence -p -- 'claude'": claude.path])  // no markers
        let locator = CLILocator(shell: shell, home: box.home.path, candidateFolders: [])

        #expect(await locator.locate("claude") == nil)
    }

    @Test func concurrentEnvironmentCallsAskShellOnce() async throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let shell = FakeShell(["print -rn -- $PATH": marked("/a:/b")], delay: .milliseconds(100))
        let locator = CLILocator(shell: shell, home: box.home.path, candidateFolders: [])

        async let one = locator.environment()
        async let two = locator.environment()
        let (first, second) = await (one, two)

        #expect(first["PATH"] == second["PATH"])
        #expect(first["PATH"]?.hasPrefix("/a:/b:") == true)
        #expect(shell.calls.count == 1)
    }

    @Test func failedShellReadIsNotCached() async throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let shell = FakeShell()  // empty answers: no markers
        let locator = CLILocator(shell: shell, home: box.home.path, candidateFolders: [])

        _ = await locator.environment()
        _ = await locator.environment()

        #expect(shell.calls.count == 2)
    }

    @Test func lateWaiterDoesNotDropNewerRead() async throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        // Read 1 fails (no markers) so it is not cached; every later read succeeds.
        let shell = GatedShell(answers: ["", marked("/a:/b")])
        let locator = CLILocator(shell: shell, home: box.home.path, candidateFolders: [])

        let firstWave = (0..<50).map { _ in Task { await locator.environment() } }
        await poll { shell.calls == 1 }
        shell.open(through: 1)
        // These race the first wave's waiters as they resume from the failed read; some
        // start or join read 2, which stays in flight until `openAll()`.
        let secondWave = (0..<50).map { _ in Task { await locator.environment() } }
        await poll { shell.calls >= 2 }
        let thirdWave = (0..<50).map { _ in Task { await locator.environment() } }
        shell.openAll()
        for task in firstWave + secondWave + thirdWave { _ = await task.value }
        let last = await locator.environment()

        #expect(last["PATH"]?.hasPrefix("/a:/b:") == true)
        // Read 1 and read 2 only: no waiter of read 1 cleared read 2 while it was in flight.
        #expect(shell.calls == 2)
    }

    @Test func locateCachesHits() async throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let claude = try box.makeExecutable("claude")
        let shell = FakeShell(["whence -p -- 'claude'": marked(claude.path)])
        let locator = CLILocator(shell: shell, home: box.home.path, candidateFolders: [])

        #expect(await locator.locate("claude")?.path == claude.path)
        #expect(await locator.locate("claude")?.path == claude.path)
        #expect(shell.calls.count == 1)
    }

    @Test func locateDoesNotCacheMisses() async throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let shell = FakeShell(["whence -p -- 'claude'": marked("")])
        let locator = CLILocator(shell: shell, home: box.home.path, candidateFolders: [])

        #expect(await locator.locate("claude") == nil)
        #expect(await locator.locate("claude") == nil)
        #expect(shell.calls.count == 2)
    }

    @Test func cachedHitThatIsGoneIsSearchedAgain() async throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let claude = try box.makeExecutable("claude")
        let shell = FakeShell()
        let locator = CLILocator(shell: shell, home: box.home.path, candidateFolders: [box.bin.path])

        #expect(await locator.locate("claude")?.path == claude.path)
        try FileManager.default.removeItem(at: claude)
        #expect(await locator.locate("claude") == nil)
        #expect(shell.calls.count == 1)  // searched again: candidates, then the shell
    }

    @Test func locateQuotesTheName() async throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let shell = FakeShell()
        let locator = CLILocator(shell: shell, home: box.home.path, candidateFolders: [])

        _ = await locator.locate("it's; rm -rf x")
        #expect(shell.calls.count == 1)
        #expect(shell.calls[0].contains(#"whence -p -- 'it'\''s; rm -rf x'"#))
    }

    @Test func shellQuotingSurvivesARealShell() async throws {
        let value = #"a'b $HOME "c" `d` \e"#
        let shell = LoginShell(executable: "/bin/sh", timeout: 5)
        #expect(try await shell.run("printf %s \(CLILocator.shellQuoted(value))") == value)
    }
}

@Suite struct LoginShellTests {
    @Test func timeoutReturnsEvenWhenGrandchildHoldsPipe() async throws {
        let shell = LoginShell(executable: "/bin/sh", timeout: 0.5)
        let start = ContinuousClock.now
        await #expect(throws: ShellRunnerError.timedOut) {
            try await shell.run("sleep 5 & sleep 5")
        }
        #expect(ContinuousClock.now - start < .seconds(3))
    }

    @Test func returnsStdout() async throws {
        let shell = LoginShell(executable: "/bin/sh", timeout: 5)
        #expect(try await shell.run("printf hi") == "hi")
    }

    @Test func returnsOnExitWhenBackgroundChildHoldsPipe() async throws {
        let shell = LoginShell(executable: "/bin/sh", timeout: 3)
        let start = ContinuousClock.now
        // `sleep 5` keeps stdout open for 5 s; the shell itself exits at once.
        #expect(try await shell.run("sleep 5 & printf hi") == "hi")
        #expect(ContinuousClock.now - start < .milliseconds(1500))
    }

    @Test func timeoutDuringExitGraceReturnsOutput() async throws {
        // The shell exits at once; the timeout fires while the (lengthened) grace waits.
        let shell = LoginShell(executable: "/bin/sh", timeout: 0.5, exitGrace: .milliseconds(1500))
        #expect(try await shell.run("sleep 3 & printf hi") == "hi")
    }

    @Test func nonZeroExitThrowsFailed() async throws {
        let shell = LoginShell(executable: "/bin/sh", timeout: 5)
        await #expect(throws: ShellRunnerError.failed(status: 3)) {
            try await shell.run("printf partial; exit 3")
        }
    }

    @Test func largeOutputArrivesWhole() async throws {
        let shell = LoginShell(executable: "/bin/sh", timeout: 5)
        // 200 000 bytes: more than the pipe buffer, so the reader must drain while the shell runs.
        let output = try await shell.run("i=0; while [ $i -lt 2000 ]; do printf '%0100d' $i; i=$((i+1)); done")
        #expect(output.utf8.count == 200_000)
        #expect(output.hasSuffix(String(repeating: "0", count: 96) + "1999"))
    }
}
