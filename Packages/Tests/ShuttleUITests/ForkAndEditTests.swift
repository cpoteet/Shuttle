import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ShuttleUI

private struct NoSession: LocalizedError { var errorDescription: String? { "It would not open." } }

/// Never opens; `history` is what a saved session holds.
private struct SavedEngine: AgentEngine {
    var history: [HistoryEntry] = []

    var descriptor: EngineDescriptor {
        EngineDescriptor(id: EngineID(rawValue: "saved"), displayName: "Agent", cliName: "agent",
                         capabilities: EngineCapabilities(
                            acceptsInputMidTurn: true, canInterrupt: true, canStopTasks: true, changesModelInPlace: true,
                            changesEffortInPlace: true, canUndoFiles: true, permissionModes: [], supportsFastMode: false,
                            attachmentKinds: [], addsFoldersInPlace: false, canGoBack: true), bundledCatalog: .empty)
    }
    func availability() async -> EngineAvailability { .missing(cliName: "agent") }
    func open(_ request: SessionRequest) async throws -> any LiveSession { throw NoSession() }
    func sessions(in folders: [URL]) async throws -> [SessionSummary] { [] }
    func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry] { history }
    func deleteSession(_ sessionID: String, in folder: URL) async throws {}
    func historyDirectories(for folder: URL) -> [URL] { [] }
    func transcript(_ output: TaskOutput) async throws -> [HistoryEntry] { [] }
    func catalog(in folder: URL) async throws -> EngineCatalog { .empty }
}

@MainActor
@Suite struct ForkAndEditTests {
    private static let ids = (1...3).map { UUID(uuidString: "00000000-0000-0000-0000-00000000000\($0)")! }
    private static let folder = URL(fileURLWithPath: "/tmp/project")

    private static func ended() -> EngineEvent {
        .turnFinished(TurnUsage(inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0,
                                durationMs: 5, outcome: .completed))
    }

    private static func turn(_ id: UUID, _ text: String, _ reply: String, edits path: String? = nil) -> [HistoryEntry] {
        var events: [EngineEvent] = [.turnStarted(.user), .userMessage(id: id, delivery: .started)]
        if let path {
            events += [.toolCall(ToolCall(id: text, name: "Edit", kind: .edit, summary: path, filePath: path)),
                       .toolResult(ToolResult(toolCallID: text, isError: false,
                                              fileChange: FileChange(path: path, isNewFile: false, hunks: [])))]
        }
        events += [.assistantText(messageID: "r" + text, text: reply), ended()]
        return [.userMessage(UserMessage(id: id, text: text, sentAt: Date(timeIntervalSince1970: 1_798_400_000)))]
            + events.map(HistoryEntry.event)
    }

    private static let history = turn(ids[0], "Add a parser for this", "I added a parser in Parser.swift.")
        + turn(ids[1], "Use the one we have", "Switched to the existing parser.", edits: "/tmp/project/Parser.swift")
        + turn(ids[2], "And test it", "Three tests pass.")

    private static func controller() async -> SessionController {
        let controller = SessionController(engine: SavedEngine(history: history),
                                           request: SessionRequest(folder: folder, resumeSessionID: "s"))
        await controller.loadHistory()
        return controller
    }

    private static func ids(_ rows: [ThreadRow]) -> [String] {
        rows.map { row in
            switch row {
            case .user(_, let text, _, _, _, _): text
            case .replyFooter(let turnID, _): "footer " + turnID
            case .forked: "forked"
            case .item(.assistant(_, let text)): text
            case .work: "work"
            case .changedFiles: "files"
            default: "other"
            }
        }
    }

    // MARK: - Rows

    @Test func everyReplyEndsWithItsFooter() async {
        let model = await Self.controller().model
        let rows = ThreadRows.build(model: model, density: .summary, offersForks: true)
        #expect(Self.ids(rows).filter { !["work", "files"].contains($0) } == [
            "Add a parser for this", "I added a parser in Parser.swift.", "footer turn-1",
            "Use the one we have", "Switched to the existing parser.", "footer turn-2",
            "And test it", "Three tests pass.", "footer turn-3",
        ])
        #expect(Self.ids(rows).contains("files"))
        #expect(rows.replyFooters(openedBy: Set(Self.ids))["assistant-rAnd test it"] == "turn-3" && rows.replyFooters(openedBy: Set(Self.ids))["files-turn-2"] == "turn-2")
        #expect(rows.replyFooters(openedBy: Set(Self.ids))["reply-turn-1"] == "turn-1" && rows.replyFooters(openedBy: Set(Self.ids))[Self.ids[0].uuidString] == nil)
        #expect(!ThreadRows.build(model: model, density: .summary).contains { $0.id.hasPrefix("reply-") })
    }

    @Test func aRunningReplyHasNoFooterYetAndTheOneBeforeKeepsIts() async {
        let model = await Self.controller().model
        model.recordUserMessage(UserMessage(text: "More"))
        #expect(Self.ids(ThreadRows.build(model: model, density: .summary, offersForks: true)).contains("footer turn-3"))
        model.apply(.turnStarted(.user))
        model.apply(.assistantText(messageID: "now", text: "Working on it"))
        let rows = Self.ids(ThreadRows.build(model: model, density: .summary, offersForks: true))
        #expect(rows.contains("footer turn-3") && !rows.contains("footer turn-4"))
    }

    @Test func whatTheAgentAddsByItselfBelongsToTheReplyBefore() async {
        let model = await Self.controller().model
        model.apply(.turnStarted(.agent))
        model.apply(.assistantText(messageID: "task", text: "The task ended"))
        model.apply(Self.ended())
        let forked = ForkedPart(title: "Original", after: Self.ids[2])
        let rows = Self.ids(ThreadRows.build(model: model, density: .summary, offersForks: true, forked: forked))
        #expect(rows.suffix(5) == ["And test it", "Three tests pass.", "The task ended", "footer turn-4", "forked"])
    }

    @Test func copyingAReplyTakesItsLastText() async {
        let model = await Self.controller().model
        #expect(model.replyText(endingWith: "turn-2") == "Switched to the existing parser.")
        model.apply(.turnStarted(.agent))
        model.apply(Self.ended())
        #expect(model.replyText(endingWith: "turn-4") == "Three tests pass.")
        model.recordUserMessage(UserMessage(text: "Stop"))
        model.apply(.turnStarted(.user))
        model.apply(.notice(id: "n", kind: .interrupted, text: "Stopped"))
        model.apply(Self.ended())
        #expect(model.replyText(endingWith: "turn-5") == nil)
        let rows = ThreadRows.build(model: model, density: .summary, offersForks: true)
        #expect(rows.contains(.replyFooter(turnID: "turn-3", hasText: true)))
        #expect(rows.contains(.replyFooter(turnID: "turn-5", hasText: false)))
    }

    @Test(.timeLimit(.minutes(1)))
    func aReplysIconsShowOnlyWhileThePointerIsOverIt() async throws {
        let hover = ReplyHover()
        let host = NSHostingView(rootView: ReplyFooter(turnID: "t", hover: hover, onCopy: {}, onFork: {})
            .padding(.top, 20).frame(width: 300))
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        func isBlank() async throws -> Bool {
            try await Task.sleep(for: .milliseconds(50))
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return !(0..<bitmap.pixelsWide).contains { x in
                (0..<bitmap.pixelsHigh).contains { (bitmap.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.1 }
            }
        }
        let height = host.fittingSize.height
        #expect(try await isBlank())
        hover.enter("t")
        #expect(try await !isBlank())
        #expect(host.fittingSize.height == height)
        hover.leave("t")
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await isBlank())
    }

    @Test func aMessageSentDuringAReplyDoesNotEndItsHover() {
        let model = SessionModel()
        let steering = UUID()
        model.recordUserMessage(UserMessage(id: Self.ids[0], text: "one"))
        for event in [EngineEvent.turnStarted(.user), .userMessage(id: Self.ids[0], delivery: .started),
                      .assistantText(messageID: "a", text: "begins")] { model.apply(event) }
        model.recordUserMessage(UserMessage(id: steering, text: "also"))
        for event in [EngineEvent.assistantText(messageID: "b", text: "ends"), Self.ended()] { model.apply(event) }
        let footers = ThreadRows.build(model: model, density: .summary, offersForks: true)
            .replyFooters(openedBy: [Self.ids[0]])
        #expect(footers["assistant-a"] == "turn-1" && footers["assistant-b"] == "turn-1")
        #expect(footers[steering.uuidString] == nil && footers[Self.ids[0].uuidString] == nil)
    }

    @Test func theForkLineEndsTheCopiedPart() async {
        let model = await Self.controller().model
        func rows(after id: UUID?) -> [String] {
            Self.ids(ThreadRows.build(model: model, density: .summary, forked: ForkedPart(title: "O", after: id)))
        }
        #expect(rows(after: nil).first == "forked")
        let copiedOne = rows(after: Self.ids[0])
        #expect(copiedOne.firstIndex(of: "forked") == copiedOne.firstIndex(of: "Use the one we have")! - 1)
        #expect(rows(after: Self.ids[2]).last == "forked")
        #expect(!rows(after: UUID()).contains("forked"))
    }

    // MARK: - The edit

    @Test func theEditSaysWhatGoes() {
        #expect(MessageEditText.replaces(later: 0) == "Replaces this message and its reply.")
        #expect(MessageEditText.replaces(later: 1) == "Replaces this message and 1 later message, with their replies.")
        #expect(MessageEditText.replaces(later: 3).contains("3 later messages"))
        #expect(MessageEditText.running(isReplying: false, tasks: 0) == nil)
        #expect(MessageEditText.running(isReplying: true, tasks: 2)
            == "Sending stops the reply that is running. Background tasks go on and report here.")
        #expect(MessageEditText.undo(files: 1) == "Also undo changes to 1 file")
        #expect(MessageEditText.undo(files: 4) == "Also undo changes to 4 files")
    }

    @Test func aWarningNamesTheFiles() {
        func plan(isKnown: Bool) -> UndoPlan {
            UndoPlan(turnID: "t", files: ["/tmp/project/a.swift", "/tmp/project/b.swift"],
                     changedSince: ["/tmp/project/b.swift"], isKnown: isKnown, mustAsk: true, error: nil, turnCount: 1)
        }
        let known = MessageEditText.warning(plan(isKnown: true), folder: Self.folder)
        #expect(known.contains("b.swift") && !known.contains("a.swift"))
        let unknown = MessageEditText.warning(plan(isKnown: false), folder: Self.folder)
        #expect(unknown.contains("can’t tell") && unknown.contains("a.swift, b.swift"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedEditStaysOpenAndSaysWhy() async throws {
        let controller = await Self.controller()
        let edit = MessageEdit()
        edit.begin(try #require(controller.model.message(Self.ids[1])))
        edit.draft.text = "Better"
        await edit.send(to: controller, intake: nil)
        #expect(edit.messageID == Self.ids[1] && edit.draft.text == "Better" && !edit.isSending)
        #expect(edit.problem == "It would not open.")
        #expect(controller.model.turns.count == 3)
    }

    @Test func cancellingLeavesTheMessageBoxAlone() async throws {
        let controller = await Self.controller()
        let drafts = ComposerDrafts()
        drafts.draft(for: "s").text = "half a thought"
        let edit = drafts.edit(for: "s")
        edit.begin(try #require(controller.model.message(Self.ids[1])))
        #expect(edit.draft.text == "Use the one we have" && drafts.edit(for: "s") === edit)
        edit.cancel()
        #expect(edit.messageID == nil)
        #expect(drafts.draft(for: "s").text == "half a thought" && drafts.draft(for: "s").focusRequests == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func aCommandShuttleRunsItselfIsNotSent() async throws {
        let controller = await Self.controller()
        let command = SlashCommand(name: "fast", summary: "", argumentHint: nil, aliases: [], isAvailable: true,
                                   action: .toggleFast)
        controller.model.apply(.catalog(EngineCatalog(current: [], more: [], commands: [command])))
        let edit = MessageEdit()
        edit.begin(try #require(controller.model.message(Self.ids[1])))
        edit.draft.text = "/fast"
        await edit.send(to: controller, intake: nil)
        #expect(edit.messageID != nil && edit.problem?.contains("message box") == true)
    }

    @Test func anEmptyEditCannotBeSent() {
        let edit = MessageEdit()
        edit.begin(UserMessage(text: "x"))
        edit.draft.text = "  "
        #expect(!edit.canSend)
    }

    // MARK: - Looks

    /// With SHUTTLE_RENDERS set, pictures of each go there.
    private static func picture(_ name: String, height: CGFloat = 640, _ view: some View) async throws {
        let out = ProcessInfo.processInfo.environment["SHUTTLE_RENDERS"].map { URL(fileURLWithPath: $0) }
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let host = NSHostingView(rootView: view.frame(width: 760, height: height).background(ShuttleTheme.window))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 760, height: height), styleMask: [.borderless],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(250))
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            if let out {
                try bitmap.representation(using: .png, properties: [:])?
                    .write(to: out.appendingPathComponent("\(name)-\(suffix).png"))
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func theThreadDrawsWithForksAndAnOpenEdit() async throws {
        let controller = await Self.controller()
        let forks = ThreadForks(origin: ForkedPart(title: "Add a parser", after: Self.ids[0]), onFork: { _ in })
        try await Self.picture("fork", ThreadView(controller: controller, density: .summary, forks: forks,
                                                  edit: MessageEdit()))
        let edit = MessageEdit()
        edit.begin(try #require(controller.model.message(Self.ids[1])))
        try await Self.picture("edit", ThreadView(controller: controller, density: .summary, forks: forks, edit: edit))
        edit.undoesFiles = true
        await edit.send(to: controller, intake: nil)
        try await Self.picture("edit-failed", ThreadView(controller: controller, density: .summary, forks: forks,
                                                         edit: edit))
        let hovered = VStack { UserMessageView(text: "Use the one we have", isQueued: false, sentAt: Date(), onFork: {},
                                               onEdit: {}, hover: MessageHover(isOver: true))
            Text("Switched to the existing parser.").frame(maxWidth: .infinity, alignment: .leading)
            ReplyFooter(turnID: "t", hover: ReplyHover(turnID: "t"), onCopy: {}, onFork: {}).padding(.top, 12)
        }.padding(24)
        try await Self.picture("hover", height: 170, hovered)
    }
}
