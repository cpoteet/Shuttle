import AppKit
import Foundation
import ShuttleCore
import SwiftUI
import Testing
@testable import ClaudeEngine
@testable import ShuttleUI

@MainActor
@Suite(.serialized) struct TaskOutputPanelSmokeTests {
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

    private static func panel(_ task: TaskItem, transcript: SessionController? = nil) -> DetailPanel {
        let details = PanelDetails()
        details.show(.task(task))
        return DetailPanel(details: details, currentTask: { _ in task }, loadTranscript: { _ in transcript },
                           onClose: {})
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
        Self.host(Self.panel(running))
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
        Self.host(Self.panel(failed))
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
        Self.host(Self.panel(agent, transcript: first))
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
        let loader = TaskOutputPanel.loader(task: opened, currentTask: { model.tasks.first { $0.id == "a1" } },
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

    /// The output in a real window, driven by real wheel events.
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
            loader = TaskOutputPanel.loader(task: task, currentTask: currentTask,
                                            loadTranscript: { _ in transcript(count()) },
                                            logInterval: .milliseconds(20))
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 560), styleMask: [.titled],
                              backing: .buffered, defer: false)
            count = { [weak self] in
                self?.loads += 1
                return self?.loads ?? 0
            }
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: TaskOutputPanel(loader: loader) { _, _ in })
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
                WheelEvents.send(lines: lines, to: window)
                await settle(0.05)
            }
            await settle()
        }

        /// As if the reader's scroll reached the log without moving it.
        func readerScrolls(_ scroll: ReaderScroll) {
            func observer(in view: NSView) -> ReaderScrollView? {
                view as? ReaderScrollView ?? view.subviews.lazy.compactMap(observer(in:)).first
            }
            guard let observer = observer(in: window.contentView!) else {
                Issue.record("no reader scroll observer")
                return
            }
            observer.onScroll(scroll)
        }

        var scrollView: NSScrollView? { Self.scrollView(in: window.contentView!) }
        var offset: CGFloat { scrollView?.contentView.bounds.minY ?? .nan }

        var distanceFromBottom: CGFloat {
            guard let scrollView, let document = scrollView.documentView else { return .nan }
            return document.frame.height - scrollView.contentView.bounds.maxY
        }

        /// Waits for new output to be read and scrolled to; other suites' tests can hold up the main actor for long.
        func reachesTheEnd(past start: CGFloat) async -> Bool {
            for _ in 0..<150 {
                if offset > start, abs(distanceFromBottom) < 1 { return true }
                await settle(0.02)
            }
            return false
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
        #expect(await window.reachesTheEnd(past: 0))
        let first = window.offset
        for step in 1...3 {
            let end = window.offset
            try Self.append(Self.lines(step * 200..<(step + 1) * 200), to: url)
            #expect(await window.reachesTheEnd(past: end))
        }
        #expect(window.offset > first + 1_000)

        await window.wheel(lines: 3, times: 10)
        #expect(window.distanceFromBottom > 150)
        await window.wheel(lines: -10, times: 10)
        let end = window.offset
        try Self.append(Self.lines(800..<1_000), to: url)
        #expect(await window.reachesTheEnd(past: end))
    }

    /// Past the size the panel shows, new output pushes the oldest lines out from above the reader.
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

    // See docs/notes/implementation-notes.md#detail-panel
    @Test func aClickUpWhileTheLogGrowsStopsFollowing() async throws {
        var movedClicks = 0
        for delay in stride(from: 0.01, through: 0.03, by: 0.005) {
            let url = try Self.temporaryLog(Self.lines(0..<200))
            defer { try? FileManager.default.removeItem(at: url) }
            let window = Window(output: .log(url), kind: .command)
            defer { window.close() }
            await Self.settle()
            #expect(abs(window.distanceFromBottom) < 1)
            var clickMoved = false
            let token = NotificationCenter.default.addObserver(forName: NSScrollView.didLiveScrollNotification,
                                                               object: window.scrollView, queue: nil) { _ in
                MainActor.assumeIsolated { clickMoved = true }
            }
            defer { NotificationCenter.default.removeObserver(token) }
            try Self.append(Self.lines(200..<210), to: url)
            await Self.settle(delay)
            await window.wheel(lines: 1, times: 1)
            try Self.append(Self.lines(210..<220), to: url)
            await Self.settle()
            #expect(!clickMoved || window.distanceFromBottom > 1, "clicked \(delay) s after the log grew")
            if clickMoved { movedClicks += 1 }
        }
        #expect(movedClicks > 0)
    }

    /// Page Up has no wheel event, so only its movement says that the reader went up.
    @Test func pageUpInAGrowingLogStaysUp() async throws {
        for delay in stride(from: 0, through: 0.03, by: 0.01) {
            let url = try Self.temporaryLog(Self.lines(0..<200))
            defer { try? FileManager.default.removeItem(at: url) }
            let window = Window(output: .log(url), kind: .command)
            defer { window.close() }
            await Self.settle(0.2)
            try Self.append(Self.lines(200..<210), to: url)
            await Self.settle(0.2)
            #expect(abs(window.distanceFromBottom) < 1)
            try Self.append(Self.lines(210..<220), to: url)
            await Self.settle(delay)
            window.scrollView?.pageUp(nil)
            for step in 22..<27 {
                try Self.append(Self.lines(step * 10..<(step + 1) * 10), to: url)
                await Self.settle(0.05)
            }
            await Self.settle(0.2)
            #expect(window.distanceFromBottom > 500, "paged up \(delay) s after the log grew")
            #expect(window.loader.readerIsAway)
        }
    }

    /// SwiftUI may land the log's scroll to the end once more after the reader moved up.
    @Test func aSecondLandingAtTheEndLeavesTheLogsReaderAway() async throws {
        let url = try Self.temporaryLog(Self.lines(0..<200))
        defer { try? FileManager.default.removeItem(at: url) }
        let window = Window(output: .log(url), kind: .command)
        defer { window.close() }
        await Self.settle()
        window.readerScrolls(.wheel(up: true))
        window.readerScrolls(.moved(by: -10, distanceFromBottom: 10))
        window.readerScrolls(.moved(by: 0, distanceFromBottom: 0))
        window.readerScrolls(.ended)
        await Self.settle()
        #expect(window.loader.readerIsAway)
    }

    /// Otherwise a log longer than the panel shows would stand still with its end in view.
    @Test func aClickUpThatMovesNothingKeepsTheLogReading() async throws {
        let url = try Self.temporaryLog(Self.lines(0..<7_000))
        defer { try? FileManager.default.removeItem(at: url) }
        let window = Window(output: .log(url), kind: .command)
        defer { window.close() }
        await Self.settle(1)
        window.readerScrolls(.wheel(up: true))
        window.readerScrolls(.ended)
        try Self.append(Self.lines(7_000..<7_100), to: url)
        await Self.settle(1)
        #expect(!window.loader.readerIsAway)
        guard case .log(let shown) = window.loader.content else {
            Issue.record("\(window.loader.content)")
            return
        }
        #expect(shown.hasSuffix("file number 7099 of the package"))
        #expect(abs(window.distanceFromBottom) < 1)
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

    // MARK: - Detail panel

    /// The panel beside a thread as the window lays it out, driven by real events.
    @MainActor private final class PanelWindow {
        let model = SessionModel(now: { start })
        let details = PanelDetails()
        private(set) var loads = 0
        private(set) var closes = 0
        /// Each read of a task's output looks its row up, and so does the header while the task is on top.
        private(set) var lookups = 0
        private let window: NSWindow

        private struct Content: View {
            let details: PanelDetails
            let panel: DetailPanel

            var body: some View {
                SessionLayout(content: details.current == nil ? .none : .detail) {
                    Color.gray
                } composer: {
                    Color.gray.frame(height: 60)
                } panel: {
                    panel
                }
            }
        }

        init(output: TaskOutput, kind: TaskKind, width: CGFloat = 1_000,
             transcript: SessionController? = nil) {
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 560), styleMask: [.titled],
                              backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let model = model
            model.apply(.taskStarted(TaskSnapshot(id: "t1", kind: kind, description: "swift test", toolCallID: "b1",
                                                  startedAt: start)))
            model.apply(.taskProgress(TaskProgress(id: "t1", activity: nil, output: output)))
            let details = details
            let panel = DetailPanel(details: details,
                                    currentTask: { [weak self] id in
                                        self?.lookups += 1
                                        return model.tasks.first { $0.id == id }
                                    },
                                    loadTranscript: { [weak self] _ in
                                        self?.loads += 1
                                        return transcript
                                    }, onClose: { [weak self] in
                                        self?.closes += 1
                                        details.closeAll()
                                    })
            let host = NSHostingView(rootView: Content(details: details, panel: panel))
            host.sizingOptions = []
            window.contentView = host
            window.orderFront(nil)
        }

        func close() { window.orderOut(nil) }
        func showTask() { details.show(.task(model.tasks[0])) }
        func resize(width: CGFloat) { window.setContentSize(NSSize(width: width, height: 560)) }
        func texts() async throws -> [String] { try await AccessibilityText.read(in: window.contentView!) }

        /// The first scroll view is the lowest detail's.
        var scrollViews: [NSScrollView] { Self.scrollViews(in: window.contentView!) }

        func wheel(lines: Int32, times: Int) async {
            for _ in 0..<times {
                let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines,
                                    wheel2: 0, wheel3: 0)!
                scrollViews.first?.scrollWheel(with: NSEvent(cgEvent: event)!)
                await settle(0.05)
            }
            await settle()
        }

        /// Clicks the element VoiceOver calls `label`.
        func click(_ label: String) async throws {
            let element = try #require(try await AccessibilityText.frames(in: window.contentView!)
                .first { $0.text == label }, "\(label)")
            let point = window.convertPoint(fromScreen: NSPoint(x: element.frame.midX, y: element.frame.midY))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                    timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                    clickCount: 1, pressure: 1)!)
            }
            await settle()
        }

        private static func scrollViews(in view: NSView) -> [NSScrollView] {
            if let scroll = view as? NSScrollView { return [scroll] }
            return view.subviews.flatMap(scrollViews(in:))
        }
    }

    private static func file(_ line: String) -> PanelDetail {
        .file(FileChange(path: "/p/Sources/a.swift", isNewFile: true, hunks: [
            DiffHunk(oldStart: 0, oldLines: 0, newStart: 1, newLines: 1, lines: [DiffLine(kind: .added, text: line)]),
        ]), folder: URL(fileURLWithPath: "/p"))
    }

    @Test func theFileHeaderNamesTheFile() async throws {
        let window = PanelWindow(output: Self.transcript, kind: .subagent)
        defer { window.close() }
        window.details.show(Self.file("let one = 1"))
        await Self.settle()
        let texts = try await window.texts()
        for text in ["Back", "a.swift", "Sources/a.swift", "New file", "1 added, 0 removed", "Close details"] {
            #expect(texts.contains(text), "\(text) in \(texts)")
        }
        #expect(!texts.contains("Refresh"))
        try await window.click("Close details")
        #expect(window.closes == 1)
    }

    /// The same path changed in a later reply has other lines.
    @Test func theSameFileOpenedAgainShowsItsOwnChange() async throws {
        let window = PanelWindow(output: Self.transcript, kind: .subagent)
        defer { window.close() }
        window.details.show(Self.file("let one = 1"))
        await Self.settle()
        #expect(try await window.texts().contains { $0.contains("let one = 1") })
        window.details.show(Self.file("let two = 2"))
        await Self.settle()
        let texts = try await window.texts()
        #expect(texts.contains { $0.contains("let two = 2") })
        #expect(!texts.contains { $0.contains("let one = 1") })
    }

    @Test func backReturnsToTheSamePlaceInATranscript() async throws {
        let window = PanelWindow(output: Self.transcript, kind: .subagent, transcript: Self.longTranscript(0))
        defer { window.close() }
        window.showTask()
        await Self.settle(1)
        await window.wheel(lines: 3, times: 10)
        let transcript = try #require(window.scrollViews.first)
        let offset = transcript.contentView.bounds.minY
        #expect(offset > 0)
        let open = try await window.texts()
        #expect(open.contains("Refresh") && open.contains { $0.contains("Step 3") }, "\(open)")

        window.details.push(Self.file("let one = 1"))
        await Self.settle()
        let covered = try await window.texts()
        #expect(covered.contains("a.swift") && !covered.contains { $0.contains("Step 3") }, "\(covered)")
        #expect(!covered.contains("Refresh"))

        try await window.click("Back")
        #expect(window.details.stack.count == 1)
        #expect(window.scrollViews.first === transcript)
        #expect(transcript.contentView.bounds.minY == offset)
        #expect(window.loads == 1)
    }

    @Test func aResizeAcrossTheDockingWidthKeepsTheDetail() async throws {
        let window = PanelWindow(output: Self.transcript, kind: .subagent, transcript: Self.longTranscript(0))
        defer { window.close() }
        window.showTask()
        await Self.settle(1)
        let transcript = try #require(window.scrollViews.first)
        for width in [700.0, 1_000] {
            window.resize(width: width)
            await Self.settle()
            #expect(window.scrollViews.first === transcript)
        }
        #expect(window.loads == 1)
    }

    @Test func aChangedFileInATranscriptOpensOnTopOfIt() async throws {
        let edit = ToolCall(id: "e1", name: "Edit", kind: .edit, summary: "/p/a.swift", filePath: "/p/a.swift")
        let change = FileChange(path: "/p/a.swift", isNewFile: false, hunks: [
            DiffHunk(oldStart: 1, oldLines: 1, newStart: 1, newLines: 1, lines: [DiffLine(kind: .added, text: "x")]),
        ])
        let entries: [HistoryEntry] = [
            .event(.turnStarted(.agent)), .event(.toolCall(edit)),
            .event(.toolResult(ToolResult(toolCallID: "e1", isError: false, text: "ok", fileChange: change))),
            .event(.turnFinished(TurnUsage(inputTokens: 1, outputTokens: 1, cacheCreationTokens: 0, cacheReadTokens: 0,
                                           durationMs: 1_000, outcome: .completed))),
        ]
        let thread = SessionController.readOnly(engine: ClaudeEngine(projectsRoot: URL(fileURLWithPath: "/nonexistent"),
                                                                     tasksRoot: URL(fileURLWithPath: "/nonexistent")),
                                                folder: URL(fileURLWithPath: "/p"), entries: entries)
        let window = PanelWindow(output: Self.transcript, kind: .subagent, transcript: thread)
        defer { window.close() }
        window.showTask()
        await Self.settle(1)
        let row = try #require(try await window.texts().first { $0.contains("a.swift") && $0.contains("1 added") })
        try await window.click(row)
        #expect(window.details.stack.count == 2)
        #expect(window.details.current == .file(change, folder: URL(fileURLWithPath: "/p")))
    }

    @Test func aRunningLogUpdatesWhileItsDetailIsOpen() async throws {
        let url = try Self.temporaryLog("one\n")
        defer { try? FileManager.default.removeItem(at: url) }
        let window = PanelWindow(output: .log(url), kind: .command)
        defer { window.close() }
        window.showTask()
        await Self.settle()
        try Self.append("two\n", to: url)
        await Self.settle(1.4)
        #expect(try await window.texts().contains { $0.contains("two") })
    }

    enum Leaving: CaseIterable { case close, back, replace }

    @Test(arguments: Leaving.allCases) func aClosedDetailStopsReading(by leaving: Leaving) async throws {
        let url = try Self.temporaryLog("one\n")
        defer { try? FileManager.default.removeItem(at: url) }
        let window = PanelWindow(output: .log(url), kind: .command)
        defer { window.close() }
        window.details.show(Self.file("let one = 1"))
        window.details.push(.task(window.model.tasks[0]))
        await Self.settle()
        let opened = window.lookups
        for _ in 0..<150 where window.lookups < opened + 2 { await Self.settle(0.02) }
        #expect(window.lookups >= opened + 2)

        switch leaving {
        case .close: try await window.click("Close details")
        case .back: try await window.click("Back")
        case .replace: window.details.show(Self.file("let two = 2"))
        }
        await Self.settle()
        #expect(window.details.stack.count == (leaving == .close ? 0 : 1))
        let left = window.lookups
        await Self.settle(2.3)
        #expect(window.lookups == left)
    }

    // MARK: - Status

    @Test func statusLine() {
        let running = Self.task(.log(URL(fileURLWithPath: "/tmp/x")))
        #expect(TaskStatusLine.text(of: running, now: Self.start.addingTimeInterval(62)) == "Running · 1:02")
        let completed = Self.task(nil, status: .completed, endedAt: Self.start.addingTimeInterval(134))
        #expect(TaskStatusLine.text(of: completed, now: Self.start) == "Completed · 2:14")
        #expect(TaskStatusLine.text(of: Self.task(nil, status: .failed), now: Self.start) == "Failed")
        #expect(TaskStatusLine.text(of: Self.task(nil, status: .stopped), now: Self.start) == "Stopped")
        #expect(TaskStatusLine.text(of: nil, now: Self.start) == "Ended")
        var undated = running
        undated.startedAt = nil
        #expect(TaskStatusLine.text(of: undated, now: Self.start) == "Running")
    }

    private static let catalog = EngineCatalog(
        current: [ModelOption(id: "opus", displayName: "Opus 5.6", summary: nil, resolvedID: "claude-opus-5-6",
                              effortLevels: [], supportsFast: false, isRecommended: false)], more: [], commands: [])

    @Test func aSubagentsStatusLineNamesItsModel() {
        var agent = Self.task(Self.transcript, kind: .subagent, status: .completed)
        func text(_ task: TaskItem, transcript: String? = nil) -> String {
            TaskStatusLine(task: task, currentTask: { nil }, transcriptModel: { transcript })
                .text(now: Self.start, catalog: Self.catalog)
        }
        #expect(text(agent) == "Completed")
        #expect(text(agent, transcript: "claude-opus-5-6") == "Completed · Opus 5.6")
        agent.model = "claude-other-1"
        #expect(text(agent, transcript: "claude-opus-5-6") == "Completed · claude-other-1")
        var command = Self.task(nil, status: .completed)
        command.model = "claude-opus-5-6"
        #expect(text(command) == "Completed")
    }

    @Test func aSubagentsRowNamesItsModel() {
        var agent = Self.task(Self.transcript, kind: .subagent)
        #expect(TaskTitle.subagentLine(of: agent, catalog: Self.catalog) == "Subagent")
        #expect(TaskTitle.modelLine(of: agent, catalog: Self.catalog) == nil)
        agent.model = "claude-opus-5-6"
        agent.activity = "Reading a.swift"
        #expect(TaskTitle.subagentLine(of: agent, catalog: Self.catalog) == "Subagent · Opus 5.6 · Reading a.swift")
        #expect(TaskTitle.modelLine(of: agent, catalog: Self.catalog) == "Opus 5.6")
    }

    @Test func statusLineFollowsTheLiveRow() throws {
        let model = SessionModel(now: { Self.start.addingTimeInterval(30) })
        model.apply(.taskStarted(TaskSnapshot(id: "t1", kind: .command, description: "swift test", toolCallID: "b1",
                                              startedAt: Self.start)))
        let opened = try #require(model.tasks.first)
        let line = TaskStatusLine(task: opened, currentTask: { model.tasks.first { $0.id == "t1" } })
        #expect(line.text(now: Self.start.addingTimeInterval(10)) == "Running · 0:10")

        model.apply(.taskUpdated(id: "t1", status: .completed, endedAt: Self.start.addingTimeInterval(25)))
        #expect(line.text(now: Self.start.addingTimeInterval(40)) == "Completed · 0:25")

        let gone = TaskStatusLine(task: opened, currentTask: { nil })
        #expect(gone.text(now: Self.start) == "Ended")
        let finished = Self.task(nil, status: .failed, endedAt: Self.start.addingTimeInterval(5))
        let removed = TaskStatusLine(task: finished, currentTask: { nil })
        #expect(removed.text(now: Self.start) == "Failed · 0:05")
    }
}
