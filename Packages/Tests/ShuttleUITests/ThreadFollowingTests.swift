import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ClaudeEngine
@testable import ShuttleUI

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
                    Color.gray.frame(height: bottom.height)
                }
                .layoutPriority(1)
            }
        }
    }

    @MainActor final class Thread {
        let controller: SessionController
        let bottom: BottomArea
        let panel = Panel()
        let window: NSWindow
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
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width ?? 800, height: windowHeight), styleMask: [.titled, .fullSizeContentView],
                              backing: .buffered, defer: false)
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

        func stream(_ count: Int = 1) async {
            for _ in 0..<count {
                text += "More streamed words here that wrap the line. "
                controller.model.apply(.assistantText(messageID: "live#0", text: text))
                await settle(0.06)
            }
        }

        private(set) lazy var scrollView: NSScrollView = Self.scrollViews(in: window.contentView!)[0]

        /// Every scroll view but the thread's, such as an approval card's.
        var otherScrollViews: [NSScrollView] {
            Self.scrollViews(in: window.contentView!).filter { $0 !== scrollView }
        }

        private static func scrollViews(in view: NSView) -> [NSScrollView] {
            if let scroll = view as? NSScrollView { return [scroll] }
            return view.subviews.flatMap(scrollViews(in:))
        }

        var offset: CGFloat { scrollView.contentView.bounds.minY }

        var distanceFromBottom: CGFloat {
            scrollView.documentView!.frame.height - scrollView.contentView.bounds.maxY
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

        func wheel(lines: Int32) {
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0,
                                wheel3: 0)!
            scrollView.scrollWheel(with: NSEvent(cgEvent: event)!)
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
}
