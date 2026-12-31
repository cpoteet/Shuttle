import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#turn-tracking
struct ClaudeEventMapper {
    private var turnOpen = false
    private var sessionAnnounced = false
    // See docs/notes/implementation-notes.md#message-ids-for-split-assistant-lines
    private enum MessageKey: Hashable {
        case real(String)
        case anonymous(Int)
    }

    private var blocksSeen: [MessageKey: Int] = [:]
    private var streamed = StreamedBlocks()
    /// Never reset, so each id-less line gets an id no other line in this session has.
    private var anonymousLines = 0

    private var interruptSent = false
    private var sentMessageIDs: Set<String> = []
    /// Those of them Shuttle sent for another session.
    private var agentMessageIDs: Set<String> = []
    private var pendingPrompts: [String: ClaudeApprovals.Pending] = [:]
    private var pendingQuestions: [String: ServerQuestion] = [:]
    /// What each subagent was started for, by its task id.
    private var subagentNames: [String: String] = [:]
    private var notedServers: Set<String> = []
    /// By path: what a sent picture falls back to once its file is gone.
    private var looks: [String: PictureLook] = [:]
    /// Calls waiting for their result, which names neither the tool nor its input.
    private var openCalls: [String: (name: String, input: JSONValue?)] = [:]

    // See docs/notes/implementation-notes.md#opening-a-session
    private var catalog = ClaudeBundledCatalog.catalog
    private var syncedNames: Set<String> = []
    private var fastMode: EngineEvent?
    private var extraFolders: [URL]?

    /// The session id from the latest `init` line.
    private(set) var sessionID: String?

    // See docs/notes/implementation-notes.md#task-events
    private let projectDirectory: URL?
    private var hiddenTaskIDs: Set<String> = []
    /// The session's own tasks a turn waits for; the CLI can still move them to the background.
    private var foregroundTasks: [String: WireTaskStarted] = [:]
    private var startedTaskKinds: [String: TaskKind] = [:]
    private var taskIDsByToolUse: [String: String] = [:]
    private var outputPathsByToolUse: [String: String] = [:]
    private var outputs: [String: TaskOutput] = [:]
    private var heldProgress: [String: (activity: String?, output: TaskOutput?)] = [:]

    private var subagentCalls: [String: WireContentBlock] = [:]
    /// A subagent's own subagents: the call that started each, to the call that started its parent.
    private var subagentParents: [String: String] = [:]
    /// The model each shown subagent runs, by its task id.
    private var subagentModels: [String: String] = [:]

    // See docs/notes/implementation-notes.md#the-checklist-tool
    private var checklist = ClaudeChecklist()
    private var hasRunningTasks = false

    // See docs/notes/implementation-notes.md#plan-usage-from-the-cli
    private var planName: String?

    // See docs/notes/implementation-notes.md#worktrees
    private let folder: URL?
    private var lastPlace: String?

    private var peers: ClaudePeers
    private var schedule = ClaudeSchedule()

    /// `projectDirectory` is the CLI's projects folder for the session's folder; without it no transcript is named.
    init(folder: URL? = nil, projectDirectory: URL? = nil, sessionsRoot: URL? = nil,
         localSession: @escaping ClaudePeers.LocalLookup = { _ in nil }) {
        self.folder = folder
        self.projectDirectory = projectDirectory
        peers = ClaudePeers(sessionsRoot: sessionsRoot, localSession: localSession)
    }

    /// What the agent hears for a call of the checklist tool; its own line has already changed the list.
    func checklistAnswer(to arguments: JSONValue?, call: String?) -> FamilyAnswer {
        if let call, subagentCalls[call] != nil {
            return FamilyAnswer(text: "The checklist belongs to the main conversation. Go on without it.",
                                isError: true)
        }
        switch ClaudeChecklistTool.change(arguments) {
        case .replace: return FamilyAnswer(text: "ok")
        case .start(let step) where checklist.hasStep(step): return FamilyAnswer(text: "ok")
        case .start: return FamilyAnswer(text: "Shuttle has no such step. Send the whole list as items.")
        case nil: return FamilyAnswer(text: "Send the whole list as items, or start with a step's number.",
                                      isError: true)
        }
    }

    /// After a turn that ended well, the steps still in progress are done.
    mutating func endChecklistTurn(well: Bool) -> [EngineEvent] {
        guard well else {
            checklist.stop()
            return []
        }
        return checklist.finish().map { [.checklist($0)] } ?? []
    }

    /// A `get_usage` reply's payload as a complete reading; nothing when it has no readable limit.
    func usageReplied(_ payload: JSONValue?, readAt: Date = Date()) -> [EngineEvent] {
        guard let payload, let usage = ClaudeUsage.planUsage(fromGetUsage: payload, planName: planName,
                                                             readAt: readAt) else { return [] }
        return [.planUsage(usage)]
    }

    // See docs/notes/implementation-notes.md#context-from-the-cli
    func contextReplied(_ payload: JSONValue?) -> [EngineEvent] {
        payload.flatMap(ClaudeContext.usage).map { [.contextUsage($0)] } ?? []
    }

    /// The `initialize` reply's mode, catalog and fast state (both only when it lists a model), and plan name.
    mutating func initialized(_ payload: JSONValue?) -> [EngineEvent] {
        var events = schedule.listed(payload?["work_in_flight"]?["session_cron_list"])
        if let mode = payload?["current_permission_mode"]?.stringValue, !mode.isEmpty {
            events.append(.permissionModeChanged(mode))
        }
        if let reported = ClaudeInitialize.catalog(from: payload) {
            catalog = reported
            syncedNames = ClaudeInitialize.syncedNames(from: payload?["commands"])
            events.append(.catalog(reported))
            if let state = payload?["fast_mode_state"]?.stringValue {
                events += fastModeChanged(state: state, reason: payload?["fast_mode_disabled_reason"]?.stringValue)
            }
        }
        if let name = ClaudeInitialize.planName(from: payload) {
            planName = name
            events.append(.planUsage(PlanUsage(planName: name, windows: [], readAt: Date(), isComplete: false)))
        }
        return events
    }

    // See docs/notes/implementation-notes.md#starting-from-the-users-settings
    func settingsReplied(_ applied: ClaudeSettings.Applied, includingModel: Bool) -> [EngineEvent] {
        var events: [EngineEvent] = []
        if includingModel, let model = applied.model, !model.isEmpty { events.append(.modelChanged(model)) }
        if let effort = applied.effort, !effort.isEmpty { events.append(.effortChanged(effort)) }
        return events
    }

    /// Notes what a control changed, so a later `init` saying the same yields nothing.
    mutating func applied(_ events: [EngineEvent]) -> [EngineEvent] {
        for case let .extraFoldersChanged(folders) in events { extraFolders = folders }
        return events
    }

    /// `id` is the lowercase uuid written with the message.
    mutating func userMessageSent(id: String, isFromUser: Bool = true) -> [EngineEvent] {
        sentMessageIDs.insert(id)
        guard isFromUser else {
            agentMessageIDs.insert(id)
            return openAgentTurn()
        }
        return openUserTurn()
    }

    mutating func noteInterruptSent() {
        if turnOpen { interruptSent = true }
    }

    func isPlan(_ requestID: String) -> Bool { pendingPrompts[requestID]?.isPlan == true }

    /// Declining a form is an answer to the tool server, not a stop.
    func isForm(_ requestID: String) -> Bool { pendingQuestions[requestID]?.isForm == true }

    func isPending(_ requestID: String) -> Bool {
        pendingPrompts[requestID] != nil || pendingQuestions[requestID] != nil
    }

    /// nil when the request is not pending; a reply is built at most once per request.
    mutating func reply(to requestID: String, with decision: ApprovalDecision) -> Data? {
        if let question = pendingQuestions.removeValue(forKey: requestID) {
            return try? ClaudeControl.answerLine(to: requestID, .object(question.answer(decision)))
        }
        guard let pending = pendingPrompts.removeValue(forKey: requestID) else { return nil }
        return ClaudeApprovals.replyLine(requestID: requestID, pending: pending, decision: decision)
    }

    mutating func map(line: Data) -> [EngineEvent] {
        guard let wire = ClaudeWireEvent.decode(line) else { return [] }
        return map(wire)
    }

    mutating func map(_ wire: ClaudeWireEvent) -> [EngineEvent] {
        switch wire {
        case let .systemInit(line):
            var events: [EngineEvent] = []
            if let id = line.session_id { sessionID = id }
            if !sessionAnnounced, let sessionID = line.session_id {
                sessionAnnounced = true
                events.append(.sessionStarted(id: sessionID, model: line.model))
                if let mode = line.permissionMode { events.append(.permissionModeChanged(mode)) }
            }
            return events + sessionState(line) + moved(to: line.cwd)

        case let .commandsChanged(entries):
            syncedNames = ClaudeInitialize.syncedNames(from: entries)
            return replaceCommands(ClaudeInitialize.commands(from: entries))

        case let .commandOutput(id, text):
            return openAgentTurn() + [.commandOutput(id: id, text: text)]

        case let .status(mode):
            return [.permissionModeChanged(mode)]

        case let .permissionDenied(toolUseID, toolName, message, agentID):
            let requester = agentID.map { id in subagentNames[id].map { "the subagent “\($0)”" } ?? "a subagent" }
            return [.permissionDenied(toolCallID: toolUseID, toolName: toolName, message: message,
                                      requester: requester)]

        case let .modelSwitched(reason, old, new):
            return [.notice(id: "model-" + UUID().uuidString, kind: .modelSwitched,
                            text: Self.modelSwitch(reason, from: old, to: new))]

        case let .elicitation(requestID, request):
            guard let question = ClaudeElicitation.question(in: request) else {
                return [Self.refusal(of: "a tool server asked for something Shuttle can’t show yet.")]
            }
            pendingQuestions[requestID] = question
            return [.approvalRequested(ApprovalRequest(id: requestID, toolCallID: nil, kind: question.card,
                                                       toolKind: .other, link: question.link, takesNote: false))]

        case let .hookCalled(_, crons):
            return schedule.listed(crons)

        case let .unhandledRequest(_, subtype):
            return [Self.refusal(of: subtype == "can_use_tool" ? "it asked to use a tool in a way Shuttle can’t read."
                : "it asked for something Shuttle can’t show yet (\(subtype)).")]

        case let .permissionPrompt(prompt):
            let (request, pending) = ClaudeApprovals.request(from: prompt, summary: Self.summary(name:input:))
            pendingPrompts[request.id] = pending
            return [.approvalRequested(request)]

        case let .promptWithdrawn(requestID):
            guard pendingPrompts.removeValue(forKey: requestID) != nil
                || pendingQuestions.removeValue(forKey: requestID) != nil else { return [] }
            return [.approvalWithdrawn(id: requestID)]

        case let .commandLifecycle(commandID, state):
            return lifecycle(commandID.lowercased(), state: state)

        case let .assistant(message, thinkingDurationMs, updates):
            var events = openAgentTurn()
            let key: MessageKey
            if let id = message.id, !id.isEmpty {
                key = .real(id)
            } else {
                anonymousLines += 1
                key = .anonymous(anonymousLines)
            }
            for (place, block) in message.content.enumerated() {
                let index = rowOfFinalBlock(block, key: key)
                switch block.type {
                case "text":
                    if let text = block.text, !text.isEmpty {
                        events.append(.assistantText(messageID: Self.messageID(key, block: index), text: text))
                    }
                case "thinking" where updates.contains(place) && !Self.isBlank(block.thinking):
                    let id = Self.messageID(key, block: index)
                    // See docs/notes/implementation-notes.md#progress-updates
                    if streamed.hasStreamed(row: index, in: message.id) {
                        events.append(.thinking(id: id, text: "", durationMs: nil))
                    }
                    events.append(.assistantText(messageID: id, text: Self.trimmed(block.thinking)))
                case "thinking":
                    events.append(.thinking(id: Self.messageID(key, block: index), text: block.thinking ?? "",
                                            durationMs: thinkingDurationMs))
                case "tool_use":
                    if let id = block.id, let name = block.name {
                        openCalls[id] = (name, block.input)
                        peers.noteCall(name: name, input: block.input)
                        events.append(.toolCall(ClaudeTools.call(id: id, name: name, input: block.input)))
                        if name == ClaudeChecklistTool.fullName, let change = ClaudeChecklistTool.change(block.input),
                           let list = checklist.apply(change) {
                            events.append(.checklist(list))
                        }
                    }
                default:
                    break
                }
            }
            return events

        case let .streamEvent(event):
            return stream(event)

        case let .user(line):
            let blocks = savedBlocks(line)
            let lines = sessionLines(line)
            let tool = line.results.first.flatMap { openCalls[$0.toolUseID]?.name }
            let move = moved(to: ClaudeTools.destination(of: line, call: tool))
            let isPlain = line.results.count == 1 && line.results.first?.isError == false
            let scheduled = isPlain ? schedule.called(tool, result: line.toolUseResult) : []
            return toolResults(line).map { lines[$0.toolCallID].map(EngineEvent.sessionLine) ?? .toolResult($0) }
                + blocks + backgroundOutput(line) + launchedModel(line) + move + scheduled

        case let .peerMessage(message):
            let lines = received(message.origin, text: message.text, id: message.uuid, at: message.timestamp ?? Date())
            // The CLI echoes it when its turn begins, which can fail before the first reply.
            return lines.isEmpty ? [] : lines.map(EngineEvent.sessionLine) + openAgentTurn()

        case let .peerMessageHeld(hold):
            return [.sessionLine(peers.held(hold))]

        case let .subagentReply(parent, model, calls):
            for call in calls {
                guard let id = call.id, let name = call.name else { continue }
                subagentCalls[id] = call
                if ClaudeTools.agentTools.contains(name) { subagentParents[id] = parent }
            }
            return subagentModel(model, startedBy: parent)

        case let .subagentResults(parent, results):
            return results.results.compactMap { wire in
                guard let call = subagentCalls.removeValue(forKey: wire.toolUseID), let name = call.name else { return nil }
                let actions = ClaudeTools.gitActions(toolName: name, input: call.input, wire: wire,
                                                     result: results.toolUseResult)
                guard let parent, !actions.isEmpty else { return nil }
                return .gitActions(toolCallID: ClaudeTools.root(of: parent, in: subagentParents), actions)
            }

        case let .result(result):
            let outcome = Self.outcome(result, interruptSent: interruptSent)
            turnOpen = false
            interruptSent = false
            blocksSeen.removeAll()
            streamed.reset()
            let usage = result.usage
            let fast = result.fast_mode_state.map {
                fastModeChanged(state: $0, reason: result.fast_mode_disabled_reason)
            } ?? []
            let endedWell = outcome == .completed
            let finished = endedWell && hasRunningTasks ? [] : endChecklistTurn(well: endedWell)
            return fast + finished + [.turnFinished(TurnUsage(
                inputTokens: usage.input_tokens ?? 0,
                outputTokens: usage.output_tokens ?? 0,
                cacheCreationTokens: usage.cache_creation_input_tokens ?? 0,
                cacheReadTokens: usage.cache_read_input_tokens ?? 0,
                durationMs: result.duration_ms.flatMap { Int(exactly: $0.rounded()) },
                outcome: outcome))]

        case let .taskStarted(task):
            return taskStarted(task)

        case let .backgroundTasksChanged(tasks):
            for task in tasks where !(task.parent_task_id ?? "").isEmpty { hiddenTaskIDs.insert(task.task_id) }
            let moved = tasks.flatMap { movedToBackground($0.task_id) }
            let shown = tasks.filter { !hiddenTaskIDs.contains($0.task_id) }
            hasRunningTasks = !shown.isEmpty
            return moved + [.runningTasks(shown.map {
                TaskSnapshot(id: $0.task_id, kind: Self.kind($0.task_type), description: $0.description ?? "",
                             toolCallID: nil, startedAt: $0.start_time.map(Self.date))
            })]

        case let .taskUpdated(update):
            let moved = update.patch?.is_backgrounded == true ? movedToBackground(update.task_id) : []
            guard !hiddenTaskIDs.contains(update.task_id), let status = update.patch?.status else { return moved }
            return moved + [.taskUpdated(id: update.task_id, status: Self.status(status),
                                 endedAt: update.patch?.end_time.map(Self.date))]

        case let .taskNotification(note):
            foregroundTasks.removeValue(forKey: note.task_id)
            if note.owned_by_subagent == true { hide(note.task_id) }
            guard !hiddenTaskIDs.contains(note.task_id) else { return [] }
            return notifiedOutput(note) + [.taskFinished(id: note.task_id, status: Self.status(note.status),
                                                         outputFile: note.output_file, summary: note.summary)]

        case let .taskProgress(progress):
            guard !hiddenTaskIDs.contains(progress.task_id),
                  let activity = progress.description, !activity.isEmpty else { return [] }
            return self.progress(progress.task_id, activity: activity, output: nil)

        case let .rateLimit(windows, writtenAt):
            return ClaudeUsage.planUsage(fromRateLimit: windows, planName: planName, readAt: writtenAt ?? Date())
                .map { [.planUsage($0)] } ?? []

        case .compactBoundary:
            return [.compacted]

        case .controlResponse, .serverMessage:
            return []
        }
    }

    // MARK: - Other sessions

    mutating func received(_ origin: PeerOrigin, text: String, id: String?, at date: Date?) -> [SessionLine] {
        peers.received(origin, text: text, id: (id ?? UUID().uuidString).lowercased(), at: date)
    }

    mutating func sessionLines(in reminders: [String], id: String?, at date: Date?) -> [SessionLine] {
        peers.lines(in: reminders, id: (id ?? UUID().uuidString).lowercased(), at: date)
    }

    /// By call, the lines that stand in for a tool row.
    private mutating func sessionLines(_ line: WireToolResults) -> [String: SessionLine] {
        var lines: [String: SessionLine] = [:]
        for result in line.results {
            guard let call = openCalls[result.toolUseID] else { continue }
            lines[result.toolUseID] = peers.line(forCall: result.toolUseID, name: call.name, input: call.input,
                                                 result: result, at: line.writtenAt)
        }
        return lines
    }

    // MARK: - Tasks

    private mutating func taskStarted(_ task: WireTaskStarted) -> [EngineEvent] {
        let kind = Self.kind(task.task_type)
        if kind == .subagent, let name = task.description, !name.isEmpty { subagentNames[task.task_id] = name }
        let isBackground = task.is_backgrounded ?? true
        let isSubagents = task.owned_by_subagent == true || !(task.parent_task_id ?? "").isEmpty
        if !isSubagents, !isBackground { foregroundTasks[task.task_id] = task }
        if isSubagents || (task.task_type == "local_bash" && !isBackground) {
            hide(task.task_id)
            return []
        }
        guard !hiddenTaskIDs.contains(task.task_id) else { return [] }
        startedTaskKinds[task.task_id] = kind
        var output: TaskOutput?
        if let toolUseID = task.tool_use_id {
            taskIDsByToolUse[toolUseID] = task.task_id
            if let path = outputPathsByToolUse.removeValue(forKey: toolUseID) {
                output = .log(URL(fileURLWithPath: path))
            }
        }
        if kind == .subagent, let sessionID = sessionID ?? task.session_id {
            output = transcript(sessionID: sessionID, taskID: task.task_id) ?? output
        }
        let snapshot = TaskSnapshot(id: task.task_id, kind: kind, description: task.description ?? "",
                                    toolCallID: task.tool_use_id,
                                    startedAt: task.start_time.map(Self.date) ?? task.written_at,
                                    isBackground: isBackground)
        let held = heldProgress.removeValue(forKey: task.task_id)
        let newOutput = outputs[task.task_id] != nil ? nil : output ?? held?.output
        return [.taskStarted(snapshot)] + progress(task.task_id, activity: held?.activity, output: newOutput)
    }

    // See docs/notes/implementation-notes.md#task-events
    private mutating func movedToBackground(_ taskID: String) -> [EngineEvent] {
        guard var task = foregroundTasks.removeValue(forKey: taskID) else { return [] }
        task.is_backgrounded = true
        hiddenTaskIDs.remove(taskID)
        return taskStarted(task)
    }

    private mutating func hide(_ taskID: String) {
        hiddenTaskIDs.insert(taskID)
        heldProgress.removeValue(forKey: taskID)
    }

    /// Progress for a started task now; for one not yet started, held until its `taskStarted`.
    private mutating func progress(_ taskID: String, activity: String?, output: TaskOutput?) -> [EngineEvent] {
        guard activity != nil || output != nil else { return [] }
        guard startedTaskKinds[taskID] != nil else {
            let held = heldProgress[taskID]
            heldProgress[taskID] = (activity ?? held?.activity, output ?? held?.output)
            return []
        }
        if let output { outputs[taskID] = output }
        return [.taskProgress(TaskProgress(id: taskID, activity: activity, output: output))]
    }

    // See docs/notes/implementation-notes.md#a-subagents-model
    private mutating func subagentModel(_ model: String?, startedBy call: String?) -> [EngineEvent] {
        guard let model, let taskID = call.flatMap({ taskIDsByToolUse[$0] }), startedTaskKinds[taskID] == .subagent,
              subagentModels[taskID] != model else { return [] }
        subagentModels[taskID] = model
        return [.taskProgress(TaskProgress(id: taskID, activity: nil, output: nil, model: model))]
    }

    /// The launch names the model before the subagent has said anything.
    private mutating func launchedModel(_ line: WireToolResults) -> [EngineEvent] {
        guard line.results.count == 1, let call = line.results.first?.toolUseID,
              let taskID = taskIDsByToolUse[call], subagentModels[taskID] == nil else { return [] }
        return subagentModel(line.toolUseResult?["resolvedModel"]?.stringValue, startedBy: call)
    }

    /// A background command's log path, which its Bash tool result names.
    private mutating func backgroundOutput(_ line: WireToolResults) -> [EngineEvent] {
        guard line.results.count == 1, let toolUseID = line.results.first?.toolUseID,
              let path = line.toolUseResult?["backgroundOutputPath"]?.stringValue, !path.isEmpty else { return [] }
        guard let taskID = taskIDsByToolUse[toolUseID] else {
            outputPathsByToolUse[toolUseID] = path
            return []
        }
        guard !hiddenTaskIDs.contains(taskID), outputs[taskID] == nil else { return [] }
        return progress(taskID, activity: nil, output: .log(URL(fileURLWithPath: path)))
    }

    /// A command's `output_file` when it has no log yet; a subagent's whenever it names another transcript.
    private mutating func notifiedOutput(_ note: WireTaskNotification) -> [EngineEvent] {
        guard let path = note.output_file, !path.isEmpty, let kind = startedTaskKinds[note.task_id] else { return [] }
        let known = outputs[note.task_id]
        let url = URL(fileURLWithPath: path)
        let output: TaskOutput? = switch kind {
        case .command: known == nil ? .log(url) : nil
        case .subagent: .transcript(Self.linkTarget(of: url))
        case .other: nil
        }
        guard let output, output != known else { return [] }
        return progress(note.task_id, activity: nil, output: output)
    }

    /// The file a link names, so a saved row outlives the CLI's temporary link; `url` itself when it is no link.
    private static func linkTarget(of url: URL) -> URL {
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) else { return url }
        return target.hasPrefix("/") ? URL(fileURLWithPath: target)
            : url.deletingLastPathComponent().appendingPathComponent(target).standardizedFileURL
    }

    private func transcript(sessionID: String, taskID: String) -> TaskOutput? {
        guard let projectDirectory, UUID(uuidString: sessionID) != nil, !taskID.contains("/") else { return nil }
        return .transcript(projectDirectory.appendingPathComponent(sessionID, isDirectory: true)
            .appendingPathComponent("subagents", isDirectory: true)
            .appendingPathComponent("agent-\(taskID).jsonl"))
    }

    // MARK: - Session state

    private mutating func sessionState(_ line: WireInit) -> [EngineEvent] {
        var events: [EngineEvent] = []
        if let state = line.fast_mode_state {
            events += fastModeChanged(state: state, reason: line.fast_mode_disabled_reason)
        }
        if let paths = line.additional_directories {
            let folders = paths.map { URL(fileURLWithPath: $0) }
            if folders != extraFolders {
                extraFolders = folders
                events.append(.extraFoldersChanged(folders))
            }
        }
        if let names = line.slash_commands {
            events += replaceCommands(ClaudeInitialize.commands(named: names, over: catalog.commands,
                                                                synced: syncedNames))
        }
        return events + serverNotices(line.mcp_servers ?? [])
    }

    // See docs/notes/implementation-notes.md#tool-server-notices
    private mutating func serverNotices(_ servers: [WireServerState]) -> [EngineEvent] {
        func notice(_ status: String, _ text: String, one: String? = nil,
                    _ kind: ([String]) -> NoticeKind) -> [EngineEvent] {
            let ids = servers.filter { $0.status == status && notedServers.insert($0.name).inserted }.map(\.name)
            let list = ids.map {
                $0.hasPrefix("plugin:") ? $0.split(separator: ":").last.map(String.init) ?? $0 : $0
            }.joined(separator: ", ")
            let line = ids.count == 1 ? one?.replacing("%", with: list) : nil
            return ids.isEmpty ? [] : [.notice(id: "server-" + list, kind: kind(ids), text: line ?? text + list)]
        }
        return notice("failed", "Tool servers that didn’t start: ") { _ in .toolServer }
            + notice("needs-auth", "MCP servers that need you to sign in: ",
                     one: "The % MCP server needs you to sign in.", NoticeKind.serversNeedSignIn)
    }

    private static func modelSwitch(_ reason: String, from old: String?, to new: String?) -> String {
        let models = (old.map { "from \($0) " } ?? "") + "to \(new ?? "another model")"
        return switch reason {
        case "model_refusal_fallback":
            "Claude Code switched \(models) for this reply, because the first model declined the request."
        case "model_fallback": "Claude Code switched \(models) for this reply, because the first model wasn’t available."
        default: "Claude Code switched this session \(models)."
        }
    }

    private static func refusal(of what: String) -> EngineEvent {
        .notice(id: "refused-" + UUID().uuidString, kind: .refused,
                text: "Shuttle refused a request from Claude Code: \(what)")
    }

    private mutating func replaceCommands(_ commands: [SlashCommand]) -> [EngineEvent] {
        guard commands != catalog.commands else { return [] }
        catalog = EngineCatalog(current: catalog.current, more: catalog.more, commands: commands,
                                permissionModes: catalog.permissionModes)
        return [.catalog(catalog)]
    }

    private mutating func fastModeChanged(state: String, reason: String?) -> [EngineEvent] {
        let fast = ClaudeInitialize.fastMode(state: state, reason: reason)
        let event = EngineEvent.fastModeChanged(isOn: fast.isOn, unavailableReason: fast.reason)
        guard event != fastMode else { return [] }
        fastMode = event
        return [event]
    }

    // MARK: - Turns

    private mutating func openUserTurn() -> [EngineEvent] {
        guard !turnOpen else { return [] }
        turnOpen = true
        return [.turnStarted(.user)]
    }

    private mutating func openAgentTurn() -> [EngineEvent] {
        guard !turnOpen else { return [] }
        turnOpen = true
        return [.turnStarted(.agent)]
    }

    private mutating func lifecycle(_ commandID: String, state: String) -> [EngineEvent] {
        guard sentMessageIDs.contains(commandID), let id = UUID(uuidString: commandID) else { return [] }
        switch state {
        case "queued":
            return [.userMessage(id: id, delivery: .queued)]
        case "started" where agentMessageIDs.contains(commandID):
            // `started` would make the turn the user's.
            return openAgentTurn() + [.userMessage(id: id, delivery: .startedForAgent)]
        case "started":
            return openUserTurn() + [.userMessage(id: id, delivery: .started)]
        case "completed", "cancelled":
            sentMessageIDs.remove(commandID)
            agentMessageIDs.remove(commandID)
            return [.userMessage(id: id, delivery: .completed)]
        default:
            return []
        }
    }

    private static func outcome(_ result: WireResult, interruptSent: Bool) -> TurnOutcome {
        guard result.is_error else { return .completed }
        if interruptSent || result.terminal_reason?.hasPrefix("aborted") == true { return .interrupted }
        return .failed(message: failureMessage(result))
    }

    // MARK: - Streamed blocks

    private mutating func nextRow(_ key: MessageKey) -> Int {
        let index = blocksSeen[key, default: 0]
        blocksSeen[key] = index + 1
        return index
    }

    private mutating func rowOfFinalBlock(_ block: WireContentBlock, key: MessageKey) -> Int {
        if case .real(let id) = key,
           let row = streamed.claim(type: block.type, in: id, finalText: block.text ?? block.thinking) {
            return row
        }
        return nextRow(key)
    }

    private mutating func stream(_ event: WireStreamEvent) -> [EngineEvent] {
        switch event {
        case let .messageStart(messageID):
            let events = openAgentTurn()
            streamed.messageStarted(messageID?.isEmpty == false ? messageID : nil)
            return events
        case let .blockStart(apiIndex, type):
            guard let message = streamed.openMessage else { return [] }
            streamed.blockStarted(apiIndex: apiIndex, type: type, row: nextRow(.real(message)), in: message)
            return []
        case let .textDelta(apiIndex, text):
            guard !text.isEmpty, let message = streamed.openMessage,
                  let block = streamed.append(text, apiIndex: apiIndex, type: "text") else { return [] }
            return [.assistantText(messageID: Self.messageID(.real(message), block: block.row), text: block.text)]
        case let .thinkingDelta(apiIndex, text):
            guard !text.isEmpty, let message = streamed.openMessage,
                  let block = streamed.append(text, apiIndex: apiIndex, type: "thinking") else { return [] }
            return [.thinking(id: Self.messageID(.real(message), block: block.row), text: block.text, durationMs: nil)]
        }
    }

    // MARK: - Helpers

    /// `<id>#<block>` always ends in `#` and digits; `<block>#anon-<n>` never does.
    private static func messageID(_ key: MessageKey, block: Int) -> String {
        switch key {
        case .real(let id): "\(id)#\(block)"
        case .anonymous(let line): "\(block)#anon-\(line)"
        }
    }

    /// Looks at the disk only when the CLI names another place than last time.
    private mutating func moved(to place: String?) -> [EngineEvent] {
        guard let folder, let place, !place.isEmpty, place != lastPlace else { return [] }
        lastPlace = place
        return [.worktreeChanged(GitCheckout.worktree(at: URL(fileURLWithPath: place), for: folder))]
    }

    /// Live, a line of its own says this; a saved session keeps only the decision, on the result.
    private func savedBlocks(_ line: WireToolResults) -> [EngineEvent] {
        guard line.results.count == 1, let result = line.results.first, let call = openCalls[result.toolUseID],
              ClaudeTools.refuser(toolCallID: result.toolUseID, meta: nil, saved: line.permissionDecision) == .agent,
              let message = ClaudeTools.resultText(result.content) else { return [] }
        return [.permissionDenied(toolCallID: result.toolUseID, toolName: call.name, message: message)]
    }

    /// The line's own fields describe its result only when it has just one.
    private mutating func toolResults(_ line: WireToolResults) -> [ToolResult] {
        let single = line.results.count == 1
        return line.results.map { wire in
            let call = openCalls.removeValue(forKey: wire.toolUseID)
            let fileChange = single && !wire.isError
                ? call.flatMap {
                    ClaudeTools.fileChange(toolName: $0.name, input: $0.input, result: line.toolUseResult)
                }
                : nil
            let images = ClaudeTools.resultImages(wire.content)
            if call?.name == "Read", let path = call?.input?["file_path"]?.stringValue, let picture = images.first {
                looks[path] = PictureLook(picture: picture,
                                          size: single ? line.toolUseResult?["file"]?["originalSize"]?.numberValue : nil)
            }
            return ToolResult(toolCallID: wire.toolUseID, isError: wire.isError,
                              text: Self.shownText(ClaudeTools.resultText(wire.content), isError: wire.isError),
                              refusedBy: single ? ClaudeTools.refuser(toolCallID: wire.toolUseID, meta: line.meta,
                                                                      saved: line.permissionDecision) : nil,
                              fileChange: fileChange,
                              commandChanges: single ? call.map {
                                  ClaudeTools.commandChanges(toolName: $0.name, result: line.toolUseResult)
                              } ?? [] : [],
                              gitActions: call.map {
                                  ClaudeTools.gitActions(toolName: $0.name, input: $0.input, wire: wire,
                                                         result: line.toolUseResult)
                              } ?? [], images: images,
                              outputs: wire.isError ? [] : call.map {
                                  ClaudeTools.outputs(toolName: $0.name, input: $0.input, content: wire.content,
                                                      result: single ? line.toolUseResult : nil, looks: looks)
                              } ?? [],
                              pageTitles: single && !wire.isError ? call.map {
                                  ClaudeTools.pageTitles(toolName: $0.name, result: line.toolUseResult)
                              } ?? [:] : [:])
        }
    }

    // See docs/notes/implementation-notes.md#approvals
    private static func shownText(_ text: String?, isError: Bool) -> String? {
        let introduction = ClaudeApprovals.noteIntroduction + "\n"
        guard isError, let text, text.hasPrefix(introduction) else { return text }
        return String(text.dropFirst(introduction.count))
    }

    private static func trimmed(_ text: String?) -> String {
        text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private static func isBlank(_ text: String?) -> Bool { trimmed(text).isEmpty }

    private static func date(milliseconds: Double) -> Date { Date(timeIntervalSince1970: milliseconds / 1000) }

    private static func failureMessage(_ result: WireResult) -> String {
        if let text = result.result?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { return text }
        let errors = (result.errors ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("[ede_diagnostic]") }
        if !errors.isEmpty { return errors.joined(separator: "\n") }
        if let subtype = result.subtype, !subtype.isEmpty, subtype != "success" {
            return "The turn ended with an error (\(subtype))."
        }
        return "The turn ended with an error."
    }

    private static func kind(_ taskType: String?) -> TaskKind {
        switch taskType {
        case "local_bash": .command
        case "local_agent": .subagent
        default: .other
        }
    }

    private static func status(_ raw: String?) -> TaskStatus {
        switch raw {
        case "running": .running
        case "completed": .completed
        case "failed": .failed
        case "killed", "stopped": .stopped
        default: .ended
        }
    }

    /// The approval card's summary keeps a command whole, unlike a tool row's.
    static func summary(name: String, input: JSONValue?) -> String {
        let key: String? = switch name {
        case "Bash": "command"
        case "Read", "Edit", "Write": "file_path"
        case "Agent", "Task": "description"
        default: nil
        }
        if let key, let value = input?[key]?.stringValue, !value.isEmpty { return value }
        return name
    }
}
