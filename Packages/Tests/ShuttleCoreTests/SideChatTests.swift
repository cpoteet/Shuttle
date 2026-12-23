import Foundation
import Synchronization
import Testing
@testable import ShuttleCore

/// Holds each question until the test answers it.
private final class SideFakeSession: LiveSession {
    private struct State {
        var asked: [(question: String, earlier: [SideExchange])] = []
        var waiting: CheckedContinuation<String, any Error>?
    }

    let events: AsyncStream<EngineEvent>
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private let state = Mutex(State())

    init() { (events, continuation) = AsyncStream.makeStream() }

    func emit(_ event: EngineEvent) { continuation.yield(event) }

    var questions: [String] { state.withLock { $0.asked.map(\.question) } }
    var lastEarlier: [SideExchange] { state.withLock { $0.asked.last?.earlier ?? [] } }
    var isWaiting: Bool { state.withLock { $0.waiting != nil } }

    func answer(_ result: Result<String, any Error>) {
        let waiting = state.withLock { state in
            defer { state.waiting = nil }
            return state.waiting
        }
        waiting?.resume(with: result)
    }

    func askSideQuestion(_ question: String, after earlier: [SideExchange]) async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter in
                state.withLock {
                    $0.asked.append((question, earlier))
                    $0.waiting = waiter
                }
            }
        } onCancel: {
            answer(.failure(CancellationError()))
        }
    }

    func send(_ input: UserInput) async throws {}
    func perform(_ control: SessionControl) async throws {}
    func respond(to requestID: String, with decision: ApprovalDecision) async throws {}
    func undoFiles(before messageID: UUID, preview: Bool) async throws -> FileUndo {
        FileUndo(canUndo: false, files: [], error: nil)
    }
    func close() async {
        continuation.yield(.ended(exitCode: 0))
        continuation.finish()
    }
    func terminateNow() {}
}

private final class SideFakeEngine: AgentEngine {
    struct OpenRefused: Error {}

    let descriptor: EngineDescriptor
    private let state = Mutex<[SideFakeSession]>([])
    private let refusals = Mutex(0)
    private let history: [HistoryEntry]

    init(savesCopiesAtOpen: Bool = false, attachmentOnly: Bool = false) {
        descriptor = EngineDescriptor(id: .fake, displayName: "Fake", cliName: "fake", capabilities: EngineCapabilities(
            acceptsInputMidTurn: false, canInterrupt: false, canStopTasks: false, changesModelInPlace: false,
            changesEffortInPlace: false, canUndoFiles: false, permissionModes: [], supportsFastMode: false,
            attachmentKinds: [], addsFoldersInPlace: false, savesCopiesAtOpen: savesCopiesAtOpen),
            bundledCatalog: .empty)
        history = [.userMessage(UserMessage(id: UUID(), text: attachmentOnly ? "" : "Build it"))]
    }

    func refuseNextOpen() { refusals.withLock { $0 += 1 } }
    var sessions: [SideFakeSession] { state.withLock { $0 } }

    func availability() async -> EngineAvailability { .missing(cliName: "fake") }
    func open(_ request: SessionRequest) async throws -> any LiveSession {
        let refused = refusals.withLock { count in
            defer { count = max(count - 1, 0) }
            return count > 0
        }
        if refused { throw OpenRefused() }
        let session = SideFakeSession()
        if request.copiedSessionID != nil { session.emit(.sessionStarted(id: "copy", model: nil)) }
        state.withLock { $0.append(session) }
        return session
    }
    func sessions(in folders: [URL]) async throws -> [SessionSummary] { [] }
    func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry] {
        history
    }
    func deleteSession(_ sessionID: String, in folder: URL) async throws {}
    func historyDirectories(for folder: URL) -> [URL] { [] }
    func transcript(_ output: TaskOutput) async throws -> [HistoryEntry] { [] }
    func catalog(in folder: URL) async throws -> EngineCatalog { .empty }
}

@MainActor
@Suite struct SideChatTests {
    private static let folder = URL(fileURLWithPath: "/tmp")

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() && ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
    }

    private func saved(_ engine: SideFakeEngine) async -> SessionController {
        let controller = SessionController(engine: engine, request: SessionRequest(folder: Self.folder,
                                                                                    resumeSessionID: "s1"))
        await controller.loadHistory()
        return controller
    }

    @Test(.timeLimit(.minutes(1)))
    func followUpsCarryTheEarlierAnswersAndTheThreadStaysAsItWas() async throws {
        let engine = SideFakeEngine()
        let controller = await saved(engine)
        let chat = controller.sideChat
        let items = controller.model.items.count

        chat.send("  Why?\n")
        #expect(chat.isWaiting && chat.entries.map(\.question) == ["Why?"])
        await waitUntil { engine.sessions.first?.isWaiting == true }
        let session = try #require(engine.sessions.first)
        #expect(session.lastEarlier.isEmpty)
        session.answer(.success("Because."))
        await waitUntil { !chat.isWaiting }

        chat.send("And then?")
        await waitUntil { session.isWaiting }
        #expect(session.lastEarlier == [SideExchange(question: "Why?", answer: "Because.")])
        session.answer(.failure(SideQuestionRefused("No answer.")))
        await waitUntil { !chat.isWaiting }
        #expect(chat.entries.map(\.state) == [.answered("Because."), .failed("No answer.")])
        #expect(chat.exchanges.count == 1)

        #expect(controller.model.items.count == items)
        #expect(!controller.model.isTurnRunning && controller.model.lastError == nil)
        await controller.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func theSessionStaysOpenUntilTheAnswerIsThere() async throws {
        let engine = SideFakeEngine()
        let controller = await saved(engine)
        controller.sideChat.send("Why?")
        await waitUntil { engine.sessions.first?.isWaiting == true }
        #expect(!controller.canSuspend)
        engine.sessions.first?.answer(.success("Because."))
        await waitUntil { controller.canSuspend }
        await controller.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func aQuestionWaitsForTheNewestMessagesReplyToStart() async throws {
        let engine = SideFakeEngine()
        let controller = await saved(engine)
        await controller.send("Now this")
        let session = try #require(engine.sessions.first)
        controller.sideChat.send("Why?")
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.questions.isEmpty)
        session.emit(.turnStarted(.user))
        session.emit(.assistantText(messageID: "m1#0", text: "Sure"))
        await waitUntil { session.questions == ["Why?"] }
        session.answer(.success("Because."))
        await controller.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func aQuestionAskedWhileWaitingStaysInTheDraft() async throws {
        let engine = SideFakeEngine()
        let controller = await saved(engine)
        let chat = controller.sideChat
        chat.send("One")
        chat.send("Two")
        #expect(chat.draft == "Two" && chat.entries.count == 1)
        await waitUntil { engine.sessions.first?.isWaiting == true }
        chat.stop()
        #expect(chat.entries.map(\.state) == [.failed("Stopped.")])
        await waitUntil { controller.canSuspend }
        #expect(engine.sessions.first?.isWaiting == false)
        chat.clear()
        #expect(chat.entries.isEmpty && chat.draft == "Two")
        chat.send("Three")
        #expect(chat.draft == "Two")
        chat.send("Four")
        #expect(chat.draft == "Two\nFour")
        chat.stop()
        chat.sendDraft()
        #expect(chat.draft.isEmpty && chat.entries.last?.question == "Two\nFour")
        await controller.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func closingTheSessionGivesTheQuestionUp() async throws {
        let engine = SideFakeEngine()
        let controller = await saved(engine)
        controller.sideChat.send("Why?")
        await waitUntil { engine.sessions.first?.isWaiting == true }
        await controller.close()
        #expect(controller.sideChat.entries.map(\.state) == [.failed("Stopped.")])
        await waitUntil { engine.sessions.first?.isWaiting == false }
    }

    @Test(.timeLimit(.minutes(1)))
    func aQuestionNeverDeliversAnUnsentMessage() async throws {
        let engine = SideFakeEngine()
        let controller = await saved(engine)
        engine.refuseNextOpen()
        await controller.send("Not sent")
        #expect(controller.hasUnsentMessages && engine.sessions.isEmpty)
        controller.sideChat.send("Why?")
        await waitUntil { !controller.sideChat.isWaiting }
        #expect(engine.sessions.isEmpty && controller.hasUnsentMessages)
    }

    @Test(.timeLimit(.minutes(1)))
    func aMessageWithOnlyAnAttachmentCanBeAskedAbout() async throws {
        let engine = SideFakeEngine(attachmentOnly: true)
        let controller = await saved(engine)
        controller.sideChat.send("What is it?")
        await waitUntil { engine.sessions.first?.isWaiting == true }
        await controller.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func aSideChatOutlivesItsController() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-side-\(UUID().uuidString)")
        let folder = base.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let engine = AgentsFakeEngine(id: .fake, assignsSessionIDs: false)
        for id in ["s1", "s2"] {
            engine.setHistory([.userMessage(UserMessage(id: UUID(), text: "Build it"))], of: id)
            engine.list(id, in: folder)
        }
        let workspace = Workspace(engines: [engine], storage: base.appendingPathComponent("storage"))
        let project = workspace.addProject(folder)
        await workspace.refresh()
        let refs = try #require(workspace.sessions[project.id]).map(\.ref)
        workspace.selection = refs[0]
        let first = await workspace.controller(for: refs[0])
        first.sideChat.draft = "Half a question"
        workspace.selection = refs[1]
        _ = await workspace.controller(for: refs[1])
        await workspace.refresh()
        workspace.selection = refs[0]
        let again = await workspace.controller(for: refs[0])
        #expect(again !== first)
        #expect(again.sideChat.draft == "Half a question")
    }

    @Test(.timeLimit(.minutes(1)))
    func anEmptyConversationIsNotAsked() async {
        let engine = SideFakeEngine()
        let controller = SessionController(engine: engine, request: SessionRequest(folder: Self.folder))
        controller.sideChat.send("Why?")
        await waitUntil { !controller.sideChat.isWaiting }
        #expect(engine.sessions.isEmpty)
        guard case .failed = controller.sideChat.entries.first?.state else {
            Issue.record("asked without a conversation")
            return
        }
    }
}

@MainActor
@Suite struct SessionCopyTests {
    @Test(.timeLimit(.minutes(1)))
    func aCopyStartsWithTheThreadAndItsSettings() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-copy-\(UUID().uuidString)")
        let folder = base.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let engine = AgentsFakeEngine(id: .fake, assignsSessionIDs: false)
        engine.setHistory([.userMessage(UserMessage(id: UUID(), text: "Build it"))], of: "s1")
        engine.setResumeMode("ws")
        engine.list("s1", in: folder)
        let workspace = Workspace(engines: [engine], storage: base.appendingPathComponent("storage"))
        let project = workspace.addProject(folder)
        await workspace.refresh()
        let ref = try #require(workspace.sessions[project.id]?.first?.ref)
        _ = await workspace.controller(for: ref)

        let copy = workspace.copySession(ref, title: "Side chat: Why?")
        #expect(workspace.selection == copy && copy.sessionID != ref.sessionID)
        let controller = await workspace.controller(for: copy)
        await controller.startOrWaitForOpen()
        let request = try #require(engine.requests.last)
        #expect(request.copiedSessionID == "s1" && request.resumeSessionID == nil)
        #expect(request.newSessionID == copy.sessionID && request.permissionMode == "ws")
        #expect(controller.firstMessageText == "Build it")
        #expect(workspace.sessions[project.id]?.first { $0.ref == copy }?.title == "Side chat: Why?")

        await controller.send("Go on")
        #expect(await controller.suspend() || controller.isBusy)
        try await workspace.delete(ref)
        workspace.terminateAllNow()
    }

    @Test(.timeLimit(.minutes(1)))
    func aCopyResumesItselfOnceItHasAMessage() async throws {
        let engine = SideFakeEngine()
        let controller = SessionController(engine: engine, request: SessionRequest(
            folder: URL(fileURLWithPath: "/tmp"), newSessionID: "new", copiedSessionID: "old"))
        await controller.loadHistory()
        await controller.start()
        #expect(controller.isUnsentCopy)
        #expect(await controller.suspend())
        #expect(controller.request.copiedSessionID == "old" && controller.request.resumeSessionID == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aCopySavedAtOpenIsNotCopiedAgain() async throws {
        let controller = SessionController(engine: SideFakeEngine(savesCopiesAtOpen: true), request: SessionRequest(
            folder: URL(fileURLWithPath: "/tmp"), newSessionID: "new", copiedSessionID: "old"))
        await controller.loadHistory()
        await controller.start()
        while controller.model.sessionID == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!controller.isUnsentCopy)
        #expect(await controller.suspend())
        #expect(controller.request.copiedSessionID == nil && controller.request.resumeSessionID == "copy")
    }
}
