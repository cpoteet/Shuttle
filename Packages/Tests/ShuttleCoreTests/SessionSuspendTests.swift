import Foundation
import Synchronization
import Testing
@testable import ShuttleCore

// MARK: - Fakes shared with SessionNoticeTests

/// `close()` yields `closeEvents` then `.ended`; `holdsClose` waits for `releaseClose()` first.
final class SuspendFakeSession: LiveSession {
    private struct State {
        var inputs: [UserInput] = []
        var controls: [SessionControl] = []
        var order: [String] = []
        var responses: [String] = []
        var closeCalls = 0
        var terminations = 0
        var closeWaiter: CheckedContinuation<Void, Never>?
        var closeReleased = false
        var controlWaiters: [CheckedContinuation<Void, Never>] = []
        var controlsReleased = false
    }

    let events: AsyncStream<EngineEvent>
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private let state = Mutex(State())
    private let holdsClose: Bool
    private let holdsControls: Bool
    private let closeEvents: [EngineEvent]
    private let closeExitCode: Int32
    private let finishesOnClose: Bool
    private let sendError: (any Error)?
    private let controlError: @Sendable (SessionControl) -> (any Error)?

    /// `sendError` is thrown before anything is written, as the engine does for an attachment it can't read.
    init(emitting scripted: [EngineEvent] = [], holdsClose: Bool = false, holdsControls: Bool = false,
         closeEvents: [EngineEvent] = [], closeExitCode: Int32 = 0, finishesOnClose: Bool = true,
         sendError: (any Error)? = nil,
         controlError: @escaping @Sendable (SessionControl) -> (any Error)? = { _ in nil }) {
        (events, continuation) = AsyncStream.makeStream()
        self.holdsClose = holdsClose
        self.holdsControls = holdsControls
        self.closeEvents = closeEvents
        self.closeExitCode = closeExitCode
        self.finishesOnClose = finishesOnClose
        self.sendError = sendError
        self.controlError = controlError
        scripted.forEach { continuation.yield($0) }
    }

    var sent: [String] { state.withLock { $0.inputs.map(\.text) } }
    var sentInputs: [UserInput] { state.withLock { $0.inputs } }
    var performed: [SessionControl] { state.withLock { $0.controls } }
    /// Messages and settings as they came.
    var order: [String] { state.withLock { $0.order } }
    var responses: [String] { state.withLock { $0.responses } }
    var closeCalls: Int { state.withLock { $0.closeCalls } }
    var terminations: Int { state.withLock { $0.terminations } }
    var isHoldingClose: Bool { state.withLock { $0.closeWaiter != nil } }
    var isHoldingControl: Bool { state.withLock { !$0.controlWaiters.isEmpty } }

    func emit(_ event: EngineEvent) { continuation.yield(event) }
    /// As when the process goes without saying it ended.
    func finishEvents() { continuation.finish() }

    func send(_ input: UserInput) async throws {
        if let sendError { throw sendError }
        state.withLock {
            $0.inputs.append(input)
            $0.order.append(input.text)
        }
    }

    func perform(_ control: SessionControl) async throws {
        state.withLock {
            $0.controls.append(control)
            switch control {
            case .setPermissionMode(let value), .setEffort(let value), .setModel(let value): $0.order.append(value)
            default: break
            }
        }
        if holdsControls {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                let passNow = state.withLock { state -> Bool in
                    if state.controlsReleased { return true }
                    state.controlWaiters.append(waiter)
                    return false
                }
                if passNow { waiter.resume() }
            }
        }
        if let error = controlError(control) { throw error }
    }

    func releaseControls() {
        let waiters = state.withLock { state in
            state.controlsReleased = true
            defer { state.controlWaiters = [] }
            return state.controlWaiters
        }
        waiters.forEach { $0.resume() }
    }

    func respond(to requestID: String, with decision: ApprovalDecision) async throws {
        state.withLock { $0.responses.append(requestID) }
    }

    func undoFiles(before messageID: UUID, preview: Bool) async throws -> FileUndo {
        FileUndo(canUndo: false, files: [], error: nil)
    }

    func close() async {
        let first = state.withLock { state -> Bool in
            state.closeCalls += 1
            return state.closeCalls == 1
        }
        guard first else { return }
        if holdsClose {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                let passNow = state.withLock { state -> Bool in
                    if state.closeReleased { return true }
                    state.closeWaiter = waiter
                    return false
                }
                if passNow { waiter.resume() }
            }
        }
        closeEvents.forEach { continuation.yield($0) }
        continuation.yield(.ended(exitCode: closeExitCode))
        if finishesOnClose { continuation.finish() }
    }

    func releaseClose() {
        let waiter = state.withLock { state in
            state.closeReleased = true
            defer { state.closeWaiter = nil }
            return state.closeWaiter
        }
        waiter?.resume()
    }

    func terminateNow() { state.withLock { $0.terminations += 1 } }
}

/// Records every open with its request and returns a new session from `makeSession(openIndex)`.
final class SuspendFakeEngine: AgentEngine {
    private struct State {
        var requests: [SessionRequest] = []
        var sessions: [SuspendFakeSession] = []
        var openWaiters: [CheckedContinuation<Void, Never>] = []
        var opensReleased = false
    }

    let descriptor: EngineDescriptor
    private let state = Mutex(State())
    private let holdsOpens: Bool
    private let historyEntries: [HistoryEntry]
    private let makeSession: @Sendable (Int) -> SuspendFakeSession
    private let openError: @Sendable (Int) -> (any Error)?

    init(holdsOpens: Bool = false, history: [HistoryEntry] = [], opensAhead: Bool = false,
         makeSession: @escaping @Sendable (Int) -> SuspendFakeSession = { _ in SuspendFakeSession() },
         openError: @escaping @Sendable (Int) -> (any Error)? = { _ in nil }) {
        descriptor = EngineDescriptor(
            id: .fake, displayName: "Fake", cliName: "fake",
            capabilities: EngineCapabilities(acceptsInputMidTurn: false, canInterrupt: true, canStopTasks: true,
                                             changesModelInPlace: true, changesEffortInPlace: true,
                                             canUndoFiles: false, permissionModes: [], supportsFastMode: false,
                                             attachmentKinds: [], addsFoldersInPlace: true, opensAhead: opensAhead),
            bundledCatalog: .empty)
        self.holdsOpens = holdsOpens
        historyEntries = history
        self.makeSession = makeSession
        self.openError = openError
    }

    var requests: [SessionRequest] { state.withLock { $0.requests } }
    var sessions: [SuspendFakeSession] { state.withLock { $0.sessions } }
    var isHoldingOpen: Bool { state.withLock { !$0.openWaiters.isEmpty } }

    func availability() async -> EngineAvailability { .missing(cliName: "fake") }

    func open(_ request: SessionRequest) async throws -> any LiveSession {
        let index = state.withLock { state in
            state.requests.append(request)
            return state.requests.count - 1
        }
        if holdsOpens {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                let passNow = state.withLock { state -> Bool in
                    if state.opensReleased { return true }
                    state.openWaiters.append(waiter)
                    return false
                }
                if passNow { waiter.resume() }
            }
        }
        if let error = openError(index) { throw error }
        let session = makeSession(index)
        state.withLock { $0.sessions.append(session) }
        return session
    }

    func releaseOpens() {
        let waiters = state.withLock { state in
            state.opensReleased = true
            defer { state.openWaiters = [] }
            return state.openWaiters
        }
        waiters.forEach { $0.resume() }
    }

    func sessions(in folders: [URL]) async throws -> [SessionSummary] { [] }
    func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry] { historyEntries }
    func deleteSession(_ sessionID: String, in folder: URL) async throws {}
    func historyDirectories(for folder: URL) -> [URL] { [] }
    func transcript(_ output: TaskOutput) async throws -> [HistoryEntry] { throw CocoaError(.fileNoSuchFile) }
    func catalog(in folder: URL) async throws -> EngineCatalog { .empty }
}

@MainActor
func waitFor(_ condition: () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(2)
    while !condition() && ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(5))
    }
}

func finished(_ outcome: TurnOutcome, input: Int = 10, output: Int = 5) -> EngineEvent {
    .turnFinished(TurnUsage(inputTokens: input, outputTokens: output, cacheCreationTokens: 0, cacheReadTokens: 0,
                            durationMs: 1000, outcome: outcome))
}

func backgroundTask(_ id: String, _ description: String, background: Bool = true) -> EngineEvent {
    .taskStarted(TaskSnapshot(id: id, kind: .command, description: description, toolCallID: nil, startedAt: nil,
                              isBackground: background))
}

let suspendFolder = URL(fileURLWithPath: "/tmp")

// MARK: - Tests

@MainActor
struct SessionSuspendTests {
    /// Starts a controller whose first session reports `s1` and has answered one message.
    private func settledController(
        engine: SuspendFakeEngine = SuspendFakeEngine { _ in
            SuspendFakeSession(emitting: [.sessionStarted(id: "s1", model: nil)])
        },
        request: SessionRequest = SessionRequest(folder: suspendFolder),
        drainTimeout: Duration = .seconds(2),
        now: @escaping @Sendable () -> Date = Date.init
    ) async -> (SessionController, SuspendFakeEngine) {
        let controller = SessionController(engine: engine, request: request, drainTimeout: drainTimeout, now: now)
        await controller.send("hi")
        let session = engine.sessions[0]
        let id = session.sentInputs[0].id
        session.emit(.turnStarted(.user))
        session.emit(.userMessage(id: id, delivery: .started))
        session.emit(.assistantText(messageID: "m1", text: "hello"))
        session.emit(finished(.completed))
        await waitFor { controller.model.turns.first?.outcome == .completed && !controller.hasHeldEvents }
        return (controller, engine)
    }

    @Test func suspendRefusedWhileAnythingRuns() async {
        let cases: [(String, (SuspendFakeSession, UUID) -> Void)] = [
            ("turn", { session, _ in session.emit(.turnStarted(.agent)) }),
            ("task", { session, _ in session.emit(backgroundTask("t1", "Build")) }),
            ("approval", { session, _ in
                session.emit(.approvalRequested(ApprovalRequest(
                    id: "a1", toolCallID: nil,
                    kind: .tool(name: "Run", summary: "ls", detail: nil, sessionRule: nil, switchMode: nil))))
            }),
            ("queued", { session, id in session.emit(.userMessage(id: id, delivery: .queued)) }),
        ]
        for (name, make) in cases {
            let (controller, engine) = await settledController()
            let session = engine.sessions[0]
            make(session, UUID())
            await waitFor { controller.isBusy }
            #expect(controller.isBusy, "\(name)")
            #expect(!controller.canSuspend, "\(name)")
            #expect(await controller.suspend() == false, "\(name)")
            #expect(session.closeCalls == 0, "\(name)")
            #expect(controller.model.isLive, "\(name)")
            await controller.close()
        }
    }

    @Test func suspendRefusedWhileMessageUnanswered() async {
        let (controller, engine) = await settledController()
        await controller.send("again")
        #expect(engine.sessions[0].sent == ["hi", "again"])
        #expect(!controller.canSuspend)
        #expect(await controller.suspend() == false)
        #expect(engine.sessions[0].closeCalls == 0)
        await controller.close()
    }

    @Test func suspendRefusedWhileSettingChangeQueued() async {
        let engine = SuspendFakeEngine { _ in
            SuspendFakeSession(emitting: [.sessionStarted(id: "s1", model: nil)], holdsControls: true)
        }
        let (controller, _) = await settledController(engine: engine)
        let session = engine.sessions[0]
        let setting = Task { await controller.setModel("sonnet") }
        await waitFor { session.isHoldingControl }
        #expect(!controller.canSuspend)
        #expect(await controller.suspend() == false)
        session.releaseControls()
        await setting.value
        #expect(controller.request.model == "sonnet")
        #expect(controller.canSuspend)
        #expect(session.closeCalls == 0)
        await controller.close()
    }

    @Test func suspendRefusedWhileOpeningIdleOrClosed() async {
        let engine = SuspendFakeEngine(holdsOpens: true)
        let controller = SessionController(engine: engine, request: SessionRequest(folder: suspendFolder))
        #expect(!controller.canSuspend)
        #expect(await controller.suspend() == false)
        controller.beginStart()
        await waitFor { engine.isHoldingOpen }
        #expect(!controller.canSuspend)
        #expect(await controller.suspend() == false)
        engine.releaseOpens()
        await controller.start()
        await controller.close()
        #expect(await controller.suspend() == false)
        #expect(engine.requests.count == 1)
    }

    @Test func suspendRefusedAfterTheSessionEnded() async {
        let (controller, engine) = await settledController()
        engine.sessions[0].emit(.ended(exitCode: 0))
        await waitFor { controller.model.hasEnded }
        #expect(!controller.canSuspend)
        #expect(await controller.suspend() == false)
        #expect(!controller.canSend)
    }

    @Test func suspendKeepsThreadAndClearsProcess() async {
        let engine = SuspendFakeEngine { _ in
            SuspendFakeSession(emitting: [.sessionStarted(id: "s1", model: nil)],
                               closeEvents: [.failure(message: "Terminated")], closeExitCode: 143)
        }
        let (controller, _) = await settledController(engine: engine)
        let session = engine.sessions[0]
        let change = FileChange(path: "/tmp/a.txt", isNewFile: true,
                                hunks: [DiffHunk(oldStart: 0, oldLines: 0, newStart: 1, newLines: 1,
                                                 lines: [DiffLine(kind: .added, text: "a")])])
        session.emit(.turnStarted(.agent))
        session.emit(.toolCall(ToolCall(id: "c1", name: "Write", kind: .edit, summary: "a.txt")))
        session.emit(.toolResult(ToolResult(toolCallID: "c1", isError: false, fileChange: change)))
        session.emit(backgroundTask("t1", "Build"))
        session.emit(.taskFinished(id: "t1", status: .completed, outputFile: nil, summary: nil))
        session.emit(.checklist(Checklist(items: [ChecklistItem(id: "1", title: "Step", activeTitle: nil,
                                                                status: .active, owner: nil, blockedBy: [])],
                                          updatedAt: nil)))
        session.emit(finished(.completed))
        await waitFor { controller.model.turns.count == 2 && !controller.model.isTurnRunning }
        let model = controller.model
        let (items, turns, tasks, stats, checklist) = (model.items, model.turns, model.tasks, model.stats,
                                                         model.checklist)
        var turnEnds = 0
        controller.onTurnEnded = { turnEnds += 1 }

        #expect(controller.canSuspend)
        #expect(await controller.suspend())

        #expect(session.closeCalls == 1)
        #expect(model.items == items)
        #expect(model.turns == turns)
        #expect(model.tasks == tasks)
        #expect(model.stats == stats)
        #expect(model.stats.linesAdded == 1)
        #expect(model.checklist == checklist)
        #expect(model.isLive == false)
        #expect(model.hasEnded == false)
        #expect(model.canSend)
        #expect(controller.canSend)
        #expect(model.lastError == nil)
        #expect(model.sessionID == "s1")
        #expect(controller.isIdle)
        #expect(!controller.mayHaveProcess)
        #expect(!controller.isBusy)
        #expect(turnEnds == 0)
        #expect(controller.request.resumeSessionID == "s1")
    }

    @Test func sendAfterSuspendResumesSameSession() async {
        let (controller, engine) = await settledController()
        var changes: [SessionRequest] = []
        controller.onRequestChanged = { changes.append($0) }
        #expect(await controller.suspend())
        #expect(changes.last?.resumeSessionID == "s1")

        await controller.send("again")

        #expect(engine.requests.count == 2)
        #expect(engine.requests[1].resumeSessionID == "s1")
        #expect(engine.requests[1].newSessionID == nil)
        #expect(engine.sessions[1].sent == ["again"])
        #expect(engine.sessions[0].sent == ["hi"])
        await waitFor { controller.model.isLive }
        #expect(controller.model.isLive)
        #expect(controller.model.lastError == nil)
        let againRows = controller.model.items.filter {
            if case .user(let message) = $0 { message.text == "again" } else { false }
        }
        #expect(againRows.count == 1)
        #expect(controller.model.items.count == 3)
        #expect(controller.isBusy)
        await controller.close()
    }

    @Test func newSessionSuspendsToResume() async {
        let engine = SuspendFakeEngine()
        let (controller, _) = await settledController(
            engine: engine, request: SessionRequest(folder: suspendFolder, newSessionID: "abc"))
        #expect(engine.requests[0].newSessionID == "abc")
        var changes: [SessionRequest] = []
        controller.onRequestChanged = { changes.append($0) }
        #expect(await controller.suspend())
        #expect(changes.count == 1)
        #expect(controller.request.resumeSessionID == "abc")
        #expect(controller.request.newSessionID == nil)

        await controller.send("again")

        #expect(engine.requests[1].resumeSessionID == "abc")
        #expect(engine.requests[1].newSessionID == nil)
        #expect(engine.sessions[1].sent == ["again"])
        await controller.close()
    }

    @Test func unsentNewSessionRelaunchesWithItsNewID() async {
        let engine = SuspendFakeEngine()
        let controller = SessionController(engine: engine,
                                           request: SessionRequest(folder: suspendFolder, newSessionID: "abc"))
        await controller.start()
        #expect(await controller.suspend())
        #expect(controller.request.newSessionID == "abc")
        #expect(controller.request.resumeSessionID == nil)

        await controller.send("hi")

        #expect(engine.requests[1].newSessionID == "abc")
        #expect(engine.requests[1].resumeSessionID == nil)
        #expect(engine.sessions[1].sent == ["hi"])
        await controller.close()
    }

    @Test func newSessionWhoseFirstSendFailedSuspendsWithItsNewID() async {
        struct Unreadable: LocalizedError {
            var errorDescription: String? { "notes.txt could not be read" }
        }
        let engine = SuspendFakeEngine { index in SuspendFakeSession(sendError: index == 0 ? Unreadable() : nil) }
        let controller = SessionController(engine: engine,
                                           request: SessionRequest(folder: suspendFolder, newSessionID: "abc"))
        var changes: [SessionRequest] = []
        controller.onRequestChanged = { changes.append($0) }
        await controller.send("hi")
        #expect(controller.model.lastError == "notes.txt could not be read")
        #expect(engine.sessions[0].sent.isEmpty)

        #expect(await controller.suspend())
        #expect(changes.isEmpty)
        #expect(controller.request.newSessionID == "abc")
        #expect(controller.request.resumeSessionID == nil)

        await controller.send("again")

        #expect(engine.requests[1].newSessionID == "abc")
        #expect(engine.requests[1].resumeSessionID == nil)
        #expect(engine.sessions[1].sent == ["again"])
        await controller.close()
    }

    @Test func firstSendDuringSuspendStillStartsTheNewSessionFresh() async {
        let engine = SuspendFakeEngine { index in SuspendFakeSession(holdsClose: index == 0) }
        let controller = SessionController(engine: engine,
                                           request: SessionRequest(folder: suspendFolder, newSessionID: "abc"))
        await controller.start()
        let suspending = Task { await controller.suspend() }
        await waitFor { engine.sessions[0].isHoldingClose }
        let sending = Task { await controller.send("hi") }
        await waitFor { controller.model.items.count == 1 }
        engine.sessions[0].releaseClose()
        #expect(await suspending.value)
        await sending.value

        #expect(engine.requests.count == 2)
        #expect(engine.requests[1].newSessionID == "abc")
        #expect(engine.requests[1].resumeSessionID == nil)
        #expect(engine.sessions[1].sent == ["hi"])
        await controller.close()
    }

    @Test func sendDuringSuspendIsDeliveredOnce() async {
        let engine = SuspendFakeEngine { index in
            SuspendFakeSession(emitting: [.sessionStarted(id: "s1", model: nil)], holdsClose: index == 0)
        }
        let (controller, _) = await settledController(engine: engine)
        let first = engine.sessions[0]
        let suspending = Task { await controller.suspend() }
        await waitFor { first.isHoldingClose }
        #expect(controller.mayHaveProcess)
        #expect(!controller.isIdle)

        let sendOne = Task { await controller.send("one") }
        let sendTwo = Task { await controller.send("two") }
        await waitFor { controller.model.items.count == 4 }
        #expect(controller.canSend)
        #expect(!controller.canSuspend)
        #expect(engine.requests.count == 1)

        first.releaseClose()
        #expect(await suspending.value)
        await sendOne.value
        await sendTwo.value

        #expect(engine.requests.count == 2)
        #expect(engine.requests[1].resumeSessionID == "s1")
        #expect(engine.sessions[1].sent == ["one", "two"])
        #expect(first.sent == ["hi"])
        #expect(controller.model.lastError == nil)
        #expect(controller.isBusy)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(engine.sessions[1].sent == ["one", "two"])
        #expect(engine.requests.count == 2)
        await controller.close()
    }

    @Test func settingDuringSuspendGoesIntoTheNextLaunch() async {
        let engine = SuspendFakeEngine { index in
            SuspendFakeSession(emitting: [.sessionStarted(id: "s1", model: nil)], holdsClose: index == 0)
        }
        let (controller, _) = await settledController(engine: engine)
        let suspending = Task { await controller.suspend() }
        await waitFor { engine.sessions[0].isHoldingClose }
        await controller.setEffort("high")
        engine.sessions[0].releaseClose()
        #expect(await suspending.value)
        #expect(controller.request.effort == "high")
        #expect(controller.model.effort == "high")

        await controller.send("again")

        #expect(engine.requests[1].effort == "high")
        #expect(engine.requests[1].resumeSessionID == "s1")
        #expect(engine.sessions[1].performed.isEmpty)
        await controller.close()
    }

    @Test func closeDuringSuspendWins() async {
        let engine = SuspendFakeEngine { index in
            SuspendFakeSession(emitting: [.sessionStarted(id: "s1", model: nil)], holdsClose: index == 0)
        }
        let (controller, _) = await settledController(engine: engine)
        let suspending = Task { await controller.suspend() }
        await waitFor { engine.sessions[0].isHoldingClose }
        let sending = Task { await controller.send("lost") }
        await waitFor { controller.model.items.count == 3 }
        let closing = Task { await controller.close() }
        await waitFor { !controller.canSend }
        engine.sessions[0].releaseClose()
        #expect(await suspending.value == false)
        await closing.value
        await sending.value

        #expect(controller.model.hasEnded)
        #expect(!controller.canSend)
        #expect(!controller.mayHaveProcess)
        #expect(engine.requests.count == 1)
        #expect(controller.model.lastError == nil)
    }

    @Test func closeEventsAreSilentWhileSuspending() async {
        let engine = SuspendFakeEngine { _ in
            SuspendFakeSession(emitting: [.sessionStarted(id: "s1", model: nil)], closeEvents: [
                .turnStarted(.agent),
                .approvalRequested(ApprovalRequest(
                    id: "late", toolCallID: nil,
                    kind: .tool(name: "Run", summary: "ls", detail: nil, sessionRule: nil, switchMode: nil))),
                .failure(message: "Terminated"),
                finished(.failed(message: "boom")),
            ], closeExitCode: 143)
        }
        let (controller, _) = await settledController(engine: engine)
        let log = NoticeLog()
        controller.onNotice = { log.notices.append($0) }
        var turnEnds = 0
        controller.onTurnEnded = { turnEnds += 1 }

        #expect(await controller.suspend())

        #expect(log.notices.isEmpty)
        #expect(turnEnds == 0)
        #expect(controller.model.lastError == nil)
        #expect(controller.model.hasEnded == false)
        #expect(controller.model.isTurnRunning == false)
        #expect(controller.model.pendingApprovals.isEmpty)
    }

    @Test func endIsNotShownWhileSuspending() async {
        let engine = SuspendFakeEngine { _ in
            SuspendFakeSession(emitting: [.sessionStarted(id: "s1", model: nil)],
                               closeEvents: [.failure(message: "Terminated")], closeExitCode: 143,
                               finishesOnClose: false)
        }
        let (controller, _) = await settledController(engine: engine, drainTimeout: .milliseconds(300))
        let suspending = Task { await controller.suspend() }
        await waitFor { engine.sessions[0].closeCalls == 1 && !controller.model.isLive }
        #expect(!controller.model.isLive)
        #expect(controller.model.hasEnded == false)
        #expect(controller.model.lastError == nil)
        #expect(controller.canSend)
        #expect(await suspending.value)
        #expect(controller.model.hasEnded == false)
        #expect(controller.isIdle)
    }

    @Test func errorShownBeforeSuspendStays() async {
        let (controller, engine) = await settledController()
        engine.sessions[0].emit(.turnStarted(.agent))
        engine.sessions[0].emit(finished(.failed(message: "Overloaded")))
        await waitFor { controller.model.lastError == "Overloaded" }
        #expect(await controller.suspend())
        #expect(controller.model.lastError == "Overloaded")
        await controller.send("again")
        #expect(controller.model.lastError == nil)
        await controller.close()
    }

    @Test func terminateNowDuringSuspendReachesTheSession() async {
        let engine = SuspendFakeEngine { index in
            SuspendFakeSession(emitting: [.sessionStarted(id: "s1", model: nil)], holdsClose: index == 0)
        }
        let (controller, _) = await settledController(engine: engine)
        let suspending = Task { await controller.suspend() }
        await waitFor { engine.sessions[0].isHoldingClose }
        controller.terminateNow()
        #expect(engine.sessions[0].terminations == 1)
        engine.sessions[0].releaseClose()
        _ = await suspending.value
        controller.terminateNow()
        #expect(engine.sessions[0].terminations == 1)
    }

    // MARK: - Opening ahead of a send

    @Test func openingAheadUsesOneProcessForTheSend() async {
        let engine = SuspendFakeEngine(opensAhead: true) { _ in
            SuspendFakeSession(emitting: [.sessionStarted(id: "s1", model: nil)])
        }
        let (controller, _) = await settledController(engine: engine)
        #expect(await controller.suspend())
        controller.openAhead()
        controller.openAhead()
        await waitFor { controller.model.isLive }
        #expect(engine.requests.count == 2)
        #expect(engine.requests.last?.resumeSessionID == "s1")
        #expect(engine.sessions[1].sent.isEmpty)
        #expect(controller.hasUnusedProcess && controller.canSuspend)

        await controller.send("next")
        #expect(engine.requests.count == 2)
        #expect(engine.sessions[1].sent == ["next"])
        #expect(!controller.hasUnusedProcess)
        await controller.close()
        controller.openAhead()
        #expect(engine.requests.count == 2)
    }

    @Test func workFromAnotherSessionMakesAnOpenAheadUsed() async {
        let engine = SuspendFakeEngine(opensAhead: true) { _ in
            SuspendFakeSession(emitting: [.sessionStarted(id: "s1", model: nil)])
        }
        let (controller, _) = await settledController(engine: engine)
        #expect(await controller.suspend())
        controller.openAhead()
        await waitFor { controller.model.isLive }
        #expect(controller.isAhead)
        controller.receive(.sessionLine(SessionLine(id: "1", kind: .received, name: "Other")))
        #expect(!controller.isAhead)
        await controller.close()
    }

    @Test func aSessionAnotherOneWroteToFirstIsResumed() async {
        let engine = SuspendFakeEngine { _ in SuspendFakeSession(emitting: [.sessionStarted(id: "n1", model: nil)]) }
        let controller = SessionController(engine: engine, request: SessionRequest(folder: suspendFolder,
                                                                                   newSessionID: "n1"))
        await controller.start()
        await waitFor { controller.model.isLive }
        #expect(controller.hasUnusedProcess)
        controller.receive(.sessionLine(SessionLine(id: "1", kind: .received, name: "Other")))
        #expect(!controller.hasUnusedProcess)
        #expect(await controller.suspend())
        #expect(controller.request.resumeSessionID == "n1")
        await controller.close()
    }

    @Test func onlyAnEngineThatAllowsItOpensAhead() async {
        let (controller, engine) = await settledController()
        #expect(await controller.suspend())
        controller.openAhead()
        #expect(controller.isIdle)
        #expect(engine.requests.count == 1)
        await controller.close()
    }

    @Test func aFailedOpenAheadIsSilentUntilASend() async {
        struct Broken: LocalizedError { var errorDescription: String? { "broken" } }
        let engine = SuspendFakeEngine(opensAhead: true, openError: { $0 == 1 || $0 == 2 ? Broken() : nil })
        let (controller, _) = await settledController(engine: engine, request: SessionRequest(folder: suspendFolder,
                                                                                              newSessionID: "n1"))
        #expect(await controller.suspend())
        controller.openAhead()
        await waitFor { engine.requests.count == 2 && controller.isIdle }
        #expect(controller.model.lastError == nil)
        await controller.send("next")
        #expect(controller.model.lastError == "broken")
        controller.openAhead()
        #expect(engine.requests.count == 3, "a failed open waits for the next send")
        await controller.send("again")
        #expect(engine.sessions.last?.sent == ["next", "again"])
        #expect(controller.model.lastError == nil)
        await controller.close()
    }

    @Test func aProcessThatDiesAheadLeavesTheSessionUsable() async {
        let engine = SuspendFakeEngine(opensAhead: true) { index in
            SuspendFakeSession(emitting: [.sessionStarted(id: "s1", model: nil)]
                + (index == 1 ? [.failure(message: "not signed in"), .ended(exitCode: 1)] : []))
        }
        let (controller, _) = await settledController(engine: engine)
        #expect(await controller.suspend())
        controller.openAhead()
        await waitFor { engine.sessions.count == 2 && controller.isIdle }
        #expect(controller.canSend && !controller.model.hasEnded)
        #expect(controller.model.lastError == nil)
        controller.openAhead()
        #expect(controller.isIdle && engine.requests.count == 2, "the next keystroke must not start another")

        await controller.send("next")
        #expect(engine.requests.last?.resumeSessionID == "s1")
        #expect(engine.sessions.last?.sent == ["next"])
        await controller.close()
    }

    @Test func anIdleShutdownOfAnAheadProcessDoesNotCountAsAFailure() async {
        let engine = SuspendFakeEngine(opensAhead: true) { _ in
            SuspendFakeSession(emitting: [.sessionStarted(id: "s1", model: nil)])
        }
        let (controller, _) = await settledController(engine: engine)
        #expect(await controller.suspend())
        controller.openAhead()
        await waitFor { controller.model.isLive }
        #expect(await controller.suspend())
        controller.openAhead()
        await waitFor { engine.requests.count == 3 }
        #expect(engine.requests.count == 3)
        await controller.close()
    }

    /// The history's model goes with the launch, but it is the session's own setting only once a message was sent.
    @Test func typingAloneSavesNoModel() async {
        let engine = SuspendFakeEngine(history: [.userMessage(UserMessage(text: "earlier")), .event(.modelChanged("m-1"))],
                                       opensAhead: true)
        let controller = SessionController(engine: engine, request: SessionRequest(folder: suspendFolder,
                                                                                   resumeSessionID: "s1"))
        var saved: [String?] = []
        controller.onRequestChanged = { saved.append($0.model) }
        await controller.loadHistory()
        controller.openAhead()
        await waitFor { engine.requests.count == 1 }
        #expect(engine.requests.first?.model == "m-1")
        #expect(controller.model.model == "m-1")
        #expect(controller.request.model == nil && !saved.contains("m-1"))
        await controller.send("next")
        #expect(controller.request.model == "m-1" && saved.contains("m-1"))
        await controller.close()
    }

    @Test func aModePickedWhileOpeningComesBeforeTheNextMessage() async {
        let engine = SuspendFakeEngine(holdsOpens: true, history: [.userMessage(UserMessage(text: "earlier"))],
                                       opensAhead: true)
        let controller = SessionController(engine: engine, request: SessionRequest(folder: suspendFolder,
                                                                                   resumeSessionID: "s1"))
        await controller.loadHistory()
        controller.openAhead()
        await waitFor { engine.isHoldingOpen }
        await controller.setPermissionMode("plan")
        await controller.send("first")
        await controller.setEffort("high")
        engine.releaseOpens()
        await waitFor { engine.sessions.first?.order.count == 3 }
        #expect(engine.sessions.first?.order == ["plan", "first", "high"])
        await controller.close()
    }

    @Test func aProcessThatDiesAfterAnAheadSendShowsIt() async {
        let engine = SuspendFakeEngine(opensAhead: true) { _ in
            SuspendFakeSession(emitting: [.sessionStarted(id: "s1", model: nil)])
        }
        let (controller, _) = await settledController(engine: engine)
        #expect(await controller.suspend())
        controller.openAhead()
        await controller.send("next")
        await waitFor { engine.sessions.last?.sent == ["next"] }
        engine.sessions[1].emit(.ended(exitCode: 3))
        await waitFor { controller.model.hasEnded }
        #expect(controller.model.lastError == "The agent exited with code 3.")
        await controller.close()
    }

    @Test func crashAfterResumeStillShowsError() async {
        let (controller, engine) = await settledController()
        #expect(await controller.suspend())
        await controller.send("again")
        engine.sessions[1].emit(.ended(exitCode: 1))
        await waitFor { controller.model.hasEnded }
        #expect(controller.model.lastError == "The agent exited with code 1.")
        #expect(!controller.canSend)
    }

    @Test func secondSuspendAfterResume() async {
        let (controller, engine) = await settledController()
        #expect(await controller.suspend())
        await controller.send("again")
        let second = engine.sessions[1]
        second.emit(.turnStarted(.user))
        second.emit(finished(.completed))
        await waitFor { controller.model.turns.count == 2 && !controller.model.isTurnRunning }
        #expect(await controller.suspend())
        #expect(second.closeCalls == 1)
        await controller.send("third")
        #expect(engine.requests.count == 3)
        #expect(engine.requests[2].resumeSessionID == "s1")
        #expect(engine.sessions[2].sent == ["third"])
        await controller.close()
    }

    @Test func lastActivityFollowsSendsControlsRepliesAndEvents() async {
        let clock = Mutex(Date(timeIntervalSince1970: 1000))
        let tick = { @Sendable (seconds: Double) in clock.withLock { $0 = $0.addingTimeInterval(seconds) } }
        let engine = SuspendFakeEngine { _ in SuspendFakeSession(emitting: [.sessionStarted(id: "s1", model: nil)]) }
        let controller = SessionController(engine: engine, request: SessionRequest(folder: suspendFolder),
                                           now: { clock.withLock { $0 } })
        #expect(controller.lastActivityAt == Date(timeIntervalSince1970: 1000))

        tick(10)
        await controller.send("hi")
        await waitFor { controller.model.isLive }
        #expect(controller.lastActivityAt == Date(timeIntervalSince1970: 1010))

        tick(10)
        engine.sessions[0].emit(.turnStarted(.user))
        await waitFor { controller.model.isTurnRunning }
        #expect(controller.lastActivityAt == Date(timeIntervalSince1970: 1020))

        tick(10)
        await controller.interrupt()
        #expect(controller.lastActivityAt == Date(timeIntervalSince1970: 1030))

        tick(10)
        await controller.setModel("sonnet")
        #expect(controller.lastActivityAt == Date(timeIntervalSince1970: 1040))

        tick(10)
        engine.sessions[0].emit(.approvalRequested(ApprovalRequest(
            id: "a1", toolCallID: nil,
            kind: .tool(name: "Run", summary: "ls", detail: nil, sessionRule: nil, switchMode: nil))))
        await waitFor { !controller.model.pendingApprovals.isEmpty }
        tick(10)
        await controller.respond(to: "a1", with: .allow)
        #expect(controller.lastActivityAt == Date(timeIntervalSince1970: 1060))

        tick(10)
        await controller.stopTask(id: "t1")
        #expect(controller.lastActivityAt == Date(timeIntervalSince1970: 1070))
        await controller.close()
    }

    @Test func historyLoadDoesNotMoveLastActivity() async {
        let clock = Mutex(Date(timeIntervalSince1970: 1000))
        let engine = SuspendFakeEngine(history: [
            .userMessage(UserMessage(text: "hi")),
            .event(.turnStarted(.user)),
            .event(finished(.completed)),
        ])
        let controller = SessionController(engine: engine,
                                           request: SessionRequest(folder: suspendFolder, resumeSessionID: "s1"),
                                           now: { clock.withLock { $0 } })
        clock.withLock { $0 = $0.addingTimeInterval(60) }
        await controller.loadHistory()
        #expect(controller.model.turns.count == 1)
        #expect(controller.lastActivityAt == Date(timeIntervalSince1970: 1000))
    }

    @Test func closingProcessCannotUnmarkOrFailASendMadeDuringSuspend() async {
        let lateTurn: [EngineEvent] = [.turnStarted(.agent), finished(.failed(message: "boom"))]
        let engine = SuspendFakeEngine { index in
            SuspendFakeSession(emitting: [.sessionStarted(id: "s1", model: nil)], holdsClose: index == 0,
                               closeEvents: index == 0 ? lateTurn : [])
        }
        let (controller, _) = await settledController(engine: engine)
        let suspending = Task { await controller.suspend() }
        await waitFor { engine.sessions[0].isHoldingClose }
        let sending = Task { await controller.send("one") }
        await waitFor { controller.model.items.count == 3 }
        engine.sessions[0].releaseClose()
        #expect(await suspending.value)
        await sending.value

        #expect(engine.sessions[1].sent == ["one"])
        #expect(controller.model.lastError == nil)
        #expect(controller.isBusy)
        #expect(!controller.canSuspend)
        await controller.close()
    }

    @Test func secondSuspendWhileSuspendingIsRefused() async {
        let engine = SuspendFakeEngine { index in
            SuspendFakeSession(emitting: [.sessionStarted(id: "s1", model: nil)], holdsClose: index == 0)
        }
        let (controller, _) = await settledController(engine: engine)
        let suspending = Task { await controller.suspend() }
        await waitFor { engine.sessions[0].isHoldingClose }
        #expect(!controller.canSuspend)
        #expect(await controller.suspend() == false)
        engine.sessions[0].releaseClose()
        #expect(await suspending.value)
        #expect(engine.sessions[0].closeCalls == 1)
        #expect(controller.isIdle)
    }

    @Test func controlsDuringSuspendDoNothing() async {
        let clock = Mutex(Date(timeIntervalSince1970: 1000))
        let engine = SuspendFakeEngine { index in
            SuspendFakeSession(emitting: [.sessionStarted(id: "s1", model: nil)], holdsClose: index == 0)
        }
        let (controller, _) = await settledController(engine: engine, now: { clock.withLock { $0 } })
        let suspending = Task { await controller.suspend() }
        await waitFor { engine.sessions[0].isHoldingClose }
        clock.withLock { $0 = $0.addingTimeInterval(30) }

        await controller.interrupt()
        await controller.stopTask(id: "t1")
        await controller.respond(to: "a1", with: .allow)

        #expect(controller.lastActivityAt == Date(timeIntervalSince1970: 1030))
        engine.sessions[0].releaseClose()
        #expect(await suspending.value)
        #expect(engine.sessions[0].performed.isEmpty)
        #expect(engine.sessions[0].responses.isEmpty)
        #expect(engine.requests.count == 1)
        #expect(controller.isIdle)
    }

    @Test func sendAfterEndedInDrainWindowIsDeliveredOnce() async {
        let engine = SuspendFakeEngine { index in
            SuspendFakeSession(emitting: [.sessionStarted(id: "s1", model: nil)], finishesOnClose: index != 0)
        }
        let (controller, _) = await settledController(engine: engine, drainTimeout: .milliseconds(300))
        let suspending = Task { await controller.suspend() }
        await waitFor { engine.sessions[0].closeCalls == 1 && !controller.model.isLive }
        #expect(controller.canSend)
        let sending = Task { await controller.send("one") }
        #expect(await suspending.value)
        await sending.value

        #expect(engine.requests.count == 2)
        #expect(engine.sessions[1].sent == ["one"])
        #expect(engine.sessions[0].sent == ["hi"])
        #expect(controller.isBusy)
        await controller.close()
    }
}
