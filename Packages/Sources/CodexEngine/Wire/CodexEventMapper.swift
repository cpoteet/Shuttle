import Foundation
import ShuttleCore

enum CodexPendingRequest: Equatable, Sendable {
    case command(rpcID: JSONValue)
    case fileChange(rpcID: JSONValue)
    case permissions(rpcID: JSONValue, requested: JSONValue)
    case elicitation(rpcID: JSONValue, CodexElicitation)
    case userInput(rpcID: JSONValue, CodexUserInput)
    case plan(text: String)
    case questions([AgentQuestion])
    /// Offered on the notice of this review, not on a card.
    case blocked(CodexReview)
}

// See docs/notes/implementation-notes.md#codex-events
struct CodexEventMapper {
    let threadID: String
    private(set) var openTurnID: String?
    var settings: JSONValue? { snapshot?.json }

    private var snapshot: CodexSettings?
    private var pending: [String: CodexPendingRequest] = [:]
    /// Pending requests a subagent made, with its thread.
    private var childOfRequest: [String: String] = [:]
    /// Pending requests about an item of the session's own thread.
    private var itemOfRequest: [String: String] = [:]
    /// Who said no to an item, until it completes as declined.
    private var decliners: [String: Refuser] = [:]
    /// Threads nobody announced, such as a subagent's own subagent, with the file changes they started.
    private var strangers: [String: [String: JSONValue]] = [:]
    private var notedServers: Set<String> = []
    /// By name, those that aren't simply running.
    private(set) var serverStates: [String: ToolServer.State] = [:]
    private var notedWarnings: Set<String> = []
    /// Notices from before a turn, which would stand above the message they are about.
    private var heldNotices: [EngineEvent] = []
    private var openMessages: [String: String] = [:]
    private var questionItems: Set<String> = []
    private var callsShown: Set<String> = []
    private var lastComputerUseCall: String?
    private var openCommands: [String: JSONValue] = [:]
    private var backgroundCommands: Set<String> = []
    private var stoppedCommands: Set<String> = []
    private var processIDs: [String: String] = [:]
    private var commandsByProcess: [String: String] = [:]
    private var fileChangeItems: [String: JSONValue] = [:]
    private var children: [String: ChildAgent] = [:]
    private var baseline = CodexUsage.TokenTotals.zero
    private var latestTotals: CodexUsage.TokenTotals?
    /// The thread went back, and its totals with it, to a sum the next report tells.
    private var hasGoneBack = false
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

    init(threadID: String) {
        self.threadID = threadID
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
        itemOfRequest[requestID] = nil
        return pending.removeValue(forKey: requestID)
    }

    /// Before `noteAnswered`, which forgets the request's item.
    mutating func noteDeclined(requestID: String, by refuser: Refuser) {
        if let item = itemOfRequest[requestID] { decliners[item] = refuser }
    }

    /// Codex declines what is still being asked when its turn is stopped.
    mutating func noteInterrupted() {
        for item in itemOfRequest.values { decliners[item] = .unknown }
    }

    func isFromSubagent(_ requestID: String) -> Bool { childOfRequest[requestID] != nil }

    /// Subagent thread to the turn it is running.
    var openChildTurns: [String: String] { children.compactMapValues(\.openTurnID) }

    /// Puts back a request whose answer the server did not take.
    mutating func restore(_ request: CodexPendingRequest, requestID: String) {
        pending[requestID] = request
    }

    /// The server waits for its answer, so a message can't stand in for one.
    func isAwaitedByServer(_ id: String) -> Bool {
        switch pending[id] {
        case .elicitation, .userInput: true
        default: false
        }
    }

    func pendingRequest(_ id: String) -> CodexPendingRequest? {
        pending[id]
    }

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

    /// `subagents`: the turns of the threads `subagentThreads(in:)` names, as far as they could be read.
    static func historyEntries(turns: [JSONValue], subagents: [String: [JSONValue]] = [:]) -> [HistoryEntry] {
        var entries: [HistoryEntry] = []
        var mapper = CodexEventMapper(threadID: "")
        for turn in turns {
            entries.append(.event(.turnStarted(.user)))
            mapper.lastComputerUseCall = nil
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
        for thread in subagentThreads(in: turns) {
            let items = (subagents[thread] ?? []).flatMap { $0["items"]?.arrayValue ?? [] }
            let actions = items.flatMap(gitActions)
            guard let row = mapper.children[thread]?.callID, !actions.isEmpty else { continue }
            entries.append(.event(.gitActions(toolCallID: row, actions)))
        }
        return entries
    }

    static func subagentThreads(in turns: [JSONValue]) -> [String] {
        let items = turns.flatMap { $0["items"]?.arrayValue ?? [] }
        return items.compactMap { item in
            guard item["type"]?.stringValue == "subAgentActivity", item["kind"]?.stringValue == "started" else { return nil }
            return item["agentThreadId"]?.stringValue
        }
    }

    private static func gitActions(of item: JSONValue) -> [GitAction] {
        guard item["type"]?.stringValue == "commandExecution" else { return [] }
        return CodexItems.results(item).flatMap(\.gitActions)
    }

    // MARK: - Notifications

    private mutating func notification(_ method: String, _ params: JSONValue) -> [EngineEvent] {
        if let thread = params["threadId"]?.stringValue, thread != threadID {
            guard children[thread] != nil else { return strangerEvents(of: thread, method: method, params: params) }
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
            return CodexWorkTitle.mayBecomeOne(text) ? [] : [.assistantText(messageID: id, text: text)]

        case "turn/plan/updated":
            guard isOpenTurn(params), let steps = params["plan"]?.arrayValue else { return [] }
            return [.checklist(Self.checklist(steps))]

        case "thread/tokenUsage/updated":
            if hasGoneBack, let earlier = CodexUsage.earlierTotals(from: params) {
                hasGoneBack = false
                baseline = earlier
            }
            if let totals = CodexUsage.totals(from: params) { latestTotals = totals }
            return CodexUsage.contextUsage(from: params).map { [.contextUsage($0)] } ?? []

        case "thread/settings/updated":
            guard let settings = params["threadSettings"], settings.objectValue != nil else { return [] }
            return apply(CodexSettings(settings))

        case "account/rateLimits/updated":
            return CodexUsage.planUsage(from: params).map { [.planUsage($0)] } ?? []

        case "serverRequest/resolved":
            return requestResolved(params)

        case "item/autoApprovalReview/completed":
            return reviewed(params, requester: nil)

        case "mcpServer/startupStatus/updated":
            noteServerState(params)
            return serverStatus(params)

        case "model/rerouted":
            guard let old = params["fromModel"]?.stringValue, let new = params["toModel"]?.stringValue else { return [] }
            return [.notice(id: "model-" + UUID().uuidString, kind: .modelSwitched,
                            text: "Codex switched from \(old) to \(new) for this reply.")]

        case "warning":
            return warning(params["message"]?.stringValue)

        case "configWarning":
            return warning([params["summary"]?.stringValue, params["details"]?.stringValue, params["path"]?.stringValue]
                .compactMap { $0 }.joined(separator: "\n"))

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
        case .command, .fileChange, .permissions, .elicitation, .userInput:
            noteDeclined(requestID: id, by: .unknown)
            noteAnswered(requestID: id)
            return [.approvalWithdrawn(id: id)]
        case .plan, .questions, .blocked:
            return []
        }
    }

    // MARK: - Notices

    private mutating func reviewed(_ params: JSONValue, requester: String?) -> [EngineEvent] {
        guard let review = CodexReview(params, cwd: snapshot?.cwd) else { return [] }
        let canAllow = review.canBeAllowed && requester == nil
        if canAllow { pending[Self.noticeID(of: review)] = .blocked(review) }
        return [.notice(id: Self.noticeID(of: review), kind: .reviewBlocked(canAllow: canAllow),
                        text: review.text(requester: requester))]
    }

    static func noticeID(of review: CodexReview) -> String { "review-" + review.id }

    /// A server that can't start is reported twice at once, and again by each subagent's thread.
    private mutating func serverStatus(_ params: JSONValue) -> [EngineEvent] {
        guard params["status"] == "failed", let name = params["name"]?.stringValue,
              notedServers.insert(name).inserted else { return [] }
        if Self.needsSignIn(params) {
            return shownInTurn(.notice(id: "server-" + name, kind: .serversNeedSignIn([name]),
                                       text: "The \(name) MCP server needs you to sign in."))
        }
        let reason = Self.serverError(params, name).map { ": \($0.prefix(300))" } ?? "."
        return shownInTurn(.notice(id: "server-" + name, kind: .toolServer,
                                   text: "The \(name) tool server didn’t start\(reason)"))
    }

    /// Codex names the reason only for a sign-in that has expired, not for one that was never made.
    private static func needsSignIn(_ params: JSONValue) -> Bool {
        params["failureReason"] == "reauthenticationRequired"
            || params["error"]?.stringValue?.contains("is not logged in") == true
    }

    /// Of this thread's own servers; a subagent's thread starts its own.
    private mutating func noteServerState(_ params: JSONValue) {
        guard let name = params["name"]?.stringValue else { return }
        serverStates[name] = switch params["status"] {
        case "starting": .connecting
        case "failed" where Self.needsSignIn(params): .needsSignIn
        case "failed": .failed(Self.serverError(params, name).flatMap(ToolServer.safeLine))
        default: nil
        }
    }

    private static func serverError(_ params: JSONValue, _ name: String) -> String? {
        params["error"]?.stringValue.flatMap(CodexItems.firstLine)?
            .replacing("MCP client for `\(name)` failed to start: ", with: "")
    }

    private mutating func warning(_ message: String?) -> [EngineEvent] {
        guard let message, !message.isEmpty, notedWarnings.insert(message).inserted else { return [] }
        return shownInTurn(.notice(id: "warning-" + message, kind: .warning, text: "Codex: " + message))
    }

    private mutating func shownInTurn(_ notice: EngineEvent) -> [EngineEvent] {
        guard openTurnID == nil else { return [notice] }
        heldNotices.append(notice)
        return []
    }

    static func refusal(of what: String) -> EngineEvent {
        .notice(id: "refused-" + UUID().uuidString, kind: .refused,
                text: "Shuttle refused a request from Codex: \(what)")
    }

    mutating func wentBack() {
        latestTotals = nil
        hasGoneBack = true
    }

    private mutating func openTurn(_ id: String) -> [EngineEvent] {
        guard id != openTurnID else { return [] }
        openTurnID = id
        lastComputerUseCall = nil
        baseline = latestTotals ?? .zero
        openMessages = [:]
        decliners = [:]
        turnError = nil
        defer { heldNotices = [] }
        return takeReviewFindings() + [.turnStarted(.user)] + heldNotices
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
        if type == "commandExecution", let process = item["processId"]?.stringValue {
            processIDs[id] = process
            commandsByProcess[process] = CodexItems.firstLine(
                CodexItems.displayCommand(item["command"]?.stringValue ?? ""))
        }

        // See docs/notes/implementation-notes.md#codex-events
        if backgroundCommands.contains(id) {
            guard completed else { return [] }
            backgroundCommands.remove(id)
            let isStopped = stoppedCommands.remove(id) != nil
            let status: TaskStatus = isStopped ? .stopped
                : CodexUsage.int(item["exitCode"]) == 0 ? .completed : .failed
            return CodexItems.results(item, isStopped: isStopped, decliner: takeDecliner(of: id))
                .map(EngineEvent.toolResult)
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
            case "commandExecution", "fileChange", "imageGeneration", "mcpToolCall":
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

    private mutating func takeDecliner(of itemID: String) -> Refuser {
        // A call still being asked about ended with its turn: nobody answered.
        decliners.removeValue(forKey: itemID) ?? (itemOfRequest.values.contains(itemID) ? .unknown : .agent)
    }

    private mutating func shownCalls(_ item: JSONValue) -> [EngineEvent] {
        guard let id = item["id"]?.stringValue, callsShown.insert(id).inserted else { return [] }
        if CodexWorkTitle.isComputerUse(item) { lastComputerUseCall = id }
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
            if let title = CodexWorkTitle.title(item) {
                return [lastComputerUseCall.map { .workTitle(toolCallID: $0, title) }
                    ?? .assistantText(messageID: id, text: title)]
            }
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

        case "commandExecution", "fileChange", "imageGeneration", "imageView", "mcpToolCall", "webSearch":
            return shownCalls(item)
                + CodexItems.results(item, decliner: live ? takeDecliner(of: id) : .unknown).map(EngineEvent.toolResult)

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
                                          startedAt: started, isBackground: true, canStop: false,
                                          model: item["model"]?.stringValue)),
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
        case "item/autoApprovalReview/completed":
            return reviewed(params, requester: Self.name(ofSubagent: children[child]?.name))
        case "mcpServer/startupStatus/updated":
            return serverStatus(params)
        case "item/started", "item/completed":
            if method == "item/started", let item = params["item"], item["type"] == "fileChange",
               let id = item["id"]?.stringValue {
                children[child]?.fileChangeItems[id] = item
            }
            let activity = childActivity(of: child, method: method, params: params)
            guard method == "item/completed", let item = params["item"], let row = children[child]?.callID else {
                return activity
            }
            let actions = Self.gitActions(of: item)
            return actions.isEmpty ? activity : activity + [.gitActions(toolCallID: row, actions)]
        default:
            return []
        }
    }

    private static func name(ofSubagent name: String?) -> String {
        name.map { "the subagent “\($0)”" } ?? "a subagent"
    }

    // See docs/notes/implementation-notes.md#codex-events
    private mutating func strangerEvents(of thread: String, method: String, params: JSONValue) -> [EngineEvent] {
        switch method {
        case "serverRequest/resolved":
            return requestResolved(params)
        case "turn/completed":
            strangers[thread] = nil
            return withdrawRequests(of: thread)
        case "item/autoApprovalReview/completed":
            return reviewed(params, requester: Self.name(ofSubagent: nil))
        case "mcpServer/startupStatus/updated":
            return serverStatus(params)
        case "item/started":
            if let item = params["item"], item["type"] == "fileChange", let id = item["id"]?.stringValue {
                strangers[thread, default: [:]][id] = item
            }
            return []
        default:
            return []
        }
    }

    private mutating func withdrawRequests(of thread: String) -> [EngineEvent] {
        childOfRequest.filter { $0.value == thread }.keys.sorted().map { id in
            noteAnswered(requestID: id)
            return .approvalWithdrawn(id: id)
        }
    }

    private mutating func childTurnCompleted(_ child: String, _ turn: JSONValue) -> [EngineEvent] {
        guard var agent = children[child] else { return [] }
        var events = withdrawRequests(of: child)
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
            return item["text"]?.stringValue.flatMap { CodexWorkTitle.title(item) ?? CodexItems.firstLine($0) }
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
        let id = Self.requestKey(rpcID)
        let itemID = params["itemId"]?.stringValue
        let reason = params["reason"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let kind: ApprovalRequest.Kind
        var toolKind = ToolKind.command
        var files: [String] = []
        var proposed: [ProposedChange] = []
        var link: URL?
        var isInput = false
        switch method {
        case "item/commandExecution/requestApproval":
            let request = CodexCommandRequest(params, commandsByProcess: commandsByProcess)
            toolKind = request.toolKind
            kind = request.kind
            isInput = request.isInput
            pending[id] = .command(rpcID: rpcID)
        case "item/fileChange/requestApproval":
            let started = child.map { children[$0]?.fileChangeItems ?? strangers[$0] ?? [:] } ?? fileChangeItems
            let item = itemID.flatMap { started[$0] } ?? .null
            let changes = CodexItems.changes(item)
            let paths = changes.map { CodexItems.display($0.path, cwd: snapshot?.cwd) }
            toolKind = .edit
            files = changes.flatMap { [$0.path, $0.movePath].compactMap { $0 } }
            proposed = changes.map(CodexItems.proposed)
            kind = .tool(name: changes.count > 1 ? "Edit \(changes.count) files" : "Edit",
                         summary: paths.isEmpty ? "File changes" : paths.joined(separator: ", "),
                         detail: Self.joined(reason, params["grantRoot"]?.stringValue.map(Self.coverage(ofRoot:))),
                         sessionRule: "edits to these files", switchMode: nil)
            pending[id] = .fileChange(rpcID: rpcID)
        case "item/permissions/requestApproval":
            let requested = params["permissions"] ?? .null
            toolKind = .other
            let coverage = CodexPermissions.includesWriting(requested) ? Self.writingCoverage : nil
            kind = .tool(name: "Permissions", summary: CodexPermissions.summary(requested) ?? "More permissions",
                         detail: Self.joined(reason, coverage), sessionRule: nil, switchMode: nil)
            pending[id] = .permissions(rpcID: rpcID, requested: requested)
        case "mcpServer/elicitation/request":
            guard let elicitation = CodexElicitation(params) else {
                let server = params["serverName"]?.stringValue ?? "unnamed"
                let asked = (params["title"] ?? params["message"])?.stringValue.map { ": “\($0)”" } ?? "."
                return [Self.refusal(of: "the \(server) tool server asked for something Shuttle can’t show yet"
                    + asked)]
            }
            toolKind = .other
            kind = elicitation.card
            link = elicitation.link
            pending[id] = .elicitation(rpcID: rpcID, elicitation)
        case "item/tool/requestUserInput":
            guard let input = CodexUserInput(params) else {
                return [Self.refusal(of: "it asked questions Shuttle can’t read (\(method)).")]
            }
            toolKind = .other
            kind = .questions(input.questions)
            pending[id] = .userInput(rpcID: rpcID, input)
        default:
            return [Self.refusal(of: "it asked for something Shuttle can’t show yet (\(method)).")]
        }
        childOfRequest[id] = child
        if child == nil { itemOfRequest[id] = itemID }
        return [.approvalRequested(ApprovalRequest(id: id, toolCallID: child == nil ? itemID : nil, kind: kind,
                                                   requester: child.map { children[$0]?.name ?? "a subagent" },
                                                   toolKind: toolKind, files: files, changes: proposed, link: link,
                                                   isInput: isInput))]
    }

    static let writingCoverage = "Allow lets Codex write there without asking again for the rest of this reply, "
        + "so it can save more than one file."

    private static func coverage(ofRoot root: String) -> String {
        "Allow may let Codex write anywhere in \(root) without asking again for the rest of this session."
    }

    private static func joined(_ lines: String?...) -> String? {
        let lines = lines.compactMap { $0 }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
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

func both<A, B>(_ a: A?, _ b: B?) -> (A, B)? {
    guard let a, let b else { return nil }
    return (a, b)
}
