import Foundation
import Observation

public enum ThreadItem: Sendable, Equatable, Identifiable {
    case user(UserMessage)
    case assistant(id: String, text: String)
    case thinking(id: String, text: String, durationMs: Int?)
    case tool(call: ToolCall, result: ToolResult?)
    case notice(id: String, kind: NoticeKind, text: String)
    case commandOutput(id: String, text: String)
    case session(SessionLine)

    public var id: String {
        switch self {
        case .user(let message): message.id.uuidString
        case .assistant(let id, _): "assistant-" + id
        case .thinking(let id, _, _): "thinking-" + id
        case .tool(let call, _): "tool-" + call.id
        case .notice(let id, _, _): "notice-" + id
        case .commandOutput(let id, _): "command-" + id
        case .session(let line): "session-" + line.id
        }
    }
}

extension ThreadItem {
    /// A message to the agent, from the user or another session.
    public var isIncoming: Bool {
        switch self {
        case .user: true
        case .session(let line): line.isIncoming
        case .assistant, .thinking, .tool, .notice, .commandOutput: false
        }
    }
}

public struct TaskItem: Sendable, Equatable, Identifiable, Codable {
    public let id: String
    public var kind: TaskKind
    public var toolCallID: String?
    public var description: String
    public var status: TaskStatus
    public var startedAt: Date?
    public var endedAt: Date?
    public var outputFile: String?
    public var summary: String?
    public var isBackground: Bool
    public var activity: String?
    public var output: TaskOutput?
    public var canStop: Bool
    /// The model a subagent runs, by the id its agent reports.
    public var model: String?

    public init(id: String, kind: TaskKind, description: String, status: TaskStatus, toolCallID: String? = nil,
                startedAt: Date? = nil, endedAt: Date? = nil, outputFile: String? = nil, summary: String? = nil,
                isBackground: Bool = true, activity: String? = nil, output: TaskOutput? = nil,
                canStop: Bool = true, model: String? = nil) {
        self.id = id
        self.kind = kind
        self.toolCallID = toolCallID
        self.description = description
        self.status = status
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.outputFile = outputFile
        self.summary = summary
        self.isBackground = isBackground
        self.activity = activity
        self.output = output
        self.canStop = canStop
        self.model = model
    }

    // See docs/notes/implementation-notes.md#task-rows
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        kind = (try? container.decodeIfPresent(TaskKind.self, forKey: .kind)) ?? .other
        description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        status = (try? container.decodeIfPresent(TaskStatus.self, forKey: .status)) ?? .ended
        toolCallID = try container.decodeIfPresent(String.self, forKey: .toolCallID)
        startedAt = try container.decodeIfPresent(Date.self, forKey: .startedAt)
        endedAt = try container.decodeIfPresent(Date.self, forKey: .endedAt)
        outputFile = try container.decodeIfPresent(String.self, forKey: .outputFile)
        summary = try container.decodeIfPresent(String.self, forKey: .summary)
        isBackground = try container.decodeIfPresent(Bool.self, forKey: .isBackground) ?? true
        activity = try container.decodeIfPresent(String.self, forKey: .activity)
        output = (try? container.decodeIfPresent(TaskOutput.self, forKey: .output)) ?? nil
        canStop = try container.decodeIfPresent(Bool.self, forKey: .canStop) ?? true
        model = (try? container.decodeIfPresent(String.self, forKey: .model)) ?? nil
    }
}

/// Written only by `apply(_:)` and the methods `SessionController` calls.
@MainActor @Observable
public final class SessionModel {
    public let folder: URL?
    /// The worktree the agent moved into.
    public internal(set) var worktree: URL? { didSet { noteFolder() } }
    /// The repository's main folder, while the session's own, a worktree, is gone.
    public internal(set) var standInFolder: URL? { didSet { noteFolder() } }
    /// Where the agent works now, then where it worked before.
    public private(set) var folders: [URL]
    public internal(set) var sessionID: String?
    public internal(set) var model: String?
    public internal(set) var permissionMode: String?
    public internal(set) var effort: String?
    /// nil until the engine or the request says.
    public internal(set) var fastMode: Bool?
    public internal(set) var fastUnavailableReason: String?
    public internal(set) var extraFolders: [URL] = []
    /// Seeded by the workspace, then replaced by what the live session reports.
    public internal(set) var catalog: EngineCatalog?
    public private(set) var items: [ThreadItem] = []
    /// Changes once, so a view that only asks this isn't rebuilt with every streamed word.
    public private(set) var hasItems = false
    public internal(set) var turns: [TurnRecord] = []
    public internal(set) var isTurnRunning = false
    public internal(set) var isLive = false
    public internal(set) var tasks: [TaskItem] = []
    // See docs/notes/implementation-notes.md#scheduled-runs
    public internal(set) var scheduledRuns: [ScheduledRun] = []
    public internal(set) var stats = SessionStats()
    // See docs/notes/implementation-notes.md#checklist
    public internal(set) var checklist: Checklist?
    public internal(set) var contextUsage: ContextUsage?
    public internal(set) var lastError: String?
    /// What the session's next process gets; nil when nothing was ever chosen.
    public internal(set) var toolServerChoices: ToolServerChoices?
    /// The user turned on the apps on this Mac for the session's next process.
    public internal(set) var usesMacApps = false
    /// The same, or the running process still has them.
    public internal(set) var hasMacApps = false
    /// The running process was opened with the other choice.
    public internal(set) var macAppsWait = false
    /// The running process was opened with other tool servers, or without the Mac's apps.
    public internal(set) var waitsToRestart = false
    /// As last read, by the agent's own names.
    public internal(set) var connectedServers: Set<String> = []
    public internal(set) var pendingApprovals: [ApprovalRequest] = [] {
        didSet {
            if pendingApprovals.isEmpty {
                if waitingSince != nil { waitingSince = nil }
            } else if waitingSince == nil {
                waitingSince = now()
            }
        }
    }
    public private(set) var waitingSince: Date?
    /// Its own property: `turns` changes with every item.
    private var turnStartedAt: Date?
    /// The running turn's latest tool call, in a few words.
    public private(set) var currentStep: String?
    public internal(set) var queuedMessageIDs: Set<UUID> = [] {
        didSet { if queuedMessageIDs.isEmpty { isSendingNow = false } }
    }
    /// The user asked that the waiting messages be read now.
    public internal(set) var isSendingNow = false
    public internal(set) var stoppingTaskIDs: Set<String> = []
    public internal(set) var hasEnded = false
    /// As `SessionController.isStarted`, which can't be observed.
    public internal(set) var hasProcess = false
    /// Set by `SessionController`; a bare model never sends.
    public internal(set) var canSend = false
    /// The first item another session brought in since the user last looked; the thread marks it "New".
    public internal(set) var newItemID: String?

    private let now: @Sendable () -> Date
    // See docs/notes/implementation-notes.md#user-close-is-not-an-error
    @ObservationIgnored private(set) var isUserCloseRequested = false
    // See docs/notes/implementation-notes.md#idle-shutdown
    @ObservationIgnored private var isSuspending = false
    // See docs/notes/implementation-notes.md#running-tasks-list-ends-only-listed-rows
    @ObservationIgnored private var listedTaskIDs: Set<String> = []
    // See docs/notes/implementation-notes.md#turns-in-the-model
    @ObservationIgnored private var openTurnIndex: Int?
    /// For running tasks whose start the engine did not report.
    @ObservationIgnored private var taskFirstSeen: [String: Date] = [:]
    // See docs/notes/implementation-notes.md#loading-history-into-the-model
    @ObservationIgnored private var itemIndexes: [String: Int] = [:]
    /// By path, the picture the agent last saw there. Not observed: a missing picture asks for it while it is drawn.
    @ObservationIgnored private var looks: [String: Attachment] = [:]
    /// Never goes down, so a turn's id isn't given again after one was removed.
    @ObservationIgnored private var turnsStarted = 0
    /// By turn, as they were when it began.
    @ObservationIgnored private var before: [String: Earlier] = [:]
    /// The running turn that last changed the checklist; nil for a change outside one, as from history.
    @ObservationIgnored private var checklistTurn: String?

    private struct Earlier {
        let stats: SessionStats
        let contextUsage: ContextUsage?
        let checklist: Checklist?
        let checklistTurn: String?
    }

    /// `now` dates a task's end when the engine did not report one; tests pass a fixed clock.
    public init(folder: URL? = nil, now: @escaping @Sendable () -> Date = Date.init) {
        self.folder = folder
        folders = [folder].compactMap(\.self)
        self.now = now
    }

    private func noteFolder() {
        guard let current = worktree ?? standInFolder ?? folder, current != folders.first else { return }
        folders = [current] + folders.filter { $0 != current }
    }

    /// `clearsError: false` keeps an error that explains why the session ended.
    public func recordUserMessage(_ message: UserMessage, clearsError: Bool = true) {
        if clearsError { lastError = nil }
        append(.user(message))
    }

    func record(_ lines: [SessionLine], clearsError: Bool) {
        if clearsError { lastError = nil }
        for line in lines { upsert(.session(line)) }
    }

    /// `messageID` is shown already, and no turn runs.
    func record(_ lines: [SessionLine], before messageID: UUID) {
        let index = itemIndexes[messageID.uuidString] ?? items.count
        items.insert(contentsOf: lines.map(ThreadItem.session), at: index)
        for (id, place) in itemIndexes where place >= index { itemIndexes[id] = place + lines.count }
        for (offset, line) in lines.enumerated() { itemIndexes[ThreadItem.session(line).id] = index + offset }
    }

    public var runningTasks: [TaskItem] {
        tasks.filter { $0.status == .running }
    }

    /// The earliest start among the running turn and tasks.
    public var workingSince: Date? {
        var starts = runningTasks.compactMap { $0.startedAt ?? taskFirstSeen[$0.id] }
        if isTurnRunning, let turnStartedAt { starts.append(turnStartedAt) }
        return starts.min()
    }

    /// A running turn counts once unless a running foreground task already stands for it.
    public var runningWorkCount: Int {
        let running = runningTasks
        let turnCount = isTurnRunning && !running.contains { !$0.isBackground } ? 1 : 0
        return running.count + turnCount
    }

    // See docs/notes/implementation-notes.md#task-rows
    public func restoreTasks(_ saved: [TaskItem]) {
        let present = Set(tasks.map(\.id))
        for var task in saved where !present.contains(task.id) {
            if task.status == .running { task.status = .ended }
            tasks.append(task)
        }
    }

    public func turn(containingItem itemID: String) -> TurnRecord? {
        turns.first { $0.itemIDs.contains(itemID) }
    }

    func look(at path: String) -> Attachment? { looks[path] }

    public func items(of turn: TurnRecord) -> [ThreadItem] {
        turn.itemIDs.compactMap { itemIndexes[$0] }.sorted().map { items[$0] }
    }

    // See docs/notes/implementation-notes.md#loading-history-into-the-model
    public func loadHistory(_ entries: [HistoryEntry]) {
        let seededSessionID = sessionID
        for entry in entries {
            switch entry {
            case .userMessage(let message): recordUserMessage(message, clearsError: false)
            case .event(let event): apply(event)
            }
        }
        sessionID = seededSessionID
        openTurnIndex = nil
        isTurnRunning = false
        setCurrentStep(nil)
        isLive = false
        hasEnded = false
        for index in tasks.indices where tasks[index].status == .running {
            tasks[index].status = .ended
        }
        scheduledRuns = []
        pendingApprovals = []
        queuedMessageIDs = []
        stoppingTaskIDs = []
    }

    var openTurnID: String? {
        openTurnIndex.map { turns[$0].id }
    }

    /// The turn that this message of the user's began; nil for one that joined a running turn.
    public func turn(openedBy messageID: UUID) -> TurnRecord? {
        turns.first { $0.userMessageID == messageID && $0.origin == .user }
    }

    /// The message that began the first of the user's turns after this one.
    public func messageOpening(after turnID: String) -> UUID? {
        guard let index = turns.firstIndex(where: { $0.id == turnID }) else { return nil }
        return turns[(index + 1)...].first { $0.origin == .user && $0.userMessageID != nil }?.userMessageID
    }

    /// The last text of the reply that ends with this turn, what the agent added by itself included.
    public func replyText(endingWith turnID: String) -> String? {
        guard let end = turns.firstIndex(where: { $0.id == turnID }) else { return nil }
        for turn in turns[...end].reversed() {
            for case .assistant(_, let text) in items(of: turn).reversed() where !text.allSatisfy(\.isWhitespace) {
                return text
            }
            if turn.origin == .user { return nil }
        }
        return nil
    }

    var messageBeingAnswered: UUID? {
        guard isTurnRunning, let turn = turns.last, turn.origin == .user else { return nil }
        return turn.userMessageID
    }

    public func message(_ id: UUID) -> UserMessage? {
        guard let index = itemIndexes[id.uuidString], case .user(let message) = items[index] else { return nil }
        return message
    }

    // See docs/notes/implementation-notes.md#forking-and-going-back
    func remove(from messageID: UUID, keeping waiting: Set<UUID> = [], replacedBy message: UserMessage? = nil) {
        guard let place = itemIndexes[messageID.uuidString] else { return }
        let opens = turns.contains { $0.userMessageID == messageID }
        let firstGone = turns.firstIndex { turn in
            guard let opener = turn.userMessageID else { return false }
            return opener == messageID || !opens && (itemIndexes[opener.uuidString] ?? -1) > place
        } ?? turns.endIndex
        let running = openTurnIndex.map { turns[$0] }.flatMap { turns[firstGone...].contains($0) ? $0 : nil }
        let gone = turns[firstGone...].filter { $0.id != running?.id }
        // What an earlier turn still said after the message was queued stays.
        let kept = opens ? Set(turns[..<firstGone].flatMap(\.itemIDs)) : []
        let removed = Set(gone.flatMap(\.itemIDs))
        let ownLines = "session-" + messageID.uuidString.lowercased()
        let last = Set(running?.itemIDs ?? []).union(waiting.map(\.uuidString))
        let losesChecklist = checklistTurn.map { turn in gone.contains { $0.id == turn } }
            ?? items.contains { item in
                if case .tool(let call, _) = item { call.kind == .checklist && removed.contains(item.id) } else { false }
            }
        var head: [ThreadItem] = []
        var tail: [ThreadItem] = []
        for (index, item) in items.enumerated() {
            if last.contains(item.id) {
                tail.append(item)
            } else if kept.contains(item.id)
                || index < place && !removed.contains(item.id) && !item.id.hasPrefix(ownLines) {
                head.append(item)
            }
        }
        items = head + (message.map { [.user($0)] } ?? []) + tail
        itemIndexes = [:]
        for (index, item) in items.enumerated() where itemIndexes[item.id] == nil { itemIndexes[item.id] = index }
        hasItems = !items.isEmpty
        turns.removeSubrange(firstGone...)
        for index in turns.indices { turns[index].itemIDs.removeAll { itemIndexes[$0] == nil } }
        if let turn = gone.first, let earlier = before[turn.id] {
            stats = earlier.stats
            contextUsage = earlier.contextUsage
            if losesChecklist {
                checklist = earlier.checklist
                checklistTurn = earlier.checklistTurn
            }
        }
        for turn in gone { before[turn.id] = nil }
        if let running {
            turns.append(running)
            openTurnIndex = turns.count - 1
        } else {
            openTurnIndex = nil
        }
        if let newItemID, itemIndexes[newItemID] == nil { self.newItemID = nil }
        if message != nil { lastError = nil }
    }

    func changedFiles(of turn: TurnRecord) -> [FileChange] {
        ChangedFiles.shown(items(of: turn), in: folders)
    }

    func seed(_ request: SessionRequest) {
        model = request.model
        effort = request.effort
        permissionMode = request.permissionMode
        fastMode = request.fastMode
        extraFolders = request.extraFolders
    }

    func removeApproval(id: String) {
        pendingApprovals.removeAll { $0.id == id }
    }

    func noteStopRequested(taskID: String) {
        guard tasks.contains(where: { $0.id == taskID && $0.status == .running }) else { return }
        stoppingTaskIDs.insert(taskID)
    }

    func noteStopFailed(taskID: String) {
        stoppingTaskIDs.remove(taskID)
    }

    public func apply(_ event: EngineEvent) {
        switch event {
        case .sessionStarted(let id, let model):
            sessionID = id
            if let model { self.model = model }
            isLive = true
            lastError = nil

        case .turnStarted(let origin):
            isTurnRunning = true
            let start = now()
            turnStartedAt = start
            turnsStarted += 1
            let turn = TurnRecord(id: "turn-\(turnsStarted)", origin: origin, startedAt: start)
            before[turn.id] = Earlier(stats: stats, contextUsage: contextUsage, checklist: checklist,
                                      checklistTurn: checklistTurn)
            turns.append(turn)
            openTurnIndex = turns.count - 1
            setCurrentStep(nil)

        case .assistantText(let messageID, let text):
            upsert(.assistant(id: messageID, text: text))

        case .thinking(let id, let text, let durationMs):
            upsert(.thinking(id: id, text: text, durationMs: durationMs))

        case .toolCall(let call):
            if isTurnRunning, call.kind != .checklist {
                setCurrentStep(call.summary.isEmpty ? call.name : call.summary)
            }
            let item = ThreadItem.tool(call: call, result: nil)
            if let index = itemIndexes[item.id], case .tool(let earlier, let result) = items[index] {
                var call = call
                call.subagentGitActions = earlier.subagentGitActions
                call.workTitle = earlier.workTitle
                items[index] = .tool(call: call, result: result)
            } else {
                appendToOpenTurn(item)
            }

        case .toolResult(let result):
            if let index = itemIndexes["tool-" + result.toolCallID],
               case .tool(let call, let earlier) = items[index] {
                if call.kind == .read, let path = call.filePath, let picture = result.images.first {
                    for path in ShownPictures.paths(path) { looks[path] = picture }
                }
                items[index] = .tool(call: call, result: result)
                if earlier == nil { countLines(of: (result.fileChange.map { [$0] } ?? []) + result.commandChanges) }
            }

        case .commandChanges(let toolCallID, let files):
            if let index = itemIndexes["tool-" + toolCallID], case .tool(let call, var result?) = items[index] {
                countLines(of: files, replacing: result.commandChanges)
                result.commandChanges = files
                items[index] = .tool(call: call, result: result)
            }

        case .gitActions(let toolCallID, let actions):
            if let index = itemIndexes["tool-" + toolCallID], case .tool(var call, let result) = items[index] {
                call.subagentGitActions += actions
                items[index] = .tool(call: call, result: result)
            }

        case .workTitle(let toolCallID, let title):
            if let index = itemIndexes["tool-" + toolCallID], case .tool(var call, let result) = items[index] {
                call.workTitle = title
                items[index] = .tool(call: call, result: result)
            }

        case .compacted:
            appendToOpenTurn(.notice(id: "compacted-" + UUID().uuidString, kind: .compacted,
                                     text: "Earlier messages were summarized."))

        case .turnFinished(let usage):
            isTurnRunning = false
            isSendingNow = false
            setCurrentStep(nil)
            if usage.tokensKnown {
                stats.inputTokens += usage.inputTokens
                stats.outputTokens += usage.outputTokens
                stats.cacheCreationTokens += usage.cacheCreationTokens
                stats.cacheReadTokens += usage.cacheReadTokens
            } else {
                stats.tokensKnown = false
            }
            stats.activeMs += usage.durationMs ?? 0
            switch usage.outcome {
            case .completed:
                break
            case .failed(let message):
                if !isSuspending { lastError = message }
            case .interrupted:
                appendToOpenTurn(.notice(id: "interrupted-" + UUID().uuidString, kind: .interrupted, text: "Stopped"))
            }
            if let openTurnIndex {
                turns[openTurnIndex].durationMs = usage.durationMs
                turns[openTurnIndex].outcome = usage.outcome
            }
            openTurnIndex = nil

        case .taskStarted(let snapshot):
            merge(snapshot)

        case .taskUpdated(let id, let status, let endedAt):
            let index = taskIndex(id)
            apply(status: status, endedAt: endedAt, to: index)

        case .taskFinished(let id, let status, let outputFile, let summary):
            let index = taskIndex(id)
            apply(status: status, endedAt: nil, to: index)
            if tasks[index].status != .running && tasks[index].endedAt == nil { tasks[index].endedAt = now() }
            if let outputFile { tasks[index].outputFile = outputFile }
            if let summary { tasks[index].summary = summary }

        case .taskProgress(let progress):
            guard let index = tasks.firstIndex(where: { $0.id == progress.id }) else { break }
            var task = tasks[index]
            if let activity = progress.activity { task.activity = activity }
            if let output = progress.output { task.output = output }
            if let model = progress.model { task.model = model }
            if task != tasks[index] { tasks[index] = task }

        case .runningTasks(let snapshots):
            let listed = Set(snapshots.map(\.id))
            listedTaskIDs.formUnion(listed)
            for snapshot in snapshots {
                if let row = tasks.first(where: { $0.id == snapshot.id }), row.status != .running { continue }
                merge(snapshot)
            }
            for index in tasks.indices where tasks[index].status == .running && !listed.contains(tasks[index].id)
                && listedTaskIDs.contains(tasks[index].id) {
                tasks[index].status = .ended
                if tasks[index].endedAt == nil { tasks[index].endedAt = now() }
            }

        case .scheduledRuns(let runs):
            if scheduledRuns != runs { scheduledRuns = runs }

        case .planUsage:
            break

        case .contextUsage(let usage):
            contextUsage = usage

        case .checklist(let checklist):
            self.checklist = checklist
            checklistTurn = openTurnID

        case .approvalRequested(let request):
            if let index = pendingApprovals.firstIndex(where: { $0.id == request.id }) {
                pendingApprovals[index] = request
            } else {
                pendingApprovals.append(request)
            }

        case .approvalWithdrawn(let id):
            removeApproval(id: id)

        case .permissionDenied(let toolCallID, let toolName, let message, let requester):
            let subject = requester.map { "\(toolName), called by \($0), was blocked" } ?? "\(toolName) was blocked"
            upsert(.notice(id: "denied-" + (toolCallID ?? UUID().uuidString), kind: .permissionDenied,
                           text: "\(subject): \(message)"))

        case .notice(let id, let kind, let text):
            if case .serversNeedSignIn(let servers) = kind { connectedServers.subtract(servers) }
            upsert(.notice(id: id, kind: kind, text: text))

        case .permissionModeChanged(let mode):
            permissionMode = mode

        case .modelChanged(let model):
            self.model = model

        case .effortChanged(let effort):
            self.effort = effort

        case .userMessage(let id, let delivery):
            switch delivery {
            case .queued: queuedMessageIDs.insert(id)
            case .started, .startedForAgent, .completed: queuedMessageIDs.remove(id)
            }
            // See docs/notes/implementation-notes.md#turns-in-the-model
            let sender: TurnOrigin? = switch delivery {
            case .started: .user
            case .startedForAgent: .agent
            case .queued, .completed: nil
            }
            if let openTurnIndex, turns[openTurnIndex].origin == sender,
               turns[openTurnIndex].userMessageID == nil {
                turns[openTurnIndex].userMessageID = id
            }

        case .catalog(let catalog):
            self.catalog = catalog.filled(from: self.catalog ?? .empty)

        case .fastModeChanged(let isOn, let unavailableReason):
            fastMode = isOn
            fastUnavailableReason = unavailableReason

        case .extraFoldersChanged(let folders):
            extraFolders = folders

        case .worktreeChanged(let folder):
            if worktree != folder { worktree = folder }

        case .commandOutput(let id, let text):
            upsert(.commandOutput(id: id, text: text))

        case .sessionLine(let line):
            if let callID = line.toolCallID, itemIndexes["tool-" + callID] != nil {
                replace("tool-" + callID, with: .session(line))
            } else {
                upsert(.session(line))
            }

        case .familyRequested, .familyRequestWithdrawn:
            break

        case .failure(let message):
            if !isSuspending { lastError = message }

        case .ended(let exitCode):
            if exitCode != 0 && lastError == nil && !isUserCloseRequested {
                lastError = "The agent exited with code \(exitCode)."
            }
            closeOutSession()
        }
        forgetStopsForEndedRows()
    }

    func noteUserCloseRequested() {
        isUserCloseRequested = true
    }

    // See docs/notes/implementation-notes.md#idle-shutdown
    func noteSuspending() {
        isSuspending = true
        isUserCloseRequested = true
    }

    /// `reopened` false: a close took the suspend over, so the session ended as any close ends it.
    func noteSuspendFinished(reopened: Bool) {
        isSuspending = false
        if reopened {
            isUserCloseRequested = false
            hasEnded = false
        } else {
            hasEnded = true
        }
    }

    func applyStreamEndWithoutExit(closedByUser: Bool) {
        if !closedByUser && lastError == nil {
            lastError = "The agent stopped unexpectedly."
        }
        closeOutSession()
    }

    /// Finished rows are left alone.
    private func closeOutSession() {
        for index in tasks.indices where tasks[index].status == .running {
            tasks[index].status = .stopped
            if tasks[index].endedAt == nil { tasks[index].endedAt = now() }
        }
        for case .notice(let id, .reviewBlocked(canAllow: true), let text) in items {
            upsert(.notice(id: id, kind: .reviewBlocked(canAllow: false), text: text))
        }
        isTurnRunning = false
        setCurrentStep(nil)
        openTurnIndex = nil
        isLive = false
        if !isSuspending {
            hasEnded = true
            scheduledRuns = []
        }
        pendingApprovals = []
        queuedMessageIDs = []
        stoppingTaskIDs = []
    }

    private func upsert(_ item: ThreadItem) {
        if let index = itemIndexes[item.id] {
            items[index] = item
        } else {
            appendToOpenTurn(item)
        }
    }

    private func replace(_ id: String, with item: ThreadItem) {
        guard let index = itemIndexes.removeValue(forKey: id) else { return }
        items[index] = item
        itemIndexes[item.id] = index
        guard let turn = turns.lastIndex(where: { $0.itemIDs.contains(id) }),
              let place = turns[turn].itemIDs.firstIndex(of: id) else { return }
        turns[turn].itemIDs[place] = item.id
    }

    private func appendToOpenTurn(_ item: ThreadItem) {
        let id = append(item)
        if let openTurnIndex { turns[openTurnIndex].itemIDs.append(id) }
    }

    /// The first item with an id keeps the index, as a front-to-back search would find it.
    @discardableResult
    private func append(_ item: ThreadItem) -> String {
        let id = item.id
        if itemIndexes[id] == nil { itemIndexes[id] = items.count }
        items.append(item)
        if !hasItems { hasItems = true }
        return id
    }

    private func forgetStopsForEndedRows() {
        guard !stoppingTaskIDs.isEmpty else { return }
        let running = Set(tasks.filter { $0.status == .running }.map(\.id))
        let kept = stoppingTaskIDs.intersection(running)
        if kept != stoppingTaskIDs { stoppingTaskIDs = kept }
    }

    private func setCurrentStep(_ step: String?) {
        if currentStep != step { currentStep = step }
    }

    /// Creates an unknown-kind row for an unseen `id`.
    private func taskIndex(_ id: String) -> Int {
        if let index = tasks.firstIndex(where: { $0.id == id }) { return index }
        taskFirstSeen[id] = now()
        tasks.append(TaskItem(id: id, kind: .other, description: "", status: .running))
        return tasks.count - 1
    }

    // See docs/notes/implementation-notes.md#task-status-precedence
    private func apply(status: TaskStatus, endedAt: Date?, to index: Int) {
        let current = tasks[index].status
        let accepted = switch status {
        case .running, .ended: current == .running
        case .completed, .failed, .stopped: true
        }
        if accepted { tasks[index].status = status }
        if let endedAt, accepted || tasks[index].endedAt == nil { tasks[index].endedAt = endedAt }
    }

    private func countLines(of changes: [FileChange], replacing earlier: [FileChange] = []) {
        for (files, sign) in [(changes, 1), (earlier, -1)] {
            for file in files where !ChangedFiles.isScratch(file.path, outside: folders) {
                stats.linesAdded += sign * file.added
                stats.linesRemoved += sign * file.removed
            }
        }
    }

    private func merge(_ snapshot: TaskSnapshot) {
        if let index = tasks.firstIndex(where: { $0.id == snapshot.id }) {
            // `.other` can mean "task_type unreadable"; it never downgrades a known kind.
            var task = tasks[index]
            if snapshot.kind != .other { task.kind = snapshot.kind }
            if !snapshot.description.isEmpty { task.description = snapshot.description }
            if let toolCallID = snapshot.toolCallID { task.toolCallID = toolCallID }
            if let startedAt = snapshot.startedAt { task.startedAt = startedAt }
            task.isBackground = snapshot.isBackground
            task.canStop = snapshot.canStop
            if let model = snapshot.model { task.model = model }
            if task != tasks[index] { tasks[index] = task }
        } else {
            taskFirstSeen[snapshot.id] = now()
            tasks.append(TaskItem(id: snapshot.id, kind: snapshot.kind, description: snapshot.description,
                                  status: .running, toolCallID: snapshot.toolCallID, startedAt: snapshot.startedAt,
                                  isBackground: snapshot.isBackground, canStop: snapshot.canStop, model: snapshot.model))
        }
    }
}
