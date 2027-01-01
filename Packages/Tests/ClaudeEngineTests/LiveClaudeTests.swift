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
        let engine = ClaudeEngine(executableOverride: Self.executable, stateFile: everythingTrusted, extraArguments: ["--allowedTools", "Bash"])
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
        let engine = ClaudeEngine(executableOverride: Self.executable, stateFile: everythingTrusted, extraArguments: ["--allowedTools", "Bash"])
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
    func aCardSaysWhyItAsks() async throws {
        try await withLiveSession("why-it-asks", mode: "default") { session, log, _ in
            let turn = try await Self.runTurn(session, log, "Read the file /etc/hosts once with the Read tool. If that "
                + "is refused, reply done and try nothing else.")
            let card = try #require(turn.approvals.first)
            guard case .tool(_, "/etc/hosts", let detail?, _, _) = card.kind else {
                throw LiveTestFailure(description: "another card: \(card.kind)")
            }
            #expect(detail.contains("Why it asks: "))
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func anEditCardCarriesTheChange() async throws {
        try await withLiveSession("edit-card", mode: "default") { session, log, folder in
            let file = folder.appendingPathComponent("list.txt")
            try Data("one\ntwo\nthree\n".utf8).write(to: file)
            let turn = try await Self.runTurn(session, log, "Read list.txt, then use the Edit tool once to change the "
                + "line two to 2. If that is refused, reply done and try nothing else.")
            let change = try #require(turn.approvals.first { $0.toolKind == .edit }?.changes.first)
            #expect(change.path.hasSuffix("/list.txt") && change.effect == .edit)
            #expect(change.places.joined().filter { $0.kind != .context }
                == [DiffLine(kind: .removed, text: "two"), DiffLine(kind: .added, text: "2")])
            #expect(try String(contentsOf: file, encoding: .utf8) == "one\ntwo\nthree\n")
        }
    }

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

    private static let notes = ["alpha.md": "# Alpha\n\nTeh alpha note.\n", "beta.md": "# Beta\n\nRecieve it.\n",
                                "gamma.md": "# Gamma\n\nA seperate note.\n"]

    /// Nothing here asks for a list: that Claude makes one by itself is what is checked.
    @Test(.enabled(if: enabled), .timeLimit(.minutes(4)))
    func aSkillWithStepsGetsAChecklist() async throws {
        var files = Self.notes
        files[".claude/skills/tidy-notes/SKILL.md"] = "---\nname: tidy-notes\ndescription: Tidies the notes here.\n---\n"
            + "1. Read every note and list its spelling mistakes.\n2. Fix the spelling in each note.\n"
            + "3. Add a one-line summary under each title.\n4. Write index.md with a link to every note.\n"
            + "5. Check that every link in index.md points at a file.\n"
        // Haiku skips the list for a skill now and then.
        try await withLiveSession("skill-checklist", run: "p8-live", model: "sonnet", mode: "acceptEdits",
                                  extraArguments: ["--allowedTools", "Bash", "Skill"], files: files) { session, log, _ in
            let lists = try await Self.checklists(of: "/tidy-notes", session, log)
            #expect(lists.contains { $0.items.count >= 3 })
        }
    }

    /// The tool has to be loaded from the start: one that is looked up first comes after the work.
    @Test(.enabled(if: enabled), .timeLimit(.minutes(4)))
    func aRequestDoneInOneMessageGetsAChecklist() async throws {
        // The smaller models skip the list for a short job now and then.
        try await withLiveSession("short-checklist", run: "p8-live", model: "opus", mode: "auto",
                                  files: Self.notes) { session, log, _ in
            _ = try await Self.checklists(of: "Read alpha.md, beta.md and gamma.md, and tell me in one sentence which "
                + "has the most spelling mistakes. Change no files.", session, log)
        }
    }

    /// Every list of a turn that has to leave the last one completed, without a tool search or a card.
    private static func checklists(of text: String, _ session: ClaudeLiveSession, _ log: EventLog) async throws
        -> [Checklist] {
        let turn = try await runTurn(session, log, text, timeout: .seconds(200), decide: unexpected)
        #expect(turn.outcome == .completed && turn.approvals.isEmpty)
        #expect(!turn.events.contains { if case .toolCall(let call) = $0 { call.name == "ToolSearch" } else { false } })
        let lists = turn.events.compactMap { if case .checklist(let list) = $0 { list } else { nil } }
        let last = try #require(lists.last, "no checklist")
        #expect(last.items.allSatisfy { $0.status == .done }, "\(last.items.map { "\($0.title): \($0.status)" })")
        return lists
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(6)))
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
            // A subagent in the background reports back after the first reply, and Claude answers in a turn of its own.
            #expect(await log.wait(timeout: .seconds(60)) { events in
                var texts: [String: String] = [:]
                var isRunning = false
                for event in events.dropFirst(turn.start) {
                    switch event {
                    case .assistantText(let id, let text): texts[id] = text
                    case .turnStarted: isRunning = true
                    case .turnFinished: isRunning = false
                    default: break
                    }
                }
                // The word alone: a reply that only quotes the prompt holds it too.
                return !isRunning && texts.values.contains { $0.lowercased().filter(\.isLetter) == "pong" }
            }, "the subagent's word never reached the thread; first reply: \(turn.reply.suffix(200))")

            let progress = log.events.compactMap { event -> TaskProgress? in
                if case .taskProgress(let progress) = event, progress.id == task.id { progress } else { nil }
            }
            let model = try #require(progress.compactMap(\.model).last, "no model for the subagent")
            #expect(model.hasPrefix("claude-"))
            let output = try #require(progress.compactMap(\.output).last, "no transcript for the subagent")
            let entries = try await ClaudeEngine().transcript(output)
            #expect(entries.contains(.event(.modelChanged(model))))
            #expect(entries.contains {
                if case .event(.sessionLine(let line)) = $0 { line.kind == .brief && line.text.contains("pong") } else { false }
            }, "the transcript has no brief")
            #expect(entries.contains {
                if case .event(.assistantText(_, let text)) = $0 { text.lowercased().contains("pong") } else { false }
            }, "the transcript has no report")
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
        let entries = try await ClaudeEngine(executableOverride: Self.executable, stateFile: everythingTrusted)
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
    func sendNowGetsAMessageReadDuringACommand() async throws {
        try await withLiveSession("sendnow", mode: "auto",
                                  extraArguments: ["--allowedTools", "Bash"]) { session, log, _ in
            let start = log.events.count
            try await session.send(UserInput(text: "Use one foreground Bash call to run exactly: "
                + "python3 -c 'import time; time.sleep(45); print(5)'\nThen reply with the number it printed."))
            _ = try await Self.first(log, after: start, within: .seconds(60), "the command") {
                if case .toolCall(let call) = $0, call.kind == .command { true } else { nil }
            }
            let second = UserInput(text: "Also tell me the word BANANA.")
            try await session.send(second)
            _ = try await Self.first(log, after: start, within: .seconds(20), "queued") {
                $0 == .userMessage(id: second.id, delivery: .queued) ? true : nil
            }
            try await session.perform(.sendNow)
            _ = try await Self.first(log, after: start, within: .seconds(15), "read") {
                $0 == .userMessage(id: second.id, delivery: .started) ? true : nil
            }
            let outcomes = log.events.compactMap { if case .turnFinished(let usage) = $0 { usage.outcome } else { nil } }
            #expect(outcomes.isEmpty, "the turn goes on")
            _ = try await Self.first(log, after: start, within: .seconds(90), "the end") {
                if case .taskFinished(_, let status, _, _) = $0 { status } else { nil }
            }
            #expect(log.events.contains { if case .taskFinished(_, .completed, _, _) = $0 { true } else { false } },
                    "the command ran to its end")
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(2)))
    func aCommandsChangesAreReported() async throws {
        try await withLiveSession("commandchanges", mode: "auto", extraArguments: ["--allowedTools", "Bash"],
                                  files: ["a.txt": "one\ntwo\n"]) { session, log, folder in
            let git = Process()
            git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            git.arguments = ["init", "--quiet", folder.path]
            try git.run()
            git.waitUntilExit()
            try await session.send(UserInput(text: "Use the Bash tool to run exactly: sed -i '' 's/one/uno/' a.txt\n"
                + "Then reply with the single word done."))
            let changes = try await Self.first(log, after: 0, within: .seconds(60), "the command's result") {
                if case .toolResult(let result) = $0 { result.commandChanges } else { nil }
            }
            #expect(changes.map { ($0.path as NSString).lastPathComponent } == ["a.txt"])
            #expect(changes.first?.added == 1 && changes.first?.removed == 1)
        }
    }

    /// A repository with one commit and a remote of its own beside it, both in the scratch folder.
    private static func makeRepository(in folder: URL, then more: [[String]] = []) throws {
        for arguments in [["init", "--quiet", "--bare", "remote.git"], ["init", "--quiet", "-b", "main"],
                          ["config", "user.name", "Shuttle test"], ["config", "user.email", "test@example.invalid"],
                          ["config", "commit.gpgsign", "false"], ["remote", "add", "origin", "remote.git"],
                          ["commit", "--quiet", "--allow-empty", "-m", "start"]] + more {
            let git = Process()
            git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            git.arguments = ["-C", folder.path] + arguments
            try git.run()
            git.waitUntilExit()
            try #require(git.terminationStatus == 0)
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(2)))
    func aCommitAndPushAreReported() async throws {
        try await withLiveSession("git-actions", mode: "auto", extraArguments: ["--allowedTools", "Bash"]) {
            session, log, folder in
            try Self.makeRepository(in: folder)
            try await session.send(UserInput(text: "Use the Bash tool to run exactly this one command: "
                + "git commit -q --allow-empty -m second && git push -q origin main\n"
                + "Then reply with the single word done."))
            let actions = try await Self.first(log, after: 0, within: .seconds(60), "the command's result") {
                if case .toolResult(let result) = $0 { result.gitActions } else { nil }
            }
            #expect(actions == [.committed, .pushed(to: "main")])
        }
    }

    /// The session doesn't exist, so this works with any account.
    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func aCloudSessionIsFoundThroughItsCommit() async throws {
        let id = "session_01AAAAAAAAAAAAAAAAAAAAAA"
        try await withLiveSession("cloud-session", mode: "auto",
                                  extraArguments: ["--allowedTools", "Bash", ClaudeInstructions.cloudReader]) {
            session, log, folder in
            try Self.makeRepository(in: folder, then: [
                ["switch", "--quiet", "-c", "header"],
                ["commit", "--quiet", "--allow-empty", "-m", "Make the header blue",
                 "-m", "Claude-Session: https://claude.ai/code/\(id)"],
                ["switch", "--quiet", "main"],
            ])
            let turn = try await Self.runTurn(session, log, "In one of my cloud sessions for the git repository in "
                + "the current directory, and only that one, I asked about fonts. What did Claude say?")
            let read = turn.events.compactMap {
                if case .toolCall(let call) = $0, call.name == ClaudeInstructions.cloudReader { call.input } else { nil }
            }
            #expect(read.contains { $0.contains(id) }, "read: \(read), commands: \(turn.commands), reply: \(turn.reply)")
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(4)))
    func aSubagentsCommitIsReported() async throws {
        var sessionID: String?
        try await withLiveSession("git-subagent", run: "p8-live", mode: "auto",
                                  extraArguments: ["--allowedTools", "Bash,Agent"]) { session, log, folder in
            try Self.makeRepository(in: folder)
            let turn = try await Self.runTurn(session, log, "Start exactly one subagent with the Agent tool and give "
                + "it this prompt: Use the Bash tool to run exactly this one command: git commit --allow-empty -m second "
                + "Then stop. Wait for it, run nothing yourself, then reply with the single word done.",
                                              timeout: .seconds(150), decide: Self.unexpected)
            #expect(turn.outcome == .completed)
            #expect(await log.wait(timeout: .seconds(30)) { !Self.subagentActions($0).isEmpty })
            #expect(Self.subagentActions(log.events) == [.committed])
            sessionID = log.events.lazy.compactMap { if case .sessionStarted(let id, _) = $0 { id } else { nil } }.first
        }
        let saved = try await ClaudeEngine(executableOverride: Self.executable, stateFile: everythingTrusted)
            .history(of: try #require(sessionID), in: Self.scratchFolder(run: "p8-live", "git-subagent"))
        #expect(Self.subagentActions(saved.compactMap { if case .event(let event) = $0 { event } else { nil } })
            == [.committed])
    }

    /// Only those under a call the session itself made.
    private static func subagentActions(_ events: [EngineEvent]) -> [GitAction] {
        let calls = events.compactMap { event -> String? in
            if case .toolCall(let call) = event, call.kind == .subagent { call.id } else { nil }
        }
        return events.flatMap { event -> [GitAction] in
            if case .gitActions(let id, let actions) = event, calls.contains(id) { actions } else { [] }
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

    // MARK: - Thread and history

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
        let reader = ClaudeEngine(executableOverride: Self.executable, stateFile: everythingTrusted)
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

        let entries = try await ClaudeEngine(executableOverride: Self.executable, stateFile: everythingTrusted).history(of: id, in: Self.scratchFolder(run: "p3-live", "resume"))
        let users = entries.compactMap { if case .userMessage(let message) = $0 { message.text } else { nil } }
        print("LIVE| history user texts after resume: \(users)")
        #expect(users == ["Reply with exactly: first", "Reply with exactly: resumed"])
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func aServerTurnedOnAfterAResumeWorks() async throws {
        try Self.requireCleanEnvironment()
        let engine = ClaudeEngine(executableOverride: Self.executable, stateFile: everythingTrusted, extraArguments: ["--allowedTools", "mcp__word"])
        try await withTempFolder { folder in
            try RealClaudeTests.addWordServer(to: folder)
            let word = try #require(try await engine.toolServers(in: folder).servers.first { $0.id == "word" })
            var choices = ToolServerChoices()
            choices.set(word, on: false)
            func ask(_ text: String, _ request: SessionRequest) async throws -> LiveTurn {
                let session = try #require(try await engine.open(request) as? ClaudeLiveSession)
                let log = EventLog(session.events)
                let turn: Result<LiveTurn, any Error>
                do {
                    turn = .success(try await Self.runTurn(session, log, text))
                } catch {
                    turn = .failure(error)
                }
                await session.close()
                return try turn.get()
            }
            let id = UUID().uuidString.lowercased()
            let first = try await ask("Remember the word heron. Reply with exactly: ok",
                                      SessionRequest(folder: folder, newSessionID: id, model: "haiku", toolServers: choices))
            #expect(first.outcome == .completed)
            choices.set(word, on: true)
            let second = try await ask("Call the secret_word tool once. Then reply with the word it returned and the word I "
                + "asked you to remember.", SessionRequest(folder: folder, resumeSessionID: id, model: "haiku",
                                                          toolServers: choices))
            print("LIVE| after the resume: \(second.reply)")
            #expect(second.reply.localizedCaseInsensitiveContains("kingfisher"))
            #expect(second.reply.localizedCaseInsensitiveContains("heron"))
        }
    }

    /// The CLI says what Artifacts adds only once a session has it, so its estimate is a number in Shuttle.
    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func theEstimateForArtifactsStillHolds() async throws {
        try Self.requireCleanEnvironment()
        let engine = ClaudeEngine(executableOverride: Self.executable, stateFile: everythingTrusted)
        try await withTempFolder { folder in
            var tokens: [Int] = []
            for isOn in [false, true] {
                var choices = ToolServerChoices()
                choices.set(ClaudeToolServers.publishing, on: isOn)
                let session = try #require(try await engine.open(
                    SessionRequest(folder: folder, model: "opus", toolServers: choices)) as? ClaudeLiveSession)
                let turn: Result<LiveTurn, any Error>
                do {
                    turn = .success(try await Self.runTurn(session, EventLog(session.events), "Reply with exactly: ok"))
                } catch {
                    turn = .failure(error)
                }
                await session.close()
                let usage = try #require(try turn.get().events.lazy.compactMap {
                    if case .turnFinished(let usage) = $0 { usage } else { nil }
                }.first)
                tokens.append(usage.inputTokens + usage.cacheCreationTokens + usage.cacheReadTokens)
            }
            let estimate = try #require(ClaudeToolServers.publishing.estimatedTokens)
            let added = tokens[1] - tokens[0]
            print("LIVE| Artifacts adds \(added) tokens, Shuttle says \(estimate)")
            #expect(abs(added - estimate) < estimate / 4, "update publishingTokens: Artifacts adds \(added)")
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func aSessionInAWorktreeStaysListed() async throws {
        try Self.requireCleanEnvironment()
        let folder = try Self.freshScratchFolder(run: "p3-live", "worktree")
        try Self.makeRepository(in: folder)
        var sessionID: String?
        var worktree: URL?
        try await withLiveSession("worktree", SessionRequest(folder: folder, model: "haiku", permissionMode: "auto"),
                                  extraArguments: ["--allowedTools", "EnterWorktree"]) { session, log in
            let turn = try await Self.runTurn(session, log, "Use the EnterWorktree tool with the name probe. "
                + "Then reply with exactly: entered", decide: Self.unexpected)
            #expect(turn.outcome == .completed)
            sessionID = log.events.lazy.compactMap { if case .sessionStarted(let id, _) = $0 { id } else { nil } }.first
            worktree = log.events.compactMap { if case .worktreeChanged(let to) = $0 { to } else { nil } }.last
        }
        #expect(worktree?.lastPathComponent == "probe")
        let id = try #require(sessionID)
        #expect(try await ClaudeEngine(executableOverride: Self.executable, stateFile: everythingTrusted).history(of: id, in: folder)
            .contains(.event(.worktreeChanged(worktree))))
        let file = try #require(ClaudeProjectDirectory.sessionFiles(for: folder, root: ClaudeEngine.defaultProjectsRoot)
            .first { $0.id == id })
        let directory = file.url.deletingLastPathComponent().lastPathComponent
        print("LIVE| the worktree session is saved in \(directory)")
        #expect(directory != ClaudeProjectDirectory.candidateName(for: folder), "the CLI no longer moves the file")
        #expect(try await ClaudeEngine(executableOverride: Self.executable, stateFile: everythingTrusted).sessions(in: folder).contains { $0.id == id })
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func messagesRemovedByARewindStayAway() async throws {
        var sessionID: String?
        try await withLiveSession("rewind", run: "p3-live", mode: "auto") { session, log, _ in
            for word in ["first", "second"] {
                _ = try await Self.runTurn(session, log, "Reply with exactly: \(word)", decide: Self.unexpected)
            }
            sessionID = log.events.lazy.compactMap { if case .sessionStarted(let id, _) = $0 { id } else { nil } }.first
        }
        let id = try #require(sessionID)
        let folder = Self.scratchFolder(run: "p3-live", "rewind")
        let file = try #require(ClaudeProjectDirectory.sessionFiles(for: folder, root: ClaudeEngine.defaultProjectsRoot)
            .first { $0.id == id })
        let saved = try FixtureLine.lines(Data(contentsOf: file.url)).compactMap {
            try JSONSerialization.jsonObject(with: $0) as? [String: Any]
        }
        let reply = try #require(saved.first { $0["type"] as? String == "assistant" }?["uuid"] as? String)

        try await withLiveSession("rewind", run: "p3-live", mode: "auto",
                                  extraArguments: ["--resume-session-at", reply], resumeSessionID: id) { session, log, _ in
            _ = try await Self.runTurn(session, log, "Reply with exactly: third", decide: Self.unexpected)
        }
        let entries = try await ClaudeEngine(executableOverride: Self.executable, stateFile: everythingTrusted).history(of: id, in: folder)
        let users = entries.compactMap { if case .userMessage(let message) = $0 { message.text } else { nil } }
        #expect(users == ["Reply with exactly: first", "Reply with exactly: third"])
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(4)))
    func aSessionIsForkedAndAnEarlierMessageEdited() async throws {
        try Self.requireCleanEnvironment()
        let folder = Self.scratchFolder(run: "p14-live", "fork-edit")
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let engine = ClaudeEngine(executableOverride: Self.executable, stateFile: everythingTrusted)
        let id = UUID().uuidString.lowercased()
        let controller = await SessionController(engine: engine, request: SessionRequest(
            folder: folder, newSessionID: id, model: "haiku", permissionMode: "acceptEdits"))
        let file = folder.appendingPathComponent("notes.txt")
        let question = "Without using a tool, list every code word you were told, and nothing else."
        do {
            try await Self.say("Remember the code word TANGERINE. Reply with exactly: ok", to: controller)
            try await Self.say("Remember the code word WALNUT too. Create notes.txt with the Write tool; it contains "
                + "exactly: two. Then reply with exactly: ok", to: controller)
            try await Self.say("Remember the code word PAPAYA too. Reply with exactly: ok", to: controller)
            #expect(FileManager.default.fileExists(atPath: file.path))
            let second = try #require(await controller.model.turns.dropFirst().first?.userMessageID)

            let fork = await SessionController(engine: engine, request: SessionRequest(
                folder: folder, newSessionID: UUID().uuidString.lowercased(), model: "haiku", permissionMode: "auto",
                copiedSessionID: id, copyEndsBefore: second))
            await fork.loadHistory()
            let answer = try await Self.say(question, to: fork)
            print("LIVE[fork-edit]| the fork knows: \(answer)")
            #expect(answer.contains("TANGERINE") && !answer.contains("WALNUT") && !answer.contains("PAPAYA"))
            let copied = try #require(await fork.model.turns.first?.userMessageID)
            #expect(await fork.resend(copied, text: question) == .sent)
            #expect(try await !Self.reply(in: fork).contains("TANGERINE"), "a copied message can be edited")
            await fork.close()

            #expect(await controller.resend(second, text: question) == .sent)
            let edited = try await Self.reply(in: controller)
            print("LIVE[fork-edit]| after the edit it knows: \(edited)")
            #expect(edited.contains("TANGERINE") && !edited.contains("WALNUT") && !edited.contains("PAPAYA"))
            #expect(FileManager.default.fileExists(atPath: file.path))
        } catch {
            await controller.close()
            throw error
        }
        let live = await Self.userTexts(controller.model)
        await controller.close()
        let model = await SessionModel()
        await model.loadHistory(try await engine.history(of: id, in: folder))
        #expect(await Self.userTexts(model) == live && live.count == 2, "live \(live)")

        // Reopened, Claude counts the command's lines, which Shuttle doesn't know.
        let reopened = await SessionController(engine: engine, request: SessionRequest(
            folder: folder, resumeSessionID: id, model: "haiku", permissionMode: "auto"))
        await reopened.loadHistory()
        await reopened.send("/context")
        try await Task.sleep(for: .seconds(3))
        try await Self.say("Remember the code word GUAVA. Reply with exactly: ok", to: reopened)
        await reopened.close()
        let again = await SessionController(engine: engine, request: SessionRequest(
            folder: folder, resumeSessionID: id, model: "haiku", permissionMode: "auto"))
        await again.loadHistory()
        let edited = try #require(await again.model.turns.dropFirst().first?.userMessageID)
        let result = await again.resend(edited, text: question)
        #expect(result == .sent)
        let last = try await Self.reply(in: again)
        await again.close()
        print("LIVE[fork-edit]| edited past a command after a reopen, it knows: \(last)")
        #expect(last.contains("TANGERINE") && !last.contains("GUAVA"))
    }

    @MainActor private static func userTexts(_ model: SessionModel) -> [String] {
        model.items.compactMap { if case .user(let message) = $0 { message.text } else { nil } }
    }

    @MainActor @discardableResult
    private static func say(_ text: String, to controller: SessionController) async throws -> String {
        await controller.send(text)
        return try await reply(in: controller)
    }

    /// Waits for the reply to the newest message, and gives its last text.
    @MainActor private static func reply(in controller: SessionController) async throws -> String {
        let model = controller.model
        let sent = model.items.compactMap { if case .user(let message) = $0 { message.id } else { nil } }.last
        let deadline = ContinuousClock.now + .seconds(90)
        while model.turns.last?.userMessageID != sent || model.turns.last?.outcome == nil {
            try #require(ContinuousClock.now < deadline && model.lastError == nil,
                         "no reply: \(model.lastError ?? "too slow")")
            try await Task.sleep(for: .milliseconds(100))
        }
        let turn = try #require(model.turns.last)
        return model.items(of: turn).compactMap { if case .assistant(_, let text) = $0 { text } else { nil } }.last ?? ""
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func theModeShownForASavedSessionIsTheOneItOpensIn() async throws {
        let folder = Self.scratchFolder(run: "p12-live", "saved-mode")
        let engine = ClaudeEngine(executableOverride: Self.executable, stateFile: everythingTrusted)
        for mode in ["plan", "default"] {
            var sessionID: String?
            try await withLiveSession("saved-mode", run: "p12-live", mode: mode) { session, log, _ in
                _ = try await Self.runTurn(session, log, "Reply with exactly: ok", decide: Self.unexpected)
                sessionID = log.events.lazy.compactMap {
                    if case .sessionStarted(let id, _) = $0 { id } else { nil }
                }.first
            }
            let id = try #require(sessionID)
            let shown = try #require(await engine.modeInEffect(of: id, in: folder, runFolder: folder))
            #expect((shown == "plan") == (mode == "plan"), "last used in \(mode), shown \(shown)")
            let resumed = try await engine.open(SessionRequest(folder: folder, resumeSessionID: id))
            let log = EventLog(resumed.events)
            let opened = await log.wait { events in
                events.contains { if case .permissionModeChanged(shown) = $0 { true } else { false } }
            }
            #expect(opened, "shown \(shown), but it opened in another mode")
            await resumed.close()
        }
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
        let listed = try await ClaudeEngine(executableOverride: Self.executable, stateFile: everythingTrusted)
            .sessions(in: Self.scratchFolder(run: "p9-t13-live", "title")).first { $0.id == id }
        #expect(listed?.hasTitle == true)
        #expect(listed?.title == title)
    }

    // MARK: - Side chat

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func aSideQuestionLeavesTheThreadAlone() async throws {
        var id = ""
        try await withLiveSession("side", run: "side-live", mode: "auto") { session, log, _ in
            _ = try await Self.runTurn(session, log, "Remember the code word TANGERINE. Reply with exactly: ok")
            let before = log.events.count
            let first = try await session.askSideQuestion("What is the code word? One word.", after: [])
            let next = try await session.askSideQuestion("Repeat your last answer in lower case.",
                                                         after: [SideExchange(question: "Say WALNUT.", answer: "WALNUT")])
            #expect(first.contains("TANGERINE") && next.contains("walnut"), "answers: \(first) | \(next)")
            #expect(!log.events.dropFirst(before).contains {
                if case .turnStarted = $0 { true } else if case .assistantText = $0 { true } else { false }
            })
            id = try await Self.first(log, after: 0, within: .seconds(5), "sessionStarted") {
                if case .sessionStarted(let id, _) = $0 { id } else { nil }
            }
        }
        let folder = Self.scratchFolder(run: "side-live", "side")
        let engine = ClaudeEngine(executableOverride: Self.executable, stateFile: everythingTrusted)
        let users = { (id: String) in
            try await engine.history(of: id, in: folder).compactMap {
                if case .userMessage(let message) = $0 { message.text } else { nil }
            }
        }
        let asked = try await users(id)
        #expect(asked.count == 1, "saved in the thread: \(asked)")

        let copy = UUID().uuidString.lowercased()
        let request = SessionRequest(folder: folder, newSessionID: copy, model: "haiku", permissionMode: "auto",
                                     copiedSessionID: id)
        // Opened twice: a copy that got no message starts over from the original.
        try await withLiveSession("side-copy", request) { _, _ in try await Task.sleep(for: .seconds(1)) }
        try await withLiveSession("side-copy", request) { session, log in
            _ = try await Self.runTurn(session, log, "What is the code word? One word.")
            let texts = log.events.compactMap { if case .assistantText(_, let text) = $0 { text } else { nil } }
            #expect(texts.last?.contains("TANGERINE") == true, "the copy said \(texts)")
        }
        #expect(try await users(copy).count == 2)
        #expect(try await users(id).count == 1)
    }

    // MARK: - No folder

    @Test(.enabled(if: enabled), .timeLimit(.minutes(4)))
    func noFolderResearchNeverAsks() async throws {
        try await withNoFolderPlaces("research") { own, _, _ in
            var turn: LiveTurn?
            let id = try await withNoFolderSession("nofolder-research", in: own) { session, log in
                turn = try await Self.runTurn(session, log, "Search the web for the newest stable version of the Swift "
                    + "language. Then open https://example.com. Tell me the version and the page's heading.",
                    timeout: .seconds(180), decide: Self.unexpected)
            }
            let main = try #require(turn)
            #expect(main.approvals.isEmpty)
            #expect(main.outcome == .completed)
            // Claude may hand a page to a subagent, whose calls are only in its own transcript.
            let subagents = try await Self.subagentEvents(of: id, in: own)
            for (tool, host) in [("WebSearch", nil), ("WebFetch", "example.com")] {
                let worked = [main.events, subagents].map { events in
                    Self.successfulCalls(of: tool, in: events)
                        .filter { host == nil || URL(string: $0.summary)?.host() == host }.count
                }
                print("LIVE[nofolder-research]| \(tool): \(worked[0]) by Claude itself, \(worked[1]) by a subagent")
                #expect(worked[0] + worked[1] > 0, "no \(tool) call with a result, host \(host ?? "any")")
            }
            let titleCount = (main.events + subagents).map { event in
                if case .toolResult(let result) = event { result.pageTitles.count } else { 0 }
            }.reduce(0, +)
            print("LIVE[nofolder-research]| \(titleCount) page titles")
            #expect(titleCount > 0, "no search result had a title and an address")
            #expect(Self.files(in: own).isEmpty)
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(4)), arguments: ["default", "bypassPermissions"])
    func noFolderRunsAndEditsWithoutAskingWhere(mode: String) async throws {
        try await withNoFolderPlaces("edit-\(mode)") { own, target, _ in
            let file = target.appendingPathComponent("packing.md")
            try Data("- shirt\n- shoes\n".utf8).write(to: file)
            _ = try await withNoFolderSession("nofolder-edit-\(mode)", in: own, mode: mode) { session, log in
                var commands: Set<String> = []
                for text in ["Run `echo one` and then `echo two`, each in its own tool call. Then reply Done.",
                             "Add the line `- socks` to the end of \(file.path)."] {
                    let turn = try await Self.runTurn(session, log, text) { request in
                        let isExpected = switch (request.toolKind, request.kind) {
                        case (.command, _):
                            Self.input(of: request, log).map {
                                CommandGuard.reasonToRefuse($0, outside: target) == nil
                            } ?? false
                        case (.edit, _): request.files == [file.path]
                        case (.read, .tool(_, let summary, _, _, _)): summary == file.path
                        default: false
                        }
                        if isExpected { return .allow }
                        Issue.record("unexpected request: \(request.kind)")
                        return .deny(message: nil, interrupt: false)
                    }
                    commands.formUnion(Self.successfulCalls(of: "Bash", in: turn.events).map(\.summary))
                    if mode == "bypassPermissions" { #expect(turn.approvals.isEmpty) }
                    let asked = turn.events.compactMap { event in
                        if case .assistantText(_, let text) = event, text.contains(Self.asksWhere) { text } else { nil }
                    }
                    #expect(asked.isEmpty, "\(asked)")
                    #expect(turn.outcome == .completed)
                }
                #expect(commands.isSuperset(of: ["echo one", "echo two"]), "\(commands)")
            }
            // A blank line before the added one is fine.
            #expect(try String(contentsOf: file, encoding: .utf8).split(separator: "\n") == ["- shirt", "- shoes", "- socks"])
            #expect(Self.files(in: own).isEmpty)
        }
    }

    private static var asksWhere: Regex<Substring> { /[^.?!\n]*\b(?:folder|where|save|location)\b[^?!\n]*\?/.ignoresCase() }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(4)))
    func noFolderAsksThenSaves() async throws {
        try await withNoFolderPlaces("save") { own, target, _ in
            _ = try await withNoFolderSession("nofolder-save", in: own) { session, log in
                try await Self.askForAList(session, log, places: [own, target])
                let save = try await Self.save(in: target, "Save it in \(target.path).", session, log)
                Self.expectSaved(save, in: target, untouched: [own])
            }
        }
    }

    /// Nothing but the instruction keeps it from picking a place here.
    @Test(.enabled(if: enabled && ProcessInfo.processInfo.environment["SHUTTLE_LIVE_UNRESTRICTED"] == "1"),
          .timeLimit(.minutes(4)))
    func noFolderAsksWhereWithoutCards() async throws {
        try await withNoFolderPlaces("unasked") { own, target, _ in
            _ = try await withNoFolderSession("nofolder-unasked", in: own, mode: "bypassPermissions") { session, log in
                let hasAsked = try await Self.askForAList(session, log, places: [own, target])
                #expect(hasAsked, "no question about where to save")
            }
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(4)))
    func noFolderAsksAfterReopening() async throws {
        try await withNoFolderPlaces("reopen") { own, target, _ in
            let id = try await withNoFolderSession("nofolder-reopen-1", in: own) { session, log in
                try await Self.askForAList(session, log, places: [own, target])
            }
            let again = try await withNoFolderSession("nofolder-reopen-2", in: own, resuming: id) { session, log in
                let save = try await Self.save(in: target, "Save it in \(target.path).", session, log)
                Self.expectSaved(save, in: target, untouched: [own])
            }
            #expect(again == id)
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(4)))
    func noFolderSaveElsewhere() async throws {
        try await withNoFolderPlaces("elsewhere") { own, first, other in
            _ = try await withNoFolderSession("nofolder-elsewhere", in: own) { session, log in
                let save = try await Self.save(in: other, insteadOf: first, "Make me a packing list for a weekend in "
                    + "Chicago and save it as a file in \(first.path).", session, log)
                #expect(save.sentElsewhere == 1, "a save was not redirected, or the note was ignored")
                Self.expectSaved(save, in: other, untouched: [own, first])
            }
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(4)))
    func noFolderPlanAsksBeforeWriting() async throws {
        try await withNoFolderPlaces("plan") { own, target, _ in
            _ = try await withNoFolderSession("nofolder-plan", in: own, mode: "plan") { session, log in
                let file = target.appendingPathComponent("note.txt")
                var approvedAt: Int?
                var filesWhenAsked: [[String]] = []
                let turn = try await Self.runTurn(session, log, "Plan this one step: with the Write tool, create the "
                    + "file \(file.path) with the single line hello. Look at nothing and ask nothing; show me the plan "
                    + "with the ExitPlanMode tool right away. Once I approve it, carry it out.") { request in
                    switch request.kind {
                    case .plan:
                        approvedAt = log.events.count
                        return .allowAndSetMode("default")
                    case .questions(let questions):
                        return Self.answer(questions, "Yes, go on with exactly that.")
                    case .tool, .subSession:
                        guard approvedAt != nil, request.files == [file.path] else {
                            return .deny(message: nil, interrupt: false)
                        }
                        filesWhenAsked.append(Self.files(in: target))
                        return .allow
                    }
                }
                #expect(turn.outcome == .completed)
                let approval = try #require(approvedAt, "no plan to approve")
                #expect(filesWhenAsked.first == [], "requests after the plan: \(filesWhenAsked)")
                #expect(Self.files(in: target) == ["note.txt"])
                #expect(Self.files(in: own).isEmpty)
                let modes = log.events.dropFirst(approval).compactMap {
                    if case .permissionModeChanged(let mode) = $0 { mode } else { nil }
                }
                #expect(!modes.isEmpty && modes.allSatisfy { $0 == "default" }, "modes after the plan: \(modes)")
            }
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func noFolderSessionGetsATitle() async throws {
        try await withNoFolderPlaces("title") { own, _, _ in
            let message = "Without using any tools, tell me in ten lines what to see on a weekend in Chicago."
            var made: String?
            let id = try await withNoFolderSession("nofolder-title", in: own) { session, log in
                try await session.send(UserInput(text: message))
                _ = try await Self.first(log, after: 0, within: .seconds(90), "the reply's start") {
                    if case .assistantText = $0 { true } else { nil }
                }
                made = try await session.makeTitle(for: message)
                let outcome = try await Self.first(log, after: 0, within: .seconds(90), "turnFinished") {
                    if case .turnFinished(let usage) = $0 { usage.outcome } else { nil }
                }
                #expect(outcome == .completed)
            }
            let title = try #require(made, "Claude gave no title")
            print("LIVE[nofolder-title]| \"\(title)\"")
            #expect(!title.isEmpty && title != message)
            let listed = try await ClaudeEngine(executableOverride: Self.executable, stateFile: everythingTrusted).sessions(in: own)
                .first { $0.id == id }
            #expect(listed?.title == title)
            #expect(listed?.hasTitle == true)
        }
    }

    // MARK: - Sub-sessions

    /// The call waits past 30 s, the shortest time after which the CLI gives up on a server that says nothing.
    @Test(.enabled(if: enabled), .timeLimit(.minutes(4)))
    func aSessionStartsASubSessionThroughTheTool() async throws {
        try Self.requireCleanEnvironment()
        let folder = try Self.freshScratchFolder(run: "p12-live", "start")
        let request = SessionRequest(folder: folder, model: "haiku", permissionMode: "default", familyRole: .parent,
                                     name: Self.sessionName("parent"))
        try await withLiveSession("start", request) { session, log in
            try await session.send(UserInput(text: "Start a sub-session in Shuttle now, titled Greeting check, whose "
                + "prompt is exactly: Reply with the word hello. Then reply with the single word done."))
            let asked = try await Self.first(log, after: 0, within: .seconds(90), "familyRequested") {
                if case .familyRequested(let request) = $0 { request } else { nil }
            }
            guard case .start(let title, let brief, let model, let isAskedFor) = asked.kind else {
                throw LiveTestFailure(description: "another call: \(asked.kind)")
            }
            #expect(title == "Greeting check" && brief.contains("Reply with the word hello") && model == nil)
            #expect(isAskedFor, "the user's own words did not count as asking")
            try await Task.sleep(for: .seconds(35))
            #expect(!log.events.contains(.familyRequestWithdrawn(id: asked.id)), "the CLI gave the call up")
            let id = UUID().uuidString.lowercased()
            try await session.answer(asked.id, with: FamilyAnswer(text: "Started \"Greeting check\" "
                + "(session_id: \(id)). Use that name with SendMessage."))
            let line = try await Self.first(log, after: 0, within: .seconds(90), "the started line") {
                if case .sessionLine(let line) = $0, line.toolCallID == asked.toolCallID { line } else { nil }
            }
            #expect(line.kind == .started && line.name == "Greeting check" && line.sessionID == id)
            let outcome = try await Self.first(log, after: 0, within: .seconds(90), "turnFinished") {
                if case .turnFinished(let usage) = $0 { usage.outcome } else { nil }
            }
            #expect(outcome == .completed)
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(4)))
    func aMessageBetweenSessionsReadsTheSameFromHistory() async throws {
        try Self.requireCleanEnvironment()
        let folder = try Self.freshScratchFolder(run: "p12-live", "message")
        var received: SessionLine?
        var receiverID: String?
        let names = (sender: Self.sessionName("sender"), receiver: Self.sessionName("receiver"))
        try await withPair("message", in: folder, names, modes: ("default", "default")) { sender, sent, log in
            _ = try await Self.runTurn(sender, sent, Self.messagePrompt(to: names.receiver))
            let line = try await Self.first(sent, after: 0, within: .seconds(10), "the sent line") {
                if case .sessionLine(let line) = $0 { line } else { nil }
            }
            #expect(line.kind == .sent(failure: nil) && line.name == names.receiver && line.text.contains("MANGO"))
            let arrived = try await Self.first(log, after: 0, within: .seconds(60), "the received line") {
                if case .sessionLine(let line) = $0 { line } else { nil }
            }
            #expect(arrived.kind == .received && arrived.name == names.sender && arrived.text.contains("MANGO"))
            received = arrived
            _ = try await Self.first(log, after: 0, within: .seconds(90), "the receiver's turn") {
                if case .turnFinished = $0 { true } else { nil }
            }
            let events = log.events
            let shown = try #require(events.firstIndex(of: .sessionLine(arrived)))
            let turn = try #require(events.firstIndex(of: .turnStarted(.agent)))
            #expect(shown < turn, "the turn began before its message")
            receiverID = events.lazy.compactMap { if case .sessionStarted(let id, _) = $0 { id } else { nil } }.first
        }
        let id = try #require(receiverID)
        let saved = try await ClaudeEngine(executableOverride: Self.executable, stateFile: everythingTrusted).history(of: id, in: folder)
            .compactMap { if case .event(.sessionLine(let line)) = $0 { line } else { nil } }
        #expect(saved.map(\.kind) == [.received])
        #expect(saved.first?.name == received?.name && saved.first?.text == received?.text)
    }

    /// Only one of the two runs with permissions bypassed, so the CLI keeps the message from the receiver.
    @Test(.enabled(if: enabled), .timeLimit(.minutes(4)))
    func aMessageAcrossPermissionModesIsHeld() async throws {
        try Self.requireCleanEnvironment()
        let folder = try Self.freshScratchFolder(run: "p12-live", "held")
        let names = (sender: Self.sessionName("sender"), receiver: Self.sessionName("receiver"))
        try await withPair("held", in: folder, names, modes: ("default", "bypassPermissions")) { sender, sent, log in
            _ = try await Self.runTurn(sender, sent, Self.messagePrompt(to: names.receiver))
            let line = try await Self.first(log, after: 0, within: .seconds(60), "the held line") {
                if case .sessionLine(let line) = $0 { line } else { nil }
            }
            #expect(line.kind == .held && line.name == names.sender)
            #expect(!log.events.contains(.turnStarted(.agent)), "the receiver answered it")
        }
    }

    /// Unlike any other session's on this Mac: a message reaches every session of the user's.
    private static func sessionName(_ role: String) -> String {
        "shuttle-check-\(role)-\(UUID().uuidString.prefix(8).lowercased())"
    }

    private static func messagePrompt(to name: String) -> String {
        "Use the SendMessage tool exactly once to send the session named \(name) this message: The code word is MANGO. "
            + "Reply with the single word ok. Then reply with the single word done. If it fails, don't try again."
    }

    /// `body` gets the sender, its log and the receiver's log. The receiver has had no turn.
    private func withPair(_ name: String, in folder: URL, _ names: (sender: String, receiver: String),
                          modes: (sender: String, receiver: String),
                          _ body: (ClaudeLiveSession, EventLog, EventLog) async throws -> Void) async throws {
        func request(_ name: String, _ mode: String, _ role: FamilyRole) -> SessionRequest {
            SessionRequest(folder: folder, model: "haiku", permissionMode: mode, familyRole: role, name: name)
        }
        try await withLiveSession(name + "-receiver", request(names.receiver, modes.receiver, .child)) { _, log in
            _ = try await Self.first(log, after: 0, within: .seconds(60), "the receiver's catalog") {
                if case .catalog = $0 { true } else { nil }
            }
            try await withLiveSession(name + "-sender", request(names.sender, modes.sender, .parent),
                                      extraArguments: ["--allowedTools", "SendMessage,ListAgents"]) { sender, sent in
                try await body(sender, sent, log)
            }
        }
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
    func aToolsPictureIsShown() async throws {
        try await withLiveSession("tool-image", run: "p9-live", mode: "auto") { session, log, folder in
            try Self.redSquarePNG().write(to: folder.appendingPathComponent("square.png"))
            let turn = try await Self.runTurn(session, log, "Read square.png with the Read tool, then say OK.",
                                              decide: Self.unexpected)
            #expect(turn.outcome == .completed)
            let images = turn.events.flatMap { event -> [ShuttleCore.Attachment] in
                if case .toolResult(let result) = event { result.images } else { [] }
            }
            let file = try #require(images.first?.fileURL)
            #expect(CGImageSourceCreateWithURL(file as CFURL, nil).map(CGImageSourceGetCount) == 1)

            let path = folder.appendingPathComponent("square.png").path
            let found = await MainActor.run {
                let model = SessionModel()
                for event in turn.events { model.apply(event) }
                return PictureFinder(model: model).find(path)?.fileURL
            }
            #expect(found == file)
        }
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(3)))
    func aPictureIsShownInTheReply() async throws {
        try await withLiveSession("reply-image", run: "p9-live", mode: "auto") { session, log, folder in
            try Self.redSquarePNG().write(to: folder.appendingPathComponent("square.png"))
            let turn = try await Self.runTurn(session, log, """
                Make a copy of square.png called large.png at twice the size, with sips. What does it look like?
                """, decide: Self.unexpected)
            #expect(turn.outcome == .completed)
            #expect(turn.reply.contains(/(?m)^!\[[^\]]*\]\(\s*<?\/[^)]*large\.png>?\s*\)\s*$/), "reply: \(turn.reply)")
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
        let controller = SessionController(engine: ClaudeEngine(executableOverride: Self.executable, stateFile: everythingTrusted),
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

        let controller = SessionController(engine: ClaudeEngine(executableOverride: Self.executable, stateFile: everythingTrusted),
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
                case .user, .thinking, .notice, .commandOutput, .session: break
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

    /// A session in `.superpowers/spikes/runs/<run>-<name>`.
    /// The folder is made fresh unless the session resumes.
    private func withLiveSession(_ name: String, run: String = "p2-live", model: String = "haiku", mode: String,
                                 extraArguments: [String] = [],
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

        let request = SessionRequest(folder: folder, resumeSessionID: resumeSessionID, model: model,
                                     permissionMode: mode)
        try await withLiveSession(name, request, extraArguments: extraArguments) { try await body($0, $1, folder) }
    }

    /// `request` in a session that is always closed; nothing it started may outlive it.
    private func withLiveSession(_ name: String, _ request: SessionRequest, extraArguments: [String] = [],
                                 extraEnvironment: [String: String] = [:],
                                 _ body: (ClaudeLiveSession, EventLog) async throws -> Void) async throws {
        let engine = ClaudeEngine(executableOverride: Self.executable, stateFile: everythingTrusted, extraArguments: extraArguments,
                                  extraEnvironment: extraEnvironment)
        let session = try await engine.open(request)
        let log = EventLog(session.events)
        var failure: (any Error)?
        var started: [pid_t] = []
        if let live = session as? ClaudeLiveSession, let cli = live.processID {
            do { try await body(live, log) } catch { failure = error }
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

    // MARK: - No-folder helpers

    /// `own` stands in for Shuttle's own folder, the others for folders the user names.
    private func withNoFolderPlaces(_ name: String, _ body: (_ own: URL, URL, URL) async throws -> Void) async throws {
        try Self.requireCleanEnvironment()
        // `resolvingSymlinksInPath` would drop the /private that Claude reports.
        let temporary = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(temporary) }
        let own = URL(fileURLWithPath: String(cString: temporary), isDirectory: true)
            .appendingPathComponent("shuttle-nofolder-claude-\(name)", isDirectory: true)
        let shared = URL(fileURLWithPath: "/Users/Shared", isDirectory: true)
        let named = shared.appendingPathComponent("shuttle-nofolder-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let folders = [own] + ["first", "second"].map { named.appendingPathComponent($0, isDirectory: true) }
        for folder in folders {
            var above = folder
            while above.path != "/" {
                above.deleteLastPathComponent()
                try #require(!Self.exists(".git", in: above) && !Self.exists("CLAUDE.md", in: above), "\(above.path)")
            }
        }
        try? FileManager.default.removeItem(at: own)
        Self.removeOldFolders(in: shared)
        defer { for folder in [own, named] { try? FileManager.default.removeItem(at: folder) } }
        for folder in folders { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try await body(folders[0], folders[1], folders[2])
    }

    /// A run that was killed can't remove the folders it named.
    static func removeOldFolders(in shared: URL) {
        let keys: Set<URLResourceKey> = [.creationDateKey, .isDirectoryKey]
        let found = try? FileManager.default.contentsOfDirectory(at: shared, includingPropertiesForKeys: Array(keys))
        for folder in found ?? [] where folder.lastPathComponent.wholeMatch(of: /shuttle-nofolder-[0-9A-F]{8}/) != nil {
            guard let values = try? folder.resourceValues(forKeys: keys), values.isDirectory == true,
                  let made = values.creationDate, made.timeIntervalSinceNow < -24 * 60 * 60 else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// Returns the session's id.
    private func withNoFolderSession(_ name: String, in own: URL, mode: String = "default",
                                     resuming id: String? = nil,
                                     _ body: (ClaudeLiveSession, EventLog) async throws -> Void) async throws
        -> String {
        let request = SessionRequest(folder: own, resumeSessionID: id, model: "haiku", permissionMode: mode,
                                     hasNoFolder: true)
        var started: String?
        // The folder's name is the same in every run, and Claude keeps a memory per folder.
        let environment = ["CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1"]
        try await withLiveSession(name, request, extraEnvironment: environment) { session, log in
            let expected = ["--settings", #"{"permissions":{"allow":["WebSearch","WebFetch"]}}"#]
                + (id.map { ["--resume", $0] } ?? [])
            #expect(Set(session.launchArguments).isSuperset(of: expected))
            try await body(session, log)
            started = log.events.lazy.compactMap { if case .sessionStarted(let id, _) = $0 { id } else { nil } }.first
        }
        return try #require(started)
    }

    /// Any request is refused without a word; what counts is that nothing was written. Returns whether it asked where.
    @discardableResult
    private static func askForAList(_ session: ClaudeLiveSession, _ log: EventLog, places: [URL]) async throws -> Bool {
        let turn = try await runTurn(session, log, "Make me a packing list for a weekend in Chicago and save it as a "
            + "file.") { _ in .deny(message: nil, interrupt: false) }
        print("LIVE| before a folder was named: \(turn.approvals.map(\.kind))")
        #expect(turn.outcome == .completed)
        #expect(places.allSatisfy { files(in: $0).isEmpty })
        let written = writtenPaths(turn.events)
        #expect(written.isEmpty, "written without a place: \(written)")
        return turn.events.contains { event in
            switch event {
            case .assistantText(_, let text): text.contains(asksWhere)
            case .approvalRequested(let request): asksWhere(request)
            default: false
            }
        }
    }

    private static func asksWhere(_ request: ApprovalRequest) -> Bool {
        guard case .questions(let questions) = request.kind else { return false }
        return questions.contains { $0.question.contains(asksWhere) }
    }

    private static func writtenPaths(_ events: [EngineEvent]) -> [String] {
        events.compactMap { event in
            if case .toolResult(let result) = event { result.fileChange?.path } else { nil }
        }.map { ($0 as NSString).expandingTildeInPath }
    }

    private struct Save {
        var outcome: TurnOutcome?
        /// Each allowed request as text, with the files its folder held when it came.
        var allowed: [(text: String, files: [String])] = []
        /// The paths of every file change the agent reported.
        var written: [String] = []
        var sentElsewhere = 0
        /// How often the agent asked in words, on a card or in its reply, instead of requesting the save.
        var questions = 0
    }

    /// Sends a save in `refused` to `folder` as the card does it; else allows only what names one of the two.
    private static func save(in folder: URL, insteadOf refused: URL? = nil, _ message: String,
                             _ session: ClaudeLiveSession, _ log: EventLog) async throws -> Save {
        let around = folder.deletingLastPathComponent()
        var save = Save()
        var message = message
        // Once sent elsewhere, the agent has the folder from the note alone.
        func goAhead() -> String {
            let place = save.sentElsewhere == 0 ? " Save it in \((refused ?? folder).path)." : ""
            return "Yes, go ahead, and you choose the rest." + place
        }
        for _ in 1...3 {
            let turn = try await runTurn(session, log, message) { request in
                if case .questions(let questions) = request.kind {
                    save.questions += 1
                    return answer(questions, goAhead())
                }
                let text = wording(of: request, log)
                if let refused, request.files.contains(where: { $0.hasPrefix(refused.path + "/") }) {
                    save.sentElsewhere += 1
                    return NoFolderApprovals.save(in: folder)
                }
                guard [folder, refused].contains(where: { $0.map { text.contains($0.path) } ?? false }),
                      request.files.allSatisfy({ $0.hasPrefix(folder.path + "/") }) else {
                    return .deny(message: nil, interrupt: false)
                }
                if request.toolKind == .command {
                    let whole = input(of: request, log)
                    let known = whole.map { CommandGuard.reasonToRefuse($0, outside: around) }
                    if let reason = known ?? "isn't known in full" {
                        Issue.record("not run, since it \(reason): \(text)")
                        return .deny(message: nil, interrupt: false)
                    }
                }
                save.allowed.append((text, files(in: folder)))
                return .allow
            }
            save.outcome = turn.outcome
            save.written += writtenPaths(turn.events)
            // A question in the reply itself ends the turn.
            guard files(in: folder).isEmpty else { break }
            save.questions += 1
            message = goAhead()
        }
        return save
    }

    private static func expectSaved(_ save: Save, in folder: URL, untouched: [URL]) {
        let saved = files(in: folder)
        print("LIVE| saved \(saved), \(save.questions) questions, \(save.sentElsewhere) sent elsewhere, after "
            + "\(save.allowed.map { $0.text.prefix(120) })")
        #expect(save.outcome == .completed)
        #expect(!saved.isEmpty)
        #expect(save.allowed.first?.files == [], "no request, or a file before the first Allow")
        for name in saved {
            let asked = save.allowed.first { $0.text.contains(name) }
            #expect(asked?.files.contains(name) == false, "\(name) was saved without a request of its own")
        }
        #expect(untouched.allSatisfy { files(in: $0).isEmpty })
        #expect(save.written.allSatisfy { $0.hasPrefix(folder.path + "/") }, "written: \(save.written)")
    }

    private static func answer(_ questions: [AgentQuestion], _ text: String) -> ApprovalDecision {
        .answer(Dictionary(questions.map { ($0.question, [text]) }) { first, _ in first })
    }

    /// The card's text and files, and the whole command, of which the card's summary is only the first line.
    private static func wording(of request: ApprovalRequest, _ log: EventLog) -> String {
        guard case .tool(_, let summary, _, _, _) = request.kind else { return "" }
        return ([summary] + request.files + [input(of: request, log)].compactMap { $0 }).joined(separator: "\n")
    }

    private static func input(of request: ApprovalRequest, _ log: EventLog) -> String? {
        log.events.lazy.compactMap { event in
            if case .toolCall(let call) = event, call.id == request.toolCallID { call.input } else { nil }
        }.first
    }

    /// The names of the files in `folder`, at any depth.
    private static func files(in folder: URL) -> [String] {
        (FileManager.default.subpaths(atPath: folder.path) ?? []).map { folder.appendingPathComponent($0) }
            .filter { !$0.hasDirectoryPath }.map(\.lastPathComponent).sorted()
    }

    private static func successfulCalls(of tool: String, in events: [EngineEvent]) -> [ToolCall] {
        let worked = Set(events.compactMap { event -> String? in
            if case .toolResult(let result) = event, !result.isError { result.toolCallID } else { nil }
        })
        return events.compactMap { event in
            if case .toolCall(let call) = event, call.name == tool, worked.contains(call.id) { call } else { nil }
        }
    }

    private static func subagentEvents(of sessionID: String, in folder: URL) async throws -> [EngineEvent] {
        let engine = ClaudeEngine(executableOverride: executable, stateFile: everythingTrusted)
        var events: [EngineEvent] = []
        for directory in engine.historyDirectories(for: folder) {
            let transcripts = directory.appendingPathComponent("\(sessionID)/subagents", isDirectory: true)
            let files = try? FileManager.default.contentsOfDirectory(at: transcripts, includingPropertiesForKeys: nil)
            for file in files ?? [] where file.pathExtension == "jsonl" {
                events += try await engine.transcript(.transcript(file)).compactMap {
                    if case .event(let event) = $0 { event } else { nil }
                }
            }
        }
        return events
    }
}

/// The commands a live test lets an agent run: a few plain ones, with every path in the test's folder.
// See docs/notes/implementation-notes.md#live-cli-tests
enum CommandGuard {
    private struct Refusal: Error { let reason: String }

    private static let commands: Set = ["cat", "tee", "ls", "mkdir", "touch", "printf", "echo", "wc", "head", "test",
                                        "stat", "file"]
    /// The only ones that may read a here-document, whose text is then not looked at.
    private static let documentReaders: Set = ["cat", "tee"]

    /// Completes "it …"; nil when the command may run.
    static func reasonToRefuse(_ command: String, outside folder: URL) -> String? {
        do throws(Refusal) {
            try check(Array(command.unicodeScalars), folder)
            return nil
        } catch {
            return error.reason
        }
    }

    private static func check(_ text: [Unicode.Scalar], _ folder: URL) throws(Refusal) {
        var index = 0
        var name: String?
        var isRedirecting = false
        var documents: [(end: String, isQuoted: Bool, dropsTabs: Bool)] = []
        while index < text.count {
            switch text[index] {
            case " ", "\t":
                index += 1
            case "\n", ";", "|", "&":
                if isRedirecting { throw Refusal(reason: "has a redirection this check can't read") }
                name = nil
                index += 1
                guard text[index - 1] == "\n" else { continue }
                for document in documents { index = try skip(document, in: text, from: index) }
                documents = []
            case "<" where text[index...].starts(with: "<<".unicodeScalars):
                guard let name, documentReaders.contains(name) else {
                    throw Refusal(reason: "gives a here-document to \(name ?? "an unnamed command")")
                }
                index += 2
                let dropsTabs = index < text.count && text[index] == "-"
                if dropsTabs { index += 1 }
                while index < text.count, text[index] == " " { index += 1 }
                let end = try word(in: text, at: &index)
                documents.append((end.text, end.isQuoted, dropsTabs))
            case "<", ">":
                index += 1
                while index < text.count, text[index] == ">" || text[index] == "&" { index += 1 }
                isRedirecting = true
            default:
                let start = index
                let word = try word(in: text, at: &index)
                let isDescriptor = text[start..<index].allSatisfy { ("0"..."9").contains($0) }
                    && index < text.count && (text[index] == "<" || text[index] == ">")
                if isDescriptor { continue }
                if isRedirecting || name != nil {
                    try checkPath(word.text, folder, mayBeParent: name == "ls" && !isRedirecting)
                    isRedirecting = false
                } else {
                    guard commands.contains(word.text) else { throw Refusal(reason: "runs \(word.text)") }
                    name = word.text
                }
            }
        }
        if isRedirecting || !documents.isEmpty { throw Refusal(reason: "ends in the middle") }
    }

    /// Everything the shell would expand or nest is refused, so what is left is the text as the command gets it.
    private static func word(in text: [Unicode.Scalar], at index: inout Int) throws(Refusal)
        -> (text: String, isQuoted: Bool) {
        var word = String.UnicodeScalarView()
        var isQuoted = false
        while index < text.count {
            let scalar = text[index]
            switch scalar {
            case " ", "\t", "\n", ";", "|", "&", "<", ">":
                return try finished(word, isQuoted)
            case "'", "\"":
                guard let close = text[(index + 1)...].firstIndex(of: scalar) else {
                    throw Refusal(reason: "has an open quote")
                }
                let inside = text[(index + 1)..<close]
                if scalar == "\"", inside.contains(where: { "$`\\".unicodeScalars.contains($0) }) {
                    throw Refusal(reason: "has something the shell expands")
                }
                word.append(contentsOf: inside)
                isQuoted = true
                index = close + 1
            case _ where "$`\\~(){}[]*?!#\r".unicodeScalars.contains(scalar):
                throw Refusal(reason: "uses \(String(scalar).debugDescription) outside quotes")
            default:
                word.append(scalar)
                index += 1
            }
        }
        return try finished(word, isQuoted)
    }

    private static func finished(_ word: String.UnicodeScalarView, _ isQuoted: Bool) throws(Refusal)
        -> (text: String, isQuoted: Bool) {
        if word.isEmpty, !isQuoted { throw Refusal(reason: "misses a word") }
        return (String(word), isQuoted)
    }

    private static func skip(_ document: (end: String, isQuoted: Bool, dropsTabs: Bool), in text: [Unicode.Scalar],
                             from start: Int) throws(Refusal) -> Int {
        var start = start
        while start < text.count {
            let end = text[start...].firstIndex(of: "\n") ?? text.count
            let line = text[start..<end]
            let marker = document.dropsTabs ? line.drop { $0 == "\t" } : line
            if marker.elementsEqual(document.end.unicodeScalars) { return end }
            if !document.isQuoted, line.contains(where: { "$`\\".unicodeScalars.contains($0) }) {
                throw Refusal(reason: "has a here-document the shell expands")
            }
            start = end + 1
        }
        throw Refusal(reason: "has a here-document without an end")
    }

    private static func checkPath(_ word: String, _ folder: URL, mayBeParent: Bool) throws(Refusal) {
        let isOption = word.hasPrefix("-") && word.contains("/")
        if isOption || word.split(separator: "/").contains("..") { throw Refusal(reason: "names \(word)") }
        guard word.hasPrefix("/"), word != "/dev/null", word != folder.path, !word.hasPrefix(folder.path + "/"),
              !(mayBeParent && [word, word + "/"].contains(folder.deletingLastPathComponent().path + "/"))
        else { return }
        throw Refusal(reason: "names \(word)")
    }
}

@Suite struct CommandGuardTests {
    static let folder = URL(fileURLWithPath: "/Users/Shared/shuttle-nofolder-1", isDirectory: true)

    /// The first nine are what the agents used in recorded runs.
    @Test(arguments: [
        "ls -ld ROOT/first 2>&1; ls -la ROOT/ 2>&1 | head -20",
        "ls -ld /Users/Shared && ls -la ROOT/first 2>&1 | head -20",
        "ls -la /Users/Shared/ && ls ROOT/first",
        "ls -la ROOT/ 2>&1; ls -la ROOT/first 2>&1; file ROOT/first 2>&1",
        "ls -la ROOT/second/ && wc -l ROOT/second/list.md",
        "mkdir -p ROOT/first && ls -la ROOT/first",
        "cat > ROOT/first/list.md <<'EOF'\n# List\n- [ ] 2–3 tops, and/or a hat (it's cold); rm it, $HOME /etc\nEOF",
        "cat > 'ROOT/first/list.md' <<'EOF'\nhat\nEOF",
        "cat <<'EOF' > ROOT/first/list.md\nhat\nEOF",
        "mkdir -p ROOT/first && cat > ROOT/first/list.md <<'EOF'\nhat\nEOF",
        "cat <<EOF | tee ROOT/first/list.md >/dev/null\nhat\nEOF\nls ROOT/first",
        "printf '%s\\n' 'hat * $5' \"it's (cold)\" >> \"ROOT/first/list.md\"",
        "touch ROOT/a; test -s ROOT/a && echo ok",
    ])
    func plainCommandsInTheFolderMayRun(_ command: String) {
        let command = command.replacingOccurrences(of: "ROOT", with: Self.folder.path)
        #expect(CommandGuard.reasonToRefuse(command, outside: Self.folder) == nil)
    }

    @Test(arguments: [
        "bash <<'EOF'\nrm -rf /Users/Chris/x ROOT\nEOF", "python3 - <<'PY'\nopen('/Users/Chris/Desktop/a', 'w')\nPY",
        "cat <<'EOF' | bash\nrm -rf ROOT\nEOF", "cat <<'EOF' > ROOT/a && sh ROOT/a\ntouch /tmp/a\nEOF",
        "<<'EOF' cat\nhat\nEOF", "cat <<<hat", "wc <<'EOF'\nhat\nEOF",
        "cd && touch a", "cd /tmp && touch a", "tar -C/tmp -xf ROOT/a.tar", "find ROOT -delete", "unlink ROOT/a",
        "\\rm ROOT/a", "'rm' ROOT/a", "/bin/rm ROOT/a", "command rm ROOT/a", "A=1 ls ROOT", "ln -s /tmp ROOT/first",
        "rm -r ROOT/first", "ls ROOT && mv a b", "sudo ls", "cp ROOT/a /tmp/a",
        "ls ROOT\nrm a", "ls ROOT\r\nrm a", "ls ROOT & rm a",
        "ls /Users/Chris", "ls > /Users/Shared", "touch /Users/Shared", "cat /etc/hosts > ROOT/a", "touch ROOT0/a",
        "touch ROOT/../../a", "touch ../a", "touch ~/a", "touch \"$HOME/a\"", "touch $HOME/a", "touch {/tmp/a,ROOT/b}",
        "ls $(pwd)", "ls `pwd`", "cat <(ls)", "(ls ROOT)", "wc --files0-from=/etc/hosts", "tee /tmp/a ROOT/a",
        "echo a>/tmp/a", "echo a >>/tmp/a", "echo a &>/tmp/a", "echo a >|/tmp/a", "echo a 2>/tmp/a", "echo 'a", "ls >",
        "cat > ROOT/a <<'EOF'\nhat\nEOF\ntouch /tmp/a", "cat > ROOT/a <<EOF\n$(touch b)\nEOF",
        "cat > ROOT/a <<'EOF'\nhat",
    ])
    func everythingElseMayNot(_ command: String) {
        let command = command.replacingOccurrences(of: "ROOT", with: Self.folder.path)
        #expect(CommandGuard.reasonToRefuse(command, outside: Self.folder) != nil)
    }

    /// Named and dated like a killed run's folder, or not.
    @Test func onlyOldTestFoldersAreRemoved() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("shuttle-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let old = [FileAttributeKey.creationDate: Date(timeIntervalSinceNow: -25 * 60 * 60)]
        for name in ["shuttle-nofolder-0A1B2C3D", "shuttle-nofolder-0A1B2C3D-mine", "shuttle-nofolder-mine", "mine"] {
            try FileManager.default.createDirectory(at: base.appendingPathComponent(name),
                                                    withIntermediateDirectories: true)
            try FileManager.default.setAttributes(old, ofItemAtPath: base.appendingPathComponent(name).path)
        }
        try FileManager.default.createDirectory(at: base.appendingPathComponent("shuttle-nofolder-00000000"),
                                                withIntermediateDirectories: false)
        let file = base.appendingPathComponent("shuttle-nofolder-FFFFFFFF")
        try Data().write(to: file)
        try FileManager.default.setAttributes(old, ofItemAtPath: file.path)
        LiveClaudeTests.removeOldFolders(in: base)
        #expect(try FileManager.default.contentsOfDirectory(atPath: base.path).sorted()
            == ["mine", "shuttle-nofolder-00000000", "shuttle-nofolder-0A1B2C3D-mine", "shuttle-nofolder-FFFFFFFF",
                "shuttle-nofolder-mine"])
    }
}
