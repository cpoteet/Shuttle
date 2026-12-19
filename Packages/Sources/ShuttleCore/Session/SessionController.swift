import Foundation

// See docs/notes/implementation-notes.md#session-controller-lifecycle
@MainActor
public final class SessionController {
    public let model: SessionModel
    private let engine: any AgentEngine
    private let request: SessionRequest
    private let drainTimeout: Duration

    private enum Phase {
        case idle
        case opening(Task<any LiveSession, any Error>)
        case open(any LiveSession, eventLoop: Task<Void, Never>)
        /// The close work, so a second `close()` waits for the same completion.
        case closed(Task<Void, Never>)
    }

    private var phase: Phase = .idle
    /// `.ended` arrived or the event stream finished.
    private var sessionEnded = false
    private var queuedWhileOpening: [UserInput] = []
    /// Each new delivery waits for this one; see docs/notes/implementation-notes.md#send-order
    private var lastDelivery: Task<Void, Never>?
    /// Kept for `terminateNow()` once a `close()` in progress no longer holds it in `phase`.
    private var openedSession: (any LiveSession)?
    /// `terminateNow()` was called: a session that finishes opening later is stopped at once.
    private var terminateRequested = false

    /// `drainTimeout` bounds how long `close()` waits for the last events after the session's own close.
    public init(engine: any AgentEngine, request: SessionRequest, drainTimeout: Duration = .seconds(2),
                now: @escaping @Sendable () -> Date = Date.init) {
        self.engine = engine
        self.request = request
        self.drainTimeout = drainTimeout
        self.model = SessionModel(now: now)
    }

    /// True while opening, or while open and not ended. Observable through `model.canSend`.
    public var canSend: Bool { model.canSend }

    public func start() async {
        guard case .idle = phase else { return }
        model.seed(model: request.model, effort: request.effort, permissionMode: request.permissionMode)
        let engine = engine
        let request = request
        let opening = Task { try await engine.open(request) }
        phase = .opening(opening)
        model.canSend = true

        let result = await opening.result
        // A close() during the open owns the opened session; it awaits `opening` and closes it.
        guard case .opening(let current) = phase, current == opening else { return }
        let queued = queuedWhileOpening
        queuedWhileOpening = []
        switch result {
        case .failure(let error):
            phase = .idle
            model.canSend = false
            model.apply(.failure(message: Self.describe(error)))
        case .success(let live):
            adopt(live)
            phase = .open(live, eventLoop: runEventLoop(live))
            // Same main-actor step as the open, so any later send chains after these.
            if !queued.isEmpty { _ = deliverInOrder(queued) }
        }
    }

    public func send(_ text: String) async {
        let input = UserInput(text: text)
        switch phase {
        case .opening:
            model.recordUserMessage(text, id: input.id)
            queuedWhileOpening.append(input)
        case .open where sessionEnded:
            // See docs/notes/implementation-notes.md#sends-after-the-session-ended
            model.recordUserMessage(text, id: input.id, clearsError: false)
            if model.lastError == nil { model.apply(.failure(message: "The session has ended.")) }
        case .open:
            model.recordUserMessage(text, id: input.id)
            await deliverInOrder([input]).value
        case .idle, .closed:
            model.recordUserMessage(text, id: input.id)
            model.apply(.failure(message: "No live session to send to."))
        }
    }

    private func deliverInOrder(_ inputs: [UserInput]) -> Task<Void, Never> {
        let previous = lastDelivery
        let delivery = Task { [weak self] in
            await previous?.value
            for input in inputs { await self?.deliver(input) }
        }
        lastDelivery = delivery
        return delivery
    }

    private func deliver(_ input: UserInput) async {
        // Closed or ended since the message was accepted: the end is already explained.
        guard let session = liveSession else { return }
        do {
            try await session.send(input)
        } catch {
            report(error)
        }
    }

    // MARK: - Commands

    public func interrupt() async { await perform(.interrupt) }

    public func setModel(_ model: String) async { await perform(.setModel(model)) }

    public func setEffort(_ effort: String) async { await perform(.setEffort(effort)) }

    public func setPermissionMode(_ mode: String) async { await perform(.setPermissionMode(mode)) }

    /// The row changes only when the engine reports the task's end.
    public func stopTask(id: String) async {
        guard let session = liveSession else { return }
        model.noteStopRequested(taskID: id)
        do {
            try await session.perform(.stopTask(id: id))
        } catch {
            model.noteStopFailed(taskID: id)
            report(error)
        }
    }

    public func respond(to requestID: String, with decision: ApprovalDecision) async {
        guard let session = liveSession else { return }
        model.removeApproval(id: requestID)
        do {
            try await session.respond(to: requestID, with: decision)
        } catch is ApprovalNotPending {
        } catch {
            report(error)
        }
    }

    private func perform(_ control: SessionControl) async {
        guard let session = liveSession else { return }
        do {
            try await session.perform(control)
        } catch {
            report(error)
        }
    }

    private var liveSession: (any LiveSession)? {
        guard case .open(let session, _) = phase, !sessionEnded else { return nil }
        return session
    }

    // See docs/notes/implementation-notes.md#sends-after-the-session-ended
    private func report(_ error: any Error) {
        guard !isClosed else { return }
        if sessionEnded {
            if model.lastError == nil { model.apply(.failure(message: "The session has ended.")) }
        } else {
            model.apply(.failure(message: Self.describe(error)))
        }
    }

    /// For tests.
    func eventLoopFinished() async {
        if case .open(_, let eventLoop) = phase { await eventLoop.value }
    }

    public func close() async {
        // See docs/notes/implementation-notes.md#user-close-is-not-an-error
        model.noteUserCloseRequested()
        model.canSend = false
        queuedWhileOpening = []
        let closing: Task<Void, Never>
        switch phase {
        case .idle:
            closing = Task {}
        case .opening(let opening):
            // Whatever the open returns is closed here; the model never saw this session.
            closing = Task {
                guard let live = try? await opening.value else { return }
                self.adopt(live)
                await live.close()
            }
        case .open(let live, let eventLoop):
            let drainTimeout = drainTimeout
            closing = Task {
                await live.close()
                await Self.drain(eventLoop, within: drainTimeout)
            }
        case .closed(let inProgress):
            closing = inProgress
        }
        phase = .closed(closing)
        await closing.value
    }

    // See docs/notes/implementation-notes.md#quitting-the-app
    public func terminateNow() {
        terminateRequested = true
        openedSession?.terminateNow()
    }

    private func adopt(_ live: any LiveSession) {
        openedSession = live
        if terminateRequested { live.terminateNow() }
    }

    private func markSessionEnded() {
        sessionEnded = true
        model.canSend = false
    }

    private var isClosed: Bool {
        if case .closed = phase { true } else { false }
    }

    private func runEventLoop(_ live: any LiveSession) -> Task<Void, Never> {
        let model = model
        let events = live.events
        return Task { [weak self] in
            var sawEnded = false
            for await event in events {
                model.apply(event)
                if case .ended = event {
                    sawEnded = true
                    self?.markSessionEnded()
                }
            }
            // Finished or cancelled without `.ended`: close out so nothing reads as still running.
            if !sawEnded {
                model.applyStreamEndWithoutExit(closedByUser: self?.isClosed ?? false)
            }
            self?.markSessionEnded()
        }
    }

    /// Cancels the loop after `timeout`, but returns only once it has finished.
    private static func drain(_ eventLoop: Task<Void, Never>, within timeout: Duration) async {
        let timer = Task {
            try? await Task.sleep(for: timeout)
            if !Task.isCancelled { eventLoop.cancel() }
        }
        await eventLoop.value
        timer.cancel()
    }

    private static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}
