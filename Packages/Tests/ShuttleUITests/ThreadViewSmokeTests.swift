import AppKit
import Foundation
import ShuttleCore
import SwiftUI
import Synchronization
import Testing
@testable import ClaudeEngine
@testable import ShuttleUI

/// Builds every thread view for models made from Claude fixtures; never starts a CLI.
@MainActor
@Suite struct ThreadViewSmokeTests {
    private static let historySessionID = "7aa7b0c7-0f80-42c6-99a2-257011da2d7c"
    private static let historyFolder =
        URL(fileURLWithPath: "/Users/me/Documents/Claude/Shuttle/.superpowers/spikes/runs/p3-history")
    private static let historyDirectory = "-Users-me-Documents-Claude-Shuttle--superpowers-spikes-runs-p3-history"

    private static func fixture(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("ClaudeEngineTests/Fixtures/" + name)
    }

    private static func withProjectsRoot(_ body: (URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shuttle-ui-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent(historyDirectory, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.copyItem(at: fixture("claude-history-session.jsonl"),
                                         to: folder.appendingPathComponent(historySessionID + ".jsonl"))
        try await body(root)
    }

    private static func historyController(root: URL) async -> SessionController {
        let controller = SessionController(
            engine: ClaudeEngine(projectsRoot: root, tasksRoot: root.appendingPathComponent("no-tasks", isDirectory: true)),
            request: SessionRequest(folder: historyFolder, resumeSessionID: historySessionID))
        await controller.loadHistory()
        return controller
    }

    /// The thinking fixture replayed into a controller's model, up to the line count `keeping` returns.
    private static func streamedController(keeping count: (Int) -> Int) throws -> SessionController {
        let controller = SessionController(engine: ClaudeEngine(projectsRoot: URL(fileURLWithPath: "/nonexistent"),
                                                                tasksRoot: URL(fileURLWithPath: "/nonexistent")),
                                           request: SessionRequest(folder: URL(fileURLWithPath: "/tmp/p3")))
        let sent = try String(contentsOf: fixture("claude-partial-messages-thinking.sent.ndjson"), encoding: .utf8)
        let sentObject = try #require(try JSONSerialization.jsonObject(with: Data(sent.utf8)) as? [String: Any])
        let uuid = try #require(sentObject["uuid"] as? String)
        let id = try #require(UUID(uuidString: uuid))
        let lines = try String(contentsOf: fixture("claude-partial-messages-thinking.ndjson"), encoding: .utf8)
            .split(separator: "\n").map { Data($0.utf8) }
        var mapper = ClaudeEventMapper()
        let model = controller.model
        model.apply(.sessionStarted(id: "s", model: nil))
        model.recordUserMessage(UserMessage(id: id, text: "Think, run echo, list fruits"))
        mapper.userMessageSent(id: uuid).forEach(model.apply)
        model.apply(.userMessage(id: id, delivery: .started))
        for line in lines.prefix(count(lines.count)) { mapper.map(line: line).forEach(model.apply) }
        return controller
    }

    private static func lineTypes() throws -> [String?] {
        try String(contentsOf: fixture("claude-partial-messages-thinking.ndjson"), encoding: .utf8)
            .split(separator: "\n")
            .map { ((try JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any])?["type"] as? String }
    }

    @discardableResult
    private static func render(_ view: some View, width: CGFloat = 680) -> CGSize {
        let renderer = ImageRenderer(content: view.frame(width: width))
        renderer.proposedSize = ProposedViewSize(width: width, height: nil)
        return renderer.cgImage.map { CGSize(width: $0.width, height: $0.height) } ?? .zero
    }

    private static func host(_ view: some View) {
        let host = NSHostingView(rootView: view.frame(width: 900, height: 1_200))
        host.frame = CGRect(x: 0, y: 0, width: 900, height: 1_200)
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width > 0)
    }

    /// Each row as `ThreadView` shows it, collapsed and expanded.
    private static func renderRows(of controller: SessionController, density: ThreadDensity) {
        let model = controller.model
        let running = RunningTurn(model: model)
        let forked = ForkedPart(title: "Original", after: nil)
        for row in ThreadRows.build(model: model, density: density, offersForks: true, forked: forked) {
            switch row {
            case .user(_, let text, let attachments, let isCommand, let isQueued, let sentAt):
                for hovered in [false, true] {
                    #expect(render(UserMessageView(text: text, attachments: attachments, isCommand: isCommand,
                                                   isQueued: isQueued, sentAt: sentAt,
                                                   hover: MessageHover(isOver: hovered))).height > 0)
                }
            case .item(let item):
                let isRunning = running.itemIDs.contains(item.id)
                let isStreaming = running.streamingItemID == item.id
                for expanded in [false, true] {
                    #expect(render(itemView(item, isRunning, isStreaming, expanded)).height > 0)
                }
            case .work(_, let summary, let items, let isRunning, let startedAt):
                for expanded in [false, true] {
                    #expect(render(WorkSummaryView(summary: summary, items: items, isRunning: isRunning,
                                                   streamingItemID: running.streamingItemID, startedAt: startedAt,
                                                   folder: controller.request.folder,
                                                   expanded: expanded)).height > 0)
                }
            case .changedFiles(let turnID, let files, _):
                let availability = controller.undoAvailability(turnID: turnID)
                #expect(render(card(files, availability, folder: controller.request.folder)).height > 0)
                for file in files {
                    #expect(render(FileDiffView(change: file, rows: DiffRows.build(file.hunks)),
                                   width: 820).height > 0)
                }
            case .notice(_, let kind, let text):
                #expect(render(NoticeRowView(kind: kind, text: text)).height > 0)
            case .commandOutput(_, let text):
                #expect(render(CommandOutputView(text: text)).height > 0)
            case .taskChips(_, let chips):
                #expect(render(TaskChipsView(chips: chips, onShow: { _ in })).height > 0)
            case .session(let line):
                #expect(render(SessionLineView(line: line)).height > 0)
            case .new:
                #expect(render(NewDivider(thread: .teal)).height > 0)
            case .replyFooter(let turnID, let hasText):
                #expect(render(ReplyFooter(turnID: turnID, hover: ReplyHover(turnID: turnID),
                                           onCopy: hasText ? {} : nil, onFork: {})).height > 0)
            case .forked(let title):
                #expect(render(ForkLine(title: title, onOpen: {})).height > 0)
            }
        }
    }

    @ViewBuilder
    private static func itemView(_ item: ThreadItem, _ isRunning: Bool, _ isStreaming: Bool,
                                 _ expanded: Bool) -> some View {
        switch item {
        case .assistant(_, let text): MarkdownView(text, isStreaming: isStreaming)
        case .thinking(_, let text, let ms):
            ThinkingRowView(text: text, durationMs: ms, isStreaming: isStreaming, expanded: expanded)
        case .tool(let call, let result):
            ToolRowView(call: call, result: result, isRunning: isRunning, expanded: expanded)
        case .notice(_, let kind, let text): NoticeRowView(kind: kind, text: text)
        case .user(let message): UserMessageView(text: message.text, isQueued: false)
        case .commandOutput(_, let text): CommandOutputView(text: text)
        case .session(let line): SessionLineView(line: line)
        }
    }

    private static func card(_ files: [FileChange], _ availability: UndoAvailability?, folder: URL,
                             error: String? = nil, ranCommands: Bool = true, isUndoing: Bool = false) -> some View {
        ChangedFilesCard(files: files, folder: folder, agentName: "Fake", availability: availability,
                         ranCommands: ranCommands,
                         isUndoing: isUndoing, undoLocked: isUndoing, error: error, onUndo: {}, onOpen: { _ in })
    }

    // MARK: - History fixture

    @Test func historyThreadBuildsInEveryDensity() async throws {
        try await Self.withProjectsRoot { root in
            let controller = await Self.historyController(root: root)
            #expect(controller.model.items.count > 10)
            for density in ThreadDensity.allCases {
                let rows = ThreadRows.build(model: controller.model, density: density)
                #expect(rows.contains { if case .changedFiles = $0 { true } else { false } }, "\(density)")
                Self.renderRows(of: controller, density: density)
                Self.host(ThreadView(controller: controller, density: density))
            }
        }
    }

    @Test func historyCardsOfferUndo() async throws {
        try await Self.withProjectsRoot { root in
            let controller = await Self.historyController(root: root)
            let model = controller.model
            let cards = ThreadRows.build(model: model, density: .summary).compactMap { row -> String? in
                if case .changedFiles(let turnID, _, _) = row { turnID } else { nil }
            }
            #expect(!cards.isEmpty)
            for turnID in cards {
                #expect(controller.undoAvailability(turnID: turnID) == .available)
            }
        }
    }

    // MARK: - Streaming fixture

    @Test func streamedThreadWhileToolRuns() throws {
        let cut = try #require(try Self.lineTypes().firstIndex(of: "user"))
        let controller = try Self.streamedController { _ in cut }
        let model = controller.model
        #expect(model.isTurnRunning)
        #expect(model.items.contains { if case .tool(_, nil) = $0 { true } else { false } })
        for density in ThreadDensity.allCases {
            Self.renderRows(of: controller, density: density)
            Self.host(ThreadView(controller: controller, density: density))
        }
        let work = ThreadRows.build(model: model, density: .summary).first { $0.isRunningWork }
        guard case .work(let turnID, _, let items, true, _) = work else {
            Issue.record("expected a running work row")
            return
        }
        #expect(model.turn(id: turnID)?.startedAt != nil)
        #expect(items.contains { if case .tool(_, nil) = $0 { true } else { false } })
    }

    @Test func streamedThreadWhileTextStreams() throws {
        let cut = try #require(try Self.lineTypes().lastIndex(of: "assistant"))
        let controller = try Self.streamedController { _ in cut }
        let model = controller.model
        #expect(model.isTurnRunning)
        let running = RunningTurn(model: model)
        #expect(model.items.contains { item in
            if case .assistant(_, let text) = item { !text.isEmpty && running.itemIDs.contains(item.id) } else { false }
        })
        for density in ThreadDensity.allCases {
            Self.renderRows(of: controller, density: density)
            Self.host(ThreadView(controller: controller, density: density))
        }
    }

    @Test func streamedThreadFinished() throws {
        let controller = try Self.streamedController { $0 }
        #expect(!controller.model.isTurnRunning)
        #expect(controller.model.items.contains {
            if case .thinking(_, let text, _) = $0 { !text.isEmpty } else { false }
        })
        for density in ThreadDensity.allCases {
            Self.renderRows(of: controller, density: density)
            Self.host(ThreadView(controller: controller, density: density))
        }
    }

    // MARK: - Single views

    private static let change = FileChange(path: "/p/Sources/a.swift", isNewFile: false, hunks: [
        DiffHunk(oldStart: 3, oldLines: 3, newStart: 3, newLines: 4, lines: [
            DiffLine(kind: .context, text: "a"),
            DiffLine(kind: .removed, text: "b"),
            DiffLine(kind: .added, text: "b1"),
            DiffLine(kind: .added, text: "b2"),
            DiffLine(kind: .context, text: "c"),
        ]),
        DiffHunk(oldStart: 1, oldLines: 1, newStart: 1, newLines: 1, lines: [
            DiffLine(kind: .removed, text: "x"),
            DiffLine(kind: .added, text: "y"),
        ]),
    ])

    @Test func cardBuildsForEveryAvailability() {
        let folder = URL(fileURLWithPath: "/p")
        let states: [UndoAvailability?] = [nil, .available, .availableFromEarlierReply, .running, .noUndoPoint, .undone,
                                           .unsupported, .onlyCommands]
        for state in states {
            #expect(Self.render(Self.card([Self.change], state, folder: folder)).height > 0,
                    "\(String(describing: state))")
        }
        #expect(Self.render(Self.card([Self.change], .available, folder: folder, error: "No checkpoint",
                                      isUndoing: true)).height > 0)
    }

    @Test func taskChipsBuild() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let chips = [
            TaskChip(id: "t1", title: "swift test", startedAt: start, isCommand: true),
            TaskChip(id: "t2", title: String(repeating: "Review the whole diff carefully ", count: 12), startedAt: nil,
                     isCommand: false),
        ]
        #expect(Self.render(TaskChipsView(chips: chips, onShow: { _ in })).height > 0)
        #expect(Self.render(TaskChipsView(chips: chips, onShow: { _ in }), width: 200).height > 0)
    }

    @Test func toolRowsBuildForEveryState() {
        let call = ToolCall(id: "t", name: "Tool", kind: .command, summary: "swift test",
                            input: #"{"command":"swift test"}"#)
        let results: [ToolResult?] = [
            nil,
            ToolResult(toolCallID: "t", isError: false, text: "ok"),
            ToolResult(toolCallID: "t", isError: true, text: "exit 1"),
            ToolResult(toolCallID: "t", isError: true, text: "denied", refusedBy: .user),
        ]
        for result in results {
            for isRunning in [false, true] {
                #expect(Self.render(ToolRowView(call: call, result: result, isRunning: isRunning, expanded: true))
                    .height > 0)
            }
        }
    }

    @Test func aRefusedCallSaysWhoRefusedIt() {
        func label(_ refuser: Refuser) -> String { ToolRowView.refusal(by: refuser, agentName: "Codex") }
        #expect([Refuser.user, .agent, .hook, .unknown].map(label) == [
            "You denied this", "Refused by Codex", "Refused by a hook", "Declined",
        ])
    }

    @Test func toolRowShowsASummaryOnlyWhenItAddsToTheName() {
        func shown(_ name: String, _ summary: String) -> String? {
            ToolRowView.shownSummary(of: ToolCall(id: "t", name: name, kind: .other, summary: summary))
        }
        #expect(shown("ToolSearch", "ToolSearch") == nil)
        #expect(shown("Read", "") == nil)
        #expect(shown("Bash", "swift test") == "swift test")
    }

    @Test func noticesBuildForEveryKind() {
        for kind in [NoticeKind.interrupted, .permissionDenied, .compacted, .refused, .toolServer, .modelSwitched,
                     .warning] {
            #expect(Self.render(NoticeRowView(kind: kind, text: "Stopped")).height > 0)
        }
        let plain = Self.render(NoticeRowView(kind: .reviewBlocked(canAllow: false), text: "Blocked")).height
        let withButton = Self.render(NoticeRowView(kind: .reviewBlocked(canAllow: true), text: "Blocked")).height
        #expect(withButton > plain)
    }

    // MARK: - Diff rows

    @Test func diffRowsNumberOldAndNewLinesInHunkOrder() {
        let rows = DiffRows.build(Self.change.hunks)
        #expect(rows.map(\.kind) == [.hunk, .context, .removed, .added, .added, .context, .hunk, .removed, .added])
        #expect(rows.map(\.oldNumber) == [nil, 3, 4, nil, nil, 5, nil, 1, nil])
        #expect(rows.map(\.newNumber) == [nil, 3, nil, 4, 5, 6, nil, nil, 1])
        #expect(rows[0].text == "@@ -3,3 +3,4 @@")
        #expect(rows[6].text == "@@ -1,1 +1,1 @@")
        #expect(rows.map(\.id) == Array(0..<rows.count))
    }

    @Test func hugeNewFileStaysCapped() {
        let lines = (0..<100_000).map { DiffLine(kind: .added, text: "line \($0)") }
        let file = FileChange(path: "/p/big.txt", isNewFile: true,
                              hunks: [DiffHunk(oldStart: 0, oldLines: 0, newStart: 1, newLines: 100_000, lines: lines)])
        let rows = DiffRows.build(file.hunks)
        #expect(rows.count == 100_001)
        #expect(rows.last?.newNumber == 100_000)
        #expect(DiffRows.lineCap < rows.count)
        Self.host(FileDiffView(change: file, rows: rows))
    }

    // MARK: - Streaming and scrolling

    private static func runningModel(_ events: [EngineEvent]) -> SessionModel {
        let model = SessionModel(now: { Date(timeIntervalSince1970: 0) })
        let id = UUID()
        model.apply(.sessionStarted(id: "s", model: nil))
        model.recordUserMessage(UserMessage(id: id, text: "Go"))
        model.apply(.turnStarted(.user))
        model.apply(.userMessage(id: id, delivery: .started))
        events.forEach(model.apply)
        return model
    }

    private static let editCall = ToolCall(id: "e1", name: "Tool", kind: .edit, summary: "a.swift",
                                           filePath: "/p/Sources/a.swift")
    private static let editEvents: [EngineEvent] = [
        .toolCall(editCall),
        .toolResult(ToolResult(toolCallID: "e1", isError: false, text: "ok", fileChange: change)),
    ]

    @Test func onlyTheRunningTurnsOpenItemStreams() {
        let model = Self.runningModel([.assistantText(messageID: "m0#0", text: "Looking")] + Self.editEvents
            + [.thinking(id: "m1#0", text: "Hmm", durationMs: nil), .assistantText(messageID: "m2#0", text: "Do")])
        let running = RunningTurn(model: model)
        #expect(running.streamingItemID == ThreadItem.assistant(id: "m2#0", text: "").id)
        #expect(running.itemIDs.contains("assistant-m0#0"))

        let toolLast = Self.runningModel([.assistantText(messageID: "m0#0", text: "Looking"),
                                          .toolCall(Self.editCall)])
        #expect(RunningTurn(model: toolLast).streamingItemID == nil)

        let thinkingLast = Self.runningModel(Self.editEvents + [.thinking(id: "m3#0", text: "Hmm", durationMs: nil)])
        #expect(RunningTurn(model: thinkingLast).streamingItemID
            == ThreadItem.thinking(id: "m3#0", text: "", durationMs: nil).id)

        model.apply(.turnFinished(TurnUsage(inputTokens: 1, outputTokens: 1, cacheCreationTokens: 0,
                                            cacheReadTokens: 0, durationMs: 1_000, outcome: .completed)))
        #expect(RunningTurn(model: model).streamingItemID == nil)
        #expect(RunningTurn(model: model).itemIDs.isEmpty)
    }

    @Test func scrollTriggerFollowsTextStreamingAboveACard() {
        let model = Self.runningModel(Self.editEvents + [.assistantText(messageID: "m1#0", text: "Do")])
        func trigger() -> ScrollTrigger {
            let rows = ThreadRows.build(model: model, density: .summary)
            return ScrollTrigger(rows: rows, model: model, running: RunningTurn(model: model))
        }
        let rows = ThreadRows.build(model: model, density: .summary)
        guard case .changedFiles = rows.last else {
            Issue.record("expected the card last, got \(rows)")
            return
        }
        let before = trigger()
        model.apply(.assistantText(messageID: "m1#0", text: "Done, and more text"))
        #expect(trigger() != before)
        let grown = trigger()
        model.apply(.thinking(id: "m2#0", text: "Next", durationMs: nil))
        #expect(trigger() != grown)
    }

    @Test func scrollTriggerFollowsToolsAndSecondFiles() {
        let model = Self.runningModel(Self.editEvents)
        func trigger(_ density: ThreadDensity) -> ScrollTrigger {
            ScrollTrigger(rows: ThreadRows.build(model: model, density: density), model: model,
                          running: RunningTurn(model: model))
        }
        let secondCall = ToolCall(id: "e2", name: "Tool", kind: .edit, summary: "b.swift", filePath: "/p/b.swift")
        var before = ThreadDensity.allCases.map(trigger)
        model.apply(.toolCall(secondCall))
        #expect(ThreadDensity.allCases.map(trigger).enumerated().allSatisfy { $0.element != before[$0.offset] })
        before = ThreadDensity.allCases.map(trigger)
        let second = FileChange(path: "/p/b.swift", isNewFile: true, hunks: [
            DiffHunk(oldStart: 0, oldLines: 0, newStart: 1, newLines: 1, lines: [DiffLine(kind: .added, text: "b")]),
        ])
        model.apply(.toolResult(ToolResult(toolCallID: "e2", isError: false, text: "ok", fileChange: second)))
        #expect(ThreadDensity.allCases.map(trigger).enumerated().allSatisfy { $0.element != before[$0.offset] })
    }

    // MARK: - Following

    private static func metrics(content: CGFloat = 1_400, container: CGFloat = 600, offset: CGFloat) -> ScrollMetrics {
        ScrollMetrics(contentHeight: content, containerHeight: container, offset: offset,
                      distanceFromBottom: content - offset - container)
    }

    /// Returns whether the thread should scroll to its end after the reader's own movement.
    private static func readerMoves(_ follow: inout ScrollFollow, from old: ScrollMetrics,
                                    to new: ScrollMetrics) -> Bool {
        follow.readerScrolled(.moved(by: new.offset - old.offset, distanceFromBottom: new.distanceFromBottom))
        return follow.scrolled(to: new)
    }

    /// A reader scroll from the end (offset 800 of 1 400 in 600) to `offset`.
    private static func scrolledUp(to offset: CGFloat) -> ScrollFollow {
        var follow = ScrollFollow()
        _ = readerMoves(&follow, from: metrics(offset: 800), to: metrics(offset: offset))
        follow.readerScrolled(.ended)
        return follow
    }

    @Test func sendFollowsAgainAndScrollsToTheEnd() {
        var follow = Self.scrolledUp(to: 200)
        #expect(!follow.isFollowing)
        follow.readerFollows()
        #expect(follow.isFollowing)
        let scrolls = follow.scrolled(to: Self.metrics(content: 1_500, offset: 200))
        #expect(scrolls)
    }

    @Test func viewportChangesWhileFollowingKeepFollowing() {
        var follow = ScrollFollow()
        let shorter = Self.metrics(container: 380, offset: 800)
        let afterShrinking = follow.scrolled(to: shorter)
        let offsetAlone = follow.scrolled(to: Self.metrics(container: 380, offset: 790))
        #expect(afterShrinking && offsetAlone && follow.isFollowing)

        _ = follow.scrolled(to: Self.metrics(container: 380, offset: 1_020))
        let taller = Self.metrics(offset: 1_020)
        let afterGrowing = follow.scrolled(to: taller)
        let clamped = follow.scrolled(to: Self.metrics(offset: 800))
        #expect(!afterGrowing && !clamped && follow.isFollowing)
    }

    @Test func contentGrowthWhileFollowingKeepsFollowing() {
        var follow = ScrollFollow()
        let grown = Self.metrics(content: 2_000, offset: 800)
        let afterGrowth = follow.scrolled(to: grown)
        let afterCorrection = follow.scrolled(to: Self.metrics(content: 1_900, offset: 560))
        #expect(afterGrowth && afterCorrection && follow.isFollowing)
    }

    @Test func anyUpwardScrollByTheReaderStopsFollowing() {
        var follow = ScrollFollow()
        let scrolls = Self.readerMoves(&follow, from: Self.metrics(offset: 800), to: Self.metrics(offset: 790))
        #expect(!scrolls && !follow.isFollowing)

        var growing = ScrollFollow()
        let upWhileGrowing = Self.readerMoves(&growing, from: Self.metrics(offset: 800),
                                              to: Self.metrics(content: 1_450, offset: 790))
        growing.readerScrolled(.ended)
        let laterGrowth = growing.scrolled(to: Self.metrics(content: 1_500, offset: 790))
        #expect(!upWhileGrowing && !laterGrowth && !growing.isFollowing)
    }

    @Test func settlingBackFromBeyondTheEndKeepsFollowing() {
        var follow = ScrollFollow()
        _ = Self.readerMoves(&follow, from: Self.metrics(offset: 800), to: Self.metrics(offset: 830))
        _ = Self.readerMoves(&follow, from: Self.metrics(offset: 830), to: Self.metrics(offset: 800))
        #expect(follow.isFollowing)
    }

    @Test func onlyTheReaderScrollingBackDownFollowsAgain() {
        var follow = Self.scrolledUp(to: 300)
        let notByTheReader = follow.scrolled(to: Self.metrics(offset: 750))
        #expect(!notByTheReader && !follow.isFollowing)
        let stillFar = Self.readerMoves(&follow, from: Self.metrics(offset: 300), to: Self.metrics(offset: 600))
        #expect(!stillFar && !follow.isFollowing)
        let near = Self.readerMoves(&follow, from: Self.metrics(offset: 600), to: Self.metrics(offset: 700))
        #expect(near && follow.isFollowing)
    }

    @Test func aReaderScrollThatEndsAtTheEndFollowsAgain() {
        var follow = Self.scrolledUp(to: 790)
        let clamped = follow.scrolled(to: Self.metrics(container: 610, offset: 790))
        #expect(!clamped && !follow.isFollowing)
        follow.readerScrolled(.ended)
        #expect(follow.isFollowing)

        var above = Self.scrolledUp(to: 790)
        above.readerScrolled(.ended)
        #expect(!above.isFollowing)
    }

    @Test func expandingARowNeverScrollsAndStopsFollowing() {
        var follow = ScrollFollow()
        let toggle = follow.readerToggledRow(expanding: true)
        #expect(!follow.isFollowing)
        let scrolls = follow.scrolled(to: Self.metrics(content: 1_700, offset: 800))
        follow.toggleSettled(toggle)
        #expect(!scrolls && !follow.isFollowing)
    }

    @Test func expandingARowThatEndsInViewKeepsFollowing() {
        var follow = ScrollFollow()
        _ = follow.scrolled(to: Self.metrics(content: 300, offset: 0))
        let toggle = follow.readerToggledRow(expanding: true)
        let scrolls = follow.scrolled(to: Self.metrics(content: 500, offset: 0))
        follow.toggleSettled(toggle)
        #expect(!scrolls && follow.isFollowing)
    }

    @Test func collapsingARowWhileFollowingKeepsFollowing() {
        var follow = ScrollFollow()
        _ = follow.readerToggledRow(expanding: false)
        #expect(follow.isFollowing)
        let leftAbove = follow.scrolled(to: Self.metrics(content: 1_200, offset: 570))
        #expect(leftAbove)
    }

    @Test func expandingThenCollapsingQuicklyKeepsFollowing() {
        var follow = ScrollFollow()
        let expand = follow.readerToggledRow(expanding: true)
        let collapse = follow.readerToggledRow(expanding: false)
        follow.toggleSettled(expand)
        follow.toggleSettled(collapse)
        #expect(follow.isFollowing)
    }

    @Test func collapsingAtTheEndAfterAnExpandFollowsAgain() {
        var follow = ScrollFollow()
        let expand = follow.readerToggledRow(expanding: true)
        _ = follow.scrolled(to: Self.metrics(content: 1_600, offset: 800))
        follow.toggleSettled(expand)
        #expect(!follow.isFollowing)
        let collapse = follow.readerToggledRow(expanding: false)
        _ = follow.scrolled(to: Self.metrics(offset: 800))
        follow.toggleSettled(collapse)
        #expect(follow.isFollowing)
    }

    @Test func collapsingFarFromTheEndDoesNotFollow() {
        var follow = Self.scrolledUp(to: 300)
        let toggle = follow.readerToggledRow(expanding: false)
        _ = follow.scrolled(to: Self.metrics(content: 1_300, offset: 300))
        follow.toggleSettled(toggle)
        #expect(!follow.isFollowing)
    }

    @Test func onlyTheLastToggleSettles() {
        var follow = ScrollFollow()
        _ = follow.scrolled(to: Self.metrics(content: 300, offset: 0))
        let first = follow.readerToggledRow(expanding: true)
        let second = follow.readerToggledRow(expanding: true)
        follow.toggleSettled(first)
        #expect(!follow.isFollowing)
        follow.toggleSettled(second)
        #expect(follow.isFollowing)
    }

    @Test func scrollThrottleNeverPostponesAPendingScroll() {
        var throttle = ScrollThrottle()
        let answers = [throttle.request(), throttle.request(), throttle.request()]
        #expect(answers == [true, false, false])
        let afterAWait = [throttle.fired(), throttle.request(), throttle.fired()]
        #expect(afterAWait == [true, true, false])

        throttle.wait()
        let duringAKey = [throttle.request()]
        throttle.wait()
        let ends = [throttle.fired(), throttle.fired()]
        #expect(duringAKey == [false] && ends == [false, true])
    }

    // MARK: - Copy

    @Test func undoConfirmationText() {
        let folder = URL(fileURLWithPath: "/p")
        func plan(_ changed: [String], isKnown: Bool, mustAsk: Bool) -> UndoPlan {
            UndoPlan(turnID: "turn-1", files: ["/p/a.swift"], changedSince: changed, isKnown: isKnown,
                     mustAsk: mustAsk, error: nil, turnCount: 1)
        }
        let unknown = "Shuttle can't tell whether these files changed since. "
            + "Restore them to how they were before this reply?"
        #expect(UndoFlow.confirmation(for: plan(["/p/a.swift", "/p/Sources/b.swift"], isKnown: true, mustAsk: true),
                                      folder: folder)
            == "These files changed after this reply: a.swift, Sources/b.swift. Undo restores them too.")
        #expect(UndoFlow.confirmation(for: plan([], isKnown: false, mustAsk: true), folder: folder) == unknown)
        #expect(UndoFlow.confirmation(for: plan(["/p/Sources/b.swift", "/p/c.swift"], isKnown: false, mustAsk: true),
                                      folder: folder)
            == "Shuttle can't tell whether this reply's files changed since. "
            + "Later replies also changed: Sources/b.swift, c.swift. Undo restores them too.")
        let anchored = UndoPlan(turnID: "turn-2", files: ["/p/a.swift", "/p/Sources/b.swift"], changedSince: [],
                                isKnown: true, mustAsk: true, error: nil, turnCount: 2, anchorTurnID: "turn-1")
        #expect(UndoFlow.confirmation(for: anchored, folder: folder)
            == "Undo restores these files: a.swift, Sources/b.swift. "
            + "This also restores files the reply before it changed.")
        #expect(UndoFlow.confirmation(for: plan([], isKnown: true, mustAsk: false), folder: folder)
            == "Restore these files to how they were before this reply?")
    }

    @Test func anchoredUndoConfirmationNamesFilesChangedSince() {
        let folder = URL(fileURLWithPath: "/p")
        func anchored(_ changed: [String], isKnown: Bool) -> UndoPlan {
            UndoPlan(turnID: "turn-2", files: ["/p/a.swift", "/p/Sources/b.swift"], changedSince: changed,
                     isKnown: isKnown, mustAsk: true, error: nil, turnCount: 2, anchorTurnID: "turn-1")
        }
        let restores = "Undo restores these files: a.swift, Sources/b.swift. "
            + "This also restores files the reply before it changed."
        #expect(UndoFlow.confirmation(for: anchored(["/p/Sources/b.swift"], isKnown: true), folder: folder)
            == restores + " These changed after this reply: Sources/b.swift.")
        #expect(UndoFlow.confirmation(for: anchored([], isKnown: false), folder: folder)
            == restores + " Shuttle can't tell whether they changed since.")
        #expect(UndoFlow.confirmation(for: anchored(["/p/Sources/b.swift"], isKnown: false), folder: folder)
            == restores + " Shuttle can't tell whether they changed since. Later replies changed: Sources/b.swift.")
    }

    @Test func agentLinesNameTheEngine() {
        func lines(_ availability: UndoAvailability) -> [String] {
            ChangedFilesCard(files: [Self.change], folder: URL(fileURLWithPath: "/p"), agentName: "Fake",
                             availability: availability, ranCommands: false, isUndoing: false, undoLocked: false,
                             error: nil, onUndo: {}, onOpen: { _ in }).footnoteLines.map(\.text)
        }
        #expect(lines(.availableFromEarlierReply)
            == ["Fake started this reply, so Undo also restores files the reply before it changed."])
        #expect(lines(.noUndoPoint) == ["Fake started this reply before any message of yours, so it can't be undone."])
        #expect(lines(.available) == [])
    }

    @Test func theCardTellsCommandsFromEdits() {
        let command = FileChange(path: "/p/b.swift", isNewFile: false, isFromCommand: true, hunks: [],
                                 lineCount: .unknown)
        let scratch = FileChange(path: "/tmp/rig/x.sh", isNewFile: true, hunks: [])
        func card(_ files: [FileChange], _ availability: UndoAvailability?, folder: String = "/p") -> ChangedFilesCard {
            ChangedFilesCard(files: files, folder: URL(fileURLWithPath: folder), agentName: "Fake",
                             availability: availability, ranCommands: true, isUndoing: false, undoLocked: false,
                             error: nil, onUndo: {}, onOpen: { _ in })
        }
        let deleted = FileChange(path: "/p/old.swift", isNewFile: false, isDeleted: true, hunks: [])
        #expect(card([scratch, deleted, Self.change, command], .available).orderedFiles
            == [Self.change, command, deleted, scratch])
        #expect(card([scratch, command], .available, folder: "/tmp/rig").orderedFiles == [scratch, command])
        #expect(card([Self.change], .available).footnoteLines.map(\.text)
            == ["Changes made by commands to other files aren't undone."])
        #expect(card([Self.change, command], .available).footnoteLines.map(\.text)
            == ["Undo doesn't restore files changed by commands (terminal icon)."])
        #expect(card([command], .onlyCommands).footnoteLines.map(\.text)
            == ["Commands made these changes, so they can't be undone here."])
        #expect(!card([command], .onlyCommands).offersUndo && card([command], nil).footnoteLines.isEmpty)
    }

    @Test func aLongListOfChangedFilesIsFolded() async throws {
        func card(_ count: Int) -> ChangedFilesCard {
            let files = (1...count).map { number in
                FileChange(path: "/p/f\(number).swift", isNewFile: false, hunks: [],
                           lineCount: .totals(added: 400, removed: number))
            }
            return ChangedFilesCard(files: files, folder: URL(fileURLWithPath: "/p"), agentName: "Fake",
                                    availability: nil, ranCommands: false, isUndoing: false, undoLocked: false,
                                    error: nil, onUndo: {}, onOpen: { _ in })
        }
        #expect(card(4).shownFiles(all: false).count == 4)
        #expect(card(47).shownFiles(all: false).map(\.path) == ["/p/f1.swift", "/p/f2.swift", "/p/f3.swift"])
        #expect(card(47).shownFiles(all: true).count == 47)
        #expect(Self.render(card(47)).height < Self.render(card(6)).height + 1)
        let host = NSHostingView(rootView: card(5).frame(width: 600))
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        let texts = try await AccessibilityText.read(in: host)
        #expect(texts.contains("Show 2 more") && texts.contains("2,000 added, 15 removed"), "\(texts)")
    }

    @Test func workingLine() {
        #expect(WorkSummaryView.workingLine(tool: "swift test", elapsedMs: 12_000) == "Working · swift test · 12s")
        #expect(WorkSummaryView.workingLine(tool: nil, elapsedMs: 12_000) == "Working · 12s")
        #expect(WorkSummaryView.workingLine(tool: nil, elapsedMs: nil) == "Working…")
    }

    /// Each reading of the clock is later than the last, so two readings can't pass for one start.
    @Test func footerAndWorkRowCountFromTheTurnsStart() throws {
        let clock = Mutex(Date(timeIntervalSince1970: 1_000))
        let model = SessionModel(now: { clock.withLock { $0 += 60; return $0 } })
        #expect(RunningTurn(model: model).startedAt == nil)
        let id = UUID()
        model.apply(.sessionStarted(id: "s", model: nil))
        model.recordUserMessage(UserMessage(id: id, text: "Go"))
        model.apply(.turnStarted(.user))
        model.apply(.userMessage(id: id, delivery: .started))
        let start = try #require(model.turns.last?.startedAt)
        for density in ThreadDensity.allCases {
            #expect(ThreadRows.build(model: model, density: density).filter(\.isRunningWork).isEmpty)
        }
        #expect(RunningTurn(model: model).startedAt == start)

        model.apply(.toolCall(Self.editCall))
        #expect(RunningTurn(model: model).startedAt == start)
        let starts = ThreadRows.build(model: model, density: .summary).compactMap { row in
            if case .work(_, _, _, true, let startedAt) = row { startedAt } else { nil }
        }
        #expect(starts == [start])

        model.apply(.turnFinished(TurnUsage(inputTokens: 1, outputTokens: 1, cacheCreationTokens: 0,
                                            cacheReadTokens: 0, durationMs: 1_000, outcome: .completed)))
        #expect(RunningTurn(model: model).startedAt == nil)
    }

    @Test(arguments: ThreadDensity.allCases) func footerShowsTheElapsedTime(density: ThreadDensity) async throws {
        let start = Date().addingTimeInterval(-3_725)
        let controller = SessionController(engine: ClaudeEngine(projectsRoot: URL(fileURLWithPath: "/nonexistent"),
                                                                tasksRoot: URL(fileURLWithPath: "/nonexistent")),
                                           request: SessionRequest(folder: URL(fileURLWithPath: "/tmp/p3")),
                                           now: { start })
        controller.model.apply(.turnStarted(.agent))
        let host = NSHostingView(rootView: ThreadView(controller: controller, density: density))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let texts = try await AccessibilityText.read(in: host)
        #expect(texts.contains("Working · 1h 2m"), "\(texts)")
    }

    // MARK: - The working pill

    private static func shown(_ density: ThreadDensity = .summary) -> (model: SessionModel, window: NSWindow) {
        let controller = SessionController(engine: ClaudeEngine(projectsRoot: URL(fileURLWithPath: "/nonexistent"),
                                                                tasksRoot: URL(fileURLWithPath: "/nonexistent")),
                                           request: SessionRequest(folder: URL(fileURLWithPath: "/tmp/p3")))
        controller.model.apply(.turnStarted(.agent))
        controller.model.apply(.toolCall(ToolCall(id: "c1", name: "Run", kind: .command, summary: "swift test")))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ThreadView(controller: controller, density: density)
            .environment(\._accessibilityReduceMotion, false))
        window.orderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return (controller.model, window)
    }

    private static func weaves(in view: NSView) -> [WeaveLayerView] {
        (view as? WeaveLayerView).map { [$0] } ?? view.subviews.flatMap(weaves)
    }

    private static func isWeaving(_ view: WeaveLayerView) -> Bool {
        view.drawnLayers.allSatisfy { $0.animation(forKey: "loop") != nil }
    }

    private static func names(_ step: String) -> ([String]) -> Bool { { $0.contains { $0.contains(step) } } }

    @Test func aRunningRowLearnsThatItWaits() async throws {
        let (model, window) = Self.shown()
        defer { window.close() }
        let view = try #require(window.contentView)
        #expect(Self.names("swift test")(try await AccessibilityText.read(in: view, until: Self.names("swift test"))))
        let weave = try #require(Self.weaves(in: view).first)
        #expect(Self.isWeaving(weave))

        model.apply(.approvalRequested(ApprovalRequest(
            id: "r", toolCallID: "c1",
            kind: .tool(name: "Run", summary: "swift test", detail: nil, sessionRule: nil, switchMode: nil))))
        let waiting = try await AccessibilityText.read(in: view, until: Self.names("Waiting for you"))
        #expect(Self.names("Waiting for you")(waiting) && !Self.names("swift test")(waiting), "\(waiting)")
        #expect(Self.weaves(in: view).first === weave && !Self.isWeaving(weave))

        model.apply(.approvalWithdrawn(id: "r"))
        let again = try await AccessibilityText.read(in: view, until: Self.names("swift test"))
        #expect(Self.names("swift test")(again) && !Self.names("Waiting for you")(again), "\(again)")
        #expect(Self.isWeaving(weave))
    }

    @Test func thePillEndsAsQuietText() async throws {
        let (model, window) = Self.shown()
        defer { window.close() }
        let view = try #require(window.contentView)
        #expect(try await AccessibilityText.press("Working · swift test", in: view))
        model.apply(.toolResult(ToolResult(toolCallID: "c1", isError: false, text: "All of them passed")))
        #expect(try await AccessibilityText.press("Run, swift test", in: view))
        let opened = try await AccessibilityText.read(in: view, until: Self.names("All of them passed"))
        #expect(opened.contains("Expanded") && Self.names("All of them passed")(opened), "\(opened)")
        #expect(Self.weaves(in: view).count == 1)

        model.apply(.turnFinished(TurnUsage(inputTokens: 1, outputTokens: 1, cacheCreationTokens: 0,
                                            cacheReadTokens: 0, durationMs: 5_000, outcome: .completed)))
        let ended = try await AccessibilityText.read(in: view, until: Self.names("Worked 5s"))
        #expect(ended.contains("Worked 5s · 1 command"), "\(ended)")
        #expect(ended.contains("Expanded") && Self.names("All of them passed")(ended), "\(ended)")
        #expect(Self.weaves(in: view).isEmpty)
    }

    @Test func theChevronOfAnOpenPillClosesIt() async throws {
        let (_, window) = Self.shown()
        defer { window.close() }
        let view = try #require(window.contentView)
        #expect(try await AccessibilityText.press("Working · swift test", in: view))
        try await Task.sleep(for: .milliseconds(500))
        let frames = try await AccessibilityText.frames(in: view) { $0.contains("Expanded") }
        let button = try #require(frames.first { $0.text == "Working · swift test" }?.frame)
        let steps = try #require(frames.first { $0.text.contains("Run") }?.frame)
        #expect(button.minY > steps.maxY, "the steps open below the label: \(button), \(steps)")
        let chevron = NSPoint(x: steps.maxX - 8, y: button.midY)
        await window.click(at: window.convertPoint(fromScreen: chevron))
        let closed = try await AccessibilityText.read(in: view) { $0.contains("Collapsed") }
        #expect(closed.contains("Collapsed"), "\(closed)")
    }

    @Test(arguments: [ThreadDensity.full, .answersOnly]) func otherDensitiesHaveOnePill(density: ThreadDensity) async throws {
        let (model, window) = Self.shown(density)
        defer { window.close() }
        let view = try #require(window.contentView)
        let texts = try await AccessibilityText.read(in: view, until: Self.names("Working"))
        let line = try #require(texts.first { $0.hasPrefix("Working") }, "\(texts)")
        #expect(Self.weaves(in: view).count == 1)
        #expect(try await !AccessibilityText.press(line, in: view))

        model.apply(.approvalRequested(ApprovalRequest(id: "r", toolCallID: "c1", kind: .questions([]))))
        let waiting = try await AccessibilityText.read(in: view, until: Self.names("Waiting for you"))
        #expect(Self.names("Waiting for you")(waiting), "\(waiting)")
    }

    @Test func workingLineShowsFilesRelativeToTheFolder() {
        let folder = URL(fileURLWithPath: "/Users/me/p3-window")
        let edit = ToolCall(id: "e", name: "Edit", kind: .edit, summary: "/Users/me/p3-window/docs/notes.md",
                            filePath: "/Users/me/p3-window/docs/notes.md")
        let read = ToolCall(id: "r", name: "Read", kind: .read, summary: "/Users/me/elsewhere/a.txt",
                            filePath: "/Users/me/elsewhere/a.txt")
        let command = ToolCall(id: "c", name: "Bash", kind: .command, summary: "cat /Users/me/p3-window/notes.md")
        let done = ToolResult(toolCallID: "x", isError: false)
        #expect(WorkSummaryView.currentTool(in: [.tool(call: edit, result: nil)], folder: folder) == "docs/notes.md")
        #expect(WorkSummaryView.currentTool(in: [.tool(call: command, result: done), .tool(call: edit, result: done)], folder: folder)
            == "docs/notes.md")
        #expect(WorkSummaryView.currentTool(in: [.tool(call: read, result: nil)], folder: folder)
            == ("/Users/me/elsewhere/a.txt" as NSString).abbreviatingWithTildeInPath)
        #expect(WorkSummaryView.currentTool(in: [.tool(call: command, result: nil)], folder: folder)
            == "cat /Users/me/p3-window/notes.md")
    }

    @Test func pathsRelativeToFolder() {
        let folder = URL(fileURLWithPath: "/p/project")
        #expect(FilePaths.display("/p/project/Sources/a.swift", in: folder) == "Sources/a.swift")
        #expect(FilePaths.parent(of: "/p/project/Sources/a.swift", in: folder) == "Sources")
        #expect(FilePaths.parent(of: "/p/project/a.swift", in: folder) == "")
        #expect(FilePaths.display("/elsewhere/b.swift", in: folder) == "/elsewhere/b.swift")
    }
}
