import Foundation
import ShuttleCore
import Synchronization

// See docs/notes/implementation-notes.md#sigpipe-is-ignored
private let ignoreSIGPIPE: Void = {
    _ = signal(SIGPIPE, SIG_IGN)
}()

// See docs/notes/implementation-notes.md#one-process-per-session
actor ClaudeLiveSession: LiveSession {
    /// What the process is started for; only `session` takes messages.
    enum Purpose { case session, catalog, defaults, mode, context, servers }

    nonisolated let events: AsyncStream<EngineEvent>
    /// For tests.
    nonisolated let launchArguments: [String]

    private enum Raw: Sendable {
        case stdout(Data)
        case stdoutEOF
        case stderr(Data)
        case stderrEOF
        case exited(Int32)
        case drainDeadline
    }

    private struct ControlWaiter {
        /// nil for a request whose reply only its caller reads.
        let control: SessionControl?
        let resume: @Sendable (Result<JSONValue?, ClaudeEngineError>) -> Void
        let timer: Task<Void, Never>
    }

    private static let stderrTailLimit = 4096
    private static let serverPollInterval: Duration = .milliseconds(100)

    private let process: Process
    private nonisolated let group: ProcessGroupSignaller
    private let stdin: StdinWriter
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private let raw: AsyncStream<Raw>.Continuation
    private let closeGrace: Duration
    private let killGrace: Duration
    private let drainAfterExit: Duration
    private let controlTimeout: Duration
    private let sideQuestionTimeout = Duration.seconds(300)
    private let rewindPatience = Duration.seconds(5)

    private var buffer = NDJSONLineBuffer()
    private var mapper: ClaudeEventMapper
    private var stderrTail = Data()
    private var stdoutDone = false
    private var stderrDone = false
    private var exitCode: Int32?
    private var hasEnded = false
    private var stdinClosed = false
    /// Set when `close()` sends SIGTERM or SIGKILL: the exit that causes is not a failure.
    private var stoppedBySignal = false
    /// Set when the process could not be stopped and the session was ended without an exit.
    private var endedWithoutExit = false
    private var closing: Task<Void, Never>?
    private var endWaiters: [UUID: (continuation: CheckedContinuation<Bool, Never>, timer: Task<Void, Never>)] = [:]
    private var controlsSent = 0
    private var controlWaiters: [String: ControlWaiter] = [:]
    private var awaitingInitialize: Bool
    /// Off for sessions that skip `initialize`, which also skip `get_usage` and `get_context_usage`.
    private let requestsUsage: Bool
    private var usageRequestsSent = 0
    /// By id, in the order they went out.
    private var pendingUsageRequests: [String: Int] = [:]
    private var contextRequests = ClaudeContextRequests()
    private var instructionTokens: [String: Int] = [:]
    private var contextTimer: Task<Void, Never>?
    private let contextTimeout: Duration
    private let contextClock: @Sendable () -> ContinuousClock.Instant
    private let launchedFolders: Set<String>
    private let savedHistory: @Sendable () -> Data?
    private let hasNoFolder: Bool
    private enum SettingsRead { case atOpen, afterModelChange }
    private let readsSettings: Bool
    private var settingsRequestsSent = 0
    private var pendingSettingsRequests: [String: SettingsRead] = [:]
    // See docs/notes/implementation-notes.md#send-now
    private var isSendingNow = false
    private var fastModeDecided: Bool
    // See docs/notes/implementation-notes.md#fast-mode
    private var awaitsSettings: Bool
    // See docs/notes/implementation-notes.md#the-first-message-waits-for-the-tools
    private var awaitsServers: Bool
    private var serverRequestsSent = 0
    private var serverRequest: String?
    private var holdsUserLines: Bool { awaitsSettings || awaitsServers }
    private typealias HeldLine = (line: Data, done: @Sendable (Result<Void, any Error>) -> Void)
    private var heldLines: [HeldLine] = []
    private let holdLimit: Duration
    private var holdCap: Task<Void, Never>?
    private let purpose: Purpose
    private enum Report { case catalog(EngineCatalog), defaults(SessionDefaults), mode(String), context(ContextUsage) }
    private enum ReportAnswer { case pending, answered(Report?) }
    private var reportAnswer = ReportAnswer.pending
    private var reportWaiters: [UUID: (continuation: CheckedContinuation<Report?, Never>,
                                       timer: Task<Void, Never>)] = [:]
    private var startingMode: String?
    private let drift: DriftRecorder?
    private var cliVersion: String?
    private var tools: ClaudeShuttleTools?
    private let apps: (any AppControlSession)?
    private var appCards: [String: (step: String, answer: CheckedContinuation<ApprovalDecision, Never>)] = [:]
    private var appCardsShown = 0
    private var appSteps: [String: Task<Void, Never>] = [:]

    /// Throws if the process cannot be launched. Graces: docs/notes/implementation-notes.md#closing-a-session
    init(executable: URL, arguments: [String], environment: [String: String], folder: URL,
         closeGrace: Duration = .seconds(5), killGrace: Duration = .seconds(2),
         drainAfterExit: Duration = .seconds(2), controlTimeout: Duration = .seconds(30),
         holdLimit: Duration = .seconds(3), initializes: Bool = false, fastMode: Bool? = nil,
         purpose: Purpose = .session, projectDirectory: URL? = nil,
         launchedFolders: [URL] = [], contextTimeout: Duration = .seconds(30),
         contextClock: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
         drift: DriftRecorder? = nil, hasNoFolder: Bool = false, familyRole: FamilyRole? = nil,
         appControl: (any AppControl)? = nil,
         sessionsRoot: URL? = nil, localSession: @escaping ClaudePeers.LocalLookup = { _ in nil },
         savedHistory: @escaping @Sendable () -> Data? = { nil }) throws {
        _ = ignoreSIGPIPE
        let (events, continuation) = AsyncStream.makeStream(of: EngineEvent.self)
        let (rawItems, raw) = AsyncStream.makeStream(of: Raw.self)
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()

        let group = ProcessGroupSignaller()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = folder
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.terminationHandler = { process in
            group.exited()
            let code = process.terminationReason == .uncaughtSignal
                ? 128 + process.terminationStatus : process.terminationStatus
            raw.yield(.exited(code))
        }

        self.events = events
        self.drift = drift
        self.launchArguments = arguments
        self.process = process
        self.group = group
        let stdin = StdinWriter(stdinPipe.fileHandleForWriting)
        self.stdin = stdin
        self.continuation = continuation
        self.raw = raw
        self.closeGrace = closeGrace
        self.killGrace = killGrace
        self.drainAfterExit = drainAfterExit
        self.controlTimeout = controlTimeout
        self.awaitingInitialize = initializes
        self.purpose = purpose
        self.requestsUsage = initializes && purpose == .session
        self.readsSettings = initializes && [.session, .defaults].contains(purpose)
        self.fastModeDecided = fastMode != nil
        self.awaitsSettings = initializes && purpose == .session && fastMode == nil
        self.awaitsServers = initializes && purpose == .session
        self.holdLimit = holdLimit
        self.savedHistory = savedHistory
        self.launchedFolders = Set(launchedFolders.map(Self.folderKey)).subtracting([Self.folderKey(folder)])
        self.hasNoFolder = hasNoFolder
        self.contextTimeout = contextTimeout
        self.contextClock = contextClock
        self.mapper = ClaudeEventMapper(folder: hasNoFolder ? nil : folder, projectDirectory: projectDirectory,
                                        sessionsRoot: sessionsRoot, localSession: localSession)
        let appControl = purpose == .session ? appControl : nil
        self.apps = appControl?.makeSession()
        self.tools = purpose == .session ? ClaudeShuttleTools(role: familyRole, appUsage: appControl?.usage) : nil
        let fastModeLine = initializes && purpose == .session && fastMode == true
            ? try? ClaudeControl.requestLine(id: "shuttle-1", .setFastMode(true)) : nil
        if fastModeLine != nil { controlsSent = 1 }

        try process.run()
        group.launched(process.processIdentifier)
        Self.read(stdoutPipe.fileHandleForReading, name: "stdout",
                  chunk: { raw.yield(.stdout($0)) }, eof: { raw.yield(.stdoutEOF) })
        Self.read(stderrPipe.fileHandleForReading, name: "stderr",
                  chunk: { raw.yield(.stderr($0)) }, eof: { raw.yield(.stderrEOF) })
        if initializes, let line = try? ClaudeInitialize.requestLine(offersTools: purpose == .session) {
            stdin.write(line) { _ in }
            // No waiter: its reply changes nothing; see docs/notes/implementation-notes.md#opening-a-session
            if let fastModeLine { stdin.write(fastModeLine) { _ in } }
        }
        // The single pump; see docs/notes/implementation-notes.md#event-ordering
        Task { [weak self] in
            for await item in rawItems {
                guard let self else { return }
                await self.handle(item)
            }
        }
    }

    deinit {
        // Dropped without close(): don't leave the CLI running.
        if process.isRunning { process.terminate() }
        continuation.finish()
        raw.finish()
    }

    // MARK: - LiveSession

    func send(_ input: UserInput) async throws {
        guard closing == nil, !hasEnded, exitCode == nil else { throw ClaudeEngineError.sessionNotRunning }
        let line = try ClaudeUserLine.line(for: input)
        // Before the write, so output caused by this message can't be mapped first.
        emit(mapper.userMessageSent(id: input.id.uuidString.lowercased(), isFromUser: input.isFromUser))
        if !input.waitsUntilWritten, hold(line, isUserLine: true, done: { _ in }) { return }
        let writer = stdin
        // The body runs on the actor, so the write is queued before any later close of stdin.
        let result: Result<Void, any Error> = await withCheckedContinuation { continuation in
            let done: @Sendable (Result<Void, any Error>) -> Void = { continuation.resume(returning: $0) }
            if !hold(line, isUserLine: true, done: done) { writer.write(line, done: done) }
        }
        if case .failure(let error) = result { throw Self.sendError(error) }
    }

    func perform(_ control: SessionControl) async throws {
        if hasNoFolder, case .setExtraFolders(let folders) = control {
            guard folders.isEmpty else { throw ClaudeNoFolder.takesNoFolders }
            return
        }
        // See docs/notes/implementation-notes.md#extra-folders
        if case .setExtraFolders(let folders) = control, closing == nil, !hasEnded, exitCode == nil,
           !launchedFolders.isSubset(of: folders.map(Self.folderKey)) {
            throw RequiresReopen()
        }
        if case .setFastMode = control { fastModeDecided = true }
        if case .sendNow = control { isSendingNow = true }
        do {
            _ = try await sendControl(control) { try ClaudeControl.requestLine(id: $0, control) }
        } catch {
            if case .sendNow = control { isSendingNow = false }
            throw error
        }
    }

    private func repeatSendNow() async {
        guard isSendingNow else { return }
        _ = try? await sendControl(.sendNow) { try ClaudeControl.requestLine(id: $0, .sendNow) }
    }

    // See docs/notes/implementation-notes.md#forking-and-going-back
    func goBack(before messageID: UUID, past later: [UUID]) async throws -> WentBack {
        var reached: UUID?
        var answer = try await rewindConversation(to: messageID)
        if answer == .stale {
            do {
                // One the CLI doesn't count as a message of its own is refused too, and passed by going further back.
                for step in steps(after: messageID, knowing: later) where try await rewindConversation(to: step) == .done {
                    if later.contains(step) { reached = step }
                }
                answer = try await rewindConversation(to: messageID)
            } catch where reached != nil {
                return WentBack(reached: reached, problem: error.localizedDescription)
            }
        }
        return switch answer {
        case .done: WentBack(reached: messageID)
        case .busy: WentBack(reached: reached, problem: "Claude Code is still working on a reply.")
        case .stale: WentBack(reached: reached, problem: "Claude Code could not go back to this message.")
        case .refused(let reason): WentBack(reached: reached, problem: reason)
        }
    }

    /// Newest first: what the CLI has saved, which holds lines Shuttle doesn't show, and what it may not have yet.
    private func steps(after messageID: UUID, knowing later: [UUID]) -> [UUID] {
        let saved = savedHistory().map { ClaudeCutPoint.userLines(after: messageID, in: $0) } ?? []
        return later.filter { !saved.contains($0) } + saved
    }

    private func rewindConversation(to messageID: UUID) async throws -> ClaudeControl.Rewind {
        let deadline = ContinuousClock.now + rewindPatience
        while true {
            let payload = try await sendControl(nil) {
                try ClaudeControl.rewindConversationLine(id: $0, userMessageID: messageID)
            }
            let answer = ClaudeControl.rewind(from: payload)
            guard answer == .busy, ContinuousClock.now < deadline else { return answer }
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    func makeTitle(for message: String) async throws -> String? {
        ClaudeTitle.title(from: try await sendControl(nil) { try ClaudeTitle.requestLine(id: $0, message: message) })
    }

    // See docs/notes/implementation-notes.md#side-chat
    func askSideQuestion(_ question: String, after earlier: [SideExchange]) async throws -> String {
        guard closing == nil, !hasEnded, exitCode == nil else { throw ClaudeEngineError.sessionNotRunning }
        controlsSent += 1
        let id = "shuttle-\(controlsSent)"
        let line = try ClaudeSideQuestion.requestLine(id: id, question: question, earlier: earlier)
        let result: Result<JSONValue?, ClaudeEngineError> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queueControl(nil, id: id, line: line, timeout: sideQuestionTimeout) { continuation.resume(returning: $0) }
            }
        } onCancel: {
            Task { await self.giveUpSideQuestion(id) }
        }
        try Task.checkCancellation()
        return try ClaudeSideQuestion.answer(from: result.get())
    }

    private func giveUpSideQuestion(_ id: String) {
        guard controlWaiters[id] != nil, let line = try? ClaudeSideQuestion.cancelLine(id: id) else { return }
        if !hold(line, isUserLine: false, done: { _ in }) { stdin.write(line) { _ in } }
        settleControl(id, .failure(.controlTimedOut))
    }

    /// The reply's `response`. See docs/notes/implementation-notes.md#control-requests
    func sendControl(_ control: SessionControl?, idPrefix: String = "shuttle-", timeout: Duration? = nil,
                     line makeLine: (String) throws -> Data) async throws -> JSONValue? {
        guard closing == nil, !hasEnded, exitCode == nil else { throw ClaudeEngineError.sessionNotRunning }
        controlsSent += 1
        let id = idPrefix + String(controlsSent)
        let line = try makeLine(id)
        let result: Result<JSONValue?, ClaudeEngineError> = await withCheckedContinuation { continuation in
            queueControl(control, id: id, line: line, timeout: timeout) { continuation.resume(returning: $0) }
        }
        return try result.get()
    }

    /// Stores the waiter and queues the write in one actor step, so the reply can't come first.
    private func queueControl(_ control: SessionControl?, id: String, line: Data, timeout: Duration? = nil,
                              resume: @escaping @Sendable (Result<JSONValue?, ClaudeEngineError>) -> Void) {
        if control == .interrupt { mapper.noteInterruptSent() }
        let timeout = timeout ?? controlTimeout
        let timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            await self?.settleControl(id, .failure(.controlTimedOut))
        }
        controlWaiters[id] = ControlWaiter(control: control, resume: resume, timer: timer)
        let done: @Sendable (Result<Void, any Error>) -> Void = { [weak self] written in
            guard case .failure(let error) = written else { return }
            Task { await self?.settleControl(id, .failure(Self.sendError(error))) }
        }
        if !hold(line, isUserLine: false, done: done) { stdin.write(line, done: done) }
    }

    /// For a control no caller waits on; a failure leaves the state the CLI reports.
    private func queueUnwaitedControl(_ control: SessionControl) {
        controlsSent += 1
        let id = "shuttle-\(controlsSent)"
        guard let line = try? ClaudeControl.requestLine(id: id, control) else { return }
        queueControl(control, id: id, line: line) { _ in }
    }

    // See docs/notes/implementation-notes.md#approvals
    func respond(to requestID: String, with decision: ApprovalDecision) async throws {
        guard closing == nil, !hasEnded, exitCode == nil else { throw ClaudeEngineError.sessionNotRunning }
        if let card = appCards.removeValue(forKey: requestID) {
            card.answer.resume(returning: decision)
            if case .deny(_, interrupt: true) = decision { queueUnwaitedControl(.interrupt) }
            return
        }
        let stops = if case .deny(_, interrupt: true) = decision { !mapper.isForm(requestID) } else { false }
        guard let line = mapper.reply(to: requestID, with: decision) else { throw ApprovalNotPending() }
        if hold(line, isUserLine: false, done: { _ in }) {
            if stops { queueUnwaitedControl(.interrupt) }
            return
        }
        let writer = stdin
        let result: Result<Void, any Error> = await withCheckedContinuation { continuation in
            writer.write(line) { continuation.resume(returning: $0) }
            if stops { queueUnwaitedControl(.interrupt) }
        }
        if case .failure(let error) = result { throw Self.sendError(error) }
    }

    func answer(_ requestID: String, with answer: FamilyAnswer) async throws {
        guard closing == nil, !hasEnded, exitCode == nil,
              let line = tools?.answer(requestID, with: answer) else { return }
        let writer = stdin
        // Never behind the held lines: the turn waits for it.
        let result: Result<Void, any Error> = await withCheckedContinuation { continuation in
            writer.write(line) { continuation.resume(returning: $0) }
        }
        if case .failure(let error) = result { throw Self.sendError(error) }
    }

    private func serverMessageReceived(_ message: JSONValue, server: String, requestID: String) {
        if server == ClaudeShuttleTools.server, let call = tools?.step(in: message, requestID: requestID) {
            return runStep(call.step, requestID: requestID, toolCallID: call.toolCallID)
        }
        defer { dropWithdrawnSteps() }
        guard server == ClaudeShuttleTools.server,
              let received = tools?.receive(message, requestID: requestID, checklist: mapper.checklistAnswer) else {
            emit(mapper.map(.unhandledRequest(requestID: requestID, subtype: "mcp_message")))
            drift?.note(engine: .claude, name: "control_request:mcp_message", reason: .refused, cliVersion: cliVersion)
            return refuse(requestID)
        }
        if let reply = received.reply { stdin.write(reply) { _ in } }
        emit(received.events)
    }

    // MARK: - Mac apps

    // See docs/notes/implementation-notes.md#mac-apps-for-claude
    private func runStep(_ step: AppControlStep, requestID: String, toolCallID: String?) {
        // The CLI goes on with its turn for a while after its input closed.
        guard let apps, closing == nil, !hasEnded, exitCode == nil else { return }
        let ask: AskForApp = { [weak self] kind in
            await self?.askForApp(kind, step: requestID, toolCallID: toolCallID) ?? Self.noAnswer
        }
        appSteps[requestID] = Task {
            let answer = await apps.run(step, ask: ask)
            appSteps[requestID] = nil
            dropCard(of: requestID)
            if let line = tools?.answer(step: requestID, with: answer) { stdin.write(line) { _ in } }
        }
    }

    private static let noAnswer = ApprovalDecision.deny(message: nil, interrupt: false)

    private func askForApp(_ kind: ApprovalRequest.Kind, step: String, toolCallID: String?) async -> ApprovalDecision {
        guard tools?.isOpen(step: step) == true else { return Self.noAnswer }
        appCardsShown += 1
        let id = "shuttle-app-\(appCardsShown)"
        emit([.approvalRequested(ApprovalRequest(id: id, toolCallID: toolCallID, kind: kind, toolKind: .other,
                                                 takesNote: false))])
        return await withCheckedContinuation { appCards[id] = (step, $0) }
    }

    private func dropWithdrawnSteps() {
        for (step, work) in appSteps where tools?.isOpen(step: step) != true {
            appSteps[step] = nil
            work.cancel()
            dropCard(of: step)
        }
    }

    private func dropCard(of step: String) {
        for (id, card) in appCards where card.step == step {
            appCards[id] = nil
            emit([.approvalWithdrawn(id: id)])
            card.answer.resume(returning: Self.noAnswer)
        }
    }

    nonisolated func terminateNow() {
        group.terminate()
    }

    /// For tests.
    nonisolated var processID: pid_t? { group.pid }

    /// For tests.
    var hasExited: Bool { exitCode != nil }

    func close() async {
        if let closing {
            await closing.value
            return
        }
        releaseHeldLines()
        let shutdown = Task { await self.shutDown() }
        closing = shutdown
        dropOpenCalls()
        failPendingControls()
        await apps?.stop()
        await shutdown.value
    }

    private func dropOpenCalls() {
        emit(tools?.withdrawAll() ?? [])
        dropWithdrawnSteps()
        if let apps { Task { await apps.stop() } }
    }

    // MARK: - Closing

    // See docs/notes/implementation-notes.md#closing-a-session
    private func shutDown() async {
        // Never waited on; see docs/notes/implementation-notes.md#stdin-ordering
        closeStdin()
        if await waitForEnd(within: closeGrace) { return }
        stop(with: SIGTERM)
        if await waitForEnd(within: killGrace) { return }
        stop(with: SIGKILL)
        // The exit, then at most `drainAfterExit` for the pipes.
        if await waitForEnd(within: drainAfterExit + .seconds(5)) { return }
        // Still not ended after SIGKILL (should not happen): end anyway, as LiveSession requires.
        endedWithoutExit = true
        finishSession()
    }

    private func stop(with signal: Int32) {
        guard exitCode == nil, process.isRunning else { return }
        stoppedBySignal = true
        if signal == SIGTERM {
            process.terminate()
        } else {
            kill(process.processIdentifier, signal)
        }
    }

    private func closeStdin() {
        guard !stdinClosed else { return }
        stdinClosed = true
        stdin.close()
    }

    /// True once the session has ended; false if `timeout` passed first.
    private func waitForEnd(within timeout: Duration) async -> Bool {
        if hasEnded { return true }
        let id = UUID()
        return await withCheckedContinuation { continuation in
            let timer = Task { [weak self] in
                try? await Task.sleep(for: timeout)
                await self?.endWaitTimedOut(id)
            }
            endWaiters[id] = (continuation, timer)
        }
    }

    private func endWaitTimedOut(_ id: UUID) {
        endWaiters.removeValue(forKey: id)?.continuation.resume(returning: false)
    }

    // MARK: - The pump

    private func handle(_ item: Raw) {
        guard !hasEnded else { return }
        switch item {
        case .stdout(let data):
            for line in buffer.append(data) { route(line) }
        case .stdoutEOF:
            flushPartialLine()
            stdoutDone = true
        case .stderr(let data):
            stderrTail.append(data)
            if stderrTail.count > Self.stderrTailLimit {
                stderrTail = Data(stderrTail.suffix(Self.stderrTailLimit))
            }
        case .stderrEOF:
            stderrDone = true
        case .exited(let code):
            exitCode = code
            let raw = raw
            let delay = drainAfterExit
            Task {
                try? await Task.sleep(for: delay)
                raw.yield(.drainDeadline)
            }
        case .drainDeadline:
            finishSession()
        }
        if exitCode != nil, stdoutDone, stderrDone { finishSession() }
    }

    private func flushPartialLine() {
        if let rest = buffer.finish() { route(rest) }
    }

    private func route(_ line: Data) {
        let decoded = ClaudeWireEvent.decode(line)
        noteDrift(in: line, decoded)
        guard let wire = decoded else { return }
        if case let .controlResponse(id, reply) = wire {
            controlReplied(id, reply)
            return
        }
        emit(mapper.map(wire))
        switch wire {
        case .serverMessage(let id, let server, let message):
            serverMessageReceived(message, server: server, requestID: id)
        case .hookCalled(let id, _):
            if let line = try? ClaudeControl.answerLine(to: id, [:]) { stdin.write(line) { _ in } }
        case .promptWithdrawn(let id):
            emit(tools?.withdraw(id) ?? [])
            dropWithdrawnSteps()
        case .elicitation(let id, _) where !mapper.isPending(id):
            drift?.note(engine: .claude, name: "control_request:elicitation", reason: .refused, cliVersion: cliVersion)
            refuse(id)
        case .unhandledRequest(let id, let subtype):
            if ["can_use_tool", "mcp_message"].contains(subtype) {
                drift?.note(engine: .claude, name: "control_request:" + subtype, reason: .refused,
                            cliVersion: cliVersion)
            }
            refuse(id)
        case .taskStarted(let task) where isSendingNow && task.is_backgrounded == false:
            Task { await repeatSendNow() }
        case .commandLifecycle(_, state: "started"):
            isSendingNow = false
        case .result:
            isSendingNow = false
            if let apps { Task { await apps.rest() } }
            requestUsage()
            requestContext(after: .growth)
        case .compactBoundary:
            requestContext(after: .replacement)
        case .user(let line) where !line.results.isEmpty:
            requestContext(after: .toolResult)
        default:
            break
        }
    }

    /// The CLI waits for an answer to each of its requests, for as long as it takes.
    private func refuse(_ requestID: String) {
        guard let line = try? ClaudeControl.refusalLine(to: requestID) else { return }
        stdin.write(line) { _ in }
    }

    // See docs/notes/implementation-notes.md#drift-record
    private func noteDrift(in line: Data, _ wire: ClaudeWireEvent?) {
        guard let drift else { return }
        if case .systemInit(let start) = wire, let version = start.claude_code_version { cliVersion = version }
        if case .streamEvent = wire { return }
        for finding in ClaudeWireDrift.findings(in: line, decoded: wire != nil) {
            drift.note(engine: .claude, name: finding.name, reason: finding.reason, cliVersion: cliVersion)
        }
    }

    // MARK: - Settings

    // See docs/notes/implementation-notes.md#starting-from-the-users-settings
    private func requestSettings(_ read: SettingsRead) {
        guard readsSettings, closing == nil, !hasEnded, exitCode == nil else { return }
        settingsRequestsSent += 1
        let id = ClaudeSettings.requestIDPrefix + String(settingsRequestsSent)
        guard let line = try? ClaudeSettings.requestLine(id: id) else { return }
        pendingSettingsRequests[id] = read
        stdin.write(line) { _ in }
    }

    private func settingsReplied(_ payload: JSONValue?, read: SettingsRead) {
        let applied = ClaudeSettings.applied(from: payload)
        emit(mapper.settingsReplied(applied, includingModel: read == .atOpen))
        if read == .atOpen, purpose == .session, !fastModeDecided, applied.fastMode == true {
            fastModeDecided = true
            // Ahead of the held lines.
            let held = heldLines
            heldLines = []
            queueUnwaitedControl(.setFastMode(true))
            heldLines = held
        }
        answerDefaults(applied)
    }

    // MARK: - Lines held for the settings and the servers

    /// True when `line` waits for the hold to end, after every line held before it.
    private func hold(_ line: Data, isUserLine: Bool,
                      done: @escaping @Sendable (Result<Void, any Error>) -> Void) -> Bool {
        guard holdsUserLines, isUserLine || !heldLines.isEmpty else { return false }
        heldLines.append((line, done))
        if holdCap == nil {
            let limit = holdLimit
            holdCap = Task { [weak self] in
                try? await Task.sleep(for: limit)
                guard !Task.isCancelled else { return }
                await self?.releaseHeldLines()
            }
        }
        askForServers()
        return true
    }

    private func releaseHeldLines() {
        awaitsSettings = false
        awaitsServers = false
        holdCap?.cancel()
        holdCap = nil
        let held = heldLines
        heldLines = []
        for held in held { stdin.write(held.line, done: held.done) }
    }

    private func settingsKnown() {
        awaitsSettings = false
        askForServers()
    }

    /// Asked only once a message waits, so a process nobody writes to is left alone.
    private func askForServers() {
        guard awaitsServers, !awaitsSettings, !heldLines.isEmpty, serverRequest == nil else { return }
        serverRequestsSent += 1
        let id = ClaudeServers.requestIDPrefix + String(serverRequestsSent)
        guard let line = try? ClaudeServers.requestLine(id: id) else { return releaseHeldLines() }
        serverRequest = id
        stdin.write(line) { _ in }
    }

    private func serversReplied(_ reply: ClaudeControlReply) {
        guard case .success(let payload) = reply, ClaudeServers.areConnecting(payload) else { return releaseHeldLines() }
        Task { [weak self] in
            try? await Task.sleep(for: Self.serverPollInterval)
            await self?.askForServersAgain()
        }
    }

    private func askForServersAgain() {
        serverRequest = nil
        askForServers()
    }

    // MARK: - The servers, asked for

    private func serverStatus(within timeout: Duration? = nil) async throws -> JSONValue? {
        try await sendControl(nil, idPrefix: ClaudeServers.listRequestIDPrefix, timeout: timeout) {
            try ClaudeServers.requestLine(id: $0)
        }
    }

    /// The CLI names all of the account's connectors at once, some time after it started; none by the limit is no answer.
    func connectorNames(within limit: Duration) async -> [String] {
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline,
              let payload = try? await serverStatus(within: deadline - ContinuousClock.now) {
            let names = ClaudeServers.connectorNames(payload)
            if !names.isEmpty { return names }
            try? await Task.sleep(for: Self.serverPollInterval)
        }
        return []
    }

    func toolServers() async throws -> [ToolServer]? {
        ClaudeToolServers.list(from: try await serverStatus(), instructionTokens: instructionTokens)
    }

    /// The CLI doesn't say how a sign-in went, so its servers are asked for until this one is connected.
    func signIn(to server: String, open: @escaping OpenSignInPage) async throws {
        if try await toolServers()?.first(where: { $0.id == server })?.state == .ready { return }
        let page = ClaudeSignIn.Page(try await sendControl(nil, idPrefix: ClaudeSignIn.requestIDPrefix) {
            try ClaudeSignIn.requestLine(id: $0, server: server)
        })
        if let address = page.address { try await open(address) }
        let deadline = ContinuousClock.now + (page.address == nil ? .seconds(10) : SignInFailed.limit)
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: page.reportsBack ? .seconds(1) : .seconds(3))
            if !page.reportsBack { await reconnect(server) }
            let state = try await toolServers()?.first { $0.id == server }?.state
            if state == .ready { return }
            if case .failed(let reason) = state { throw SignInFailed(reason) }
        }
        throw SignInFailed.timedOut
    }

    /// Harmless for one that is connected or still needs the sign-in.
    func reconnect(_ server: String) async {
        guard let state = try? await toolServers()?.first(where: { $0.id == server })?.state,
              state == .needsSignIn else { return }
        _ = try? await sendControl(nil) { try ClaudeSignIn.reconnectLine(id: $0, server: server) }
    }

    /// All servers once none is connecting any more, or as they are at `limit`.
    func settledServers(within limit: Duration, connectorsNamedWithin naming: Duration) async throws -> ToolServerList {
        let settings = try await sendControl(nil, idPrefix: ClaudeSettings.requestIDPrefix) {
            try ClaudeSettings.requestLine(id: $0)
        }
        let connectorsAreOff = ClaudeSettings.turnsConnectorsOff(settings)
        let start = ContinuousClock.now
        while true {
            let payload = try await serverStatus()
            let waited = ContinuousClock.now - start
            let areNamed = connectorsAreOff || waited >= naming || !ClaudeServers.connectorNames(payload).isEmpty
            if waited >= limit || areNamed && !ClaudeServers.areConnecting(payload) {
                return .claude(from: payload, connectorsAreOff: connectorsAreOff)
            }
            try await Task.sleep(for: Self.serverPollInterval)
        }
    }

    // MARK: - Reading without a session

    /// The `initialize` reply's catalog; nil when it lists no model or none came before the end, `timeout` or a cancel.
    func reportedCatalog(within timeout: Duration) async -> EngineCatalog? {
        if case .catalog(let catalog) = await report(within: timeout) { catalog } else { nil }
    }

    /// What `initialize` and `get_settings` say a new session starts with; nil when either gave no answer.
    func reportedDefaults(within timeout: Duration) async -> SessionDefaults? {
        if case .defaults(let defaults) = await report(within: timeout) { defaults } else { nil }
    }

    /// The mode a new session starts in, from the `initialize` reply alone.
    func reportedMode(within timeout: Duration) async -> String? {
        if case .mode(let mode) = await report(within: timeout) { mode } else { nil }
    }

    /// Totals only: no server starts for it, so the breakdown would lack their tools.
    func reportedContext(within timeout: Duration) async -> ContextUsage? {
        guard case .context(let usage) = await report(within: timeout) else { return nil }
        return ContextUsage(usedTokens: usage.usedTokens, windowTokens: usage.windowTokens,
                            autoCompactTokens: usage.autoCompactTokens, breakdownNeedsSession: true)
    }

    private func report(within timeout: Duration) async -> Report? {
        if case .answered(let report) = reportAnswer { return report }
        if hasEnded { return nil }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume(returning: nil) }
                let timer = Task { [weak self] in
                    try? await Task.sleep(for: timeout)
                    await self?.stopWaitingForReport(id)
                }
                reportWaiters[id] = (continuation, timer)
            }
        } onCancel: {
            Task { await self.stopWaitingForReport(id) }
        }
    }

    private func stopWaitingForReport(_ id: UUID) {
        guard let waiter = reportWaiters.removeValue(forKey: id) else { return }
        waiter.timer.cancel()
        waiter.continuation.resume(returning: nil)
    }

    private func answerReport(_ report: Report?) {
        guard case .pending = reportAnswer else { return }
        reportAnswer = .answered(report)
        let waiters = reportWaiters.values
        reportWaiters = [:]
        for waiter in waiters {
            waiter.timer.cancel()
            waiter.continuation.resume(returning: report)
        }
    }

    private func answerDefaults(_ applied: ClaudeSettings.Applied) {
        guard purpose == .defaults else { return }
        answerReport(.defaults(SessionDefaults(model: applied.model, effort: applied.effort,
                                               permissionMode: startingMode, fastMode: applied.fastMode == true)))
    }

    // MARK: - Plan usage

    // See docs/notes/implementation-notes.md#plan-usage-from-the-cli
    private func requestUsage() {
        guard requestsUsage, closing == nil, !hasEnded, exitCode == nil else { return }
        usageRequestsSent += 1
        let id = ClaudeUsage.requestIDPrefix + String(usageRequestsSent)
        guard let line = try? ClaudeUsage.requestLine(id: id) else { return }
        pendingUsageRequests[id] = usageRequestsSent
        stdin.write(line) { _ in }
    }

    // See docs/notes/implementation-notes.md#context-from-the-cli
    private func requestContext(after trigger: ClaudeContextRequests.Trigger) {
        guard requestsUsage || purpose == .context, closing == nil, !hasEnded, exitCode == nil else { return }
        if let id = contextRequests.trigger(trigger, at: contextClock()) { askForContext(id) }
    }

    private func askForContext(_ id: String) {
        guard let line = try? ClaudeContext.requestLine(id: id) else { return }
        stdin.write(line) { _ in }
        let timeout = contextTimeout
        contextTimer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            await self?.contextFinished(id, payload: nil)
        }
    }

    /// `payload` is nil after an error reply or none in time.
    private func contextFinished(_ id: String, payload: JSONValue?) {
        if purpose == .context { answerReport(payload.flatMap(ClaudeContext.usage).map(Report.context)) }
        let (isShown, next) = contextRequests.finish(id, at: contextClock())
        if isShown || next != nil { contextTimer?.cancel() }
        if isShown { emit(mapper.contextReplied(payload)) }
        if isShown, let payload { instructionTokens = ClaudeContext.instructionTokens(from: payload) }
        if let next, closing == nil, !hasEnded, exitCode == nil { askForContext(next) }
    }

    // MARK: - Control replies

    private func controlReplied(_ id: String, _ reply: ClaudeControlReply) {
        if id == ClaudeInitialize.requestID, awaitingInitialize {
            awaitingInitialize = false
            if case .success(let payload) = reply {
                emit(mapper.initialized(payload))
                startingMode = payload?["current_permission_mode"]?.stringValue
                if purpose == .mode { return answerReport(startingMode.map(Report.mode)) }
                if purpose == .context { return requestContext(after: .growth) }
                if purpose != .defaults { answerReport(ClaudeInitialize.catalog(from: payload).map(Report.catalog)) }
                requestSettings(.atOpen)
                if pendingSettingsRequests.isEmpty { settingsKnown() }
                requestUsage()
                requestContext(after: .growth)
            } else {
                answerReport(nil)
                releaseHeldLines()
            }
            return
        }
        if id.hasPrefix(ClaudeUsage.requestIDPrefix) {
            guard let number = pendingUsageRequests.removeValue(forKey: id), case .success(let payload) = reply else { return }
            let reading = mapper.usageReplied(payload)
            // Detached answers can come in any order, and an older one says less.
            if !reading.isEmpty { pendingUsageRequests = pendingUsageRequests.filter { $0.value > number } }
            emit(reading)
            return
        }
        if id.hasPrefix(ClaudeServers.requestIDPrefix) {
            if id == serverRequest { serversReplied(reply) }
            return
        }
        if id.hasPrefix(ClaudeContext.requestIDPrefix) {
            if case .success(let payload) = reply {
                contextFinished(id, payload: payload)
            } else {
                contextFinished(id, payload: nil)
            }
            return
        }
        if let read = pendingSettingsRequests.removeValue(forKey: id) {
            if case .success(let payload) = reply { settingsReplied(payload, read: read) }
            if read == .atOpen {
                settingsKnown()
                answerReport(nil)
            }
            return
        }
        guard let waiter = controlWaiters[id] else { return }
        switch reply {
        case .success(let payload):
            if let control = waiter.control {
                emit(mapper.applied(ClaudeControl.events(after: control, payload: payload)))
                // The CLI moves effort with the model and says nothing (spike Q14 §3).
                if case .setModel = control {
                    requestSettings(.afterModelChange)
                    requestContext(after: .replacement)
                }
            }
            settleControl(id, .success(payload))
        case .error(let text):
            settleControl(id, .failure(.controlRejected(text)))
        }
    }

    private func settleControl(_ id: String, _ result: Result<JSONValue?, ClaudeEngineError>) {
        guard let waiter = controlWaiters.removeValue(forKey: id) else { return }
        waiter.timer.cancel()
        waiter.resume(result)
    }

    private func failPendingControls() {
        for id in Array(controlWaiters.keys) { settleControl(id, .failure(.sessionNotRunning)) }
    }

    // See docs/notes/implementation-notes.md#ending-a-session
    private func finishSession() {
        guard !hasEnded, exitCode != nil || endedWithoutExit else { return }
        hasEnded = true
        contextTimer?.cancel()
        flushPartialLine()
        failPendingControls()
        dropOpenCalls()
        answerReport(nil)
        releaseHeldLines()
        // -1: no exit status was ever seen (never the code of a real exit or signal death).
        let code = exitCode ?? -1
        let stderrText = String(decoding: stderrTail, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if endedWithoutExit {
            continuation.yield(.failure(message: "Claude Code did not exit after being stopped."))
        } else if !stoppedBySignal, !group.wasTerminated, code != 0, !stderrText.isEmpty {
            continuation.yield(.failure(message: stderrText))
        }
        continuation.yield(.ended(exitCode: code))
        continuation.finish()
        raw.finish()
        closeStdin()
        let waiters = endWaiters.values
        endWaiters = [:]
        for waiter in waiters {
            waiter.timer.cancel()
            waiter.continuation.resume(returning: true)
        }
    }

    private func emit(_ events: [EngineEvent]) {
        for event in events { continuation.yield(event) }
    }

    // MARK: - Helpers

    private static func folderKey(_ folder: URL) -> String {
        folder.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// EPIPE means the child is gone, so the session is over; anything else keeps its own text.
    private static func sendError(_ error: any Error) -> ClaudeEngineError {
        if let engineError = error as? ClaudeEngineError { return engineError }
        let nsError = error as NSError
        let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        for candidate in [nsError, underlying].compactMap({ $0 })
        where candidate.domain == NSPOSIXErrorDomain && candidate.code == Int(EPIPE) {
            return .sessionNotRunning
        }
        return .writeFailed(error.localizedDescription)
    }

    /// Blocking reads on a thread of its own keep the chunks of one pipe strictly in order.
    private static func read(_ handle: FileHandle, name: String,
                             chunk: @escaping @Sendable (Data) -> Void, eof: @escaping @Sendable () -> Void) {
        let thread = Thread {
            let descriptor = handle.fileDescriptor
            var bytes = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let count = bytes.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
                if count > 0 {
                    chunk(Data(bytes[0..<count]))
                } else if count < 0, errno == EINTR {
                    continue
                } else {
                    break
                }
            }
            eof()
            // Keeps the handle (and its descriptor) alive until reading is done.
            withExtendedLifetime(handle) {}
        }
        thread.name = "ClaudeLiveSession \(name)"
        thread.start()
    }
}

// See docs/notes/implementation-notes.md#process-group-on-quit
private final class ProcessGroupSignaller: Sendable {
    private struct State {
        var pid: pid_t?
        var exited = false
        var terminated = false
    }
    private let state = Mutex(State())

    func launched(_ pid: pid_t) { state.withLock { $0.pid = pid } }

    var pid: pid_t? { state.withLock { $0.pid } }

    /// Called from the termination handler, after the process has been reaped.
    func exited() { state.withLock { $0.exited = true } }

    /// Whether `terminate()` sent a signal; the exit it causes is not a failure.
    var wasTerminated: Bool { state.withLock { $0.terminated } }

    func terminate() {
        state.withLock { state in
            guard let pid = state.pid, pid > 0, !state.exited else { return }
            state.terminated = true
            // The group when the CLI leads one (always, with `Process`); else the CLI alone.
            if getpgid(pid) == pid {
                kill(-pid, SIGTERM)
            } else {
                kill(pid, SIGTERM)
            }
        }
    }
}

// See docs/notes/implementation-notes.md#stdin-ordering
private final class StdinWriter: Sendable {
    private let handle: FileHandle
    private let queue = DispatchQueue(label: "ClaudeLiveSession.stdin")
    /// Touched only on `queue`; a Mutex so the class is Sendable without `@unchecked`.
    private let closed = Mutex(false)

    init(_ handle: FileHandle) { self.handle = handle }

    func write(_ data: Data, done: @escaping @Sendable (Result<Void, any Error>) -> Void) {
        queue.async { [self] in
            guard !closed.withLock({ $0 }) else {
                done(.failure(ClaudeEngineError.sessionNotRunning))
                return
            }
            done(Result { try handle.write(contentsOf: data) })
        }
    }

    func close() {
        queue.async { [self] in
            let wasClosed = closed.withLock { value in
                defer { value = true }
                return value
            }
            if !wasClosed { try? handle.close() }
        }
    }
}
