import Foundation
import Synchronization
import Testing
@testable import ShuttleCore

/// Keeps what it was asked, in order, and answers `send` with a turn that stays open until it is interrupted.
private final class EditSession: LiveSession {
    let events: AsyncStream<EngineEvent>
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private let calls = Mutex<[String]>([])
    private let past = Mutex<[UUID]>([])
    private let results = Mutex<[WentBack]>([])
    let goBackGate = Gate()
    let preview = Mutex(FileUndo(canUndo: true, files: [], error: nil))
    let restores = Mutex(true)

    init() { (events, continuation) = AsyncStream.makeStream() }

    var log: [String] { calls.withLock { $0 } }
    var laterMessages: [UUID] { past.withLock { $0 } }
    func answer(_ result: WentBack) { results.withLock { $0.append(result) } }
    func emit(_ event: EngineEvent) { continuation.yield(event) }
    private func note(_ call: String) { calls.withLock { $0.append(call) } }

    func send(_ input: UserInput) async throws {
        note("send " + input.text)
        emit(.userMessage(id: input.id, delivery: .queued))
        emit(.turnStarted(.user))
        emit(.userMessage(id: input.id, delivery: .started))
    }
    func perform(_ control: SessionControl) async throws {
        note("\(control)")
        if control == .interrupt { emit(.turnFinished(.ended(.interrupted))) }
    }
    func undoFiles(before messageID: UUID, preview isPreview: Bool) async throws -> FileUndo {
        note(isPreview ? "preview" : "restore")
        if isPreview { return preview.withLock { $0 } }
        return FileUndo(canUndo: restores.withLock { $0 }, files: [], error: "The disk is full.")
    }
    func goBack(before messageID: UUID, past later: [UUID]) async throws -> WentBack {
        note("back")
        past.withLock { $0 = later }
        await goBackGate.pass()
        return results.withLock { $0.isEmpty ? WentBack(reached: messageID) : $0.removeFirst() }
    }
    func respond(to requestID: String, with decision: ApprovalDecision) async throws {}
    func close() async {
        continuation.yield(.ended(exitCode: 0))
        continuation.finish()
    }
    func terminateNow() {}
}

private extension TurnUsage {
    static func ended(_ outcome: TurnOutcome = .completed, tokens: Int = 10) -> TurnUsage {
        TurnUsage(inputTokens: tokens, outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0, durationMs: 5,
                  outcome: outcome)
    }
}

private struct EditEngine: AgentEngine {
    let session: EditSession
    var canGoBack = true
    var history: [HistoryEntry] = []

    var descriptor: EngineDescriptor {
        EngineDescriptor(id: .fake, displayName: "Fake", cliName: "fake", capabilities: EngineCapabilities(
            acceptsInputMidTurn: true, canInterrupt: true, canStopTasks: true, changesModelInPlace: true,
            changesEffortInPlace: true, canUndoFiles: true, permissionModes: [], supportsFastMode: false,
            attachmentKinds: [], addsFoldersInPlace: false, canGoBack: canGoBack), bundledCatalog: .empty)
    }
    func availability() async -> EngineAvailability { .missing(cliName: "fake") }
    func open(_ request: SessionRequest) async throws -> any LiveSession { session }
    func sessions(in folders: [URL]) async throws -> [SessionSummary] { [] }
    func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry] { history }
    func deleteSession(_ sessionID: String, in folder: URL) async throws {}
    func historyDirectories(for folder: URL) -> [URL] { [] }
    func transcript(_ output: TaskOutput) async throws -> [HistoryEntry] { [] }
    func catalog(in folder: URL) async throws -> EngineCatalog { .empty }
}

@MainActor
@Suite struct SessionEditTests {
    private let session = EditSession()
    private let ids = (1...3).map { UUID(uuidString: "00000000-0000-0000-0000-00000000000\($0)")! }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() && ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
    }

    /// A message and its whole reply; `edits` is a file the reply changed.
    private static func turn(_ id: UUID, _ text: String, edits path: String? = nil) -> [HistoryEntry] {
        var entries: [HistoryEntry] = [.userMessage(UserMessage(id: id, text: text)), .event(.turnStarted(.user)),
                                       .event(.userMessage(id: id, delivery: .started))]
        if let path {
            entries += [.event(.toolCall(ToolCall(id: "call-" + text, name: "Edit", kind: .edit, summary: path,
                                                  filePath: path))),
                        .event(.toolResult(ToolResult(toolCallID: "call-" + text, isError: false,
                                                      fileChange: FileChange(path: path, isNewFile: false, hunks: []))))]
        }
        return entries + [.event(.assistantText(messageID: "reply-" + text, text: "Re " + text)),
                          .event(.turnFinished(.ended()))]
    }

    private func controller(edits path: String? = nil, canGoBack: Bool = true) async -> SessionController {
        let entries = Self.turn(ids[0], "one") + Self.turn(ids[1], "two", edits: path) + Self.turn(ids[2], "three")
        let controller = SessionController(engine: EditEngine(session: session, canGoBack: canGoBack, history: entries),
                                           request: SessionRequest(folder: URL(fileURLWithPath: "/tmp"),
                                                                   resumeSessionID: "s1"))
        await controller.loadHistory()
        return controller
    }

    private static func texts(_ model: SessionModel) -> [String] {
        model.items.compactMap { item in
            switch item {
            case .user(let message): message.text
            case .assistant(_, let text): text
            default: nil
            }
        }
    }

    // MARK: - What leaves the thread

    @Test(.timeLimit(.minutes(1)))
    func anEditReplacesTheMessageAndAllAfterIt() async {
        let controller = await controller()
        #expect(controller.messageCount(after: ids[1]) == 1)
        #expect(await controller.resend(ids[1], text: "better") == .sent)
        #expect(Self.texts(controller.model) == ["one", "Re one", "better"])
        #expect(session.log == ["back", "send better"])
        #expect(session.laterMessages == [ids[2]])
        await waitUntil { controller.model.isTurnRunning }
        #expect(controller.model.turns.map(\.id) == ["turn-1", "turn-4"])
        #expect(controller.model.stats.inputTokens == 10)
        await controller.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func theFirstMessageCanBeEdited() async {
        let controller = await controller()
        #expect(await controller.resend(ids[0], text: "start over") == .sent)
        #expect(Self.texts(controller.model) == ["start over"])
        #expect(session.laterMessages == [ids[2], ids[1]])
        await controller.close()
    }

    @Test func aReplyThatWentOnAfterAMessageWasQueuedKeepsItsEnd() {
        let model = SessionModel()
        model.recordUserMessage(UserMessage(id: ids[0], text: "one"))
        for event in [EngineEvent.turnStarted(.user), .userMessage(id: ids[0], delivery: .started),
                      .assistantText(messageID: "a", text: "begins")] { model.apply(event) }
        model.recordUserMessage(UserMessage(id: ids[1], text: "two"))
        for event in [EngineEvent.assistantText(messageID: "b", text: "ends"), .turnFinished(.ended()),
                      .turnStarted(.user), .userMessage(id: ids[1], delivery: .started),
                      .assistantText(messageID: "c", text: "Re two"), .turnFinished(.ended())] { model.apply(event) }
        model.remove(from: ids[1])
        #expect(Self.texts(model) == ["one", "begins", "ends"])
        #expect(model.turns.count == 1)
    }

    @Test func aMessageThatJoinedAReplyBeganNoTurn() {
        let model = SessionModel()
        model.recordUserMessage(UserMessage(id: ids[0], text: "one"))
        for event in [EngineEvent.turnStarted(.user), .userMessage(id: ids[0], delivery: .started)] { model.apply(event) }
        model.recordUserMessage(UserMessage(id: ids[1], text: "also"))
        model.apply(.userMessage(id: ids[1], delivery: .completed))
        #expect(model.turn(openedBy: ids[0]) != nil && model.turn(openedBy: ids[1]) == nil)
        #expect(model.messageBeingAnswered == ids[0])
    }

    // MARK: - A running reply

    @Test(.timeLimit(.minutes(1)))
    func aRunningReplyIsStoppedFirst() async throws {
        let controller = await controller()
        await controller.send("four")
        await waitUntil { controller.model.messageBeingAnswered != nil }
        let four = try #require(controller.model.messageBeingAnswered)
        #expect(await controller.resend(four, text: "4") == .sent)
        #expect(session.log == ["send four", "interrupt", "back", "send 4"])
        #expect(Self.texts(controller.model).suffix(2) == ["Re three", "4"])
        #expect(!controller.model.items.contains { if case .notice = $0 { true } else { false } })
        await controller.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func aMessageSentDuringAnEditFollowsTheEditedOne() async {
        let controller = await controller()
        session.goBackGate.hold()
        let editing = Task { await controller.resend(ids[1], text: "better") }
        await waitUntil { session.goBackGate.waiting == 1 }
        let sending = Task { await controller.send("and this") }
        await waitUntil { Self.texts(controller.model).last == "and this" }
        session.goBackGate.release()
        #expect(await editing.value == .sent)
        await sending.value
        #expect(session.log == ["back", "send better", "send and this"])
        #expect(Self.texts(controller.model) == ["one", "Re one", "better", "and this"])
        await controller.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func aReplyTheAgentBeginsMeanwhileStays() async {
        let controller = await controller()
        session.goBackGate.hold()
        let editing = Task { await controller.resend(ids[1], text: "better") }
        await waitUntil { session.goBackGate.waiting == 1 }
        session.emit(.turnStarted(.agent))
        session.emit(.assistantText(messageID: "task", text: "The task ended"))
        await waitUntil { Self.texts(controller.model).last == "The task ended" }
        session.goBackGate.release()
        #expect(await editing.value == .sent)
        #expect(Self.texts(controller.model) == ["one", "Re one", "better", "The task ended"])
        #expect(controller.model.isTurnRunning)
        await controller.close()
    }

    // MARK: - When it fails

    @Test(.timeLimit(.minutes(1)))
    func aRefusalLeavesTheThreadAsItWas() async {
        let controller = await controller()
        session.answer(WentBack(reached: nil, problem: "No."))
        let before = controller.model.items
        #expect(await controller.resend(ids[1], text: "better") == .failed("No."))
        #expect(controller.model.items == before && controller.model.lastError == nil)
        #expect(session.log == ["back"])
        await controller.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func aStopHalfWayShowsWhatTheAgentStillKnows() async {
        let controller = await controller()
        session.answer(WentBack(reached: ids[2], problem: "Only so far."))
        #expect(await controller.resend(ids[0], text: "better") == .failed("Only so far."))
        #expect(Self.texts(controller.model) == ["one", "Re one", "two", "Re two"])
        #expect(controller.canEdit(ids[0]))
        await controller.close()
    }

    @Test func onlyAnAgentThatCanGoBackOffersIt() async {
        let controller = await controller(canGoBack: false)
        #expect(!controller.canEdit(ids[0]))
        #expect(await controller.resend(ids[0], text: "x") != .sent)
        #expect(session.log.isEmpty)
    }

    // MARK: - Files

    private func changedFile() throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-edit-\(UUID()).txt")
        try Data("changed".utf8).write(to: file)
        session.preview.withLock { $0 = FileUndo(canUndo: true, files: [file.path], error: nil) }
        return file
    }

    @Test(.timeLimit(.minutes(1)))
    func filesStayUnlessAskedFor() async throws {
        let file = try changedFile()
        let controller = await controller(edits: file.path)
        #expect(controller.filesToUndo(from: ids[0]) == [file.path])
        #expect(controller.filesToUndo(from: ids[2]).isEmpty)
        #expect(await controller.resend(ids[0], text: "x") == .sent)
        #expect(session.log == ["back", "send x"])
        await controller.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func filesGoBackBeforeTheConversationOnceConfirmed() async throws {
        let file = try changedFile()
        let controller = await controller(edits: file.path)
        // From history, so Shuttle can't tell whether the file changed since.
        guard case .mustConfirm(let plan) = await controller.resend(ids[0], text: "x", undoing: true) else {
            Issue.record("did not ask")
            return
        }
        #expect(plan.files == [file.path] && !plan.isKnown)
        #expect(session.log == ["preview"] && controller.model.turns.count == 3)

        try Data("changed again".utf8).write(to: file)
        guard case .mustConfirm(let fresh) = await controller.resend(ids[0], text: "x", undoing: true, confirmed: plan)
        else {
            Issue.record("did not ask again")
            return
        }
        #expect(await controller.resend(ids[0], text: "x", undoing: true, confirmed: fresh) == .sent)
        #expect(session.log == ["preview", "preview", "preview", "restore", "back", "send x"])
        await controller.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func aFileOnlyTheAgentChangedNeedsNoQuestion() async throws {
        let file = try changedFile()
        let controller = await controller()
        await controller.send("four")
        await waitUntil { controller.model.isTurnRunning }
        session.emit(.toolCall(ToolCall(id: "live", name: "Edit", kind: .edit, summary: "", filePath: file.path)))
        session.emit(.toolResult(ToolResult(toolCallID: "live", isError: false,
                                            fileChange: FileChange(path: file.path, isNewFile: false, hunks: []))))
        session.emit(.turnFinished(.ended()))
        await waitUntil { controller.model.turns.last?.outcome == .completed }
        let four = try #require(controller.model.turns.last?.userMessageID)
        #expect(await controller.resend(four, text: "4", undoing: true) == .sent)
        #expect(session.log == ["send four", "preview", "restore", "back", "send 4"])
        await controller.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedRestoreGoesNoFurther() async throws {
        let file = try changedFile()
        session.restores.withLock { $0 = false }
        let controller = await controller(edits: file.path)
        guard case .mustConfirm(let plan) = await controller.resend(ids[0], text: "x", undoing: true) else { return }
        #expect(await controller.resend(ids[0], text: "x", undoing: true, confirmed: plan)
            == .failed("The disk is full."))
        #expect(session.log.last == "restore" && controller.model.turns.count == 3)
        #expect(controller.model.lastError == nil)
        await controller.close()
    }

    // MARK: - What goes with it

    @Test(.timeLimit(.minutes(1)))
    func anEditCountsAsTheFirstSend() async {
        let controller = await controller()
        var firsts = 0
        controller.onFirstSend = { firsts += 1 }
        #expect(await controller.resend(ids[1], text: "better") == .sent)
        await controller.send("more")
        #expect(firsts == 1)
        await controller.close()
    }

    private static func checklist(_ text: String) -> Checklist {
        Checklist(items: [ChecklistItem(id: text, title: text, activeTitle: nil, status: .pending, owner: nil,
                                        blockedBy: [])], updatedAt: nil)
    }

    @Test func theChecklistGoesBackWithItsTurn() {
        let model = SessionModel()
        for (index, id) in ids.enumerated() {
            model.recordUserMessage(UserMessage(id: id, text: "\(index)"))
            model.apply(.turnStarted(.user))
            model.apply(.userMessage(id: id, delivery: .started))
            if index < 2 { model.apply(.checklist(Self.checklist("\(index)"))) }
            model.apply(.turnFinished(.ended()))
        }
        model.remove(from: ids[2])
        #expect(model.checklist == Self.checklist("1"))
        model.remove(from: ids[1])
        #expect(model.checklist == Self.checklist("0"))
        model.remove(from: ids[0])
        #expect(model.checklist == nil)
    }

    /// History gives only the last state, after every turn.
    @Test func aSavedChecklistGoesWhenTheTurnsThatChangedItDo() {
        func model(changedIn changed: Int) -> SessionModel {
            let model = SessionModel()
            var entries: [HistoryEntry] = []
            for (index, id) in ids.enumerated() {
                var turn = Self.turn(id, "\(index)")
                if index == changed {
                    turn.insert(.event(.toolCall(ToolCall(id: "c", name: "Todo", kind: .checklist, summary: ""))), at: 3)
                }
                entries += turn
            }
            model.loadHistory(entries + [.event(.checklist(Self.checklist("last")))])
            return model
        }
        let later = model(changedIn: 2)
        later.remove(from: ids[2])
        #expect(later.checklist == nil)
        let earlier = model(changedIn: 0)
        earlier.remove(from: ids[2])
        #expect(earlier.checklist == Self.checklist("last"))
    }

    @Test func subagentsThatStopWithTheReplyDoNotCountAsGoingOn() async {
        let model = SessionModel()
        for (id, kind) in [("a", TaskKind.subagent), ("b", .command)] {
            model.apply(.taskStarted(TaskSnapshot(id: id, kind: kind, description: id, toolCallID: nil, startedAt: nil)))
        }
        #expect(SessionController.goingOn(model.runningTasks, stopsSubagents: true).map(\.id) == ["b"])
        #expect(SessionController.goingOn(model.runningTasks, stopsSubagents: false).map(\.id) == ["a", "b"])
    }
}
