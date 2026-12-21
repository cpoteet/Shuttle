import AppKit
import Foundation
import ShuttleCore
import SwiftUI
import Testing
@testable import ClaudeEngine
@testable import ShuttleUI

@MainActor
@Suite(.serialized) struct TaskOutputSheetSmokeTests {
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

    // MARK: - Reading along

    /// The sheet in a real window, driven by real wheel events.
    @MainActor private final class Window {
        let model = SessionModel(now: { start })
        let loader: TaskOutputLoader
        private(set) var loads = 0
        private let window: NSWindow

        init(output: TaskOutput, kind: TaskKind, transcript: @escaping (Int) -> SessionController? = { _ in nil }) {
            let model = model
            model.apply(.taskStarted(TaskSnapshot(id: "t1", kind: kind, description: "swift test", toolCallID: "b1",
                                                  startedAt: start)))
            model.apply(.taskProgress(TaskProgress(id: "t1", activity: nil, output: output)))
            let task = model.tasks[0]
            let currentTask = { model.tasks.first { $0.id == "t1" } }
            var count: () -> Int = { 0 }
            loader = TaskOutputSheet.loader(task: task, currentTask: currentTask,
                                            loadTranscript: { _ in transcript(count()) },
                                            logInterval: .milliseconds(20))
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 560), styleMask: [.titled],
                              backing: .buffered, defer: false)
            count = { [weak self] in
                self?.loads += 1
                return self?.loads ?? 0
            }
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: TaskOutputSheet(task: task, currentTask: currentTask,
                                                                         loader: loader, onClose: {}))
            window.orderFront(nil)
        }

        func close() { window.orderOut(nil) }

        func finish() {
            model.apply(.taskUpdated(id: "t1", status: .completed, endedAt: start.addingTimeInterval(5)))
        }

        func report(_ output: TaskOutput) {
            model.apply(.taskProgress(TaskProgress(id: "t1", activity: nil, output: output)))
        }

        func wheel(lines: Int32, times: Int) async {
            for _ in 0..<times {
                let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines,
                                    wheel2: 0, wheel3: 0)!
                scrollView?.scrollWheel(with: NSEvent(cgEvent: event)!)
                await settle(0.05)
            }
            await settle()
        }

        var scrollView: NSScrollView? { Self.scrollView(in: window.contentView!) }
        var offset: CGFloat { scrollView?.contentView.bounds.minY ?? .nan }

        var distanceFromBottom: CGFloat {
            guard let scrollView, let document = scrollView.documentView else { return .nan }
            return document.frame.height - scrollView.contentView.bounds.maxY
        }

        var shownItemCount: Int? {
            if case .transcript(let shown) = loader.content { shown.model.items.count } else { nil }
        }

        private static func scrollView(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.lazy.compactMap(scrollView(in:)).first
        }
    }

    private static func settle(_ seconds: Double = 0.4) async {
        try? await Task.sleep(for: .milliseconds(Int(seconds * 1_000)))
    }

    private static func lines(_ range: Range<Int>) -> String {
        range.map { "Compiling file number \($0) of the package\n" }.joined()
    }

    private static func append(_ text: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    @Test func logFollowsAtTheEnd() async throws {
        let url = try Self.temporaryLog(Self.lines(0..<200))
        defer { try? FileManager.default.removeItem(at: url) }
        let window = Window(output: .log(url), kind: .command)
        defer { window.close() }
        await Self.settle()
        #expect(abs(window.distanceFromBottom) < 1)
        let first = window.offset
        for step in 1...3 {
            try Self.append(Self.lines(step * 200..<(step + 1) * 200), to: url)
            await Self.settle()
            #expect(abs(window.distanceFromBottom) < 1)
        }
        #expect(window.offset > first + 1_000)

        await window.wheel(lines: 3, times: 10)
        #expect(window.distanceFromBottom > 150)
        await window.wheel(lines: -10, times: 10)
        try Self.append(Self.lines(800..<1_000), to: url)
        await Self.settle()
        #expect(abs(window.distanceFromBottom) < 1)
    }

    /// Past the size the sheet shows, new output pushes the oldest lines out from above the reader.
    @Test(arguments: [200, 7_000])
    func logStaysWhenScrolledUp(lineCount: Int) async throws {
        let url = try Self.temporaryLog(Self.lines(0..<lineCount))
        defer { try? FileManager.default.removeItem(at: url) }
        let window = Window(output: .log(url), kind: .command)
        defer { window.close() }
        await Self.settle(1)
        await window.wheel(lines: 3, times: 10)
        let offset = window.offset
        #expect(window.distanceFromBottom > 150)
        guard case .log(let before) = window.loader.content else {
            Issue.record("\(window.loader.content)")
            return
        }
        try Self.append(Self.lines(lineCount..<lineCount + 100), to: url)
        await Self.settle(1)
        window.finish()
        await Self.settle()
        #expect(abs(window.offset - offset) < 1)
        guard case .log(let after) = window.loader.content else {
            Issue.record("\(window.loader.content)")
            return
        }
        #expect(after.hasPrefix(before))

        await window.wheel(lines: -200, times: 10)
        await Self.settle(1)
        #expect(abs(window.distanceFromBottom) < 1)
        guard case .log(let end) = window.loader.content else {
            Issue.record("\(window.loader.content)")
            return
        }
        #expect(end.hasSuffix("file number \(lineCount + 99) of the package"))
    }

    private static func longTranscript(_ load: Int) -> SessionController {
        readOnly((0..<(40 + load)).map { "Step \($0). " + String(repeating: "Some words that wrap. ", count: 12) })
    }

    private static let notified = TaskOutput.transcript(URL(fileURLWithPath: "/tmp/tasks/a1.output"))

    @Test func transcriptReloadsWhenItsOutputChanges() async {
        let window = Window(output: Self.transcript, kind: .subagent, transcript: Self.longTranscript)
        defer { window.close() }
        await Self.settle(1)
        #expect(window.loads == 1)
        #expect(window.shownItemCount == 41)
        #expect(abs(window.distanceFromBottom) < 1)
        window.model.apply(.taskProgress(TaskProgress(id: "t1", activity: "Reading", output: nil)))
        await Self.settle()
        #expect(window.loads == 1)
        window.report(Self.notified)
        await Self.settle(1)
        #expect(window.loads == 2)
        #expect(window.shownItemCount == 42)
        #expect(window.loader.offersRefresh)
        #expect(abs(window.distanceFromBottom) < 1)
    }

    @Test func transcriptReloadsOnceWhenTheTaskEnds() async {
        let window = Window(output: Self.transcript, kind: .subagent, transcript: Self.longTranscript)
        defer { window.close() }
        await Self.settle(1)
        #expect(window.loader.offersRefresh)
        window.finish()
        await Self.settle(1)
        #expect(window.loads == 2)
        #expect(window.shownItemCount == 42)
        #expect(!window.loader.offersRefresh)
    }

    /// After two quick reloads the thread is away from its end for a moment, until it lands there.
    @Test func aTaskEndWhileAReloadSettlesIsRead() async {
        let window = Window(output: Self.transcript, kind: .subagent) { Self.longTranscript($0 * 40) }
        defer { window.close() }
        await Self.settle(1)
        window.report(Self.notified)
        try? await Task.sleep(for: .milliseconds(20))
        window.report(.transcript(URL(fileURLWithPath: "/tmp/tasks/a2.output")))
        for _ in 0..<1_000 where !window.loader.readerIsAway {
            try? await Task.sleep(for: .milliseconds(1))
        }
        #expect(window.loader.readerIsAway)
        window.finish()
        await Self.settle(1.5)
        #expect(window.loads == 4)
        #expect(window.shownItemCount == 200)
        #expect(!window.loader.offersRefresh)
        #expect(abs(window.distanceFromBottom) < 1)
    }

    @Test func transcriptWaitsWhileTheReaderIsScrolledUp() async {
        let window = Window(output: Self.transcript, kind: .subagent, transcript: Self.longTranscript)
        defer { window.close() }
        await Self.settle(1)
        await window.wheel(lines: 3, times: 10)
        let offset = window.offset
        #expect(window.distanceFromBottom > 150)
        window.report(Self.notified)
        await Self.settle()
        window.finish()
        await Self.settle()
        #expect(window.loads == 1)
        #expect(window.offset == offset)
        #expect(window.loader.offersRefresh)
        await window.loader.refresh()
        await Self.settle(1)
        #expect(window.loads == 2)
        #expect(!window.loader.offersRefresh)
        #expect(abs(window.distanceFromBottom) < 1)
        #expect(!window.loader.readerIsAway)
    }

    @Test func aReloadThatFinishesAfterTheReaderScrolledUpIsDropped() async {
        var loader: TaskOutputLoader?
        var output = Self.transcript
        var loads = 0
        let made = TaskOutputLoader(currentOutput: { output }, isRunning: { true }, loadTranscript: { _ in
            loads += 1
            if loads == 2 { loader?.readerIsAway = true }
            return Self.readOnly(Array(repeating: "step", count: loads))
        })
        loader = made
        await made.run()
        output = Self.notified
        await made.run()
        #expect(loads == 2)
        guard case .transcript(let shown) = made.content else {
            Issue.record("\(made.content)")
            return
        }
        #expect(shown.model.items.count == 1)
        #expect(made.offersRefresh)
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
