import Foundation
import Synchronization
import Testing
@testable import ShuttleCore

private extension EngineCapabilities {
    static let fake = EngineCapabilities(acceptsInputMidTurn: false, canInterrupt: false, canStopTasks: false,
                                         changesModelInPlace: false, changesEffortInPlace: false, canUndoFiles: false,
                                         permissionModes: [])
}

private protocol HistorylessEngine: AgentEngine {}

extension HistorylessEngine {
    func sessions(in folder: URL) async -> [SessionSummary] { [] }
    func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry] { [] }
    func deleteSession(_ sessionID: String, in folder: URL) async throws {}
}

private struct RecordedResponse: Equatable {
    let requestID: String
    let decision: ApprovalDecision
}

private final class FakeLiveSession: LiveSession {
    let events: AsyncStream<EngineEvent>
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private let recordedInputs = Mutex<[UserInput]>([])
    private let recordedControls = Mutex<[SessionControl]>([])
    private let recordedResponses = Mutex<[RecordedResponse]>([])
    private let heldResponse = Mutex<CheckedContinuation<Void, Never>?>(nil)
    private let closed = Mutex(false)
    private let terminations = Mutex(0)

    private let closeEvents: [EngineEvent]
    private let closeEventsDelay: Duration?
    private let finishesOnClose: Bool
    private let sendError: (any Error)?
    private let controlFailure: (control: SessionControl, error: any Error)?
    private let respondError: (any Error)?
    private let holdsResponses: Bool

    /// `finishesOnClose: false` breaks the close contract; `holdsResponses` holds each `respond` until `releaseResponse()`.
    init(emitting scripted: [EngineEvent], finishing: Bool = true, closeEvents: [EngineEvent] = [],
         closeEventsDelay: Duration? = nil, finishesOnClose: Bool = true, sendError: (any Error)? = nil,
         controlFailure: (control: SessionControl, error: any Error)? = nil, respondError: (any Error)? = nil,
         holdsResponses: Bool = false) {
        (events, continuation) = AsyncStream.makeStream()
        self.closeEvents = closeEvents
        self.closeEventsDelay = closeEventsDelay
        self.finishesOnClose = finishesOnClose
        self.sendError = sendError
        self.controlFailure = controlFailure
        self.respondError = respondError
        self.holdsResponses = holdsResponses
        scripted.forEach { continuation.yield($0) }
        if finishing { continuation.finish() }
    }

    var sentInputs: [UserInput] { recordedInputs.withLock { $0 } }
    var sent: [String] { sentInputs.map(\.text) }
    var performed: [SessionControl] { recordedControls.withLock { $0 } }
    var responses: [RecordedResponse] { recordedResponses.withLock { $0 } }
    var isClosed: Bool { closed.withLock { $0 } }
    var terminateNowCalls: Int { terminations.withLock { $0 } }

    func terminateNow() { terminations.withLock { $0 += 1 } }

    func emit(_ event: EngineEvent) { continuation.yield(event) }

    func perform(_ control: SessionControl) async throws {
        recordedControls.withLock { $0.append(control) }
        if let controlFailure, controlFailure.control == control { throw controlFailure.error }
    }

    func respond(to requestID: String, with decision: ApprovalDecision) async throws {
        recordedResponses.withLock { $0.append(RecordedResponse(requestID: requestID, decision: decision)) }
        if holdsResponses {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                heldResponse.withLock { $0 = waiter }
            }
        }
        if let respondError { throw respondError }
    }
    func undoFiles(before messageID: UUID, preview: Bool) async throws -> FileUndo {
        FileUndo(canUndo: false, files: [], error: nil)
    }

    func releaseResponse() {
        heldResponse.withLock { waiter in
            waiter?.resume()
            waiter = nil
        }
    }

    var isHoldingResponse: Bool { heldResponse.withLock { $0 != nil } }

    func send(_ input: UserInput) async throws {
        if let sendError { throw sendError }
        recordedInputs.withLock { $0.append(input) }
    }
    func close() async {
        closed.withLock { $0 = true }
        if let closeEventsDelay {
            let (continuation, closeEvents) = (continuation, closeEvents)
            Task.detached {
                try? await Task.sleep(for: closeEventsDelay)
                closeEvents.forEach { continuation.yield($0) }
                continuation.finish()
            }
            return
        }
        closeEvents.forEach { continuation.yield($0) }
        if finishesOnClose { continuation.finish() }
    }
}

/// `open` waits until the test calls `release()`; every successful open returns a new session.
private final class GatedEngine: HistorylessEngine {
    private struct State {
        var calls = 0
        var released = false
        var waiters: [CheckedContinuation<Void, Never>] = []
        var sessions: [FakeLiveSession] = []
    }

    let descriptor = EngineDescriptor(id: .claude, displayName: "Fake", cliName: "fake", capabilities: .fake)
    private let script: [EngineEvent]
    private let failsToOpen: Bool
    private let state = Mutex(State())

    init(emitting script: [EngineEvent] = [], failsToOpen: Bool = false) {
        self.script = script
        self.failsToOpen = failsToOpen
    }

    var openCalls: Int { state.withLock { $0.calls } }
    var sessions: [FakeLiveSession] { state.withLock { $0.sessions } }

    func availability() async -> EngineAvailability { .missing(cliName: "fake") }

    func open(_ request: SessionRequest) async throws -> any LiveSession {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let passNow = state.withLock { state -> Bool in
                state.calls += 1
                if state.released { return true }
                state.waiters.append(continuation)
                return false
            }
            if passNow { continuation.resume() }
        }
        if failsToOpen { throw OpenFailure() }
        let session = FakeLiveSession(emitting: script, finishing: false)
        state.withLock { $0.sessions.append(session) }
        return session
    }

    func release() {
        let waiters = state.withLock { state in
            state.released = true
            defer { state.waiters.removeAll() }
            return state.waiters
        }
        waiters.forEach { $0.resume() }
    }
}

/// The first open fails at once; every later one waits for `release()`, then returns `session`.
private final class RetryEngine: HistorylessEngine {
    private struct State {
        var calls = 0
        var waiter: CheckedContinuation<Void, Never>?
    }

    let descriptor = EngineDescriptor(id: .claude, displayName: "Fake", cliName: "fake", capabilities: .fake)
    let session = FakeLiveSession(emitting: [], finishing: false)
    private let state = Mutex(State())

    var openCalls: Int { state.withLock { $0.calls } }
    var isWaiting: Bool { state.withLock { $0.waiter != nil } }

    func availability() async -> EngineAvailability { .missing(cliName: "fake") }

    func open(_ request: SessionRequest) async throws -> any LiveSession {
        let call = state.withLock { state in
            state.calls += 1
            return state.calls
        }
        if call == 1 { throw OpenFailure() }
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            state.withLock { $0.waiter = waiter }
        }
        return session
    }

    func release() {
        state.withLock { state in
            state.waiter?.resume()
            state.waiter = nil
        }
    }
}

/// `send` and `perform` hang until `close()`, then throw, as a pipe write fails once the process is gone.
private final class HangingSendSession: LiveSession {
    let events: AsyncStream<EngineEvent>
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private let pending = Mutex<CheckedContinuation<Void, Never>?>(nil)

    init() {
        (events, continuation) = AsyncStream.makeStream()
        continuation.yield(.sessionStarted(id: "s1", model: nil))
    }

    var isSending: Bool { pending.withLock { $0 != nil } }

    func send(_ input: UserInput) async throws {
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            pending.withLock { $0 = waiter }
        }
        throw SendFailure()
    }

    func perform(_ control: SessionControl) async throws {
        try await send(UserInput(text: ""))
    }

    func close() async {
        pending.withLock { waiter in
            waiter?.resume()
            waiter = nil
        }
        continuation.yield(.ended(exitCode: 0))
        continuation.finish()
    }

    func terminateNow() {}
    func respond(to requestID: String, with decision: ApprovalDecision) async throws {}
    func undoFiles(before messageID: UUID, preview: Bool) async throws -> FileUndo {
        FileUndo(canUndo: false, files: [], error: nil)
    }
}

/// `send` and `perform` hang until released, then throw, after the CLI has ended with its own error meanwhile.
private final class EndsWhileSendingSession: LiveSession {
    let events: AsyncStream<EngineEvent>
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private let pending = Mutex<CheckedContinuation<Void, Never>?>(nil)

    init() {
        (events, continuation) = AsyncStream.makeStream()
        continuation.yield(.sessionStarted(id: "s1", model: nil))
    }

    var isSending: Bool { pending.withLock { $0 != nil } }

    /// Yields the CLI's own end: its error, then its exit.
    func endWithError(_ message: String, exitCode: Int32) {
        continuation.yield(.failure(message: message))
        continuation.yield(.ended(exitCode: exitCode))
        continuation.finish()
    }

    /// Lets the pending `send` go on, and fail.
    func releaseSend() {
        pending.withLock { waiter in
            waiter?.resume()
            waiter = nil
        }
    }

    func send(_ input: UserInput) async throws {
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            pending.withLock { $0 = waiter }
        }
        throw SendFailure()
    }

    func perform(_ control: SessionControl) async throws {
        try await send(UserInput(text: ""))
    }

    func close() async {
        releaseSend()
        continuation.finish()
    }

    func terminateNow() {}
    func respond(to requestID: String, with decision: ApprovalDecision) async throws {}
    func undoFiles(before messageID: UUID, preview: Bool) async throws -> FileUndo {
        FileUndo(canUndo: false, files: [], error: nil)
    }
}

/// Ignores the stdin close: `close()` waits for `terminateNow()`, or records a timeout after `grace`.
private final class StubbornSession: LiveSession {
    let events: AsyncStream<EngineEvent>
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private let grace: Duration
    private struct State {
        var closeStarted = false
        var terminated = false
        var closeTimedOut = false
        var waiter: CheckedContinuation<Void, Never>?
    }
    private let state = Mutex(State())

    init(grace: Duration = .seconds(5)) {
        self.grace = grace
        (events, continuation) = AsyncStream.makeStream()
        continuation.yield(.sessionStarted(id: "s1", model: nil))
    }

    var closeStarted: Bool { state.withLock { $0.closeStarted } }
    var closeTimedOut: Bool { state.withLock { $0.closeTimedOut } }

    func send(_ input: UserInput) async throws {}
    func perform(_ control: SessionControl) async throws {}
    func respond(to requestID: String, with decision: ApprovalDecision) async throws {}
    func undoFiles(before messageID: UUID, preview: Bool) async throws -> FileUndo {
        FileUndo(canUndo: false, files: [], error: nil)
    }

    func close() async {
        let grace = grace
        let timer = Task { [weak self] in
            try? await Task.sleep(for: grace)
            guard !Task.isCancelled, let self else { return }
            let waiter = self.state.withLock { state in
                defer { state.waiter = nil }
                if state.waiter != nil { state.closeTimedOut = true }
                return state.waiter
            }
            waiter?.resume()
        }
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            let stopped = state.withLock { state -> Bool in
                state.closeStarted = true
                if state.terminated { return true }
                state.waiter = waiter
                return false
            }
            if stopped { waiter.resume() }
        }
        timer.cancel()
        continuation.yield(.ended(exitCode: 128 + 15))
        continuation.finish()
    }

    func terminateNow() {
        let waiter = state.withLock { state in
            state.terminated = true
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume()
    }
}

private struct OneSessionEngine: HistorylessEngine {
    let descriptor = EngineDescriptor(id: .claude, displayName: "Fake", cliName: "fake", capabilities: .fake)
    let session: any LiveSession

    func availability() async -> EngineAvailability { .missing(cliName: "fake") }
    func open(_ request: SessionRequest) async throws -> any LiveSession { session }
}

@MainActor private final class Flag {
    var value = false
}

private struct OpenFailure: Error, CustomStringConvertible {
    var description: String { "cannot open" }
}

private struct SendFailure: LocalizedError {
    let message: String
    init(_ message: String = "pipe closed") { self.message = message }
    var errorDescription: String? { message }
}

private struct FakeEngine: HistorylessEngine {
    let descriptor = EngineDescriptor(id: .claude, displayName: "Fake", cliName: "fake", capabilities: .fake)
    let session: FakeLiveSession?

    func availability() async -> EngineAvailability { .missing(cliName: "fake") }
    func open(_ request: SessionRequest) async throws -> any LiveSession {
        guard let session else { throw OpenFailure() }
        return session
    }
}

private final class HistoryEngine: AgentEngine {
    let descriptor = EngineDescriptor(id: .claude, displayName: "Fake", cliName: "fake", capabilities: .fake)
    let session: FakeLiveSession?
    private let entries: [HistoryEntry]
    private let failure: (any Error)?
    private let requests = Mutex<[SessionRequest]>([])

    init(entries: [HistoryEntry], failure: (any Error)? = nil, session: FakeLiveSession? = nil) {
        self.entries = entries
        self.failure = failure
        self.session = session
    }

    var openRequests: [SessionRequest] { requests.withLock { $0 } }

    func availability() async -> EngineAvailability { .missing(cliName: "fake") }
    func open(_ request: SessionRequest) async throws -> any LiveSession {
        requests.withLock { $0.append(request) }
        guard let session else { throw OpenFailure() }
        return session
    }
    func sessions(in folder: URL) async -> [SessionSummary] { [] }
    func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry] {
        if let failure { throw failure }
        return entries
    }
    func deleteSession(_ sessionID: String, in folder: URL) async throws {}
}

@MainActor
struct SessionControllerTests {
    private let request = SessionRequest(folder: URL(fileURLWithPath: "/tmp"))

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func agentNameIsTheEngineDisplayName() {
        let controller = SessionController(engine: FakeEngine(session: nil), request: request)
        #expect(controller.agentName == "Fake")
    }

    @Test func sendRecordsUserMessageAndForwards() async {
        let fake = FakeLiveSession(emitting: [], finishing: false)
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await controller.send("hi")
        guard case .user(_, let text)? = controller.model.items.first else { Issue.record("no user item"); return }
        #expect(text == "hi")
        #expect(fake.sent == ["hi"])
        await controller.close()
        #expect(fake.isClosed)
    }

    @Test func eventsReachModel() async {
        let fake = FakeLiveSession(emitting: [
            .sessionStarted(id: "s1", model: "opus"),
            .turnStarted(.user),
            .assistantText(messageID: "m1", text: "hello"),
        ], finishing: false)
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await waitUntil { controller.model.items.count == 1 }
        #expect(controller.model.items.count == 1)
        #expect(controller.model.sessionID == "s1")
        #expect(controller.model.isLive)
        #expect(controller.model.isTurnRunning)
        await controller.close()
        #expect(fake.isClosed)
    }

    @Test func coalescedTextReachesModel() async {
        let texts = (1...50).map { EngineEvent.assistantText(messageID: "m1", text: String(repeating: "a", count: $0)) }
        let fake = FakeLiveSession(emitting: [.sessionStarted(id: "s1", model: nil), .turnStarted(.user)] + texts
            + [.turnFinished(TurnUsage(inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0,
                                       durationMs: nil, outcome: .completed))], finishing: false)
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await waitUntil { !controller.model.isTurnRunning && !controller.model.items.isEmpty }
        let assistants = controller.model.items.compactMap { if case let .assistant(_, text) = $0 { text } else { nil } }
        #expect(assistants == [String(repeating: "a", count: 50)])
        await controller.close()

        let slow = FakeLiveSession(emitting: [.sessionStarted(id: "s2", model: nil), .turnStarted(.user)]
            + texts.prefix(2), finishing: false)
        let held = SessionController(engine: FakeEngine(session: slow), request: request, flushInterval: .seconds(60))
        await held.start()
        await waitUntil { held.hasHeldEvents }
        #expect(held.hasHeldEvents)
        #expect(held.model.items.isEmpty)
        slow.emit(.ended(exitCode: 0))
        await waitUntil { held.model.hasEnded }
        #expect(held.model.items == [.assistant(id: "m1", text: "aa")])
        #expect(!held.hasHeldEvents)
    }

    @Test func heldTextIsFlushedAfterTheInterval() async {
        let fake = FakeLiveSession(emitting: [
            .sessionStarted(id: "s1", model: nil),
            .turnStarted(.user),
            .assistantText(messageID: "m1", text: "a"),
        ], finishing: false)
        let controller = SessionController(engine: FakeEngine(session: fake), request: request,
                                           flushInterval: .milliseconds(20))
        await controller.start()
        await waitUntil { !controller.model.items.isEmpty }
        #expect(controller.model.items == [.assistant(id: "m1", text: "a")])
        #expect(controller.model.isLive)
        await controller.close()
    }

    @Test func streamEndFlushesHeldText() async {
        let fake = FakeLiveSession(emitting: [
            .sessionStarted(id: "s1", model: nil),
            .turnStarted(.user),
            .assistantText(messageID: "m1", text: "tail"),
        ])
        let controller = SessionController(engine: FakeEngine(session: fake), request: request,
                                           flushInterval: .seconds(60))
        await controller.start()
        await waitUntil { controller.model.hasEnded }
        #expect(controller.model.items == [.assistant(id: "m1", text: "tail")])
        #expect(controller.model.turns.first?.itemIDs == ["assistant-m1"])
    }

    @Test func sendAppliesHeldTextBeforeTheUserMessage() async {
        let fake = FakeLiveSession(emitting: [
            .sessionStarted(id: "s1", model: nil),
            .turnStarted(.user),
            .assistantText(messageID: "m1", text: "first"),
        ], finishing: false)
        let controller = SessionController(engine: FakeEngine(session: fake), request: request,
                                           flushInterval: .seconds(60))
        await controller.start()
        await waitUntil { controller.hasHeldEvents }
        #expect(controller.model.items.isEmpty)
        await controller.send("next")
        #expect(!controller.hasHeldEvents)
        let order = controller.model.items.map { if case .user = $0 { "user" } else { $0.id } }
        #expect(order == ["assistant-m1", "user"])
        await controller.close()
    }

    @Test func streamEndingWhileLiveClosesOutSession() async {
        let fake = FakeLiveSession(emitting: [
            .sessionStarted(id: "s1", model: nil),
            .turnStarted(.user),
            .taskStarted(TaskSnapshot(id: "t1", kind: .command, description: "d", toolCallID: nil, startedAt: nil)),
        ])
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await waitUntil { !controller.model.isLive && controller.model.sessionID != nil }
        #expect(!controller.model.isLive)
        #expect(!controller.model.isTurnRunning)
        #expect(controller.model.tasks.first?.status == .stopped)
    }

    @Test func openFailureSetsLastError() async {
        let controller = SessionController(engine: FakeEngine(session: nil), request: request)
        await controller.start()
        #expect(controller.model.lastError == "cannot open")
        #expect(!controller.model.isLive)
    }

    @Test func sendWhileIdleStartsTheSession() async {
        let fake = FakeLiveSession(emitting: [], finishing: false)
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        #expect(controller.canSend)
        await controller.send("hi")
        #expect(fake.sent == ["hi"])
        #expect(controller.model.items.count == 1)
        #expect(controller.model.lastError == nil)
        await controller.close()
    }

    @Test func sendWhileIdleShowsAFailedOpen() async {
        let controller = SessionController(engine: FakeEngine(session: nil), request: request)
        await controller.send("hi")
        #expect(controller.model.items.count == 1)
        #expect(controller.model.lastError == "cannot open")
        #expect(controller.canSend)
    }

    @Test func openWithNothingQueuedClearsAnEarlierOpenFailure() async {
        let engine = RetryEngine()
        let controller = SessionController(engine: engine, request: request)
        await controller.start()
        #expect(controller.model.lastError == "cannot open")
        let reopening = Task { await controller.startOrWaitForOpen() }
        await waitUntil { engine.isWaiting }
        #expect(controller.model.lastError == "cannot open")
        engine.release()
        await reopening.value
        #expect(controller.model.lastError == nil)
        #expect(engine.session.sent.isEmpty)
        await controller.close()
    }

    @Test func releasedControllerStillBringsItsModelToRest() async {
        let fake = FakeLiveSession(emitting: [.sessionStarted(id: "s1", model: nil), .turnStarted(.user)],
                                   finishing: false)
        var controller: SessionController? = SessionController(engine: FakeEngine(session: fake), request: request,
                                                               flushInterval: .seconds(60))
        await controller?.start()
        guard let model = controller?.model else { Issue.record("no controller"); return }
        await waitUntil { model.isTurnRunning }
        fake.emit(.assistantText(messageID: "m1", text: "held"))
        await waitUntil { controller?.hasHeldEvents == true }
        weak let released = controller
        controller = nil
        #expect(released == nil)
        fake.emit(.ended(exitCode: 0))
        await waitUntil { model.hasEnded }
        #expect(model.items == [.assistant(id: "m1", text: "held")])
        #expect(!model.isTurnRunning)
        #expect(!model.isLive)
        #expect(!model.canSend)
        await fake.close()
    }

    // MARK: History

    @Test func loadHistoryShowsTheSessionWithoutOpening() async throws {
        let messageID = UUID()
        let engine = HistoryEngine(entries: [
            .userMessage(id: messageID, text: "earlier"),
            .event(.turnStarted(.user)),
            .event(.assistantText(messageID: "m1", text: "reply")),
        ], session: FakeLiveSession(emitting: [.sessionStarted(id: "s1", model: nil)], finishing: false))
        let resumed = SessionRequest(folder: URL(fileURLWithPath: "/tmp"), resumeSessionID: "s1")
        let controller = SessionController(engine: engine, request: resumed)
        #expect(controller.request == resumed)
        await controller.loadHistory()
        #expect(controller.model.sessionID == "s1")
        #expect(controller.model.items == [.user(id: messageID, text: "earlier"), .assistant(id: "m1", text: "reply")])
        #expect(!controller.model.isTurnRunning)
        #expect(engine.openRequests.isEmpty)
        await controller.send("next")
        #expect(engine.openRequests == [resumed])
        let session = try #require(engine.session)
        await waitUntil { controller.model.isLive }
        #expect(session.sent == ["next"])
        #expect(controller.model.items.count == 3)
        #expect(controller.model.items.first == .user(id: messageID, text: "earlier"))
        await controller.close()
    }

    @Test func historyFailureShowsItsMessage() async {
        let engine = HistoryEngine(entries: [], failure: SendFailure("history unreadable"))
        let controller = SessionController(
            engine: engine, request: SessionRequest(folder: URL(fileURLWithPath: "/tmp"), resumeSessionID: "s1"))
        await controller.loadHistory()
        #expect(controller.model.lastError == "history unreadable")
        #expect(controller.model.sessionID == "s1")
        #expect(engine.openRequests.isEmpty)
    }

    @Test func sendAfterCloseSetsError() async {
        let fake = FakeLiveSession(emitting: [], finishing: false)
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await controller.close()
        await controller.send("late")
        #expect(fake.sent.isEmpty)
        #expect(controller.model.lastError != nil)
    }

    private func task(_ id: String) -> TaskSnapshot {
        TaskSnapshot(id: id, kind: .command, description: "d", toolCallID: nil, startedAt: nil)
    }

    // MARK: Start and close lifecycle

    @Test func overlappingStartsOpenOnce() async {
        let engine = GatedEngine(emitting: [.sessionStarted(id: "s1", model: nil)])
        let controller = SessionController(engine: engine, request: request)
        let first = Task { await controller.start() }
        await waitUntil { engine.openCalls == 1 }
        let secondReturned = Flag()
        let second = Task {
            await controller.start()
            secondReturned.value = true
        }
        // Wait until the second start returns or reaches the engine.
        await waitUntil { secondReturned.value || engine.openCalls == 2 }
        engine.release()
        await first.value
        await second.value
        #expect(engine.openCalls == 1)
        #expect(engine.sessions.count == 1)
        await controller.close()
        #expect(engine.sessions.allSatisfy { $0.isClosed })
    }

    @Test func closeDuringOpenClosesTheOpenedSession() async {
        let engine = GatedEngine(emitting: [.sessionStarted(id: "s1", model: nil), .turnStarted(.user)])
        let controller = SessionController(engine: engine, request: request)
        let start = Task { await controller.start() }
        await waitUntil { engine.openCalls == 1 }
        let closeEntered = Flag()
        let close = Task {
            closeEntered.value = true
            await controller.close()
        }
        // Once the flag is visible here, close() has run up to its first suspension.
        await waitUntil { closeEntered.value }
        engine.release()
        await close.value
        // close() returned only after the session that was opening had been closed.
        #expect(engine.sessions.count == 1)
        #expect(engine.sessions.first?.isClosed == true)
        await start.value
        await controller.start()  // closed is final: no second open
        #expect(engine.openCalls == 1)
        #expect(!controller.model.isLive)
        #expect(!controller.model.isTurnRunning)
    }

    @Test func closeDuringFailingOpenIsNotAnError() async {
        let engine = GatedEngine(failsToOpen: true)
        let controller = SessionController(engine: engine, request: request)
        let start = Task { await controller.start() }
        await waitUntil { engine.openCalls == 1 }
        let closeEntered = Flag()
        let close = Task {
            closeEntered.value = true
            await controller.close()
        }
        await waitUntil { closeEntered.value }
        engine.release()
        await close.value
        await start.value
        #expect(controller.model.lastError == nil)
        #expect(engine.openCalls == 1)
    }

    // MARK: End of stream without .ended

    @Test func streamEndingBeforeInitClosesOutTurnAndTasks() async {
        let fake = FakeLiveSession(emitting: [.turnStarted(.user), .taskStarted(task("t1"))])
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await waitUntil { controller.model.tasks.first?.status == .stopped }
        #expect(controller.model.tasks.first?.status == .stopped)
        #expect(!controller.model.isTurnRunning)
        #expect(!controller.model.isLive)
        await controller.close()
    }

    @Test func closeBeforeInitClosesOutTurnAndTasks() async {
        let fake = FakeLiveSession(emitting: [.turnStarted(.user), .taskStarted(task("t1"))], finishing: false)
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await waitUntil { controller.model.tasks.count == 1 }
        await controller.close()
        #expect(fake.isClosed)
        #expect(controller.model.tasks.first?.status == .stopped)
        #expect(!controller.model.isTurnRunning)
        #expect(!controller.model.isLive)
    }

    // MARK: Failures that show nothing

    @Test func unexpectedStreamEndSetsError() async {
        let fake = FakeLiveSession(emitting: [.sessionStarted(id: "s1", model: nil), .turnStarted(.user)])
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await waitUntil { controller.model.lastError != nil }
        #expect(controller.model.lastError == "The agent stopped unexpectedly.")
        #expect(!controller.model.isLive)
        await controller.close()
    }

    @Test func userCloseIsNotAnError() async {
        let fake = FakeLiveSession(emitting: [.sessionStarted(id: "s1", model: nil), .turnStarted(.user)],
                                   finishing: false)
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await waitUntil { controller.model.isLive }
        await controller.close()
        #expect(controller.model.lastError == nil)
        #expect(!controller.model.isLive)
        #expect(!controller.model.isTurnRunning)
    }

    // MARK: close() lets the final events drain

    @Test func closeLetsFinalEventsDrain() async {
        let fake = FakeLiveSession(
            emitting: [.sessionStarted(id: "s1", model: nil), .taskStarted(task("t1"))],
            finishing: false,
            closeEvents: [.taskFinished(id: "t1", status: .completed, outputFile: nil, summary: nil),
                          .ended(exitCode: 0)])
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await waitUntil { controller.model.tasks.count == 1 }
        await controller.close()
        #expect(controller.model.tasks.first?.status == .completed)
        #expect(!controller.model.isLive)
        #expect(controller.model.lastError == nil)
    }

    @Test func closeIsBoundedWhenStreamNeverFinishes() async {
        let fake = FakeLiveSession(
            emitting: [.sessionStarted(id: "s1", model: nil), .turnStarted(.user), .taskStarted(task("t1"))],
            finishing: false, finishesOnClose: false)
        let controller = SessionController(engine: FakeEngine(session: fake), request: request,
                                           drainTimeout: .milliseconds(50))
        await controller.start()
        await waitUntil { controller.model.tasks.count == 1 }
        await controller.close()  // returns although the stream never finishes
        #expect(fake.isClosed)
        #expect(!controller.model.isLive)
        #expect(!controller.model.isTurnRunning)
        #expect(controller.model.tasks.first?.status == .stopped)
        #expect(controller.model.lastError == nil)
    }

    @Test func concurrentClosesBothWaitForTheClose() async {
        let engine = GatedEngine(emitting: [.sessionStarted(id: "s1", model: nil)])
        let controller = SessionController(engine: engine, request: request)
        let start = Task { await controller.start() }
        await waitUntil { engine.openCalls == 1 }
        let entered = Flag()
        let first = Task {
            entered.value = true
            await controller.close()
            return engine.sessions.first?.isClosed == true
        }
        await waitUntil { entered.value }
        let second = Task {
            await controller.close()
            return engine.sessions.first?.isClosed == true
        }
        engine.release()
        #expect(await first.value)
        #expect(await second.value)
        await start.value
        #expect(engine.openCalls == 1)
    }

    @Test func closeBeforeStartMakesStartANoOp() async {
        let engine = GatedEngine()
        engine.release()
        let controller = SessionController(engine: engine, request: request)
        await controller.close()
        await controller.start()
        #expect(engine.openCalls == 0)
    }

    @Test func openFailureAllowsRetry() async {
        let engine = GatedEngine(failsToOpen: true)
        engine.release()
        let controller = SessionController(engine: engine, request: request)
        await controller.start()
        await controller.start()  // a failed open went back to idle, so this opens again
        #expect(engine.openCalls == 2)
        #expect(controller.model.lastError == "cannot open")
    }

    @Test func sendFailureSetsLastError() async {
        let fake = FakeLiveSession(emitting: [], finishing: false, sendError: SendFailure())
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await controller.send("hi")
        #expect(controller.model.items.count == 1)
        #expect(controller.model.lastError == "pipe closed")
        await controller.close()
    }

    @Test func realEndedIsNotFollowedBySyntheticEnd() async {
        let fake = FakeLiveSession(emitting: [.sessionStarted(id: "s1", model: nil), .ended(exitCode: 0)])
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await controller.eventLoopFinished()
        // A synthetic end after the real one would add "The agent stopped unexpectedly."
        #expect(controller.model.lastError == nil)
        #expect(!controller.model.isLive)
        await controller.close()
    }

    @Test func userCloseWithNonZeroExitIsNotAnError() async {
        let fake = FakeLiveSession(
            emitting: [.sessionStarted(id: "s1", model: nil), .turnStarted(.user), .taskStarted(task("t1"))],
            finishing: false,
            closeEvents: [.ended(exitCode: 143)])
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await waitUntil { controller.model.tasks.count == 1 }
        await controller.close()
        #expect(fake.isClosed)
        #expect(controller.model.lastError == nil)
        #expect(!controller.model.isLive)
        #expect(!controller.model.isTurnRunning)
        #expect(controller.model.tasks.first?.status == .stopped)
    }

    @Test func failureDuringUserCloseStillShows() async {
        let fake = FakeLiveSession(
            emitting: [.sessionStarted(id: "s1", model: nil)],
            finishing: false,
            closeEvents: [.failure(message: "disk full"), .ended(exitCode: 1)])
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await waitUntil { controller.model.isLive }
        await controller.close()
        #expect(controller.model.lastError == "disk full")
    }

    // MARK: Late final events and sends around the end

    @Test func closeWaitsForFinalEventsThatArriveLate() async {
        let fake = FakeLiveSession(
            emitting: [.sessionStarted(id: "s1", model: nil), .taskStarted(task("t1"))],
            finishing: false,
            closeEvents: [.taskFinished(id: "t1", status: .completed, outputFile: nil, summary: nil),
                          .ended(exitCode: 0)],
            closeEventsDelay: .milliseconds(50))
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await waitUntil { controller.model.tasks.count == 1 }
        await controller.close()
        #expect(controller.model.tasks.first?.status == .completed)
        #expect(!controller.model.isLive)
        #expect(controller.model.lastError == nil)
    }

    @Test func sendsWhileOpeningAreDeliveredInOrder() async throws {
        let engine = GatedEngine(emitting: [.sessionStarted(id: "s1", model: nil)])
        let controller = SessionController(engine: engine, request: request)
        #expect(controller.canSend)
        let start = Task { await controller.start() }
        await waitUntil { engine.openCalls == 1 }
        #expect(controller.canSend)
        await controller.send("one")
        await controller.send("two")
        #expect(controller.model.lastError == nil)
        engine.release()
        await controller.send("three")  // still opening or already open: either way after "two"
        await start.value
        await controller.send("four")
        let session = try #require(engine.sessions.first)
        await waitUntil { session.sent.count == 4 }
        #expect(session.sent == ["one", "two", "three", "four"])
        #expect(controller.model.items.count == 4)
        #expect(controller.model.lastError == nil)
        #expect(controller.canSend)
        await controller.close()
        #expect(!controller.canSend)
    }

    @Test func sendsWhileOpeningStayRecordedWhenOpenFails() async {
        let engine = GatedEngine(failsToOpen: true)
        let controller = SessionController(engine: engine, request: request)
        let start = Task { await controller.start() }
        await waitUntil { engine.openCalls == 1 }
        await controller.send("one")
        await controller.send("two")
        engine.release()
        await start.value
        #expect(controller.model.items.count == 2)
        #expect(controller.model.lastError == "cannot open")
        #expect(controller.canSend)
        await controller.send("three")
        #expect(engine.openCalls == 2)
        #expect(controller.model.items.count == 3)
    }

    @Test func messagesFromAFailedOpenAreDeliveredWhenAnOpenSucceeds() async {
        let engine = RetryEngine()
        let controller = SessionController(engine: engine, request: request)
        await controller.send("one")
        #expect(controller.model.lastError == "cannot open")
        let retry = Task { await controller.send("two") }
        await waitUntil { engine.isWaiting }
        #expect(controller.model.lastError == "cannot open")
        #expect(controller.model.items.count == 2)
        engine.release()
        await retry.value
        await waitUntil { engine.session.sent.count == 2 }
        #expect(engine.session.sent == ["one", "two"])
        #expect(engine.session.sentInputs.map(\.id.uuidString) == controller.model.items.map(\.id))
        #expect(controller.model.lastError == nil)
        await controller.close()
    }

    /// A send after the end is recorded, not forwarded, and keeps the error that explains the end.
    @Test func sendAfterSessionEndedIsNotForwardedAndKeepsTheError() async {
        let fake = FakeLiveSession(emitting: [.sessionStarted(id: "s1", model: nil), .ended(exitCode: 3)])
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await controller.eventLoopFinished()
        #expect(controller.model.lastError == "The agent exited with code 3.")
        #expect(!controller.canSend)
        await controller.send("x")
        #expect(fake.sent.isEmpty)
        #expect(controller.model.items.count == 1)
        #expect(controller.model.lastError == "The agent exited with code 3.")
        await controller.close()
    }

    /// With no error shown (a clean exit), a send after the end says the session has ended.
    @Test func sendAfterCleanEndSaysTheSessionHasEnded() async {
        let fake = FakeLiveSession(emitting: [.sessionStarted(id: "s1", model: nil), .ended(exitCode: 0)])
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await controller.eventLoopFinished()
        #expect(controller.model.lastError == nil)
        await controller.send("x")
        #expect(fake.sent.isEmpty)
        #expect(controller.model.items.count == 1)
        #expect(controller.model.lastError == "The session has ended.")
        await controller.close()
    }

    @Test func sendFailureCausedByUserCloseIsNotAnError() async {
        let session = HangingSendSession()
        let controller = SessionController(engine: OneSessionEngine(session: session), request: request)
        await controller.start()
        let send = Task { await controller.send("hi") }
        await waitUntil { session.isSending }
        await controller.close()
        await send.value
        #expect(controller.model.lastError == nil)
    }

    /// A send pending when the CLI ends with its own error fails afterwards; the CLI's error stays.
    @Test func sendFailingAfterTheSessionEndedKeepsTheCLIError() async {
        let session = EndsWhileSendingSession()
        let controller = SessionController(engine: OneSessionEngine(session: session), request: request)
        await controller.start()
        let send = Task { await controller.send("hi") }
        await waitUntil { session.isSending }
        #expect(session.isSending)
        session.endWithError("Not logged in", exitCode: 1)
        await waitUntil { !controller.canSend }
        #expect(!controller.canSend)
        #expect(controller.model.lastError == "Not logged in")
        session.releaseSend()
        await send.value
        #expect(controller.model.lastError == "Not logged in")
        await controller.close()
    }

    @Test func controllerPassesClockToModel() async {
        let fixed = Date(timeIntervalSince1970: 42)
        let fake = FakeLiveSession(emitting: [.sessionStarted(id: "s1", model: nil), .taskStarted(task("t1"))],
                                   finishing: false)
        let controller = SessionController(engine: FakeEngine(session: fake), request: request, now: { fixed })
        await controller.start()
        await waitUntil { controller.model.tasks.count == 1 }
        await controller.close()
        #expect(controller.model.tasks.first?.endedAt == fixed)
    }

    // MARK: - terminateNow (app quit)

    @Test func terminateNowReachesTheOpenSession() async {
        let fake = FakeLiveSession(emitting: [.sessionStarted(id: "s1", model: nil)], finishing: false)
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        controller.terminateNow()
        #expect(fake.terminateNowCalls == 1)
        await controller.close()
    }

    /// The app quits while `close()` is still in its grace period.
    @Test(.timeLimit(.minutes(1)))
    func terminateNowReachesASessionWhoseCloseIsInFlight() async {
        let session = StubbornSession()
        let controller = SessionController(engine: OneSessionEngine(session: session), request: request)
        await controller.start()
        let closing = Task { await controller.close() }
        await waitUntil { session.closeStarted }
        #expect(session.closeStarted)
        controller.terminateNow()
        await closing.value
        #expect(!session.closeTimedOut, "terminateNow() did not reach the closing session")
        #expect(!controller.model.isLive)
    }

    /// A quit while the session is still opening stops it as soon as the open returns.
    @Test func terminateNowWhileOpeningStopsTheSessionOnceOpen() async throws {
        let engine = GatedEngine(emitting: [.sessionStarted(id: "s1", model: nil)])
        let controller = SessionController(engine: engine, request: request)
        let start = Task { await controller.start() }
        await waitUntil { engine.openCalls == 1 }
        controller.terminateNow()
        engine.release()
        await start.value
        let session = try #require(engine.sessions.first)
        #expect(session.terminateNowCalls == 1)
        await controller.close()
    }

    /// Same, when the window also closed while opening: `close()` owns the opened session.
    @Test func terminateNowWhileOpeningAndClosingStopsTheOpenedSession() async throws {
        let engine = GatedEngine(emitting: [.sessionStarted(id: "s1", model: nil)])
        let controller = SessionController(engine: engine, request: request)
        let start = Task { await controller.start() }
        await waitUntil { engine.openCalls == 1 }
        let closing = Task { await controller.close() }
        await waitUntil { !controller.canSend }
        controller.terminateNow()
        engine.release()
        await start.value
        await closing.value
        let session = try #require(engine.sessions.first)
        #expect(session.terminateNowCalls == 1)
    }

    // MARK: - Commands

    private func approval(_ id: String) -> ApprovalRequest {
        ApprovalRequest(id: id, toolCallID: "call-" + id,
                        kind: .tool(name: "Bash", summary: "ls", detail: nil, canAllowForSession: false))
    }

    @Test func sendUsesOneIDForThreadAndEngine() async throws {
        let fake = FakeLiveSession(emitting: [], finishing: false)
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await controller.send("hi")
        guard case .user(let id, _)? = controller.model.items.first else { Issue.record("no user item"); return }
        let input = try #require(fake.sentInputs.first)
        #expect(input.id == id)
        await controller.close()
    }

    @Test func controlsReachTheSession() async {
        let fake = FakeLiveSession(emitting: [.sessionStarted(id: "s1", model: nil)], finishing: false)
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await controller.interrupt()
        await controller.setModel("sonnet")
        await controller.setEffort("low")
        await controller.setPermissionMode("plan")
        await controller.stopTask(id: "b1")
        #expect(fake.performed == [.interrupt, .setModel("sonnet"), .setEffort("low"), .setPermissionMode("plan"),
                                   .stopTask(id: "b1")])
        #expect(controller.model.lastError == nil)
        await controller.close()
    }

    @Test func controlsAreNoOpsWhenNotOpen() async {
        let fake = FakeLiveSession(emitting: [.sessionStarted(id: "s1", model: nil), .ended(exitCode: 0)])
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.interrupt()
        await controller.respond(to: "a1", with: .allow)
        #expect(fake.performed.isEmpty)
        #expect(fake.responses.isEmpty)
        #expect(controller.model.lastError == nil)
        await controller.start()
        await controller.eventLoopFinished()
        await controller.interrupt()
        await controller.setModel("sonnet")
        await controller.stopTask(id: "b1")
        await controller.respond(to: "a1", with: .allow)
        #expect(fake.performed.isEmpty)
        #expect(fake.responses.isEmpty)
        #expect(controller.model.lastError == nil)
        await controller.close()
    }

    @Test func rejectedControlShowsItsMessage() async {
        let fake = FakeLiveSession(
            emitting: [.sessionStarted(id: "s1", model: nil)], finishing: false,
            controlFailure: (.setPermissionMode("plan"), SendFailure("Cannot set permission mode")))
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await controller.setPermissionMode("plan")
        #expect(controller.model.lastError == "Cannot set permission mode")
        await controller.close()
    }

    @Test func respondRemovesTheCardFirst() async {
        let fake = FakeLiveSession(emitting: [.sessionStarted(id: "s1", model: nil), .approvalRequested(approval("a1"))],
                                   finishing: false, holdsResponses: true)
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await waitUntil { controller.model.pendingApprovals.count == 1 }
        let responding = Task { await controller.respond(to: "a1", with: .allow) }
        await waitUntil { fake.isHoldingResponse }
        #expect(controller.model.pendingApprovals.isEmpty)
        fake.releaseResponse()
        await responding.value
        #expect(fake.responses == [RecordedResponse(requestID: "a1", decision: .allow)])
        #expect(controller.model.lastError == nil)
        await controller.close()
    }

    @Test func respondToWithdrawnRequestShowsNoError() async {
        let fake = FakeLiveSession(emitting: [.sessionStarted(id: "s1", model: nil), .approvalRequested(approval("a1"))],
                                   finishing: false, respondError: ApprovalNotPending())
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await waitUntil { controller.model.pendingApprovals.count == 1 }
        await controller.respond(to: "a1", with: .deny(message: "no"))
        #expect(controller.model.pendingApprovals.isEmpty)
        #expect(controller.model.lastError == nil)
        await controller.close()
    }

    @Test func respondFailureShowsItsMessage() async {
        let fake = FakeLiveSession(emitting: [.sessionStarted(id: "s1", model: nil), .approvalRequested(approval("a1"))],
                                   finishing: false, respondError: SendFailure())
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await waitUntil { controller.model.pendingApprovals.count == 1 }
        await controller.respond(to: "a1", with: .allow)
        #expect(controller.model.lastError == "pipe closed")
        await controller.close()
    }

    @Test func stopTaskMarksStoppingOnly() async {
        let fake = FakeLiveSession(emitting: [.sessionStarted(id: "s1", model: nil), .taskStarted(task("b1"))],
                                   finishing: false)
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await waitUntil { controller.model.tasks.count == 1 }
        await controller.stopTask(id: "b1")
        #expect(controller.model.stoppingTaskIDs == ["b1"])
        #expect(controller.model.tasks.first?.status == .running)
        #expect(fake.performed == [.stopTask(id: "b1")])
        await controller.close()
    }

    @Test func failedStopTaskCanBeRetried() async {
        let fake = FakeLiveSession(emitting: [.sessionStarted(id: "s1", model: nil), .taskStarted(task("b1"))],
                                   finishing: false,
                                   controlFailure: (.stopTask(id: "b1"), SendFailure("Cannot stop task")))
        let controller = SessionController(engine: FakeEngine(session: fake), request: request)
        await controller.start()
        await waitUntil { controller.model.tasks.count == 1 }
        await controller.stopTask(id: "b1")
        #expect(controller.model.stoppingTaskIDs.isEmpty)
        #expect(controller.model.tasks.first?.status == .running)
        #expect(controller.model.lastError == "Cannot stop task")
        await controller.stopTask(id: "b1")
        #expect(fake.performed == [.stopTask(id: "b1"), .stopTask(id: "b1")])
        await controller.close()
    }

    /// `send("two")` runs in the same main-actor job in which `start()` resumes from the open and returns.
    @Test func queuedFlushHappensInTheOpeningStep() async throws {
        let engine = GatedEngine(emitting: [.sessionStarted(id: "s1", model: nil)])
        let controller = SessionController(engine: engine, request: request)
        let starting = Task {
            await controller.start()
            await controller.send("two")
        }
        await waitUntil { engine.openCalls == 1 }
        await controller.send("one")
        engine.release()
        await starting.value
        let session = try #require(engine.sessions.first)
        await waitUntil { session.sent.count == 2 }
        #expect(session.sent == ["one", "two"])
        #expect(session.sentInputs.map(\.id.uuidString) == controller.model.items.map(\.id))
        await controller.close()
    }

    @Test func seedComesFromTheRequest() async {
        let engine = GatedEngine()
        let seeded = SessionRequest(folder: URL(fileURLWithPath: "/tmp"), model: "opus", effort: "high",
                                    permissionMode: "auto")
        let controller = SessionController(engine: engine, request: seeded)
        let starting = Task { await controller.start() }
        await waitUntil { engine.openCalls == 1 }
        #expect(controller.model.model == "opus")
        #expect(controller.model.effort == "high")
        #expect(controller.model.permissionMode == "auto")
        engine.release()
        await starting.value
        await controller.close()
    }

    @Test func controlFailingAfterEndKeepsTheEndError() async {
        let session = EndsWhileSendingSession()
        let controller = SessionController(engine: OneSessionEngine(session: session), request: request)
        await controller.start()
        let interrupting = Task { await controller.interrupt() }
        await waitUntil { session.isSending }
        session.endWithError("Not logged in", exitCode: 1)
        await waitUntil { !controller.canSend }
        session.releaseSend()
        await interrupting.value
        #expect(controller.model.lastError == "Not logged in")
        await controller.close()
    }

    @Test func controlFailingAfterUserCloseIsNotAnError() async {
        let session = HangingSendSession()
        let controller = SessionController(engine: OneSessionEngine(session: session), request: request)
        await controller.start()
        let interrupting = Task { await controller.interrupt() }
        await waitUntil { session.isSending }
        await controller.close()
        await interrupting.value
        #expect(controller.model.lastError == nil)
    }
}
