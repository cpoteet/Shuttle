import Foundation

/// Runs one `LiveSession` and feeds its events to `model`.
///
/// Lifecycle: idle → opening → open → closed. `start()` only acts when idle; a failed
/// open goes back to idle so `start()` can be tried again. `close()` is final from any
/// state (closing an idle controller means a later `start()` does nothing), and every
/// `close()` call returns only when the whole close has finished.
///
/// Sending: a message sent while the session is opening is queued and delivered, in
/// order, once it is open. Every delivery goes through one chain, so messages reach the
/// session in the order they were sent. After the session has ended, a send is recorded
/// but not delivered, and it leaves an error that explains the end in place.
///
/// Quitting: `terminateNow()` stops the session's process without waiting, in any phase,
/// including while a `close()` is still waiting for the process to exit.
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
        /// Holds the close work so a second `close()` waits for the same completion.
        case closed(Task<Void, Never>)
    }

    private var phase: Phase = .idle
    /// The open session's event stream has ended (`.ended` arrived or the stream finished).
    private var sessionEnded = false
    /// Texts sent while opening, delivered in order once the session is open.
    private var queuedWhileOpening: [String] = []
    /// The last delivery; each new one waits for it, which keeps sends in order.
    private var lastDelivery: Task<Void, Never>?
    /// The session the open returned, kept for `terminateNow()` after the phase has moved
    /// on (a `close()` in progress no longer holds it in `phase`).
    private var openedSession: (any LiveSession)?
    /// `terminateNow()` was called: a session that finishes opening later is stopped at once.
    private var terminateRequested = false

    /// - Parameters:
    ///   - drainTimeout: how long `close()` waits, after the session's own `close()`
    ///     returns, for the remaining events to reach the model before it stops reading them.
    ///   - now: the model's clock (see `SessionModel.init(now:)`).
    public init(engine: any AgentEngine, request: SessionRequest, drainTimeout: Duration = .seconds(2),
                now: @escaping @Sendable () -> Date = Date.init) {
        self.engine = engine
        self.request = request
        self.drainTimeout = drainTimeout
        self.model = SessionModel(now: now)
    }

    /// Whether a message sent now can reach the session: while opening, or while open
    /// and not ended. Observable through `model.canSend`.
    public var canSend: Bool { model.canSend }

    public func start() async {
        guard case .idle = phase else { return }
        let engine = engine
        let request = request
        let opening = Task { try await engine.open(request) }
        phase = .opening(opening)
        model.canSend = true

        let result = await opening.result
        // If close() ran while the open was in flight, the phase is .closed and that
        // close() owns the opened session (it awaits `opening` and closes the result).
        guard case .opening(let current) = phase, current == opening else { return }
        let queued = queuedWhileOpening
        queuedWhileOpening = []
        switch result {
        case .failure(let error):
            // The queued messages stay in the thread; the open failure explains them.
            phase = .idle
            model.canSend = false
            model.apply(.failure(message: Self.describe(error)))
        case .success(let live):
            adopt(live)
            phase = .open(live, eventLoop: runEventLoop(live))
            // Queued first, in the same main-actor step that opens: any later send
            // chains after these.
            if !queued.isEmpty { _ = deliverInOrder(queued) }
        }
    }

    public func send(_ text: String) async {
        switch phase {
        case .opening:
            model.recordUserMessage(text)
            queuedWhileOpening.append(text)
        case .open where sessionEnded:
            // Recorded, not delivered. An error that explains the end (a crash's message or
            // exit code) stays; otherwise say why the message went nowhere.
            model.recordUserMessage(text, clearsError: false)
            if model.lastError == nil { model.apply(.failure(message: "The session has ended.")) }
        case .open:
            model.recordUserMessage(text)
            await deliverInOrder([text]).value
        case .idle, .closed:
            model.recordUserMessage(text)
            model.apply(.failure(message: "No live session to send to."))
        }
    }

    /// Delivers `texts` after every earlier delivery has finished.
    private func deliverInOrder(_ texts: [String]) -> Task<Void, Never> {
        let previous = lastDelivery
        let delivery = Task { [weak self] in
            await previous?.value
            for text in texts { await self?.deliver(text) }
        }
        lastDelivery = delivery
        return delivery
    }

    private func deliver(_ text: String) async {
        // Closed or ended since the message was accepted: the end is already explained.
        guard case .open(let session, _) = phase, !sessionEnded else { return }
        do {
            try await session.send(UserInput(text: text))
        } catch {
            // A send that fails because the user closed the session meanwhile is not an error.
            guard !isClosed else { return }
            if sessionEnded {
                // The session ended while this send was pending: an error that explains the
                // end stays (as for a send after the end); otherwise say why it went nowhere.
                if model.lastError == nil { model.apply(.failure(message: "The session has ended.")) }
            } else {
                model.apply(.failure(message: Self.describe(error)))
            }
        }
    }

    /// Waits until the open session's event loop has finished. For tests.
    func eventLoopFinished() async {
        if case .open(_, let eventLoop) = phase { await eventLoop.value }
    }

    public func close() async {
        // Before any session close is awaited, so the exit it causes is not shown as an error.
        model.noteUserCloseRequested()
        model.canSend = false
        queuedWhileOpening = []
        let closing: Task<Void, Never>
        switch phase {
        case .idle:
            closing = Task {}
        case .opening(let opening):
            // Wait for the open to finish so whatever it opened is closed. No event loop
            // ever ran for it, so the model never saw this session.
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

    /// For app quit, when there is no time for `close()`: asks the session's process (and
    /// the commands it started) to stop now, without waiting and without updating the
    /// model. Works in every phase, including while `close()` is still waiting for the
    /// process to exit. A session still opening is stopped as soon as its open returns.
    public func terminateNow() {
        terminateRequested = true
        openedSession?.terminateNow()
    }

    /// Keeps the session the open returned, for `terminateNow()`.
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
            // The stream finished (or this loop was cancelled) without `.ended`: close out
            // the turn and running tasks so nothing reads as running after the session ended.
            if !sawEnded {
                model.applyStreamEndWithoutExit(closedByUser: self?.isClosed ?? false)
            }
            self?.markSessionEnded()
        }
    }

    /// Waits for the event loop to finish on its own; cancels it if it has not finished
    /// within `timeout`. Returns only after the loop has finished, so its closing
    /// work on the model is done when `close()` returns.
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
