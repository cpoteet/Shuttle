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
    private var pendingPrompts: [String: ClaudeApprovals.Pending] = [:]
    /// Calls waiting for their result, which names neither the tool nor its input.
    private var openCalls: [String: (name: String, input: JSONValue?)] = [:]

    // See docs/notes/implementation-notes.md#opening-a-session
    private var catalog = ClaudeBundledCatalog.catalog
    private var fastMode: EngineEvent?
    private var extraFolders: [URL]?

    /// The `initialize` reply's catalog and fast mode state; nothing when it lists no model.
    mutating func initialized(_ payload: JSONValue?) -> [EngineEvent] {
        guard let reported = ClaudeInitialize.catalog(from: payload) else { return [] }
        catalog = reported
        var events: [EngineEvent] = [.catalog(reported)]
        if let state = payload?["fast_mode_state"]?.stringValue {
            events += fastModeChanged(state: state, reason: payload?["fast_mode_disabled_reason"]?.stringValue)
        }
        return events
    }

    /// Notes what a control changed, so a later `init` saying the same yields nothing.
    mutating func applied(_ events: [EngineEvent]) -> [EngineEvent] {
        for case let .extraFoldersChanged(folders) in events { extraFolders = folders }
        return events
    }

    /// `id` is the lowercase uuid written with the message.
    mutating func userMessageSent(id: String) -> [EngineEvent] {
        sentMessageIDs.insert(id)
        return openUserTurn()
    }

    mutating func noteInterruptSent() {
        if turnOpen { interruptSent = true }
    }

    /// nil when the request is not pending; a reply is built at most once per request.
    mutating func reply(to requestID: String, with decision: ApprovalDecision) -> Data? {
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
            if !sessionAnnounced, let sessionID = line.session_id {
                sessionAnnounced = true
                events.append(.sessionStarted(id: sessionID, model: line.model))
                if let mode = line.permissionMode { events.append(.permissionModeChanged(mode)) }
            }
            return events + sessionState(line)

        case let .commandOutput(id, text):
            return openAgentTurn() + [.commandOutput(id: id, text: text)]

        case let .status(mode):
            return [.permissionModeChanged(mode)]

        case let .permissionDenied(toolUseID, toolName, message):
            return [.permissionDenied(toolCallID: toolUseID, toolName: toolName, message: message)]

        case let .permissionPrompt(prompt):
            let (request, pending) = ClaudeApprovals.request(from: prompt, summary: Self.summary(name:input:))
            pendingPrompts[request.id] = pending
            return [.approvalRequested(request)]

        case let .promptWithdrawn(requestID):
            guard pendingPrompts.removeValue(forKey: requestID) != nil else { return [] }
            return [.approvalWithdrawn(id: requestID)]

        case let .commandLifecycle(commandID, state):
            return lifecycle(commandID.lowercased(), state: state)

        case let .assistant(message, thinkingDurationMs):
            var events = openAgentTurn()
            let key: MessageKey
            if let id = message.id, !id.isEmpty {
                key = .real(id)
            } else {
                anonymousLines += 1
                key = .anonymous(anonymousLines)
            }
            for block in message.content {
                let index = rowOfFinalBlock(block, key: key)
                switch block.type {
                case "text":
                    if let text = block.text, !text.isEmpty {
                        events.append(.assistantText(messageID: Self.messageID(key, block: index), text: text))
                    }
                case "thinking":
                    events.append(.thinking(id: Self.messageID(key, block: index), text: block.thinking ?? "",
                                            durationMs: thinkingDurationMs))
                case "tool_use":
                    if let id = block.id, let name = block.name {
                        openCalls[id] = (name, block.input)
                        events.append(.toolCall(ClaudeTools.call(id: id, name: name, input: block.input)))
                    }
                default:
                    break
                }
            }
            return events

        case let .streamEvent(event):
            return stream(event)

        case let .user(line):
            return toolResults(line).map { .toolResult($0) }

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
            return fast + [.turnFinished(TurnUsage(
                inputTokens: usage.input_tokens ?? 0,
                outputTokens: usage.output_tokens ?? 0,
                cacheCreationTokens: usage.cache_creation_input_tokens ?? 0,
                cacheReadTokens: usage.cache_read_input_tokens ?? 0,
                durationMs: result.duration_ms.flatMap { Int(exactly: $0.rounded()) },
                outcome: outcome))]

        case let .taskStarted(task):
            return [.taskStarted(TaskSnapshot(
                id: task.task_id, kind: Self.kind(task.task_type), description: task.description ?? "",
                toolCallID: task.tool_use_id, startedAt: task.start_time.map(Self.date) ?? task.written_at))]

        case let .backgroundTasksChanged(tasks):
            return [.runningTasks(tasks.map {
                TaskSnapshot(id: $0.task_id, kind: Self.kind($0.task_type), description: $0.description ?? "",
                             toolCallID: nil, startedAt: $0.start_time.map(Self.date))
            })]

        case let .taskUpdated(update):
            guard let status = update.patch?.status else { return [] }
            return [.taskUpdated(id: update.task_id, status: Self.status(status),
                                 endedAt: update.patch?.end_time.map(Self.date))]

        case let .taskNotification(note):
            return [.taskFinished(id: note.task_id, status: Self.status(note.status), outputFile: note.output_file,
                                  summary: note.summary)]

        case let .rateLimit(windows):
            guard !windows.isEmpty else { return [] }
            return [.planUsage(windows.map {
                UsageWindow(name: $0.name, fraction: $0.utilization, resetsAt: $0.resetsAt.map(Self.seconds))
            })]

        case .compactBoundary:
            return [.compacted]

        case .controlResponse:
            return []
        }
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
            let commands = ClaudeInitialize.commands(named: names, over: catalog.commands)
            if commands != catalog.commands {
                catalog = EngineCatalog(current: catalog.current, more: catalog.more, commands: commands)
                events.append(.catalog(catalog))
            }
        }
        return events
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
        case "started":
            return openUserTurn() + [.userMessage(id: id, delivery: .started)]
        case "completed", "cancelled":
            sentMessageIDs.remove(commandID)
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

    /// The line's `tool_use_result` and `tool_result_meta` describe its result only when it has just one.
    private mutating func toolResults(_ line: WireToolResults) -> [ToolResult] {
        let single = line.results.count == 1
        return line.results.map { wire in
            let call = openCalls.removeValue(forKey: wire.toolUseID)
            let fileChange = single && !wire.isError
                ? call.flatMap {
                    ClaudeTools.fileChange(toolName: $0.name, input: $0.input, result: line.toolUseResult)
                }
                : nil
            return ToolResult(toolCallID: wire.toolUseID, isError: wire.isError,
                              text: ClaudeTools.resultText(wire.content),
                              deniedByUser: single
                                  && ClaudeTools.deniedByUser(toolCallID: wire.toolUseID, meta: line.meta),
                              fileChange: fileChange)
        }
    }

    private static func date(milliseconds: Double) -> Date { Date(timeIntervalSince1970: milliseconds / 1000) }
    private static func seconds(_ value: Double) -> Date { Date(timeIntervalSince1970: value) }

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
