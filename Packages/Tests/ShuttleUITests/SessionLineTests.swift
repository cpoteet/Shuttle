import AppKit
@testable import ShuttleCore
import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor
struct SessionLineTests {
    private static func line(_ kind: SessionLine.Kind, text: String = "Hi") -> SessionLine {
        SessionLine(id: "l", kind: kind, name: "Reader", text: text)
    }

    private static func host(_ view: some View, width: CGFloat = 560) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: width))
        window.layoutIfNeeded()
        return window
    }

    private static func height(_ view: some View) -> CGFloat {
        NSHostingView(rootView: view.frame(width: 560)).fittingSize.height
    }

    // MARK: - Words

    @Test func everyKindSaysWhatHappened() {
        let sentences: [(SessionLine.Kind, String)] = [
            (.received, "Message from Reader"), (.sent(failure: nil), "Message to Reader"),
            (.sent(failure: "Asleep"), "Message to Reader wasn't delivered"), (.started, "Started Reader"),
            (.brief, "Brief from Reader"), (.finished, "Reader finished a turn"),
            (.failed, "Reader stopped with an error"), (.held, "Message from Reader is on hold"),
            (.paused, "Shuttle paused these sessions"),
        ]
        for (kind, sentence) in sentences {
            #expect(SessionLineText(Self.line(kind)).sentence == sentence)
        }
    }

    @Test func aFailedSendGivesTheReasonInside() {
        let text = SessionLineText(Self.line(.sent(failure: "No agent is reachable"), text: ""))
        #expect(text.reason == "No agent is reachable")
        #expect(text.canOpen)
        #expect(text.isProblem)
        #expect(!SessionLineText(Self.line(.received, text: " \n")).canOpen)
    }

    @Test func onlyAShortBriefNotSeenBeforeStartsOpen() {
        let short = Self.line(.brief, text: "Read the notes.")
        #expect(SessionLineText.startsOpen(short, isNew: true))
        #expect(!SessionLineText.startsOpen(short, isNew: false))
        #expect(!SessionLineText.startsOpen(Self.line(.received), isNew: true))
        #expect(!SessionLineText.startsOpen(Self.line(.brief, text: String(repeating: "a", count: 601)), isNew: true))
        #expect(!SessionLineText.startsOpen(Self.line(.brief, text: String(repeating: "a\n", count: 20)), isNew: true))
        #expect(Self.height(SessionLineView(line: short, isNew: true)) > Self.height(SessionLineView(line: short)) + 10)
    }

    // MARK: - Clicks

    @Test func theNameOpensTheSessionAndTheArrowTheText() async throws {
        var opened = 0
        let relay = RowToggleRelay()
        var toggles: [Bool] = []
        relay.onToggle = { toggles.append($0) }
        let window = Self.host(SessionLineView(line: Self.line(.received), isLinked: true, onOpen: { opened += 1 })
            .environment(\.rowToggleRelay, relay))
        defer { window.close() }
        let view = try #require(window.contentView)
        let read = try await AccessibilityText.read(in: view) { $0.contains("Collapsed") }
        #expect(read.contains("Message from Reader"))
        #expect(try await AccessibilityText.press("Open Reader", in: view))
        #expect(opened == 1)
        #expect(toggles.isEmpty)
        #expect(try await AccessibilityText.press("Message from Reader", in: view))
        #expect(toggles == [true])
        #expect(try await AccessibilityText.press("Message from Reader", in: view))
        #expect(toggles == [true, false])
        #expect(opened == 1)
    }

    @Test func aClickOnTheNameLeavesTheTextClosed() async throws {
        var opened = 0
        let relay = RowToggleRelay()
        var toggles: [Bool] = []
        relay.onToggle = { toggles.append($0) }
        let window = Self.host(SessionLineView(line: Self.line(.received), isLinked: true, onOpen: { opened += 1 })
            .environment(\.rowToggleRelay, relay))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await AccessibilityText.click("Open Reader", in: window)
        try await Task.sleep(for: .milliseconds(100))
        #expect(opened == 1)
        #expect(toggles.isEmpty)
        try await AccessibilityText.click("Message from Reader", in: window)
        try await Task.sleep(for: .milliseconds(100))
        #expect(opened == 1)
        #expect(toggles == [true])
    }

    @Test func anUnknownSessionIsNoLink() async throws {
        let window = Self.host(SessionLineView(line: Self.line(.finished)))
        defer { window.close() }
        let read = try await AccessibilityText.read(in: try #require(window.contentView)) {
            $0.contains("Collapsed")
        }
        #expect(read.contains("Reader finished a turn"))
        #expect(!read.contains("Open Reader"))
    }

    @Test func aPauseContinuesOnce() async throws {
        var continued = 0
        let window = Self.host(SessionLineView(line: Self.line(.paused, text: ""), onContinue: { continued += 1 }))
        defer { window.close() }
        let view = try #require(window.contentView)
        #expect(try await AccessibilityText.press("Continue", in: view))
        #expect(continued == 1)
        let read = try await AccessibilityText.read(in: view) { !$0.isEmpty && !$0.contains("Continue") }
        #expect(!read.contains("Continue"))
    }

    // MARK: - In the thread

    private static func model(_ lines: [SessionLine]) -> SessionModel {
        let model = SessionModel()
        model.recordUserMessage(UserMessage(id: UUID(), text: "Go"))
        for line in lines { model.apply(.sessionLine(line)) }
        return model
    }

    @Test func newSitsAboveItsLineInEveryDensity() throws {
        let model = Self.model([
            SessionLine(id: "1", kind: .received, name: "A"), SessionLine(id: "2", kind: .received, name: "B"),
        ])
        for density in ThreadDensity.allCases {
            #expect(!ThreadRows.build(model: model, density: density).contains(.new))
        }
        model.newItemID = "session-2"
        for density in ThreadDensity.allCases {
            #expect(ThreadRows.build(model: model, density: density).map(\.id).suffix(3)
                == ["session-1", "new", "session-2"])
        }
    }

    @Test func newInsideATurnLeavesItsWorkInPlace() {
        let model = Self.model([])
        func read(_ id: String) {
            model.apply(.toolCall(ToolCall(id: id, name: "Read", kind: .read, summary: id)))
            model.apply(.toolResult(ToolResult(toolCallID: id, isError: false, text: "ok")))
        }
        model.apply(.turnStarted(.user))
        read("r1")
        model.apply(.sessionLine(SessionLine(id: "1", kind: .received, name: "A")))
        read("r2")
        model.newItemID = "session-1"
        let rows = ThreadRows.build(model: model, density: .summary)
        #expect(rows.dropFirst().map { $0.id.prefix(4) } == ["work", "new", "sess", "work"])
        let items = rows.compactMap { row -> [String]? in
            if case .work(_, _, let items, _, _) = row { items.map(\.id) } else { nil }
        }
        #expect(items == [["tool-r1"], ["tool-r2"]])
    }

    @Test func aPauseCanBeContinuedUntilTheUserWrites() {
        let pause = SessionLine(id: "p2", kind: .paused, name: "")
        let model = Self.model([SessionLine(id: "p1", kind: .paused, name: ""), pause,
                                SessionLine(id: "1", kind: .received, name: "A")])
        #expect(ThreadRows.build(model: model, density: .summary).openPauseID == "session-p2")
        model.recordUserMessage(UserMessage(id: UUID(), text: "Stop"))
        #expect(ThreadRows.build(model: model, density: .summary).openPauseID == nil)
    }

    @Test func voiceOverReadsNew() async throws {
        let window = Self.host(NewDivider(thread: .gold))
        defer { window.close() }
        #expect(try await AccessibilityText.read(in: try #require(window.contentView)) == ["New"])
    }

    @Test func aWaveFillsItsWidthAndEndsAtItsMiddle() throws {
        let rect = CGRect(x: 0, y: 0, width: 301, height: 8)
        let path = WavyLine().path(in: rect)
        #expect(path.boundingRect.width == 301)
        #expect(path.boundingRect.minY > 0.9 && path.boundingRect.maxY < 7.1)
        #expect(try #require(path.currentPoint) == CGPoint(x: 301, y: 4))
    }
}
