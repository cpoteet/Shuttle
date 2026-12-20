// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Tests/ClarcChatKitTests/DensityRowsTests.swift, Apache License 2.0. Changed: rebuilt on SessionModel turns and ToolKind.

import Foundation
import ShuttleCore
import Testing
@testable import ShuttleUI

@MainActor
struct ThreadRowsTests {
    nonisolated private static let epoch = Date(timeIntervalSince1970: 0)
    private let firstMessage = UUID()
    private let secondMessage = UUID()

    private static let change = FileChange(path: "/p/a.swift", isNewFile: false, hunks: [
        DiffHunk(oldStart: 1, oldLines: 1, newStart: 1, newLines: 3, lines: [
            DiffLine(kind: .removed, text: "old"),
            DiffLine(kind: .added, text: "new 1"),
            DiffLine(kind: .added, text: "new 2"),
            DiffLine(kind: .added, text: "new 3"),
        ]),
    ])

    private static func call(_ id: String, _ kind: ToolKind, path: String? = nil) -> ToolCall {
        ToolCall(id: id, name: "Tool", kind: kind, summary: path ?? id, filePath: path)
    }

    private static func ok(_ id: String, change: FileChange? = nil) -> ToolResult {
        ToolResult(toolCallID: id, isError: false, text: "ok", fileChange: change)
    }

    private static let thinking = ThreadItem.thinking(id: "m1#0", text: "Planning", durationMs: 900)
    private static let read = ThreadItem.tool(call: call("r1", .read, path: "/p/a.swift"), result: ok("r1"))
    private static let edit = ThreadItem.tool(call: call("e1", .edit, path: "/p/a.swift"),
                                              result: ok("e1", change: change))
    private static let bash = ThreadItem.tool(call: call("b1", .command), result: ok("b1"))
    private static let answer = ThreadItem.assistant(id: "m2#0", text: "Done")
    private static let failedBash = ThreadItem.tool(
        call: call("b2", .command), result: ToolResult(toolCallID: "b2", isError: true, text: "exit 1"))
    private static let deniedWrite = ThreadItem.tool(
        call: call("w1", .edit, path: "/p/b.swift"),
        result: ToolResult(toolCallID: "w1", isError: true, text: "denied", deniedByUser: true))

    private static func finished(_ durationMs: Int, _ outcome: TurnOutcome = .completed) -> EngineEvent {
        .turnFinished(TurnUsage(inputTokens: 1, outputTokens: 1, cacheCreationTokens: 0, cacheReadTokens: 0,
                                durationMs: durationMs, outcome: outcome))
    }

    private static func events(for item: ThreadItem) -> [EngineEvent] {
        switch item {
        case .assistant(let id, let text): [.assistantText(messageID: id, text: text)]
        case .thinking(let id, let text, let durationMs): [.thinking(id: id, text: text, durationMs: durationMs)]
        case .tool(let call, let result): [.toolCall(call)] + (result.map { [.toolResult($0)] } ?? [])
        case .user, .notice: []
        }
    }

    private func model(_ build: (SessionModel) -> Void) -> SessionModel {
        let model = SessionModel(now: { Self.epoch })
        model.apply(.sessionStarted(id: "s", model: nil))
        build(model)
        return model
    }

    private func userTurn(_ model: SessionModel, _ id: UUID, _ text: String, _ items: [ThreadItem]) {
        model.recordUserMessage(text, id: id)
        model.apply(.turnStarted(.user))
        model.apply(.userMessage(id: id, delivery: .started))
        for item in items { Self.events(for: item).forEach(model.apply) }
    }

    private var finishedTurn: SessionModel {
        model { model in
            userTurn(model, firstMessage, "Fix it", [Self.thinking, Self.read, Self.edit, Self.bash, Self.answer])
            model.apply(Self.finished(5_000))
        }
    }

    private func work(_ rows: [ThreadRow]) -> [(summary: WorkSummary, items: [ThreadItem], isRunning: Bool)] {
        rows.compactMap { row in
            guard case .work(_, let summary, let items, let isRunning, _) = row else { return nil }
            return (summary, items, isRunning)
        }
    }

    // MARK: - Densities

    @Test func summaryFoldsWorkKeepsAnswer() throws {
        let rows = ThreadRows.build(model: finishedTurn, density: .summary)
        let folded = WorkSummary(items: [Self.thinking, Self.read, Self.edit, Self.bash], durationMs: 5_000)
        #expect(rows == [
            .user(id: firstMessage, text: "Fix it", isQueued: false),
            .work(turnID: "turn-1", summary: folded, items: [Self.thinking, Self.read, Self.edit, Self.bash],
                  isRunning: false, startedAt: Self.epoch),
            .item(Self.answer),
            .changedFiles(turnID: "turn-1", files: [Self.change], ranCommands: true),
        ])
        let summary = try #require(work(rows).first).summary
        #expect(summary.reads == 1)
        #expect(summary.edited == [Self.change])
        #expect(summary.commands == 1)
        #expect(summary.durationMs == 5_000)
    }

    @Test func failedAndDeniedStayVisible() {
        let model = model { model in
            userTurn(model, firstMessage, "Try", [Self.read, Self.failedBash, Self.deniedWrite, Self.answer])
            model.apply(Self.finished(2_000))
        }
        for density in [ThreadDensity.summary, .answersOnly] {
            let rows = ThreadRows.build(model: model, density: density)
            #expect(rows.contains(.item(Self.failedBash)), "\(density)")
            #expect(rows.contains(.item(Self.deniedWrite)), "\(density)")
            #expect(!work(rows).flatMap(\.items).contains(Self.failedBash), "\(density)")
        }
        #expect(ThreadRows.build(model: model, density: .summary) == [
            .user(id: firstMessage, text: "Try", isQueued: false),
            .work(turnID: "turn-1", summary: WorkSummary(items: [Self.read], durationMs: 2_000), items: [Self.read],
                  isRunning: false, startedAt: Self.epoch),
            .item(Self.failedBash),
            .item(Self.deniedWrite),
            .item(Self.answer),
        ])
    }

    @Test func fullShowsEverything() {
        #expect(ThreadRows.build(model: finishedTurn, density: .full) == [
            .user(id: firstMessage, text: "Fix it", isQueued: false),
            .item(Self.thinking),
            .item(Self.read),
            .item(Self.edit),
            .item(Self.bash),
            .item(Self.answer),
            .changedFiles(turnID: "turn-1", files: [Self.change], ranCommands: true),
        ])
    }

    @Test func answersOnlyHidesWorkKeepsQuestionsAndPlans() {
        let question = ThreadItem.tool(call: Self.call("q1", .question), result: Self.ok("q1"))
        let plan = ThreadItem.tool(call: Self.call("p1", .plan), result: Self.ok("p1"))
        let model = model { model in
            userTurn(model, firstMessage, "Fix it", [Self.thinking, Self.read, question, plan, Self.failedBash,
                                                     Self.edit, Self.answer])
            model.apply(Self.finished(5_000, .interrupted))
        }
        let rows = ThreadRows.build(model: model, density: .answersOnly)
        guard case .notice(_, .interrupted, "Stopped") = rows[rows.count - 2] else {
            Issue.record("expected the Stopped notice before the card, got \(rows)")
            return
        }
        #expect(Array(rows.prefix(5)) == [
            .user(id: firstMessage, text: "Fix it", isQueued: false),
            .item(question),
            .item(plan),
            .item(Self.failedBash),
            .item(Self.answer),
        ])
        #expect(rows.last == .changedFiles(turnID: "turn-1", files: [Self.change], ranCommands: true))
        #expect(rows.count == 7)
    }

    @Test func summaryKeepsQuestionsAndPlans() {
        let question = ThreadItem.tool(call: Self.call("q1", .question), result: Self.ok("q1"))
        let plan = ThreadItem.tool(call: Self.call("p1", .plan), result: Self.ok("p1"))
        let model = model { model in
            userTurn(model, firstMessage, "Plan it", [Self.read, question, plan, Self.answer])
            model.apply(Self.finished(1_000))
        }
        #expect(ThreadRows.build(model: model, density: .summary) == [
            .user(id: firstMessage, text: "Plan it", isQueued: false),
            .work(turnID: "turn-1", summary: WorkSummary(items: [Self.read], durationMs: 1_000), items: [Self.read],
                  isRunning: false, startedAt: Self.epoch),
            .item(question),
            .item(plan),
            .item(Self.answer),
        ])
    }

    @Test func turnWithoutTextFoldsAllWork() {
        let model = model { model in
            userTurn(model, firstMessage, "Go", [Self.thinking, Self.read, Self.bash])
            model.apply(Self.finished(3_000, .interrupted))
        }
        let rows = ThreadRows.build(model: model, density: .summary)
        #expect(work(rows).map(\.items) == [[Self.thinking, Self.read, Self.bash]])
        #expect(rows.count == 3)
    }

    @Test func workAfterTheLastTextJoinsTheSameRow() {
        let early = ThreadItem.assistant(id: "m0#0", text: "Looking")
        let model = model { model in
            userTurn(model, firstMessage, "Go", [early, Self.read, Self.answer, Self.bash])
            model.apply(Self.finished(3_000, .interrupted))
        }
        let rows = ThreadRows.build(model: model, density: .summary)
        #expect(Array(rows.prefix(3)) == [
            .user(id: firstMessage, text: "Go", isQueued: false),
            .work(turnID: "turn-1", summary: WorkSummary(items: [early, Self.read, Self.bash], durationMs: 3_000),
                  items: [early, Self.read, Self.bash], isRunning: false, startedAt: Self.epoch),
            .item(Self.answer),
        ])
    }

    // MARK: - Running

    @Test func runningTurnShowsLiveWork() {
        let model = model { model in
            userTurn(model, firstMessage, "Go", [ThreadItem.tool(call: Self.call("b1", .command), result: nil)])
        }
        let rows = ThreadRows.build(model: model, density: .summary)
        #expect(rows.count == 2)
        let live = work(rows)
        #expect(live.count == 1)
        #expect(live.first?.isRunning == true)
        #expect(live.first?.items == [.tool(call: Self.call("b1", .command), result: nil)])
    }

    @Test func runningTurnFoldsTextThatToolsFollowed() {
        let early = ThreadItem.assistant(id: "m0#0", text: "Looking")
        let model = model { model in userTurn(model, firstMessage, "Go", [early, Self.bash]) }
        let rows = ThreadRows.build(model: model, density: .summary)
        #expect(work(rows).map(\.items) == [[early, Self.bash]])
        #expect(!rows.contains(.item(early)))
    }

    @Test func runningTurnShowsStreamingText() {
        let model = model { model in userTurn(model, firstMessage, "Go", [Self.bash, Self.answer]) }
        let rows = ThreadRows.build(model: model, density: .summary)
        #expect(rows.last == .item(Self.answer))
        #expect(work(rows).first?.isRunning == true)
    }

    @Test func turnCutOffBySessionEndIsNotRunning() {
        let model = model { model in
            userTurn(model, firstMessage, "Go", [Self.read])
            model.apply(.ended(exitCode: 0))
        }
        #expect(model.turns.last?.outcome == nil)
        #expect(work(ThreadRows.build(model: model, density: .summary)).map(\.isRunning) == [false])
    }

    @Test func onlyTheLastTurnRuns() {
        let model = SessionModel(now: { Date(timeIntervalSince1970: 0) })
        model.loadHistory([
            .userMessage(id: firstMessage, text: "Old"),
            .event(.turnStarted(.user)),
            .event(.toolCall(Self.call("r1", .read, path: "/p/a.swift"))),
        ])
        model.apply(.sessionStarted(id: "s", model: nil))
        userTurn(model, secondMessage, "New", [Self.bash])
        #expect(model.turns.map(\.outcome) == [nil, nil])
        #expect(work(ThreadRows.build(model: model, density: .summary)).map(\.isRunning) == [false, true])
    }

    // MARK: - Every density

    @Test func changedFilesInEveryDensity() {
        for density in ThreadDensity.allCases {
            #expect(ThreadRows.build(model: finishedTurn, density: density).last
                == .changedFiles(turnID: "turn-1", files: [Self.change], ranCommands: true), "\(density)")
        }
    }

    @Test func cardsCarryWhetherTheTurnRanCommands() {
        let start = Date(timeIntervalSince1970: 100)
        let clock = TestClock(Self.epoch)
        let timed = SessionModel(now: { clock.now })
        timed.apply(.sessionStarted(id: "s", model: nil))
        userTurn(timed, firstMessage, "Fix it", [Self.read, Self.edit, Self.answer])
        timed.apply(Self.finished(1_000))
        clock.now = start
        let secondEdit = ThreadItem.tool(call: Self.call("e2", .edit, path: "/p/a.swift"),
                                         result: Self.ok("e2", change: Self.change))
        userTurn(timed, secondMessage, "Again", [secondEdit, Self.failedBash])
        let rows = ThreadRows.build(model: timed, density: .summary)
        let cards = rows.compactMap { row -> Bool? in
            if case .changedFiles(_, _, let ranCommands) = row { ranCommands } else { nil }
        }
        #expect(cards == [false, true])
        let starts = rows.compactMap { row -> Date? in
            if case .work(_, _, _, _, let startedAt) = row { startedAt } else { nil }
        }
        #expect(starts == [Self.epoch, start])
    }

    @Test func emptyThinkingNeverShows() {
        let blank = ThreadItem.thinking(id: "m1#0", text: "", durationMs: nil)
        let model = model { model in
            userTurn(model, firstMessage, "Go", [blank, Self.answer])
            model.apply(Self.finished(1_000))
        }
        for density in ThreadDensity.allCases {
            let rows = ThreadRows.build(model: model, density: density)
            #expect(!rows.contains(.item(blank)), "\(density)")
            #expect(!work(rows).flatMap(\.items).contains(blank), "\(density)")
            #expect(rows.count == 2, "\(density)")
        }
    }

    @Test func blankTextNeverShows() {
        let blank = ThreadItem.assistant(id: "m0#0", text: " \n")
        let model = model { model in
            userTurn(model, firstMessage, "Go", [blank, Self.failedBash])
            model.apply(Self.finished(1_000))
        }
        for density in ThreadDensity.allCases {
            #expect(ThreadRows.build(model: model, density: density) == [
                .user(id: firstMessage, text: "Go", isQueued: false),
                .item(Self.failedBash),
            ], "\(density)")
        }
    }

    @Test func eachTurnEndsWithItsOwnCard() {
        let simple = ThreadItem.assistant(id: "m3#0", text: "Sure")
        let model = model { model in
            userTurn(model, firstMessage, "Fix it", [Self.read, Self.edit, Self.answer])
            model.apply(Self.finished(5_000))
            userTurn(model, secondMessage, "Thanks", [simple])
            model.apply(Self.finished(1_000))
        }
        #expect(ThreadRows.build(model: model, density: .summary) == [
            .user(id: firstMessage, text: "Fix it", isQueued: false),
            .work(turnID: "turn-1", summary: WorkSummary(items: [Self.read, Self.edit], durationMs: 5_000),
                  items: [Self.read, Self.edit], isRunning: false, startedAt: Self.epoch),
            .item(Self.answer),
            .changedFiles(turnID: "turn-1", files: [Self.change], ranCommands: false),
            .user(id: secondMessage, text: "Thanks", isQueued: false),
            .item(simple),
        ])
    }

    @Test func userBetweenFoldedItemsStaysWhereItIs() {
        let model = model { model in
            userTurn(model, firstMessage, "First", [Self.read])
            model.recordUserMessage("Second", id: secondMessage)
            model.apply(.userMessage(id: secondMessage, delivery: .queued))
            [Self.bash, Self.edit, Self.answer].flatMap(Self.events(for:)).forEach(model.apply)
        }
        #expect(ThreadRows.build(model: model, density: .summary) == [
            .user(id: firstMessage, text: "First", isQueued: false),
            .work(turnID: "turn-1", summary: WorkSummary(items: [Self.read, Self.bash, Self.edit], durationMs: nil),
                  items: [Self.read, Self.bash, Self.edit], isRunning: true, startedAt: Self.epoch),
            .user(id: secondMessage, text: "Second", isQueued: true),
            .item(Self.answer),
            .changedFiles(turnID: "turn-1", files: [Self.change], ranCommands: true),
        ])
    }

    @Test func queuedUserShowsWhereItIs() {
        let model = model { model in
            userTurn(model, firstMessage, "First", [Self.read])
            model.recordUserMessage("Second", id: secondMessage)
            model.apply(.userMessage(id: secondMessage, delivery: .queued))
            Self.events(for: Self.answer).forEach(model.apply)
        }
        #expect(ThreadRows.build(model: model, density: .full) == [
            .user(id: firstMessage, text: "First", isQueued: false),
            .item(Self.read),
            .user(id: secondMessage, text: "Second", isQueued: true),
            .item(Self.answer),
        ])
    }

    @Test func noticesShowInTheirTurn() {
        let model = model { model in
            userTurn(model, firstMessage, "/compact", [])
            model.apply(.compacted)
            model.apply(Self.finished(1_000))
            model.apply(.permissionDenied(toolCallID: nil, toolName: "Bash", message: "no"))
        }
        for density in ThreadDensity.allCases {
            let rows = ThreadRows.build(model: model, density: density)
            #expect(rows.count == 3, "\(density)")
            guard case .notice(_, .compacted, "Earlier messages were summarized.") = rows[1],
                  case .notice(_, .permissionDenied, _) = rows[2] else {
                Issue.record("\(density): \(rows)")
                continue
            }
        }
    }

    @Test func rowIDsAreUnique() {
        let model = model { model in
            userTurn(model, firstMessage, "Fix it", [Self.thinking, Self.read, Self.edit, Self.bash, Self.answer])
            model.apply(Self.finished(5_000, .interrupted))
        }
        for density in ThreadDensity.allCases {
            let ids = ThreadRows.build(model: model, density: density).map(\.id)
            #expect(Set(ids).count == ids.count, "\(density)")
        }
    }

    @Test func densityStorage() {
        #expect(ThreadDensity.storageKey == "showToolActivity")
        #expect(ThreadDensity.defaultValue == .summary)
        #expect(ThreadDensity.allCases.map(\.title) == ["Full", "Summary", "Answers only"])
    }
}

private final class TestClock: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
}
