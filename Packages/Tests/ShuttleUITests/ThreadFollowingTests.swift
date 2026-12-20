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
        let window: NSWindow
        private var text = "Start. "

        init(turns: Int, withWork: Bool = false, lastTurn: [EngineEvent] = [], windowHeight: CGFloat = 700) {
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
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: windowHeight), styleMask: [.titled, .fullSizeContentView],
                              backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: Harness(controller: controller, bottom: bottom))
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
        await Self.settle()
        #expect(thread.distanceFromBottom < 1)
        for _ in 0..<5 {
            thread.wheel(lines: 1)
            await thread.stream(5)
            #expect(thread.distanceFromBottom > 1)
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
        await Self.settle(0.6)
        #expect(thread.distanceFromBottom < 1)
        await thread.stream(3)
        await Self.settle()
        #expect(thread.distanceFromBottom < 1)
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
        await Self.settle()
        #expect(thread.distanceFromBottom < 1)
        for height: CGFloat in [300, 60, 400, 60] {
            thread.bottom.height = height
            await Self.settle()
            #expect(thread.distanceFromBottom < 1)
            await thread.stream(3)
            await Self.settle()
            #expect(thread.distanceFromBottom < 1)
        }
        withAnimation(.easeInOut(duration: 0.25)) { thread.bottom.height = 320 }
        await thread.stream(4)
        await Self.settle()
        #expect(thread.distanceFromBottom < 1)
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
        #expect(thread.distanceFromBottom < 1)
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
        await Self.settle()
        #expect(thread.distanceFromBottom < 1)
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
        await Self.settle()
        #expect(thread.distanceFromBottom < 1)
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
        await Self.settle()
        #expect(thread.distanceFromBottom < 1)
        thread.wheel(lines: -1)
        await Self.settle()
        thread.startAgentTurn()
        await thread.stream(3)
        await Self.settle()
        #expect(thread.distanceFromBottom < 1)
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
        #expect(thread.distanceFromBottom < 1)
        await thread.stream(3)
        await Self.settle()
        #expect(thread.distanceFromBottom < 1)
    }
}
