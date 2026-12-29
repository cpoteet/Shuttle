import AppKit
import Carbon.HIToolbox
import ShuttleCore
import SwiftUI
import Testing
@testable import ClaudeEngine
@testable import ShuttleUI

/// Wheel and trackpad events over the middle of a window, sent the way the app gets them.
@MainActor enum WheelEvents {
    /// As `CGEventField.scrollWheelEventScrollPhase` counts them.
    enum FingerPhase: Int64 {
        case began = 1, changed = 2, ended = 4
    }

    static func send(lines: Int32, to window: NSWindow, at place: NSPoint? = nil) {
        send(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0)!,
             to: window, at: place)
    }

    static func send(points: Int32, phase: FingerPhase, to window: NSWindow) {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: points, wheel2: 0,
                            wheel3: 0)!
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.rawValue)
        send(event, to: window)
    }

    private typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void

    /// Private, since the public API makes no scroll event with a place in a window, which hit testing needs.
    private static let setWindowLocation: SetWindowLocation? = {
        let everyImage = UnsafeMutableRawPointer(bitPattern: -2)
        return dlsym(everyImage, "CGEventSetWindowLocation").map { unsafeBitCast($0, to: SetWindowLocation.self) }
    }()

    /// `place` is in the window's own coordinates; the middle by default.
    private static func send(_ event: CGEvent, to window: NSWindow, at place: NSPoint? = nil) {
        guard let setWindowLocation, let windowNumberField = CGEventField(rawValue: 51) else {
            Issue.record("this macOS has no way to give a scroll event its window")
            return
        }
        let place = place ?? NSPoint(x: window.frame.width / 2, y: window.frame.height / 2)
        event.setIntegerValueField(windowNumberField, value: Int64(window.windowNumber))
        setWindowLocation(event, CGPoint(x: place.x, y: window.frame.height - place.y))
        guard let event = NSEvent(cgEvent: event), event.window === window else {
            Issue.record("the scroll event has no window")
            return
        }
        NSApplication.shared.sendEvent(event)
    }
}

extension NSScrollView {
    // See docs/notes/implementation-notes.md#following-the-thread
    func readerMovesOutsideAPhase(by distance: CGFloat) {
        contentView.scroll(to: NSPoint(x: 0, y: contentView.bounds.minY + distance))
        reflectScrolledClipView(contentView)
        NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: self)
    }
}

/// The thread above a bottom area laid out as `MainWindow` lays out the composer, driven by real events.
@MainActor
@Suite(.serialized) struct ThreadFollowingTests {
    @MainActor @Observable final class BottomArea {
        var height: CGFloat = 60
        var card: ApprovalRequest?
    }

    @MainActor @Observable final class Panel {
        var content = PanelContent.none
        @ObservationIgnored var shownWidth: CGFloat = 0
    }

    private struct PanelHarness: View {
        let controller: SessionController
        let panel: Panel

        var body: some View {
            SessionLayout(content: panel.content) {
                ThreadView(controller: controller, density: .full)
            } composer: {
                Color.gray.frame(height: 60)
            } panel: {
                Color.blue
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { panel.shownWidth = $0 }
                    .onDisappear { panel.shownWidth = 0 }
            }
        }
    }

    private struct Harness: View {
        let controller: SessionController
        let bottom: BottomArea

        var body: some View {
            VStack(spacing: 0) {
                ThreadView(controller: controller, density: .summary)
                    .frame(minHeight: 120)
                VStack(spacing: 0) {
                    if let card = bottom.card {
                        ApprovalView(request: card, agentName: "Claude", keys: ApprovalKeyRouter(settleTime: .zero)) { _ in }
                            .padding(.bottom, 10)
                    }
                    ApprovalStage(request: controller.model.pendingApprovals.first) { request in
                        ApprovalView(request: request, agentName: "Agent") { _ in }.padding(.bottom, 10)
                    }
                    Color.gray.frame(height: bottom.height)
                }
                .layoutPriority(1)
            }
            .environment(\._accessibilityReduceMotion, false)
        }
    }

    /// Can drop a scroll event after the app's event monitors saw it.
    final class Window: NSWindow {
        var dropsScrolls = false

        override func sendEvent(_ event: NSEvent) {
            if dropsScrolls, event.type == .scrollWheel { return }
            super.sendEvent(event)
        }
    }

    @MainActor final class Thread {
        let controller: SessionController
        let bottom: BottomArea
        let panel = Panel()
        let window: Window
        private var text = "Start. "

        init(turns: Int, withWork: Bool = false, lastTurn: [EngineEvent] = [], windowHeight: CGFloat = 700,
             besideAPanelIn width: CGFloat? = nil) {
            bottom = BottomArea()
            controller = SessionController(engine: ClaudeEngine(projectsRoot: URL(fileURLWithPath: "/nonexistent"),
                                                                tasksRoot: URL(fileURLWithPath: "/nonexistent")),
                                           request: SessionRequest(folder: URL(fileURLWithPath: "/tmp/p4")))
            let model = controller.model
            model.apply(.sessionStarted(id: "s", model: nil))
            let paragraph = String(repeating: "Some words in a reply that wraps. ", count: 12)
            for index in 0..<turns {
                Self.userTurn(model, text: "Question \(index)")
                if withWork {
                    model.apply(.toolCall(ToolCall(id: "t\(index)", name: "Bash", kind: .command, summary: "ls")))
                    model.apply(.toolResult(ToolResult(toolCallID: "t\(index)", isError: false, text: "a\nb")))
                }
                model.apply(.assistantText(messageID: "m\(index)#0", text: paragraph))
                model.apply(.turnFinished(Self.usage))
            }
            if !lastTurn.isEmpty {
                Self.userTurn(model, text: "Run it")
                lastTurn.forEach(model.apply)
                model.apply(.turnFinished(Self.usage))
            }
            window = Window(contentRect: NSRect(x: 0, y: 0, width: width ?? 800, height: windowHeight),
                            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = width == nil
                ? NSHostingView(rootView: AnyView(Harness(controller: controller, bottom: bottom)))
                : NSHostingView(rootView: AnyView(PanelHarness(controller: controller, panel: panel)))
            host.sizingOptions = []
            window.contentView = host
            window.orderFront(nil)
        }

        static let usage = TurnUsage(inputTokens: 1, outputTokens: 1, cacheCreationTokens: 0, cacheReadTokens: 0,
                                     durationMs: 1_000, outcome: .completed)

        static func userTurn(_ model: SessionModel, text: String) {
            let id = UUID()
            model.recordUserMessage(UserMessage(id: id, text: text))
            model.apply(.turnStarted(.user))
            model.apply(.userMessage(id: id, delivery: .started))
        }

        func startStreaming() {
            Self.userTurn(controller.model, text: "Stream")
        }

        /// A turn the agent starts on its own, so no message is sent.
        func startAgentTurn() {
            controller.model.apply(.turnStarted(.agent))
        }

        func stream(_ count: Int = 1, pause: Double = 0.06) async {
            for _ in 0..<count {
                text += "More streamed words here that wrap the line. "
                controller.model.apply(.assistantText(messageID: "live#0", text: text))
                await settle(pause)
            }
        }

        /// Streams two lines, as one may be on its way already, then long enough for a scroll to the end to land.
        func streamTwoLines() async {
            let height = scrollView.documentView!.frame.height + 40
            for _ in 0..<40 where scrollView.documentView!.frame.height < height { await stream() }
            #expect(scrollView.documentView!.frame.height >= height)
            await stream(2)
        }

        private(set) lazy var scrollView: NSScrollView = Self.scrollViews(in: window.contentView!)[0]

        /// Every scroll view but the thread's, such as an approval card's.
        var otherScrollViews: [NSScrollView] {
            Self.scrollViews(in: window.contentView!).filter { $0 !== scrollView }
        }

        fileprivate static func views<V: NSView>(_ type: V.Type, in view: NSView) -> [V] {
            (view as? V).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
        }

        fileprivate static func scrollViews(in view: NSView) -> [NSScrollView] {
            if let scroll = view as? NSScrollView { return [scroll] }
            return view.subviews.flatMap(scrollViews(in:))
        }

        var offset: CGFloat { scrollView.contentView.bounds.minY }

        var distanceFromBottom: CGFloat {
            scrollView.documentView!.frame.height - scrollView.contentView.bounds.maxY
        }

        func addStep(_ index: Int) {
            controller.model.apply(.toolCall(ToolCall(id: "w\(index)", name: "Bash", kind: .command,
                                                      summary: "ls \(index)")))
        }

        private func pillThreads() throws -> NSView {
            try #require(Self.views(WeaveLayerView.self, in: window.contentView!).first)
        }

        /// Where to click the running row's label, in the window's coordinates.
        func pillLabel() throws -> NSPoint {
            let threads = try pillThreads()
            return threads.convert(NSPoint(x: threads.bounds.midX, y: threads.bounds.midY), to: nil)
        }

        /// From the top of what shows of the thread, below the toolbar.
        func pillLabelFromTheTop() throws -> CGFloat {
            let threads = try pillThreads()
            let y = threads.convert(NSPoint(x: 0, y: threads.bounds.midY), to: scrollView.documentView!).y
            return y - offset - scrollView.contentInsets.top
        }

        /// Waits for the scroll that follows a layout; other suites' tests can hold up the main actor for long.
        func reachesTheEnd(viewportHeight: CGFloat? = nil) async -> Bool {
            await settle()
            for _ in 0..<150 {
                let isLaidOut = viewportHeight.map { abs(scrollView.frame.height - $0) < 1 } ?? true
                if isLaidOut, distanceFromBottom < 1 { return true }
                await settle(0.02)
            }
            return false
        }

        func wheel(lines: Int32, at place: NSPoint? = nil) {
            WheelEvents.send(lines: lines, to: window, at: place)
        }

        /// Turns the wheel down until the end is in view, since a click may be dropped.
        func wheelsToTheEnd() async -> Bool {
            for _ in 0..<20 {
                let isAtTheEnd = distanceFromBottom < 1
                wheel(lines: -30)
                if isAtTheEnd { return await reachesTheEnd() }
                await settle(0.15)
            }
            return false
        }

        /// Clicks up the thread's left column from the bottom area until a row grows; returns where.
        func clickTheFirstRowThatExpands(above bottomArea: CGFloat) async -> NSPoint? {
            let height = scrollView.documentView!.frame.height
            for y in stride(from: bottomArea + 60, through: bottomArea + 300, by: 6) {
                let point = NSPoint(x: 90, y: y)
                click(at: point)
                await settle(0.4)
                if scrollView.documentView!.frame.height > height + 10 { return point }
            }
            return nil
        }

        func click(at point: NSPoint) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                               clickCount: 1, pressure: 1)!
                window.sendEvent(event)
            }
        }

        func close() {
            window.orderOut(nil)
        }
    }

    private static func settle(_ seconds: Double = 0.3) async {
        try? await Task.sleep(for: .milliseconds(Int(seconds * 1_000)))
    }

    /// Long replies above short ones, so an average of the rows in view says little about the others.
    @Test func scrollingUpNeverChangesTheThreadsHeight() async throws {
        let thread = Thread(turns: 0)
        defer { thread.close() }
        let model = thread.controller.model
        for index in 0..<24 {
            Thread.userTurn(model, text: "Question \(index)")
            let paragraph = String(repeating: "Some words in a reply that wraps. ", count: 12)
            let text = Array(repeating: paragraph, count: index < 12 ? 8 : 1).joined(separator: "\n\n")
            model.apply(.assistantText(messageID: "m\(index)#0", text: text))
            model.apply(.turnFinished(Thread.usage))
        }
        #expect(await thread.reachesTheEnd())
        let document = try #require(thread.scrollView.documentView)
        let height = document.frame.height
        #expect(height > 5_000)
        // AppKit may hold a click until the next one, so a click that moves nothing isn't the top.
        for _ in 0..<80 where thread.offset > 1 {
            thread.wheel(lines: 40)
            await Self.settle(0.12)
            #expect(abs(document.frame.height - height) < 1)
        }
        #expect(thread.offset < 400)
    }

    @Test func slowUpwardScrollDuringAReplyIsNotPulledBack() async {
        let thread = Thread(turns: 12)
        defer { thread.close() }
        thread.startStreaming()
        await thread.stream(3)
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
        for _ in 0..<5 {
            thread.wheel(lines: 1)
            await thread.stream(5)
            #expect(thread.distanceFromBottom > 1)
        }
    }

    @Test func aMovementUpOutsideAPhaseStopsFollowing() async {
        let thread = Thread(turns: 12)
        defer { thread.close() }
        thread.startStreaming()
        await thread.stream(3)
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
        thread.scrollView.readerMovesOutsideAPhase(by: -10)
        await thread.streamTwoLines()
        #expect(thread.distanceFromBottom > 1)
    }

    /// Shuttle's own scroll to the end can land between a wheel click and the movement it makes.
    @Test func aClickUpJustBeforeShuttleScrollsStopsFollowing() async {
        let thread = Thread(turns: 12)
        defer { thread.close() }
        thread.startStreaming()
        await thread.stream(3)
        for delay in stride(from: 0.032, through: 0.053, by: 0.004) {
            #expect(await thread.wheelsToTheEnd(), "\(thread.distanceFromBottom) pt away")
            await thread.stream(1, pause: delay)
            thread.wheel(lines: 1)
            await thread.streamTwoLines()
            #expect(thread.distanceFromBottom > 1, "clicked \(delay) s after a piece")
        }
    }

    /// SwiftUI's scroll view may drop a click when the main thread is held up; here the click never reaches it.
    @Test func aClickUpThatMovesNothingStopsFollowing() async {
        let thread = Thread(turns: 12)
        defer { thread.close() }
        thread.startStreaming()
        await thread.stream(3)
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
        let offset = thread.offset
        thread.window.dropsScrolls = true
        thread.wheel(lines: 1)
        thread.window.dropsScrolls = false
        await thread.streamTwoLines()
        #expect(thread.offset == offset)
        #expect(thread.distanceFromBottom > 1)
    }

    /// The pointer over text, over the margin beside it, and over a code block that scrolls sideways.
    @Test func aClickUpCountsWhereverThePointerIs() async throws {
        let long = String(repeating: "let words = a line that is wider than the thread; ", count: 6)
        let code = "```swift\n" + Array(repeating: long, count: 40).joined(separator: "\n") + "\n```"
        let thread = Thread(turns: 12, lastTurn: [.assistantText(messageID: "code#0", text: code)])
        defer { thread.close() }
        await Self.settle()
        let block = try #require(Thread.scrollViews(in: thread.scrollView.documentView!).first)
        #expect(block.convert(block.bounds, to: nil).contains(NSPoint(x: 400, y: 350)))
        for x: CGFloat in [400, 20, 780] {
            #expect(await thread.wheelsToTheEnd(), "\(thread.distanceFromBottom) pt away")
            var scrolls: [ReaderScroll] = []
            let observer = try #require(Thread.views(ReaderScrollView.self, in: thread.window.contentView!).first)
            let onScroll = observer.onScroll
            observer.onScroll = { scrolls.append($0); onScroll($0) }
            thread.wheel(lines: 1, at: NSPoint(x: x, y: 350))
            observer.onScroll = onScroll
            #expect(scrolls.first == .wheel(up: true), "at \(x)")
            await Self.settle()
        }
    }

    private struct LateThread: View {
        let controller: SessionController
        let shown: BottomArea

        var body: some View {
            if shown.height > 0 { ThreadView(controller: controller, density: .full) } else { Color.clear }
        }
    }

    /// As when the reader opens a session in a window that is already on screen.
    @Test func aThreadShownLaterStopsFollowingToo() async throws {
        let thread = Thread(turns: 12)
        defer { thread.close() }
        let shown = BottomArea()
        shown.height = 0
        let host = NSHostingView(rootView: LateThread(controller: thread.controller, shown: shown))
        host.sizingOptions = []
        thread.window.contentView = host
        await Self.settle()
        for _ in 0..<2 {
            shown.height = 1
            await Self.settle()
            let scrollView = try #require(Thread.scrollViews(in: host).first)
            var distance: CGFloat { scrollView.documentView!.frame.height - scrollView.contentView.bounds.maxY }
            #expect(distance < 1)
            thread.wheel(lines: 1)
            await Self.settle()
            thread.startAgentTurn()
            await thread.stream(5)
            #expect(distance > 1)
            shown.height = 0
            await Self.settle()
        }
    }

    @Test func restingTwoFingersKeepsFollowing() async {
        let thread = Thread(turns: 12)
        defer { thread.close() }
        thread.startStreaming()
        await thread.stream(3)
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
        for (points, phase) in [(0, WheelEvents.FingerPhase.began), (0, .changed), (1, .changed), (0, .ended)] {
            WheelEvents.send(points: Int32(points), phase: phase, to: thread.window)
            await Self.settle(0.02)
        }
        await thread.stream(5)
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
    }

    /// Each second's redraw of the elapsed time must not make the lazy stack estimate its rows again.
    @Test func theElapsedTimeNeverMovesTheThread() async {
        let thread = Thread(turns: 12)
        defer { thread.close() }
        thread.startStreaming()
        await thread.stream(2)
        for _ in 0..<10 {
            thread.wheel(lines: 3)
            await Self.settle(0.05)
        }
        let height = thread.scrollView.documentView!.frame.height
        let offset = thread.offset
        for _ in 0..<5 {
            await Self.settle(0.5)
            #expect(thread.scrollView.documentView!.frame.height == height)
            #expect(thread.offset == offset)
        }
    }

    @Test func sendingWhileScrolledUpScrollsToTheEnd() async {
        let thread = Thread(turns: 12)
        defer { thread.close() }
        await Self.settle()
        for _ in 0..<15 {
            thread.wheel(lines: 3)
            await Self.settle(0.05)
        }
        await Self.settle()
        #expect(thread.distanceFromBottom > 300)
        thread.startStreaming()
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
        await thread.stream(3)
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
    }

    @Test(arguments: [12, 1])
    func bottomAreaHeightChangesKeepFollowing(turns: Int) async {
        let thread = Thread(turns: turns)
        defer { thread.close() }
        thread.startStreaming()
        await thread.stream(2)
        for _ in 0..<10 {
            thread.wheel(lines: 3)
            await Self.settle(0.05)
        }
        for _ in 0..<8 {
            thread.wheel(lines: -3)
            await Self.settle(0.05)
        }
        await thread.stream(2)
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
        for height: CGFloat in [300, 60, 400, 60] {
            thread.bottom.height = height
            #expect(await thread.reachesTheEnd(viewportHeight: 700 - height), "\(thread.distanceFromBottom) pt away")
            await thread.stream(3)
            #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
        }
        withAnimation(.easeInOut(duration: 0.25)) { thread.bottom.height = 320 }
        await thread.stream(4)
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
    }

    private static let lastTurnWithWork: [EngineEvent] = [
        .toolCall(ToolCall(id: "b1", name: "Bash", kind: .command, summary: "ls -la")),
        .toolResult(ToolResult(toolCallID: "b1", isError: false, text: "a\nb\nc")),
        .toolCall(ToolCall(id: "b2", name: "Bash", kind: .command, summary: "pwd")),
        .toolResult(ToolResult(toolCallID: "b2", isError: false, text: "/tmp")),
        .assistantText(messageID: "last#0", text: "Done."),
    ]

    @Test func expandingAWorkRowNearTheEndKeepsItInPlace() async throws {
        let thread = Thread(turns: 12, lastTurn: Self.lastTurnWithWork)
        defer { thread.close() }
        await Self.settle()
        #expect(thread.scrollView.contentInsets.top > 0)
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
        let offset = thread.offset
        _ = try #require(await thread.clickTheFirstRowThatExpands(above: 60))
        await Self.settle(0.8)
        #expect(thread.distanceFromBottom > 1)
        #expect(abs(thread.offset - offset) < 1)
        thread.bottom.height = 120
        thread.startAgentTurn()
        await thread.stream(3)
        await Self.settle()
        #expect(abs(thread.offset - offset) < 1)
    }

    @Test func doubleClickingAWorkRowAtTheEndKeepsFollowing() async throws {
        let thread = Thread(turns: 12, lastTurn: Self.lastTurnWithWork)
        defer { thread.close() }
        await Self.settle()
        let point = try #require(await thread.clickTheFirstRowThatExpands(above: 60))
        thread.click(at: point)
        await Self.settle(0.8)
        thread.click(at: point)
        await Self.settle(0.05)
        thread.click(at: point)
        await Self.settle(0.8)
        thread.startAgentTurn()
        await thread.stream(3)
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
    }

    @Test func collapsingAtTheEndAfterAnExpandFollowsAgain() async throws {
        let thread = Thread(turns: 12, lastTurn: Self.lastTurnWithWork)
        defer { thread.close() }
        await Self.settle()
        let point = try #require(await thread.clickTheFirstRowThatExpands(above: 60))
        await Self.settle(0.8)
        #expect(thread.distanceFromBottom > 1)
        thread.click(at: point)
        await Self.settle(0.8)
        thread.startAgentTurn()
        await thread.stream(3)
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
    }

    private static func threadWithAPill(steps: Int) async -> Thread {
        let thread = Thread(turns: 12)
        thread.startAgentTurn()
        for index in 0..<steps { thread.addStep(index) }
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
        return thread
    }

    /// Its steps open below its label, out of the window if the thread stood still.
    @Test func openingTheWorkingPillShowsItsStepsAndKeepsFollowing() async throws {
        let thread = await Self.threadWithAPill(steps: 6)
        defer { thread.close() }
        let height = thread.scrollView.documentView!.frame.height
        let before = thread.offset
        let label = try thread.pillLabel()
        thread.click(at: label)
        var seen: [CGFloat] = []
        for _ in 0..<40 {
            await Self.settle(0.01)
            seen.append(thread.offset)
        }
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
        #expect(thread.offset > before + 100)
        #expect(seen.contains { $0 > before + 5 && $0 < thread.offset - 5 }, "it moves with the steps: \(seen)")
        let opened = try thread.pillLabel()
        #expect(abs(opened.y - label.y - (thread.offset - before)) < 2, "the label goes up with the thread")
        for index in 6..<9 {
            thread.addStep(index)
            #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
        }
        thread.click(at: try thread.pillLabel())
        await Self.settle(0.8)
        #expect(abs(thread.scrollView.documentView!.frame.height - height) < 1, "its label closes it")
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
    }

    /// Its steps fit the window when it opens, and outgrow it later.
    @Test func anOpenWorkingPillThatOutgrowsTheWindowKeepsFollowing() async throws {
        let thread = Thread(turns: 0)
        defer { thread.close() }
        Thread.userTurn(thread.controller.model, text: "Run them")
        for index in 0..<3 { thread.addStep(index) }
        await Self.settle()
        thread.click(at: try thread.pillLabel())
        await Self.settle(0.8)
        for index in 3..<16 {
            thread.addStep(index)
            #expect(await thread.reachesTheEnd(), "step \(index): \(thread.distanceFromBottom) pt away")
        }
        #expect(thread.offset > 100)
    }

    /// The steps read from the first one down, so the label stops at the top of the window.
    @Test func openingALongWorkingPillKeepsItsLabelInView() async throws {
        let thread = await Self.threadWithAPill(steps: 40)
        defer { thread.close() }
        thread.click(at: try thread.pillLabel())
        await Self.settle(0.8)
        #expect(thread.distanceFromBottom > 300, "\(thread.distanceFromBottom)")
        let fromTheTop = try thread.pillLabelFromTheTop()
        #expect(fromTheTop > 15 && fromTheTop < 60, "\(fromTheTop)")
        let offset = thread.offset
        for index in 40..<43 {
            thread.addStep(index)
            await Self.settle()
        }
        #expect(abs(thread.offset - offset) < 1, "a new step below doesn't move the reader")
    }

    /// Whatever comes while a long pill opens, its label stays in view.
    @Test(arguments: [true, false]) func aLongPillKeepsItsLabelWhenItsOpeningIsInterrupted(byAWheel: Bool) async throws {
        let thread = await Self.threadWithAPill(steps: 40)
        defer { thread.close() }
        thread.click(at: try thread.pillLabel())
        await Self.settle(0.12)
        if byAWheel {
            thread.wheel(lines: -1)
        } else {
            thread.controller.model.apply(.approvalRequested(Self.push))
        }
        await Self.settle(1)
        let fromTheTop = try thread.pillLabelFromTheTop()
        #expect(fromTheTop > -20, "\(fromTheTop)")
    }

    /// In a thread too long to move with a message.
    @Test func aMessageSentWhileAPillOpensIsShown() async throws {
        let thread = Thread(turns: ThreadStackChoice.longestToRide / 2 + 1)
        defer { thread.close() }
        thread.startAgentTurn()
        for index in 0..<40 { thread.addStep(index) }
        #expect(await thread.reachesTheEnd())
        thread.click(at: try thread.pillLabel())
        await Self.settle(0.12)
        thread.startStreaming()
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
    }

    @Test func openingTheWorkingPillWhileScrolledUpShowsItsSteps() async throws {
        let thread = await Self.threadWithAPill(steps: 6)
        defer { thread.close() }
        thread.wheel(lines: 1)
        await Self.settle()
        let away = thread.distanceFromBottom
        #expect(away > 5 && away < 60, "\(away)")
        let height = thread.scrollView.documentView!.frame.height
        thread.click(at: try thread.pillLabel())
        await Self.settle(0.8)
        #expect(thread.scrollView.documentView!.frame.height > height + 100)
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
        #expect(try thread.pillLabelFromTheTop() > 0)
    }

    @Test func expandingARowWhileScrolledUpKeepsItsPlace() async throws {
        let thread = Thread(turns: 12, withWork: true)
        defer { thread.close() }
        await Self.settle()
        for _ in 0..<10 {
            thread.wheel(lines: 3)
            await Self.settle(0.05)
        }
        await Self.settle()
        let offset = thread.offset
        _ = try #require(await thread.clickTheFirstRowThatExpands(above: 60))
        await Self.settle(0.8)
        #expect(abs(thread.offset - offset) < 1)
        thread.startAgentTurn()
        await thread.stream(3)
        await Self.settle()
        #expect(abs(thread.offset - offset) < 1)
    }

    @Test func aWheelDownAtTheEndFollowsAgain() async {
        let thread = Thread(turns: 12)
        defer { thread.close() }
        await Self.settle()
        thread.wheel(lines: 1)
        await Self.settle()
        thread.bottom.height = 40
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
        thread.wheel(lines: -1)
        await Self.settle()
        thread.startAgentTurn()
        await thread.stream(3)
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
    }

    @Test func aLongPlanCardGetsItsHeightAndTheThreadKeepsFollowing() async throws {
        let thread = Thread(turns: 12, windowHeight: 820)
        defer { thread.close() }
        thread.startStreaming()
        await thread.stream(2)
        await Self.settle()
        _ = thread.scrollView
        let plan = (1...40).map { "\($0). A step of the plan that says what changes." }.joined(separator: "\n")
        thread.bottom.card = ApprovalRequest(id: "p", toolCallID: nil,
                                             kind: .plan(text: plan, approvals: ApprovalTestData.plan(offersAuto: true)))
        await Self.settle(0.5)
        let block = try #require(thread.otherScrollViews.max { $0.frame.height < $1.frame.height })
        #expect(block.frame.height > 359)
        #expect(thread.scrollView.frame.height >= 120)
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
        await thread.stream(3)
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
    }

    // MARK: - Beside the panel

    /// Shows the panel and waits until it and the thread have their widths.
    private static let push = ApprovalRequest(
        id: "r", toolCallID: nil,
        kind: .tool(name: "Bash", summary: "git push", detail: nil, sessionRule: nil, switchMode: nil))

    @Test func aRisingCardKeepsTheEndInView() async {
        let thread = Thread(turns: 12)
        defer { thread.close() }
        thread.startStreaming()
        await thread.stream(3)
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
        let before = thread.offset
        thread.controller.model.apply(.approvalRequested(Self.push))
        var seen: [CGFloat] = []
        for _ in 0..<40 {
            await Self.settle(0.01)
            seen.append(thread.offset)
        }
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
        #expect(thread.offset > before + 100)
        #expect(seen.contains { $0 > before + 5 && $0 < thread.offset - 5 }, "it moves with the card: \(seen)")
        await thread.stream(3)
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
        thread.controller.model.apply(.approvalWithdrawn(id: "r"))
        #expect(await thread.reachesTheEnd(viewportHeight: 640), "\(thread.distanceFromBottom) pt away")
    }

    @Test func aReaderWhoScrollsStopsTheMoveToTheEnd() async {
        let thread = Thread(turns: 12)
        defer { thread.close() }
        thread.startStreaming()
        await thread.stream(3)
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
        thread.controller.model.apply(.approvalRequested(Self.push))
        await Self.settle(0.05)
        thread.wheel(lines: 3)
        await Self.settle(0.15)
        thread.wheel(lines: 3)
        await Self.settle(0.8)
        #expect(thread.distanceFromBottom > 10)
    }

    /// A reader faster than the ride isn't pulled back up.
    @Test func aRideNeverMovesAReaderBackUp() async {
        let thread = Thread(turns: 12)
        defer { thread.close() }
        thread.startStreaming()
        await thread.stream(3)
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
        thread.controller.model.apply(.approvalRequested(Self.push))
        await Self.settle(0.04)
        thread.scrollView.readerMovesOutsideAPhase(by: thread.distanceFromBottom)
        var last = thread.offset
        for _ in 0..<30 {
            await Self.settle(0.01)
            #expect(thread.offset >= last - 1, "\(thread.offset) after \(last)")
            last = thread.offset
        }
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
    }

    /// In a long thread every step of a scroll costs; there only the message flies.
    @Test(arguments: [(6, true), (40, false)]) func onlyAShortThreadRidesWithASend(turns: Int, rides: Bool) async {
        let thread = Thread(turns: turns, withWork: true)
        defer { thread.close() }
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
        let before = thread.offset
        Thread.userTurn(thread.controller.model, text: String(repeating: "A message of some length. ", count: 12))
        var seen: [CGFloat] = []
        for _ in 0..<45 {
            await Self.settle(0.01)
            seen.append(thread.offset)
        }
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
        let isBetween = seen.contains { $0 > before + 5 && $0 < thread.offset - 5 }
        #expect(isBetween == rides, "\(before) to \(thread.offset): \(seen)")
    }

    @Test(arguments: [true, false]) func aKeyStopsTheMoveToTheEndOnlyWhenItScrolls(scrolls: Bool) async throws {
        let thread = Thread(turns: 12)
        defer { thread.close() }
        thread.startStreaming()
        await thread.stream(3)
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
        thread.controller.model.apply(.approvalRequested(Self.push))
        await Self.settle(0.05)
        try Self.press(kVK_PageUp, in: thread.window)
        if scrolls { thread.scrollView.pageUp(nil) }
        await Self.settle(0.8)
        #expect((thread.distanceFromBottom > 100) == scrolls, "\(thread.distanceFromBottom) pt away")
        #expect(scrolls || thread.distanceFromBottom < 1, "\(thread.distanceFromBottom) pt away")
    }

    @Test func aRisingCardLeavesAReaderAlone() async {
        let thread = Thread(turns: 12)
        defer { thread.close() }
        thread.startStreaming()
        await thread.stream(3)
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
        for _ in 0..<10 {
            thread.wheel(lines: 3)
            await Self.settle(0.05)
        }
        await Self.settle()
        let offset = thread.offset
        #expect(thread.distanceFromBottom > 100)
        thread.controller.model.apply(.approvalRequested(Self.push))
        await Self.settle(0.8)
        #expect(abs(thread.offset - offset) < 1)
        thread.controller.model.apply(.approvalWithdrawn(id: "r"))
        await Self.settle(0.8)
        #expect(abs(thread.offset - offset) < 1)
    }

    private static func show(_ content: PanelContent, panelWidth: CGFloat, threadWidth: CGFloat,
                             in thread: Thread) async {
        thread.panel.content = content
        for _ in 0..<100 where thread.panel.shownWidth != panelWidth || thread.scrollView.frame.width != threadWidth {
            await settle(0.02)
        }
        #expect(thread.panel.shownWidth == panelWidth)
        #expect(thread.scrollView.frame.width == threadWidth)
    }

    @Test func aPanelOverTheThreadNeverMovesIt() async {
        let thread = Thread(turns: 30, besideAPanelIn: 644)
        defer { thread.close() }
        await Self.settle()
        for _ in 0..<12 {
            thread.wheel(lines: 10)
            await Self.settle(0.05)
        }
        await Self.settle()
        let offset = thread.offset
        #expect(thread.distanceFromBottom > 500)
        for (content, width) in [(PanelContent.detail, 420.0), (.activity, 312), (.none, 0)] {
            await Self.show(content, panelWidth: width, threadWidth: 644, in: thread)
            await Self.settle()
            #expect(thread.offset == offset)
        }
    }

    @Test func aDockedPanelKeepsTheEndInView() async {
        let thread = Thread(turns: 30, besideAPanelIn: 1244)
        defer { thread.close() }
        await Self.settle()
        for (content, width) in [(PanelContent.detail, 622.0), (.activity, 312), (.detail, 622), (.none, 0)] {
            await Self.show(content, panelWidth: width, threadWidth: 1244 - width, in: thread)
            for _ in 0..<100 where abs(thread.distanceFromBottom) >= 1 { await Self.settle(0.02) }
            await Self.settle()
            #expect(abs(thread.distanceFromBottom) < 1)
        }
    }

    // MARK: - The reader's own scrolling

    @Test func aClickUpCountsBeforeAnythingMoves() {
        var follow = ScrollFollow()
        follow.readerScrolled(.wheel(up: true))
        follow.readerScrolled(.ended)
        #expect(!follow.isFollowing)
        follow.readerScrolled(.wheel(up: false))
        follow.readerScrolled(.ended)
        #expect(follow.isFollowing)
    }

    @Test func aWheelDownWithTheEndInViewFollowsAtOnce() {
        var follow = ScrollFollow()
        follow.readerScrolled(.wheel(up: true))
        follow.readerScrolled(.moved(by: -10, distanceFromBottom: 10))
        follow.readerScrolled(.wheel(up: false))
        #expect(!follow.isFollowing)
        let clamped = ScrollMetrics(contentHeight: 1_400, containerHeight: 600, offset: 800, distanceFromBottom: 0)
        _ = follow.scrolled(to: clamped)
        #expect(!follow.isFollowing)
        follow.readerScrolled(.wheel(up: false))
        #expect(follow.isFollowing)
    }

    @Test func aScrollThatMovesNothingKeepsFollowing() {
        var follow = ScrollFollow()
        follow.readerScrolled(.moved(by: 0, distanceFromBottom: 0))
        follow.readerScrolled(.ended)
        #expect(follow.isFollowing)
    }

    @Test func shuttlesOwnScrollAfterAClickUpDoesNotFollowAgain() {
        var follow = ScrollFollow()
        follow.readerScrolled(.wheel(up: true))
        let atTheEnd = ScrollMetrics(contentHeight: 1_500, containerHeight: 600, offset: 900, distanceFromBottom: 0)
        let scrolls = follow.scrolled(to: atTheEnd)
        follow.readerScrolled(.moved(by: -10, distanceFromBottom: 10))
        follow.readerScrolled(.ended)
        #expect(!scrolls && !follow.isFollowing)
    }

    @Test func theReaderComingBackNearTheEndFollowsAgain() {
        var follow = ScrollFollow()
        follow.readerScrolled(.wheel(up: true))
        follow.readerScrolled(.moved(by: -300, distanceFromBottom: 300))
        follow.readerScrolled(.wheel(up: false))
        follow.readerScrolled(.moved(by: 100, distanceFromBottom: 200))
        #expect(!follow.isFollowing)
        follow.readerScrolled(.moved(by: 100, distanceFromBottom: 100))
        #expect(follow.isFollowing)
    }

    /// A held-up scroll view may still owe the movement of a click the other way.
    @Test func whatIsLeftOfTheOtherDirectionChangesNothing() {
        var follow = ScrollFollow()
        follow.readerScrolled(.wheel(up: true))
        follow.readerScrolled(.moved(by: 126, distanceFromBottom: 0))
        follow.readerScrolled(.ended)
        #expect(!follow.isFollowing)
        follow.readerScrolled(.wheel(up: false))
        follow.readerScrolled(.moved(by: -10, distanceFromBottom: 10))
        #expect(follow.isFollowing)
        follow.readerScrolled(.ended)
        follow.readerScrolled(.moved(by: -10, distanceFromBottom: 20))
        #expect(!follow.isFollowing)
    }

    @Test func onlyAVeryLongThreadGuessesItsHeightAndNeverSwitches() {
        let one = Thread(turns: 0), other = Thread(turns: 0)
        defer { one.close(); other.close() }
        let choice = ThreadStackChoice()
        let limit = ThreadStackChoice.longestWhole
        #expect(!choice.isLazy(one.controller, .summary, rowCount: limit))
        #expect(!choice.isLazy(one.controller, .summary, rowCount: limit + 50))
        #expect(choice.isLazy(one.controller, .full, rowCount: limit + 1))
        #expect(!choice.isLazy(other.controller, .full, rowCount: 1))
    }

    @Test func aScrollKeyEndsTheWheelsDirection() {
        var follow = ScrollFollow()
        follow.readerScrolled(.wheel(up: false))
        follow.readerScrolled(.key)
        #expect(follow.isFollowing)
        follow.readerScrolled(.moved(by: -500, distanceFromBottom: 500))
        #expect(!follow.isFollowing)
    }

    @Test func aBouncingDocumentThatFitsCannotMoveUp() {
        final class Flipped: NSView { override var isFlipped: Bool { true } }
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 500))
        scrollView.documentView = Flipped(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        scrollView.contentView.setBoundsOrigin(NSPoint(x: 0, y: 30))
        #expect(!scrollView.canMove(up: true) && !scrollView.canMove(up: false))
        scrollView.documentView?.setFrameSize(NSSize(width: 400, height: 2_000))
        scrollView.contentView.setBoundsOrigin(NSPoint(x: 0, y: 30))
        #expect(scrollView.canMove(up: true) && scrollView.canMove(up: false))
        scrollView.contentView.setBoundsOrigin(.zero)
        #expect(!scrollView.canMove(up: true) && scrollView.canMove(up: false))
    }

    @MainActor private static func press(_ key: Int, in window: NSWindow) throws {
        let character = String(UnicodeScalar(NSPageUpFunctionKey)!)
        NSApp.sendEvent(try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .function, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: character,
            charactersIgnoringModifiers: character, isARepeat: false, keyCode: UInt16(key))))
    }

    @Test func pageUpRightAfterAWheelDownStopsFollowing() async throws {
        let nested = try await NestedWindow()
        defer { nested.close() }
        nested.scrollInner(to: 500)
        WheelEvents.send(lines: -1, to: nested.window)
        await Self.settle(0.05)
        try Self.press(kVK_PageUp, in: nested.window)
        nested.outer.pageUp(nil)
        await Self.settle(0.6)
        #expect(!nested.follow.isFollowing)
    }

    /// Text comes just after the key, before AppKit reports the key's first movement.
    @Test func pageUpWhileAReplyStreamsStaysUp() async throws {
        for delay in stride(from: 0, through: 0.03, by: 0.01) {
            let thread = Thread(turns: 12)
            defer { thread.window.close() }
            thread.startStreaming()
            await thread.stream(3)
            #expect(await thread.reachesTheEnd())
            try Self.press(kVK_PageUp, in: thread.window)
            thread.scrollView.pageUp(nil)
            await Self.settle(delay)
            await thread.stream(12, pause: 0.02)
            await Self.settle(0.3)
            #expect(thread.distanceFromBottom > 300, "text came \(delay) s after the key")
        }
    }

    /// SwiftUI may land an earlier scroll to the end once more after the reader moved up.
    @Test func aSecondLandingAtTheEndDoesNotFollowAgain() {
        var follow = ScrollFollow()
        follow.readerScrolled(.wheel(up: true, isSlight: true))
        #expect(follow.isFollowing)
        follow.readerScrolled(.moved(by: -10, distanceFromBottom: 10))
        let end = ScrollMetrics(contentHeight: 1_400, containerHeight: 600, offset: 800, distanceFromBottom: 0)
        _ = follow.scrolled(to: end)
        follow.readerScrolled(.ended)
        #expect(!follow.isFollowing)
    }

    @Test func aSendOrAToggleEndsTheWheelsDirection() {
        var sent = ScrollFollow()
        sent.readerScrolled(.wheel(up: true))
        sent.readerFollows()
        sent.readerScrolled(.ended)
        #expect(sent.isFollowing)
        for expanding in [true, false] {
            var toggled = ScrollFollow()
            toggled.readerScrolled(.wheel(up: false))
            let toggle = toggled.readerToggledRow(expanding: expanding)
            toggled.readerScrolled(.moved(by: -500, distanceFromBottom: 500))
            toggled.toggleSettled(toggle)
            #expect(!toggled.isFollowing)
        }
    }

    /// A thread that ends with a long output, which scrolls by itself.
    @MainActor private final class NestedWindow {
        private(set) var scrolls: [ReaderScroll] = []
        private(set) var follow = ScrollFollow()
        let window: NSWindow
        let outer: NSScrollView
        let inner: NSScrollView

        private struct Content: View {
            let onScroll: (ReaderScroll) -> Void

            var body: some View {
                ScrollView {
                    VStack(spacing: 0) {
                        Color.gray.frame(height: 3_000)
                        ScrollView { Color.blue.frame(height: 900) }
                            .frame(height: 400)
                    }
                    .background { ReaderScrollObserver(onScroll: onScroll) }
                }
                .defaultScrollAnchor(.bottom)
            }
        }

        init() async throws {
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled],
                              backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            var report: (ReaderScroll) -> Void = { _ in }
            let host = NSHostingView(rootView: Content { report($0) })
            host.sizingOptions = []
            window.contentView = host
            window.orderFront(nil)
            await settle()
            outer = try #require(Thread.scrollViews(in: host).first)
            inner = try #require(Thread.scrollViews(in: outer.documentView!).first)
            report = { [weak self] in
                self?.scrolls.append($0)
                self?.follow.readerScrolled($0)
            }
        }

        func scrollInner(to y: CGFloat) {
            inner.contentView.scroll(to: NSPoint(x: 0, y: y))
            inner.reflectScrolledClipView(inner.contentView)
        }

        func wheel(lines: Int32) async {
            WheelEvents.send(lines: lines, to: window)
            await settle()
        }

        func close() { window.orderOut(nil) }
    }

    /// A long output inside the thread scrolls by itself until it is at its own top or end.
    @Test func aWheelInsideALongOutputIsNotTheThreads() async throws {
        let nested = try await NestedWindow()
        defer { nested.close() }
        nested.scrollInner(to: 300)
        await nested.wheel(lines: 1)
        await nested.wheel(lines: -1)
        #expect(nested.scrolls.isEmpty)
        nested.scrollInner(to: 500)
        await nested.wheel(lines: -1)
        #expect(nested.scrolls.first == .wheel(up: false))
        nested.scrollInner(to: 0)
        await nested.wheel(lines: 1)
        #expect(nested.scrolls.contains(.wheel(up: true)))
    }

    /// With the output at its top, and with both at their ends, where nothing can move.
    @Test(arguments: [CGFloat(0), 500])
    func pageUpAfterAWheelDownInALongOutputStopsFollowing(output: CGFloat) async throws {
        let nested = try await NestedWindow()
        defer { nested.close() }
        nested.scrollInner(to: output)
        await nested.wheel(lines: -1)
        #expect(nested.follow.isFollowing)
        nested.outer.pageUp(nil)
        await Self.settle(0.6)
        #expect(nested.outer.documentView!.frame.height - nested.outer.contentView.bounds.maxY > 100)
        #expect(!nested.follow.isFollowing)
    }

    /// Each movement is too small to stop following by itself.
    @Test func slowFingersLeaveTheEndOfAFinishedReply() async {
        let thread = Thread(turns: 12)
        defer { thread.close() }
        thread.startStreaming()
        await thread.stream(5)
        thread.controller.model.apply(.turnFinished(Thread.usage))
        #expect(await thread.reachesTheEnd(), "\(thread.distanceFromBottom) pt away")
        for step in 0..<9 {
            WheelEvents.send(points: 1, phase: step == 0 ? .began : .changed, to: thread.window)
            await Self.settle(0.07)
        }
        WheelEvents.send(points: 0, phase: .ended, to: thread.window)
        await Self.settle()
        #expect(thread.distanceFromBottom > 4, "\(thread.distanceFromBottom) pt away")
    }

    /// Rows far out of view don't take part in hit testing; see docs/notes/implementation-notes.md#rows-out-of-reach
    @Test func aRowThatWasFarAwayCanBeClicked() async throws {
        let thread = Thread(turns: 16, withWork: true)
        defer { thread.close() }
        await Self.settle()
        thread.wheel(lines: 1)
        await Self.settle()
        for _ in 0..<20 where thread.offset > 0 {
            thread.wheel(lines: 200)
            await Self.settle(0.05)
        }
        await Self.settle()
        #expect(thread.offset <= 0)
        let height = thread.scrollView.documentView!.frame.height
        // The first turn's work line, below its message.
        for y in stride(from: thread.window.frame.height - 100, to: thread.window.frame.height - 220, by: -14)
        where thread.scrollView.documentView!.frame.height < height + 10 {
            thread.click(at: NSPoint(x: 90, y: y))
            await Self.settle(0.35)
        }
        #expect(thread.scrollView.documentView!.frame.height > height + 10)
    }
}
