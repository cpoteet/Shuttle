import AppKit
import Foundation
import ShuttleCore
import SwiftUI
import Testing
@testable import ClaudeEngine
@testable import ShuttleUI

@MainActor
@Suite struct TaskOutputSheetSmokeTests {
    nonisolated private static let start = Date(timeIntervalSince1970: 1_800_000_000)
    private static let transcript = TaskOutput.transcript(URL(fileURLWithPath: "/tmp/agent.jsonl"))

    private static func task(_ output: TaskOutput?, kind: TaskKind = .command, status: TaskStatus = .running,
                             endedAt: Date? = nil) -> TaskItem {
        TaskItem(id: "t1", kind: kind, description: "swift test", status: status, toolCallID: "b1", startedAt: start,
                 endedAt: endedAt, output: output)
    }

    private static func host(_ view: some View) {
        let host = NSHostingView(rootView: view.frame(width: 720, height: 560))
        host.frame = CGRect(x: 0, y: 0, width: 720, height: 560)
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width > 0)
    }

    private static func temporaryLog(_ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("shuttle-task-\(UUID().uuidString).output")
        try Data(text.utf8).write(to: url)
        return url
    }

    private static func readOnly(_ texts: [String]) -> SessionController {
        let entries: [HistoryEntry] = [.event(.turnStarted(.agent))]
            + texts.enumerated().map { .event(.assistantText(messageID: "m\($0.offset)#0", text: $0.element)) }
            + [.event(.turnFinished(TurnUsage(inputTokens: 1, outputTokens: 1, cacheCreationTokens: 0,
                                              cacheReadTokens: 0, durationMs: 1_000, outcome: .completed)))]
        return SessionController.readOnly(engine: ClaudeEngine(projectsRoot: URL(fileURLWithPath: "/nonexistent"),
                                                               tasksRoot: URL(fileURLWithPath: "/nonexistent")),
                                          folder: URL(fileURLWithPath: "/p"), entries: entries)
    }

    // MARK: - Log

    @Test func logShowsTheWholeFile() async throws {
        let url = try Self.temporaryLog("Building…\nCompiling 1 of 2\rCompiling 2 of 2\n\nAll tests passed\n")
        defer { try? FileManager.default.removeItem(at: url) }
        let loader = TaskOutputLoader(output: .log(url), isRunning: { false }, loadTranscript: { _ in nil })
        #expect(loader.content == .loading)
        await loader.refresh()
        #expect(loader.content == .log("Building…\nCompiling 2 of 2\nAll tests passed"))
        let running = Self.task(.log(url))
        Self.host(TaskOutputSheet(task: running, currentTask: { running }, loadTranscript: { _ in nil },
                                  onClose: {}))
        Self.host(TaskOutputContentView(content: loader.content))
        Self.host(TaskOutputContentView(content: .log("")))
    }

    @Test func logRefreshesWhileRunningAndOnceMoreAfter() async throws {
        let url = try Self.temporaryLog("one\n")
        defer { try? FileManager.default.removeItem(at: url) }
        var checks = 0
        let loader = TaskOutputLoader(output: .log(url), isRunning: {
            checks += 1
            if checks == 2 { try? Data("one\ntwo\n".utf8).write(to: url) }
            return checks < 2
        }, loadTranscript: { _ in nil }, logInterval: .milliseconds(5))
        await loader.run()
        #expect(checks == 2)
        #expect(loader.content == .log("one\ntwo"))
    }

    @Test func missingLogSaysTheOutputIsGone() async {
        let missing = URL(fileURLWithPath: "/nonexistent/task.output")
        let loader = TaskOutputLoader(output: .log(missing), isRunning: { false }, loadTranscript: { _ in nil })
        await loader.refresh()
        #expect(loader.content == .unavailable)
        let none = TaskOutputLoader(output: nil, isRunning: { false }, loadTranscript: { _ in nil })
        await none.refresh()
        #expect(none.content == .unavailable)
        #expect(TaskOutputContentView.unavailableText == "The output is no longer available.")
        let failed = Self.task(.log(missing), status: .failed)
        Self.host(TaskOutputSheet(task: failed, currentTask: { failed }, loadTranscript: { _ in nil }, onClose: {}))
        Self.host(TaskOutputContentView(content: .unavailable))
        Self.host(TaskOutputContentView(content: .loading))
    }

    // MARK: - Transcript

    @Test func transcriptShowsAReadOnlyThread() async {
        let first = Self.readOnly(["Reading"])
        let same = Self.readOnly(["Reading"])
        let grown = Self.readOnly(["Reading", "Done"])
        var answers: [SessionController?] = [first, same, nil, grown]
        var asked: [TaskOutput] = []
        let loader = TaskOutputLoader(output: Self.transcript, isRunning: { true }, loadTranscript: { output in
            asked.append(output)
            return answers.removeFirst()
        })
        await loader.refresh()
        #expect(loader.content == .transcript(first))
        await loader.refresh()
        #expect(loader.content == .transcript(first))
        await loader.refresh()
        #expect(loader.content == .transcript(first))
        await loader.refresh()
        #expect(loader.content == .transcript(grown))
        #expect(asked == Array(repeating: Self.transcript, count: 4))
        #expect(first.isReadOnly && !first.canSend && !first.model.hasEnded && first.model.lastError == nil)
        let agent = Self.task(Self.transcript, kind: .subagent)
        Self.host(TaskOutputSheet(task: agent, currentTask: { agent }, loadTranscript: { _ in first }, onClose: {}))
        Self.host(TaskOutputContentView(content: .transcript(grown)))
    }

    @Test func transcriptThatCannotBeReadSaysSo() async {
        let loader = TaskOutputLoader(output: Self.transcript, isRunning: { false }, loadTranscript: { _ in nil })
        await loader.run()
        #expect(loader.content == .unavailable)
    }

    @Test func transcriptLoadsOnceAndRefreshesOnRequest() async {
        var running = true
        var loads = 0
        let loader = TaskOutputLoader(output: Self.transcript, isRunning: { running }, loadTranscript: { _ in
            loads += 1
            return Self.readOnly(Array(repeating: "step", count: loads))
        }, logInterval: .milliseconds(5))
        await loader.run()
        #expect(loads == 1)
        #expect(loader.offersRefresh)
        await loader.refresh()
        #expect(loads == 2)
        #expect(loader.offersRefresh)
        running = false
        await loader.refresh()
        #expect(loads == 3)
        #expect(!loader.offersRefresh)
        guard case .transcript(let shown) = loader.content else {
            Issue.record("\(loader.content)")
            return
        }
        #expect(shown.model.items.count == 3)
    }

    @Test func transcriptReadsTheOutputTheRowHasNow() async throws {
        let computed = TaskOutput.transcript(URL(fileURLWithPath: "/p/-p/s1/subagents/agent-a1.jsonl"))
        let notified = TaskOutput.transcript(URL(fileURLWithPath: "/tmp/claude/-p/s1/tasks/a1.output"))
        let model = SessionModel(now: { Self.start })
        model.apply(.taskStarted(TaskSnapshot(id: "a1", kind: .subagent, description: "Explore", toolCallID: "t1",
                                              startedAt: Self.start)))
        model.apply(.taskProgress(TaskProgress(id: "a1", activity: "Reading", output: computed)))
        let opened = try #require(model.tasks.first)
        var asked: [TaskOutput] = []
        let loader = TaskOutputSheet.loader(task: opened, currentTask: { model.tasks.first { $0.id == "a1" } },
                                            loadTranscript: { output in
                                                asked.append(output)
                                                return Self.readOnly(["Reading"])
                                            })
        await loader.run()

        model.apply(.taskProgress(TaskProgress(id: "a1", activity: nil, output: notified)))
        model.apply(.taskFinished(id: "a1", status: .completed, outputFile: "/tmp/claude/-p/s1/tasks/a1.output",
                                  summary: nil))
        await loader.refresh()

        #expect(asked == [computed, notified])
    }

    @Test func conversationLoadsLikeATranscript() async {
        let conversation = TaskOutput.conversation("01a2b3c4-d5e6-7f80-9a1b-2c3d4e5f6a7b")
        var asked: [TaskOutput] = []
        let loader = TaskOutputLoader(output: conversation, isRunning: { true }, loadTranscript: { output in
            asked.append(output)
            return Self.readOnly(["Reading"])
        }, logInterval: .milliseconds(5))
        await loader.run()
        #expect(asked == [conversation])
        #expect(loader.offersRefresh)
        guard case .transcript = loader.content else {
            Issue.record("\(loader.content)")
            return
        }
    }

    @Test func finishedTranscriptOffersNoRefresh() async {
        let loader = TaskOutputLoader(output: Self.transcript, isRunning: { false }, loadTranscript: { _ in
            Self.readOnly(["Done"])
        })
        await loader.run()
        #expect(!loader.offersRefresh)
        let log = TaskOutputLoader(output: .log(URL(fileURLWithPath: "/nonexistent/task.output")),
                                   isRunning: { true }, loadTranscript: { _ in nil })
        await log.refresh()
        #expect(!log.offersRefresh)
    }

    // MARK: - Status

    @Test func statusLine() {
        let running = Self.task(.log(URL(fileURLWithPath: "/tmp/x")))
        #expect(TaskOutputSheet.statusLine(of: running, now: Self.start.addingTimeInterval(62)) == "Running · 1:02")
        let completed = Self.task(nil, status: .completed, endedAt: Self.start.addingTimeInterval(134))
        #expect(TaskOutputSheet.statusLine(of: completed, now: Self.start) == "Completed · 2:14")
        #expect(TaskOutputSheet.statusLine(of: Self.task(nil, status: .failed), now: Self.start) == "Failed")
        #expect(TaskOutputSheet.statusLine(of: Self.task(nil, status: .stopped), now: Self.start) == "Stopped")
        #expect(TaskOutputSheet.statusLine(of: nil, now: Self.start) == "Ended")
        var undated = running
        undated.startedAt = nil
        #expect(TaskOutputSheet.statusLine(of: undated, now: Self.start) == "Running")
    }

    @Test func statusLineFollowsTheLiveRow() throws {
        let model = SessionModel(now: { Self.start.addingTimeInterval(30) })
        model.apply(.taskStarted(TaskSnapshot(id: "t1", kind: .command, description: "swift test", toolCallID: "b1",
                                              startedAt: Self.start)))
        let opened = try #require(model.tasks.first)
        let sheet = TaskOutputSheet(task: opened, currentTask: { model.tasks.first { $0.id == "t1" } },
                                    loadTranscript: { _ in nil }, onClose: {})
        #expect(sheet.statusLine(now: Self.start.addingTimeInterval(10)) == "Running · 0:10")

        model.apply(.taskUpdated(id: "t1", status: .completed, endedAt: Self.start.addingTimeInterval(25)))
        #expect(sheet.statusLine(now: Self.start.addingTimeInterval(40)) == "Completed · 0:25")

        let gone = TaskOutputSheet(task: opened, currentTask: { nil }, loadTranscript: { _ in nil }, onClose: {})
        #expect(gone.statusLine(now: Self.start) == "Ended")
        let finished = Self.task(nil, status: .failed, endedAt: Self.start.addingTimeInterval(5))
        let removed = TaskOutputSheet(task: finished, currentTask: { nil }, loadTranscript: { _ in nil }, onClose: {})
        #expect(removed.statusLine(now: Self.start) == "Failed · 0:05")
    }
}
