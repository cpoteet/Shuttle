import Foundation
import ShuttleCore
import Testing
@testable import CodexEngine

// See docs/notes/implementation-notes.md#live-cli-tests
@Suite(.serialized) struct LiveCodexTests {
    @Test(.enabled(if: LiveCodex.enabled), .timeLimit(.minutes(3)))
    func liveTurnStreamsAndFinishes() async throws {
        try await LiveCodex.withSession("turn", mode: CodexModes.readOnly) { live in
            let input = UserInput(text: "Without running any command, reply with the numbers 1 to 60 in words, one "
                + "per line, and nothing else.")
            let events = try await LiveCodex.runTurn(live, input)
            let usage = try #require(events.compactMap(\.turnFinished).first)
            #expect(usage.outcome == .completed)
            #expect(usage.tokensKnown && usage.outputTokens > 0)
            #expect(events.contains(.userMessage(id: input.id, delivery: .started)))
            #expect(events.contains { $0.contextUsage != nil })
            var texts: [String: [String]] = [:]
            for (id, text) in events.compactMap(\.assistantText) { texts[id, default: []].append(text) }
            #expect(texts.values.contains { $0.count > 1 }, "updates per row: \(texts.mapValues(\.count))")
            for list in texts.values {
                for (earlier, later) in zip(list, list.dropFirst()) { #expect(later.hasPrefix(earlier)) }
            }
            #expect(texts.values.contains { $0.last?.lowercased().contains("sixty") == true })
            let all = await live.log.events
            #expect(all.contains(.effortChanged("low")))
            #expect(all.contains(.modelChanged(LiveCodex.model)))
        }
    }

    @Test(.enabled(if: LiveCodex.enabled), .timeLimit(.minutes(3)))
    func liveInterruptLeavesTaskThenStop() async throws {
        try await LiveCodex.withSession("interrupt", mode: CodexModes.readOnly) { live in
            let start = await live.log.events.count
            try await live.session.send(UserInput(text: "Run exactly this shell command and nothing else, and wait for "
                + "it to finish: sleep 60"))
            let sleepers = try await LiveCodex.waitForCommand("sleep 60", live, after: start)
            try await live.session.perform(.interrupt)
            let usage = try await LiveCodex.first(live.log, after: start, within: .seconds(15), "turnFinished") {
                $0.turnFinished
            }
            #expect(usage.outcome == .interrupted)
            let task = try await LiveCodex.first(live.log, after: start, within: .seconds(5), "taskStarted") {
                $0.taskStarted
            }
            #expect(task.kind == .command && task.isBackground && task.canStop)
            #expect(sleepers.allSatisfy { LiveCodex.isRunning($0.pid) })

            try await live.session.perform(.stopTask(id: task.id))
            let finished = try await LiveCodex.first(live.log, after: start, within: .seconds(15), "taskFinished") {
                $0.taskFinished
            }
            #expect(finished.id == task.id)
            #expect(finished.status == .stopped)
            #expect(await LiveCodex.waitUntilGone(sleepers.map(\.pid), timeout: .seconds(10)))
        }
    }

    @Test(.enabled(if: LiveCodex.enabled), .timeLimit(.minutes(4)))
    func liveUndoRestoresPatch() async throws {
        let original = (1...12).map { "line \($0)\n" }.joined()
        try await LiveCodex.withSession("undo", mode: CodexModes.workspace, files: ["long.txt": original]) { live in
            func read(_ name: String) -> String? {
                try? String(contentsOf: live.folder.appendingPathComponent(name), encoding: .utf8)
            }
            let rule = " Use only the apply_patch tool, no shell command, then reply with the single word done."
            let middle = UserInput(text: "Create new.txt with the one line hello, and in long.txt change the line "
                + "\"line 6\" to \"LINE SIX\"." + rule)
            #expect(try await LiveCodex.runTurn(live, middle).compactMap(\.turnFinished).first?.outcome == .completed)
            let afterMiddle = original.replacingOccurrences(of: "line 6\n", with: "LINE SIX\n")
            try #require(read("long.txt") == afterMiddle && read("new.txt") == "hello\n")

            let end = UserInput(text: "In long.txt change the last line, \"line 12\", to \"LINE TWELVE\" and add the "
                + "line \"line 13\" after it." + rule)
            #expect(try await LiveCodex.runTurn(live, end).compactMap(\.turnFinished).first?.outcome == .completed)
            try #require(read("long.txt") == afterMiddle.replacingOccurrences(of: "line 12\n",
                                                                              with: "LINE TWELVE\nline 13\n"))
            for item in live.wire.completedItems("fileChange") {
                print("LIVE[undo]| \(String(decoding: FixtureReplay.encode(item["changes"] ?? .null), as: UTF8.self))")
            }

            let last = try await live.session.undoFiles(before: end.id, preview: false)
            #expect(last.canUndo, "\(last)")
            #expect(read("long.txt") == afterMiddle)
            let preview = try await live.session.undoFiles(before: middle.id, preview: true)
            #expect(preview.canUndo && preview.files.count == 2, "\(preview)")
            #expect(read("long.txt") == afterMiddle)
            let all = try await live.session.undoFiles(before: middle.id, preview: false)
            #expect(all.canUndo, "\(all)")
            #expect(read("long.txt") == original)
            #expect(read("new.txt") == nil)
        }
    }

    @Test(.enabled(if: LiveCodex.enabled), .timeLimit(.minutes(3)))
    func liveClientIDSurvivesHistory() async throws {
        try await LiveCodex.withSession("clientid", mode: CodexModes.readOnly) { live in
            let input = UserInput(text: "Reply with the single word pong. Do not run any command.")
            _ = try await LiveCodex.runTurn(live, input)
            await live.session.close()
            let history = try await live.engine.history(of: live.threadID, in: live.folder)
            let ids = history.compactMap { if case .userMessage(let message) = $0 { message.id } else { nil } }
            print("LIVE[clientid]| sent \(input.id) history \(ids)")
            #expect(ids == [input.id])
        }
    }

    @Test(.enabled(if: LiveCodex.enabled), .timeLimit(.minutes(4)))
    func liveCompactAndReviewWaitForTheRunningTurn() async throws {
        try await LiveCodex.withSession("commands", mode: CodexModes.readOnly) { live in
            let commands = [("sleep 8", "/compact"), ("sleep 9", "/review Reply with the words no findings. Run no command.")]
            for (sleep, text) in commands {
                let start = await live.log.events.count
                try await live.session.send(UserInput(text: "Run exactly this shell command and nothing else, wait for "
                    + "it to finish, then reply with the single word slept: \(sleep)"))
                _ = try await LiveCodex.waitForCommand(sleep, live, after: start)
                let command = UserInput(text: text)
                try await live.session.send(command)
                _ = await live.log.wait(timeout: .seconds(90)) {
                    $0.dropFirst(start).compactMap(\.turnFinished).count >= 2
                }
                let events = Array(await live.log.events.dropFirst(start))
                #expect(events.compactMap(\.turnFinished?.outcome) == [.completed, .completed], "\(text)")
                let firstEnd = try #require(events.firstIndex { $0.turnFinished != nil })
                let reply = events[..<firstEnd].compactMap(\.assistantText).last?.text.lowercased()
                #expect(reply?.contains("slept") == true, "\(text)")
                let queued = try #require(events.firstIndex(of: .userMessage(id: command.id, delivery: .queued)))
                let started = try #require(events.firstIndex(of: .userMessage(id: command.id, delivery: .started)))
                #expect(queued < firstEnd && firstEnd < started)
            }
            #expect(await live.log.events.contains(.compacted))
        }
    }

    @Test(.enabled(if: LiveCodex.enabled), .timeLimit(.minutes(4)))
    func liveAnswerReachesTheRunningTurn() async throws {
        try await LiveCodex.withSession("question", mode: CodexModes.readOnly) { live in
            try await live.session.perform(.setPermissionMode(CodexModes.plan))
            let start = await live.log.events.count
            try await live.session.send(UserInput(text: "First use the request_user_input_async tool to ask me one "
                + "question, Which color?, with the options Red and Blue. Then, in this same turn and without waiting for "
                + "my answer, run exactly this shell command and wait for it to finish: sleep 15. Then reply with one "
                + "sentence naming the color I chose, or saying that you have no answer. Do not write a plan."))
            let request = try await LiveCodex.first(live.log, after: start, within: .seconds(60), "question") { $0.approval }
            guard case .questions(let questions) = request.kind, let question = questions.first else {
                throw LiveTestFailure(description: "not a question: \(request.kind)")
            }
            _ = try await LiveCodex.waitForProcess(running: "sleep 15", within: .seconds(30))
            try await live.session.respond(to: request.id, with: .answer([question.question: ["Blue"]]))
            _ = try await LiveCodex.first(live.log, after: start, within: .seconds(60), "turnFinished") { $0.turnFinished }
            let events = await live.log.events.dropFirst(start)
            #expect(events.filter(\.turnStarted).count == 1)
            #expect(events.compactMap(\.assistantText).last?.text.contains("Blue") == true)
        }
    }

    /// The engine as the app makes it, with no recording in between.
    @Test(.enabled(if: LiveCodex.enabled), .timeLimit(.minutes(3)))
    func liveListAndArchive() async throws {
        try LiveCodex.requireCleanEnvironment()
        let folder = try LiveCodex.freshFolder("list")
        let engine = CodexEngine()
        let catalog = try await engine.catalog(in: folder)
        #expect(catalog.current.contains { $0.isRecommended })
        #expect((catalog.current + catalog.more).contains { $0.id == LiveCodex.model })
        #expect(catalog.commands.count >= CodexCatalog.commandTable.count)
        #expect(await engine.sessions(in: folder).isEmpty)

        let opened = try await engine.open(SessionRequest(folder: folder, model: LiveCodex.model, effort: "low",
                                                          permissionMode: CodexModes.readOnly))
        let session = try #require(opened as? CodexLiveSession)
        let log = EventLog(session)
        let id = try await LiveCodex.first(log, within: .seconds(5), "sessionStarted") {
            if case .sessionStarted(let id, _) = $0 { id } else { nil }
        }
        print("LIVE[list]| thread \(id)")
        guard await log.wait(for: .permissionModeChanged(CodexModes.readOnly)) else {
            await session.close()
            throw LiveTestFailure(description: "the thread is not read only")
        }
        try await session.send(UserInput(text: "Reply with the single word pong. Do not run any command."))
        let finished = await log.wait(timeout: .seconds(90)) { $0.contains { $0.turnFinished != nil } }
        let started = LiveCodex.descendants(of: getpid())
        for row in started { print("LIVE[list]| process \(row.pid) \(row.command.prefix(80))") }
        await session.close()

        let listed = await engine.sessions(in: folder)
        try await engine.deleteSession(id, in: folder)
        print("LIVE[list]| archived \(id)")
        #expect(finished)
        #expect(listed.map(\.id) == [id])
        #expect(listed.first?.title == "Reply with the single word pong. Do not run any command.")
        #expect(abs(listed.first?.updatedAt.timeIntervalSinceNow ?? -.infinity) < 120)
        #expect(await engine.sessions(in: folder).isEmpty)
        #expect(try await !engine.history(of: id, in: folder).isEmpty)
    }
}
