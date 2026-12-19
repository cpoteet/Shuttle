import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

// See docs/notes/implementation-notes.md#live-cli-tests
@Suite(.serialized) struct LiveClaudeTests {
    static let enabled = ProcessInfo.processInfo.environment["SHUTTLE_LIVE_TESTS"] == "1"
    static let prompt = "Use the Bash tool with run_in_background=true to run: sleep 8 && echo bg-done. "
        + "Then immediately reply with the single word started. Do not wait for it."

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func backgroundTaskEndToEnd() async throws {
        let engine = ClaudeEngine(extraArguments: ["--allowedTools", "Bash"])
        try await withTempFolder { folder in
            let session = try await engine.open(SessionRequest(folder: folder, model: "haiku", permissionMode: "auto"))
            let log = EventLog(session.events)
            let sawEverything: Bool
            do {
                try await session.send(UserInput(text: Self.prompt))
                sawEverything = await log.wait(timeout: .seconds(90)) { events in
                    events.contains { if case .taskStarted = $0 { true } else { false } }
                        && events.contains { if case .taskFinished(_, .completed, _, _) = $0 { true } else { false } }
                        && events.turnFinishedCount >= 2
                }
            } catch {
                await session.close()
                throw error
            }
            await session.close()
            #expect(await log.waitUntilFinished())

            let events = log.events
            print("LIVE event summary (\(events.count) events):")
            for event in events { print("LIVE| \(EventLog.summary(event))") }

            #expect(sawEverything, "no taskStarted, completed taskFinished and two turnFinished within 90 s")
            #expect(events.endedCount == 1)
            if case .ended = events.last {} else { Issue.record("last event is not .ended") }
            // The CLI's own follow-up turn starts after the task's outcome arrives.
            let finished = events.firstIndex { if case .taskFinished(_, .completed, _, _) = $0 { true } else { false } }
            let agentTurn = events.lastIndex(of: .turnStarted(.agent))
            #expect(finished != nil && agentTurn != nil && agentTurn! > finished!, "agent turn not after taskFinished")

            // The CLI uses the session id Shuttle chose.
            let live = try #require(session as? ClaudeLiveSession)
            let idFlag = try #require(live.launchArguments.firstIndex(of: "--session-id"))
            let chosenID = live.launchArguments[idFlag + 1]
            #expect(events.contains { if case .sessionStarted(chosenID, _) = $0 { true } else { false } })
        }
    }

    /// A quit while a background command runs: nothing may outlive the app.
    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func terminateNowStopsClaudeAndItsBackgroundCommand() async throws {
        let engine = ClaudeEngine(extraArguments: ["--allowedTools", "Bash"])
        let prompt = "Use the Bash tool with run_in_background=true to run: sleep 313. "
            + "Then immediately reply with the single word started. Do not wait for it."
        try await withTempFolder { folder in
            let session = try await engine.open(SessionRequest(folder: folder, model: "haiku", permissionMode: "auto"))
            let live = try #require(session as? ClaudeLiveSession)
            let log = EventLog(session.events)
            let cli = try #require(live.processID)
            var started: [ProcessRow] = []
            defer {
                // Only what this test started: the CLI and its descendants seen before the stop.
                for pid in [cli] + started.map(\.pid) where Self.isRunning(pid) { kill(pid, SIGKILL) }
            }
            try await session.send(UserInput(text: prompt))
            // The background command is running once a `sleep 313` descends from the CLI.
            let deadline = ContinuousClock.now + .seconds(90)
            while ContinuousClock.now < deadline {
                started = Self.descendants(of: cli)
                if started.contains(where: { $0.command.contains("sleep 313") }) { break }
                try await Task.sleep(for: .milliseconds(200))
            }
            print("LIVE| claude pid=\(cli) pgid=\(getpgid(cli))")
            for row in started { print("LIVE| descendant pid=\(row.pid) ppid=\(row.ppid) pgid=\(row.pgid) \(row.command)") }
            let sleeper = try #require(started.first { $0.command.contains("sleep 313") }, "no background sleep started")

            session.terminateNow()

            let gone = await Self.waitUntilGone([cli] + started.map(\.pid), timeout: .seconds(15))
            let survivors = ([cli] + started.map(\.pid)).filter { Self.isRunning($0) }
            print("LIVE| after terminateNow: survivors=\(survivors)")
            #expect(gone, "still running after terminateNow(): \(survivors)")
            #expect(!Self.isRunning(sleeper.pid), "the background sleep survived")
            await session.close()
            #expect(await log.waitUntilFinished())
            for event in log.events { print("LIVE| \(EventLog.summary(event))") }
        }
    }

    // MARK: - Controls and approvals

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func approveDenyAndAllowForSession() async throws {
        let userSettings = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
        let userSettingsDate = Self.modificationDate(userSettings)
        try await withLiveSession("approvals", mode: "default") { session, log, folder in
            let one = try await Self.runTurn(session, log, Self.bashPrompt("touch one.txt")) { request in
                Self.isBash(request, running: "touch one.txt") ? .allow : Self.unexpected(request)
            }
            #expect(Self.isBash(one.approvals.first, running: "touch one.txt"))
            #expect(one.outcome == .completed)
            #expect(Self.exists("one.txt", in: folder))

            let two = try await Self.runTurn(session, log, Self.bashPrompt("touch two.txt")) { request in
                Self.isBash(request, running: "touch two.txt") ? .deny(message: "No") : Self.unexpected(request)
            }
            #expect(Self.isBash(two.approvals.first, running: "touch two.txt"))
            #expect(two.outcome == .completed)
            #expect(!Self.exists("two.txt", in: folder))

            var offered = false
            let three = try await Self.runTurn(session, log, Self.bashPrompt("touch three.txt")) { request in
                guard Self.isBash(request, running: "touch three.txt"), case .tool(_, _, _, true) = request.kind, !offered else {
                    return Self.unexpected(request)
                }
                offered = true
                return .allowForSession
            }
            try #require(offered, "the prompt did not offer allow for session: \(three.approvals)")
            #expect(Self.isBash(three.approvals.first, running: "touch three.txt"))
            #expect(three.outcome == .completed)
            #expect(Self.exists("three.txt", in: folder))

            try FileManager.default.removeItem(at: folder.appendingPathComponent("three.txt"))
            let again = try await Self.runTurn(session, log, Self.bashPrompt("touch three.txt"))
            #expect(again.approvals.isEmpty, "prompted again: \(again.approvals)")
            #expect(again.commands.contains { $0.contains("touch three.txt") }, "commands run: \(again.commands)")
            #expect(Self.exists("three.txt", in: folder))

            #expect(!Self.exists(".claude/settings.local.json", in: folder))
            let modes = log.events.compactMap { if case .permissionModeChanged(let mode) = $0 { mode } else { nil } }
            #expect(modes.allSatisfy { $0 == "default" }, "modes reported: \(modes)")
        }
        #expect(!Self.exists(".claude/settings.local.json", in: Self.repoRoot))
        let settingsLines = Self.gitStatus().filter { $0.contains("settings") }
        #expect(settingsLines.isEmpty, "git status: \(settingsLines)")
        #expect(Self.modificationDate(userSettings) == userSettingsDate, "~/.claude/settings.json changed")
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func questionAcceptsFreeText() async throws {
        try await withLiveSession("question", mode: "default") { session, log, _ in
            let prompt = "Use the AskUserQuestion tool to ask me exactly one single-choice question, "
                + "\"Which color do you prefer?\", with exactly two options: Red and Blue. Use no other tool. "
                + "After I answer, reply with one short sentence that names the color I chose."
            let turn = try await Self.runTurn(session, log, prompt) { request in
                guard case .questions(let questions) = request.kind, let first = questions.first else {
                    return .deny(message: "Only the question was expected.")
                }
                return .answer([first.question: ["Purple"]])
            }
            #expect(turn.approvals.count == 1, "prompts: \(turn.approvals)")
            let request = try #require(turn.approvals.first)
            guard case .questions(let questions) = request.kind else {
                Issue.record("not a question card: \(request.kind)")
                return
            }
            #expect(questions.count == 1)
            #expect(questions.first?.options.count == 2)
            #expect(questions.first?.allowsMultiple == false)
            #expect(turn.outcome == .completed)
            let reply = turn.text(after: request)
            #expect(reply.localizedCaseInsensitiveContains("purple"), "reply: \(reply)")
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func interruptStopsAForegroundCommand() async throws {
        try await withLiveSession("interrupt", mode: "auto", extraArguments: ["--allowedTools", "Bash"]) { session, log, _ in
            let cli = try #require(session.processID)
            let start = log.events.count
            try await session.send(UserInput(text: "Use the Bash tool with run_in_background=false to run exactly "
                + "this command and nothing else: sleep 30 && echo slept"))
            let task = try await Self.first(log, after: start, within: .seconds(90), "taskStarted") {
                if case .taskStarted(let task) = $0 { task } else { nil }
            }
            let sleepers = await Self.descendants(of: cli, running: "sleep 30", within: .seconds(10))
            #expect(!sleepers.isEmpty, "no sleep 30 under the CLI")

            let mark = log.events.count
            let sent = ContinuousClock.now
            try await session.perform(.interrupt)
            let outcome = try await Self.first(log, after: mark, within: .seconds(15), "turnFinished") {
                if case .turnFinished(let usage) = $0 { usage.outcome } else { nil }
            }
            print("LIVE| interrupt to turnFinished: \(ContinuousClock.now - sent)")
            #expect(outcome == .interrupted)
            let status = try await Self.first(log, after: start, within: .seconds(15), "taskFinished \(task.id)") {
                if case .taskFinished(task.id, let status, _, _) = $0 { status } else { nil }
            }
            #expect(status == .stopped)
            #expect(await Self.waitUntilGone(sleepers.map(\.pid), timeout: .seconds(10)), "sleep 30 survived")

            let next = try await Self.runTurn(session, log, "Reply with the single word ok. Do not use any tools.")
            #expect(next.outcome == .completed)
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func modeModelAndEffortChangeInPlace() async throws {
        try await withLiveSession("controls", mode: "auto") { session, log, _ in
            let ready = try await Self.runTurn(session, log, "Reply with the single word ready. Do not use any tools.")
            #expect(ready.outcome == .completed)

            var mark = log.events.count
            try await session.perform(.setPermissionMode("plan"))
            _ = try await Self.first(log, after: mark, within: .seconds(10), "permissionModeChanged(plan)") {
                $0 == .permissionModeChanged("plan") ? true : nil
            }
            mark = log.events.count
            try await session.perform(.setModel("sonnet"))
            let model = try await Self.first(log, after: mark, within: .seconds(10), "modelChanged") {
                if case .modelChanged(let model) = $0 { model } else { nil }
            }
            #expect(model.contains("sonnet"), "model: \(model)")
            mark = log.events.count
            try await session.perform(.setEffort("low"))
            _ = try await Self.first(log, after: mark, within: .seconds(10), "effortChanged(low)") {
                $0 == .effortChanged("low") ? true : nil
            }

            let done = try await Self.runTurn(session, log, "Reply with the single word done. Do not use any tools.")
            #expect(done.outcome == .completed)
            #expect(!log.events.contains { if case .ended = $0 { true } else { false } })
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func sendWhileWorkingQueues() async throws {
        try await withLiveSession("midturn", mode: "auto") { session, log, _ in
            let story = UserInput(text: "Without using any tools, write a 600-word story about a lighthouse keeper.")
            let second = UserInput(text: "Also, separately, reply with the single word BANANA. Do not use any tools.")
            let start = log.events.count
            try await session.send(story)
            _ = try await Self.first(log, after: start, within: .seconds(60), "story started") {
                $0 == .userMessage(id: story.id, delivery: .started) ? true : nil
            }
            try await Task.sleep(for: .seconds(1))
            try await session.send(second)
            _ = try await Self.first(log, after: start, within: .seconds(120), "second completed") {
                $0 == .userMessage(id: second.id, delivery: .completed) ? true : nil
            }
            let secondStarted = try #require(log.events.firstIndex(of: .userMessage(id: second.id, delivery: .started)))
            _ = try await Self.first(log, after: secondStarted + 1, within: .seconds(60), "turnFinished after second") {
                if case .turnFinished = $0 { true } else { nil }
            }

            let events = Array(log.events.dropFirst(start))
            let deliveries = events.compactMap { if case .userMessage(second.id, let delivery) = $0 { delivery } else { nil } }
            #expect(deliveries == [.queued, .started, .completed])
            let origins = events.compactMap { if case .turnStarted(let origin) = $0 { origin } else { nil } }
            #expect(!origins.isEmpty && origins.allSatisfy { $0 == .user }, "turn origins: \(origins)")
            let outcomes = events.compactMap { if case .turnFinished(let usage) = $0 { usage.outcome } else { nil } }
            #expect(outcomes.allSatisfy { $0 == .completed }, "outcomes: \(outcomes)")
            #expect(origins.count == outcomes.count, "turns started \(origins.count), finished \(outcomes.count)")
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func stopTaskEndsABackgroundCommand() async throws {
        try await withLiveSession("stoptask", mode: "auto", extraArguments: ["--allowedTools", "Bash"]) { session, log, _ in
            let cli = try #require(session.processID)
            let start = log.events.count
            try await session.send(UserInput(text: "Use the Bash tool with run_in_background=true to run exactly this "
                + "command and nothing else: sleep 300. Then immediately reply with the single word started. "
                + "Do not wait for it."))
            let task = try await Self.first(log, after: start, within: .seconds(90), "taskStarted") {
                if case .taskStarted(let task) = $0 { task } else { nil }
            }
            _ = try await Self.first(log, after: start, within: .seconds(90), "turnFinished") {
                if case .turnFinished = $0 { true } else { nil }
            }
            let sleepers = await Self.descendants(of: cli, running: "sleep 300", within: .seconds(10))
            #expect(!sleepers.isEmpty, "no sleep 300 under the CLI")

            let mark = log.events.count
            let sent = ContinuousClock.now
            try await session.perform(.stopTask(id: task.id))
            let status = try await Self.first(log, after: mark, within: .seconds(15), "taskFinished \(task.id)") {
                if case .taskFinished(task.id, let status, _, _) = $0 { status } else { nil }
            }
            print("LIVE| stop_task to taskFinished: \(ContinuousClock.now - sent)")
            #expect(status == .stopped)
            #expect(await Self.waitUntilGone(sleepers.map(\.pid), timeout: .seconds(10)), "sleep 300 survived")
            #expect(Self.descendants(of: cli).filter { $0.command.contains("sleep 300") }.isEmpty)
        }
    }

    // MARK: - Live session helpers

    struct LiveTestFailure: Error, CustomStringConvertible {
        let description: String
    }

    struct LiveTurn {
        let events: [EngineEvent]
        let approvals: [ApprovalRequest]

        var outcome: TurnOutcome? {
            events.compactMap { if case .turnFinished(let usage) = $0 { usage.outcome } else { nil } }.last
        }

        var commands: [String] {
            events.compactMap { if case .toolCall(_, "Bash", let summary) = $0 { summary } else { nil } }
        }

        func text(after request: ApprovalRequest) -> String {
            let answered = events.firstIndex(of: .approvalRequested(request)).map { $0 + 1 } ?? 0
            return events[answered...]
                .compactMap { if case .assistantText(_, let text) = $0 { text } else { nil } }
                .joined(separator: "\n")
        }
    }

    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static func bashPrompt(_ command: String) -> String {
        "Use the Bash tool to run exactly this command and nothing else: \(command)\n"
            + "If it is refused, do not try again or try anything else; reply with the single word refused. "
            + "Otherwise reply with the single word done."
    }

    static func isBash(_ request: ApprovalRequest?, running command: String) -> Bool {
        guard case .tool("Bash", let summary, _, _) = request?.kind else { return false }
        return summary.trimmingCharacters(in: .whitespacesAndNewlines) == command
    }

    static func unexpected(_ request: ApprovalRequest) -> ApprovalDecision {
        Issue.record("Unexpected request: \(request.kind)")
        return .deny(message: "Unexpected request")
    }

    static func exists(_ path: String, in folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(path).path)
    }

    static func modificationDate(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// A session in `.superpowers/spikes/runs/p2-live-<name>`, always closed; nothing it started may outlive it.
    private func withLiveSession(_ name: String, mode: String, extraArguments: [String] = [],
                                 _ body: (ClaudeLiveSession, EventLog, URL) async throws -> Void) async throws {
        let leaked = ProcessInfo.processInfo.environment.keys
            .filter { key in ["CLAUDE", "ANTHROPIC", "MCP_"].contains { key.hasPrefix($0) } }.sorted()
        try #require(leaked.isEmpty, "unset these before a live run: \(leaked)")
        try #require(Self.exists(".git", in: Self.repoRoot))
        let folder = Self.repoRoot.appendingPathComponent(".superpowers/spikes/runs/p2-live-\(name)", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let engine = ClaudeEngine(extraArguments: extraArguments)
        let session = try await engine.open(SessionRequest(folder: folder, model: "haiku", permissionMode: mode))
        let log = EventLog(session.events)
        var failure: (any Error)?
        var started: [pid_t] = []
        if let live = session as? ClaudeLiveSession, let cli = live.processID {
            do { try await body(live, log, folder) } catch { failure = error }
            started = [cli] + Self.descendants(of: cli).map(\.pid)
        } else {
            Issue.record("the session is not a running ClaudeLiveSession")
        }
        await session.close()
        #expect(await log.waitUntilFinished())
        let gone = await Self.waitUntilGone(started, timeout: .seconds(15))
        let survivors = started.filter { Self.isRunning($0) }
        for pid in survivors { kill(pid, SIGKILL) }
        #expect(gone, "still running after close: \(survivors)")
        for event in log.events { print("LIVE[\(name)]| \(EventLog.summary(event))") }
        if let failure { throw failure }
    }

    /// Sends `text` and answers each prompt with `decide` until the turn finishes.
    static func runTurn(_ session: ClaudeLiveSession, _ log: EventLog, _ text: String,
                        timeout: Duration = .seconds(120),
                        decide: (ApprovalRequest) -> ApprovalDecision = { _ in .deny(message: "Not expected.") })
        async throws -> LiveTurn {
        let start = log.events.count
        try await session.send(UserInput(text: text))
        var approvals: [ApprovalRequest] = []
        let deadline = ContinuousClock.now + timeout
        while true {
            let events = Array(log.events.dropFirst(start))
            let requests = events.compactMap { if case .approvalRequested(let request) = $0 { request } else { nil } }
            for request in requests.dropFirst(approvals.count) {
                approvals.append(request)
                let decision = decide(request)
                print("LIVE| \(request.kind) -> \(decision)")
                try await session.respond(to: request.id, with: decision)
            }
            if events.contains(where: { if case .turnFinished = $0 { true } else { false } }) {
                return LiveTurn(events: events, approvals: approvals)
            }
            if events.contains(where: { if case .ended = $0 { true } else { false } }) {
                throw LiveTestFailure(description: "the session ended during the turn for: \(text)")
            }
            guard ContinuousClock.now < deadline else {
                throw LiveTestFailure(description: "no turnFinished within \(timeout) for: \(text)")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// The first event after `start` that `match` picks; throws on a prompt, the session's end or the timeout.
    static func first<T>(_ log: EventLog, after start: Int, within timeout: Duration, _ what: String,
                         _ match: (EngineEvent) -> T?) async throws -> T {
        let deadline = ContinuousClock.now + timeout
        while true {
            let events = log.events.dropFirst(start)
            for event in events { if let hit = match(event) { return hit } }
            if let prompt = events.first(where: { if case .approvalRequested = $0 { true } else { false } }) {
                throw LiveTestFailure(description: "unexpected prompt before \(what): \(prompt)")
            }
            if events.contains(where: { if case .ended = $0 { true } else { false } }) {
                throw LiveTestFailure(description: "the session ended before \(what)")
            }
            guard ContinuousClock.now < deadline else {
                throw LiveTestFailure(description: "no \(what) within \(timeout)")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    static func descendants(of root: pid_t, running command: String, within timeout: Duration) async -> [ProcessRow] {
        let deadline = ContinuousClock.now + timeout
        while true {
            let rows = descendants(of: root).filter { $0.command.contains(command) }
            if !rows.isEmpty || ContinuousClock.now >= deadline { return rows }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    static func gitStatus() -> [String] {
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["-C", repoRoot.path, "--no-optional-locks", "status", "--short", "--untracked-files=all"]
        let pipe = Pipe()
        git.standardOutput = pipe
        guard (try? git.run()) != nil else { return ["git status could not run"] }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        git.waitUntilExit()
        return output.split(separator: "\n").map(String.init)
    }

    struct ProcessRow {
        let pid: pid_t
        let ppid: pid_t
        let pgid: pid_t
        let command: String
    }

    static func descendants(of root: pid_t) -> [ProcessRow] {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-A", "-o", "pid=,ppid=,pgid=,command="]
        let pipe = Pipe()
        ps.standardOutput = pipe
        guard (try? ps.run()) != nil else { return [] }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ps.waitUntilExit()
        let rows: [ProcessRow] = output.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard fields.count == 4, let pid = pid_t(fields[0]), let ppid = pid_t(fields[1]),
                  let pgid = pid_t(fields[2]) else { return nil }
            return ProcessRow(pid: pid, ppid: ppid, pgid: pgid, command: String(fields[3]))
        }
        var found: [ProcessRow] = []
        var frontier: Set<pid_t> = [root]
        while !frontier.isEmpty {
            let children = rows.filter { frontier.contains($0.ppid) }
            found += children
            frontier = Set(children.map(\.pid))
        }
        return found
    }

    /// True while `pid` exists and is not a zombie.
    static func isRunning(_ pid: pid_t) -> Bool {
        var info = proc_bsdinfo()
        let size = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
        guard size == Int32(MemoryLayout<proc_bsdinfo>.size) else { return false }
        return info.pbi_status != SZOMB
    }

    static func waitUntilGone(_ pids: [pid_t], timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if !pids.contains(where: isRunning) { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return !pids.contains(where: isRunning)
    }
}
