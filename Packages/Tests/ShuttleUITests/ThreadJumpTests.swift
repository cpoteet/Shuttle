import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ClaudeEngine
@testable import ShuttleUI

@MainActor
private func makeController() -> SessionController {
    let nowhere = URL(fileURLWithPath: "/nonexistent")
    let controller = SessionController(engine: ClaudeEngine(projectsRoot: nowhere, tasksRoot: nowhere),
                                       request: SessionRequest(folder: URL(fileURLWithPath: "/tmp/jump")))
    controller.model.apply(.sessionStarted(id: "s", model: nil))
    return controller
}

@MainActor
private func addTurn(_ index: Int, to model: SessionModel, _ events: [EngineEvent]) {
    let id = UUID()
    model.recordUserMessage(UserMessage(id: id, text: "Question \(index)"))
    let end = TurnUsage(inputTokens: 1, outputTokens: 1, cacheCreationTokens: 0, cacheReadTokens: 0, durationMs: 1_000,
                        outcome: .completed)
    for event in [.turnStarted(.user), .userMessage(id: id, delivery: .started)] + events + [.turnFinished(end)] {
        model.apply(event)
    }
}

@MainActor
@Suite struct ThreadJumpRowTests {
    private let model: SessionModel = {
        let model = makeController().model
        addTurn(0, to: model, [
            .assistantText(messageID: "first", text: "On the way."),
            .toolCall(ToolCall(id: "t", name: "Bash", kind: .command, summary: "ls")),
            .toolResult(ToolResult(toolCallID: "t", isError: false, text: "a")),
            .assistantText(messageID: "last", text: "Done."),
        ])
        return model
    }()

    private func row(_ itemID: String, _ density: ThreadDensity) -> String? {
        ThreadJump.rowID(for: itemID, in: ThreadRows.build(model: model, density: density), model: model)
    }

    @Test func anItemWithItsOwnRowIsThere() {
        #expect(row("assistant-first", .summary) == "assistant-first")
        #expect(row(model.items[0].id, .answersOnly) == model.items[0].id)
    }

    @Test func aFoldedItemIsInItsWorkRow() throws {
        #expect(try #require(row("tool-t", .summary)).hasPrefix("work-"))
    }

    @Test func aHiddenItemIsAtTheNextRowOfItsTurnElseTheOneBefore() {
        #expect(row("assistant-first", .answersOnly) == "assistant-last")
        let rows: [ThreadRow] = [.item(.assistant(id: "first", text: "On the way."))]
        #expect(ThreadJump.rowID(for: "assistant-last", in: rows, model: model) == "assistant-first")
    }

    @Test func anUnknownItemIsNowhere() {
        #expect(row("assistant-gone", .summary) == nil)
    }
}

/// In a real window, since only a laid-out thread can miss.
@MainActor
@Suite(.serialized) struct ThreadJumpTests {
    @MainActor @Observable final class Shown {
        var target: ThreadTarget?
    }

    private struct Harness: View {
        let controller: SessionController
        let shown: Shown
        let jump: ThreadJump
        let density: ThreadDensity

        var body: some View {
            ThreadView(controller: controller, density: density, target: shown.target, jump: jump)
        }
    }

    @MainActor private final class Thread {
        let controller = makeController()
        let shown = Shown()
        let jump = ThreadJump()
        let window: NSWindow
        private let ref = SessionRef(engine: EngineID(rawValue: "one"), sessionID: "s", projectID: UUID())
        private var requests = 0

        init(turns: Int, opensAt index: Int? = nil, density: ThreadDensity = .summary, withWork: Bool = false) {
            for index in 0..<turns {
                addTurn(index, to: controller.model, (withWork ? Self.work(index) : []) + [Self.reply(index)])
            }
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 700),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            if let index { go(to: index) }
            let host = NSHostingView(rootView: Harness(controller: controller, shown: shown, jump: jump,
                                                             density: density))
            host.sizingOptions = []
            window.contentView = host
            window.orderFront(nil)
        }

        /// Two commands around something said.
        private static func work(_ index: Int) -> [EngineEvent] {
            func command(_ id: String) -> [EngineEvent] {
                [.toolCall(ToolCall(id: id, name: "Bash", kind: .command, summary: "ls")),
                 .toolResult(ToolResult(toolCallID: id, isError: false, text: "a\nb"))]
            }
            return command("a\(index)") + [.assistantText(messageID: "on\(index)", text: "Going on.")] + command("b\(index)")
        }

        private static func reply(_ index: Int) -> EngineEvent {
            var text = String(repeating: "Some words in a reply that wraps. ", count: 1 + (index * 37) % 90)
            if index.isMultiple(of: 5) {
                text += "\n\n```swift\n" + String(repeating: "let value = 1\n", count: 1 + (index * 13) % 60) + "```"
            }
            return .assistantText(messageID: "m\(index)", text: text)
        }

        func go(to index: Int) {
            requests += 1
            shown.target = ThreadTarget(ref: ref, itemID: "assistant-m\(index)", request: requests)
        }

        private(set) lazy var scrollView: NSScrollView = Self.scrollView(in: window.contentView!)!

        private static func scrollView(in view: NSView) -> NSScrollView? {
            (view as? NSScrollView) ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
        }

        /// How far the row is below the top of what shows.
        var place: CGFloat? {
            jump.top.map { $0 - scrollView.contentView.bounds.minY - scrollView.contentInsets.top }
        }

        var distanceFromBottom: CGFloat {
            scrollView.documentView!.frame.height - scrollView.contentView.bounds.maxY
        }

        func settle(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

        func lands() async -> Bool {
            for _ in 0..<100 where jump.goal?.isMarked != true { await settle(20) }
            return jump.goal?.isMarked == true
        }

        func wheel(_ lines: Int32) async {
            for _ in 0..<3 {
                WheelEvents.send(lines: lines, to: window)
                await settle(40)
            }
            await settle(200)
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
        }
    }

    /// From 2,400 rows on one scroll isn't enough. No more than that, since building it holds up the other suites.
    private nonisolated static let long = 1_250

    @Test(arguments: [(100, true, [0.02, 0.5, 0.97]), (100, false, [0.5]), (long, true, [0.02]), (long, false, [0.5])])
    func landsOnTheMessageAndStays(turns: Int, opensThere: Bool, parts: [Double]) async throws {
        for part in parts {
            let index = Int(Double(turns) * part)
            let thread = Thread(turns: turns, opensAt: opensThere ? index : nil)
            defer { thread.close() }
            if !opensThere {
                await thread.settle(150)
                thread.go(to: index)
            }
            #expect(await thread.lands(), "\(part)")
            await thread.settle(100)
            let place = try #require(thread.place, "\(part)")
            #expect(place >= 0 && place <= 40 || thread.distanceFromBottom < 1, "\(part): \(place)")
            await thread.settle(400)
            #expect(abs(try #require(thread.place) - place) < 2, "\(part)")
        }
    }

    @Test(arguments: ThreadDensity.allCases) func landsInEveryDensity(density: ThreadDensity) async throws {
        for index in [6, 60] {
            let thread = Thread(turns: 110, opensAt: index, density: density, withWork: true)
            defer { thread.close() }
            #expect(await thread.lands(), "\(index)")
            await thread.settle(100)
            let place = try #require(thread.place, "\(index)")
            #expect(place >= 0 && place <= 40 || thread.distanceFromBottom < 1, "\(index): \(place)")
        }
    }

    @Test func aRunningReplyDoesNotPullItAway() async throws {
        let thread = Thread(turns: 60, opensAt: 30)
        defer { thread.close() }
        thread.controller.model.apply(.turnStarted(.agent))
        #expect(await thread.lands())
        await thread.settle(100)
        let place = try #require(thread.place)
        var text = ""
        for _ in 0..<12 {
            text += "More streamed words here that wrap the line. "
            thread.controller.model.apply(.assistantText(messageID: "live", text: text))
            await thread.settle(40)
        }
        #expect(abs(try #require(thread.place) - place) < 2)
    }

    @Test func theReaderCanScrollAwayAfterIt() async throws {
        let thread = Thread(turns: 250, opensAt: 125)
        defer { thread.close() }
        #expect(await thread.lands())
        await thread.settle(100)
        let place = try #require(thread.place)
        await thread.wheel(3)
        #expect(try #require(thread.place) > place + 20)
    }

    @Test func aScrollDuringItEndsIt() async {
        let thread = Thread(turns: Self.long)
        defer { thread.close() }
        await thread.settle(200)
        thread.go(to: 40)
        await thread.settle(10)
        await thread.wheel(3)
        #expect(thread.jump.goal?.isMarked != true)
        #expect(thread.jump.goal == nil)
    }

    @Test func theSamePlaceAgainGoesThereAgain() async throws {
        let thread = Thread(turns: 60, opensAt: 30)
        defer { thread.close() }
        #expect(await thread.lands())
        await thread.settle(100)
        let place = try #require(thread.place)
        await thread.wheel(5)
        #expect(abs(try #require(thread.place) - place) > 20)
        thread.go(to: 30)
        for _ in 0..<150 where abs((thread.place ?? .infinity) - place) >= 2 { await thread.settle(20) }
        #expect(abs(try #require(thread.place) - place) < 2)
    }

    @Test func aMessageThatIsGoneLeavesTheThreadAtItsEnd() async {
        let thread = Thread(turns: 60, opensAt: 900)
        defer { thread.close() }
        await thread.settle(300)
        #expect(thread.jump.goal == nil)
        #expect(thread.distanceFromBottom < 1)
    }
}
