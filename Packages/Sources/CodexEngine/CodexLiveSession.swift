import Foundation
import ShuttleCore
import Synchronization

// See docs/notes/implementation-notes.md#codex-sessions
actor CodexLiveSession: LiveSession {
    nonisolated let events: AsyncStream<EngineEvent>

    private let connection: CodexConnection
    /// Where titles are written; nil makes none.
    private let scratch: CodexScratchThread?
    private let drift: DriftRecorder?
    private let cliVersion: String?
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private let threadID: String
    private let folder: URL
    private let hasNoFolder: Bool
    private let instructions: String
    /// Set by `terminateNow()`: the exit it causes is not a failure.
    private nonisolated let wasTerminated = Mutex(false)

    private var mapper: CodexEventMapper
    private var lists: CodexLists
    private var lastCatalog: EngineCatalog?
    private var customModes: [String] = []
    /// Picks the server has not been sent.
    private var pending = CodexPendingSettings()
    /// Picks the server took but has not reported yet.
    private var unreported = CodexPendingSettings()
    /// nil without a folder of the user's.
    private var commandChanges: CodexCommandChanges?
    /// Plans and questions waiting for the user.
    private var openCards: [String: ApprovalRequest] = [:]
    /// Named by the answer that started it, until `turn/started` or `turn/completed` is read.
    private var answeredTurnID: String?
    private var finishedTurnIDs: Set<String> = []
    private var turnEndWaiters: [CheckedContinuation<Void, Never>] = []
    /// What the user wrote with a "no" that ends the turn.
    private var noteForNextTurn: String?
    /// Messages waiting for a turn to end, in order.
    private var held: [UserInput] = []
    /// What the thread was opened with.
    private let threadConfig: JSONValue
    private let toolServerChoices: ToolServerChoices?
    private var isSendingHeld = false
    /// From sending `/compact` or `/review` until its turn ends.
    private var isCommandRunning = false
    /// Sends and card answers that may still start a turn.
    private var startsInFlight = 0
    // See docs/notes/implementation-notes.md#codex-sessions
    private var stopsInFlight: Set<String> = []
    private var completionsDuringStop: [String: CodexIncoming] = [:]
    private let signIns = CodexSignIns()
    private var isReadingSkills = false
    private var skillsChangedAgain = false
    private var pump: Task<Void, Never>?
    private var isClosing = false
    private var hasEnded = false

    // MARK: - Opening

    /// Closes the connection when it throws.
    static func open(_ request: SessionRequest, resume: CodexResume? = nil, copyEndsWith lastTurn: String? = nil,
                     connection: CodexConnection, scratch: CodexScratchThread? = nil, drift: DriftRecorder? = nil) async throws -> CodexLiveSession {
        do {
            let cliVersion = try await connection.initialize(clientName: "shuttle", version: clientVersion)
            let lists = await CodexLists.read(for: request.runFolder, through: connection)
            let method = request.resumeSessionID != nil ? "thread/resume"
                : request.copiedSessionID != nil ? "thread/fork" : "thread/start"
            let mode = try CodexOpeningMode(request, resume, lists)
            let config = CodexServers.config(for: request.toolServers, config: lists.servers)
            var answer = try await connection.request(method, openParams(request, mode, instructions(request, lists),
                                                                         config: config, copyEndsWith: lastTurn))
            guard let threadID = answer["thread"]?["id"]?.stringValue else {
                throw CodexError.rejected(code: 0, message: "the answer names no thread")
            }
            if let expected = mode.expectedSandbox,
               CodexModes.isLooser(CodexSettings(answer).sandboxType, than: expected) {
                throw request.hasNoFolder ? CodexError.notReadOnly : CodexError.looserSandbox
            }
            answer = try await removeDroppedFolders(request, threadID, answer, lists, connection)
            let session = CodexLiveSession(threadID: threadID, request: request, lists: lists,
                                           connection: connection, scratch: scratch, drift: drift,
                                           cliVersion: cliVersion)
            await session.begin(answer, request, modeUnderPlan: mode.underPlan)
            return session
        } catch {
            throw await failure(error, closing: connection)
        }
    }

    private init(threadID: String, request: SessionRequest, lists: CodexLists, connection: CodexConnection,
                 scratch: CodexScratchThread?, drift: DriftRecorder?, cliVersion: String?) {
        (events, continuation) = AsyncStream.makeStream(of: EngineEvent.self)
        self.connection = connection
        self.scratch = scratch
        self.drift = drift
        self.cliVersion = cliVersion
        self.threadID = threadID
        self.folder = request.runFolder
        self.hasNoFolder = request.hasNoFolder
        instructions = Self.instructions(request, lists)
        self.lists = lists
        threadConfig = CodexServers.config(for: request.toolServers, config: lists.servers)
        toolServerChoices = request.toolServers
        mapper = CodexEventMapper(threadID: threadID, hasNoFolder: request.hasNoFolder)
    }

    deinit {
        continuation.finish()
    }

    static var clientVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    // See docs/notes/implementation-notes.md#codex-checklist
    static let threadConfig: JSONValue = ["tools": ["update_plan": ["enabled": true]]]

    /// The user's own come first: what is sent replaces the config's.
    private static func instructions(_ request: SessionRequest, _ lists: CodexLists) -> String {
        AgentInstructions.joined([lists.developerInstructions, request.hasNoFolder ? CodexNoFolder.instruction : nil,
                                  CodexInstructions.everySession])
    }

    private static func openParams(_ request: SessionRequest, _ mode: CodexOpeningMode,
                                   _ instructions: String, config: JSONValue, copyEndsWith lastTurn: String?)
        -> JSONValue {
        var params: [String: JSONValue] = request.resumeSessionID.map {
            ["threadId": .string($0), "excludeTurns": true]
        } ?? ["cwd": .string(request.runFolder.path)]
        // Else the thread comes back in the folder that is gone.
        if let standIn = request.standInFolder { params["cwd"] = .string(standIn.path) }
        if request.resumeSessionID == nil, let copied = request.copiedSessionID {
            params["threadId"] = .string(copied)
            params["lastTurnId"] = lastTurn.map(JSONValue.string)
            params["excludeTurns"] = true
        }
        params["model"] = request.model.map(JSONValue.string)
        params["config"] = config
        if request.fastMode == true { params["serviceTier"] = "priority" }
        // See docs/notes/implementation-notes.md#codex-sessions
        let isCopy = request.resumeSessionID == nil && request.copiedSessionID != nil
        if !isCopy, !request.extraFolders.isEmpty || !request.droppedFolders.isEmpty {
            params["runtimeWorkspaceRoots"] = .array(([request.runFolder] + request.extraFolders).map { .string($0.path) })
        }
        params["developerInstructions"] = .string(instructions)
        return .object(params.merging(mode.fields) { $1 })
    }

    // See docs/notes/implementation-notes.md#codex-sessions
    private static func removeDroppedFolders(_ request: SessionRequest, _ threadID: String, _ answer: JSONValue,
                                             _ lists: CodexLists, _ connection: CodexConnection) async throws
        -> JSONValue {
        guard request.resumeSessionID != nil,
              let removal = CodexPendingSettings(removing: request.droppedFolders, keeping: request.extraFolders,
                                                 from: CodexSettings(answer)),
              var params = removal.wireFields(current: CodexSettings(answer).json, profiles: lists.profiles,
                                              workspaceDefaults: lists.workspaceDefaults, forTurn: false) else {
            return answer
        }
        params["threadId"] = .string(threadID)
        _ = try await connection.request("thread/settings/update", .object(params))
        return removal.applied(to: answer, profiles: lists.profiles, workspaceDefaults: lists.workspaceDefaults)
    }

    static let noSuchMode = CodexError.rejected(code: 0, message: "this session has no such permission mode")

    static func failure(_ error: any Error, closing connection: CodexConnection) async -> any Error {
        await connection.close()
        guard error as? CodexError == .closed else { return error }
        let reading = Task {
            for await item in connection.incoming {
                if case .ended(_, let stderrTail) = item { return stderrTail }
            }
            return ""
        }
        let timer = Task {
            try? await Task.sleep(for: .seconds(5))
            reading.cancel()
        }
        let message = await reading.value
        timer.cancel()
        return message.isEmpty ? error : CodexError.exited(message: message)
    }

    private func begin(_ answer: JSONValue, _ request: SessionRequest, modeUnderPlan: String?) {
        let opened = mapper.threadOpened(answer)
        pending = CodexPendingSettings(request, opened: mapper.settings ?? .null, profiles: lists.profiles,
                                       modeUnderPlan: modeUnderPlan)
        noteCustomMode()
        emitCatalog()
        emit(requestedMode(request) + pending.replacing(in: opened))
        if !hasNoFolder {
            commandChanges = CodexCommandChanges(snapshots: RepositorySnapshots(folder: folder)) { [weak self] itemID, files in
                await self?.emit([.commandChanges(toolCallID: itemID, files: files)])
            }
        }
        // Started only now, so the answer is mapped before anything read around it.
        let incoming = connection.incoming
        pump = Task { [weak self] in
            for await item in incoming {
                guard let self else { return }
                await self.receive(item)
            }
        }
        Task { [weak self] in await self?.readPlanUsage() }
    }

    // See docs/notes/implementation-notes.md#codex-modes
    private func requestedMode(_ request: SessionRequest) -> [EngineEvent] {
        guard let mode = request.permissionMode, let settings = mapper.settings else { return [] }
        let isPlan = mode == CodexModes.plan
        let reported = CodexModes.id(for: settings, ignoringPlan: true)
        guard let named = isPlan ? request.previousPermissionMode : mode, named != reported,
              CodexModes.isInForce(named, reported: reported) else { return [] }
        return (isPlan ? [mode, reported, mode] : [mode]).map(EngineEvent.permissionModeChanged)
    }

    // MARK: - Tool servers

    func toolServers() async throws -> [ToolServer]? {
        let config = lists.servers ?? [:]
        let running = config.filter { toolServerChoices?[$0.key] ?? $0.value.isOn }
        let hasApps = toolServerChoices?[CodexServers.apps] ?? true
        let status = try await CodexServers.status(of: threadID, through: connection).filter { entry in
            guard let name = entry["name"]?.stringValue else { return false }
            return name == CodexServers.apps ? hasApps : config[name] == nil || running[name] != nil
        }
        return CodexServers.list(status: status, config: running, home: Set(running.keys), states: mapper.serverStates)
    }

    func signIn(to server: String, open: @escaping OpenSignInPage) async throws {
        try checkIsRunning()
        if try await toolServers()?.first(where: { $0.id == server })?.state == .ready { return }
        try await signIns.signIn(to: server, thread: threadID, through: connection, open: open)
        // Codex reports the sign-in first and connects the server after it.
        switch try await settledState(of: server, within: .seconds(10)) {
        case .failed(let reason): throw SignInFailed(reason)
        case .needsSignIn: throw SignInFailed(nil)
        default: break
        }
    }

    func reconnect(_ server: String) async {
        guard mapper.serverStates[server] == .needsSignIn else { return }
        _ = try? await connection.request("config/mcpServer/reload", [:])
    }

    // MARK: - Sending

    // See docs/notes/implementation-notes.md#codex-sessions
    func send(_ input: UserInput) async throws {
        try checkIsRunning()
        guard held.isEmpty, !isSendingHeld, canSendNow(input) else {
            held.append(input)
            return emit([.userMessage(id: input.id, delivery: .queued)])
        }
        startsInFlight += 1
        defer { startEnded() }
        try await sendNow(input)
    }

    private func sendNow(_ input: UserInput) async throws {
        if let command = Self.methodCommand(in: input) { return try await run(command) }
        let items = try wireInput(for: input)
        withdrawCards()
        try await deliver(items, messageID: input.id)
    }

    /// A command's method ends the running turn, and a message during the command's own turn could end that one.
    private func canSendNow(_ input: UserInput) -> Bool {
        guard !isCommandRunning else { return false }
        return Self.methodCommand(in: input) == nil || (runningTurnID == nil && startsInFlight == 0)
    }

    private func startEnded() {
        startsInFlight -= 1
        sendHeld()
    }

    private func sendHeld() {
        guard !isSendingHeld, startsInFlight == 0, let next = held.first, canSendNow(next) else { return }
        isSendingHeld = true
        Task { [weak self] in await self?.sendNextHeld() }
    }

    private func sendNextHeld() async {
        while !isClosing, !hasEnded, let next = held.first, canSendNow(next) {
            held.removeFirst()
            // See docs/notes/implementation-notes.md#codex-sessions
            emit([.userMessage(id: next.id, delivery: Self.methodCommand(in: next) == nil ? .completed : .started)])
            do {
                try await sendNow(next)
            } catch {
                report(error)
            }
        }
        isSendingHeld = false
        sendHeld()
    }

    private enum MethodCommand {
        case compact
        case review(instructions: String)
    }

    private static func methodCommand(in input: UserInput) -> MethodCommand? {
        guard input.attachments.isEmpty, let (name, rest) = command(in: input.text) else { return nil }
        switch name {
        case "compact": return .compact
        case "review": return .review(instructions: rest)
        default: return nil
        }
    }

    private func run(_ command: MethodCommand) async throws {
        isCommandRunning = true
        do {
            try await sendPendingSettings()
            switch command {
            case .compact:
                _ = try await connection.request("thread/compact/start", ["threadId": .string(threadID)])
            case .review(let instructions):
                let target: JSONValue = instructions.isEmpty
                    ? ["type": "uncommittedChanges"] : ["type": "custom", "instructions": .string(instructions)]
                note(turnAnswer: try await connection.request("review/start",
                                                              ["threadId": .string(threadID), "target": target]))
            }
        } catch {
            isCommandRunning = false
            releaseTurnEndWaiters()
            throw error
        }
    }

    /// Joins the running turn, else starts one.
    private func deliver(_ input: [JSONValue], messageID: UUID? = nil) async throws {
        try await commandEnd()
        var fields: [String: JSONValue] = ["input": .array(input)]
        fields["clientUserMessageId"] = messageID.map { .string($0.uuidString) }
        guard let turnID = runningTurnID else { return try await startTurn(fields) }
        do {
            _ = try await connection.request("turn/steer", .object(fields.merging([
                "threadId": .string(threadID), "expectedTurnId": .string(turnID),
            ]) { $1 }))
        } catch CodexError.rejected {
            // The turn ended meanwhile, or takes no more input.
            try await startTurn(fields, withSettings: true)
        }
    }

    private func startTurn(_ fields: [String: JSONValue], withSettings: Bool? = nil) async throws {
        var params = fields
        params["threadId"] = .string(threadID)
        var sent = CodexPendingSettings()
        if withSettings ?? (runningTurnID == nil) {
            params.merge(try wireSettings(pending, forTurn: true)) { $1 }
            sent = pending
            pending = CodexPendingSettings()
        }
        do {
            let answer = try await connection.request("turn/start", .object(params))
            unreported.merge(sent)
            note(turnAnswer: answer)
        } catch {
            pending = sent.merged(with: pending)
            throw error
        }
    }

    private func note(turnAnswer: JSONValue) {
        guard let id = turnAnswer["turn"]?["id"]?.stringValue, !finishedTurnIDs.contains(id) else { return }
        answeredTurnID = id
    }

    private var runningTurnID: String? { mapper.openTurnID ?? answeredTurnID }

    private static func command(in text: String) -> (name: String, rest: String)? {
        guard text.hasPrefix("/") else { return nil }
        let name = text.dropFirst().prefix { !$0.isWhitespace }
        guard !name.isEmpty else { return nil }
        let rest = text.dropFirst(1 + name.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return (String(name), rest)
    }

    private func wireInput(for input: UserInput) throws -> [JSONValue] {
        let skills = CodexCatalog.skills(from: lists.skills)
        // The names the message box offers: no skill that a command's name hides.
        let names = CodexCatalog.catalog(models: .array([]), skills: lists.skills).mentionableNames
        let mentions = SkillMentions.find(in: input.text, names: names)
        var text = CodexItems.replacingMarkers(of: mentions, in: input.text, with: "$")
        var seen: Set<String> = []
        var items: [JSONValue] = mentions.filter { seen.insert($0.name).inserted }.compactMap { mention in
            skills.first { $0.name == mention.name }.map {
                ["type": "skill", "name": .string($0.name), "path": .string($0.path)]
            }
        }
        for attachment in input.attachments {
            guard let path = attachment.fileURL?.path else {
                throw CodexError.rejected(code: 0, message: "\(attachment.name) has no file")
            }
            if attachment.kind == .image {
                items.append(["type": "localImage", "path": .string(path)])
            } else {
                text += (text.isEmpty ? "" : "\n") + path
            }
        }
        return (text.isEmpty ? [] : [["type": "text", "text": .string(text)]]) + items
    }

    // MARK: - Controls

    func perform(_ control: SessionControl) async throws {
        try checkIsRunning()
        if hasNoFolder {
            try CodexNoFolder.check(control)
            if case .setExtraFolders = control { return }
        }
        switch control {
        case .interrupt: try await interrupt()
        case .sendNow, .setName: break
        case .stopTask(let id): try await stopTask(id)
        case .setModel(let model): try await change { $0.model = model }
        case .setEffort(let effort): try await change { $0.effort = effort }
        case .setPermissionMode(let mode): try await change { $0.pick(mode) }
        case .setFastMode(let on): try await change { $0.isFast = on }
        case .setExtraFolders(let folders): try await change { $0.extraFolders = folders }
        }
    }

    // See docs/notes/implementation-notes.md#codex-sessions
    private func interrupt() async throws {
        mapper.noteInterrupted()
        var failure: (any Error)?
        do {
            if let turnID = runningTurnID { try await interrupt(turnID, of: threadID) }
        } catch {
            failure = error
        }
        do {
            try await interruptChildren()
        } catch {
            failure = failure ?? error
        }
        if let failure { throw failure }
    }

    private func interruptChildren() async throws {
        var failure: (any Error)?
        for (child, turnID) in mapper.openChildTurns {
            do {
                try await interrupt(turnID, of: child)
            } catch {
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
    }

    private func interrupt(_ turnID: String, of thread: String) async throws {
        do {
            _ = try await connection.request("turn/interrupt",
                                             ["threadId": .string(thread), "turnId": .string(turnID)])
        } catch CodexError.rejected(let code, let message) {
            let hasEnded = thread == threadID
                ? finishedTurnIDs.contains(turnID) : mapper.openChildTurns[thread] != turnID
            guard hasEnded || message.contains("no active turn") else {
                throw CodexError.rejected(code: code, message: message)
            }
        }
    }

    private func stopTask(_ id: String) async throws {
        guard let processID = mapper.processID(ofItem: id) else {
            throw CodexError.rejected(code: 0, message: "this task can't be stopped on its own")
        }
        guard stopsInFlight.insert(id).inserted else { return }
        defer {
            stopsInFlight.remove(id)
            if let completion = completionsDuringStop.removeValue(forKey: id) { receive(completion) }
        }
        let answer = try await connection.request("thread/backgroundTerminals/terminate",
                                                  ["threadId": .string(threadID), "processId": .string(processID)])
        if answer["terminated"]?.boolValue == true { mapper.noteStopped(itemID: id) }
    }

    private func change(_ edit: (inout CodexPendingSettings) -> Void) async throws {
        var changed = pending
        edit(&changed)
        _ = try wireSettings(changed, forTurn: false)
        let before = pending
        pending = changed
        if runningTurnID == nil {
            do {
                try await sendPendingSettings()
            } catch {
                pending = before
                throw error
            }
        }
        emit(pending.events)
    }

    private func sendPendingSettings() async throws {
        guard runningTurnID == nil else { return }
        var params = try wireSettings(pending, forTurn: false)
        guard !params.isEmpty else { return }
        params["threadId"] = .string(threadID)
        let sent = pending
        pending = CodexPendingSettings()
        do {
            _ = try await connection.request("thread/settings/update", .object(params))
            unreported.merge(sent)
        } catch {
            pending = sent.merged(with: pending)
            throw error
        }
    }

    private func wireSettings(_ settings: CodexPendingSettings, forTurn: Bool) throws -> [String: JSONValue] {
        let current = unreported.applied(to: mapper.settings ?? .null, profiles: lists.profiles,
                                         workspaceDefaults: lists.workspaceDefaults)
        guard let fields = settings.wireFields(current: current, profiles: lists.profiles,
                                               workspaceDefaults: lists.workspaceDefaults, forTurn: forTurn) else {
            throw Self.noSuchMode
        }
        return fields
    }

    // MARK: - Approvals

    // See docs/notes/implementation-notes.md#codex-approvals-and-questions
    func respond(to requestID: String, with decision: ApprovalDecision) async throws {
        try checkIsRunning()
        guard let request = mapper.pendingRequest(requestID) else { throw ApprovalNotPending() }
        var decision = mapper.isFromSubagent(requestID) ? Self.forSubagent(decision) : decision
        if hasNoFolder, decision == .allowForSession { decision = .allow }
        if case .deny = decision { mapper.noteDeclined(requestID: requestID, by: .user) }
        // Before the reply is written, or a fast `serverRequest/resolved` would withdraw an answered card.
        mapper.noteAnswered(requestID: requestID)
        let card = openCards.removeValue(forKey: requestID)
        switch request {
        case .command(let rpcID), .fileChange(let rpcID):
            try await answer(rpcID, ["decision": .string(Self.wireDecision(decision))], decision)
            // `cancel` has ended the session's own turn.
            if case .deny(_, interrupt: true) = decision { try await interruptChildren() }
        case .permissions(let rpcID, let requested):
            try await answer(rpcID, Self.grant(requested, decision), decision)
            if case .deny(_, interrupt: true) = decision { try await interrupt() }
        case .elicitation(let rpcID, let elicitation) where elicitation.isForm:
            try await connection.respond(to: rpcID, result: elicitation.answer(decision))
        case .elicitation(let rpcID, let elicitation):
            try await answer(rpcID, elicitation.answer(decision), decision)
            if case .deny(_, interrupt: true) = decision { try await interrupt() }
        case .userInput(let rpcID, let input):
            try await connection.respond(to: rpcID, result: input.answer(decision))
            if case .deny(_, interrupt: true) = decision, input.isBlocking { try await interrupt() }
        case .blocked(let review):
            try await allow(review)
        case .plan, .questions:
            startsInFlight += 1
            defer { startEnded() }
            do {
                if case .plan(let text) = request { try await answerPlan(text, decision, card: card) }
                if case .questions(let questions) = request {
                    try await answerQuestions(questions, requestID: requestID, decision)
                }
            } catch let error as CodexError {
                if case .rejected = error, let card {
                    mapper.restore(request, requestID: requestID)
                    emit([.approvalRequested(card)])
                }
                throw error
            }
        }
    }

    // See docs/notes/implementation-notes.md#codex-auto-review
    private func allow(_ review: CodexReview) async throws {
        let id = CodexEventMapper.noticeID(of: review)
        func notice(canAllow: Bool, _ text: String) -> [EngineEvent] {
            [.notice(id: id, kind: .reviewBlocked(canAllow: canAllow), text: text)]
        }
        emit(notice(canAllow: false, "You allowed “\(review.action)” once, after Codex’s Auto-review blocked it."))
        startsInFlight += 1
        defer { startEnded() }
        do {
            _ = try await connection.request("thread/approveGuardianDeniedAction",
                                             ["threadId": .string(threadID), "event": review.event])
        } catch {
            mapper.restore(.blocked(review), requestID: id)
            emit(notice(canAllow: true, review.text(requester: nil)))
            throw error
        }
        try await deliver([["type": "text", "text": .string(Self.retryBlocked)]])
    }

    static let retryBlocked = "I allowed the action that Auto-review blocked. Try it once more, exactly as it was."

    private func answerQuestions(_ questions: [AgentQuestion], requestID: String, _ decision: ApprovalDecision)
        async throws {
        guard case .answer(let answers) = decision else { return emit([.approvalWithdrawn(id: requestID)]) }
        let lines = questions.compactMap { question in
            answers[question.question].map { "\(question.question): \($0.joined(separator: ", "))" }
        }
        try await commandEnd()
        try await startTurn(["input": [], "toolOutput": [
            "name": "request_user_input_async", "output": .string(lines.joined(separator: "\n")),
        ]])
    }

    private func answer(_ rpcID: JSONValue, _ result: JSONValue, _ decision: ApprovalDecision) async throws {
        guard case .deny(let message?, let interrupt) = decision, !message.isEmpty else {
            return try await connection.respond(to: rpcID, result: result)
        }
        guard interrupt else {
            try await connection.respond(to: rpcID, result: result)
            startsInFlight += 1
            defer { startEnded() }
            return try await deliver([["type": "text", "text": .string(message)]])
        }
        noteForNextTurn = message
        do {
            try await connection.respond(to: rpcID, result: result)
        } catch {
            noteForNextTurn = nil
            throw error
        }
        sendNoteWhenIdle()
    }

    /// A stop would leave the session's turn waiting for the subagent, and a note would go to the wrong agent.
    private static func forSubagent(_ decision: ApprovalDecision) -> ApprovalDecision {
        if case .deny = decision { .deny(message: nil, interrupt: false) } else { decision }
    }

    private static func wireDecision(_ decision: ApprovalDecision) -> String {
        switch decision {
        case .allow, .allowAndSetMode: "accept"
        case .allowForSession: "acceptForSession"
        case .deny(_, interrupt: true): "cancel"
        case .deny, .answer: "decline"
        }
    }

    private static func grant(_ requested: JSONValue, _ decision: ApprovalDecision) -> JSONValue {
        switch decision {
        case .allow, .allowAndSetMode: ["permissions": requested, "scope": "turn"]
        case .allowForSession: ["permissions": requested, "scope": "session"]
        case .deny, .answer: ["permissions": [:], "scope": "turn"]
        }
    }

    private func answerPlan(_ text: String, _ decision: ApprovalDecision, card: ApprovalRequest?) async throws {
        let cardMode: String
        let modeUnderPlan = CodexModes.id(for: mapper.settings ?? .null, ignoringPlan: true)
        switch decision {
        case .allowAndSetMode(let id):
            // The card offers the mode under Plan of its time.
            cardMode = card?.offers(mode: id) == true ? modeUnderPlan : id
        case .allow, .allowForSession:
            cardMode = modeUnderPlan
        case .deny(let message?, _) where !message.isEmpty:
            return try await deliver([["type": "text", "text": .string(message)]])
        case .deny, .answer:
            return
        }
        // The plan's own turn is still in Plan mode.
        await turnEnd()
        try checkIsRunning()
        var approved = pending
        approved.pick(implementationMode(cardMode: cardMode))
        _ = try wireSettings(approved, forTurn: true)
        let prepared = try await connection.request("thread/prepareApprovedPlan",
                                                    ["threadId": .string(threadID), "markdown": .string(text)])
        let before = pending
        // Read again: the user may have picked a mode while the prompt was prepared.
        pending.pick(implementationMode(cardMode: cardMode))
        do {
            try await startTurn(["input": [["type": "text", "text": prepared["prompt"] ?? "Implement the plan."]]],
                                withSettings: true)
        } catch {
            pending.takeMode(from: before)
            throw error
        }
    }

    // See docs/notes/implementation-notes.md#codex-approvals-and-questions
    private func implementationMode(cardMode: String) -> String {
        guard !hasNoFolder else { return CodexModes.readOnly }
        for picks in [pending, unreported] {
            if let picked = picks.mode, picked != CodexModes.plan { return picked }
            if let under = picks.modeUnderPlan { return under }
        }
        guard pending.mode == nil, unreported.mode == nil else { return cardMode }
        guard let settings = mapper.settings, let collaboration = CodexSettings(settings).collaborationMode,
              collaboration != CodexModes.plan else { return cardMode }
        return CodexModes.id(for: settings)
    }

    /// A normal message answers whatever plan or questions are still open.
    private func withdrawCards() {
        for id in openCards.keys.sorted() {
            mapper.noteAnswered(requestID: id)
            emit([.approvalWithdrawn(id: id)])
        }
        openCards = [:]
    }

    private func turnEnd() async {
        guard runningTurnID != nil || isCommandRunning, !hasEnded else { return }
        await withCheckedContinuation { turnEndWaiters.append($0) }
    }

    private func commandEnd() async throws {
        guard isCommandRunning else { return }
        await turnEnd()
        try checkIsRunning()
    }

    // See docs/notes/implementation-notes.md#forking-and-going-back
    func goBack(before messageID: UUID, past later: [UUID]) async throws -> WentBack {
        try checkIsRunning()
        // Codex would cut the reply off.
        guard runningTurnID == nil, startsInFlight == 0, held.isEmpty else {
            return WentBack(reached: nil, problem: "Codex is still working on a reply.")
        }
        let turns = try await connection.pages("thread/turns/list", [
            "threadId": .string(threadID), "itemsView": "full", "sortDirection": "asc",
        ]).flatMap(CodexModes.listEntries)
        let turn = try CodexTurns.beginning(with: messageID, in: turns)
        _ = try await connection.request("thread/revert",
                                         ["threadId": .string(threadID), "beforeTurnId": .string(turn)])
        mapper.wentBack()
        return WentBack(reached: messageID)
    }

    // MARK: - Titles

    // See docs/notes/implementation-notes.md#codex-engine
    func makeTitle(for message: String) async throws -> String? {
        try checkIsRunning()
        let catalog = lists.catalog()
        let models = (catalog?.current ?? []) + (catalog?.more ?? [])
        guard let title = try await scratch?.title(for: message, models: models) else { return nil }
        try checkIsRunning()
        _ = try await connection.request("thread/name/set", ["threadId": .string(threadID), "name": .string(title)])
        return title
    }

    // MARK: - Side questions

    // See docs/notes/implementation-notes.md#side-chat
    func askSideQuestion(_ question: String, after earlier: [SideExchange]) async throws -> String {
        try checkIsRunning()
        guard let scratch else { throw CodexError.closed }
        let settings = mapper.settings.map { CodexSettings($0) }
        let picks = unreported.merged(with: pending)
        let tier = picks.isFast.map { JSONValue.string($0 ? "priority" : "default") } ?? settings?.serviceTier
        let side = await CodexSideQuestion(threadID: threadID, folder: folder, instructions: instructions,
                                     config: configNow(), model: picks.model ?? settings?.model,
                                     effort: picks.effort ?? settings?.effort, serviceTier: tier)
        return try await scratch.answer(question, after: earlier, about: side)
    }

    /// The thread's own, which its prompt cache depends on, but for a server that has left the user's config since.
    private func configNow() async -> JSONValue {
        guard threadConfig != Self.threadConfig,
              let config = try? await connection.request("config/read", ["cwd": .string(folder.path)]) else {
            return threadConfig
        }
        return CodexServers.config(for: toolServerChoices, config: CodexServers.configured(in: config))
    }

    // MARK: - The end

    func close() async {
        isClosing = true
        await connection.close()
        let pump = pump
        let timer = Task {
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { pump?.cancel() }
        }
        await pump?.value
        timer.cancel()
        // -1: no exit was seen.
        finish([.failure(message: "Codex did not exit after being stopped."), .ended(exitCode: -1)])
    }

    nonisolated func terminateNow() {
        wasTerminated.withLock { $0 = true }
        connection.terminateNow()
    }

    private func finish(_ last: [EngineEvent]) {
        guard !hasEnded else { return }
        hasEnded = true
        held = []
        commandChanges = nil
        signIns.ended(ObjectIdentifier(connection))
        emit(last)
        continuation.finish()
        releaseTurnEndWaiters()
    }

    private func checkIsRunning() throws {
        guard !isClosing, !hasEnded else { throw CodexError.closed }
    }

    // MARK: - The pump

    private func receive(_ item: CodexIncoming) {
        if let drift {
            for finding in CodexWireDrift.findings(in: item) {
                drift.note(engine: .codex, name: finding.name, reason: finding.reason, cliVersion: cliVersion)
            }
        }
        switch item {
        case .notification("item/completed", let params) where stopsInFlight.contains(Self.itemID(params)):
            completionsDuringStop[Self.itemID(params)] = item
        case .notification(let method, let params):
            let isMine = params["threadId"]?.stringValue == threadID
            if isMine { commandChanges?.note(method, params) }
            if isMine, method == "thread/settings/updated" { unreported = CodexPendingSettings() }
            emit(pending.replacing(in: mapper.map(item)))
            if isMine, method == "thread/settings/updated", noteCustomMode() { emitCatalog() }
            if isMine, method == "turn/completed" { turnCompleted(params["turn"]?["id"]?.stringValue) }
            if method == "skills/changed" { refreshSkills() }
            if method == "mcpServer/oauthLogin/completed" { signIns.note(params, from: ObjectIdentifier(connection)) }
        case .serverRequest(let id, let method, let params):
            emit(mapper.map(item))
            let key = CodexEventMapper.requestKey(id)
            let connection = connection
            guard mapper.pendingRequest(key) == nil else { return }
            if CodexWireDrift.handledRequests.contains(method) {
                let mode = params["mode"]?.stringValue.map { " " + $0 } ?? ""
                drift?.note(engine: .codex, name: "request:\(method)\(mode)", reason: .refused, cliVersion: cliVersion)
            }
            Task {
                try? await connection.respondError(to: id, code: -32601, message: "Shuttle does not handle \(method).")
            }
        case .ended:
            let expected = isClosing || wasTerminated.withLock { $0 }
            finish(mapper.map(item).filter { event in
                if case .failure = event { !expected } else { true }
            })
            // The stream's end does not stop a process that only closed its output.
            let connection = connection
            Task { await connection.close() }
        }
    }

    private static func itemID(_ params: JSONValue) -> String {
        params["item"]?["id"]?.stringValue ?? ""
    }

    private func turnCompleted(_ id: String?) {
        guard let id else { return }
        finishedTurnIDs.insert(id)
        if answeredTurnID == id { answeredTurnID = nil }
        guard runningTurnID == nil else { return }
        isCommandRunning = false
        releaseTurnEndWaiters()
        sendNoteWhenIdle()
        sendHeld()
    }

    private func releaseTurnEndWaiters() {
        let waiters = turnEndWaiters
        turnEndWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    private func sendNoteWhenIdle() {
        guard runningTurnID == nil, let note = noteForNextTurn else { return }
        noteForNextTurn = nil
        startsInFlight += 1
        Task { [weak self] in await self?.sendNote(note) }
    }

    private func sendNote(_ text: String) async {
        defer { startEnded() }
        do {
            try await deliver([["type": "text", "text": .string(text)]])
        } catch {
            report(error)
        }
    }

    /// For a send no caller waits on.
    private func report(_ error: any Error) {
        guard !isClosing, !hasEnded else { return }
        emit([.failure(message: error.localizedDescription)])
    }

    private func emit(_ events: [EngineEvent]) {
        for event in events {
            if case .approvalRequested(let request) = event, !mapper.isAwaitedByServer(request.id) {
                switch request.kind {
                case .plan, .questions, .subSession: openCards[request.id] = request
                case .tool: break
                }
            }
            continuation.yield(event)
        }
    }

    // MARK: - Catalog and plan usage

    /// True when the thread's mode is a custom one the menu does not have yet.
    @discardableResult
    private func noteCustomMode() -> Bool {
        guard let settings = mapper.settings, settings["sandboxPolicy"] != nil else { return false }
        let mode = CodexModes.id(for: settings, ignoringPlan: true)
        guard CodexModes.isReportedOnly(mode), !customModes.contains(mode) else { return false }
        customModes.append(mode)
        return true
    }

    private func emitCatalog() {
        guard let catalog = lists.catalog(customModes: customModes), catalog != lastCatalog else { return }
        lastCatalog = catalog
        emit([.catalog(catalog)])
    }

    private func refreshSkills() {
        guard !isReadingSkills else {
            skillsChangedAgain = true
            return
        }
        isReadingSkills = true
        Task { [weak self] in await self?.readSkills() }
    }

    private func readSkills() async {
        repeat {
            skillsChangedAgain = false
            if let skills = await CodexLists.skills(for: folder, through: connection), !hasEnded {
                lists.skills = skills
                emitCatalog()
            }
        } while skillsChangedAgain && !hasEnded
        isReadingSkills = false
    }

    private func readPlanUsage() async {
        guard let reply = try? await connection.request("account/rateLimits/read", [:]), !hasEnded,
              let usage = CodexUsage.planUsage(from: reply) else { return }
        emit([.planUsage(usage)])
    }
}

// MARK: - The mode at open

/// What `thread/start` or `thread/resume` carries of the mode. See docs/notes/implementation-notes.md#codex-resume-mode
private struct CodexOpeningMode {
    var fields: [String: JSONValue] = [:]
    /// The mode a requested Plan runs in, when it was sent; nil leaves the thread's own.
    var underPlan: String?
    /// The loosest sandbox the thread may come back with.
    var expectedSandbox: String?

    init(_ request: SessionRequest, _ resume: CodexResume?, _ lists: CodexLists) throws {
        let isPlan = request.permissionMode == CodexModes.plan
        let named = isPlan ? request.previousPermissionMode : request.permissionMode
        if let named, named != CodexModes.plan {
            if let fields = CodexModes.openFields(for: named, profiles: lists.profiles) {
                self.fields = fields
                // See docs/notes/implementation-notes.md#codex-modes
                if request.resumeSessionID != nil || request.copiedSessionID != nil,
                   fields["approvalsReviewer"] == nil, fields["approvalPolicy"] != "never" {
                    self.fields["approvalsReviewer"] = "user"
                }
                underPlan = isPlan ? named : nil
                if request.hasNoFolder {
                    expectedSandbox = CodexModes.sandboxType(ofMode: CodexModes.readOnly, beneath: nil)
                }
                return
            }
            guard isPlan else { throw CodexLiveSession.noSuchMode }
        }
        if isPlan, resume?.last == nil,
           CodexModes.isLooser((resume?.config ?? lists.config)?.sandboxType, than: "workspaceWrite") {
            fields = CodexModes.openFields(for: CodexModes.workspace, profiles: nil) ?? [:]
            underPlan = CodexModes.workspace
            return
        }
        let sandbox = resume?.sandboxToRestore.flatMap(CodexModes.sandboxName(ofType:))
        fields["sandbox"] = sandbox.map(JSONValue.string)
        expectedSandbox = resume?.expectedSandbox
    }
}

// MARK: - Lists

/// What a connection offers in a folder; nil for a list the server did not give.
struct CodexLists: Sendable {
    var models: [JSONValue]?
    var skills: JSONValue?
    var profiles: JSONValue?
    var collaborationModes: JSONValue?
    /// The config's `sandbox_workspace_write` values that Workspace starts from.
    var workspaceDefaults: JSONValue?
    /// The mode the config decides.
    var config: CodexSettings?
    /// The config's `developer_instructions`.
    var developerInstructions: String?
    /// The config's tool servers and whether it has them on.
    var servers: [String: CodexServers.Configured]?

    static func read(for folder: URL, through connection: CodexConnection) async -> CodexLists {
        async let models = try? connection.pages("model/list", [:])
        async let skills = skills(for: folder, through: connection)
        async let profiles = try? connection.request("permissionProfile/list", ["cwd": .string(folder.path)])
        async let modes = try? connection.request("collaborationMode/list", [:])
        async let config = try? connection.request("config/read", ["cwd": .string(folder.path)])
        return await CodexLists(models: models, skills: skills, profiles: profiles, collaborationModes: modes,
                                workspaceDefaults: workspaceDefaults(in: config),
                                config: config?["config"].map(CodexSettings.init(config:)),
                                developerInstructions: config?["config"]?["developer_instructions"]?.stringValue,
                                servers: CodexServers.configured(in: config))
    }

    static func skills(for folder: URL, through connection: CodexConnection) async -> JSONValue? {
        try? await connection.request("skills/list", ["cwds": [.string(folder.path)]])
    }

    /// Only the two keys a mode change needs; the reply holds the user's whole config.
    private static func workspaceDefaults(in reply: JSONValue?) -> JSONValue? {
        guard let table = reply?["config"]?["sandbox_workspace_write"]?.objectValue else { return nil }
        return .object(table.filter { ["network_access", "writable_roots"].contains($0.key) })
    }

    /// nil without models: an empty catalog would replace the saved one.
    func catalog(customModes: [String] = []) -> EngineCatalog? {
        guard let models else { return nil }
        let catalog = CodexCatalog.catalog(models: .array(models), skills: skills, profiles: profiles,
                                           collaborationModes: collaborationModes,
                                           workspaceDefaults: workspaceDefaults)
        return EngineCatalog(current: catalog.current, more: catalog.more, commands: catalog.commands,
                             permissionModes: catalog.permissionModes + customModes.compactMap(CodexModes.option(for:)))
    }
}

extension CodexConnection {
    /// Every page of a list, following `nextCursor`.
    func pages(_ method: String, _ params: [String: JSONValue]) async throws -> [JSONValue] {
        var pages: [JSONValue] = []
        var params = params
        var seen: Set<String> = []
        while true {
            let page = try await request(method, .object(params))
            pages.append(page)
            guard let cursor = page["nextCursor"]?.stringValue, seen.insert(cursor).inserted else { return pages }
            params["cursor"] = .string(cursor)
        }
    }
}

// MARK: - Pending settings

/// The user's picks on their way to the server; nil fields were not picked.
struct CodexPendingSettings: Equatable {
    var model: String?
    var effort: String?
    private(set) var mode: String?
    /// Picked before Plan, or in force before it, and not sent either; Plan itself leaves the sandbox alone.
    private(set) var modeUnderPlan: String?
    var isFast: Bool?
    var extraFolders: [URL]?
    /// Taken out of the sandbox policy even when they are none of the thread's folders.
    private var droppedFolders: [String] = []

    init() {}

    /// What the opened thread does not have yet of the request.
    init(_ request: SessionRequest, opened: JSONValue, profiles: JSONValue?, modeUnderPlan: String?) {
        let settings = CodexSettings(opened)
        if let effort = request.effort, effort != settings.effort { self.effort = effort }
        if request.fastMode == false, settings.isFast { isFast = false }
        if let mode = request.permissionMode,
           !CodexModes.isInForce(mode, reported: CodexModes.id(for: settings)),
           CodexModes.overrides(for: mode, current: opened, profiles: profiles) != nil {
            self.mode = mode
        }
        if let modeUnderPlan,
           !CodexModes.isInForce(modeUnderPlan, reported: CodexModes.id(for: settings, ignoringPlan: true)),
           CodexModes.overrides(for: modeUnderPlan, current: opened, profiles: profiles) != nil {
            self.mode = CodexModes.plan
            self.modeUnderPlan = modeUnderPlan
        }
        // See docs/notes/implementation-notes.md#codex-app-access
        if settings.policyName == "never", CodexModes.id(for: settings, ignoringPlan: true) == CodexModes.fullAccess {
            switch mode ?? CodexModes.id(for: settings) {
            case CodexModes.fullAccess: mode = CodexModes.fullAccess
            case CodexModes.plan where self.modeUnderPlan == nil:
                mode = CodexModes.plan
                self.modeUnderPlan = CodexModes.fullAccess
            default: break
            }
        }
        let roots = Set((settings.runtimeWorkspaceRoots ?? []).map(CodexModes.resolved))
        if !request.extraFolders.allSatisfy({ roots.contains(CodexModes.resolved($0.path)) }) {
            extraFolders = request.extraFolders
        }
    }

    /// nil when the thread has none of the `dropped` folders, neither as a folder nor in its sandbox policy.
    init?(removing dropped: [URL], keeping requested: [URL], from settings: CodexSettings) {
        let wanted = Set(requested.map { CodexModes.resolved($0.path) })
        let gone = Set(dropped.map { CodexModes.resolved($0.path) }).subtracting(wanted)
        let writable = settings.sandboxPolicy?["writableRoots"]?.arrayValue?.compactMap(\.stringValue) ?? []
        guard (settings.extraRoots + writable).contains(where: { gone.contains(CodexModes.resolved($0)) }) else {
            return nil
        }
        let kept = settings.extraRoots.filter { !gone.contains(CodexModes.resolved($0)) }
        let known = Set(kept.map(CodexModes.resolved))
        extraFolders = kept.map { URL(fileURLWithPath: $0) }
            + requested.filter { !known.contains(CodexModes.resolved($0.path)) }
        droppedFolders = dropped.map(\.path)
    }

    mutating func pick(_ mode: String) {
        if mode != CodexModes.plan {
            modeUnderPlan = nil
        } else if self.mode != CodexModes.plan {
            modeUnderPlan = self.mode
        }
        self.mode = mode
    }

    mutating func takeMode(from other: CodexPendingSettings) {
        (mode, modeUnderPlan) = (other.mode, other.modeUnderPlan)
    }

    /// `newer` wins.
    func merged(with newer: CodexPendingSettings) -> CodexPendingSettings {
        var result = self
        result.merge(newer)
        return result
    }

    mutating func merge(_ newer: CodexPendingSettings) {
        model = newer.model ?? model
        effort = newer.effort ?? effort
        if let mode = newer.mode {
            pick(mode)
            modeUnderPlan = newer.modeUnderPlan ?? modeUnderPlan
        }
        isFast = newer.isFast ?? isFast
        extraFolders = newer.extraFolders ?? extraFolders
    }

    /// nil for a mode Codex does not have. `forTurn`: `turn/start` spells the folders differently.
    func wireFields(current: JSONValue, profiles: JSONValue?, workspaceDefaults: JSONValue?, forTurn: Bool)
        -> [String: JSONValue]? {
        let current = appliedWithoutMode(to: current)
        guard var fields = modeOverrides(current, profiles, workspaceDefaults) else { return nil }
        fields["model"] = model.map(JSONValue.string)
        fields["effort"] = effort.map(JSONValue.string)
        if let isFast { fields["serviceTier"] = isFast ? "priority" : .null }
        if extraFolders != nil {
            let settings = CodexSettings(current)
            let key = forTurn ? "runtimeWorkspaceRoots" : "environments"
            fields[key] = current[key]
            // See docs/notes/implementation-notes.md#codex-sessions
            if fields["sandboxPolicy"] == nil, fields["permissions"] == nil, settings.activeProfile == nil,
               settings.sandboxType == "workspaceWrite" {
                fields["sandboxPolicy"] = settings.sandboxPolicy
            }
        }
        return fields
    }

    /// `settings` as they will be, for building the next change on top of them.
    func applied(to settings: JSONValue, profiles: JSONValue?, workspaceDefaults: JSONValue?) -> JSONValue {
        let base = appliedWithoutMode(to: settings)
        guard case .object(var fields) = base,
              var overrides = modeOverrides(base, profiles, workspaceDefaults) else { return base }
        if let profile = overrides.removeValue(forKey: "permissions") {
            // What the profile allows is known only once it is reported.
            fields["activePermissionProfile"] = ["id": profile]
            fields["sandboxPolicy"] = nil
        } else if overrides["sandboxPolicy"] != nil {
            fields["activePermissionProfile"] = nil
        }
        return .object(fields.merging(overrides) { $1 })
    }

    /// Empty when no mode was picked, nil for one Codex does not have.
    private func modeOverrides(_ current: JSONValue, _ profiles: JSONValue?, _ workspaceDefaults: JSONValue?)
        -> [String: JSONValue]? {
        guard let mode else { return [:] }
        func overrides(for id: String) -> [String: JSONValue]? {
            CodexModes.overrides(for: id, current: current, profiles: profiles,
                                 configDefaults: workspaceDefaults)?.objectValue
        }
        guard let own = overrides(for: mode) else { return nil }
        guard let modeUnderPlan else { return own }
        return overrides(for: modeUnderPlan)?.merging(own) { $1 }
    }

    private func appliedWithoutMode(to settings: JSONValue) -> JSONValue {
        var fields = settings.objectValue ?? [:]
        if let model { fields["model"] = .string(model) }
        if let effort { fields["effort"] = .string(effort) }
        if let extraFolders {
            let paths = extraFolders.map(\.path)
            let before = CodexSettings(settings)
            let roots = JSONValue.array([fields["cwd"]].compactMap { $0 } + paths.map(JSONValue.string))
            fields["runtimeWorkspaceRoots"] = roots
            fields["environments"] = Self.environments(before, roots: roots)
            fields["sandboxPolicy"] = CodexModes.replacingFolders(before.extraRoots + droppedFolders,
                                                                  with: paths, in: before.sandboxPolicy)
        }
        return .object(fields)
    }

    /// The first environment is the thread's own folder; any other goes back as it was reported.
    private static func environments(_ settings: CodexSettings, roots: JSONValue) -> JSONValue {
        var environments = settings.environments ?? []
        var own = environments.first?.objectValue ?? ["environmentId": "local"]
        own["cwd"] = own["cwd"] ?? settings.cwd.map(JSONValue.string)
        own["runtimeWorkspaceRoots"] = roots
        environments.replaceSubrange(0..<min(1, environments.count), with: [.object(own)])
        return .array(environments)
    }

    var events: [EngineEvent] {
        var events: [EngineEvent] = []
        if let model { events.append(.modelChanged(model)) }
        if let effort { events.append(.effortChanged(effort)) }
        if let isFast { events.append(.fastModeChanged(isOn: isFast, unavailableReason: nil)) }
        if let mode { events.append(.permissionModeChanged(mode)) }
        if let extraFolders { events.append(.extraFoldersChanged(extraFolders)) }
        return events
    }

    /// The server's report with the picks the next turn brings, so a picked value never flips back.
    func replacing(in reported: [EngineEvent]) -> [EngineEvent] {
        reported.map { event in
            switch event {
            case .modelChanged: model.map(EngineEvent.modelChanged) ?? event
            case .effortChanged: effort.map(EngineEvent.effortChanged) ?? event
            case .permissionModeChanged: mode.map(EngineEvent.permissionModeChanged) ?? event
            case .extraFoldersChanged: extraFolders.map(EngineEvent.extraFoldersChanged) ?? event
            case .fastModeChanged:
                isFast.map { .fastModeChanged(isOn: $0, unavailableReason: nil) } ?? event
            default: event
            }
        }
    }
}

extension ApprovalRequest {
    fileprivate func offers(mode id: String) -> Bool {
        guard case .plan(_, let approvals) = kind else { return false }
        return approvals.contains { $0.modeID == id }
    }
}
