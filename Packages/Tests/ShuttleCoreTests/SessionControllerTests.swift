import Foundation
import Synchronization
import Testing
@testable import ShuttleCore

private final class FakeLiveSession: LiveSession {
    let events: AsyncStream<EngineEvent>
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private let sentTexts = Mutex<[String]>([])
    private let closed = Mutex(false)
    private let terminations = Mutex(0)

    private let closeEvents: [EngineEvent]
    private let closeEventsDelay: Duration?
    private let finishesOnClose: Bool
    private let sendError: (any Error)?

    /// `closeEvents` are yielded by `close()` before it finishes the stream, as a real
    /// session yields its final events (a task's outcome, `.ended`) when it shuts down.
    /// `finishesOnClose: false` breaks the `LiveSession.close()` contract on purpose.
    /// With `closeEventsDelay`, `close()` returns at once and the close events (then the
    /// stream's end) arrive from another task after the delay.
    init(emitting scripted: [EngineEvent], finishing: Bool = true, closeEvents: [EngineEvent] = [],
         closeEventsDelay: Duration? = nil, finishesOnClose: Bool = true, sendError: (any Error)? = nil) {
        (events, continuation) = AsyncStream.makeStream()
        self.closeEvents = closeEvents
        self.closeEventsDelay = closeEventsDelay
        self.finishesOnClose = finishesOnClose
        self.sendError = sendError
        scripted.forEach { continuation.yield($0) }
        if finishing { continuation.finish() }
    }

    var sent: [String] { sentTexts.withLock { $0 } }
    var isClosed: Bool { closed.withLock { $0 } }
    var terminateNowCalls: Int { terminations.withLock { $0 } }

    func terminateNow() { terminations.withLock { $0 += 1 } }

    func send(_ input: UserInput) async throws {
        if let sendError { throw sendError }
        sentTexts.withLock { $0.append(input.text) }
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

/// An engine whose `open` waits until the test calls `release()`, so a test can act
/// while an open is in flight. Every successful open returns a new session.
private final class GatedEngine: AgentEngine {
    private struct State {
        var calls = 0
        var released = false
        var waiters: [CheckedContinuation<Void, Never>] = []
        var sessions: [FakeLiveSession] = []
    }

    let descriptor = EngineDescriptor(id: .claude, displayName: "Fake", cliName: "fake")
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

/// A session whose `send` hangs until `close()`, then throws, as a real pipe write
/// fails once the process is gone.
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

    func close() async {
        pending.withLock { waiter in
            waiter?.resume()
            waiter = nil
        }
        continuation.yield(.ended(exitCode: 0))
        continuation.finish()
    }

    func terminateNow() {}
}

/// A session whose `send` hangs until the test releases it, then throws, while the test
/// ends the event stream meanwhile: as when the CLI exits with its own error ("Not logged
/// in") while a pipe write is still pending, and the write then fails.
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

    func close() async {
        releaseSend()
        continuation.finish()
    }

    func terminateNow() {}
}

/// A session whose process ignores the stdin close: `close()` waits until
/// `terminateNow()` stops it, as a real CLI busy with work keeps running through the
/// close grace until it is signalled. After `grace` the close gives up waiting and
/// records that it timed out (a real session would then send its own SIGTERM).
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

private struct OneSessionEngine: AgentEngine {
    let descriptor = EngineDescriptor(id: .claude, displayName: "Fake", cliName: "fake")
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
    var errorDescription: String? { "pipe closed" }
}

private struct FakeEngine: AgentEngine {
    let descriptor = EngineDescriptor(id: .claude, displayName: "Fake", cliName: "fake")
    let session: FakeLiveSession?

    func availability() async -> EngineAvailability { .missing(cliName: "fake") }
    func open(_ request: SessionRequest) async throws -> any LiveSession {
        guard let session else { throw OpenFailure() }
        return session
    }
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

    @Test func sendWithoutLiveSessionRecordsMessageAndSetsError() async {
        let controller = SessionController(engine: FakeEngine(session: nil), request: request)
        await controller.send("hi")
        #expect(controller.model.items.count == 1)
        #expect(controller.model.lastError != nil)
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

    // MARK: I1 start/close lifecycle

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
        // Either the second start returns at once (fixed) or it reaches the engine too (bug).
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

    // MARK: I2 end of stream without .ended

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

    // MARK: I3 failures that show nothing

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

    // MARK: Fix round 2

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
        #expect(!controller.canSend)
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
        #expect(!controller.canSend)
    }

    /// Ruling K: a send after the session ended is recorded, not forwarded, and does not
    /// replace the error that explains the end (here the crash's exit code).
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

    /// A send pending when the CLI ends with its own error fails afterwards; the CLI's
    /// error stays, not the failed write's.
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

    /// The window closed and `close()` is still in its grace period when the app quits:
    /// the session must still be stopped, and the pending close then finishes.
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
}
