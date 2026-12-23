import Foundation
import ShuttleCore

enum CodexPendingRequest: Equatable, Sendable {
    case command(rpcID: JSONValue)
    case fileChange(rpcID: JSONValue)
    case permissions(rpcID: JSONValue, requested: JSONValue)
    case elicitation(rpcID: JSONValue, CodexElicitation)
    case plan(text: String)
    case questions([AgentQuestion])
}

// See docs/notes/implementation-notes.md#codex-events
struct CodexEventMapper {
    let threadID: String
    let hasNoFolder: Bool
    private(set) var openTurnID: String?
    var settings: JSONValue? { snapshot?.json }

    private var snapshot: CodexSettings?
    private var pending: [String: CodexPendingRequest] = [:]
    /// The answers to requests that get no card.
    private var refusals: [String: JSONValue] = [:]
    /// Pending requests a subagent made, with its thread.
    private var childOfRequest: [String: String] = [:]
    private var openMessages: [String: String] = [:]
    private var questionItems: Set<String> = []
    private var callsShown: Set<String> = []
    private var openCommands: [String: JSONValue] = [:]
    private var backgroundCommands: Set<String> = []
    private var stoppedCommands: Set<String> = []
    private var processIDs: [String: String] = [:]
    private var fileChangeItems: [String: JSONValue] = [:]
    private var children: [String: ChildAgent] = [:]
    private var baseline = CodexUsage.TokenTotals.zero
    private var latestTotals: CodexUsage.TokenTotals?
    private var turnError: String?
    private var messagesInTurn: Set<String> = []
    private var reviewFindings: (id: String, text: String)?

    private struct ChildAgent {
        let callID: String
        let name: String
        var openTurnID: String?
        var fileChangeItems: [String: JSONValue] = [:]
        var lastActivityMs: Double?
        /// Held back by the one-second limit.
        var heldActivity: String?
    }

    init(threadID: String, hasNoFolder: Bool = false) {
        self.threadID = threadID
        self.hasNoFolder = hasNoFolder
    }

    // MARK: - Inputs

    mutating func threadOpened(_ response: JSONValue) -> [EngineEvent] {
        let settings = CodexSettings(response)
        return [.sessionStarted(id: threadID, model: settings.model)] + apply(settings)
    }

    mutating func map(_ incoming: CodexIncoming) -> [EngineEvent] {
        switch incoming {
        case .notification(let method, let params):
            return notification(method, params)
        case .serverRequest(let id, let method, let params):
            return serverRequest(id: id, method: method, params: params)
        case .ended(let exitCode, let stderrTail):
            let failure: [EngineEvent] = exitCode != 0 && !stderrTail.isEmpty ? [.failure(message: stderrTail)] : []
            return takeReviewFindings() + failure + [.ended(exitCode: exitCode)]
        }
    }

    /// Takes a request off the pending list once Shuttle answers or withdraws it; nil when it was not pending.
    @discardableResult
    mutating func noteAnswered(requestID: String) -> CodexPendingRequest? {
        childOfRequest[requestID] = nil
        return pending.removeValue(forKey: requestID)
    }

    func isFromSubagent(_ requestID: String) -> Bool { childOfRequest[requestID] != nil }

    /// Subagent thread to the turn it is running.
    var openChildTurns: [String: String] { children.compactMapValues(\.openTurnID) }

    /// Puts back a request whose answer the server did not take.
    mutating func restore(_ request: CodexPendingRequest, requestID: String) {
        pending[requestID] = request
    }

    /// The server waits for its answer, so a message can't stand in for one.
    func isElicitation(_ id: String) -> Bool {
        if case .elicitation = pending[id] { true } else { false }
    }

    func pendingRequest(_ id: String) -> CodexPendingRequest? {
        pending[id]
    }

    // See docs/notes/implementation-notes.md#codex-approvals-and-questions
    mutating func takeRefusal(_ id: String) -> JSONValue? { refusals.removeValue(forKey: id) }

    func processID(ofItem id: String) -> String? {
        processIDs[id]
    }

    /// The user stopped this command, so its completion is not a failure.
    mutating func noteStopped(itemID: String) {
        stoppedCommands.insert(itemID)
    }

    /// A JSON-RPC id as the request's string id: `0`, not `0.0`.
    static func requestKey(_ id: JSONValue) -> String {
        if let number = id.numberValue, let integer = Int(exactly: number) { return String(integer) }
        return id.stringValue ?? id.description
    }

    // MARK: - History

    static func historyEntries(turns: [JSONValue]) -> [HistoryEntry] {
        var entries: [HistoryEntry] = []
        var mapper = CodexEventMapper(threadID: "")
        for turn in turns {
            entries.append(.event(.turnStarted(.user)))
            var turnStart = turn["startedAt"]?.numberValue.map { Date(timeIntervalSince1970: $0) }
            for item in turn["items"]?.arrayValue ?? [] {
                if item["type"]?.stringValue == "userMessage",
                   let message = CodexItems.userMessage(item, turnStart: turnStart) {
                    turnStart = nil
                    entries += [.userMessage(message), .event(.userMessage(id: message.id, delivery: .started))]
                    continue
                }
                entries += mapper.completedItem(item, live: false).map(HistoryEntry.event)
            }
            entries += mapper.takeReviewFindings().map(HistoryEntry.event)
            let usage = TurnUsage(inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0,
                                  durationMs: CodexUsage.int(turn["durationMs"]), outcome: historyOutcome(of: turn),
                                  tokensKnown: false)
            entries.append(.event(.turnFinished(usage)))
        }
        return entries
    }

    // MARK: - Notifications

    private mutating func notification(_ method: String, _ params: JSONValue) -> [EngineEvent] {
        if let thread = params["threadId"]?.stringValue, thread != threadID {
            guard children[thread] != nil else { return [] }
            return childEvents(of: thread, method: method, params: params)
        }
        switch method {
        case "turn/started":
            guard let turn = params["turn"],
                  let id = turn["rootTurnId"]?.stringValue ?? turn["id"]?.stringValue else { return [] }
            return openTurn(id)

        case "turn/completed":
            return turnCompleted(params["turn"] ?? .null)

        case "item/started":
            return item(params, completed: false)

        case "item/completed":
            return item(params, completed: true)

        case "item/agentMessage/delta":
            guard let id = params["itemId"]?.stringValue, let delta = params["delta"]?.stringValue,
                  isOpenTurn(params), !questionItems.contains(id) else { return [] }
            let text = (openMessages[id] ?? "") + delta
            openMessages[id] = text
            return [.assistantText(messageID: id, text: text)]

        case "turn/plan/updated":
            guard isOpenTurn(params), let steps = params["plan"]?.arrayValue else { return [] }
            return [.checklist(Self.checklist(steps))]

        case "thread/tokenUsage/updated":
            if let totals = CodexUsage.totals(from: params) { latestTotals = totals }
            return CodexUsage.contextUsage(from: params).map { [.contextUsage($0)] } ?? []

        case "thread/settings/updated":
            guard let settings = params["threadSettings"], settings.objectValue != nil else { return [] }
            return apply(CodexSettings(settings))

        case "account/rateLimits/updated":
            return CodexUsage.planUsage(from: params).map { [.planUsage($0)] } ?? []

        case "serverRequest/resolved":
            return requestResolved(params)

        case "error":
            guard params["willRetry"]?.boolValue != true else { return [] }
            let message = params["error"]?["message"]?.stringValue ?? "Codex reported an error."
            if openTurnID != nil, params["turnId"]?.stringValue.map({ $0 == openTurnID }) ?? true {
                turnError = message
                return []
            }
            return [.failure(message: message)]

        default:
            return []
        }
    }

    private mutating func requestResolved(_ params: JSONValue) -> [EngineEvent] {
        guard let id = params["requestId"].map(Self.requestKey), let request = pending[id] else { return [] }
        switch request {
        case .command, .fileChange, .permissions, .elicitation:
            noteAnswered(requestID: id)
            return [.approvalWithdrawn(id: id)]
        case .plan, .questions:
            return []
        }
    }

    private mutating func openTurn(_ id: String) -> [EngineEvent] {
        guard id != openTurnID else { return [] }
        openTurnID = id
        baseline = latestTotals ?? .zero
        openMessages = [:]
        turnError = nil
        return takeReviewFindings() + [.turnStarted(.user)]
    }

    // See docs/notes/implementation-notes.md#codex-events
    private mutating func takeReviewFindings() -> [EngineEvent] {
        defer {
            messagesInTurn = []
            reviewFindings = nil
        }
        guard let findings = reviewFindings, !messagesInTurn.contains(findings.text) else { return [] }
        return [.commandOutput(id: findings.id, text: findings.text)]
    }

    private mutating func turnCompleted(_ turn: JSONValue) -> [EngineEvent] {
        guard let id = turn["id"]?.stringValue, id == openTurnID else { return [] }
        var events = takeReviewFindings()
        for (itemID, item) in openCommands.sorted(by: { startedAt($0.value) < startedAt($1.value) }) {
            backgroundCommands.insert(itemID)
            events.append(.taskStarted(TaskSnapshot(
                id: itemID, kind: .command, description: CodexItems.displayCommand(item["command"]?.stringValue ?? ""),
                toolCallID: itemID, startedAt: item["startedAtMs"]?.numberValue.map { Date(timeIntervalSince1970: $0 / 1000) },
                isBackground: true)))
        }
        openCommands = [:]
        openMessages = [:]
        let totals = latestTotals ?? baseline
        events.append(.turnFinished(CodexUsage.turnUsage(from: baseline, to: totals,
                                                         durationMs: CodexUsage.int(turn["durationMs"]),
                                                         outcome: Self.outcome(of: turn, error: turnError))))
        openTurnID = nil
        turnError = nil
        return events
    }

    /// A failure is not reported again on reopen: it would stay as the session's error.
    private static func historyOutcome(of turn: JSONValue) -> TurnOutcome {
        turn["status"]?.stringValue == "interrupted" ? .interrupted : .completed
    }

    private static func outcome(of turn: JSONValue, error: String?) -> TurnOutcome {
        switch turn["status"]?.stringValue {
        case "interrupted":
            return .interrupted
        case "failed":
            return .failed(message: turn["error"]?["message"]?.stringValue ?? error ?? "The turn failed.")
        default:
            return .completed
        }
    }

    private func isOpenTurn(_ params: JSONValue) -> Bool {
        guard let openTurnID else { return false }
        return params["turnId"]?.stringValue.map { $0 == openTurnID } ?? true
    }

    // MARK: - Items

    private mutating func item(_ params: JSONValue, completed: Bool) -> [EngineEvent] {
        guard let item = params["item"], let id = item["id"]?.stringValue else { return [] }
        let type = item["type"]?.stringValue
        if type == "commandExecution", let process = item["processId"]?.stringValue { processIDs[id] = process }

        // See docs/notes/implementation-notes.md#codex-events
        if backgroundCommands.contains(id) {
            guard completed else { return [] }
            backgroundCommands.remove(id)
            let isStopped = stoppedCommands.remove(id) != nil
            let status: TaskStatus = isStopped ? .stopped
                : CodexUsage.int(item["exitCode"]) == 0 ? .completed : .failed
            return CodexItems.results(item, isStopped: isStopped).map(EngineEvent.toolResult)
                + [.taskFinished(id: id, status: status, outputFile: nil, summary: nil)]
        }
        // See docs/notes/implementation-notes.md#codex-events
        if type == "enteredReviewMode", openTurnID == nil, !completed, let turnID = params["turnId"]?.stringValue {
            return openTurn(turnID)
        }
        guard isOpenTurn(params) else { return [] }

        if !completed {
            switch type {
            case "userMessage":
                guard callsShown.insert(id).inserted else { return [] }
                return CodexItems.messageID(item).map { [.userMessage(id: $0, delivery: .started)] } ?? []
            case "agentMessage":
                if CodexItems.questions(item) != nil { questionItems.insert(id) }
                return []
            case "commandExecution", "fileChange", "mcpToolCall":
                if type == "commandExecution" { openCommands[id] = item }
                if type == "fileChange" { fileChangeItems[id] = item }
                return shownCalls(item)
            default:
                return []
            }
        }
        if type == "commandExecution" { openCommands[id] = nil }
        if type == "userMessage" {
            return callsShown.insert(id).inserted
                ? CodexItems.messageID(item).map { [.userMessage(id: $0, delivery: .started)] } ?? [] : []
        }
        return completedItem(item, live: true)
    }

    private mutating func shownCalls(_ item: JSONValue) -> [EngineEvent] {
        guard let id = item["id"]?.stringValue, callsShown.insert(id).inserted else { return [] }
        return CodexItems.calls(item).map(EngineEvent.toolCall)
    }

    /// The events of a finished item, the same live and in history.
    fileprivate mutating func completedItem(_ item: JSONValue, live: Bool) -> [EngineEvent] {
        guard let id = item["id"]?.stringValue else { return [] }
        switch item["type"]?.stringValue {
        case "agentMessage":
            openMessages[id] = nil
            if let questions = CodexItems.questions(item) {
                questionItems.insert(id)
                pending[id] = .questions(questions)
                let call = ToolCall(id: id, name: "Questions", kind: .question,
                                    summary: questions.map(\.question).joined(separator: " · "),
                                    input: item["text"]?.stringValue)
                let card: [EngineEvent] = live
                    ? [.approvalRequested(ApprovalRequest(id: id, toolCallID: id, kind: .questions(questions)))] : []
                return [.toolCall(call), .toolResult(ToolResult(toolCallID: id, isError: false))] + card
            }
            guard let text = item["text"]?.stringValue, !text.isEmpty else { return [] }
            messagesInTurn.insert(text)
            return [.assistantText(messageID: id, text: text)]

        case "reasoning":
            let parts = (item["summary"]?.arrayValue ?? []).compactMap(Self.reasoningText)
            let content = (item["content"]?.arrayValue ?? []).compactMap(Self.reasoningText)
            let text = (parts.isEmpty ? content : parts).joined(separator: "\n\n")
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
            let duration = both(item["startedAtMs"]?.numberValue, item["completedAtMs"]?.numberValue)
                .map { Int($1 - $0) }
            return [.thinking(id: id, text: text, durationMs: duration)]

        case "commandExecution", "fileChange", "mcpToolCall", "webSearch":
            return shownCalls(item) + CodexItems.results(item).map(EngineEvent.toolResult)

        case "contextCompaction":
            return [.compacted]

        case "enteredReviewMode":
            let target = item["review"]?.stringValue ?? ""
            return [.commandOutput(id: id, text: target.isEmpty ? "Reviewing" : "Reviewing \(target)")]

        case "exitedReviewMode":
            guard let review = item["review"]?.stringValue, !review.isEmpty else { return [] }
            reviewFindings = (id, review)
            return []

        case "plan":
            let text = item["text"]?.stringValue ?? ""
            let call = ToolCall(id: id, name: "Plan", kind: .plan, summary: "Plan", input: text)
            let events: [EngineEvent] = [.toolCall(call), .toolResult(ToolResult(toolCallID: id, isError: false))]
            guard live, !text.isEmpty else { return events }
            pending["plan:" + id] = .plan(text: text)
            let approve = ModeSwitch(title: "Yes, implement this plan", modeID: modeBeforePlan)
            return events + [.approvalRequested(ApprovalRequest(id: "plan:" + id, toolCallID: id,
                                                                kind: .plan(text: text, approvals: [approve])))]

        case "subAgentActivity":
            return subAgentActivity(item, live: live)

        default:
            return []
        }
    }

    private static func reasoningText(_ value: JSONValue) -> String? {
        value.stringValue ?? value["text"]?.stringValue
    }

    // See docs/notes/implementation-notes.md#codex-modes
    private var modeBeforePlan: String {
        snapshot.map { CodexModes.id(for: $0, ignoringPlan: true) } ?? CodexModes.workspace
    }

    private func startedAt(_ item: JSONValue) -> Double {
        item["startedAtMs"]?.numberValue ?? 0
    }

    // MARK: - Subagents

    // See docs/notes/implementation-notes.md#codex-events
    private mutating func subAgentActivity(_ item: JSONValue, live: Bool) -> [EngineEvent] {
        guard let child = item["agentThreadId"]?.stringValue, let id = item["id"]?.stringValue else { return [] }
        switch item["kind"]?.stringValue {
        case "started":
            guard children[child] == nil else { return [] }
            let path = item["agentPath"]?.stringValue ?? ""
            let name = item["agentNickname"]?.stringValue
                ?? path.split(separator: "/").last.map(String.init) ?? "Subagent"
            children[child] = ChildAgent(callID: id, name: name)
            let started = item["startedAtMs"]?.numberValue.map { Date(timeIntervalSince1970: $0 / 1000) }
            let row = EngineEvent.toolCall(ToolCall(id: id, name: "Subagent", kind: .subagent, summary: name))
            guard live else { return [row] }
            return [
                row,
                .taskStarted(TaskSnapshot(id: child, kind: .subagent, description: name, toolCallID: id,
                                          startedAt: started, isBackground: true, canStop: false)),
                .taskProgress(TaskProgress(id: child, activity: nil, output: .conversation(child))),
            ]
        case "completed":
            let callID = children[child]?.callID
            let result: [EngineEvent] = callID.map { [.toolResult(ToolResult(toolCallID: $0, isError: false))] } ?? []
            guard live else { return result }
            return result + [.taskFinished(id: child, status: .completed, outputFile: nil, summary: nil)]
        default:
            return []
        }
    }

    // See docs/notes/implementation-notes.md#codex-events
    private mutating func childEvents(of child: String, method: String, params: JSONValue) -> [EngineEvent] {
        switch method {
        case "turn/started":
            children[child]?.openTurnID = params["turn"]?["id"]?.stringValue
            return []
        case "turn/completed":
            return childTurnCompleted(child, params["turn"] ?? .null)
        case "serverRequest/resolved":
            return requestResolved(params)
        case "item/started", "item/completed":
            if method == "item/started", let item = params["item"], item["type"] == "fileChange",
               let id = item["id"]?.stringValue {
                children[child]?.fileChangeItems[id] = item
            }
            return childActivity(of: child, method: method, params: params)
        default:
            return []
        }
    }

    private mutating func childTurnCompleted(_ child: String, _ turn: JSONValue) -> [EngineEvent] {
        guard var agent = children[child] else { return [] }
        var events = childOfRequest.filter { $0.value == child }.keys.sorted().map { id in
            noteAnswered(requestID: id)
            return EngineEvent.approvalWithdrawn(id: id)
        }
        if let activity = agent.heldActivity {
            events.append(.taskProgress(TaskProgress(id: child, activity: activity, output: nil)))
        }
        agent.heldActivity = nil
        agent.openTurnID = nil
        agent.fileChangeItems = [:]
        children[child] = agent
        // The session's own thread names only a child that completed.
        let end: TaskStatus? = switch turn["status"]?.stringValue {
        case "interrupted": .stopped
        case "failed": .failed
        default: nil
        }
        if let end { events.append(.taskFinished(id: child, status: end, outputFile: nil, summary: nil)) }
        return events
    }

    private mutating func childActivity(of child: String, method: String, params: JSONValue) -> [EngineEvent] {
        guard let item = params["item"],
              let activity = Self.activity(of: item, completed: method == "item/completed"),
              var agent = children[child] else { return [] }
        let now = params["emittedAtMs"]?.numberValue ?? Date().timeIntervalSince1970 * 1000
        let isTooSoon = agent.lastActivityMs.map { now - $0 < 1000 } ?? false
        agent.heldActivity = isTooSoon ? activity : nil
        if !isTooSoon { agent.lastActivityMs = now }
        children[child] = agent
        guard !isTooSoon else { return [] }
        return [.taskProgress(TaskProgress(id: child, activity: activity, output: nil))]
    }

    private static func activity(of item: JSONValue, completed: Bool) -> String? {
        switch item["type"]?.stringValue {
        case "agentMessage" where completed:
            return item["text"]?.stringValue.flatMap(CodexItems.firstLine)
        case "commandExecution" where !completed:
            return CodexItems.firstLine(CodexItems.displayCommand(item["command"]?.stringValue ?? ""))
        case "fileChange" where !completed:
            let names = CodexItems.changes(item).map { URL(fileURLWithPath: $0.path).lastPathComponent }
            return names.isEmpty ? nil : "Editing " + names.joined(separator: ", ")
        default:
            return nil
        }
    }

    // MARK: - Approvals

    private mutating func serverRequest(id rpcID: JSONValue, method: String, params: JSONValue) -> [EngineEvent] {
        let child = params["threadId"]?.stringValue.flatMap { $0 == threadID ? nil : $0 }
        let agent = child.flatMap { children[$0] }
        guard child == nil || agent != nil else { return [] }
        let id = Self.requestKey(rpcID)
        let itemID = params["itemId"]?.stringValue
        let reason = params["reason"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let kind: ApprovalRequest.Kind
        var toolKind = ToolKind.command
        var files: [String] = []
        switch method {
        case "item/commandExecution/requestApproval":
            let command = CodexItems.displayCommand(params["command"]?.stringValue ?? "")
            kind = .tool(name: "Command", summary: command, detail: reason, sessionRule: "this exact command",
                         switchMode: nil)
            pending[id] = .command(rpcID: rpcID)
        case "item/fileChange/requestApproval":
            if hasNoFolder, let root = params["grantRoot"], !root.isNull {
                refusals[id] = ["decision": "decline"]
                return []
            }
            let item = itemID.flatMap { (agent?.fileChangeItems ?? fileChangeItems)[$0] } ?? .null
            let changes = CodexItems.changes(item)
            let paths = changes.map { CodexItems.display($0.path, cwd: snapshot?.cwd) }
            toolKind = .edit
            files = changes.flatMap { [$0.path, $0.movePath].compactMap { $0 } }
            kind = .tool(name: "Edit", summary: paths.isEmpty ? "File changes" : paths.joined(separator: ", "),
                         detail: reason, sessionRule: "edits to these files", switchMode: nil)
            pending[id] = .fileChange(rpcID: rpcID)
        case "item/permissions/requestApproval":
            let asked = params["permissions"] ?? .null
            let requested = hasNoFolder ? Self.withoutWriting(asked) : asked
            if hasNoFolder, requested == [:] {
                refusals[id] = ["permissions": [:], "scope": "turn"]
                return []
            }
            toolKind = .other
            kind = .tool(name: "Permissions", summary: Self.permissionsSummary(requested), detail: reason,
                         sessionRule: nil, switchMode: nil)
            pending[id] = .permissions(rpcID: rpcID, requested: requested)
        case "mcpServer/elicitation/request":
            guard let elicitation = CodexElicitation(params) else {
                let asked = (params["title"] ?? params["message"])?.stringValue ?? "something"
                return [.failure(message: "Codex asked for \u{201C}\(asked)\u{201D}, which Shuttle can't show, "
                    + "so it went unanswered.")]
            }
            toolKind = .other
            kind = elicitation.card
            pending[id] = .elicitation(rpcID: rpcID, elicitation)
        default:
            return []
        }
        childOfRequest[id] = child
        return [.approvalRequested(ApprovalRequest(id: id, toolCallID: child == nil ? itemID : nil, kind: kind,
                                                   requester: agent?.name, toolKind: toolKind, files: files))]
    }

    /// Only the parts known not to write: network access and reading.
    private static func withoutWriting(_ asked: JSONValue) -> JSONValue {
        var kept: [String: JSONValue] = [:]
        if let network = asked["network"], network["enabled"]?.boolValue == true { kept["network"] = network }
        var fileSystem: [String: JSONValue] = [:]
        if let read = asked["fileSystem"]?["read"]?.arrayValue, !read.isEmpty { fileSystem["read"] = .array(read) }
        let entries = (asked["fileSystem"]?["entries"]?.arrayValue ?? []).filter { $0["access"] == "read" }
        if !entries.isEmpty {
            fileSystem["entries"] = .array(entries)
            fileSystem["globScanMaxDepth"] = asked["fileSystem"]?["globScanMaxDepth"]
        }
        if !fileSystem.isEmpty { kept["fileSystem"] = .object(fileSystem) }
        return .object(kept)
    }

    private static func permissionsSummary(_ requested: JSONValue) -> String {
        var parts: [String] = []
        if requested["network"]?["enabled"]?.boolValue == true { parts.append("Network access") }
        let fileSystem = requested["fileSystem"]
        for (key, label) in [("read", "Read"), ("write", "Write")] {
            let paths = fileSystem?[key]?.arrayValue?.compactMap(\.stringValue) ?? []
            if !paths.isEmpty { parts.append("\(label) \(paths.joined(separator: ", "))") }
        }
        for entry in fileSystem?["entries"]?.arrayValue ?? [] {
            guard let access = entry["access"]?.stringValue else { continue }
            let target = entry["path"]?["path"]?.stringValue ?? entry["path"]?["pattern"]?.stringValue ?? "files"
            parts.append("\(access.prefix(1).uppercased() + access.dropFirst()) \(target)")
        }
        return parts.isEmpty ? "More permissions" : parts.joined(separator: "; ")
    }

    // MARK: - Settings

    private mutating func apply(_ settings: CodexSettings) -> [EngineEvent] {
        snapshot = settings
        var events: [EngineEvent] = []
        if let model = settings.model { events.append(.modelChanged(model)) }
        if let effort = settings.effort { events.append(.effortChanged(effort)) }
        if settings.serviceTier != nil {
            events.append(.fastModeChanged(isOn: settings.isFast, unavailableReason: nil))
        }
        if settings.sandboxPolicy != nil || settings.collaborationMode != nil || settings.activeProfile != nil {
            events.append(.permissionModeChanged(CodexModes.id(for: settings)))
        }
        if settings.runtimeWorkspaceRoots != nil {
            events.append(.extraFoldersChanged(settings.extraRoots.map { URL(fileURLWithPath: $0) }))
        }
        return events
    }

    // MARK: - Checklist

    private static func checklist(_ steps: [JSONValue]) -> Checklist {
        let items = steps.enumerated().compactMap { index, step -> ChecklistItem? in
            guard let title = step["step"]?.stringValue else { return nil }
            let status: ChecklistStatus = switch step["status"]?.stringValue {
            case "pending": .pending
            case "inProgress": .active
            case "completed": .done
            case let other: .other(other ?? "")
            }
            return ChecklistItem(id: String(index + 1), title: title, activeTitle: nil, status: status, owner: nil,
                                 blockedBy: [])
        }
        return Checklist(items: items, updatedAt: nil)
    }
}

private func both<A, B>(_ a: A?, _ b: B?) -> (A, B)? {
    guard let a, let b else { return nil }
    return (a, b)
}
