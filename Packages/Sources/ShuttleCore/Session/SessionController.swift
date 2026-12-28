import Foundation

// See docs/notes/implementation-notes.md#session-controller-lifecycle
@MainActor
public final class SessionController {
    public let model: SessionModel
    private let engine: any AgentEngine
    /// What a launch or resume uses; see docs/notes/implementation-notes.md#controls-before-the-first-message
    public private(set) var request: SessionRequest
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
        /// Closing the session to return to idle; see docs/notes/implementation-notes.md#idle-shutdown
        case suspending(Task<Bool, Never>)
        /// The close work, so a second `close()` waits for the same completion.
        case closed(Task<Void, Never>)
    }

    private var phase: Phase = .idle
    /// `.ended` arrived or the event stream finished.
    private var sessionEnded = false
    private var queuedWhileOpening: [UserInput] = []
    /// See docs/notes/implementation-notes.md#controls-before-the-first-message
    private var settingsWhileOpening: [Setting] = []
    /// How many of them came before any message, so no message runs under the setting they replaced.
    private var settingsBeforeMessages = 0
    private var hasSent = false
    /// The last message of the user's in a copy of everything.
    var copyEnd: UUID?
    /// Per setting, this open's last report; see docs/notes/implementation-notes.md#controls-before-the-first-message
    private var lastReported = ReportedSettings()
    /// The model the loaded history showed; a live report never sets it.
    private var historyModel: String?
    /// Each shown until the engine reports it; see docs/notes/implementation-notes.md#controls-before-the-first-message
    private var resumeSettings = ResumeSettings()
    /// The engine's `resumeSettings(of:in:)`, kept after an open for the sessions copied from this one.
    private(set) var resumeAnswer: ResumeSettings?
    /// The last mode shown while the request named none, kept through a failed open.
    private var shownMode: String?

    private struct ReportedSettings {
        var model: String?
        var effort: String?
        var permissionMode: String?
        var extraFolders: [URL]?
        var catalog: EngineCatalog?
    }
    /// The engine took a message, so the session may have saved history to resume.
    private var hasDelivered = false
    private var deliveriesThisOpen = 0
    /// Sent, but no delivery state or turn start has reached the model yet.
    private var unanswered: Set<UUID> = []
    var rewindsInFlight = 0
    /// Chained deliveries and setting changes, controls and approval replies still waiting for the session.
    private var workInFlight = 0
    private var sideQuestionsInFlight = 0
    /// Chained work that has not started; see docs/notes/implementation-notes.md#controls-before-the-first-message
    private var waitingWork: [WaitingWork] = []
    private var seenApprovalIDs: Set<String> = []
    /// See docs/notes/implementation-notes.md#session-notices
    private var taskNoticeSinceUserTurn = false
    /// The latest turn is the user's, or a message of theirs joined it.
    private var turnAnswersUser = false
    /// Each new delivery or setting change waits for this one; see docs/notes/implementation-notes.md#send-order
    private var lastDelivery: Task<Void, Never>?
    /// Kept for `terminateNow()` once a `close()` in progress no longer holds it in `phase`.
    private var openedSession: (any LiveSession)?
    /// `terminateNow()` was called: a session that finishes opening later is stopped at once.
    private var terminateRequested = false
    private var openCompletion: Task<Void, Never>?
    /// Opened ahead, and nobody has asked anything of it yet, so what goes wrong with it isn't shown.
    private(set) var isAhead = false
    /// The model a process opened ahead was started with, kept in the request once it is used.
    private var modelAhead: String?
    /// A process opened ahead failed or ended by itself; the next one waits for a send.
    private var gaveUpAhead = false
    /// Opens begun, so a caller can tell one process from the next.
    private(set) var openCount = 0
    // See docs/notes/implementation-notes.md#send-order
    private var openFailure: String?
    private var closeFinished = false
    /// By turn id, then path; see docs/notes/implementation-notes.md#undo
    private var fileHashes: [String: [String: Task<Data?, Never>]] = [:]
    /// After a successful undo: the user message ids of every turn now undone.
    public var onUndone: (([UUID]) -> Void)?
    /// Messages left the thread because of an edit.
    var onWentBack: (() -> Void)?
    /// The first text, thinking or tool call after a message.
    var onReplyStarted: (() -> Void)?
    private var awaitsReply = false
    /// A running turn stopped running.
    var onTurnEnded: (() -> Void)?
    public var onRequestChanged: ((SessionRequest) -> Void)?
    var onFirstSend: (() -> Void)?
    /// Every send while the controller is not closed, the first included, even one the session then rejects.
    var onSend: (() -> Void)?
    /// The id a live session reports; history replay does not call it.
    var onSessionStarted: ((String) -> Void)?
    var onCatalog: ((EngineCatalog) -> Void)?
    // See docs/notes/implementation-notes.md#session-notices
    var onNotice: ((SessionNotice) -> Void)?
    var onTurnStarted: (() -> Void)?
    var onPlanUsage: ((PlanUsage) -> Void)?
    var onTasksChanged: (() -> Void)?
    /// The user sent a message, as opposed to Shuttle for another session.
    var onUserMessage: (() -> Void)?
    /// From the live session only, after the model has it.
    var onSessionLine: ((SessionLine) -> Void)?
    var onFamilyRequest: ((FamilyRequest) -> Void)?
    var onFamilyRequestWithdrawn: ((String) -> Void)?
    /// Asked at every open.
    var family: (() -> (role: FamilyRole?, name: String?))?
    /// The process went by itself or was closed, but not to come back with the next message.
    var onSessionEnded: (() -> Void)?
    /// What goes along with the user's next message, and what the agent then has, that way or by `deliver(_:)`.
    var waitingReports: (() -> [SessionReport])?
    var onReportsDelivered: (([SessionReport]) -> Void)?
    /// Of what Shuttle sends for others: the reports in it, and whether the agent took it.
    private var reportsInFlight: [UUID: [SessionReport]] = [:]
    private var deliveredForOthers: Set<UUID> = []
    /// Cards Shuttle itself put up, by request id.
    private var ownCards: [String: (ApprovalDecision) -> Void] = [:]
    /// Both start over when the process goes; see docs/notes/implementation-notes.md#session-titles
    var titleAttempts = TitleAttempts()
    var titleTask: Task<Void, Never>?
    let now: @Sendable () -> Date
    /// Creation, then each send, control, approval reply and applied event.
    public private(set) var lastActivityAt: Date
    /// Shows entries only: closed from the start, nothing to undo.
    public private(set) var isReadOnly = false

    /// `drainTimeout` bounds how long `close()` waits for the last events after the session's own close.
    public init(engine: any AgentEngine, request: SessionRequest, drainTimeout: Duration = .seconds(2),
                flushInterval: Duration = .milliseconds(150), now: @escaping @Sendable () -> Date = Date.init) {
        self.engine = engine
        self.request = request
        agentName = engine.descriptor.displayName
        self.drainTimeout = drainTimeout
        self.flushInterval = flushInterval
        self.now = now
        lastActivityAt = now()
        self.model = SessionModel(now: now)
        model.canSend = true
        showRequestedSettings()
    }

    /// False once closed or ended; a send to an idle controller starts it. Observable through `model.canSend`.
    public var canSend: Bool { model.canSend }

    /// A process exists or is opening.
    public var isStarted: Bool { mayHaveProcess }

    public var bundledCatalog: EngineCatalog { engine.descriptor.bundledCatalog }

    public var permissionMode: String? { model.permissionMode ?? request.permissionMode }

    /// The modes to show for this session. See docs/notes/implementation-notes.md#composer-menus
    public func permissionModes(in catalog: EngineCatalog) -> [PermissionModeOption] {
        let modes = catalog.modes(fallback: engine.descriptor.capabilities.permissionModes).filter { offers($0.id) }
        guard let id = permissionMode, !id.isEmpty, !modes.contains(where: { $0.id == id }) else { return modes }
        let current = engine.modeOption(for: id)
            ?? PermissionModeOption(id: id, name: "Other mode", summary: id, isReportedOnly: true)
        return modes + [current]
    }

    /// Without a folder, only the engine's modes for that.
    private func offers(_ mode: String) -> Bool {
        !request.hasNoFolder || noFolderModes.contains(mode)
    }

    private var noFolderModes: [String] { engine.descriptor.capabilities.noFolderModes }

    /// `request` with the settings still queued while opening, as the session will have them.
    var requestWithQueuedSettings: SessionRequest {
        var result = request
        result.model = modelToLaunch
        var shownFolders = model.extraFolders
        for setting in waitingSettings + settingsWhileOpening {
            guard let control = control(for: setting, in: result, shownFolders: shownFolders) else { continue }
            apply(control, to: &result, shownMode: model.permissionMode)
            if case .setExtraFolders(let folders) = control { shownFolders = folders }
        }
        return result
    }

    /// The session whose history the thread starts with.
    private var shownSessionID: String? { request.resumeSessionID ?? request.copiedSessionID }

    /// A copy the agent has saved nothing of yet.
    var isUnsentCopy: Bool { request.copiedSessionID != nil && !hasDelivered && !isSavedCopy }

    /// No message has reached the agent, also when one waits here because the agent couldn't open.
    var hasNothingSaved: Bool { !hasDelivered && !isSavedCopy }

    private var isSavedCopy: Bool {
        request.copiedSessionID != nil && engine.descriptor.capabilities.savesCopiesAtOpen && model.sessionID != nil
    }

    /// A resume or copy without a requested model launches with the one history showed.
    private var modelToLaunch: String? {
        guard request.model == nil, shownSessionID != nil else { return request.model }
        return historyModel
    }

    public static func readOnly(engine: any AgentEngine, folder: URL, entries: [HistoryEntry]) -> SessionController {
        let controller = SessionController(engine: engine, request: SessionRequest(folder: folder))
        controller.isReadOnly = true
        controller.model.loadHistory(entries)
        controller.beginClose()
        return controller
    }

    public func start() async {
        guard let completion = beginStart() else { return }
        await completion.value
    }

    /// Opening as soon as this returns; nil unless idle.
    @discardableResult
    func beginStart() -> Task<Void, Never>? {
        guard case .idle = phase else { return nil }
        let shownModel = request.model == nil ? modelToLaunch : nil
        if isAhead { modelAhead = shownModel } else { keepModel(shownModel) }
        shownMode = model.permissionMode ?? shownMode
        var opened = request
        opened.model = opened.model ?? shownModel
        model.seed(opened)
        showResumeSettings()
        lastReported = ReportedSettings()
        let engine = engine
        opened.undoneMessageIDs = undoneMessageIDs
        if !opened.hasNoFolder, let family = family?() {
            opened.familyRole = family.role
            opened.name = family.name
        }
        if request.permissionMode == nil, shownSessionID != nil, let shownMode {
            opened.shownPermissionMode = shownMode
            opened.previousPermissionMode = modeBeneath(shownMode)
        }
        openCount += 1
        deliveriesThisOpen = 0
        let copyEnd = openCount > 1 && isUnsentCopy && request.copyEndsBefore == nil ? copyEnd : nil
        let opening = Task { [opened] in
            if opened.hasNoFolder {
                do {
                    try FileManager.default.createDirectory(at: opened.folder, withIntermediateDirectories: true)
                } catch {
                    throw FolderNotMade(underlying: error)
                }
            }
            do {
                var opened = opened
                if let copyEnd, let copied = opened.copiedSessionID {
                    let entries = try await engine.history(of: copied, in: opened.folder)
                    opened.copyEndsBefore = try Self.message(after: copyEnd, in: entries)
                }
                return try await engine.open(opened)
            } catch where !(error is LocalizedError) && !opened.hasNoFolder && !Self.isFolder(opened.folder) {
                throw FolderMissing(folder: opened.folder)
            }
        }
        phase = .opening(opening)
        model.canSend = true
        let completion = Task { await self.finishOpening(opening) }
        openCompletion = completion
        return completion
    }

    // See docs/notes/implementation-notes.md#opening-while-the-user-types
    public func openAhead() {
        guard isIdle, engine.descriptor.capabilities.opensAhead, !gaveUpAhead, !hasUnsentMessages, openFailure == nil,
              request.resumeSessionID == nil || model.hasItems else { return }
        lastActivityAt = now()
        isAhead = true
        beginStart()
    }

    /// Something was asked of the process, so one opened ahead is the session's own from now on.
    private func noteUsed() {
        guard isAhead else { return }
        isAhead = false
        keepModel(modelAhead)
        modelAhead = nil
    }

    private func keepModel(_ shown: String?) {
        guard request.model == nil, let shown else { return }
        request.model = shown
        onRequestChanged?(request)
    }

    func startOrWaitForOpen() async {
        noteUsed()
        if case .suspending(let suspending) = phase { _ = await suspending.value }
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
            if isAhead {
                giveUpAhead()
            } else {
                openFailure = Self.describe(error)
                model.apply(.failure(message: Self.describe(error)))
            }
            queuedWhileOpening = waitingMessages + queuedWhileOpening
            keepInRequest(waitingSettings + settingsWhileOpening)
            waitingWork = []
            settingsWhileOpening = []
            settingsBeforeMessages = 0
            if hasUnsentMessages { onNotice?(.replyFinished(failed: true, followsTask: false)) }
        case .success(let live):
            let queued = queuedWhileOpening
            let settings = settingsWhileOpening
            queuedWhileOpening = []
            settingsWhileOpening = []
            adopt(live)
            phase = .open(live, eventLoop: runEventLoop(live))
            var opened = request
            opened.droppedFolders = []
            changeRequest(to: opened)
            // Same main-actor step as the open, so any later send chains after these.
            if queued.isEmpty { clearOpenFailure() }
            let first = settings.prefix(settingsBeforeMessages).map(Work.setting)
            let last = settings.dropFirst(settingsBeforeMessages).map(Work.setting)
            settingsBeforeMessages = 0
            for work in first + queued.map(Work.message) + last { chain(work) }
        }
    }

    /// `undone`: message ids from `onUndone`; see docs/notes/implementation-notes.md#session-controller-lifecycle
    public func loadHistory(undone: Set<UUID> = []) async {
        guard let sessionID = shownSessionID, isIdle, model.items.isEmpty else { return }
        model.sessionID = request.resumeSessionID
        do {
            let entries = try await engine.history(of: sessionID, in: request.folder)
            guard isIdle, model.items.isEmpty else { return }
            model.loadHistory(entries)
            if request.copyEndsBefore == nil, let copyEnd {
                request.copyEndsBefore = try Self.message(after: copyEnd, in: entries)
            }
            if request.resumeSessionID == nil, let end = request.copyEndsBefore { model.remove(from: end) }
            if request.copyEndsBefore != nil, !model.hasItems { request.copiedSessionID = nil }
            historyModel = model.model
            model.markUndone(messageIDs: undone)
            showRequestedSettings()
        } catch {
            guard isIdle else { return }
            model.apply(.failure(message: Self.describe(error)))
            return
        }
        await askResumeSettings(of: sessionID)
        if request.resumeSessionID != nil { Task { await askModeInEffect(of: sessionID) } }
    }

    private func askResumeSettings(of sessionID: String) async {
        guard request.permissionMode == nil || model.model == nil || model.effort == nil,
              let answer = await engine.resumeSettings(of: sessionID, in: request.folder) else { return }
        resumeAnswer = answer
        guard isIdle else { return }
        if model.model == nil { resumeSettings.model = answer.model }
        if model.effort == nil { resumeSettings.effort = answer.effort }
        if lastReported.permissionMode == nil { resumeSettings.permissionMode = answer.permissionMode }
        showResumeSettings()
    }

    /// Apart from `loadHistory`, which the thread waits for. Not a `resumeAnswer`, whose mode a copy would keep.
    private func askModeInEffect(of sessionID: String) async {
        guard wantsModeInEffect, let mode = await engine.modeInEffect(of: sessionID, in: request.folder),
              wantsModeInEffect else { return }
        resumeSettings.permissionMode = mode
        showResumeSettings()
    }

    private var wantsModeInEffect: Bool {
        isIdle && request.permissionMode == nil && resumeSettings.permissionMode == nil
            && lastReported.permissionMode == nil
    }

    /// Never enters the request; see docs/notes/implementation-notes.md#controls-before-the-first-message
    private func showResumeSettings() {
        if request.model == nil, let value = resumeSettings.model { model.apply(.modelChanged(value)) }
        // An open that names a model may not keep the session's effort.
        if request.effort == nil, modelToLaunch == nil, let effort = resumeSettings.effort {
            model.apply(.effortChanged(effort))
        }
        if request.permissionMode == nil, let mode = resumeSettings.permissionMode ?? shownMode {
            model.apply(.permissionModeChanged(mode))
        }
    }

    public func send(_ text: String, attachments: [Attachment] = []) async {
        let input = UserInput(text: text, attachments: attachments)
        let message = UserMessage(id: input.id, text: text, attachments: attachments, isCommand: isCommand(text),
                                  sentAt: now())
        if !isClosed { onUserMessage?() }
        _ = await submit(input) { [model] in model.recordUserMessage(message, clearsError: $0) }
    }

    /// What other sessions told this one, for its agent to answer in a turn of its own; false when it didn't get it.
    func deliver(_ reports: [SessionReport]) async -> Bool {
        guard await wake() else { return false }
        let input = UserInput(text: SessionEnvelope.text(for: reports), isFromUser: false)
        let lines = SessionEnvelope.lines(inReminder: input.text, messageID: input.id.uuidString.lowercased(),
                                          at: now())
        reportsInFlight[input.id] = reports
        defer { reportsInFlight[input.id] = nil }
        return await submit(input) { [model] in model.record(lines, clearsError: $0) }
    }

    /// The first message of a sub-session; false when its agent didn't get it.
    func deliver(brief: String, from parentID: String, titled parentTitle: String) async -> Bool {
        guard await wake() else { return false }
        let input = UserInput(text: SessionEnvelope.brief(brief, parentID: parentID, parentTitle: parentTitle),
                              isFromUser: false)
        let line = SessionLine(id: input.id.uuidString.lowercased(), kind: .brief, name: parentTitle,
                               sessionID: parentID, text: brief, at: now())
        return await submit(input) { [model] in model.record([line], clearsError: $0) }
    }

    /// `record` shows the message; it is passed whether that clears the error. The answer counts only for others'.
    private func submit(_ input: UserInput, record: (Bool) -> Void) async -> Bool {
        let sentAt = now()
        // See docs/notes/implementation-notes.md#stream-coalescing
        flushHeldEvents()
        lastActivityAt = sentAt
        noteUsed()
        gaveUpAhead = false
        noteFirstSend()
        if !isClosed, input.isFromUser { onSend?() }
        awaitsReply = true
        switch phase {
        case .open where sessionEnded:
            // See docs/notes/implementation-notes.md#sends-after-the-session-ended
            record(false)
            if model.lastError == nil { model.apply(.failure(message: "The session has ended.")) }
        case .open,
             .opening where !waitingWork.isEmpty,
             .suspending where !waitingWork.isEmpty:
            record(true)
            unanswered.insert(input.id)
            await chain(.message(input)).value
        case .opening:
            record(openFailure == nil)
            unanswered.insert(input.id)
            queuedWhileOpening.append(input)
        case .idle, .suspending:
            record(openFailure == nil)
            unanswered.insert(input.id)
            queuedWhileOpening.append(input)
            await startOrWaitForOpen()
            await lastDelivery?.value
        case .closed:
            record(true)
            model.apply(.failure(message: "No live session to send to."))
        }
        return input.isFromUser || wasDelivered(input.id)
    }

    private func noteFirstSend() {
        guard !hasSent, !isClosed else { return }
        hasSent = true
        onFirstSend?()
    }

    /// One that wasn't is taken back, since whoever sent it keeps it.
    private func wasDelivered(_ id: UUID) -> Bool {
        if deliveredForOthers.remove(id) != nil { return true }
        queuedWhileOpening.removeAll { $0.id == id }
        waitingWork.removeAll { if case .message(let input) = $0.work { input.id == id } else { false } }
        unanswered.remove(id)
        return false
    }

    private enum Work {
        case message(UserInput)
        case setting(Setting)
    }

    private struct WaitingWork {
        let id = UUID()
        let work: Work
    }

    private var waitingMessages: [UserInput] {
        waitingWork.compactMap { if case .message(let input) = $0.work { input } else { nil } }
    }

    private var waitingSettings: [Setting] {
        waitingWork.compactMap { if case .setting(let setting) = $0.work { setting } else { nil } }
    }

    @discardableResult
    private func chain(_ work: Work) -> Task<Void, Never> {
        let waiting = WaitingWork(work: work)
        waitingWork.append(waiting)
        return chain { [weak self] in await self?.run(waiting) }
    }

    /// Does nothing once a reopen, a failed open or a close took the work over.
    private func run(_ waiting: WaitingWork) async {
        guard let index = waitingWork.firstIndex(where: { $0.id == waiting.id }) else { return }
        waitingWork.remove(at: index)
        switch waiting.work {
        case .message(let input): await deliver(input)
        case .setting(let setting): await sendSetting(setting)
        }
    }

    /// Runs `work` after every earlier delivery and setting change; see docs/notes/implementation-notes.md#send-order
    @discardableResult
    func chain(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = lastDelivery
        workInFlight += 1
        let task = Task { [weak self] in
            await previous?.value
            await work()
            self?.workInFlight -= 1
        }
        lastDelivery = task
        return task
    }

    private func deliver(_ input: UserInput) async {
        // Closed or ended since the message was accepted: the end is already explained.
        guard let session = liveSession else {
            unanswered.remove(input.id)
            return
        }
        var (input, reports) = withReports(input)
        input.waitsUntilWritten = !reports.isEmpty || !input.isFromUser
        do {
            try await session.send(input)
            if !input.isFromUser { deliveredForOthers.insert(input.id) }
            if !reports.isEmpty { onReportsDelivered?(reports) }
            hasDelivered = true
            deliveriesThisOpen += 1
            clearOpenFailure()
        } catch {
            unanswered.remove(input.id)
            report(error)
            if !isClosed && !sessionEnded { onNotice?(.replyFinished(failed: true, followsTask: false)) }
        }
    }

    // See docs/notes/implementation-notes.md#reports-to-the-parent
    private func withReports(_ input: UserInput) -> (UserInput, [SessionReport]) {
        guard input.isFromUser else { return (input, reportsInFlight[input.id] ?? []) }
        guard !model.isTurnRunning, !input.text.hasPrefix("/"), let reports = waitingReports?(), !reports.isEmpty else {
            return (input, [])
        }
        var input = input
        let envelope = SessionEnvelope.text(for: reports)
        input.text = envelope + "\n\n" + input.text
        let lines = SessionEnvelope.lines(inReminder: envelope, messageID: input.id.uuidString.lowercased(), at: now())
        model.record(lines, before: input.id)
        return (input, reports)
    }

    private func clearOpenFailure() {
        guard let openFailure else { return }
        self.openFailure = nil
        if model.lastError == openFailure { model.lastError = nil }
    }

    // MARK: - Commands

    public func interrupt() async { await perform(.interrupt) }

    // See docs/notes/implementation-notes.md#send-now
    public func sendNow() async {
        guard canSendNow, !model.isSendingNow else { return }
        model.isSendingNow = true
        if await !perform(.sendNow) { model.isSendingNow = false }
    }

    public var canSendNow: Bool {
        engine.descriptor.capabilities.canSendNow && model.isTurnRunning && !model.queuedMessageIDs.isEmpty
    }

    public func setModel(_ model: String) async { await change(.model(model)) }

    public func setEffort(_ effort: String) async { await change(.effort(effort)) }

    /// Does nothing for a mode the session doesn't offer.
    public func setPermissionMode(_ mode: String) async {
        guard offers(mode) else { return }
        await change(.permissionMode(mode))
    }

    public func setFastMode(_ on: Bool) async { await change(.fastMode(on)) }

    /// Does nothing for the main folder, a folder already added, or in a session without a folder.
    public func addExtraFolder(_ folder: URL) async {
        guard !request.hasNoFolder else { return }
        await change(.extraFolder(folder))
    }

    /// May close the process; see docs/notes/implementation-notes.md#controls-before-the-first-message
    public func removeExtraFolder(_ folder: URL) async { await change(.extraFolderRemoval(folder)) }

    /// The row changes only when the engine reports the task's end.
    public func stopTask(id: String) async {
        lastActivityAt = now()
        guard let session = liveSession else { return }
        model.noteStopRequested(taskID: id)
        workInFlight += 1
        defer { workInFlight -= 1 }
        do {
            try await session.perform(.stopTask(id: id))
        } catch {
            model.noteStopFailed(taskID: id)
            report(error)
        }
    }

    public func respond(to requestID: String, with decision: ApprovalDecision) async {
        lastActivityAt = now()
        if let answer = ownCards.removeValue(forKey: requestID) {
            model.removeApproval(id: requestID)
            answer(decision)
            return
        }
        // See docs/notes/implementation-notes.md#approvals-without-a-folder
        guard let session = liveSession, model.pendingApprovals.contains(where: { $0.id == requestID }) else { return }
        let decision = request.hasNoFolder ? NoFolderApprovals.adjusted(decision, modes: noFolderModes) : decision
        model.removeApproval(id: requestID)
        workInFlight += 1
        defer { workInFlight -= 1 }
        do {
            try await session.respond(to: requestID, with: decision)
        } catch is ApprovalNotPending {
        } catch {
            report(error)
        }
    }

    /// `noticeID`: a notice of kind `.reviewBlocked(canAllow: true)`.
    public func allowBlocked(_ noticeID: String) async {
        lastActivityAt = now()
        guard let session = liveSession else { return }
        workInFlight += 1
        defer { workInFlight -= 1 }
        do {
            try await session.respond(to: noticeID, with: .allow)
        } catch is ApprovalNotPending {
        } catch {
            report(error)
        }
    }

    // MARK: - Other sessions

    /// Shows a card that Shuttle answers, not the agent.
    func ask(_ request: ApprovalRequest, answer: @escaping (ApprovalDecision) -> Void) {
        ownCards[request.id] = answer
        apply([.approvalRequested(request)])
    }

    func withdrawOwnCard(_ id: String) {
        guard ownCards.removeValue(forKey: id) != nil else { return }
        apply([.approvalWithdrawn(id: id)])
    }

    func answer(_ requestID: String, with answer: FamilyAnswer) async {
        try? await liveSession?.answer(requestID, with: answer)
    }

    /// Nothing while there is no process: the next open takes the name from `family`.
    func setName(_ name: String) async {
        try? await liveSession?.perform(.setName(name))
    }

    /// Opens an idle session so that others can reach it; false when it couldn't.
    func wake() async -> Bool {
        // Opening again would deliver what failed to go before.
        if isIdle, hasUnsentMessages { return false }
        await startOrWaitForOpen()
        return liveSession != nil
    }

    /// A process others can reach, and no turn running or about to.
    var takesReports: Bool {
        liveSession != nil && !model.isTurnRunning && model.queuedMessageIDs.isEmpty && unanswered.isEmpty
            && waitingMessages.isEmpty && queuedWhileOpening.isEmpty
    }

    var hasLiveSession: Bool { liveSession != nil }

    @discardableResult
    private func perform(_ control: SessionControl) async -> Bool {
        lastActivityAt = now()
        guard let session = liveSession else { return false }
        workInFlight += 1
        defer { workInFlight -= 1 }
        do {
            try await session.perform(control)
            return true
        } catch {
            report(error)
            return false
        }
    }

    // MARK: - Title

    /// The thread's first message with text, loaded history included.
    var firstMessageText: String? {
        for case .user(let message) in model.items where message.text.contains(where: { !$0.isWhitespace }) {
            return message.text
        }
        return nil
    }

    /// Off the delivery chain and not counted as work, so nothing waits for it; every error is nil.
    func makeTitle(for text: String) async -> String? {
        guard let session = liveSession else { return nil }
        return try? await session.makeTitle(for: text)
    }

    // MARK: - Side chat

    // See docs/notes/implementation-notes.md#side-chat
    public private(set) lazy var sideChat = SideChat(ask: sideAsk)

    private var sideAsk: SideChat.Ask {
        { [weak self] question, earlier in
            guard let self else { throw CancellationError() }
            return try await askSideQuestion(question, after: earlier)
        }
    }

    /// Goes on with the side chat of an earlier controller of the same session.
    func takeOver(_ chat: SideChat) {
        chat.ask = sideAsk
        sideChat = chat
    }

    private func stopSideQuestion() {
        if sideQuestionsInFlight > 0 { sideChat.stop() }
    }

    /// Opens an idle session, and keeps it open until the answer is there.
    private func askSideQuestion(_ question: String, after earlier: [SideExchange]) async throws -> String {
        guard model.items.contains(where: \.isIncoming) else {
            throw SideQuestionRefused("Send a message in the main conversation first, then ask about it here.")
        }
        // Opening again would deliver it.
        if openFailure != nil, hasUnsentMessages {
            throw SideQuestionRefused("A message in the main conversation is still waiting to be sent. Send again to "
                + "deliver it, then ask here.")
        }
        lastActivityAt = now()
        sideQuestionsInFlight += 1
        defer {
            sideQuestionsInFlight -= 1
            lastActivityAt = now()
        }
        await startOrWaitForOpen()
        try Task.checkCancellation()
        guard let session = liveSession else { throw SideQuestionRefused(noSessionText) }
        try await newestMessageSeen()
        return try await session.askSideQuestion(question, after: earlier)
    }

    /// Until its reply starts, the agent may answer without the newest message.
    private func newestMessageSeen() async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while awaitsReply, isBusy, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func dropTitleRequest() {
        titleTask?.cancel()
        titleTask = nil
        titleAttempts = TitleAttempts()
    }

    // MARK: - Settings

    private enum Setting {
        case model(String)
        case effort(String)
        case permissionMode(String)
        case fastMode(Bool)
        case extraFolder(URL)
        case extraFolderRemoval(URL)
    }

    // See docs/notes/implementation-notes.md#controls-before-the-first-message
    private func change(_ setting: Setting) async {
        lastActivityAt = now()
        noteUsed()
        switch phase {
        case .open where sessionEnded, .closed:
            return
        case .open,
             .opening where !waitingWork.isEmpty,
             .suspending where !waitingWork.isEmpty:
            await chain(.setting(setting)).value
        case .idle, .suspending:
            keepInRequest([setting])
        case .opening:
            settingsWhileOpening.append(setting)
            if queuedWhileOpening.isEmpty { settingsBeforeMessages += 1 }
        }
    }

    private func sendSetting(_ setting: Setting) async {
        guard let session = liveSession,
              let control = control(for: setting, in: request, shownFolders: model.extraFolders) else { return }
        // The engine's report can arrive before `perform` returns.
        let modeBefore = request.permissionMode ?? model.permissionMode
        do {
            try await session.perform(control)
            var updated = request
            apply(control, to: &updated, shownMode: modeBefore)
            if case .setPermissionMode(let mode) = control, mode != modeBefore {
                updated.previousPermissionMode = modeBefore
            }
            // See docs/notes/implementation-notes.md#controls-before-the-first-message
            Self.noteDropped(setting, in: &updated)
            changeRequest(to: updated)
            // The next folder change builds its list from the shown one, maybe before the engine's report arrives.
            if case .extraFolderRemoval = setting, let event = Self.event(for: control) { model.apply(event) }
            clearFolderInUse(after: setting)
        } catch {
            if case .extraFolderRemoval = setting, error is RequiresReopen {
                await reopen(with: setting)
            } else {
                report(error)
            }
        }
    }

    private struct FolderNotMade: LocalizedError {
        let underlying: any Error
        var errorDescription: String? {
            "Shuttle couldn’t make its folder for sessions without a project folder: "
                + underlying.localizedDescription
        }
    }

    // See docs/notes/implementation-notes.md#a-session-that-cant-open
    private struct FolderMissing: LocalizedError {
        let folder: URL
        var errorDescription: String? {
            "Shuttle can’t find the folder “\(folder.lastPathComponent)”. "
                + "It may have been moved or deleted, or its disk isn’t connected."
        }
    }

    private nonisolated static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private struct FolderInUse: LocalizedError {
        static let text = "Wait for running work to finish, then remove the folder."
        var errorDescription: String? { Self.text }
    }

    private func clearFolderInUse(after setting: Setting) {
        if case .extraFolderRemoval = setting, model.lastError == FolderInUse.text { model.lastError = nil }
    }

    /// Runs on the chain; see docs/notes/implementation-notes.md#controls-before-the-first-message
    private func reopen(with setting: Setting) async {
        flushHeldEvents()
        let ownWork = 1
        guard workInFlight == waitingWork.count + ownWork, isSettledExceptWaitingWork else {
            return report(FolderInUse())
        }
        keepInRequest([setting])
        guard let suspending = beginSuspend() else { return }
        _ = await suspending.value
        if case .opening = phase { await openCompletion?.value }
    }

    private func keepInRequest(_ settings: [Setting]) {
        var changed = false
        for setting in settings {
            guard let control = control(for: setting, in: request, shownFolders: model.extraFolders) else { continue }
            apply(control, to: &request, shownMode: model.permissionMode)
            Self.noteDropped(setting, in: &request)
            if let event = Self.event(for: control) { model.apply(event) }
            if case .model = setting, request.effort == nil, resumeSettings.effort != nil { model.effort = nil }
            clearFolderInUse(after: setting)
            changed = true
        }
        if changed { onRequestChanged?(request) }
    }

    private static func noteDropped(_ setting: Setting, in request: inout SessionRequest) {
        switch setting {
        case .extraFolder(let folder):
            request.droppedFolders.removeAll { samePath($0, folder) }
        case .extraFolderRemoval(let folder):
            request.droppedFolders.removeAll { samePath($0, folder) }
            request.droppedFolders.append(folder.standardizedFileURL)
        case .model, .effort, .permissionMode, .fastMode: break
        }
    }

    /// nil when the setting changes nothing.
    private func control(for setting: Setting, in request: SessionRequest, shownFolders: [URL]) -> SessionControl? {
        switch setting {
        case .model(let model): return .setModel(model)
        case .effort(let effort): return .setEffort(effort)
        case .permissionMode(let mode): return .setPermissionMode(mode)
        case .fastMode(let on): return .setFastMode(on)
        case .extraFolder(let folder):
            let known = Self.extraFolders(of: request, shown: shownFolders)
            guard !([request.folder] + known).contains(where: { Self.samePath($0, folder) }) else { return nil }
            return .setExtraFolders(known + [folder.standardizedFileURL])
        case .extraFolderRemoval(let folder):
            let known = Self.extraFolders(of: request, shown: shownFolders)
            let kept = known.filter { !Self.samePath($0, folder) }
            return kept.count == known.count ? nil : .setExtraFolders(kept)
        }
    }

    /// The shown folders, then the requested ones not shown, without the main folder.
    private static func extraFolders(of request: SessionRequest, shown: [URL]) -> [URL] {
        var known = [request.folder]
        for listed in shown + request.extraFolders where !known.contains(where: { samePath($0, listed) }) {
            known.append(listed)
        }
        return Array(known.dropFirst())
    }

    /// `shownMode` is in force while the request names no mode.
    private func apply(_ control: SessionControl, to request: inout SessionRequest, shownMode: String?) {
        switch control {
        case .setModel(let model): request.model = model
        case .setEffort(let effort): request.effort = effort
        case .setPermissionMode(let mode):
            let before = request.permissionMode ?? shownMode
            if before != mode {
                request.previousPermissionMode = before
            } else if request.permissionMode == nil {
                request.previousPermissionMode = modeBeneath(mode)
            }
            request.permissionMode = mode
        case .setFastMode(let on): request.fastMode = on
        case .setExtraFolders(let folders): request.extraFolders = folders
        case .interrupt, .sendNow, .stopTask, .setName: break
        }
    }

    /// The mode the engine named beneath `shown`; nil for a mode it did not answer.
    private func modeBeneath(_ shown: String) -> String? {
        resumeAnswer?.permissionMode == shown ? resumeAnswer?.previousPermissionMode : nil
    }

    private func changeRequest(to updated: SessionRequest) {
        guard updated != request else { return }
        request = updated
        onRequestChanged?(request)
    }

    /// nil unless the event changes a setting from what this open reported before; fast mode is never taken.
    private func reportedChange(_ event: EngineEvent) -> SessionRequest? {
        var updated = request
        switch event {
        case .modelChanged(let model):
            guard Self.changes(model, from: &lastReported.model) else { return nil }
            updated.model = model
        case .effortChanged(let effort):
            guard Self.changes(effort, from: &lastReported.effort) else { return nil }
            updated.effort = effort
        case .permissionModeChanged(let mode):
            let before = lastReported.permissionMode
            guard Self.changes(mode, from: &lastReported.permissionMode), offers(mode) else { return nil }
            apply(.setPermissionMode(mode), to: &updated, shownMode: before)
        case .extraFoldersChanged(let folders):
            guard Self.changes(folders, from: &lastReported.extraFolders), !request.hasNoFolder else { return nil }
            updated.extraFolders = folders
        default:
            return nil
        }
        return updated
    }

    /// Without the models and modes this open reported before: newer ones may be known by now.
    private func withoutRepeats(_ catalog: EngineCatalog) -> EngineCatalog {
        let last = lastReported.catalog ?? .empty
        lastReported.catalog = catalog.filled(from: last)
        let repeatsModels = catalog.current == last.current && catalog.more == last.more
        return EngineCatalog(current: repeatsModels ? [] : catalog.current, more: repeatsModels ? [] : catalog.more,
                             commands: catalog.commands,
                             permissionModes: catalog.permissionModes == last.permissionModes ? []
                                 : catalog.permissionModes)
    }

    /// False for the first report, which is the baseline.
    private static func changes<Value: Equatable>(_ value: Value, from last: inout Value?) -> Bool {
        defer { last = value }
        return last.map { $0 != value } ?? false
    }

    private static func event(for control: SessionControl) -> EngineEvent? {
        switch control {
        case .setModel(let model): .modelChanged(model)
        case .setEffort(let effort): .effortChanged(effort)
        case .setPermissionMode(let mode): .permissionModeChanged(mode)
        case .setFastMode(let on): .fastModeChanged(isOn: on, unavailableReason: nil)
        case .setExtraFolders(let folders): .extraFoldersChanged(folders)
        case .interrupt, .sendNow, .stopTask, .setName: nil
        }
    }

    /// Only the values the request sets, so a value history showed stays when the request has none.
    private func showRequestedSettings() {
        if let value = request.model { model.apply(.modelChanged(value)) }
        if let effort = request.effort { model.apply(.effortChanged(effort)) }
        if let mode = request.permissionMode { model.apply(.permissionModeChanged(mode)) }
        if let on = request.fastMode { model.apply(.fastModeChanged(isOn: on, unavailableReason: nil)) }
        if !request.extraFolders.isEmpty { model.apply(.extraFoldersChanged(request.extraFolders)) }
    }

    func isCommand(_ text: String) -> Bool {
        guard text.hasPrefix("/") else { return false }
        let name = String(text.dropFirst().prefix { !$0.isWhitespace })
        guard !name.isEmpty else { return false }
        return [model.catalog, bundledCatalog].contains { catalog in
            catalog?.commands.contains { $0.name == name || $0.aliases.contains(name) } ?? false
        }
    }

    private static func samePath(_ a: URL, _ b: URL) -> Bool {
        FolderPath.key(a) == FolderPath.key(b)
    }

    // MARK: - Undo

    /// nil when the turn changed no files.
    public func undoAvailability(turnID: String) -> UndoAvailability? {
        guard !isReadOnly, let turn = model.turn(id: turnID) else { return nil }
        guard !model.changedFiles(of: turn).isEmpty else {
            return ChangedFiles.shown(model.items(of: turn)).isEmpty ? nil : .onlyCommands
        }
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
        return await planUndo(turnID: turnID, anchor: anchor, messageID: messageID, covering: first...last,
                              turnCount: turnCount)
    }

    /// Whatever else changed since the covered turns counts as someone else's.
    func planUndo(turnID: String, anchor: TurnRecord, messageID: UUID, covering range: ClosedRange<Int>,
                  turnCount: Int) async -> UndoPlan {
        let covered = model.turns[range]
        let own = Self.unique(covered.flatMap { model.changedFiles(of: $0).map(\.path) })
        await startOrWaitForOpen()
        guard let session = liveSession else {
            return UndoPlan(turnID: turnID, refusal: noSessionText, turnCount: turnCount)
        }
        workInFlight += 1
        defer { workInFlight -= 1 }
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
        return await restoreFiles(plan, before: messageID)
    }

    /// `plan` still holds.
    func restoreFiles(_ plan: UndoPlan, before messageID: UUID) async -> UndoResult {
        guard let session = liveSession else { return undoFailed(noSessionText) }
        rewindsInFlight += 1
        defer { rewindsInFlight -= 1 }
        let rewind = Task { try await session.undoFiles(before: messageID, preview: false) }
        chain { _ = await rewind.result }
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

    static func unique(_ paths: [String]) -> [String] {
        var seen: Set<String> = []
        return paths.filter { seen.insert($0).inserted }
    }

    // MARK: - Editing

    var canGoBack: Bool { engine.descriptor.capabilities.canGoBack }
    var canUndoFiles: Bool { engine.descriptor.capabilities.canUndoFiles }
    var stopsSubagents: Bool { engine.descriptor.capabilities.interruptStopsSubagents }

    var waitingIDs: Set<UUID> { Set((waitingMessages + queuedWhileOpening).map(\.id)) }

    /// A reply runs, or a message the agent has will begin one.
    var isAnswering: Bool {
        model.isTurnRunning || !model.queuedMessageIDs.isEmpty || !unanswered.subtracting(waitingIDs).isEmpty
    }

    func deliverEdited(_ input: UserInput) async {
        lastActivityAt = now()
        onUserMessage?()
        noteFirstSend()
        onSend?()
        awaitsReply = true
        unanswered.insert(input.id)
        await deliver(input)
    }

    func forget(_ turnIDs: [String]) {
        for id in turnIDs { fileHashes[id] = nil }
        onWentBack?()
    }

    // MARK: - Forks

    /// The message a reply runs for, or is about to.
    var messageBeingAnswered: UUID? {
        if let message = model.messageBeingAnswered { return message }
        let sent = model.items.last { if case .user = $0 { true } else { false } }.flatMap { UUID(uuidString: $0.id) }
        guard let sent, model.turn(openedBy: sent) == nil else { return nil }
        let isBeginning = model.isTurnRunning && model.turns.last?.origin == .user
        return isBeginning || unanswered.contains(sent) ? sent : nil
    }

    /// An unsent copy is made again at each open, and the original may have gone on since.
    func endCopyHere() {
        copyEnd = copyEnd ?? model.turns.last { $0.origin == .user && $0.userMessageID != nil }?.userMessageID
    }

    private static func message(after last: UUID, in entries: [HistoryEntry]) throws -> UUID? {
        let model = SessionModel()
        model.loadHistory(entries)
        guard let turn = model.turn(openedBy: last) else { throw ForkPointGone() }
        return model.messageOpening(after: turn.id)
    }

    private struct ForkPointGone: LocalizedError {
        var errorDescription: String? { "The original was edited since, so this fork can’t open. Fork it again." }
    }

    private var undoneMessageIDs: Set<UUID> {
        Set(model.turns.filter(\.isUndone).compactMap(\.userMessageID))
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
        case .onlyCommands: "Undo doesn't restore changes made by commands."
        case .undone: "This reply was already undone."
        case .noUndoPoint: "The agent started this reply before any message, so it has no undo point."
        case .running: "Wait for the current reply to finish, then undo."
        case .available, .availableFromEarlierReply: "This reply can't be undone."
        }
    }

    /// Why an undo the turn allows can't start now.
    private var undoBlocker: String? {
        if rewindsInFlight > 0 { return "Another undo is still restoring files." }
        if !waitingMessages.isEmpty { return "Wait for your message to be sent, then undo." }
        if !queuedWhileOpening.isEmpty {
            return openFailure == nil ? "Wait for your message to be sent, then undo."
                : "A message is still waiting to be sent. Send again to deliver it, then undo."
        }
        return nil
    }

    var noSessionText: String {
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

    var liveSession: (any LiveSession)? {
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
    var isBusy: Bool { isWorking || (mayHaveProcess && !unanswered.isEmpty) }

    private var isWorking: Bool {
        model.isTurnRunning || model.tasks.contains { $0.status == .running } || !model.pendingApprovals.isEmpty
            || !model.queuedMessageIDs.isEmpty || rewindsInFlight > 0
    }

    var mayHaveProcess: Bool {
        switch phase {
        case .idle: false
        case .opening, .suspending: true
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
        settingsWhileOpening = []
        waitingWork = []
        unanswered = []
        dropTitleRequest()
        stopSideQuestion()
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
        case .suspending(let suspending):
            // The suspend's tail sees the close and leaves the controller closed.
            work = Task { _ = await suspending.value }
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
        dropTitleRequest()
        stopSideQuestion()
        openedSession?.terminateNow()
    }

    private func adopt(_ live: any LiveSession) {
        openedSession = live
        if terminateRequested { live.terminateNow() }
    }

    private func markSessionEnded() {
        sessionEnded = true
        ownCards = [:]
        dropTitleRequest()
        // A send while suspending waits for the next open.
        guard !isSuspending else { return }
        unanswered = []
        model.canSend = false
        onSessionEnded?()
    }

    private var isClosed: Bool {
        if case .closed = phase { true } else { false }
    }

    private var isSuspending: Bool {
        if case .suspending = phase { true } else { false }
    }

    // MARK: - Idle shutdown

    /// See docs/notes/implementation-notes.md#idle-shutdown
    var canSuspend: Bool { workInFlight == 0 && isSettledExceptWaitingWork }

    /// The process got no message, so closing it early costs the next one no more than a start.
    var hasUnusedProcess: Bool { deliveriesThisOpen == 0 }

    /// Open and resumable, and the session has nothing left to answer.
    private var isSettledExceptWaitingWork: Bool {
        guard case .open = phase, !sessionEnded, !isWorking, sideQuestionsInFlight == 0,
              unanswered.isSubset(of: waitingMessages.map(\.id)) else { return false }
        return idToResume != nil || !hasDelivered
    }

    /// The id the next open resumes; nil keeps the request, since a new session given no message saved nothing.
    private var idToResume: String? {
        guard request.resumeSessionID != nil || hasDelivered || isSavedCopy else { return nil }
        return model.sessionID ?? request.resumeSessionID ?? request.newSessionID
    }

    /// Closes the process and leaves the controller idle with its thread.
    @discardableResult
    func suspend() async -> Bool {
        flushHeldEvents()
        guard canSuspend, let suspending = beginSuspend() else { return false }
        return await suspending.value
    }

    /// Suspending as soon as this returns; the caller has checked that the session can go.
    @discardableResult
    private func beginSuspend() -> Task<Bool, Never>? {
        guard case .open(let live, let eventLoop) = phase else { return nil }
        let resumeID = idToResume
        isAhead = false
        modelAhead = nil
        dropTitleRequest()
        model.noteSuspending()
        let drainTimeout = drainTimeout
        let work = Task {
            await live.close()
            await Self.drain(eventLoop, within: drainTimeout)
            return self.finishSuspend(resumeID: resumeID)
        }
        phase = .suspending(work)
        return work
    }

    /// Whether the controller went idle.
    private func finishSuspend(resumeID: String?) -> Bool {
        guard isSuspending else {
            model.noteSuspendFinished(reopened: false)
            return false
        }
        phase = .idle
        sessionEnded = false
        openedSession = nil
        seenApprovalIDs = []
        model.noteSuspendFinished(reopened: true)
        model.canSend = true
        if let resumeID {
            var resumed = request
            resumed.resumeSessionID = resumeID
            resumed.newSessionID = nil
            resumed.copiedSessionID = nil
            changeRequest(to: resumed)
        }
        while case .setting(let setting)? = waitingWork.first?.work {
            waitingWork.removeFirst()
            keepInRequest([setting])
        }
        // Same main-actor step as the return to idle, so a send made while suspending reopens exactly once.
        if !queuedWhileOpening.isEmpty || !waitingWork.isEmpty { beginStart() }
        return true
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
                let wasWorking = self?.isModelWorking ?? false
                let tasks = model.tasks
                let suspending = self?.isSuspending ?? false
                model.applyStreamEndWithoutExit(closedByUser: (self?.isClosed ?? false) || suspending)
                if wasRunning && !model.isTurnRunning && !suspending { self?.onTurnEnded?() }
                if !suspending, let self, let notice = diedWorking(wasWorking: wasWorking) { onNotice?(notice) }
                if model.tasks != tasks { self?.onTasksChanged?() }
            }
            self?.markSessionEnded()
            if self?.isSuspending != true { model.canSend = false }
        }
    }

    private static func applyWithoutController(_ events: [EngineEvent], to model: SessionModel) {
        for event in events {
            model.apply(event)
            if case .ended = event { model.canSend = false }
        }
    }

    func receive(_ event: EngineEvent) {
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

    func flushHeldEvents() {
        scheduledFlush?.cancel()
        scheduledFlush = nil
        apply(held.coalescer.flush())
    }

    private func apply(_ events: [EngineEvent]) {
        guard !events.isEmpty else { return }
        lastActivityAt = now()
        let tasks = model.tasks
        for var event in events {
            if isAhead {
                if case .failure = event { continue }
                if case .ended = event { endedAhead() }
            }
            // Another session's message can start work in a process opened ahead.
            switch event {
            case .sessionLine(let line):
                noteUsed()
                if line.kind == .received {
                    // The agent saves it, so the session has something to resume.
                    hasDelivered = true
                    deliveriesThisOpen += 1
                }
            case .turnStarted: noteUsed()
            default: break
            }
            if case .catalog(let catalog) = event { event = .catalog(withoutRepeats(catalog)) }
            if request.hasNoFolder, case .approvalRequested(let asked) = event {
                event = .approvalRequested(NoFolderApprovals.adjusted(asked, ownFolder: request.folder,
                                                                      modes: noFolderModes))
            }
            if case .sessionLine(let line) = event { event = .sessionLine(line.arrived(at: now())) }
            let wasRunning = model.isTurnRunning
            let wasWorking = isModelWorking
            let watched = backgroundRowThatMayFinish(on: event)
            model.apply(event)
            if !wasRunning && model.isTurnRunning { onTurnStarted?() }
            if wasRunning && !model.isTurnRunning && !isSuspending { onTurnEnded?() }
            if !isSuspending {
                for notice in notices(after: event, wasRunning: wasRunning, wasWorking: wasWorking,
                                      watched: watched) { onNotice?(notice) }
            }
            switch event {
            case .userMessage(let id, _): unanswered.remove(id)
            case .turnStarted where !isSuspending: unanswered = []
            case .ended: markSessionEnded()
            case .sessionStarted(let id, _): onSessionStarted?(id)
            case .catalog(let catalog): onCatalog?(catalog)
            case .planUsage(let usage): onPlanUsage?(usage)
            case .sessionLine(let line): onSessionLine?(line)
            case .familyRequested(let request): onFamilyRequest?(request)
            case .familyRequestWithdrawn(let id): onFamilyRequestWithdrawn?(id)
            case .assistantText, .thinking, .toolCall: noteReplyStarted()
            case .modelChanged: resumeSettings.model = nil
            case .effortChanged: resumeSettings.effort = nil
            case .permissionModeChanged: resumeSettings.permissionMode = nil
            default: break
            }
            if let reported = reportedChange(event) { changeRequest(to: reported) }
            if case .toolResult(let result) = event, let change = result.fileChange, let turnID = model.openTurnID {
                recordFileHash(change.path, turnID: turnID)
            }
        }
        if model.tasks != tasks { onTasksChanged?() }
    }

    /// The controller goes back to idle, as after a suspend, instead of showing an end nobody caused.
    private func endedAhead() {
        giveUpAhead()
        beginSuspend()
    }

    private func giveUpAhead() {
        isAhead = false
        modelAhead = nil
        gaveUpAhead = true
    }

    private func noteReplyStarted() {
        guard awaitsReply, !isSuspending else { return }
        awaitsReply = false
        onReplyStarted?()
    }

    // MARK: - Notices

    /// The id of the running background row `event` may finish, unless the user asked to stop it.
    private func backgroundRowThatMayFinish(on event: EngineEvent) -> String? {
        let id: String
        switch event {
        case .taskUpdated(let taskID, _, _), .taskFinished(let taskID, _, _, _): id = taskID
        default: return nil
        }
        let running = model.tasks.contains { $0.id == id && $0.status == .running && $0.isBackground }
        return running && !model.stoppingTaskIDs.contains(id) ? id : nil
    }

    // See docs/notes/implementation-notes.md#session-notices
    private func notices(after event: EngineEvent, wasRunning: Bool, wasWorking: Bool, watched: String?)
        -> [SessionNotice] {
        switch event {
        case .turnStarted(.agent):
            turnAnswersUser = false
            return []
        case .turnStarted(.user):
            turnAnswersUser = true
            taskNoticeSinceUserTurn = false
            return []
        case .userMessage(_, .started) where !turnAnswersUser:
            turnAnswersUser = true
            taskNoticeSinceUserTurn = false
            return []
        case .turnFinished(let usage) where wasRunning:
            let followsTask = taskNoticeSinceUserTurn && !turnAnswersUser
            switch usage.outcome {
            case .completed: return [.replyFinished(failed: false, followsTask: followsTask)]
            case .failed: return [.replyFinished(failed: true, followsTask: followsTask)]
            case .interrupted: return []
            }
        case .ended:
            return diedWorking(wasWorking: wasWorking).map { [$0] } ?? []
        case .taskUpdated, .taskFinished:
            guard let watched, let row = model.tasks.first(where: { $0.id == watched }),
                  row.status == .completed || row.status == .failed else { return [] }
            taskNoticeSinceUserTurn = true
            return [.taskFinished(title: row.description, failed: row.status == .failed)]
        case .approvalRequested(let request):
            guard seenApprovalIDs.insert(request.id).inserted else { return [] }
            if case .questions = request.kind { return [.waiting(isQuestion: true)] }
            return [.waiting(isQuestion: false)]
        default:
            return []
        }
    }

    private var isModelWorking: Bool { model.isTurnRunning || !model.runningTasks.isEmpty }

    private func diedWorking(wasWorking: Bool) -> SessionNotice? {
        guard wasWorking, model.lastError != nil, !model.isUserCloseRequested, !isClosed else { return nil }
        return .replyFinished(failed: true, followsTask: taskNoticeSinceUserTurn && !turnAnswersUser)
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

    static func describe(_ error: Error) -> String {
        if let text = (error as? LocalizedError)?.errorDescription { return text }
        let isFromSystem = error is CustomNSError || type(of: error) is NSError.Type
        return isFromSystem ? error.localizedDescription : String(describing: error)
    }
}

/// Shared with the event loop, so events held when the controller is released still reach the model.
@MainActor
private final class HeldEvents {
    var coalescer = StreamCoalescer()
}
