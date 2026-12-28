// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Tests/ClarcChatKitTests/DensityRowsTests.swift, Apache License 2.0. Changed: rebuilt on SessionModel turns and ToolKind.

import AppKit
import Foundation
import ShuttleCore
import SwiftUI
import Testing
@testable import ClaudeEngine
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
        result: ToolResult(toolCallID: "w1", isError: true, text: "denied", refusedBy: .user))

    private static func finished(_ durationMs: Int, _ outcome: TurnOutcome = .completed) -> EngineEvent {
        .turnFinished(TurnUsage(inputTokens: 1, outputTokens: 1, cacheCreationTokens: 0, cacheReadTokens: 0,
                                durationMs: durationMs, outcome: outcome))
    }

    private static func events(for item: ThreadItem) -> [EngineEvent] {
        switch item {
        case .assistant(let id, let text): [.assistantText(messageID: id, text: text)]
        case .thinking(let id, let text, let durationMs): [.thinking(id: id, text: text, durationMs: durationMs)]
        case .tool(let call, let result): [.toolCall(call)] + (result.map { [.toolResult($0)] } ?? [])
        case .commandOutput(let id, let text): [.commandOutput(id: id, text: text)]
        case .session(let line): [.sessionLine(line)]
        case .user, .notice: []
        }
    }

    private func model(_ build: (SessionModel) -> Void) -> SessionModel {
        let model = SessionModel(now: { Self.epoch })
        model.apply(.sessionStarted(id: "s", model: nil))
        build(model)
        return model
    }

    private func userTurn(_ model: SessionModel, _ id: UUID, _ text: String, _ items: [ThreadItem],
                          attachments: [ShuttleCore.Attachment] = [], isCommand: Bool = false) {
        model.recordUserMessage(UserMessage(id: id, text: text, attachments: attachments, isCommand: isCommand))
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
            .changedFiles(turnID: "turn-1", files: [Self.change]),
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
            .changedFiles(turnID: "turn-1", files: [Self.change]),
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
        #expect(rows.last == .changedFiles(turnID: "turn-1", files: [Self.change]))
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

    @Test func everyReplyStaysBetweenTheWorkAroundIt() {
        let early = ThreadItem.assistant(id: "m0#0", text: "Looking")
        let model = model { model in
            userTurn(model, firstMessage, "Go", [early, Self.thinking, Self.read, Self.answer, Self.bash])
            model.apply(Self.finished(3_000, .interrupted))
        }
        #expect(Array(ThreadRows.build(model: model, density: .summary).prefix(5)) == [
            .user(id: firstMessage, text: "Go", isQueued: false),
            .item(early),
            .work(turnID: "turn-1", summary: WorkSummary(items: [Self.thinking, Self.read], durationMs: nil),
                  items: [Self.thinking, Self.read], isRunning: false, startedAt: Self.epoch),
            .item(Self.answer),
            .work(turnID: "turn-1", summary: WorkSummary(items: [Self.bash], durationMs: nil), items: [Self.bash],
                  isRunning: false, startedAt: Self.epoch),
        ])
        #expect(!ThreadRows.build(model: model, density: .answersOnly).contains(.item(early)))
    }

    /// The Activity panel shows a checklist call, so it doesn't cut a stretch of work in two.
    @Test func whatNeverShowsDoesNotSplitTheWork() {
        let checklist = ThreadItem.tool(call: Self.call("t1", .checklist), result: Self.ok("t1"))
        let blank = ThreadItem.assistant(id: "m0#0", text: " ")
        let model = model { userTurn($0, firstMessage, "Go", [Self.read, checklist, blank, Self.bash]) }
        #expect(work(ThreadRows.build(model: model, density: .summary)).map(\.items) == [[Self.read, Self.bash]])
    }

    @Test func sentFilesStandInTheThread() {
        let sent = ThreadItem.tool(call: Self.call("s1", .sentFiles),
                                   result: ToolResult(toolCallID: "s1", isError: false, outputs: [.file(path: "/a.png")]))
        let sending = ThreadItem.tool(call: Self.call("s2", .sentFiles), result: nil)
        let model = model { userTurn($0, firstMessage, "Go", [Self.read, sent, Self.bash, sending]) }
        for density in ThreadDensity.allCases {
            #expect(ThreadRows.build(model: model, density: density).contains(.item(sent)), "\(density)")
        }
        #expect(work(ThreadRows.build(model: model, density: .summary)).map(\.items) == [[Self.read], [Self.bash, sending]])
    }

    @Test func aDrawingStandsInTheThread() {
        let shown = ThreadItem.tool(call: Self.call("d1", .drawing), result: ToolResult(
            toolCallID: "d1", isError: false, outputs: [.drawing(title: "Card", code: "<p>")]))
        let model = model { userTurn($0, firstMessage, "Go", [Self.read, shown, Self.bash]) }
        for density in ThreadDensity.allCases {
            #expect(ThreadRows.build(model: model, density: density).contains(.item(shown)), "\(density)")
        }
        #expect(work(ThreadRows.build(model: model, density: .summary)).map(\.items) == [[Self.read], [Self.bash]])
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

    @Test func aReplyStaysWhenToolsFollowIt() {
        let early = ThreadItem.assistant(id: "m0#0", text: "Looking")
        let model = model { model in userTurn(model, firstMessage, "Go", [Self.read, early, Self.bash]) }
        let rows = ThreadRows.build(model: model, density: .summary)
        #expect(rows.contains(.item(early)))
        #expect(work(rows).map(\.items) == [[Self.read], [Self.bash]])
        #expect(work(rows).map(\.isRunning) == [false, true])
    }

    /// Sending a message while a command runs must not make it look done.
    @Test func workStillWaitingRunsAfterAMessageFollowsIt() {
        let waiting = ThreadItem.tool(call: Self.call("b1", .command), result: nil)
        let model = model { model in
            userTurn(model, firstMessage, "Go", [Self.read, waiting])
            model.recordUserMessage(UserMessage(id: secondMessage, text: "Also"))
            model.apply(.userMessage(id: secondMessage, delivery: .queued))
        }
        #expect(work(ThreadRows.build(model: model, density: .summary)).map(\.isRunning) == [true])
        model.apply(.toolResult(Self.ok("b1")))
        #expect(work(ThreadRows.build(model: model, density: .summary)).map(\.isRunning) == [false])
    }

    /// The footer says the turn still works.
    @Test func workIsDoneOnceAReplyFollowsIt() {
        let model = model { model in userTurn(model, firstMessage, "Go", [Self.bash, Self.answer]) }
        let rows = ThreadRows.build(model: model, density: .summary)
        #expect(rows.last == .item(Self.answer))
        #expect(work(rows).map(\.isRunning) == [false])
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
            .userMessage(UserMessage(id: firstMessage, text: "Old")),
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
                == .changedFiles(turnID: "turn-1", files: [Self.change]), "\(density)")
        }
    }

    @Test func eachTurnHasItsOwnStart() {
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
            .changedFiles(turnID: "turn-1", files: [Self.change]),
            .user(id: secondMessage, text: "Thanks", isQueued: false),
            .item(simple),
        ])
    }

    @Test func userBetweenFoldedItemsStaysWhereItIs() {
        let model = model { model in
            userTurn(model, firstMessage, "First", [Self.read])
            model.recordUserMessage(UserMessage(id: secondMessage, text: "Second"))
            model.apply(.userMessage(id: secondMessage, delivery: .queued))
            [Self.bash, Self.edit, Self.answer].flatMap(Self.events(for:)).forEach(model.apply)
        }
        #expect(ThreadRows.build(model: model, density: .summary) == [
            .user(id: firstMessage, text: "First", isQueued: false),
            .work(turnID: "turn-1", summary: WorkSummary(items: [Self.read], durationMs: nil), items: [Self.read],
                  isRunning: false, startedAt: Self.epoch),
            .user(id: secondMessage, text: "Second", isQueued: true),
            .work(turnID: "turn-1", summary: WorkSummary(items: [Self.bash, Self.edit], durationMs: nil),
                  items: [Self.bash, Self.edit], isRunning: false, startedAt: Self.epoch),
            .item(Self.answer),
            .changedFiles(turnID: "turn-1", files: [Self.change]),
        ])
    }

    @Test func queuedUserShowsWhereItIs() {
        let model = model { model in
            userTurn(model, firstMessage, "First", [Self.read])
            model.recordUserMessage(UserMessage(id: secondMessage, text: "Second"))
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
            userTurn(model, firstMessage, "Fix it", [Self.thinking, Self.read, Self.failedBash, Self.edit, Self.answer,
                                                     Self.bash])
            model.apply(Self.finished(5_000, .interrupted))
        }
        for density in ThreadDensity.allCases {
            let ids = ThreadRows.build(model: model, density: density).map(\.id)
            #expect(Set(ids).count == ids.count, "\(density)")
        }
    }

    // MARK: - Commands and attachments

    @Test func commandOutputShowsInEveryDensity() {
        let model = model { model in
            userTurn(model, firstMessage, "/context", [.commandOutput(id: "c1", text: "| Tokens | 12k |")],
                     isCommand: true)
            model.apply(Self.finished(40))
        }
        for density in ThreadDensity.allCases {
            #expect(ThreadRows.build(model: model, density: density) == [
                .user(id: firstMessage, text: "/context", isCommand: true, isQueued: false),
                .commandOutput(id: "command-c1", text: "| Tokens | 12k |"),
            ], "\(density)")
        }
    }

    @Test func aUserRowCarriesItsTime() {
        let sentAt = Date(timeIntervalSince1970: 1_797_799_841)
        let model = SessionModel()
        model.recordUserMessage(UserMessage(id: firstMessage, text: "Go", sentAt: sentAt))
        for density in ThreadDensity.allCases {
            #expect(ThreadRows.build(model: model, density: density)
                == [.user(id: firstMessage, text: "Go", isQueued: false, sentAt: sentAt)])
        }
    }

    @Test func userRowCarriesAttachments() {
        let image = ShuttleCore.Attachment(kind: .image, name: "Image 1", mediaType: "image/png", fileURL: nil, data: Data([1]))
        let pdf = ShuttleCore.Attachment(kind: .document, name: "spec.pdf", mediaType: "application/pdf",
                             fileURL: URL(fileURLWithPath: "/p/spec.pdf"), data: Data([2]))
        let notes = ShuttleCore.Attachment(kind: .file, name: "notes.txt", mediaType: nil,
                               fileURL: URL(fileURLWithPath: "/p/notes.txt"), data: nil)
        let model = model { model in
            userTurn(model, firstMessage, "Look", [Self.answer], attachments: [image, pdf, notes])
        }
        let rows = ThreadRows.build(model: model, density: .summary)
        #expect(rows.first == .user(id: firstMessage, text: "Look",
                                    attachments: [ThreadAttachment(image), ThreadAttachment(pdf),
                                                  ThreadAttachment(notes)],
                                    isQueued: false))
        guard case .user(_, _, let attachments, _, _, _) = rows.first else {
            Issue.record("\(rows)")
            return
        }
        #expect(attachments.map(\.id) == [image.id, pdf.id, notes.id])
        #expect(attachments.map(\.kind) == [.image, .document, .file])
        #expect(attachments.map(\.name) == ["Image 1", "spec.pdf", "notes.txt"])
        #expect(attachments.map(\.fileURL) == [nil, pdf.fileURL, notes.fileURL])
    }

    @Test func rowsCompareAttachmentsByIdentityNotBytes() {
        let id = UUID()
        func build(_ bytes: UInt8) -> [ThreadRow] {
            let image = ShuttleCore.Attachment(id: id, kind: .image, name: "Image 1", mediaType: "image/png", fileURL: nil,
                                   data: Data(repeating: bytes, count: 64))
            return ThreadRows.build(model: model { userTurn($0, firstMessage, "", [], attachments: [image]) },
                                    density: .full)
        }
        #expect(build(1) == build(2))
    }

    @Test func commandUserRowIsMarked() {
        let model = model { model in
            userTurn(model, firstMessage, "/model sonnet", [], isCommand: true)
            model.recordUserMessage(UserMessage(id: secondMessage, text: "/model is a word"))
        }
        let rows = ThreadRows.build(model: model, density: .summary)
        #expect(rows == [
            .user(id: firstMessage, text: "/model sonnet", isCommand: true, isQueued: false),
            .user(id: secondMessage, text: "/model is a word", isQueued: false),
        ])
    }

    // MARK: - Checklist calls

    private static let checklist = ThreadItem.tool(call: call("k1", .checklist), result: ok("k1"))
    private static let failedChecklist = ThreadItem.tool(
        call: call("k2", .checklist), result: ToolResult(toolCallID: "k2", isError: true, text: "no such step"))

    private func shownItems(_ rows: [ThreadRow]) -> [ThreadItem] {
        rows.flatMap { row -> [ThreadItem] in
            switch row {
            case .item(let item): [item]
            case .work(_, _, let items, _, _): items
            default: []
            }
        }
    }

    @Test func checklistCallsAreHidden() {
        let model = model { model in
            userTurn(model, firstMessage, "Fix it",
                     [Self.checklist, Self.read, Self.failedChecklist, Self.edit, Self.answer])
            model.apply(Self.finished(5_000))
        }
        for density in ThreadDensity.allCases {
            let shown = shownItems(ThreadRows.build(model: model, density: density))
            #expect(!shown.contains(Self.checklist), "\(density)")
            #expect(!shown.contains(Self.failedChecklist), "\(density)")
        }
        #expect(ThreadRows.build(model: model, density: .full) == [
            .user(id: firstMessage, text: "Fix it", isQueued: false),
            .item(Self.read),
            .item(Self.edit),
            .item(Self.answer),
            .changedFiles(turnID: "turn-1", files: [Self.change]),
        ])
        #expect(ThreadRows.build(model: model, density: .summary) == [
            .user(id: firstMessage, text: "Fix it", isQueued: false),
            .work(turnID: "turn-1", summary: WorkSummary(items: [Self.read, Self.edit], durationMs: 5_000),
                  items: [Self.read, Self.edit], isRunning: false, startedAt: Self.epoch),
            .item(Self.answer),
            .changedFiles(turnID: "turn-1", files: [Self.change]),
        ])
    }

    @Test func onlyChecklistToolsGiveNoWorkRow() {
        let finished = model { model in
            userTurn(model, firstMessage, "Plan it", [Self.checklist, Self.answer, Self.failedChecklist])
            model.apply(Self.finished(1_000))
        }
        for density in ThreadDensity.allCases {
            #expect(ThreadRows.build(model: finished, density: density) == [
                .user(id: firstMessage, text: "Plan it", isQueued: false),
                .item(Self.answer),
            ], "\(density)")
        }
        let running = model { model in userTurn(model, firstMessage, "Plan it", [Self.checklist]) }
        #expect(ThreadRows.build(model: running, density: .summary)
            == [.user(id: firstMessage, text: "Plan it", isQueued: false)])
    }

    // MARK: - Task chips

    private static func taskStarted(_ id: String, _ kind: TaskKind, _ title: String, toolCallID: String?,
                                    isBackground: Bool = true) -> EngineEvent {
        .taskStarted(TaskSnapshot(id: id, kind: kind, description: title, toolCallID: toolCallID, startedAt: epoch,
                                  isBackground: isBackground))
    }

    @Test func runningBackgroundTaskGivesChipsRowInItsTurn() {
        let explore = ThreadItem.tool(call: Self.call("a1", .subagent), result: Self.ok("a1"))
        let reviewer = ThreadItem.tool(call: Self.call("a2", .subagent), result: Self.ok("a2"))
        let lint = ThreadItem.tool(call: Self.call("b3", .command), result: Self.ok("b3"))
        let thanks = ThreadItem.assistant(id: "m3#0", text: "Sure")
        let model = model { model in
            userTurn(model, firstMessage, "Test and review",
                     [Self.edit, Self.bash, explore, reviewer, lint, Self.answer])
            model.apply(Self.taskStarted("t-review", .subagent, "Code reviewer", toolCallID: "a2"))
            model.apply(Self.taskStarted("t-test", .command, "swift test", toolCallID: "b1"))
            model.apply(Self.taskStarted("t-explore", .subagent, "Explore", toolCallID: "a1", isBackground: false))
            model.apply(Self.taskStarted("t-lint", .command, "swiftlint", toolCallID: "b3"))
            model.apply(.taskFinished(id: "t-lint", status: .completed, outputFile: nil, summary: nil))
            model.apply(Self.taskStarted("t-loose", .command, "make", toolCallID: nil))
            model.apply(Self.finished(5_000))
            userTurn(model, secondMessage, "Thanks", [thanks])
            model.apply(Self.finished(1_000))
        }
        let chips = ThreadRow.taskChips(turnID: "turn-1", chips: [
            TaskChip(id: "t-test", title: "swift test", startedAt: Self.epoch, isCommand: true),
            TaskChip(id: "t-review", title: "Code reviewer", startedAt: Self.epoch, isCommand: false),
        ])
        #expect(ThreadRows.build(model: model, density: .full) == [
            .user(id: firstMessage, text: "Test and review", isQueued: false),
            .item(Self.edit),
            .item(Self.bash),
            .item(explore),
            .item(reviewer),
            .item(lint),
            .item(Self.answer),
            chips,
            .changedFiles(turnID: "turn-1", files: [Self.change]),
            .user(id: secondMessage, text: "Thanks", isQueued: false),
            .item(thanks),
        ])
        for density in ThreadDensity.allCases {
            let rows = ThreadRows.build(model: model, density: density)
            #expect(rows.filter { if case .taskChips = $0 { true } else { false } } == [chips], "\(density)")
            let index = rows.firstIndex(of: chips) ?? rows.endIndex
            #expect(rows.dropFirst(index + 1).first
                == .changedFiles(turnID: "turn-1", files: [Self.change]), "\(density)")
        }
        #expect(chips.id == "tasks-turn-1")
    }

    @Test func chipsFollowTurnWhenToolIsFolded() {
        let model = model { model in
            userTurn(model, firstMessage, "Run tests", [Self.read, Self.bash])
            model.apply(Self.taskStarted("t-test", .command, "", toolCallID: "b1"))
        }
        let chips = ThreadRow.taskChips(turnID: "turn-1", chips: [
            TaskChip(id: "t-test", title: "Command", startedAt: Self.epoch, isCommand: true),
        ])
        #expect(ThreadRows.build(model: model, density: .summary) == [
            .user(id: firstMessage, text: "Run tests", isQueued: false),
            .work(turnID: "turn-1", summary: WorkSummary(items: [Self.read, Self.bash], durationMs: nil),
                  items: [Self.read, Self.bash], isRunning: true, startedAt: Self.epoch),
            chips,
        ])
        #expect(ThreadRows.build(model: model, density: .answersOnly)
            == [.user(id: firstMessage, text: "Run tests", isQueued: false), chips])
        model.apply(.taskUpdated(id: "t-test", status: .completed, endedAt: nil))
        for density in ThreadDensity.allCases {
            #expect(!ThreadRows.build(model: model, density: density).contains { row in
                if case .taskChips = row { true } else { false }
            }, "\(density)")
        }
    }

    // MARK: - Scratch files

    @Test func scratchFilesGetNoCardAndNoCount() {
        let scratch = FileChange(path: "/private/tmp/scratchpad/spike.swift", isNewFile: true, hunks: Self.change.hunks)
        let write = ThreadItem.tool(call: ToolCall(id: "w", name: "Write", kind: .edit, summary: "spike.swift"),
                                    result: ToolResult(toolCallID: "w", isError: false, fileChange: scratch))
        func rows(_ items: [ThreadItem]) -> [ThreadRow] {
            ThreadRows.build(model: model { model in
                userTurn(model, firstMessage, "Try it", items + [Self.answer])
                model.apply(Self.finished(5_000))
            }, density: .summary)
        }
        #expect(!rows([write]).contains { if case .changedFiles = $0 { true } else { false } })
        #expect(work(rows([write])).first?.summary.headline == "Worked 5s")
        #expect(rows([write, Self.edit]).last
            == .changedFiles(turnID: "turn-1", files: [Self.change]))
        #expect(work(rows([write, Self.edit])).first?.summary.edited == [Self.change])
    }

    // MARK: - Read-only

    @Test func aReadOnlyThreadShowsItsChangedFiles() {
        let folder = URL(fileURLWithPath: "/p")
        let entries: [HistoryEntry] = [
            .userMessage(UserMessage(id: firstMessage, text: "Fix it")),
            .event(.turnStarted(.user)),
            .event(.userMessage(id: firstMessage, delivery: .started)),
        ] + [Self.edit, Self.bash, Self.answer].flatMap(Self.events(for:)).map(HistoryEntry.event)
            + [.event(Self.finished(1_000))]
        let controller = SessionController.readOnly(
            engine: ClaudeEngine(projectsRoot: URL(fileURLWithPath: "/nonexistent"),
                                 tasksRoot: URL(fileURLWithPath: "/nonexistent")),
            folder: folder, entries: entries)
        #expect(ThreadRows.build(model: controller.model, density: .summary).last
            == .changedFiles(turnID: "turn-1", files: [Self.change]))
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

struct CommandOutputTests {
    @Test func tablesAreRenderedAsMarkdown() {
        #expect(CommandOutputView.holdsTable("Context\n\n| Category | Tokens |\n|---|---|\n| System | 3k |"))
        #expect(CommandOutputView.holdsTable("| a | b |\n| :-- | --: |\n| 1 | 2 |"))
    }

    @Test func contextOutputIsATable() {
        let output = "## Context Usage\n\n**Tokens:** 32.9k / 1m (3%)\n\n### Estimated usage by category\n\n"
            + "| Category | Tokens | Percentage |\n|----------|--------|------------|\n| System prompt | 2.6k | 0.3% |"
        #expect(CommandOutputView.holdsTable(output))
    }

    @Test func plainOutputStaysMonospaced() {
        #expect(!CommandOutputView.holdsTable("Set model to sonnet"))
        #expect(!CommandOutputView.holdsTable("a | b\nc | d"))
        #expect(!CommandOutputView.holdsTable("| only one row |"))
        #expect(!CommandOutputView.holdsTable(""))
    }
}

struct SentImageTests {
    private static var png: Data {
        let image = NSImage(size: NSSize(width: 400, height: 300), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
        return rep.representation(using: .png, properties: [:])!
    }

    private static func historyImage(_ id: UUID = UUID()) -> ThreadAttachment {
        ThreadAttachment(ShuttleCore.Attachment(id: id, kind: .image, name: "Image 1", mediaType: "image/png",
                                                fileURL: nil, data: nil))
    }

    @Test func thumbnailIsDecodedOnceAndCachedByID() async throws {
        let cache = ThumbnailCache()
        let id = UUID()
        #expect(cache.cached(id) == nil)
        let source = ImageSource(fileURL: nil, data: Self.png)
        let first = try #require(await cache.thumbnail(for: id, from: source, maxPixelSize: 192))
        #expect(max(first.cgImage.width, first.cgImage.height) == 192)
        let again = try #require(await cache.thumbnail(for: id, from: ImageSource(fileURL: nil, data: nil),
                                                       maxPixelSize: 192))
        #expect(again.cgImage === first.cgImage)
        #expect(cache.cached(id)?.cgImage === first.cgImage)
    }

    @Test func undecodableBytesCacheNothing() async {
        let cache = ThumbnailCache()
        let id = UUID()
        #expect(await cache.thumbnail(for: id, from: ImageSource(fileURL: nil, data: Data([1, 2, 3])),
                                      maxPixelSize: 192) == nil)
        #expect(cache.cached(id) == nil)
    }

    @Test func historyImageIsWrittenForPreview() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "shuttle-viewer-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let attachment = Self.historyImage()
        let url = try #require(try ImageViewer.file(for: attachment, source: ImageSource(fileURL: nil, data: Self.png),
                                                    in: directory))
        #expect(url.lastPathComponent == attachment.id.uuidString.lowercased() + ".png")
        #expect(try Data(contentsOf: url) == Self.png)
    }

    @Test func imageWithAFileOpensThatFile() throws {
        let file = URL(fileURLWithPath: "/tmp/shot.png")
        let directory = FileManager.default.temporaryDirectory.appending(path: "shuttle-viewer-\(UUID())")
        let url = try ImageViewer.file(for: Self.historyImage(), source: ImageSource(fileURL: file, data: nil),
                                       in: directory)
        #expect(url == file)
        #expect(!FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
    }

    @MainActor
    @Test func userMessageLaysOutThumbnailsAndChips() {
        let pdf = ThreadAttachment(ShuttleCore.Attachment(kind: .document, name: "spec.pdf",
                                                          mediaType: "application/pdf",
                                                          fileURL: URL(fileURLWithPath: "/p/spec.pdf"), data: nil))
        let images = (0..<8).map { _ in Self.historyImage() }
        let host = NSHostingView(rootView: UserMessageView(text: "Look", attachments: images + [pdf],
                                                           isQueued: false).frame(width: 680))
        host.frame.size = host.fittingSize
        #expect(host.fittingSize.height > 2 * AttachmentThumbnails.size)
        let alone = NSHostingView(rootView: UserMessageView(text: "Look", isQueued: false).frame(width: 680))
        #expect(alone.fittingSize.height < AttachmentThumbnails.size)
    }

    private static func png(_ color: NSColor) -> Data {
        let image = NSImage(size: NSSize(width: 40, height: 30), flipped: false) { rect in
            color.setFill()
            rect.fill()
            return true
        }
        return NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
    }

    private static func isMostlyRed(_ image: CGImage) -> Bool {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return pixel[0] > 200 && pixel[2] < 100
    }

    @MainActor
    @Test func aSentImageShowsTheBytesThatWereSent() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "shuttle-sent-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "shot.png")
        try Self.png(.systemTeal).write(to: file)
        let intake = AttachmentIntake(store: folder.appending(path: "store"))
        guard case .attachment(let picked) = intake.intake(fileURL: file) else {
            Issue.record("not attached")
            return
        }
        let sent = try #require(try intake.prepareForSend([picked]).get().first)
        #expect(sent.fileURL == file.standardizedFileURL)
        #expect(sent.data == Self.png(.systemTeal))
        let controller = SessionController(
            engine: ClaudeEngine(executableOverride: URL(fileURLWithPath: "/usr/bin/false"),
                                 projectsRoot: URL(fileURLWithPath: "/nonexistent"),
                                 tasksRoot: URL(fileURLWithPath: "/nonexistent")),
            request: SessionRequest(folder: folder))
        await controller.send("look", attachments: [sent])
        try Self.png(.systemRed).write(to: file)

        let shown = try #require(ThreadRows.build(model: controller.model, density: .full).compactMap { row in
            if case .user(_, _, let attachments, _, _, _) = row { attachments.first } else { nil }
        }.first)
        let bytes = { (attachment: ThreadAttachment) -> Data? in
            controller.model.items.reversed().lazy.compactMap { item -> Data? in
                guard case .user(let message) = item else { return nil }
                return message.attachments.first { $0.id == attachment.id }?.data
            }.first
        }
        let source = ImageSource(shown, bytes: { bytes(shown) })
        let image = try #require(source.decode(maxPixelSize: 64))
        #expect(!Self.isMostlyRed(image.cgImage))
        await controller.close()
    }

    @MainActor
    @Test func missingFileFallsBackToTheMessageBytes() {
        let gone = ThreadAttachment(ShuttleCore.Attachment(kind: .image, name: "gone.png", mediaType: "image/png",
                                                           fileURL: URL(fileURLWithPath: "/nonexistent/gone.png"),
                                                           data: nil))
        let source = ImageSource(gone, bytes: { Self.png })
        #expect(source.fileURL == nil)
        #expect(source.data == Self.png)
    }
}
