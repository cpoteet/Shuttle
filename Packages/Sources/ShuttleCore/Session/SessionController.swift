import Foundation

// See docs/notes/implementation-notes.md#session-controller-lifecycle
@MainActor
public final class SessionController {
    public let model: SessionModel
    private let engine: any AgentEngine
    public let request: SessionRequest
    public let agentName: String
    private let drainTimeout: Duration
    private let flushInterval: Duration
    // See docs/notes/implementation-notes.md#stream-coalescing
    private let held = HeldEvents()
    private var scheduledFlush: Task<Void, Never>?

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
    /// Sent, but no delivery state or turn start has reached the model yet.
    private var unanswered: Set<UUID> = []
    private var rewindsInFlight = 0
    /// Each new delivery waits for this one; see docs/notes/implementation-notes.md#send-order
    private var lastDelivery: Task<Void, Never>?
    /// Kept for `terminateNow()` once a `close()` in progress no longer holds it in `phase`.
    private var openedSession: (any LiveSession)?
    /// `terminateNow()` was called: a session that finishes opening later is stopped at once.
    private var terminateRequested = false
    private var openCompletion: Task<Void, Never>?
    // See docs/notes/implementation-notes.md#send-order
    private var openFailure: String?
    private var closeFinished = false
    /// By turn id, then path; see docs/notes/implementation-notes.md#undo
    private var fileHashes: [String: [String: Task<Data?, Never>]] = [:]
    /// After a successful undo: the user message ids of every turn now undone.
    public var onUndone: (([UUID]) -> Void)?
    /// A running turn stopped running.
    var onTurnEnded: (() -> Void)?

    /// `drainTimeout` bounds how long `close()` waits for the last events after the session's own close.
    public init(engine: any AgentEngine, request: SessionRequest, drainTimeout: Duration = .seconds(2),
                flushInterval: Duration = .milliseconds(50), now: @escaping @Sendable () -> Date = Date.init) {
        self.engine = engine
        self.request = request
        agentName = engine.descriptor.displayName
        self.drainTimeout = drainTimeout
        self.flushInterval = flushInterval
        self.model = SessionModel(now: now)
        model.canSend = true
    }

    /// False once closed or ended; a send to an idle controller starts it. Observable through `model.canSend`.
    public var canSend: Bool { model.canSend }

    public func start() async {
        guard let completion = beginStart() else { return }
        await completion.value
    }

    /// Opening as soon as this returns; nil unless idle.
    @discardableResult
    func beginStart() -> Task<Void, Never>? {
        guard case .idle = phase else { return nil }
        model.seed(model: request.model, effort: request.effort, permissionMode: request.permissionMode)
        let engine = engine
        let request = request
        let opening = Task { try await engine.open(request) }
        phase = .opening(opening)
        model.canSend = true
        let completion = Task { await self.finishOpening(opening) }
        openCompletion = completion
        return completion
    }

    func startOrWaitForOpen() async {
        beginStart()
        await openCompletion?.value
    }

    private func finishOpening(_ opening: Task<any LiveSession, any Error>) async {
        let result = await opening.result
        // A close() during the open owns the opened session; it awaits `opening` and closes it.
        guard case .opening(let current) = phase, current == opening else { return }
        switch result {
        case .failure(let error):
            phase = .idle
            openFailure = Self.describe(error)
            model.apply(.failure(message: Self.describe(error)))
        case .success(let live):
            let queued = queuedWhileOpening
            queuedWhileOpening = []
            adopt(live)
            phase = .open(live, eventLoop: runEventLoop(live))
            // Same main-actor step as the open, so any later send chains after these.
            if queued.isEmpty {
                clearOpenFailure()
            } else {
                _ = deliverInOrder(queued)
            }
        }
    }

    /// `undone`: message ids from `onUndone`; see docs/notes/implementation-notes.md#session-controller-lifecycle
    public func loadHistory(undone: Set<UUID> = []) async {
        guard let sessionID = request.resumeSessionID, isIdle, model.items.isEmpty else { return }
        model.sessionID = sessionID
        do {
            let entries = try await engine.history(of: sessionID, in: request.folder)
            guard isIdle, model.items.isEmpty else { return }
            model.loadHistory(entries)
            model.markUndone(messageIDs: undone)
        } catch {
            guard isIdle else { return }
            model.apply(.failure(message: Self.describe(error)))
        }
    }

    public func send(_ text: String) async {
        let input = UserInput(text: text)
        // See docs/notes/implementation-notes.md#stream-coalescing
        flushHeldEvents()
        switch phase {
        case .opening:
            model.recordUserMessage(text, id: input.id, clearsError: openFailure == nil)
            unanswered.insert(input.id)
            queuedWhileOpening.append(input)
        case .open where sessionEnded:
            // See docs/notes/implementation-notes.md#sends-after-the-session-ended
            model.recordUserMessage(text, id: input.id, clearsError: false)
            if model.lastError == nil { model.apply(.failure(message: "The session has ended.")) }
        case .open:
            model.recordUserMessage(text, id: input.id)
            unanswered.insert(input.id)
            await deliverInOrder([input]).value
        case .idle:
            model.recordUserMessage(text, id: input.id, clearsError: openFailure == nil)
            unanswered.insert(input.id)
            queuedWhileOpening.append(input)
            await startOrWaitForOpen()
            await lastDelivery?.value
        case .closed:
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
        guard let session = liveSession else {
            unanswered.remove(input.id)
            return
        }
        do {
            try await session.send(input)
            clearOpenFailure()
        } catch {
            unanswered.remove(input.id)
            report(error)
        }
    }

    private func clearOpenFailure() {
        guard let openFailure else { return }
        self.openFailure = nil
        if model.lastError == openFailure { model.lastError = nil }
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

    // MARK: - Undo

    /// nil when the turn changed no files.
    public func undoAvailability(turnID: String) -> UndoAvailability? {
        guard let turn = model.turn(id: turnID), !model.changedFiles(of: turn).isEmpty else { return nil }
        if !engine.descriptor.capabilities.canUndoFiles { return .unsupported }
        if turn.isUndone { return .undone }
        guard let anchor = model.undoAnchor(of: turn) else { return .noUndoPoint }
        if model.isTurnRunning { return .running }
        return anchor.id == turn.id ? .available : .availableFromEarlierReply
    }

    /// The turn an undo of `turnID` rewinds to and its message, when that undo can start now.
    private func readyUndoAnchor(turnID: String) -> (turn: TurnRecord, messageID: UUID)? {
        guard let turn = model.turn(id: turnID), let anchor = model.undoAnchor(of: turn),
              let messageID = anchor.userMessageID else { return nil }
        switch undoAvailability(turnID: turnID) {
        case .available, .availableFromEarlierReply: return (anchor, messageID)
        default: return nil
        }
    }

    /// Starts an idle session to ask the agent what the undo would restore.
    public func planUndo(turnID: String) async -> UndoPlan {
        let turnCount = model.turns.count
        guard let (anchor, messageID) = readyUndoAnchor(turnID: turnID),
              let first = model.turns.firstIndex(where: { $0.id == anchor.id }),
              let last = model.turns.firstIndex(where: { $0.id == turnID }) else {
            return UndoPlan(turnID: turnID, refusal: undoRefusal(turnID: turnID), turnCount: turnCount)
        }
        if let blocker = undoBlocker {
            return UndoPlan(turnID: turnID, refusal: blocker, turnCount: turnCount)
        }
        let covered = model.turns[first...last]
        var own: [String] = []
        for path in covered.flatMap({ model.changedFiles(of: $0).map(\.path) }) where !own.contains(path) {
            own.append(path)
        }
        await startOrWaitForOpen()
        guard let session = liveSession else {
            return UndoPlan(turnID: turnID, refusal: noSessionText, turnCount: turnCount)
        }
        do {
            let preview = try await session.undoFiles(before: messageID, preview: true)
            guard preview.canUndo else {
                return UndoPlan(turnID: turnID, refusal: preview.error ?? "These changes can't be undone.",
                                turnCount: turnCount)
            }
            let recorded = await recordedHashes(turnIDs: covered.map(\.id))
            let current = await UndoCheck.hashes(of: preview.files + own.filter { !preview.files.contains($0) })
            let check = UndoCheck.changedSince(preview: preview.files, own: own, recorded: recorded, current: current)
            let undoesEarlierReply = anchor.id != turnID
            return UndoPlan(turnID: turnID, files: preview.files, changedSince: check.paths, isKnown: check.known,
                            mustAsk: undoesEarlierReply || !check.known || !check.paths.isEmpty, error: nil,
                            turnCount: turnCount, anchorTurnID: anchor.id, contents: current)
        } catch {
            return UndoPlan(turnID: turnID, refusal: Self.describe(error), turnCount: turnCount)
        }
    }

    /// Plans again first; see docs/notes/implementation-notes.md#undo
    public func undo(_ plan: UndoPlan) async -> UndoResult {
        if let error = plan.error { return undoFailed(error) }
        let fresh = await planUndo(turnID: plan.turnID)
        if let error = fresh.error { return undoFailed(error) }
        guard plan.stillHolds(against: fresh), model.turns.count == plan.turnCount else { return .changed(fresh) }
        guard let (anchor, messageID) = readyUndoAnchor(turnID: plan.turnID), anchor.id == plan.anchorTurnID else {
            return undoFailed(undoRefusal(turnID: plan.turnID))
        }
        if let blocker = undoBlocker { return undoFailed(blocker) }
        guard let session = liveSession else { return undoFailed(noSessionText) }
        rewindsInFlight += 1
        defer { rewindsInFlight -= 1 }
        let rewind = Task { try await session.undoFiles(before: messageID, preview: false) }
        // See docs/notes/implementation-notes.md#send-order
        let previous = lastDelivery
        lastDelivery = Task {
            await previous?.value
            _ = await rewind.result
        }
        do {
            let result = try await rewind.value
            guard result.canUndo else { return undoFailed(result.error ?? "These changes can't be undone.") }
            model.markUndone(from: plan.anchorTurnID, before: plan.turnCount)
            onUndone?(model.turns.filter(\.isUndone).compactMap(\.userMessageID))
            return .restored
        } catch {
            report(error)
            return .failed
        }
    }

    /// Keeps an error that explains the session's end.
    private func undoFailed(_ text: String) -> UndoResult {
        if !(sessionEnded || isClosed) || model.lastError == nil { model.apply(.failure(message: text)) }
        return .failed
    }

    private func undoRefusal(turnID: String) -> String {
        switch undoAvailability(turnID: turnID) {
        case nil: "This reply changed no files."
        case .unsupported: "This agent can't undo file changes."
        case .undone: "This reply was already undone."
        case .noUndoPoint: "The agent started this reply before any message, so it has no undo point."
        case .running: "Wait for the current reply to finish, then undo."
        case .available, .availableFromEarlierReply: "This reply can't be undone."
        }
    }

    /// Why an undo the turn allows can't start now.
    private var undoBlocker: String? {
        if rewindsInFlight > 0 { return "Another undo is still restoring files." }
        if !queuedWhileOpening.isEmpty {
            return openFailure == nil ? "Wait for your message to be sent, then undo."
                : "A message is still waiting to be sent. Send again to deliver it, then undo."
        }
        return nil
    }

    private var noSessionText: String {
        openFailure ?? (isClosed ? "This session is closed." : "The session has ended.")
    }

    private func recordFileHash(_ path: String, turnID: String) {
        fileHashes[turnID, default: [:]][path] = Task { await UndoCheck.hashes(of: [path])[path] ?? nil }
    }

    /// nil when no file change of the turn was seen live.
    func recordedHashes(turnID: String) async -> [String: Data]? {
        await recordedHashes(turnIDs: [turnID])
    }

    /// A later turn's hash of a path wins; nil when none of the turns had a file change seen live.
    private func recordedHashes(turnIDs: [String]) async -> [String: Data]? {
        var hashes: [String: Data]?
        for turnID in turnIDs {
            guard let tasks = fileHashes[turnID] else { continue }
            var merged = hashes ?? [:]
            for (path, task) in tasks {
                merged[path] = await task.value
            }
            hashes = merged
        }
        return hashes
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

    /// For tests.
    var hasHeldEvents: Bool { held.coalescer.hasPending }

    var isIdle: Bool {
        if case .idle = phase { true } else { false }
    }

    /// Recorded in the thread but not yet handed to a session: queued while opening, or after a failed open.
    var hasUnsentMessages: Bool { !queuedWhileOpening.isEmpty }

    // See docs/notes/implementation-notes.md#workspace
    var isBusy: Bool {
        model.isTurnRunning || model.tasks.contains { $0.status == .running } || !model.pendingApprovals.isEmpty
            || !model.queuedMessageIDs.isEmpty || (mayHaveProcess && !unanswered.isEmpty) || rewindsInFlight > 0
    }

    var mayHaveProcess: Bool {
        switch phase {
        case .idle: false
        case .opening: true
        case .open: !sessionEnded
        case .closed: !closeFinished
        }
    }

    public func close() async {
        await beginClose().value
    }

    /// Closed as soon as this returns; the task finishes when the close has.
    @discardableResult
    func beginClose() -> Task<Void, Never> {
        // See docs/notes/implementation-notes.md#user-close-is-not-an-error
        model.noteUserCloseRequested()
        model.canSend = false
        queuedWhileOpening = []
        unanswered = []
        let work: Task<Void, Never>
        switch phase {
        case .idle:
            closeFinished = true
            work = Task {}
        case .opening(let opening):
            // Whatever the open returns is closed here; the model never saw this session.
            work = Task {
                guard let live = try? await opening.value else { return }
                self.adopt(live)
                await live.close()
            }
        case .open(let live, let eventLoop):
            let drainTimeout = drainTimeout
            work = Task {
                await live.close()
                await Self.drain(eventLoop, within: drainTimeout)
            }
        case .closed(let inProgress):
            return inProgress
        }
        let closing = Task {
            await work.value
            self.closeFinished = true
        }
        phase = .closed(closing)
        return closing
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
        unanswered = []
        model.canSend = false
    }

    private var isClosed: Bool {
        if case .closed = phase { true } else { false }
    }

    // See docs/notes/implementation-notes.md#session-controller-lifecycle
    private func runEventLoop(_ live: any LiveSession) -> Task<Void, Never> {
        let model = model
        let held = held
        let events = live.events
        return Task { [weak self] in
            var sawEnded = false
            for await event in events {
                if case .ended = event { sawEnded = true }
                if let self {
                    self.receive(event)
                } else {
                    Self.applyWithoutController(held.coalescer.add(event) + held.coalescer.flush(), to: model)
                }
            }
            if let self {
                self.flushHeldEvents()
            } else {
                Self.applyWithoutController(held.coalescer.flush(), to: model)
            }
            // Finished or cancelled without `.ended`: close out so nothing reads as still running.
            if !sawEnded {
                let wasRunning = model.isTurnRunning
                model.applyStreamEndWithoutExit(closedByUser: self?.isClosed ?? false)
                if wasRunning && !model.isTurnRunning { self?.onTurnEnded?() }
            }
            self?.markSessionEnded()
            model.canSend = false
        }
    }

    private static func applyWithoutController(_ events: [EngineEvent], to model: SessionModel) {
        for event in events {
            model.apply(event)
            if case .ended = event { model.canSend = false }
        }
    }

    private func receive(_ event: EngineEvent) {
        apply(held.coalescer.add(event))
        if !held.coalescer.hasPending {
            scheduledFlush?.cancel()
            scheduledFlush = nil
        } else if scheduledFlush == nil {
            let flushInterval = flushInterval
            scheduledFlush = Task { [weak self] in
                try? await Task.sleep(for: flushInterval)
                guard !Task.isCancelled else { return }
                self?.flushHeldEvents()
            }
        }
    }

    private func flushHeldEvents() {
        scheduledFlush?.cancel()
        scheduledFlush = nil
        apply(held.coalescer.flush())
    }

    private func apply(_ events: [EngineEvent]) {
        for event in events {
            let wasRunning = model.isTurnRunning
            model.apply(event)
            if wasRunning && !model.isTurnRunning { onTurnEnded?() }
            switch event {
            case .userMessage(let id, _): unanswered.remove(id)
            case .turnStarted: unanswered = []
            case .ended: markSessionEnded()
            default: break
            }
            if case .toolResult(let result) = event, let change = result.fileChange, let turnID = model.openTurnID {
                recordFileHash(change.path, turnID: turnID)
            }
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

/// Shared with the event loop, so events held when the controller is released still reach the model.
@MainActor
private final class HeldEvents {
    var coalescer = StreamCoalescer()
}
