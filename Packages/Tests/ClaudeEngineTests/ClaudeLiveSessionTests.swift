import AppKit
import Foundation
import ShuttleCore
import Synchronization
import Testing
@testable import ClaudeEngine

/// Reads the whole event stream in the background, so a test can wait on it without cancelling it.
final class EventLog: Sendable {
    private let state = Mutex<(events: [EngineEvent], finished: Bool)>(([], false))

    init(_ stream: AsyncStream<EngineEvent>) {
        Task { [self] in
            for await event in stream { state.withLock { $0.events.append(event) } }
            state.withLock { $0.finished = true }
        }
    }

    var events: [EngineEvent] { state.withLock { $0.events } }
    var isFinished: Bool { state.withLock { $0.finished } }

    /// Polls until `condition` holds over the events read so far; false once `timeout` passes.
    func wait(timeout: Duration = .seconds(10), until condition: ([EngineEvent]) -> Bool) async -> Bool {
        await poll(timeout) { condition($0.events) }
    }

    func waitUntilFinished(timeout: Duration = .seconds(10)) async -> Bool {
        await poll(timeout) { $0.finished }
    }

    private func poll(_ timeout: Duration, _ check: ((events: [EngineEvent], finished: Bool)) -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if state.withLock({ check($0) }) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return state.withLock { check($0) }
    }

    static func summary(_ event: EngineEvent) -> String {
        switch event {
        case let .sessionStarted(id, model): "sessionStarted id=\(id) model=\(model ?? "-")"
        case let .turnStarted(origin): "turnStarted(\(origin))"
        case let .assistantText(id, text): "assistantText \(id): \(text.prefix(80))"
        case let .thinking(id, text, _): "thinking \(id): \(text.prefix(80))"
        case let .toolCall(call): "toolCall \(call.name) [\(call.id)]: \(call.summary)"
        case let .toolResult(result): "toolResult [\(result.toolCallID)] isError=\(result.isError)"
        case let .commandChanges(id, files): "commandChanges [\(id)]: \(files.map(\.path))"
        case let .gitActions(id, actions): "gitActions [\(id)]: \(actions)"
        case let .workTitle(id, title): "workTitle [\(id)]: \(title)"
        case let .turnFinished(usage):
            "turnFinished out=\(usage.outputTokens) ms=\(usage.durationMs.map(String.init) ?? "-") outcome=\(usage.outcome)"
        case let .taskStarted(task): "taskStarted \(task.id) \(task.kind): \(task.description)"
        case let .taskUpdated(id, status, endedAt): "taskUpdated \(id) \(status) endedAt=\(endedAt != nil)"
        case let .taskFinished(id, status, _, summary): "taskFinished \(id) \(status): \(summary ?? "-")"
        case let .runningTasks(tasks): "runningTasks \(tasks.map(\.id))"
        case let .scheduledRuns(runs): "scheduledRuns \(runs.map(\.id))"
        case let .taskProgress(progress): "taskProgress \(progress.id): \(progress.activity ?? "-")"
        case let .planUsage(usage): "planUsage \(usage.windows.map { "\($0.key)=\($0.fraction)" })"
        case let .contextUsage(usage): "contextUsage \(usage.usedTokens)/\(usage.windowTokens)"
        case let .checklist(checklist): "checklist \(checklist.items.map(\.id))"
        case let .approvalRequested(request): "approvalRequested \(request.id)"
        case let .approvalWithdrawn(id): "approvalWithdrawn \(id)"
        case let .notice(_, kind, text): "notice \(kind): \(text)"
        case let .permissionDenied(id, name, message, _): "permissionDenied \(name) [\(id ?? "-")]: \(message)"
        case let .permissionModeChanged(mode): "permissionModeChanged \(mode)"
        case let .modelChanged(model): "modelChanged \(model)"
        case let .effortChanged(effort): "effortChanged \(effort)"
        case let .userMessage(id, delivery): "userMessage \(id) \(delivery)"
        case let .catalog(catalog): "catalog models=\(catalog.current.count)+\(catalog.more.count) commands=\(catalog.commands.count)"
        case let .fastModeChanged(isOn, reason): "fastModeChanged \(isOn) \(reason ?? "-")"
        case let .extraFoldersChanged(folders): "extraFoldersChanged \(folders.map(\.path))"
        case let .worktreeChanged(folder): "worktreeChanged \(folder?.path ?? "-")"
        case let .commandOutput(id, text): "commandOutput \(id): \(text.prefix(80))"
        case .compacted: "compacted"
        case let .sessionLine(line): "sessionLine \(line.kind) \(line.name): \(line.text.prefix(80))"
        case let .familyRequested(request): "familyRequested \(request.id): \(request.kind)"
        case let .familyRequestWithdrawn(id): "familyRequestWithdrawn \(id)"
        case let .failure(message): "failure: \(message)"
        case let .ended(code): "ended(exitCode: \(code))"
        }
    }
}

extension [EngineEvent] {
    var turnFinishedCount: Int { filter { if case .turnFinished = $0 { true } else { false } }.count }
    var endedCount: Int { filter { if case .ended = $0 { true } else { false } }.count }
    var failures: [String] { compactMap { if case let .failure(message) = $0 { message } else { nil } } }
}

/// A login shell that never answers, so tests never read the user's shell init files.
struct NoLoginShell: ShellRunner {
    func run(_ script: String) async throws -> String { throw CancellationError() }
}

@discardableResult
func withTempFolder<T>(_ body: (URL) async throws -> T) async throws -> T {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("shuttle-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    return try await body(folder)
}

@Suite struct ClaudeLiveSessionTests {
    private static func fixtureURL() throws -> URL {
        try #require(Bundle.module.url(forResource: FixtureLine.openFixture, withExtension: "ndjson",
                                       subdirectory: "Fixtures"))
    }

    private static func fakeScript() throws -> URL {
        let url = try #require(Bundle.module.url(forResource: "fake-claude", withExtension: "sh", subdirectory: "Fixtures"))
        try #require(FileManager.default.isExecutableFile(atPath: url.path), "fake-claude.sh lost its executable bit")
        return url
    }

    /// The events the mapper makes from the stdin-open fixture after one send.
    private static func fixtureEvents() throws -> [EngineEvent] {
        var mapper = ClaudeEventMapper(folder: URL(fileURLWithPath: "/tmp"))
        var events = mapper.userMessageSent(id: UUID().uuidString.lowercased())
        for line in try FixtureLine.lines() { events += mapper.map(line: line) }
        return events
    }

    /// Opens a session on `fake-claude.sh` in a temp folder and always closes it.
    private func withFakeSession(_ environment: [String: String], resumeSessionID: String? = nil,
                                 newSessionID: String? = nil,
                                 _ body: (any LiveSession, EventLog, URL) async throws -> Void) async throws {
        try await withTempFolder { folder in
            let engine = ClaudeEngine(locator: CLILocator(shell: NoLoginShell()),
                                      executableOverride: try Self.fakeScript(), extraEnvironment: environment,
                                      projectsRoot: folder.appendingPathComponent("projects", isDirectory: true),
                                      tasksRoot: folder.appendingPathComponent("tasks", isDirectory: true))
            let session = try await engine.open(SessionRequest(folder: folder, resumeSessionID: resumeSessionID,
                                                               newSessionID: newSessionID))
            let log = EventLog(session.events)
            do {
                try await body(session, log, folder)
            } catch {
                await session.close()
                throw error
            }
            await session.close()
        }
    }

    /// A session on `/bin/sh -c script`, with short close graces, always closed.
    private func withShellSession(_ script: String, closeGrace: Duration = .milliseconds(200),
                                  killGrace: Duration = .seconds(5), drainAfterExit: Duration = .seconds(2),
                                  _ body: (ClaudeLiveSession, EventLog) async throws -> Void) async throws {
        try await withTempFolder { folder in
            let session = try ClaudeLiveSession(
                executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script],
                environment: ProcessInfo.processInfo.environment, folder: folder,
                closeGrace: closeGrace, killGrace: killGrace, drainAfterExit: drainAfterExit)
            let log = EventLog(session.events)
            do {
                try await body(session, log)
            } catch {
                await session.close()
                throw error
            }
            await session.close()
        }
    }

    private static let readyLine = #"{"type":"system","subtype":"init","session_id":"ready"}"#
    /// An init line whose session id is the shell's pid (`exec` keeps the pid).
    private static let pidLine = #"{"type":"system","subtype":"init","session_id":"'$$'"}"#

    private static func announcedPID(_ log: EventLog) async -> pid_t? {
        guard await log.wait(until: { $0.contains { if case .sessionStarted = $0 { true } else { false } } }) else {
            return nil
        }
        for case let .sessionStarted(id, _) in log.events { return pid_t(id) }
        return nil
    }

    private static func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno != ESRCH }

    // MARK: - Streaming

    @Test(.timeLimit(.minutes(1)))
    func streamsFixtureAndStaysOpenAfterResult() async throws {
        let expected = try Self.fixtureEvents()
        try await withFakeSession(["FAKE_FIXTURE": try Self.fixtureURL().path]) { session, log, _ in
            try await session.send(UserInput(text: "go"))
            #expect(await log.wait { $0.turnFinishedCount >= 2 }, "two turns never finished: \(log.events)")
            let afterTwoTurns = log.events
            #expect(afterTwoTurns == expected)
            #expect(afterTwoTurns.endedCount == 0)

            // Still open after both results: the CLI takes another message.
            try await session.send(UserInput(text: "again"))

            await session.close()
            #expect(await log.waitUntilFinished())
            #expect(Array(log.events.dropFirst(expected.count)) == [.turnStarted(.user), .ended(exitCode: 0)])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func writesUserMessageAsJSONLine() async throws {
        // A relative log path lands in the session's working folder.
        let environment = ["FAKE_FIXTURE": try Self.fixtureURL().path, "FAKE_STDIN_LOG": "stdin.log"]
        try await withFakeSession(environment) { session, log, folder in
            let input = UserInput(text: "go")
            try await session.send(input)
            await session.close()
            let written = try String(contentsOf: folder.appendingPathComponent("stdin.log"), encoding: .utf8)
            #expect(written.hasSuffix("\n"))
            let object = try JSONSerialization.jsonObject(with: Data(written.utf8)) as? NSDictionary
            let expected: NSDictionary = ["type": "user", "uuid": input.id.uuidString.lowercased(),
                                          "message": ["role": "user", "content": "go"]]
            #expect(object == expected)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func exitsEarlyReportsFailureAndEnds() async throws {
        try await withFakeSession(["FAKE_STDERR": "Not logged in"]) { session, log, _ in
            #expect(await log.waitUntilFinished())
            let events = log.events
            #expect(events.count == 2)
            #expect(events.failures.count == 1)
            #expect(events.failures.first?.contains("Not logged in") == true)
            #expect(events.last == .ended(exitCode: 1))

            await #expect(throws: ClaudeEngineError.sessionNotRunning) { try await session.send(UserInput(text: "go")) }
            await session.close()
            #expect(log.events == events)
        }
    }

    // MARK: - Sending

    /// `extraEnvironment` wins over a variable the base environment already has.
    @Test(.timeLimit(.minutes(1)))
    func extraEnvironmentWinsOverTheBase() async throws {
        #expect(ProcessInfo.processInfo.environment["HOME"] != nil)
        let marker = "/tmp/shuttle-fake-home-\(UUID().uuidString)"
        try await withFakeSession(["FAKE_STDERR": "stop", "FAKE_HOME_LOG": "home.log", "HOME": marker]) { _, log, folder in
            #expect(await log.waitUntilFinished())
            let written = try String(contentsOf: folder.appendingPathComponent("home.log"), encoding: .utf8)
            #expect(written == marker + "\n")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func featureVariablesAreSetAndExtraStillWins() async throws {
        try await withFakeSession(["FAKE_STDERR": "stop", "FAKE_ENV_LOG": "env.log"]) { _, log, folder in
            #expect(await log.waitUntilFinished())
            let written = try String(contentsOf: folder.appendingPathComponent("env.log"), encoding: .utf8)
            #expect(written == "changes=1\n")
        }
        try await withFakeSession(["FAKE_STDERR": "stop", "FAKE_ENV_LOG": "env.log",
                                   "CLAUDE_CODE_BASH_EDIT_DIFF": "0"]) { _, log, folder in
            #expect(await log.waitUntilFinished())
            let written = try String(contentsOf: folder.appendingPathComponent("env.log"), encoding: .utf8)
            #expect(written == "changes=0\n")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func emptyResumeIDStartsANewSession() async throws {
        try await withFakeSession(["FAKE_STDERR": "stop"], resumeSessionID: "") { session, log, _ in
            #expect(await log.waitUntilFinished())
            let arguments = try #require(session as? ClaudeLiveSession).launchArguments
            #expect(!arguments.contains("--resume"))
            let idFlag = try #require(arguments.firstIndex(of: "--session-id"))
            #expect(UUID(uuidString: arguments[idFlag + 1]) != nil)
            #expect(arguments[idFlag + 1] == arguments[idFlag + 1].lowercased())
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func requestedSessionIDIsUsed() async throws {
        let id = "0b0b0b0b-1111-4222-8333-444455556666"
        try await withFakeSession(["FAKE_STDERR": "stop"], newSessionID: id) { session, log, _ in
            #expect(await log.waitUntilFinished())
            let arguments = try #require(session as? ClaudeLiveSession).launchArguments
            let idFlag = try #require(arguments.firstIndex(of: "--session-id"))
            #expect(arguments[idFlag + 1] == id)
        }
        try await withFakeSession(["FAKE_STDERR": "stop"], resumeSessionID: id, newSessionID: "ignored") { session, log, _ in
            #expect(await log.waitUntilFinished())
            let arguments = try #require(session as? ClaudeLiveSession).launchArguments
            #expect(!arguments.contains("--session-id") && !arguments.contains("ignored"))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func multilineTextStaysOneJSONLine() async throws {
        let text = "line one\nline \"two\" \\ end"
        let environment = ["FAKE_FIXTURE": try Self.fixtureURL().path, "FAKE_STDIN_LOG": "stdin.log"]
        try await withFakeSession(environment) { session, _, folder in
            try await session.send(UserInput(text: text))
            await session.close()
            let written = try Data(contentsOf: folder.appendingPathComponent("stdin.log"))
            let object = try #require(try JSONSerialization.jsonObject(with: written) as? [String: Any])
            #expect((object["message"] as? [String: Any])?["content"] as? String == text)
        }
    }

    /// The CLI can move a command to the background only once it reports it, a few seconds after its start.
    @Test(.timeLimit(.minutes(1)))
    func sendNowIsRepeatedForACommandReportedLater() async throws {
        let command = #"{"type":"system","subtype":"task_started","task_id":"t","task_type":"local_bash","is_backgrounded":false}"#
        func says(_ text: String) -> String {
            #"{"type":"assistant","message":{"id":"\#(text)","content":[{"type":"text","text":"\#(text)"}]}}"#
        }
        let script = #"""
        answer() {
            read -r line
            id=$(printf '%s' "$line" | sed 's/.*"request_id":"\([^"]*\)".*/\1/')
            printf '{"type":"control_response","response":{"subtype":"success","request_id":"%s","response":{}}}\n' "$id"
        }
        echo '\#(Self.readyLine)'
        answer
        echo '\#(command)'
        answer
        echo '\#(says("repeated"))'
        echo '{"type":"command_lifecycle","command_uuid":"m","state":"started"}'
        echo '\#(command)'
        echo '\#(says("read"))'
        read -r line && echo '\#(says("repeated-after"))'
        """#
        try await withShellSession(script) { session, log in
            #expect(await log.wait { $0.contains(.sessionStarted(id: "ready", model: nil)) })
            try await session.perform(.sendNow)
            func said(_ text: String) -> EngineEvent { .assistantText(messageID: text + "#0", text: text) }
            #expect(await log.wait { $0.contains(said("read")) })
            #expect(log.events.contains(said("repeated")))
            try await Task.sleep(for: .milliseconds(200))
            #expect(!log.events.contains(said("repeated-after")))
        }
    }

    /// A write to a child that closed its stdin throws; it never kills the test process.
    @Test(.timeLimit(.minutes(1)))
    func sendToClosedStdinThrows() async throws {
        try await withShellSession("exec 0<&-; echo '\(Self.readyLine)'; exec sleep 30") { session, log in
            #expect(await log.wait { $0.contains(.sessionStarted(id: "ready", model: nil)) })
            await #expect(throws: ClaudeEngineError.sessionNotRunning) { try await session.send(UserInput(text: "go")) }
            await session.close()
            #expect(await log.waitUntilFinished())
            #expect(log.events.last == .ended(exitCode: 128 + SIGTERM))
        }
    }

    // MARK: - Closing

    @Test(.timeLimit(.minutes(1)))
    func closeIsIdempotentAndEndsOnce() async throws {
        // Closing stdin before any send: the script sees EOF, prints the fixture and exits 0.
        var mapper = ClaudeEventMapper(folder: URL(fileURLWithPath: "/tmp"))
        let printedAfterClose = try FixtureLine.lines().flatMap { mapper.map(line: $0) }
        try await withFakeSession(["FAKE_FIXTURE": try Self.fixtureURL().path]) { session, log, _ in
            async let first: Void = session.close()
            async let second: Void = session.close()
            _ = await (first, second)
            await session.close()
            #expect(await log.waitUntilFinished())
            #expect(log.events == printedAfterClose + [.ended(exitCode: 0)])
            await #expect(throws: ClaudeEngineError.sessionNotRunning) { try await session.send(UserInput(text: "late")) }
        }
    }

    /// An exit caused by close() is not a failure, even with stderr text and a non-zero code.
    @Test(.timeLimit(.minutes(1)))
    func closeTerminatesAProcessThatIgnoresStdinClose() async throws {
        try await withShellSession("echo noise >&2; echo '\(Self.readyLine)'; exec sleep 30") { session, log in
            #expect(await log.wait { !$0.isEmpty })
            await session.close()
            #expect(await log.waitUntilFinished())
            #expect(log.events == [.sessionStarted(id: "ready", model: nil), .ended(exitCode: 128 + SIGTERM)])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func closeKillsAProcessThatIgnoresTerminate() async throws {
        let script = "trap '' TERM; echo noise >&2; echo '\(Self.pidLine)'; exec sleep 30"
        try await withShellSession(script, closeGrace: .milliseconds(100), killGrace: .milliseconds(200)) { session, log in
            let pid = try #require(await Self.announcedPID(log))
            defer { kill(pid, SIGKILL) }
            let started = ContinuousClock.now
            await session.close()
            // Well under the last-resort bound (drainAfterExit 2 s + 5 s after SIGKILL).
            #expect(ContinuousClock.now - started < .seconds(3))
            #expect(!Self.isAlive(pid), "the child survived close()")
            #expect(await log.waitUntilFinished())
            #expect(log.events == [.sessionStarted(id: String(pid), model: nil), .ended(exitCode: 128 + SIGKILL)])
        }
    }

    /// A send blocked on a full stdin pipe (the child never reads) must not keep close() from stopping it.
    @Test(.timeLimit(.minutes(1)))
    func blockedSendDoesNotStallClose() async throws {
        try await withShellSession("echo '\(Self.pidLine)'; exec sleep 30", closeGrace: .milliseconds(200),
                                   killGrace: .milliseconds(200)) { session, log in
            let pid = try #require(await Self.announcedPID(log))
            defer { kill(pid, SIGKILL) }
            let big = UserInput(text: String(repeating: "x", count: 1 << 20))
            let sending = Task { try await session.send(big) }
            // The user turn is emitted in the same actor step that queues the write.
            #expect(await log.wait { $0.contains(.turnStarted(.user)) })
            let started = ContinuousClock.now
            await session.close()
            #expect(ContinuousClock.now - started < .seconds(3))
            #expect(!Self.isAlive(pid), "the child survived close()")
            await #expect(throws: ClaudeEngineError.sessionNotRunning) { try await sending.value }
            #expect(await log.waitUntilFinished())
            #expect(log.events.last == .ended(exitCode: 128 + SIGTERM))
            #expect(log.events.failures.isEmpty)
        }
    }

    /// An exit the CLI makes on its own while close() is waiting is still reported.
    @Test(.timeLimit(.minutes(1)))
    func ownExitDuringCloseIsStillAFailure() async throws {
        try await withFakeSession(["FAKE_STDERR": "Not logged in"]) { session, log, _ in
            await session.close()
            #expect(await log.waitUntilFinished())
            let events = log.events
            #expect(events.count == 2)
            #expect(events.failures.first?.contains("Not logged in") == true)
            #expect(events.last == .ended(exitCode: 1))
        }
    }

    // MARK: - Extra folders

    /// Answers every control and logs stdin to `stdin.log` in the session's folder.
    private static let answeringScript = #"""
        while IFS= read -r line; do
            printf '%s\n' "$line" >> stdin.log
            id=$(printf '%s\n' "$line" | sed -n 's/.*"request_id":"\([^"]*\)".*/\1/p')
            printf '{"type":"control_response","response":{"subtype":"success","request_id":"%s"}}\n' "$id"
        done
        """#

    private func withFolderSession(launchedWith launched: [URL], andItsOwn: Bool = false,
                                   _ body: (ClaudeLiveSession, EventLog, () -> [[String]]) async throws -> Void)
        async throws {
        try await withTempFolder { folder in
            let session = try ClaudeLiveSession(
                executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", Self.answeringScript],
                environment: ["PATH": "/usr/bin:/bin"], folder: folder,
                launchedFolders: andItsOwn ? launched + [folder] : launched)
            let log = EventLog(session.events)
            let sentLists = { () -> [[String]] in
                let text = (try? String(contentsOf: folder.appendingPathComponent("stdin.log"), encoding: .utf8)) ?? ""
                return text.split(separator: "\n").compactMap { line in
                    let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
                    let settings = (object?["request"] as? [String: Any])?["settings"] as? [String: Any]
                    return (settings?["permissions"] as? [String: Any])?["additionalDirectories"] as? [String]
                }
            }
            do {
                try await body(session, log, sentLists)
            } catch {
                await session.close()
                throw error
            }
            await session.close()
        }
    }

    private static let folderA = URL(fileURLWithPath: "/private/shuttle/a", isDirectory: true)
    private static let folderB = URL(fileURLWithPath: "/private/shuttle/b", isDirectory: true)

    @Test(.timeLimit(.minutes(1)))
    func droppingALaunchedFolderNeedsReopen() async throws {
        try await withFolderSession(launchedWith: [Self.folderA]) { session, log, sentLists in
            await #expect(throws: RequiresReopen.self) { try await session.perform(.setExtraFolders([])) }
            // Sent live as well, it still counts as launched.
            try await session.perform(.setExtraFolders([Self.folderA, Self.folderB]))
            await #expect(throws: RequiresReopen.self) { try await session.perform(.setExtraFolders([Self.folderB])) }
            try await session.perform(.setExtraFolders([URL(fileURLWithPath: "/private/shuttle/x/../a")]))
            #expect(sentLists() == [["/private/shuttle/a", "/private/shuttle/b"], ["/private/shuttle/a"]])
            #expect(log.events.count == 2, "\(log.events.map(EventLog.summary))")
            await session.close()
            await #expect(throws: ClaudeEngineError.sessionNotRunning) {
                try await session.perform(.setExtraFolders([]))
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func droppingAFolderAddedLiveIsSent() async throws {
        // The session's own folder is never listed, so leaving it out drops nothing.
        try await withFolderSession(launchedWith: [Self.folderA], andItsOwn: true) { session, log, sentLists in
            try await session.perform(.setExtraFolders([Self.folderA, Self.folderB]))
            try await session.perform(.setExtraFolders([Self.folderA]))
            #expect(sentLists() == [["/private/shuttle/a", "/private/shuttle/b"], ["/private/shuttle/a"]])
            #expect(await log.wait { $0.last == .extraFoldersChanged([Self.folderA]) })
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func engineTellsTheSessionWhatItLaunchedWith() async throws {
        try await withTempFolder { folder in
            let engine = ClaudeEngine(locator: CLILocator(shell: NoLoginShell()),
                                      executableOverride: try Self.fakeScript(),
                                      extraEnvironment: ["FAKE_FIXTURE": try Self.fixtureURL().path],
                                      projectsRoot: folder.appendingPathComponent("projects", isDirectory: true),
                                      tasksRoot: folder.appendingPathComponent("tasks", isDirectory: true))
            let session = try await engine.open(SessionRequest(folder: folder, extraFolders: [Self.folderA]))
            await #expect(throws: RequiresReopen.self) { try await session.perform(.setExtraFolders([])) }
            await session.close()

            let noFolder = SessionRequest(folder: folder, permissionMode: "bypassPermissions",
                                          extraFolders: [Self.folderA], hasNoFolder: true)
            let opened = try #require(try await engine.open(noFolder) as? ClaudeLiveSession)
            #expect(opened.launchArguments.contains(#"{"permissions":{"allow":["WebSearch","WebFetch"]}}"#))
            await #expect(throws: ClaudeNoFolder.takesNoFolders) {
                try await opened.perform(.setExtraFolders([Self.folderA]))
            }
            let flag = try #require(opened.launchArguments.firstIndex(of: "--permission-mode"))
            #expect(opened.launchArguments[flag + 1] == "bypassPermissions")
            #expect(!opened.launchArguments.contains("--add-dir"))
            try await opened.perform(.setExtraFolders([]))
            await opened.close()
        }
    }

    // MARK: - terminateNow (app quit)

    /// Blocks the thread (no suspension point) until every pid is gone or a zombie, or `timeout` passes.
    private static func blockUntilGone(_ pids: [pid_t], timeout: Duration = .seconds(5)) -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if pids.allSatisfy({ !isRunning($0) }) { return true }
            usleep(10_000)
        }
        return pids.allSatisfy { !isRunning($0) }
    }

    /// True while `pid` exists and is not a zombie.
    private static func isRunning(_ pid: pid_t) -> Bool {
        var info = proc_bsdinfo()
        let size = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
        guard size == Int32(MemoryLayout<proc_bsdinfo>.size) else { return false }
        return info.pbi_status != SZOMB
    }

    /// The pids a `terminateScript` announced: the CLI stand-in and its background command.
    private static func announcedPIDs(_ log: EventLog) async -> (cli: pid_t, child: pid_t)? {
        guard await log.wait(until: { $0.contains { if case .sessionStarted = $0 { true } else { false } } }) else {
            return nil
        }
        for case let .sessionStarted(id, _) in log.events {
            let parts = id.split(separator: " ").compactMap { pid_t($0) }
            if parts.count == 2 { return (parts[0], parts[1]) }
        }
        return nil
    }

    /// Starts a background command, announces both pids and never reads stdin, as the CLI does then.
    private static let terminateScript =
        #"sleep 317 & echo '{"type":"system","subtype":"init","session_id":"'"$$ $!"'"}'; wait"#

    /// The check blocks the thread right after the call, so nothing asynchronous can be what stops them.
    @Test(.timeLimit(.minutes(1)))
    func terminateNowStopsTheCLIAndItsBackgroundCommandAtOnce() async throws {
        try await withShellSession(Self.terminateScript, closeGrace: .seconds(30)) { session, log in
            let pids = try #require(await Self.announcedPIDs(log))
            defer { kill(pids.child, SIGKILL); kill(pids.cli, SIGKILL) }
            #expect(Self.isRunning(pids.cli) && Self.isRunning(pids.child))
            session.terminateNow()
            #expect(Self.blockUntilGone([pids.cli, pids.child]), "the CLI or its command survived terminateNow()")
            #expect(await log.waitUntilFinished())
            // An exit the app asked for is not a failure.
            #expect(log.events.failures.isEmpty)
            #expect(log.events.last == .ended(exitCode: 128 + SIGTERM))
        }
    }

    /// The app quits while `close()` is still in its stdin grace.
    @Test(.timeLimit(.minutes(1)))
    func terminateNowDuringTheCloseGraceStopsTheCLI() async throws {
        try await withShellSession(Self.terminateScript, closeGrace: .seconds(30)) { session, log in
            let pids = try #require(await Self.announcedPIDs(log))
            defer { kill(pids.child, SIGKILL); kill(pids.cli, SIGKILL) }
            let closing = Task { await session.close() }
            try await Task.sleep(for: .milliseconds(200))
            #expect(Self.isRunning(pids.cli), "the CLI exited before terminateNow()")
            session.terminateNow()
            #expect(Self.blockUntilGone([pids.cli, pids.child]), "the CLI or its command survived terminateNow()")
            await closing.value
            #expect(log.events.last == .ended(exitCode: 128 + SIGTERM))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func terminateNowAfterTheEndDoesNothing() async throws {
        try await withShellSession("exit 0") { session, log in
            #expect(await log.waitUntilFinished())
            session.terminateNow()
            #expect(log.events == [.ended(exitCode: 0)])
        }
    }

    // MARK: - Output edges

    @Test(.timeLimit(.minutes(1)))
    func partialLastLineIsDecodedAtExit() async throws {
        let result = #"{"type":"result","usage":{"input_tokens":1,"output_tokens":2},"is_error":false}"#
        try await withShellSession("printf '%s' '\(result)'") { _, log in
            #expect(await log.waitUntilFinished())
            let usage = TurnUsage(inputTokens: 1, outputTokens: 2, cacheCreationTokens: 0, cacheReadTokens: 0,
                                  durationMs: nil, outcome: .completed)
            #expect(log.events == [.turnFinished(usage), .ended(exitCode: 0)])
        }
    }

    /// Output written after the exit arrives before `.ended`: the session waits for both pipes' EOF.
    @Test(.timeLimit(.minutes(1)))
    func outputAfterExitArrivesBeforeEnded() async throws {
        let result = #"{"type":"result","usage":{"input_tokens":1,"output_tokens":2},"is_error":false}"#
        let script = "(sleep 0.3; echo '\(result)'; echo late-error >&2) & exit 2"
        // A long drain bound, so only the EOF path can end the session in time.
        try await withShellSession(script, drainAfterExit: .seconds(30)) { _, log in
            #expect(await log.waitUntilFinished())
            let usage = TurnUsage(inputTokens: 1, outputTokens: 2, cacheCreationTokens: 0, cacheReadTokens: 0,
                                  durationMs: nil, outcome: .completed)
            #expect(log.events == [.turnFinished(usage), .failure(message: "late-error"), .ended(exitCode: 2)])
        }
    }

    /// A crash seen before close() began is still reported.
    @Test(.timeLimit(.minutes(1)))
    func exitBeforeCloseIsStillAFailure() async throws {
        // The child holds the pipes for a second, so the session is still draining when close() starts.
        try await withShellSession("sleep 1 & echo boom >&2; exit 3", drainAfterExit: .seconds(30)) { session, log in
            let deadline = ContinuousClock.now + .seconds(10)
            while !(await session.hasExited), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(await session.hasExited)
            await session.close()
            #expect(await log.waitUntilFinished())
            #expect(log.events == [.failure(message: "boom"), .ended(exitCode: 3)])
        }
    }

    @Test func launchFailureThrows() async throws {
        try await withTempFolder { folder in
            #expect(throws: (any Error).self) {
                _ = try ClaudeLiveSession(executable: folder.appendingPathComponent("no-such-cli"), arguments: [],
                                          environment: [:], folder: folder)
            }
            #expect(throws: (any Error).self) {
                _ = try ClaudeLiveSession(executable: URL(fileURLWithPath: "/bin/sh"), arguments: [],
                                          environment: [:], folder: folder.appendingPathComponent("missing"))
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func nonZeroExitWithoutStderrIsNotAFailure() async throws {
        try await withShellSession("exit 4") { _, log in
            #expect(await log.waitUntilFinished())
            #expect(log.events == [.ended(exitCode: 4)])
        }
    }

    /// A grandchild holds the pipes after the CLI exits: the session still ends, with the stderr read so far.
    @Test(.timeLimit(.minutes(1)))
    func endsWhenAGrandchildHoldsThePipesOpen() async throws {
        let script = #"sleep 30 & echo "child $!" >&2; exit 3"#
        try await withShellSession(script, drainAfterExit: .milliseconds(300)) { _, log in
            let finished = await log.waitUntilFinished()
            let events = log.events
            // Read the orphan's pid before anything can throw, and always kill it.
            let orphan = events.failures.first.flatMap { pid_t($0.split(separator: " ").last ?? "") }
            defer { if let orphan { kill(orphan, SIGKILL) } }
            #expect(finished)
            let message = try #require(events.failures.first)
            #expect(orphan != nil)
            #expect(message.hasPrefix("child "))
            #expect(events.last == .ended(exitCode: 3))
            #expect(events.count == 2)
        }
    }
}

@Suite struct ClaudeEngineAvailabilityTests {
    @Test func descriptorNamesClaude() {
        let modes = [
            PermissionModeOption(id: "default", name: "Manual", summary: "Asks before edits and most commands"),
            PermissionModeOption(id: "acceptEdits", name: "Accept edits", summary: "Edits project files without asking"),
            PermissionModeOption(id: "plan", name: "Plan", summary: "Explores and proposes a plan before editing"),
            PermissionModeOption(id: "auto", name: "Auto", summary: "A safety check reviews each action"),
            PermissionModeOption(id: "bypassPermissions", name: "Bypass permissions",
                                 summary: "Runs everything without asking"),
        ]
        let capabilities = EngineCapabilities(acceptsInputMidTurn: true, canInterrupt: true, canStopTasks: true,
                                              changesModelInPlace: true, changesEffortInPlace: true,
                                              permissionModes: modes,
                                              modesWithoutAsking: ["bypassPermissions"], supportsFastMode: true,
                                              attachmentKinds: [.image, .document, .file], addsFoldersInPlace: true,
                                              opensAhead: true, canSendNow: true,
                                              hasSubSessions: true, canGoBack: true, canBeGivenMacApps: true)
        #expect(ClaudeEngine().descriptor == EngineDescriptor(id: .claude, displayName: "Claude Code", cliName: "claude",
                                                              capabilities: capabilities,
                                                              bundledCatalog: ClaudeBundledCatalog.catalog,
                                                              usagePageURL: URL(string: "https://claude.ai/settings/usage"),
                                                              companionApp: CompanionApp(
                                                                  name: "Claude Desktop",
                                                                  sessionLinkPrefix: "claude://resume?session="),
            sideChatNote: "It knows what was said here, but can't open files or run anything.", logo: ClaudeLogo.logo,
            setup: AgentSetup(installCommand: "brew install --cask claude-code@latest", signInCommand: "claude auth login")))
    }

    @Test func theLogoCanBeRead() throws {
        let image = try #require(NSImage(data: Data(ClaudeLogo.logo.svg.utf8)))
        #expect(image.isValid && image.size.width == image.size.height && image.size.width > 0)
    }

    @Test func overrideIsInstalled() async {
        let url = URL(fileURLWithPath: "/bin/echo")
        #expect(await ClaudeEngine(executableOverride: url).availability() == .installed(executable: url))
    }

    @Test func missingCLIIsReportedAndOpenThrows() async throws {
        let locator = CLILocator(shell: NoLoginShell(), homebrewPrefixes: [])
        let engine = ClaudeEngine(locator: locator)
        #expect(await engine.availability() == .missing(cliName: "claude"))
        try await withTempFolder { folder in
            await #expect(throws: ClaudeEngineError.self) { _ = try await engine.open(SessionRequest(folder: folder)) }
        }
    }
}
