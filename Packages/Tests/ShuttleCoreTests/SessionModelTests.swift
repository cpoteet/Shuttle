import Foundation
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
                        kind: .tool(name: name, summary: "ls", detail: nil, canAllowForSession: false))
    }

    private func snapshot(_ id: String, kind: TaskKind = .command, description: String = "d",
                          toolCallID: String? = nil) -> TaskSnapshot {
        TaskSnapshot(id: id, kind: kind, description: description, toolCallID: toolCallID, startedAt: nil)
    }

    private nonisolated static let fixedNow = Date(timeIntervalSince1970: 1_000)

    private func fixedClockModel() -> SessionModel {
        SessionModel(now: { Self.fixedNow })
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
        model.apply(.toolCall(id: "c1", name: "Bash", summary: "ls"))
        model.apply(.toolCall(id: "c1", name: "Bash", summary: "ls -la"))
        #expect(model.items.count == 1)
        model.apply(.toolResult(toolCallID: "c1", isError: true))
        guard case .tool(_, _, let summary, let isError) = model.items[0] else { Issue.record("not tool"); return }
        #expect(summary == "ls -la")
        #expect(isError == true)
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

    @Test func planUsageReplaces() {
        let model = SessionModel()
        model.apply(.planUsage([UsageWindow(name: "five_hour", fraction: 0.1, resetsAt: nil)]))
        let second = [UsageWindow(name: "five_hour", fraction: 0.5, resetsAt: nil),
                      UsageWindow(name: "seven_day", fraction: 0.2, resetsAt: nil)]
        model.apply(.planUsage(second))
        #expect(model.usage == second)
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
        model.recordUserMessage("hi", id: id)
        #expect(model.items == [.user(id: id, text: "hi")])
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
        model.recordUserMessage("again", id: id)
        #expect(model.lastError == nil)
        #expect(model.items == [.user(id: id, text: "again")])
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
        model.seed(model: "opus", effort: "high", permissionMode: "auto")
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
}
