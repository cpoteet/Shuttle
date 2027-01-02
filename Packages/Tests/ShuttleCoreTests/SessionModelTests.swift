import Foundation
import Synchronization
import Testing
@testable import ShuttleCore

@MainActor
struct SessionModelTests {
    private func usage(input: Int = 0, output: Int = 0, cacheCreation: Int = 0, cacheRead: Int = 0, ms: Int? = nil,
                       outcome: TurnOutcome = .completed) -> TurnUsage {
        TurnUsage(inputTokens: input, outputTokens: output, cacheCreationTokens: cacheCreation,
                  cacheReadTokens: cacheRead, durationMs: ms, outcome: outcome)
    }

    private func toolApproval(_ id: String, name: String = "Bash") -> ApprovalRequest {
        ApprovalRequest(id: id, toolCallID: "call-" + id,
                        kind: .tool(name: name, summary: "ls", detail: nil, sessionRule: nil, switchMode: nil))
    }

    private func snapshot(_ id: String, kind: TaskKind = .command, description: String = "d",
                          toolCallID: String? = nil, isBackground: Bool = true) -> TaskSnapshot {
        TaskSnapshot(id: id, kind: kind, description: description, toolCallID: toolCallID, startedAt: nil,
                     isBackground: isBackground)
    }

    private func call(_ id: String, name: String = "Bash", kind: ToolKind = .command, summary: String = "ls",
                      filePath: String? = nil) -> ToolCall {
        ToolCall(id: id, name: name, kind: kind, summary: summary, filePath: filePath, input: nil)
    }

    private nonisolated static let fixedNow = Date(timeIntervalSince1970: 1_000)

    private func fixedClockModel() -> SessionModel {
        SessionModel(now: { Self.fixedNow })
    }

    private func movableClock() -> (SessionModel, (TimeInterval) -> Void) {
        let time = Mutex(Date(timeIntervalSince1970: 0))
        let model = SessionModel(now: { time.withLock { $0 } })
        return (model, { seconds in time.withLock { $0 = Date(timeIntervalSince1970: seconds) } })
    }

    @Test func waitingSinceIsTheFirstOpenRequest() {
        let (model, setTime) = movableClock()
        #expect(model.waitingSince == nil)
        setTime(100)
        model.apply(.approvalRequested(toolApproval("a1")))
        setTime(200)
        model.apply(.approvalRequested(toolApproval("a2")))
        #expect(model.waitingSince == Date(timeIntervalSince1970: 100))
        model.apply(.approvalWithdrawn(id: "a1"))
        #expect(model.waitingSince == Date(timeIntervalSince1970: 100))
        model.removeApproval(id: "a2")
        #expect(model.waitingSince == nil)
        setTime(300)
        model.apply(.approvalRequested(toolApproval("a3")))
        #expect(model.waitingSince == Date(timeIntervalSince1970: 300))
        model.apply(.ended(exitCode: 0))
        #expect(model.waitingSince == nil)
    }

    @Test func workingSinceIsTheEarliestRunningThing() {
        let (model, setTime) = movableClock()
        #expect(model.workingSince == nil)
        setTime(100)
        model.apply(.turnStarted(.user))
        setTime(150)
        model.apply(.taskStarted(snapshot("t1")))
        #expect(model.workingSince == Date(timeIntervalSince1970: 100))
        setTime(200)
        model.apply(.turnFinished(usage()))
        #expect(model.workingSince == Date(timeIntervalSince1970: 150))
        model.apply(.taskFinished(id: "t1", status: .completed, outputFile: nil, summary: nil))
        #expect(model.workingSince == nil)
    }

    @Test func currentStepFollowsTheTurn() {
        let model = SessionModel()
        model.apply(.turnStarted(.user))
        #expect(model.currentStep == nil)
        model.apply(.toolCall(call("c1", summary: "swift test")))
        #expect(model.currentStep == "swift test")
        model.apply(.toolCall(call("c2", name: "Read", summary: "")))
        #expect(model.currentStep == "Read")
        model.apply(.turnFinished(usage()))
        #expect(model.currentStep == nil)
        model.apply(.turnStarted(.user))
        model.apply(.toolCall(call("c3")))
        model.apply(.ended(exitCode: 0))
        #expect(model.currentStep == nil)
    }

    @Test func followUpTurnStaysInSession() {
        let model = SessionModel()
        model.apply(.sessionStarted(id: "s1", model: "m"))
        model.apply(.turnStarted(.user))
        model.apply(.assistantText(messageID: "m1", text: "hello"))
        model.apply(.turnFinished(usage(ms: 1000)))
        model.apply(.turnStarted(.agent))
        #expect(model.isTurnRunning)
        model.apply(.assistantText(messageID: "m2", text: "done"))
        model.apply(.turnFinished(usage(ms: 500)))
        #expect(model.sessionID == "s1")
        #expect(model.items.count == 2)
        #expect(!model.isTurnRunning)
        #expect(model.stats.activeMs == 1500)
    }

    @Test func repeatedAssistantIDUpdatesInPlace() {
        let model = SessionModel()
        model.apply(.assistantText(messageID: "m1", text: "he"))
        model.apply(.assistantText(messageID: "m1", text: "hello"))
        model.apply(.assistantText(messageID: "m2", text: "next"))
        #expect(model.items.count == 2)
        guard case .assistant(_, let text) = model.items[0] else { Issue.record("not assistant"); return }
        #expect(text == "hello")
    }

    @Test func repeatedToolCallIDUpdatesInPlaceAndResultSetsError() {
        let model = SessionModel()
        model.apply(.toolCall(call("c1", summary: "ls")))
        model.apply(.toolCall(call("c1", summary: "ls -la")))
        #expect(model.items.count == 1)
        model.apply(.toolResult(ToolResult(toolCallID: "c1", isError: true)))
        guard case .tool(let call, let result) = model.items[0] else { Issue.record("not tool"); return }
        #expect(call.summary == "ls -la")
        #expect(result?.isError == true)
    }

    @Test func repeatedToolCallKeepsItsResult() {
        let model = SessionModel()
        model.apply(.toolCall(call("c1", summary: "ls")))
        model.apply(.toolResult(ToolResult(toolCallID: "c1", isError: false, text: "out")))
        model.apply(.toolCall(call("c1", summary: "ls -la")))
        #expect(model.items == [.tool(call: call("c1", summary: "ls -la"),
                                      result: ToolResult(toolCallID: "c1", isError: false, text: "out"))])
    }

    @Test func resultForUnseenCallIsDropped() {
        let model = SessionModel()
        model.apply(.toolResult(ToolResult(toolCallID: "nope", isError: false)))
        #expect(model.items.isEmpty)
    }

    @Test func taskLifecycle() {
        let model = SessionModel()
        model.apply(.taskStarted(snapshot("t1")))
        #expect(model.tasks.count == 1)
        #expect(model.tasks[0].status == .running)
        let end = Date(timeIntervalSince1970: 100)
        model.apply(.taskUpdated(id: "t1", status: .completed, endedAt: end))
        #expect(model.tasks[0].status == .completed)
        #expect(model.tasks[0].endedAt == end)
        model.apply(.taskFinished(id: "t1", status: .completed, outputFile: "/tmp/out", summary: "ok"))
        #expect(model.tasks.count == 1)
        #expect(model.tasks[0].outputFile == "/tmp/out")
        #expect(model.tasks[0].summary == "ok")
        #expect(model.tasks[0].endedAt == end)
    }

    @Test func taskFinishedWithoutEndDateSetsOne() {
        let model = fixedClockModel()
        model.apply(.taskStarted(snapshot("t1")))
        model.apply(.taskFinished(id: "t1", status: .completed, outputFile: nil, summary: nil))
        #expect(model.tasks[0].endedAt == Self.fixedNow)
    }

    @Test func outOfOrderTaskEventsMakeOneRow() {
        let model = SessionModel()
        model.apply(.runningTasks([snapshot("t1")]))
        model.apply(.taskStarted(snapshot("t1", description: "sleep 5")))
        #expect(model.tasks.count == 1)
        #expect(model.tasks[0].description == "sleep 5")
        #expect(model.tasks[0].status == .running)
        model.apply(.taskFinished(id: "t9", status: .failed, outputFile: nil, summary: nil))
        #expect(model.tasks.count == 2)
        #expect(model.tasks[1].id == "t9")
        #expect(model.tasks[1].status == .failed)
    }

    @Test func finishedStatusNeverReturnsToRunning() {
        let model = SessionModel()
        model.apply(.taskFinished(id: "t1", status: .failed, outputFile: nil, summary: nil))
        model.apply(.taskStarted(snapshot("t1", description: "late")))
        model.apply(.runningTasks([snapshot("t1", kind: .subagent, description: "changed")]))
        #expect(model.tasks.count == 1)
        #expect(model.tasks[0].status == .failed)
        #expect(model.tasks[0].description == "late")
        #expect(model.tasks[0].kind == .command)
    }

    /// `.other` (unreadable type) never downgrades a known kind; a real kind still replaces `.other`.
    @Test func otherKindNeverDowngradesAKnownKind() {
        let model = SessionModel()
        model.apply(.taskStarted(snapshot("t1", kind: .command)))
        model.apply(.runningTasks([snapshot("t1", kind: .other)]))
        #expect(model.tasks[0].kind == .command)
        model.apply(.runningTasks([snapshot("t2", kind: .other)]))
        model.apply(.taskStarted(snapshot("t2", kind: .subagent)))
        #expect(model.tasks[1].kind == .subagent)
    }

    @Test func runningListDropsStaleRunners() {
        let model = fixedClockModel()
        model.apply(.taskStarted(snapshot("t1")))
        model.apply(.taskStarted(snapshot("t2")))
        model.apply(.taskStarted(snapshot("t3")))
        model.apply(.taskFinished(id: "t3", status: .completed, outputFile: nil, summary: nil))
        // Only rows seen in a list can drop out of one.
        model.apply(.runningTasks([snapshot("t1"), snapshot("t2")]))
        model.apply(.runningTasks([snapshot("t2")]))
        #expect(model.tasks[0].status == .ended)
        #expect(model.tasks[0].endedAt == Self.fixedNow)
        #expect(model.tasks[1].status == .running)
        #expect(model.tasks[2].status == .completed)
    }

    @Test func statsAndCacheHit() throws {
        let model = SessionModel()
        model.apply(.turnFinished(usage(input: 4, output: 201, cacheCreation: 48079, cacheRead: 43951, ms: 1698)))
        #expect(model.stats.totalTokens == 92235)
        let fraction = try #require(model.stats.cacheHitFraction)
        #expect(abs(fraction - 43951.0 / 92034.0) < 1e-9)
        #expect(SessionStats().cacheHitFraction == nil)
    }

    @Test func planUsageLeavesTheModelAlone() {
        let model = SessionModel()
        let window = UsageWindow(key: "five_hour", title: "five_hour", fraction: 0.1, resetsAt: nil, severity: .normal)
        model.apply(.planUsage(PlanUsage(planName: nil, windows: [window], readAt: Self.fixedNow, isComplete: true)))
        #expect(model.items.isEmpty)
        #expect(model.tasks.isEmpty)
        #expect(model.stats == SessionStats())
        #expect(model.lastError == nil)
    }

    @Test func endedStopsRunningWork() {
        let model = fixedClockModel()
        model.apply(.sessionStarted(id: "s1", model: nil))
        model.apply(.turnStarted(.user))
        model.apply(.taskStarted(snapshot("t1")))
        model.apply(.failure(message: "not signed in"))
        model.apply(.ended(exitCode: 1))
        #expect(model.tasks[0].status == .stopped)
        #expect(model.tasks[0].endedAt == Self.fixedNow)
        #expect(!model.isTurnRunning)
        #expect(!model.isLive)
        #expect(model.lastError == "not signed in")
    }

    @Test func sessionStartedKeepsModelWhenNil() {
        let model = SessionModel()
        model.apply(.sessionStarted(id: "s1", model: "opus"))
        model.apply(.sessionStarted(id: "s1", model: nil))
        #expect(model.model == "opus")
        #expect(model.isLive)
    }

    @Test func recordUserMessageAppendsUserItem() {
        let model = SessionModel()
        let id = UUID()
        model.recordUserMessage(UserMessage(id: id, text: "hi"))
        #expect(model.items == [.user(UserMessage(id: id, text: "hi"))])
    }

    // MARK: Failures that show nothing; lastError clears

    @Test func nonZeroExitWithoutErrorSetsGenericMessage() {
        let model = SessionModel()
        model.apply(.sessionStarted(id: "s1", model: nil))
        model.apply(.ended(exitCode: 2))
        #expect(model.lastError == "The agent exited with code 2.")
    }

    @Test func nonZeroExitKeepsExistingError() {
        let model = SessionModel()
        model.apply(.failure(message: "not signed in"))
        model.apply(.ended(exitCode: 1))
        #expect(model.lastError == "not signed in")
    }

    @Test func zeroExitStaysSilent() {
        let model = SessionModel()
        model.apply(.sessionStarted(id: "s1", model: nil))
        model.apply(.ended(exitCode: 0))
        #expect(model.lastError == nil)
    }

    @Test func sessionStartedClearsLastError() {
        let model = SessionModel()
        model.apply(.failure(message: "boom"))
        model.apply(.sessionStarted(id: "s1", model: nil))
        #expect(model.lastError == nil)
    }

    @Test func recordUserMessageClearsLastError() {
        let model = SessionModel()
        model.apply(.failure(message: "boom"))
        let id = UUID()
        model.recordUserMessage(UserMessage(id: id, text: "again"))
        #expect(model.lastError == nil)
        #expect(model.items == [.user(UserMessage(id: id, text: "again"))])
    }

    @Test func streamEndNotRequestedByUserIsAnError() {
        let model = fixedClockModel()
        model.apply(.turnStarted(.user))
        model.apply(.taskStarted(snapshot("t1")))
        model.applyStreamEndWithoutExit(closedByUser: false)
        #expect(model.lastError == "The agent stopped unexpectedly.")
        #expect(model.tasks[0].status == .stopped)
        #expect(model.tasks[0].endedAt == Self.fixedNow)
        #expect(!model.isTurnRunning)
        #expect(!model.isLive)
    }

    @Test func streamEndRequestedByUserIsSilent() {
        let model = SessionModel()
        model.apply(.sessionStarted(id: "s1", model: nil))
        model.applyStreamEndWithoutExit(closedByUser: true)
        #expect(model.lastError == nil)
        #expect(!model.isLive)
    }

    @Test func streamEndKeepsExistingError() {
        let model = SessionModel()
        model.apply(.failure(message: "not signed in"))
        model.applyStreamEndWithoutExit(closedByUser: false)
        #expect(model.lastError == "not signed in")
    }

    // MARK: finished statuses are final

    @Test func finishedRowIgnoresEndedAndRunningUpdates() {
        let model = SessionModel()
        let end = Date(timeIntervalSince1970: 100)
        model.apply(.taskStarted(snapshot("t1")))
        model.apply(.taskUpdated(id: "t1", status: .completed, endedAt: end))
        model.apply(.taskUpdated(id: "t1", status: .ended, endedAt: Date(timeIntervalSince1970: 200)))
        #expect(model.tasks[0].status == .completed)
        #expect(model.tasks[0].endedAt == end)
        model.apply(.taskUpdated(id: "t1", status: .running, endedAt: nil))
        #expect(model.tasks[0].status == .completed)

        model.apply(.taskFinished(id: "t2", status: .failed, outputFile: nil, summary: nil))
        model.apply(.taskUpdated(id: "t2", status: .running, endedAt: nil))
        model.apply(.taskFinished(id: "t2", status: .ended, outputFile: nil, summary: nil))
        #expect(model.tasks[1].status == .failed)
    }

    @Test func endedEventLeavesFinishedRowsAlone() {
        let model = fixedClockModel()
        let end = Date(timeIntervalSince1970: 100)
        model.apply(.taskStarted(snapshot("done")))
        model.apply(.taskUpdated(id: "done", status: .completed, endedAt: end))
        model.apply(.taskStarted(snapshot("bad")))
        model.apply(.taskUpdated(id: "bad", status: .failed, endedAt: end))
        model.apply(.taskStarted(snapshot("live")))
        model.apply(.ended(exitCode: 0))
        #expect(model.tasks.map(\.status) == [.completed, .failed, .stopped])
        #expect(model.tasks.map(\.endedAt) == [end, end, Self.fixedNow])
    }

    /// A task never listed (a foreground subagent) is not ended by a list it was never in.
    @Test func unlistedTaskIsNotEndedByAList() {
        let model = SessionModel()
        model.apply(.taskStarted(snapshot("fg", kind: .subagent)))
        model.apply(.runningTasks([snapshot("bg")]))
        model.apply(.runningTasks([]))
        #expect(model.tasks.first { $0.id == "fg" }?.status == .running)
        #expect(model.tasks.first { $0.id == "bg" }?.status == .ended)
        model.apply(.taskUpdated(id: "fg", status: .completed, endedAt: nil))
        #expect(model.tasks.first { $0.id == "fg" }?.status == .completed)
        model.apply(.taskStarted(snapshot("fg2", kind: .subagent)))
        model.apply(.ended(exitCode: 0))
        #expect(model.tasks.first { $0.id == "fg2" }?.status == .stopped)
    }

    @Test func reportedOutcomeReplacesUnknownEnd() {
        let model = SessionModel()
        model.apply(.taskStarted(snapshot("t1")))
        model.apply(.runningTasks([snapshot("t1")]))
        model.apply(.runningTasks([]))
        #expect(model.tasks[0].status == .ended)
        model.apply(.taskFinished(id: "t1", status: .completed, outputFile: nil, summary: nil))
        #expect(model.tasks[0].status == .completed)
    }

    // MARK: toolCallID

    @Test func taskKeepsToolCallID() {
        let model = SessionModel()
        model.apply(.taskStarted(snapshot("t1", toolCallID: "call-1")))
        model.apply(.runningTasks([snapshot("t1")]))  // a snapshot without the id does not erase it
        #expect(model.tasks[0].toolCallID == "call-1")

        model.apply(.runningTasks([snapshot("t1", toolCallID: "call-1"), snapshot("t2")]))
        #expect(model.tasks[1].toolCallID == nil)
        model.apply(.taskStarted(snapshot("t2", toolCallID: "call-2")))
        #expect(model.tasks[1].toolCallID == "call-2")
    }

    @Test func nonZeroExitAfterUserCloseIsSilent() {
        let model = SessionModel()
        model.apply(.sessionStarted(id: "s1", model: nil))
        model.noteUserCloseRequested()
        model.apply(.ended(exitCode: 143))
        #expect(model.lastError == nil)
        #expect(!model.isLive)
    }

    // MARK: Approvals

    @Test func approvalRequestedThenWithdrawn() {
        let model = SessionModel()
        model.apply(.approvalRequested(toolApproval("a1")))
        #expect(model.pendingApprovals == [toolApproval("a1")])
        model.apply(.approvalWithdrawn(id: "a1"))
        #expect(model.pendingApprovals.isEmpty)
    }

    @Test func repeatedApprovalIDReplacesInPlace() {
        let model = SessionModel()
        model.apply(.approvalRequested(toolApproval("a1")))
        model.apply(.approvalRequested(toolApproval("a2")))
        model.apply(.approvalRequested(toolApproval("a1", name: "Edit")))
        #expect(model.pendingApprovals == [toolApproval("a1", name: "Edit"), toolApproval("a2")])
    }

    @Test func removeApprovalDropsOnlyThatRequest() {
        let model = SessionModel()
        model.apply(.approvalRequested(toolApproval("a1")))
        model.apply(.approvalRequested(toolApproval("a2")))
        model.removeApproval(id: "a1")
        #expect(model.pendingApprovals == [toolApproval("a2")])
    }

    @Test func endClearsPendingApprovals() {
        let model = SessionModel()
        model.apply(.sessionStarted(id: "s1", model: nil))
        model.apply(.approvalRequested(toolApproval("a1")))
        model.apply(.ended(exitCode: 0))
        #expect(model.pendingApprovals.isEmpty)
        #expect(model.hasEnded == true)
        #expect(model.isLive == false)
    }

    @Test func streamEndWithoutExitAlsoEnds() {
        let model = SessionModel()
        model.apply(.sessionStarted(id: "s1", model: nil))
        model.apply(.approvalRequested(toolApproval("a1")))
        model.applyStreamEndWithoutExit(closedByUser: true)
        #expect(model.hasEnded == true)
        #expect(model.pendingApprovals.isEmpty)
    }

    @Test func hasEndedStaysTrue() {
        let model = SessionModel()
        #expect(model.hasEnded == false)
        model.apply(.ended(exitCode: 0))
        model.apply(.sessionStarted(id: "s1", model: nil))
        #expect(model.hasEnded == true)
    }

    // MARK: Message delivery

    @Test func queuedMessageClearsWhenStarted() {
        let model = SessionModel()
        let x = UUID()
        model.apply(.userMessage(id: x, delivery: .queued))
        #expect(model.queuedMessageIDs.contains(x))
        model.apply(.userMessage(id: x, delivery: .started))
        #expect(!model.queuedMessageIDs.contains(x))
    }

    @Test func queuedMessageClearsWhenCompleted() {
        let model = SessionModel()
        let x = UUID()
        let y = UUID()
        model.apply(.userMessage(id: x, delivery: .queued))
        model.apply(.userMessage(id: y, delivery: .queued))
        model.apply(.userMessage(id: x, delivery: .completed))
        #expect(model.queuedMessageIDs == [y])
    }

    // MARK: Turn outcomes

    @Test func failedTurnSetsErrorText() {
        let model = SessionModel()
        model.apply(.turnStarted(.user))
        model.apply(.turnFinished(usage(outcome: .failed(message: "Reached maximum number of turns (1)"))))
        #expect(model.lastError == "Reached maximum number of turns (1)")
        #expect(!model.isTurnRunning)
    }

    @Test func interruptedTurnIsStoppedNotError() {
        let model = SessionModel()
        model.apply(.turnStarted(.user))
        model.apply(.turnFinished(usage(outcome: .interrupted)))
        #expect(model.lastError == nil)
        guard case .notice(_, .interrupted, "Stopped") = model.items.last else {
            Issue.record("last item is not the Stopped notice: \(String(describing: model.items.last))")
            return
        }
        #expect(model.isTurnRunning == false)
    }

    @Test func twoInterruptsMakeDistinctNotices() {
        let model = SessionModel()
        model.apply(.turnFinished(usage(outcome: .interrupted)))
        model.apply(.turnFinished(usage(outcome: .interrupted)))
        #expect(model.items.count == 2)
        #expect(model.items[0].id != model.items[1].id)
    }

    @Test func completedTurnLeavesErrorAndThreadAlone() {
        let model = SessionModel()
        model.apply(.failure(message: "boom"))
        model.apply(.turnFinished(usage(outcome: .completed)))
        #expect(model.lastError == "boom")
        #expect(model.items.isEmpty)
    }

    @Test func permissionDeniedBecomesNotice() {
        let model = SessionModel()
        model.apply(.permissionDenied(toolCallID: "t1", toolName: "Bash", message: "needs approval"))
        #expect(model.items.last == .notice(id: "denied-t1", kind: .permissionDenied, text: "Bash was blocked: needs approval"))
    }

    @Test func permissionDeniedNamesTheSubagent() {
        let model = SessionModel()
        model.apply(.permissionDenied(toolCallID: "t1", toolName: "Bash", message: "no", requester: "the subagent “Look”"))
        #expect(model.items.last == .notice(id: "denied-t1", kind: .permissionDenied,
                                            text: "Bash, called by the subagent “Look”, was blocked: no"))
    }

    @Test func aBlockCanBeAllowedOnlyWhileTheSessionRuns() {
        let model = SessionModel()
        model.apply(.turnStarted(.user))
        model.apply(.notice(id: "r1", kind: .reviewBlocked(canAllow: true), text: "Blocked"))
        model.apply(.notice(id: "s1", kind: .toolServer, text: "mail"))
        model.apply(.notice(id: "s1", kind: .toolServer, text: "mail"))
        #expect(model.items.count == 2)
        model.apply(.ended(exitCode: 0))
        #expect(model.items.first == .notice(id: "r1", kind: .reviewBlocked(canAllow: false), text: "Blocked"))
    }

    @Test func permissionDeniedWithoutToolCallStillHasAnID() {
        let model = SessionModel()
        model.apply(.permissionDenied(toolCallID: nil, toolName: "Bash", message: "no"))
        guard case .notice(let id, .permissionDenied, "Bash was blocked: no") = model.items.last else {
            Issue.record("not a denied notice"); return
        }
        #expect(id.hasPrefix("denied-"))
        #expect(id.count > "denied-".count)
    }

    // MARK: Mode, model and effort

    @Test func modeModelEffortFollowEvents() {
        let model = SessionModel()
        model.seed(SessionRequest(folder: URL(fileURLWithPath: "/tmp"), model: "opus", effort: "high",
                                  permissionMode: "auto"))
        #expect(model.model == "opus")
        #expect(model.effort == "high")
        #expect(model.permissionMode == "auto")
        model.apply(.permissionModeChanged("plan"))
        model.apply(.modelChanged("claude-sonnet-5-5"))
        model.apply(.effortChanged("low"))
        #expect(model.permissionMode == "plan")
        #expect(model.model == "claude-sonnet-5-5")
        #expect(model.effort == "low")
    }

    // MARK: Stopping tasks

    @Test func stoppingClearsWhenRowEnds() {
        let model = SessionModel()
        model.apply(.taskStarted(snapshot("b1")))
        model.noteStopRequested(taskID: "b1")
        #expect(model.stoppingTaskIDs == ["b1"])
        model.apply(.taskFinished(id: "b1", status: .stopped, outputFile: nil, summary: nil))
        #expect(model.stoppingTaskIDs.isEmpty)
    }

    @Test func stoppingClearsWhenAListEndsTheRow() {
        let model = SessionModel()
        model.apply(.taskStarted(snapshot("b1")))
        model.apply(.runningTasks([snapshot("b1")]))
        model.noteStopRequested(taskID: "b1")
        model.apply(.runningTasks([]))
        #expect(model.stoppingTaskIDs.isEmpty)
    }

    @Test func stoppingClearsWhenSessionEnds() {
        let model = SessionModel()
        model.apply(.taskStarted(snapshot("b1")))
        model.noteStopRequested(taskID: "b1")
        model.apply(.ended(exitCode: 0))
        #expect(model.stoppingTaskIDs.isEmpty)
    }

    @Test func stoppingStaysWhileRowRuns() {
        let model = SessionModel()
        model.apply(.taskStarted(snapshot("b1")))
        model.noteStopRequested(taskID: "b1")
        model.apply(.taskUpdated(id: "b1", status: .running, endedAt: nil))
        #expect(model.stoppingTaskIDs == ["b1"])
    }

    // MARK: Ending

    @Test func endClearsQueuedAndStopping() {
        for endsWithExit in [true, false] {
            let model = SessionModel()
            model.apply(.taskStarted(snapshot("b1")))
            model.noteStopRequested(taskID: "b1")
            model.apply(.userMessage(id: UUID(), delivery: .queued))
            if endsWithExit {
                model.apply(.ended(exitCode: 0))
            } else {
                model.applyStreamEndWithoutExit(closedByUser: true)
            }
            #expect(model.queuedMessageIDs.isEmpty)
            #expect(model.stoppingTaskIDs.isEmpty)
        }
    }

    @Test func repeatedDenialReplacesItsNotice() {
        let model = SessionModel()
        model.apply(.permissionDenied(toolCallID: "t1", toolName: "Bash", message: "first"))
        model.apply(.assistantText(messageID: "m1", text: "ok"))
        model.apply(.permissionDenied(toolCallID: "t1", toolName: "Bash", message: "second"))
        #expect(model.items == [
            .notice(id: "denied-t1", kind: .permissionDenied, text: "Bash was blocked: second"),
            .assistant(id: "m1", text: "ok"),
        ])
    }

    // MARK: Turns

    private func edit(_ path: String, added: Int, removed: Int) -> FileChange {
        let lines = Array(repeating: DiffLine(kind: .added, text: "+"), count: added)
            + Array(repeating: DiffLine(kind: .removed, text: "-"), count: removed)
            + [DiffLine(kind: .context, text: " ")]
        let hunk = DiffHunk(oldStart: 1, oldLines: removed + 1, newStart: 1, newLines: added + 1, lines: lines)
        return FileChange(path: path, isNewFile: false, hunks: [hunk])
    }

    @Test func turnCollectsItsItems() throws {
        let model = fixedClockModel()
        let u = UUID()
        model.recordUserMessage(UserMessage(id: u, text: "go"))
        model.apply(.turnStarted(.user))
        model.apply(.userMessage(id: u, delivery: .started))
        model.apply(.thinking(id: "m#0", text: "hmm", durationMs: nil))
        model.apply(.assistantText(messageID: "m#1", text: "ok"))
        model.apply(.toolCall(call("t1")))
        model.apply(.toolResult(ToolResult(toolCallID: "t1", isError: false)))
        model.apply(.turnFinished(usage(ms: 2000)))
        #expect(model.turns.count == 1)
        let turn = try #require(model.turns.first)
        #expect(turn.id == "turn-1")
        #expect(turn.origin == .user)
        #expect(turn.startedAt == Self.fixedNow)
        #expect(turn.userMessageID == u)
        #expect(turn.itemIDs == ["thinking-m#0", "assistant-m#1", "tool-t1"])
        #expect(turn.durationMs == 2000)
        #expect(turn.outcome == .completed)
        #expect(model.turn(containingItem: "tool-t1") == turn)
        #expect(model.turn(containingItem: u.uuidString) == nil)
        #expect(model.items(of: turn).map(\.id) == turn.itemIDs)
    }

    @Test func openTurnHasNoOutcome() throws {
        let model = SessionModel()
        model.apply(.turnStarted(.user))
        model.apply(.assistantText(messageID: "m#0", text: "working"))
        let turn = try #require(model.turns.first)
        #expect(turn.outcome == nil)
        #expect(turn.durationMs == nil)
    }

    @Test func turnIDsCountFromOne() {
        let model = SessionModel()
        model.apply(.turnStarted(.user))
        model.apply(.turnFinished(usage()))
        model.apply(.turnStarted(.agent))
        model.apply(.turnFinished(usage()))
        #expect(model.turns.map(\.id) == ["turn-1", "turn-2"])
        #expect(model.turns.map(\.origin) == [.user, .agent])
    }

    @Test func itemsOutsideATurnJoinNone() {
        let model = SessionModel()
        model.apply(.assistantText(messageID: "before", text: "x"))
        model.apply(.turnStarted(.user))
        model.apply(.assistantText(messageID: "inside", text: "y"))
        model.apply(.turnFinished(usage()))
        model.apply(.assistantText(messageID: "after", text: "z"))
        #expect(model.turns.map(\.itemIDs) == [["assistant-inside"]])
        #expect(model.turn(containingItem: "assistant-after") == nil)
    }

    @Test func replacedItemsJoinOnce() {
        let model = SessionModel()
        model.apply(.turnStarted(.user))
        model.apply(.thinking(id: "m#0", text: "a", durationMs: nil))
        model.apply(.thinking(id: "m#0", text: "ab", durationMs: nil))
        model.apply(.assistantText(messageID: "m#1", text: "x"))
        model.apply(.assistantText(messageID: "m#1", text: "xy"))
        model.apply(.toolCall(call("t1")))
        model.apply(.toolCall(call("t1", summary: "ls -la")))
        model.apply(.permissionDenied(toolCallID: "t1", toolName: "Bash", message: "no"))
        model.apply(.permissionDenied(toolCallID: "t1", toolName: "Bash", message: "still no"))
        #expect(model.turns.first?.itemIDs == ["thinking-m#0", "assistant-m#1", "tool-t1", "notice-denied-t1"])
    }

    @Test func joiningMessageKeepsFirstID() {
        let model = SessionModel()
        let u = UUID()
        let v = UUID()
        model.apply(.turnStarted(.user))
        model.apply(.userMessage(id: u, delivery: .started))
        model.apply(.userMessage(id: v, delivery: .started))
        #expect(model.turns.first?.userMessageID == u)
    }

    /// A message that joins a turn the agent started does not make it the user's; see implementation notes.
    @Test func agentTurnHasNoMessage() {
        let model = SessionModel()
        model.apply(.turnStarted(.agent))
        model.apply(.assistantText(messageID: "m#0", text: "task done"))
        model.apply(.userMessage(id: UUID(), delivery: .started))
        model.apply(.turnFinished(usage()))
        #expect(model.turns.first?.userMessageID == nil)
    }

    @Test func thinkingReplacesInPlace() {
        let model = SessionModel()
        model.apply(.thinking(id: "m#0", text: "first", durationMs: nil))
        model.apply(.assistantText(messageID: "m#1", text: "x"))
        model.apply(.thinking(id: "m#0", text: "first and more", durationMs: 1200))
        #expect(model.items == [
            .thinking(id: "m#0", text: "first and more", durationMs: 1200),
            .assistant(id: "m#1", text: "x"),
        ])
        #expect(model.items[0].id == "thinking-m#0")
    }

    @Test func aCommandsChangesJoinItsResult() {
        let model = SessionModel()
        let change = FileChange(path: "/p/a", isNewFile: false, isFromCommand: true, hunks: [],
                                lineCount: .totals(added: 5, removed: 2))
        model.apply(.turnStarted(.user))
        model.apply(.toolCall(ToolCall(id: "c", name: "Bash", kind: .command, summary: "x")))
        model.apply(.toolResult(ToolResult(toolCallID: "c", isError: false, text: "out")))
        model.apply(.commandChanges(toolCallID: "c", files: [change]))
        model.apply(.commandChanges(toolCallID: "c", files: [change]))
        #expect(model.stats.linesAdded == 5 && model.stats.linesRemoved == 2)
        guard case .tool(_, let result?) = model.items.last else { Issue.record("no result"); return }
        #expect(result.text == "out" && result.commandChanges == [change])

        model.apply(.toolCall(ToolCall(id: "d", name: "Bash", kind: .command, summary: "y")))
        model.apply(.toolResult(ToolResult(toolCallID: "d", isError: false, commandChanges: [change])))
        #expect(model.stats.linesAdded == 10 && model.stats.linesRemoved == 4)
    }

    @Test func scratchFilesDoNotCountInTheStats() {
        let model = SessionModel(folder: URL(fileURLWithPath: "/p"))
        func change(_ path: String, _ added: Int) -> FileChange {
            FileChange(path: path, isNewFile: false, hunks: [], lineCount: .totals(added: added, removed: 1))
        }
        model.apply(.turnStarted(.user))
        for (id, path) in [("a", "/p/a"), ("b", "/private/tmp/claude/scratchpad/b")] {
            model.apply(.toolCall(ToolCall(id: id, name: "Edit", kind: .edit, summary: "x")))
            model.apply(.toolResult(ToolResult(toolCallID: id, isError: false, fileChange: change(path, 5))))
        }
        #expect(model.stats.linesAdded == 5 && model.stats.linesRemoved == 1)
        model.apply(.commandChanges(toolCallID: "b", files: [change("/tmp/b", 40), change("/p/c", 2)]))
        model.apply(.commandChanges(toolCallID: "b", files: [change("/tmp/b", 90), change("/p/c", 3)]))
        #expect(model.stats.linesAdded == 8 && model.stats.linesRemoved == 2)
    }

    @Test func aSubagentsGitActionsJoinTheCallThatStartedIt() {
        let model = SessionModel()
        let call = ToolCall(id: "a", name: "Agent", kind: .subagent, summary: "x")
        model.apply(.turnStarted(.user))
        model.apply(.toolCall(call))
        model.apply(.gitActions(toolCallID: "a", [.committed]))
        model.apply(.toolCall(call))
        model.apply(.toolResult(ToolResult(toolCallID: "a", isError: false)))
        model.apply(.turnFinished(usage()))
        model.apply(.gitActions(toolCallID: "a", [.pushed(to: "main")]))
        model.apply(.gitActions(toolCallID: "unknown", [.committed]))
        guard case .tool(let shown, _?) = model.items.last else { Issue.record("no result"); return }
        #expect(shown.subagentGitActions == [.committed, .pushed(to: "main")])
        #expect(!model.isTurnRunning && model.items.count == 1)
    }

    @Test func aWorkTitleJoinsItsCallAndAddsNoItem() {
        let model = SessionModel()
        let call = ToolCall(id: "a", name: "screen.look", kind: .other, summary: "look")
        model.apply(.turnStarted(.user))
        model.apply(.toolCall(call))
        model.apply(.workTitle(toolCallID: "a", "Opened Calculator"))
        model.apply(.toolCall(call))
        model.apply(.toolResult(ToolResult(toolCallID: "a", isError: false)))
        model.apply(.workTitle(toolCallID: "unknown", "Nothing"))
        guard case .tool(let shown, _?) = model.items.last else { Issue.record("no result"); return }
        #expect(shown.workTitle == "Opened Calculator")
        #expect(model.items.count == 1)
    }

    @Test func toolResultCarriesFileChange() throws {
        let model = SessionModel()
        let change = edit("/p/a.swift", added: 2, removed: 1)
        let result = ToolResult(toolCallID: "e1", isError: false, text: nil, fileChange: change)
        model.apply(.toolCall(call("e1", name: "Edit", kind: .edit, summary: "/p/a.swift", filePath: "/p/a.swift")))
        model.apply(.toolResult(result))
        guard case .tool(_, let stored) = model.items[0] else { Issue.record("not tool"); return }
        #expect(stored == result)
        let file = try #require(stored?.fileChange)
        #expect(file.added == 2)
        #expect(file.removed == 1)
    }

    @Test func compactedBecomesNotice() {
        let model = SessionModel()
        model.apply(.turnStarted(.user))
        model.apply(.compacted)
        model.apply(.compacted)
        guard case .notice(_, .compacted, "Earlier messages were summarized.") = model.items.last else {
            Issue.record("not a compacted notice: \(String(describing: model.items.last))"); return
        }
        #expect(model.items.count == 2)
        #expect(model.items[0].id != model.items[1].id)
        #expect(model.turns.first?.itemIDs == model.items.map(\.id))
    }

    @Test func stoppedNoticeJoinsTheTurnItEnds() {
        let model = SessionModel()
        model.apply(.turnStarted(.user))
        model.apply(.assistantText(messageID: "m#0", text: "x"))
        model.apply(.turnFinished(usage(outcome: .interrupted)))
        #expect(model.turns.first?.itemIDs == model.items.map(\.id))
        #expect(model.turns.first?.outcome == .interrupted)
    }

    @Test func sessionEndClosesTheOpenTurn() {
        let model = SessionModel()
        model.apply(.turnStarted(.user))
        model.apply(.ended(exitCode: 0))
        model.apply(.assistantText(messageID: "late", text: "x"))
        #expect(model.turns.first?.itemIDs == [])
        #expect(model.turns.first?.outcome == nil)
    }

    @Test func loadHistoryLeavesNothingRunning() {
        let model = fixedClockModel()
        model.sessionID = "seeded"
        let u = UUID()
        model.loadHistory([
            .event(.turnStarted(.user)),
            .userMessage(UserMessage(id: u, text: "hi")),
            .event(.userMessage(id: u, delivery: .started)),
            .event(.assistantText(messageID: "m#0", text: "hello")),
            .event(.turnFinished(usage(input: 5, output: 7, ms: 900))),
            .event(.sessionStarted(id: "other", model: nil)),
            .event(.turnStarted(.user)),
            .event(.toolCall(call("t1"))),
            .event(.taskStarted(snapshot("t"))),
        ])
        #expect(model.items.first == .user(UserMessage(id: u, text: "hi")))
        #expect(model.isTurnRunning == false)
        #expect(model.tasks.map(\.status) == [.ended])
        #expect(model.hasEnded == false)
        #expect(model.isLive == false)
        #expect(model.stats == SessionStats(inputTokens: 5, outputTokens: 7, activeMs: 900))
        #expect(model.sessionID == "seeded")
        #expect(model.turns.map(\.userMessageID) == [u, nil])
        #expect(model.turns.map(\.itemIDs) == [["assistant-m#0"], ["tool-t1"]])

        model.apply(.assistantText(messageID: "live", text: "x"))
        #expect(model.turns.last?.itemIDs == ["tool-t1"])
    }

    @Test func longHistoryLoadsQuickly() {
        let (turnCount, toolsPerTurn) = (200, 30)
        var entries: [HistoryEntry] = []
        for turn in 0..<turnCount {
            let message = UUID()
            entries += [.userMessage(UserMessage(id: message, text: "go \(turn)")), .event(.turnStarted(.user)),
                        .event(.userMessage(id: message, delivery: .started))]
            for tool in 0..<toolsPerTurn {
                let id = "t\(turn)-\(tool)"
                let path = "/p/\(id).swift"
                entries += [
                    .event(.thinking(id: "k\(id)", text: "thinking", durationMs: nil)),
                    .event(.toolCall(call(id, name: "Edit", kind: .edit, summary: path, filePath: path))),
                    .event(.toolResult(ToolResult(toolCallID: id, isError: false,
                                                  fileChange: FileChange(path: path, isNewFile: false, hunks: [])))),
                    .event(.assistantText(messageID: "m\(id)", text: "done")),
                ]
            }
            entries.append(.event(.turnFinished(usage(ms: 10))))
        }
        let model = SessionModel()
        let start = ContinuousClock.now
        model.loadHistory(entries)
        let collected = model.turns.map { model.changedFiles(of: $0).count }
        let elapsed = ContinuousClock.now - start
        #expect(model.items.count == turnCount * (1 + 3 * toolsPerTurn))
        #expect(model.items.allSatisfy { if case .tool(_, nil) = $0 { false } else { true } })
        #expect(collected == Array(repeating: toolsPerTurn, count: turnCount))
        #expect(elapsed < .seconds(1), "\(elapsed)")
    }

    @Test func loadHistoryKeepsTheError() {
        let model = SessionModel()
        model.apply(.failure(message: "kept"))
        model.loadHistory([.userMessage(UserMessage(id: UUID(), text: "hi"))])
        #expect(model.lastError == "kept")
    }

    @Test func contextUsageEventIsKept() {
        let usage = ContextUsage(usedTokens: 21545, windowTokens: 258400)
        let live = SessionModel()
        #expect(live.contextUsage == nil)
        live.apply(.contextUsage(usage))
        #expect(live.contextUsage == usage)
        live.loadHistory([.userMessage(UserMessage(id: UUID(), text: "hi"))])
        #expect(live.contextUsage == usage)

        let loaded = SessionModel()
        loaded.loadHistory([.userMessage(UserMessage(id: UUID(), text: "hi")), .event(.contextUsage(usage))])
        #expect(loaded.contextUsage == usage)
    }

    // MARK: Catalog, fast mode, folders and command output

    @Test func catalogEventIsKept() {
        let model = SessionModel()
        let option = ModelOption(id: "opus", displayName: "Opus 5.5", summary: nil, resolvedID: "claude-opus-5-5",
                                 effortLevels: ["low", "high"], supportsFast: true, isRecommended: true)
        let catalog = EngineCatalog(current: [option], more: [],
                                    commands: [SlashCommand(name: "context", summary: "Show context",
                                                            argumentHint: nil, aliases: [], isAvailable: true)])
        model.apply(.catalog(catalog))
        #expect(model.catalog == catalog)
    }

    @Test func catalogWithoutModelsKeepsTheKnownOnes() {
        func command(_ name: String) -> SlashCommand {
            SlashCommand(name: name, summary: "", argumentHint: nil, aliases: [], isAvailable: true)
        }
        func option(_ id: String) -> ModelOption {
            ModelOption(id: id, displayName: id, summary: nil, resolvedID: nil, effortLevels: [], supportsFast: false,
                        isRecommended: false)
        }
        let mode = PermissionModeOption(id: "plan", name: "Plan", summary: "")
        let model = SessionModel()
        let commandsOnly = EngineCatalog(current: [], more: [], commands: [command("new")])
        model.apply(.catalog(commandsOnly))
        #expect(model.catalog == commandsOnly)

        model.apply(.catalog(EngineCatalog(current: [option("a")], more: [option("b")], commands: [command("old")],
                                           permissionModes: [mode])))
        model.apply(.catalog(commandsOnly))
        #expect(model.catalog == EngineCatalog(current: [option("a")], more: [option("b")], commands: [command("new")],
                                               permissionModes: [mode]))

        model.apply(.catalog(EngineCatalog(current: [option("c")], more: [], commands: [])))
        #expect(model.catalog?.current.map(\.id) == ["c"])
        #expect(model.catalog?.more.isEmpty == true)
    }

    @Test func fastModeChangeIsKept() {
        let model = SessionModel()
        model.apply(.fastModeChanged(isOn: true, unavailableReason: nil))
        #expect(model.fastMode == true)
        #expect(model.fastUnavailableReason == nil)
        model.apply(.fastModeChanged(isOn: false, unavailableReason: "Not on this plan"))
        #expect(model.fastMode == false)
        #expect(model.fastUnavailableReason == "Not on this plan")
    }

    @Test func extraFoldersChangeIsKept() {
        let model = SessionModel()
        let folders = [URL(fileURLWithPath: "/tmp/a"), URL(fileURLWithPath: "/tmp/b")]
        model.apply(.extraFoldersChanged(folders))
        #expect(model.extraFolders == folders)
        model.apply(.extraFoldersChanged([]))
        #expect(model.extraFolders.isEmpty)
    }

    @Test func commandOutputJoinsTheOpenTurn() throws {
        let model = SessionModel()
        model.apply(.turnStarted(.user))
        model.apply(.commandOutput(id: "c1", text: "Context usage"))
        #expect(model.items == [.commandOutput(id: "c1", text: "Context usage")])
        #expect(model.items[0].id == "command-c1")
        let turn = try #require(model.turns.first)
        #expect(turn.itemIDs == ["command-c1"])
    }

    @Test func commandOutputReplacesByID() throws {
        let model = SessionModel()
        model.apply(.turnStarted(.user))
        model.apply(.commandOutput(id: "c1", text: "first"))
        model.apply(.commandOutput(id: "c1", text: "second"))
        model.apply(.commandOutput(id: "c2", text: "other"))
        #expect(model.items == [.commandOutput(id: "c1", text: "second"), .commandOutput(id: "c2", text: "other")])
        let turn = try #require(model.turns.first)
        #expect(turn.itemIDs == ["command-c1", "command-c2"])
    }

    @Test func userMessageKeepsAttachments() {
        let model = SessionModel()
        let image = Attachment(id: UUID(), kind: .image, name: "shot.png", mediaType: "image/png",
                               fileURL: URL(fileURLWithPath: "/tmp/shot.png"), data: Data([1, 2, 3]))
        let message = UserMessage(id: UUID(), text: "look", attachments: [image], isCommand: false)
        model.recordUserMessage(message)
        #expect(model.items == [.user(message)])
        guard case .user(let recorded) = model.items[0] else { Issue.record("not user"); return }
        #expect(recorded.attachments == [image])
        #expect(model.items[0].id == message.id.uuidString)
    }

    @Test func seedTakesFastAndFolders() {
        let model = SessionModel()
        let folders = [URL(fileURLWithPath: "/tmp/extra")]
        var request = SessionRequest(folder: URL(fileURLWithPath: "/tmp/project"), model: "opus", effort: "high",
                                     permissionMode: "plan")
        request.fastMode = true
        request.extraFolders = folders
        model.seed(request)
        #expect(model.model == "opus")
        #expect(model.effort == "high")
        #expect(model.permissionMode == "plan")
        #expect(model.fastMode == true)
        #expect(model.extraFolders == folders)
    }

    // MARK: Activity

    @Test func taskProgressSetsActivityAndOutput() {
        let model = SessionModel()
        let url = URL(fileURLWithPath: "/tmp/agent.jsonl")
        model.apply(.taskStarted(snapshot("a1", kind: .subagent)))
        model.apply(.taskProgress(TaskProgress(id: "a1", activity: "Reading a.swift", output: .transcript(url))))
        #expect(model.tasks[0].activity == "Reading a.swift")
        #expect(model.tasks[0].output == .transcript(url))
        model.apply(.taskProgress(TaskProgress(id: "a1", activity: nil, output: nil)))
        #expect(model.tasks[0].activity == "Reading a.swift")
        #expect(model.tasks[0].output == .transcript(url))
        model.apply(.taskProgress(TaskProgress(id: "a1", activity: "Editing b.swift", output: nil)))
        #expect(model.tasks[0].activity == "Editing b.swift")
    }

    @Test func taskProgressForUnseenTaskAddsNoRow() {
        let model = SessionModel()
        model.apply(.taskProgress(TaskProgress(id: "x", activity: "Working", output: nil)))
        #expect(model.tasks.isEmpty)
    }

    @Test func stopEndsRowOnlyFromTaskEvents() {
        let model = fixedClockModel()
        model.apply(.taskStarted(snapshot("b1")))
        model.noteStopRequested(taskID: "b1")
        #expect(model.tasks[0].status == .running)
        #expect(model.runningTasks.map(\.id) == ["b1"])
        let end = Date(timeIntervalSince1970: 50)
        model.apply(.taskUpdated(id: "b1", status: .stopped, endedAt: end))
        #expect(model.tasks[0].status == .stopped)
        #expect(model.tasks[0].endedAt == end)
        #expect(model.runningTasks.isEmpty)
    }

    @Test func foregroundTaskIsNotEndedByList() {
        let model = SessionModel()
        model.apply(.taskStarted(snapshot("f1", kind: .subagent, isBackground: false)))
        model.apply(.runningTasks([]))
        model.apply(.runningTasks([snapshot("b1")]))
        model.apply(.runningTasks([]))
        #expect(model.tasks.first { $0.id == "f1" }?.status == .running)
        #expect(model.tasks.first { $0.id == "f1" }?.isBackground == false)
        #expect(model.tasks.first { $0.id == "b1" }?.status == .ended)
    }

    @Test func checklistEventReplacesChecklist() {
        let model = SessionModel()
        #expect(model.checklist == nil)
        let first = Checklist(items: [
            ChecklistItem(id: "1", title: "Read", activeTitle: "Reading", status: .active, owner: nil, blockedBy: []),
            ChecklistItem(id: "2", title: "Write", activeTitle: nil, status: .pending, owner: "agent",
                          blockedBy: ["1"]),
        ], updatedAt: Self.fixedNow)
        model.apply(.checklist(first))
        #expect(model.checklist == first)
        let second = Checklist(items: [
            ChecklistItem(id: "2", title: "Write", activeTitle: nil, status: .other("blocked"), owner: nil,
                          blockedBy: []),
        ], updatedAt: nil)
        model.apply(.checklist(second))
        #expect(model.checklist == second)
    }

    @Test func emptyChecklistIsKept() {
        let model = SessionModel()
        model.apply(.checklist(Checklist(items: [], updatedAt: Self.fixedNow)))
        #expect(model.checklist == Checklist(items: [], updatedAt: Self.fixedNow))
    }

    @Test func historyStatsSurviveLoad() {
        let model = SessionModel()
        model.loadHistory([
            .event(.turnStarted(.user)),
            .event(.turnFinished(usage(input: 10, output: 20, cacheCreation: 30, cacheRead: 40, ms: 1000))),
            .event(.turnStarted(.user)),
            .event(.turnFinished(usage(input: 1, output: 2, cacheCreation: 3, cacheRead: 4, ms: 500))),
        ])
        #expect(model.stats.totalTokens == 110)
        #expect(model.stats.activeMs == 1500)
        #expect(model.stats.tokensKnown)

        let partial = SessionModel()
        partial.loadHistory([
            .event(.turnStarted(.user)),
            .event(.turnFinished(usage(input: 10, output: 20, cacheCreation: 30, cacheRead: 40, ms: 1000))),
            .event(.turnStarted(.user)),
            .event(.turnFinished(TurnUsage(inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0,
                                           cacheReadTokens: 0, durationMs: 500, outcome: .completed,
                                           tokensKnown: false))),
        ])
        #expect(partial.stats.tokensKnown == false)
        #expect(partial.stats.totalTokens == 100)
        #expect(partial.stats.activeMs == 1500)
    }

    @Test func linesCountEachToolResultOnce() {
        let change = FileChange(path: "/p/a.swift", isNewFile: false, hunks: [
            DiffHunk(oldStart: 1, oldLines: 2, newStart: 1, newLines: 4, lines: [
                DiffLine(kind: .context, text: "a"),
                DiffLine(kind: .removed, text: "b"),
                DiffLine(kind: .added, text: "c"),
                DiffLine(kind: .added, text: "d"),
                DiffLine(kind: .added, text: "e"),
            ]),
        ])
        let events: [EngineEvent] = [
            .turnStarted(.user),
            .toolCall(call("e1", name: "Edit", kind: .edit, summary: "/p/a.swift", filePath: "/p/a.swift")),
            .toolResult(ToolResult(toolCallID: "e1", isError: false, fileChange: change)),
            .toolResult(ToolResult(toolCallID: "e1", isError: false, fileChange: change)),
            .toolResult(ToolResult(toolCallID: "unknown", isError: false, fileChange: change)),
            .turnFinished(usage(ms: 10)),
        ]
        let live = SessionModel()
        events.forEach(live.apply)
        #expect(live.stats.linesAdded == 3)
        #expect(live.stats.linesRemoved == 1)

        let history = SessionModel()
        history.loadHistory(events.map { .event($0) })
        #expect(history.stats.linesAdded == 3)
        #expect(history.stats.linesRemoved == 1)
    }

    @Test func runningWorkCountsForegroundSubagentOnce() {
        let foreground = SessionModel()
        foreground.apply(.turnStarted(.user))
        foreground.apply(.taskStarted(snapshot("a1", kind: .subagent, isBackground: false)))
        #expect(foreground.runningWorkCount == 1)

        let background = SessionModel()
        background.apply(.turnStarted(.user))
        background.apply(.taskStarted(snapshot("b1")))
        #expect(background.runningWorkCount == 2)

        let idle = SessionModel()
        idle.apply(.taskStarted(snapshot("b1")))
        #expect(idle.runningWorkCount == 1)
        #expect(SessionModel().runningWorkCount == 0)
    }

    @Test func restoreTasksAddsMissingAndEndsRunning() {
        let model = fixedClockModel()
        model.apply(.taskStarted(snapshot("b", description: "present")))
        let present = model.tasks[0]
        let end = Date(timeIntervalSince1970: 70)
        model.restoreTasks([
            TaskItem(id: "a", kind: .command, description: "saved a", status: .running, endedAt: nil,
                     isBackground: true, activity: "x"),
            TaskItem(id: "b", kind: .command, description: "saved b", status: .completed, endedAt: end),
            TaskItem(id: "c", kind: .subagent, description: "saved c", status: .running, endedAt: end),
        ])
        #expect(model.tasks.map(\.id) == ["b", "a", "c"])
        #expect(model.tasks[0] == present)
        #expect(model.tasks[1].status == .ended)
        #expect(model.tasks[1].endedAt == nil)
        #expect(model.tasks[1].activity == "x")
        #expect(model.tasks[2].status == .ended)
        #expect(model.tasks[2].endedAt == end)
    }

    @Test func aTaskThatSaysNothingNewNotifiesNobody() {
        let model = SessionModel()
        let snapshot = TaskSnapshot(id: "t", kind: .subagent, description: "Look", toolCallID: nil, startedAt: nil,
                                    isBackground: true, canStop: true)
        model.apply(.taskStarted(snapshot))
        model.apply(.taskProgress(TaskProgress(id: "t", activity: "Read", output: nil)))
        let changes = Mutex(0)
        withObservationTracking { _ = model.tasks } onChange: { changes.withLock { $0 += 1 } }
        model.apply(.taskStarted(snapshot))
        model.apply(.taskProgress(TaskProgress(id: "t", activity: "Read", output: nil)))
        #expect(changes.withLock { $0 } == 0)
        model.apply(.taskProgress(TaskProgress(id: "t", activity: "Edit", output: nil)))
        #expect(changes.withLock { $0 } == 1)
        #expect(model.tasks.first?.activity == "Edit")
    }
}
