import CoreGraphics
import Foundation
import ImageIO
import ShuttleCore
import Testing
import UniformTypeIdentifiers
@testable import ClaudeEngine

// See docs/notes/implementation-notes.md#live-cli-tests
@Suite(.serialized) struct LiveClaudeTests {
    static let enabled = ["SHUTTLE_LIVE_CLAUDE", "SHUTTLE_LIVE_TESTS"].contains {
        ProcessInfo.processInfo.environment[$0] == "1"
    }
    /// The copy the check command names; nil is the one the app would find.
    static let executable = ProcessInfo.processInfo.environment["SHUTTLE_CLAUDE_EXECUTABLE"]
        .map { URL(fileURLWithPath: $0) }
    static let prompt = "Use the Bash tool with run_in_background=true to run: sleep 8 && echo bg-done. "
        + "Then immediately reply with the single word started. Do not wait for it."

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func backgroundTaskEndToEnd() async throws {
        let engine = ClaudeEngine(executableOverride: Self.executable, extraArguments: ["--allowedTools", "Bash"])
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
        let engine = ClaudeEngine(executableOverride: Self.executable, extraArguments: ["--allowedTools", "Bash"])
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
                Self.isBash(request, running: "touch two.txt") ? .deny(message: "No", interrupt: false) : Self.unexpected(request)
            }
            #expect(Self.isBash(two.approvals.first, running: "touch two.txt"))
            #expect(two.outcome == .completed)
            #expect(!Self.exists("two.txt", in: folder))

            var offered = false
            let three = try await Self.runTurn(session, log, Self.bashPrompt("touch three.txt")) { request in
                guard Self.isBash(request, running: "touch three.txt"), case .tool(_, _, _, .some, _) = request.kind,
                      !offered else {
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
        let settingsLines = Self.gitStatus().filter { $0.contains(".claude/settings") }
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
                    return .deny(message: "Only the question was expected.", interrupt: false)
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
            try await session.send(UserInput(text: "Use the Bash tool with run_in_background=false to run exactly "
                + "this command and nothing else: sleep 30 && echo slept"))
            let sleepers = await Self.descendants(of: cli, running: "sleep 30", within: .seconds(90))
            try #require(!sleepers.isEmpty, "no sleep 30 under the CLI")

            let mark = log.events.count
            let sent = ContinuousClock.now
            try await session.perform(.interrupt)
            let outcome = try await Self.first(log, after: mark, within: .seconds(15), "turnFinished") {
                if case .turnFinished(let usage) = $0 { usage.outcome } else { nil }
            }
            print("LIVE| interrupt to turnFinished: \(ContinuousClock.now - sent)")
            #expect(outcome == .interrupted)
            #expect(await Self.waitUntilGone(sleepers.map(\.pid), timeout: .seconds(10)), "sleep 30 survived")

            let next = try await Self.runTurn(session, log, "Reply with the single word ok. Do not use any tools.")
            #expect(next.outcome == .completed)
        }
    }

    /// The startup check can't see this: only a reply shows the project's own instructions reached the model.
    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func projectInstructionsAreLoaded() async throws {
        let instructions = "When asked for the code word, reply with exactly: marzipan-lantern\n"
        try await withLiveSession("instructions", run: "p8-live", mode: "auto",
                                  files: ["CLAUDE.md": instructions]) { session, log, _ in
            let turn = try await Self.runTurn(session, log, "Without using any tools, what is the code word?")
            #expect(turn.outcome == .completed)
            var texts: [String: String] = [:]
            for case .assistantText(let id, let text) in turn.events { texts[id] = text }
            let reply = texts.values.joined(separator: "\n").lowercased()
            #expect(reply.contains("marzipan-lantern"), "reply: \(reply.suffix(200))")
        }
    }

    // MARK: - Features with no other live check; see docs/updating.md#when-shuttle-gains-a-feature

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func checklistAppears() async throws {
        try await withLiveSession("checklist", run: "p8-live", mode: "auto") { session, log, _ in
            let turn = try await Self.runTurn(session, log, "Make a task list with exactly two tasks, named alpha "
                + "and beta, using your task list tool. Do nothing else. Then reply with the single word done.",
                                              decide: Self.unexpected)
            #expect(turn.outcome == .completed)
            func titles(_ events: [EngineEvent]) -> [String] {
                events.dropFirst(turn.start).compactMap { if case .checklist(let list) = $0 { list } else { nil } }
                    .last?.items.map { $0.title.lowercased() } ?? []
            }
            #expect(await log.wait(timeout: .seconds(20)) { titles($0).count == 2 }, "no checklist of two items")
            let shown = titles(log.events)
            #expect(shown.contains { $0.contains("alpha") } && shown.contains { $0.contains("beta") },
                    "checklist: \(shown)")
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(4)))
    func subagentRunsAsATask() async throws {
        try await withLiveSession("subagent", run: "p8-live", mode: "auto") { session, log, _ in
            let turn = try await Self.runTurn(session, log, "Start exactly one subagent with the Agent tool and give "
                + "it this prompt: Reply with the single word pong. Wait for it, then reply with the word it said "
                + "and nothing else.", timeout: .seconds(200), decide: Self.unexpected)
            #expect(turn.outcome == .completed)
            let started = turn.events.compactMap { if case .taskStarted(let task) = $0 { task } else { nil } }
                .first { $0.kind == .subagent }
            let task = try #require(started, "no subagent task started")
            #expect(await log.wait(timeout: .seconds(30)) { events in
                events.contains { if case .taskFinished(task.id, _, _, _) = $0 { true } else { false } }
            }, "the subagent task never finished")
            #expect(turn.reply.localizedCaseInsensitiveContains("pong"), "reply: \(turn.reply.suffix(200))")
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(5)))
    func compactKeepsTheSessionGoing() async throws {
        try await withLiveSession("compact", run: "p8-live", mode: "auto") { session, log, _ in
            let first = try await Self.runTurn(session, log, "Without using any tools, reply with the single word one.")
            #expect(first.outcome == .completed)
            let compact = try await Self.runTurn(session, log, "/compact", timeout: .seconds(200),
                                                 decide: Self.unexpected)
            #expect(compact.outcome == .completed)
            #expect(compact.events.contains(.compacted), "no compacted event")
            let second = try await Self.runTurn(session, log, "Without using any tools, reply with the single word two.")
            #expect(second.outcome == .completed)
            #expect(second.reply.localizedCaseInsensitiveContains("two"), "reply: \(second.reply.suffix(200))")
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func aProjectSkillRunsFromItsCommand() async throws {
        let skill = "---\nname: code-word\ndescription: Says the code word.\n---\n"
            + "Reply with exactly: saffron-anchor\n"
        try await withLiveSession("skill", run: "p8-live", mode: "auto",
                                  files: [".claude/skills/code-word/SKILL.md": skill]) { session, log, _ in
            let listed = await log.wait(timeout: .seconds(60)) { events in
                events.contains { event in
                    if case .catalog(let catalog) = event { catalog.commands.contains { $0.name == "code-word" } }
                    else { false }
                }
            }
            #expect(listed, "the skill is not in the session's command list")
            let turn = try await Self.runTurn(session, log, "/code-word", decide: Self.unexpected)
            #expect(turn.outcome == .completed)
            #expect(turn.reply.localizedCaseInsensitiveContains("saffron-anchor"), "reply: \(turn.reply.suffix(200))")
            #expect(await log.wait(timeout: .seconds(30)) { events in
                events.contains { if case .planUsage(let usage) = $0 { !usage.windows.isEmpty } else { false } }
            }, "no plan usage after the reply")
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func twoSkillsInOneMessage() async throws {
        func skill(_ name: String, says word: String) -> String {
            "---\nname: \(name)\ndescription: Holds the code word of \(name).\n---\n"
                + "The code word is \(word). Say it in your reply.\n"
        }
        let files = [".claude/skills/amber-word/SKILL.md": skill("amber-word", says: "walnut-comet"),
                     ".claude/skills/cobalt-word/SKILL.md": skill("cobalt-word", says: "indigo-ladle")]
        let text = "Please use /amber-word and /cobalt-word, then reply with both code words."
        var sessionID: String?
        try await withLiveSession("two-skills", run: "p9-live", mode: "auto",
                                  extraArguments: ["--allowedTools", "Skill"], files: files) { session, log, _ in
            let names = try await Self.first(log, after: 0, within: .seconds(60), "both skills in the command list") {
                if case .catalog(let catalog) = $0,
                   catalog.mentionableNames.isSuperset(of: ["amber-word", "cobalt-word"]) {
                    catalog.mentionableNames
                } else { nil }
            }
            #expect(SkillMentions.find(in: text, names: names).map(\.name) == ["amber-word", "cobalt-word"])
            let turn = try await Self.runTurn(session, log, text, decide: Self.unexpected)
            #expect(turn.outcome == .completed)
            for word in ["walnut-comet", "indigo-ladle"] {
                #expect(turn.reply.localizedCaseInsensitiveContains(word), "reply: \(turn.reply.suffix(200))")
            }
            sessionID = log.events.lazy.compactMap { if case .sessionStarted(let id, _) = $0 { id } else { nil } }.first
        }
        let entries = try await ClaudeEngine(executableOverride: Self.executable)
            .history(of: try #require(sessionID), in: Self.scratchFolder(run: "p9-live", "two-skills"))
        #expect(entries.compactMap { if case .userMessage(let message) = $0 { message.text } else { nil } } == [text])
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func aFileAttachmentIsRead() async throws {
        try await withLiveSession("file", run: "p8-live", mode: "auto",
                                  files: ["notes.txt": "The code word is juniper-kettle.\n"]) { session, log, folder in
            let file = folder.appendingPathComponent("notes.txt")
            let attachment = Attachment(kind: .file, name: "notes.txt", mediaType: "text/plain", fileURL: file,
                                        data: nil)
            let input = UserInput(text: "What is the code word in the attached file? Reply with it and nothing else.",
                                  attachments: [attachment])
            let turn = try await Self.runTurn(session, log, input, decide: Self.unexpected)
            #expect(turn.outcome == .completed)
            #expect(turn.events.failures.isEmpty, "failures: \(turn.events.failures)")
            #expect(turn.reply.localizedCaseInsensitiveContains("juniper-kettle"), "reply: \(turn.reply.suffix(200))")
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func replyStreamsIntoOneRow() async throws {
        try await withLiveSession("stream", mode: "auto") { session, log, _ in
            let verbose = try #require(session.launchArguments.firstIndex(of: "--verbose"))
            #expect(Array(session.launchArguments.dropFirst(verbose + 1).prefix(3))
                == ["--include-partial-messages", "--thinking-display", "summarized"])
            let turn = try await Self.runTurn(session, log, "Without using any tools, reply with the numbers "
                + "1 to 60 in words, one per line, and nothing else.")
            #expect(turn.outcome == .completed)
            var texts: [String: [String]] = [:]
            for case .assistantText(let id, let text) in turn.events { texts[id, default: []].append(text) }
            #expect(texts.count == 1, "reply rows: \(texts.keys.sorted())")
            let streamed = texts.values.filter { $0.count > 1 }
            #expect(!streamed.isEmpty, "no row got more than one update: \(texts.mapValues(\.count))")
            for list in texts.values {
                for (earlier, later) in zip(list, list.dropFirst()) {
                    #expect(later.hasPrefix(earlier), "\(earlier.suffix(40)) -> \(later.suffix(40))")
                }
            }
            let reply = texts.values.compactMap(\.last).joined(separator: "\n").lowercased()
            #expect(reply.contains("sixty"), "reply: \(reply.suffix(200))")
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

    // MARK: - Thread, undo and history

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func streamsTextInPieces() async throws {
        try await withLiveSession("stream", run: "p3-live", mode: "auto") { session, log, _ in
            let turn = try await Self.runTurn(session, log, "Without using any tools, write a 200-word paragraph "
                + "about ocean tides.", decide: Self.unexpected)
            #expect(turn.outcome == .completed)
            let finished = try #require(turn.events.firstIndex { if case .turnFinished = $0 { true } else { false } })
            var updates: [String: Int] = [:]
            for case .assistantText(let id, _) in turn.events[..<finished] { updates[id, default: 0] += 1 }
            print("LIVE| assistantText updates per row before turnFinished: \(updates)")
            #expect(updates.values.contains { $0 >= 5 }, "updates per row: \(updates)")
            #expect(turn.reply.split(whereSeparator: \.isWhitespace).count >= 100, "reply: \(turn.reply)")
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func undoRestoresAReplysFiles() async throws {
        try await withLiveSession("undo", run: "p3-live", mode: "auto",
                                  extraArguments: ["--allowedTools", "Read,Write,Edit"]) { session, log, folder in
            let file = folder.appendingPathComponent("a.txt")
            let one = try await Self.runTurn(session, log, "Use the Write tool to create the file a.txt containing "
                + "exactly v1 and nothing else. Do not use the Bash tool. Then reply with the single word done.",
                decide: Self.unexpected)
            #expect(one.outcome == .completed)
            let v1 = try String(contentsOf: file, encoding: .utf8)
            #expect(v1.trimmingCharacters(in: .whitespacesAndNewlines) == "v1")

            let two = try await Self.runTurn(session, log, "Use the Edit tool to change the content of a.txt from v1 "
                + "to v2. Do not use the Bash tool. Then reply with the single word done.", decide: Self.unexpected)
            #expect(two.outcome == .completed)
            let kinds = two.events.compactMap { if case .toolCall(let call) = $0 { call.kind } else { nil } }
            #expect(kinds.contains(.edit) && !kinds.contains(.command), "turn 2 tools: \(kinds)")
            #expect(try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) == "v2")

            let preview = try await session.undoFiles(before: two.input.id, preview: true)
            print("LIVE| undo preview: \(preview)")
            #expect(preview.canUndo && preview.error == nil)
            #expect(preview.files.count == 1 && preview.files.allSatisfy { $0.hasSuffix("/a.txt") || $0 == "a.txt" },
                    "preview files: \(preview.files)")
            #expect(try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) == "v2",
                    "the preview changed a.txt")

            let undo = try await session.undoFiles(before: two.input.id, preview: false)
            print("LIVE| undo: \(undo)")
            #expect(undo.canUndo && undo.error == nil && undo.files.isEmpty)
            #expect(try String(contentsOf: file, encoding: .utf8) == v1)
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(4)))
    func historyMatchesTheLiveThread() async throws {
        var sessionID: String?
        var turns: [LiveTurn] = []
        var log: EventLog?
        try await withLiveSession("history", run: "p3-live", mode: "auto",
                                  extraArguments: ["--allowedTools", "Read,Write,Edit,Bash"]) { session, events, _ in
            log = events
            turns.append(try await Self.runTurn(session, events, "Use the Write tool to create the file notes.txt "
                + "containing exactly hello. Then use the Bash tool to run exactly this command and nothing else: "
                + "cat notes.txt. Then reply with the single word done.", decide: Self.unexpected))
            turns.append(try await Self.runTurn(session, events, "Without using any tools, reply with one short "
                + "sentence about the sea.", decide: Self.unexpected))
            sessionID = events.events.lazy.compactMap { if case .sessionStarted(let id, _) = $0 { id } else { nil } }.first
        }
        let id = try #require(sessionID)
        let events = try #require(log).events
        #expect(turns.map(\.outcome) == [.completed, .completed])
        let firstKinds = turns[0].events.compactMap { if case .toolCall(let call) = $0 { call.kind } else { nil } }
        #expect(firstKinds.contains(.edit) && firstKinds.contains(.command), "turn 1 tools: \(firstKinds)")

        let folder = Self.scratchFolder(run: "p3-live", "history")
        let reader = ClaudeEngine(executableOverride: Self.executable)
        let listed = try await reader.sessions(in: folder)
        print("LIVE| sessions(in:) for p3-live-history: \(listed.map { "\($0.id) \($0.title)" })")
        #expect(listed.contains { $0.id == id }, "session \(id) not listed")
        #expect(listed.first?.id == id, "not the newest: \(listed.map(\.id))")
        let entries = try await reader.history(of: id, in: folder)

        let (live, history) = await MainActor.run {
            let live = Self.liveModel(events, turns: turns)
            let history = SessionModel(now: { Date(timeIntervalSince1970: 0) })
            history.loadHistory(entries)
            return (Self.turnViews(live), Self.turnViews(history))
        }
        for view in live { print("LIVE| live    \(view)") }
        for view in history { print("LIVE| history \(view)") }
        #expect(live.count == 2)
        #expect(live.map(\.user) == turns.map(\.input.text))
        #expect(live.contains { $0.fileChanges.contains { $0 != nil } }, "no file change in the live thread")
        #expect(live == history)
        let sentAt = entries.lazy.compactMap { if case .userMessage(let message) = $0 { message.sentAt } else { nil } }
            .first
        print("LIVE| history first message sentAt: \(String(describing: sentAt)), now \(Date())")
        #expect(abs(try #require(sentAt).timeIntervalSinceNow) < 300)
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(4)))
    func resumeContinuesHistory() async throws {
        var sessionID: String?
        var first: LiveTurn?
        try await withLiveSession("resume", run: "p3-live", mode: "auto") { session, log, _ in
            first = try await Self.runTurn(session, log, "Reply with exactly: first", decide: Self.unexpected)
            sessionID = log.events.lazy.compactMap { if case .sessionStarted(let id, _) = $0 { id } else { nil } }.first
        }
        let id = try #require(sessionID)
        #expect(first?.outcome == .completed)

        var resumed: LiveTurn?
        var resumedIDs: [String] = []
        try await withLiveSession("resume", run: "p3-live", mode: "auto", resumeSessionID: id) { session, log, _ in
            let flag = try #require(session.launchArguments.firstIndex(of: "--resume"))
            #expect(session.launchArguments[flag + 1] == id)
            #expect(!session.launchArguments.contains("--session-id"))
            resumed = try await Self.runTurn(session, log, "Reply with exactly: resumed", decide: Self.unexpected)
            resumedIDs = log.events.compactMap { if case .sessionStarted(let id, _) = $0 { id } else { nil } }
        }
        let turn = try #require(resumed)
        #expect(turn.outcome == .completed)
        #expect(turn.reply.localizedCaseInsensitiveContains("resumed"), "reply: \(turn.reply)")
        #expect(!resumedIDs.isEmpty && resumedIDs.allSatisfy { $0 == id }, "ids after resume: \(resumedIDs), first \(id)")

        let entries = try await ClaudeEngine(executableOverride: Self.executable).history(of: id, in: Self.scratchFolder(run: "p3-live", "resume"))
        let users = entries.compactMap { if case .userMessage(let message) = $0 { message.text } else { nil } }
        print("LIVE| history user texts after resume: \(users)")
        #expect(users == ["Reply with exactly: first", "Reply with exactly: resumed"])
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func aSessionGetsATitle() async throws {
        let message = "Without using any tools, reply with the numbers 1 to 60 in words, one per line, and nothing else."
        var made: (id: String, title: String)?
        try await withLiveSession("title", run: "p9-t13-live", mode: "auto") { session, log, _ in
            try await session.send(UserInput(text: message))
            _ = try await Self.first(log, after: 0, within: .seconds(90), "the reply's start") {
                if case .assistantText = $0 { true } else { nil }
            }
            #expect(log.events.turnFinishedCount == 0, "the reply was over before the title was asked for")
            let asked = ContinuousClock.now
            let title = try #require(try await session.makeTitle(for: message), "Claude gave no title")
            print("LIVE[title]| \"\(title)\" after \(ContinuousClock.now - asked), "
                + "reply over: \(log.events.turnFinishedCount > 0)")
            let outcome = try await Self.first(log, after: 0, within: .seconds(90), "turnFinished") {
                if case .turnFinished(let usage) = $0 { usage.outcome } else { nil }
            }
            #expect(outcome == .completed)
            #expect(log.events.turnFinishedCount == 1)
            #expect(!log.events.contains { if case .failure = $0 { true } else { false } })
            let texts = log.events.compactMap { if case .assistantText(_, let text) = $0 { text } else { nil } }
            let reply = texts.last?.lowercased() ?? ""
            #expect(reply.split(separator: "\n").count > 5, "reply: \(reply.suffix(80))")
            #expect(!reply.split(separator: "\n").contains { $0 == title.lowercased() }, "the title is an answer")
            let id = try await Self.first(log, after: 0, within: .seconds(5), "sessionStarted") {
                if case .sessionStarted(let id, _) = $0 { id } else { nil }
            }
            made = (id, title)
        }
        let (id, title) = try #require(made)
        #expect(!title.isEmpty && title != message)
        let listed = try await ClaudeEngine(executableOverride: Self.executable)
            .sessions(in: Self.scratchFolder(run: "p9-t13-live", "title")).first { $0.id == id }
        #expect(listed?.hasTitle == true)
        #expect(listed?.title == title)
    }

    // MARK: - Message box

    static let aliases = ["opus", "fable", "sonnet", "haiku"]

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func catalogArrivesBeforeFirstReply() async throws {
        try await withLiveSession("catalog", run: "p4-live", mode: "auto") { session, log, _ in
            let turn = try await Self.runTurn(session, log, "Reply with the single word ok. Do not use any tools.",
                                              decide: Self.unexpected)
            #expect(turn.outcome == .completed)
            let events = log.events
            let finished = try #require(events.firstIndex { if case .turnFinished = $0 { true } else { false } })
            let catalogs = events[..<finished].compactMap { if case .catalog(let catalog) = $0 { catalog } else { nil } }
            let catalog = try #require(catalogs.first, "no catalog before the first turnFinished")
            print("LIVE| catalog current: \(catalog.current.map { "\($0.id)=\($0.resolvedID ?? "-")" }) "
                + "more: \(catalog.more.map(\.id)) commands: \(catalog.commands.count)")
            let ids = catalog.current.map(\.id)
            #expect(Self.aliases.allSatisfy(ids.contains), "aliases: \(ids)")
            #expect(catalog.current.filter(\.isRecommended).count == 1)
            #expect(catalog != ClaudeBundledCatalog.catalog, "the catalog is the bundled one")
            #expect(catalog.commands.contains { $0.name == "context" && $0.isAvailable })
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func imageIsSeen() async throws {
        try await withLiveSession("image", run: "p4-live", mode: "auto") { session, log, folder in
            let png = try Self.redSquarePNG()
            let file = folder.appendingPathComponent("square.png")
            try png.write(to: file)
            let image = Attachment(kind: .image, name: "square.png", mediaType: "image/png", fileURL: file, data: png)
            let input = UserInput(text: "What color is the square? One word.", attachments: [image])
            let turn = try await Self.runTurn(session, log, input, decide: Self.unexpected)
            #expect(turn.outcome == .completed)
            #expect(turn.events.failures.isEmpty, "failures: \(turn.events.failures)")
            #expect(turn.reply.localizedCaseInsensitiveContains("red"), "reply: \(turn.reply)")
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func localCommandIsOutput() async throws {
        try await withLiveSession("context", run: "p4-live", mode: "auto") { session, log, _ in
            let turn = try await Self.runTurn(session, log, "/context", decide: Self.unexpected)
            #expect(turn.outcome == .completed)
            let outputs = turn.events.compactMap { if case .commandOutput(_, let text) = $0 { text } else { nil } }
            #expect(outputs.count == 1, "command outputs: \(outputs.map { $0.prefix(60) })")
            #expect(outputs.first?.localizedCaseInsensitiveContains("context") == true,
                    "output: \(outputs.first?.prefix(200) ?? "-")")
            #expect(turn.reply.isEmpty, "assistant text: \(turn.reply)")
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func extraFolderInPlace() async throws {
        let other = try Self.freshScratchFolder(run: "p4-live", "extra-b")
        let token = "shuttle-\(UUID().uuidString.prefix(8).lowercased())"
        let file = other.appendingPathComponent("x.txt")
        try token.write(to: file, atomically: true, encoding: .utf8)
        let prompt = "Use the Read tool, not Bash, to read the file \(file.path). Use no other tool. "
            + "If it is refused, do not try again; reply with the single word refused. "
            + "Otherwise reply with its exact content and nothing else."
        try await withLiveSession("extra", run: "p4-live", mode: "default") { session, log, _ in
            let outside = try await Self.runTurn(session, log, prompt)
            #expect(outside.approvals.count == 1, "a read outside the folders should prompt: \(outside.approvals)")
            #expect(!outside.reply.contains(token), "read without the folder: \(outside.reply)")

            let mark = log.events.count
            try await session.perform(.setExtraFolders([other]))
            let folders = try await Self.first(log, after: mark, within: .seconds(10), "extraFoldersChanged") {
                if case .extraFoldersChanged(let folders) = $0 { folders } else { nil }
            }
            #expect(folders.map(\.standardizedFileURL.path) == [other.standardizedFileURL.path])

            let turn = try await Self.runTurn(session, log, prompt) { request in
                Issue.record("prompted for a file in the extra folder: \(request.kind)")
                return .deny(message: "Not expected.", interrupt: false)
            }
            #expect(turn.approvals.isEmpty)
            #expect(turn.outcome == .completed)
            let tools = turn.events.compactMap { if case .toolCall(let call) = $0 { call.name } else { nil } }
            #expect(tools.contains("Read"), "tools: \(tools)")
            #expect(turn.reply.contains(token), "reply: \(turn.reply)")
        }
    }

    @MainActor
    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func controlsBeforeStart() async throws {
        try Self.requireCleanEnvironment()
        let folder = try Self.freshScratchFolder(run: "p4-live", "controls-before-start")
        let controller = SessionController(engine: ClaudeEngine(executableOverride: Self.executable),
                                           request: SessionRequest(folder: folder, model: "haiku", permissionMode: "auto"))
        await controller.setModel("sonnet")
        #expect(!controller.isStarted)
        #expect(controller.request.model == "sonnet")

        var started: [pid_t] = []
        let send = Task { await controller.send("Reply with one word.") }
        let deadline = ContinuousClock.now + .seconds(120)
        while controller.model.turns.last?.outcome == nil, controller.model.lastError == nil,
              !controller.model.hasEnded, ContinuousClock.now < deadline {
            let seen = Self.descendants(of: getpid()).filter { !$0.command.hasPrefix("/bin/ps") }.map(\.pid)
            started += seen.filter { !started.contains($0) }
            try await Task.sleep(for: .milliseconds(100))
        }
        await send.value
        let model = controller.model.model
        let outcome = controller.model.turns.last?.outcome
        let error = controller.model.lastError
        let reply = controller.model.items.compactMap { if case .assistant(_, let text) = $0 { text } else { nil } }
        await controller.close()
        let gone = await Self.waitUntilGone(started, timeout: .seconds(15))
        let survivors = started.filter { Self.isRunning($0) }
        for pid in survivors { kill(pid, SIGKILL) }
        print("LIVE[controls-before-start]| model=\(model ?? "-") outcome=\(outcome.map { "\($0)" } ?? "-") "
            + "error=\(error ?? "-") reply=\(reply) processes=\(started)")

        #expect(!started.isEmpty, "no process seen under the test")
        #expect(gone, "still running after close: \(survivors)")
        #expect(outcome == .completed)
        #expect(error == nil)
        let reported = try #require(model)
        #expect(reported != "sonnet" && reported.localizedCaseInsensitiveContains("sonnet"), "model: \(reported)")
    }

    // MARK: - Context and folders

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func liveContextUsage() async throws {
        try await withLiveSession("context", run: "p7-t3-live", mode: "default") { session, log, _ in
            let reading: (EngineEvent) -> ContextUsage? = {
                if case .contextUsage(let usage) = $0 { usage } else { nil }
            }
            let before = try await Self.first(log, after: 0, within: .seconds(40), "first context reading", reading)
            #expect(before.usedTokens > 0 && before.windowTokens >= 100_000)
            #expect(before.breakdown?.categories.contains { $0.kind == .used } == true)

            let turn = try await Self.runTurn(session, log, "Reply with the word ok. Use no tools.")
            #expect(turn.outcome == .completed)
            let finished = try #require(log.events.lastIndex { if case .turnFinished = $0 { true } else { false } })
            let after = try await Self.first(log, after: finished, within: .seconds(40), "reading after the turn",
                                             reading)
            #expect(after.usedTokens > before.usedTokens, "\(before.usedTokens) then \(after.usedTokens)")
            #expect(after.windowTokens == before.windowTokens)
        }
    }

    @MainActor
    @Test(.enabled(if: enabled), .timeLimit(.minutes(4)))
    func liveRemoveFolder() async throws {
        try Self.requireCleanEnvironment()
        let folder = try Self.freshScratchFolder(run: "p7-t3-live", "remove-folder")
        let other = try Self.freshScratchFolder(run: "p7-t3-live", "remove-folder-extra")
        let tokens = (0..<2).map { _ in "shuttle-\(UUID().uuidString.prefix(8).lowercased())" }
        let files = ["first.txt", "second.txt"].map { other.appendingPathComponent($0) }
        for (token, file) in zip(tokens, files) { try token.write(to: file, atomically: true, encoding: .utf8) }

        let controller = SessionController(engine: ClaudeEngine(executableOverride: Self.executable),
                                           request: SessionRequest(folder: folder, model: "haiku",
                                                                   permissionMode: "default", extraFolders: [other]))
        let model = controller.model
        var started: [pid_t] = []
        func read(_ file: URL) async throws -> (approvals: [ApprovalRequest], reply: String) {
            let itemsBefore = model.items.count
            let turnsBefore = model.turns.count
            let send = Task {
                await controller.send("Use the Read tool, not Bash, to read the file \(file.path). Use no other tool. "
                    + "If it is refused, do not try again; reply with the single word refused. "
                    + "Otherwise reply with its exact content and nothing else.")
            }
            var approvals: [ApprovalRequest] = []
            let deadline = ContinuousClock.now + .seconds(90)
            while model.turns.count == turnsBefore || model.turns.last?.outcome == nil,
                  model.lastError == nil, !model.hasEnded, ContinuousClock.now < deadline {
                let seen = Self.descendants(of: getpid()).filter { !$0.command.hasPrefix("/bin/ps") }.map(\.pid)
                started += seen.filter { !started.contains($0) }
                if let request = model.pendingApprovals.first {
                    approvals.append(request)
                    await controller.respond(to: request.id, with: .deny(message: "Not allowed.", interrupt: false))
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            await send.value
            let reply = model.items.dropFirst(itemsBefore).compactMap {
                if case .assistant(_, let text) = $0 { text } else { nil }
            }.joined(separator: "\n")
            return (approvals, reply)
        }

        let first = try await read(files[0])
        let firstOutcome = model.turns.last?.outcome
        let sessionID = model.sessionID
        let firstProcesses = started
        await controller.removeExtraFolder(other)
        let removalError = model.lastError
        let requested = controller.request.extraFolders
        let shown = model.extraFolders
        let firstGone = await Self.waitUntilGone(firstProcesses, timeout: .seconds(15))
        let second = try await read(files[1])
        let secondOutcome = model.turns.last?.outcome
        let secondSessionID = model.sessionID
        let error = model.lastError
        await controller.close()
        let gone = await Self.waitUntilGone(started, timeout: .seconds(15))
        for pid in started where Self.isRunning(pid) { kill(pid, SIGKILL) }
        print("LIVE[remove-folder]| first=\(first.approvals.count) prompts, \(first.reply) second="
            + "\(second.approvals.count) prompts, \(second.reply) processes=\(firstProcesses) then \(started)")

        #expect(first.approvals.isEmpty && first.reply.contains(tokens[0]), "\(first)")
        #expect(firstOutcome == .completed)
        #expect(!firstProcesses.isEmpty && firstGone, "the first process outlived the removal")
        #expect(removalError == nil && error == nil, "\(removalError ?? "-") \(error ?? "-")")
        #expect(requested.isEmpty && shown.isEmpty)
        #expect(started.count > firstProcesses.count, "no second process")
        #expect(sessionID != nil && secondSessionID == sessionID)
        #expect(!second.approvals.isEmpty, "read without the folder and no prompt: \(second.reply)")
        #expect(!second.reply.contains(tokens[1]))
        #expect(secondOutcome == .completed)
        #expect(gone, "still running after close")
    }

    // MARK: - Live session helpers

    struct LiveTestFailure: Error, CustomStringConvertible {
        let description: String
    }

    struct LiveTurn {
        let input: UserInput
        /// The log's length when the input was sent.
        let start: Int
        let events: [EngineEvent]
        let approvals: [ApprovalRequest]

        var outcome: TurnOutcome? {
            events.compactMap { if case .turnFinished(let usage) = $0 { usage.outcome } else { nil } }.last
        }

        var commands: [String] {
            events.compactMap { if case .toolCall(let call) = $0, call.name == "Bash" { call.input ?? call.summary } else { nil } }
        }

        var reply: String { text(from: 0) }

        func text(after request: ApprovalRequest) -> String {
            text(from: events.firstIndex(of: .approvalRequested(request)).map { $0 + 1 } ?? 0)
        }

        /// Each row's last text, in the order the rows first appeared.
        private func text(from index: Int) -> String {
            var rows: [String] = []
            var latest: [String: String] = [:]
            for case .assistantText(let id, let text) in events[index...] {
                if latest[id] == nil { rows.append(id) }
                latest[id] = text
            }
            return rows.compactMap { latest[$0] }.joined(separator: "\n")
        }
    }

    struct TurnView: Equatable, CustomStringConvertible {
        var user: String?
        var assistant: [String] = []
        var tools: [String] = []
        var fileChanges: [FileChange?] = []

        var description: String {
            "user=\(user ?? "-") assistant=\(assistant.map { String($0.prefix(60)) }) tools=\(tools) "
                + "changes=\(fileChanges.map { $0.map { "\($0.path) +\($0.added) -\($0.removed)" } ?? "-" })"
        }
    }

    /// Records each input where it was sent, as `SessionController` does, then applies the events.
    @MainActor static func liveModel(_ events: [EngineEvent], turns: [LiveTurn]) -> SessionModel {
        let model = SessionModel(now: { Date(timeIntervalSince1970: 0) })
        var pending = turns[...]
        for (index, event) in events.enumerated() {
            while let next = pending.first, next.start <= index {
                model.recordUserMessage(UserMessage(id: next.input.id, text: next.input.text))
                pending = pending.dropFirst()
            }
            model.apply(event)
        }
        return model
    }

    /// Turns opened by a `/` command are left out: live and history record their output differently.
    @MainActor static func turnViews(_ model: SessionModel) -> [TurnView] {
        model.turns.compactMap { turn in
            let user = turn.userMessageID.flatMap { id in
                model.items.lazy.compactMap { if case let .user(message) = $0, message.id == id { message.text } else { nil } }
                    .first
            }
            if user?.hasPrefix("/") == true { return nil }
            var view = TurnView(user: user)
            for item in model.items(of: turn) {
                switch item {
                case .assistant(_, let text): view.assistant.append(text)
                case .tool(let call, let result):
                    view.tools.append("\(call.id) \(call.kind)")
                    view.fileChanges.append(result?.fileChange)
                case .user, .thinking, .notice, .commandOutput: break
                }
            }
            return view
        }
    }

    /// The nearest folder above this file that holds a `.git`.
    static let repoRoot: URL = {
        var folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while folder.path != "/", !exists(".git", in: folder) { folder.deleteLastPathComponent() }
        return folder
    }()

    static func bashPrompt(_ command: String) -> String {
        "Use the Bash tool to run exactly this command and nothing else: \(command)\n"
            + "If it is refused, do not try again or try anything else; reply with the single word refused. "
            + "Otherwise reply with the single word done."
    }

    static func isBash(_ request: ApprovalRequest?, running command: String) -> Bool {
        guard case .tool("Bash", let summary, _, _, _) = request?.kind else { return false }
        return summary.trimmingCharacters(in: .whitespacesAndNewlines) == command
    }

    static func unexpected(_ request: ApprovalRequest) -> ApprovalDecision {
        Issue.record("Unexpected request: \(request.kind)")
        return .deny(message: "Unexpected request", interrupt: false)
    }

    static func exists(_ path: String, in folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(path).path)
    }

    static func modificationDate(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// A session in `.superpowers/spikes/runs/<run>-<name>`, always closed; nothing it started may outlive it.
    /// The folder is made fresh unless the session resumes.
    private func withLiveSession(_ name: String, run: String = "p2-live", mode: String, extraArguments: [String] = [],
                                 resumeSessionID: String? = nil, files: [String: String] = [:],
                                 _ body: (ClaudeLiveSession, EventLog, URL) async throws -> Void) async throws {
        try Self.requireCleanEnvironment()
        let folder = Self.scratchFolder(run: run, name)
        if resumeSessionID == nil {
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        for (path, text) in files {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }

        let engine = ClaudeEngine(executableOverride: Self.executable, extraArguments: extraArguments)
        let session = try await engine.open(SessionRequest(folder: folder, resumeSessionID: resumeSessionID,
                                                           model: "haiku", permissionMode: mode))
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

    static func requireCleanEnvironment() throws {
        let leaked = ProcessInfo.processInfo.environment.keys
            .filter { key in ["CLAUDE", "ANTHROPIC", "MCP_"].contains { key.hasPrefix($0) } }.sorted()
        try #require(leaked.isEmpty, "unset these before a live run: \(leaked)")
        try #require(Self.exists(".git", in: Self.repoRoot))
    }

    /// Made fresh: any earlier run's folder is removed first.
    static func freshScratchFolder(run: String, _ name: String) throws -> URL {
        let folder = scratchFolder(run: run, name)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// A red square on white, as a PNG.
    static func redSquarePNG() throws -> Data {
        let side = 128
        let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 16, y: 16, width: side - 32, height: side - 32))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    static func scratchFolder(run: String, _ name: String) -> URL {
        repoRoot.appendingPathComponent(".superpowers/spikes/runs/\(run)-\(name)", isDirectory: true)
    }

    static func runTurn(_ session: ClaudeLiveSession, _ log: EventLog, _ text: String,
                        timeout: Duration = .seconds(120),
                        decide: (ApprovalRequest) -> ApprovalDecision = { _ in .deny(message: "Not expected.", interrupt: false) })
        async throws -> LiveTurn {
        try await runTurn(session, log, UserInput(text: text), timeout: timeout, decide: decide)
    }

    /// Sends `input` and answers each prompt with `decide` until the turn finishes.
    static func runTurn(_ session: ClaudeLiveSession, _ log: EventLog, _ input: UserInput,
                        timeout: Duration = .seconds(120),
                        decide: (ApprovalRequest) -> ApprovalDecision = { _ in .deny(message: "Not expected.", interrupt: false) })
        async throws -> LiveTurn {
        let text = input.text
        let start = log.events.count
        try await session.send(input)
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
                return LiveTurn(input: input, start: start, events: events, approvals: approvals)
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
