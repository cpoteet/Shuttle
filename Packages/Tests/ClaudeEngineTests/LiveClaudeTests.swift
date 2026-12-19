import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

/// Runs the real `claude` CLI (model haiku, a temp folder as cwd). Skipped unless
/// `SHUTTLE_LIVE_TESTS=1`. Run with the host session's CLAUDE*/ANTHROPIC*/MCP_* variables
/// unset to mirror a Finder launch.
@Suite struct LiveClaudeTests {
    static let enabled = ProcessInfo.processInfo.environment["SHUTTLE_LIVE_TESTS"] == "1"
    static let prompt = "Use the Bash tool with run_in_background=true to run: sleep 8 && echo bg-done. "
        + "Then immediately reply with the single word started. Do not wait for it."

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func backgroundTaskEndToEnd() async throws {
        let engine = ClaudeEngine(extraArguments: ["--allowedTools", "Bash"])
        try await withTempFolder { folder in
            let session = try await engine.open(SessionRequest(folder: folder, model: "haiku"))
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

    /// I1, against the real CLI: a quit while a background command runs. `terminateNow()`
    /// must stop `claude` and the command it started; nothing may outlive the app.
    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func terminateNowStopsClaudeAndItsBackgroundCommand() async throws {
        let engine = ClaudeEngine(extraArguments: ["--allowedTools", "Bash"])
        let prompt = "Use the Bash tool with run_in_background=true to run: sleep 313. "
            + "Then immediately reply with the single word started. Do not wait for it."
        try await withTempFolder { folder in
            let session = try await engine.open(SessionRequest(folder: folder, model: "haiku"))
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

    struct ProcessRow {
        let pid: pid_t
        let ppid: pid_t
        let pgid: pid_t
        let command: String
    }

    /// Every process below `root`, from one `ps` snapshot.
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
