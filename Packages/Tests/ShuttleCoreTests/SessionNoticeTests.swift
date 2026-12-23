import Foundation
import Testing
@testable import ShuttleCore

@MainActor
struct SessionNoticeTests {
    private func liveController(history: [HistoryEntry] = [],
                                request: SessionRequest = SessionRequest(folder: suspendFolder))
        async -> (SessionController, SuspendFakeSession, NoticeLog) {
        let engine = SuspendFakeEngine(history: history) { _ in
            SuspendFakeSession(emitting: [.sessionStarted(id: "s1", model: nil)])
        }
        let controller = SessionController(engine: engine, request: request)
        let log = NoticeLog()
        controller.onNotice = { log.notices.append($0) }
        await controller.start()
        await waitFor { controller.model.isLive }
        return (controller, engine.sessions[0], log)
    }

    private func question(_ id: String) -> ApprovalRequest {
        ApprovalRequest(id: id, toolCallID: nil, kind: .questions([
            AgentQuestion(question: "Which?", header: "Pick", options: [], allowsMultiple: false),
        ]))
    }

    private func tool(_ id: String) -> ApprovalRequest {
        ApprovalRequest(id: id, toolCallID: nil,
                        kind: .tool(name: "Run", summary: "ls", detail: nil, sessionRule: nil, switchMode: nil))
    }

    @Test func noticesForReplyTaskAndApproval() async {
        let (controller, session, log) = await liveController()
        session.emit(.turnStarted(.user))
        session.emit(finished(.completed))
        session.emit(.turnStarted(.user))
        session.emit(finished(.failed(message: "Overloaded")))
        session.emit(backgroundTask("t1", "Build the app"))
        session.emit(.taskFinished(id: "t1", status: .completed, outputFile: nil, summary: nil))
        session.emit(backgroundTask("t2", "Run the linter"))
        session.emit(.taskUpdated(id: "t2", status: .failed, endedAt: nil))
        session.emit(.approvalRequested(tool("a1")))
        session.emit(.approvalRequested(tool("a1")))
        session.emit(.approvalRequested(question("q1")))
        session.emit(.approvalRequested(ApprovalRequest(id: "p1", toolCallID: nil,
                                                        kind: .plan(text: "Plan", approvals: []))))
        await waitFor { log.notices.count >= 7 }
        try? await Task.sleep(for: .milliseconds(20))
        #expect(log.notices == [
            .replyFinished(failed: false, followsTask: false),
            .replyFinished(failed: true, followsTask: false),
            .taskFinished(title: "Build the app", failed: false),
            .taskFinished(title: "Run the linter", failed: true),
            .waiting(isQuestion: false),
            .waiting(isQuestion: true),
            .waiting(isQuestion: false),
        ])
        await controller.close()
    }

    private static func taskEnded(_ id: String, _ status: TaskStatus = .completed) -> EngineEvent {
        .taskFinished(id: id, status: status, outputFile: nil, summary: nil)
    }

    @Test func followUpReplyIsMarked() async {
        let (controller, session, log) = await liveController()
        session.emit(.turnStarted(.user))
        session.emit(backgroundTask("t1", "Build the app"))
        session.emit(finished(.completed))
        session.emit(Self.taskEnded("t1"))
        session.emit(.turnStarted(.agent))
        session.emit(finished(.completed))
        await waitFor { log.notices.count == 3 }
        #expect(log.notices == [
            .replyFinished(failed: false, followsTask: false),
            .taskFinished(title: "Build the app", failed: false),
            .replyFinished(failed: false, followsTask: true),
        ])
        await controller.close()
    }

    @Test func twoTasksTwoFollowUps() async {
        let (controller, session, log) = await liveController()
        session.emit(.turnStarted(.user))
        session.emit(backgroundTask("t1", "Build"))
        session.emit(backgroundTask("t2", "Lint"))
        session.emit(finished(.completed))
        session.emit(Self.taskEnded("t1"))
        session.emit(Self.taskEnded("t2", .failed))
        session.emit(.turnStarted(.agent))
        session.emit(finished(.completed))
        session.emit(.turnStarted(.agent))
        session.emit(finished(.failed(message: "Overloaded")))
        await waitFor { log.notices.count == 5 }
        #expect(log.notices.suffix(2) == [.replyFinished(failed: false, followsTask: true),
                                          .replyFinished(failed: true, followsTask: true)])
        await controller.close()
    }

    @Test func nextUserTurnClearsTheMark() async {
        let (controller, session, log) = await liveController()
        session.emit(backgroundTask("t1", "Build"))
        session.emit(Self.taskEnded("t1"))
        session.emit(.turnStarted(.user))
        session.emit(finished(.completed))
        session.emit(.turnStarted(.agent))
        session.emit(finished(.completed))
        await waitFor { log.notices.count == 3 }
        #expect(log.notices == [
            .taskFinished(title: "Build", failed: false),
            .replyFinished(failed: false, followsTask: false),
            .replyFinished(failed: false, followsTask: false),
        ])
        await controller.close()
    }

    @Test func userMessageJoiningAFollowUpClearsTheMark() async {
        let (controller, session, log) = await liveController()
        session.emit(backgroundTask("t1", "Build"))
        session.emit(backgroundTask("t2", "Lint"))
        session.emit(Self.taskEnded("t1"))
        session.emit(.turnStarted(.agent))
        session.emit(.userMessage(id: UUID(), delivery: .queued))
        session.emit(.userMessage(id: UUID(), delivery: .started))
        session.emit(finished(.completed))
        session.emit(.turnStarted(.agent))
        session.emit(finished(.completed))
        await waitFor { log.notices.count == 3 }
        #expect(log.notices.suffix(2) == [.replyFinished(failed: false, followsTask: false),
                                          .replyFinished(failed: false, followsTask: false)])

        session.emit(.turnStarted(.agent))
        session.emit(.userMessage(id: UUID(), delivery: .started))
        session.emit(Self.taskEnded("t2"))
        session.emit(finished(.completed))
        session.emit(.turnStarted(.agent))
        session.emit(finished(.completed))
        await waitFor { log.notices.count == 6 }
        #expect(log.notices.suffix(3) == [.taskFinished(title: "Lint", failed: false),
                                          .replyFinished(failed: false, followsTask: false),
                                          .replyFinished(failed: false, followsTask: true)])
        await controller.close()
    }

    @Test func queuedUserMessageKeepsTheMark() async {
        let (controller, session, log) = await liveController()
        session.emit(backgroundTask("t1", "Build"))
        session.emit(Self.taskEnded("t1"))
        session.emit(.turnStarted(.agent))
        session.emit(.userMessage(id: UUID(), delivery: .queued))
        session.emit(finished(.completed))
        await waitFor { log.notices.count == 2 }
        #expect(log.notices.last == .replyFinished(failed: false, followsTask: true))
        await controller.close()
    }

    @Test func taskEndingInAUserTurnLeavesItsReplyUnmarked() async {
        let (controller, session, log) = await liveController()
        session.emit(.turnStarted(.user))
        session.emit(backgroundTask("t1", "Build"))
        session.emit(Self.taskEnded("t1"))
        session.emit(finished(.completed))
        await waitFor { log.notices.count == 2 }
        #expect(log.notices.last == .replyFinished(failed: false, followsTask: false))
        await controller.close()
    }

    @Test func stoppedTaskFollowUpIsNotMarked() async {
        let (controller, session, log) = await liveController()
        session.emit(.turnStarted(.user))
        session.emit(backgroundTask("t1", "Serve"))
        session.emit(finished(.completed))
        await waitFor { log.notices.count == 1 }
        await controller.stopTask(id: "t1")
        session.emit(Self.taskEnded("t1", .stopped))
        session.emit(.turnStarted(.agent))
        session.emit(finished(.completed))
        await waitFor { log.notices.count == 2 }
        #expect(log.notices == [.replyFinished(failed: false, followsTask: false),
                                .replyFinished(failed: false, followsTask: false)])
        await controller.close()
    }

    @Test func choicesDecide() {
        let both = NoticeChoices()
        let repliesOnly = NoticeChoices(replies: true, tasks: false)
        let tasksOnly = NoticeChoices(replies: false, tasks: true)
        let neither = NoticeChoices(replies: false, tasks: false)
        #expect(both == NoticeChoices(replies: true, tasks: true))
        let table: [(SessionNotice, both: Bool, repliesOnly: Bool, tasksOnly: Bool)] = [
            (.taskFinished(title: "Build", failed: false), true, false, true),
            (.taskFinished(title: "Build", failed: true), true, false, true),
            (.waiting(isQuestion: false), true, false, true),
            (.waiting(isQuestion: true), true, false, true),
            (.replyFinished(failed: false, followsTask: false), true, true, false),
            (.replyFinished(failed: true, followsTask: false), true, true, false),
            (.replyFinished(failed: false, followsTask: true), false, true, false),
            (.replyFinished(failed: true, followsTask: true), true, true, true),
        ]
        for row in table {
            #expect(both.wants(row.0) == row.both, "both: \(row.0)")
            #expect(repliesOnly.wants(row.0) == row.repliesOnly, "replies: \(row.0)")
            #expect(tasksOnly.wants(row.0) == row.tasksOnly, "tasks: \(row.0)")
            #expect(!neither.wants(row.0), "neither: \(row.0)")
        }
    }

    // MARK: - What is posted

    private static func event(_ notice: SessionNotice, session: String = "s1") -> SessionNoticeEvent {
        SessionNoticeEvent(ref: SessionRef(engine: .fake, sessionID: session, projectID: projectID),
                           sessionTitle: "Title", agentName: "Agent", notice: notice)
    }

    private static let projectID = UUID()
    private static let task = SessionNotice.taskFinished(title: "Build", failed: false)
    private static let followUp = SessionNotice.replyFinished(failed: false, followsTask: true)
    private static let reply = SessionNotice.replyFinished(failed: false, followsTask: false)

    @Test func nothingIsPostedWhileTheAppIsInFront() {
        let gate = NoticeGate()
        for notice in [Self.task, Self.followUp, Self.reply, .waiting(isQuestion: false)] {
            #expect(!gate.posts(Self.event(notice), isAppActive: true, choices: NoticeChoices()))
        }
    }

    @Test func aFollowUpToAnUnseenTaskIsPosted() {
        let gate = NoticeGate()
        func posts(_ notice: SessionNotice, active: Bool = false, session: String = "s1") -> Bool {
            gate.posts(Self.event(notice, session: session), isAppActive: active, choices: NoticeChoices())
        }
        #expect(posts(Self.task) && !posts(Self.followUp))

        #expect(!posts(Self.task, active: true))
        #expect(!posts(Self.followUp, session: "s2"))
        #expect(posts(Self.followUp))
        #expect(!posts(Self.followUp))

        #expect(!posts(Self.task, active: true) && !posts(Self.task, active: true))
        #expect(posts(Self.followUp) && posts(Self.followUp) && !posts(Self.followUp))
    }

    @Test func aFollowUpSeenInTheAppUsesUpItsTask() {
        let gate = NoticeGate()
        let choices = NoticeChoices()
        _ = gate.posts(Self.event(Self.task), isAppActive: true, choices: choices)
        _ = gate.posts(Self.event(Self.followUp), isAppActive: true, choices: choices)
        #expect(!gate.posts(Self.event(Self.followUp), isAppActive: false, choices: choices))
    }

    /// The task can end during the user's own turn, and its follow-up comes after that.
    @Test func anOrdinaryReplyKeepsUnseenTasks() {
        let gate = NoticeGate()
        let choices = NoticeChoices()
        _ = gate.posts(Self.event(Self.task), isAppActive: true, choices: choices)
        #expect(!gate.posts(Self.event(Self.reply), isAppActive: true, choices: choices))
        #expect(gate.posts(Self.event(Self.reply), isAppActive: false, choices: choices))
        #expect(gate.posts(Self.event(Self.followUp), isAppActive: false, choices: choices))
        #expect(!gate.posts(Self.event(Self.followUp), isAppActive: false, choices: choices))
    }

    @Test func theSwitchesStillDecideAnUnseenTasksFollowUp() {
        let failed = SessionNotice.replyFinished(failed: true, followsTask: true)
        for (choices, completed) in [(NoticeChoices(replies: true, tasks: false), true),
                                     (NoticeChoices(replies: false, tasks: true), false)] {
            for (notice, expected) in [(Self.followUp, completed), (failed, true)] {
                let gate = NoticeGate()
                _ = gate.posts(Self.event(Self.task), isAppActive: true, choices: choices)
                #expect(gate.posts(Self.event(notice), isAppActive: false, choices: choices) == expected)
            }
        }
    }

    @Test func taskUpdatedThenFinishedNotifiesOnce() async {
        let (controller, session, log) = await liveController()
        session.emit(backgroundTask("t1", "Build the app"))
        session.emit(.taskUpdated(id: "t1", status: .completed, endedAt: nil))
        session.emit(.taskFinished(id: "t1", status: .completed, outputFile: nil, summary: "ok"))
        await waitFor { controller.model.tasks.first?.summary == "ok" }
        #expect(log.notices == [.taskFinished(title: "Build the app", failed: false)])
        await controller.close()
    }

    @Test func approvalSeenAgainAfterAnswerGivesNoNotice() async {
        let (controller, session, log) = await liveController()
        session.emit(.approvalRequested(tool("a1")))
        await waitFor { log.notices.count == 1 }
        await controller.respond(to: "a1", with: .allow)
        session.emit(.approvalRequested(tool("a1")))
        session.emit(.approvalRequested(tool("a2")))
        await waitFor { log.notices.count == 2 }
        try? await Task.sleep(for: .milliseconds(20))
        #expect(log.notices == [.waiting(isQuestion: false), .waiting(isQuestion: false)])
        await controller.close()
    }

    @Test func approvalIDAfterResumeNotifiesAgain() async {
        let engine = SuspendFakeEngine { _ in SuspendFakeSession(emitting: [.sessionStarted(id: "s1", model: nil)]) }
        let controller = SessionController(engine: engine, request: SessionRequest(folder: suspendFolder))
        let log = NoticeLog()
        controller.onNotice = { log.notices.append($0) }
        await controller.start()
        engine.sessions[0].emit(.approvalRequested(tool("a1")))
        await waitFor { log.notices.count == 1 }
        await controller.respond(to: "a1", with: .allow)
        #expect(await controller.suspend())
        await controller.send("again")
        let resumed = engine.sessions[1]
        resumed.emit(.turnStarted(.user))
        resumed.emit(.approvalRequested(tool("a1")))
        await waitFor { log.notices.count == 2 }
        #expect(log.notices == [.waiting(isQuestion: false), .waiting(isQuestion: false)])
        await controller.close()
    }

    @Test func noNoticeForInterruptStopOrSuspend() async {
        let (controller, session, log) = await liveController()
        session.emit(.turnStarted(.user))
        session.emit(.taskStarted(TaskSnapshot(id: "fg", kind: .subagent, description: "Explore", toolCallID: "c1",
                                               startedAt: nil, isBackground: false)))
        session.emit(.taskFinished(id: "fg", status: .completed, outputFile: nil, summary: "done"))
        session.emit(finished(.interrupted))
        session.emit(backgroundTask("t1", "Watch"))
        session.emit(.taskFinished(id: "t1", status: .stopped, outputFile: nil, summary: nil))
        session.emit(backgroundTask("t2", "Serve"))
        session.emit(.runningTasks([TaskSnapshot(id: "t2", kind: .command, description: "Serve", toolCallID: nil,
                                                 startedAt: nil)]))
        session.emit(.runningTasks([]))
        session.emit(backgroundTask("t3", "Tail"))
        session.emit(.taskUpdated(id: "unseen", status: .completed, endedAt: nil))
        await waitFor { controller.model.tasks.count == 5 }
        await controller.stopTask(id: "t3")
        session.emit(.taskFinished(id: "t3", status: .failed, outputFile: nil, summary: nil))
        await waitFor { controller.model.tasks.first { $0.id == "t3" }?.status == .failed }
        #expect(controller.model.tasks.first { $0.id == "t2" }?.status == .ended)
        #expect(controller.model.tasks.first { $0.id == "fg" }?.status == .completed)

        var turnEnds = 0
        controller.onTurnEnded = { turnEnds += 1 }
        #expect(await controller.suspend())
        try? await Task.sleep(for: .milliseconds(20))
        #expect(log.notices.isEmpty)
        #expect(turnEnds == 0)
    }

    @Test(arguments: [true, false]) func anAgentThatDiesMidReplyGivesAnErrorNotice(saysSo: Bool) async {
        let (controller, session, log) = await liveController()
        session.emit(.turnStarted(.user))
        await waitFor { controller.model.isTurnRunning }
        if saysSo { session.emit(.ended(exitCode: 1)) } else { session.finishEvents() }
        await waitFor { !controller.model.isTurnRunning && !log.notices.isEmpty }
        #expect(log.notices == [.replyFinished(failed: true, followsTask: false)])
        await controller.close()
    }

    @Test func anAgentThatDiesWithABackgroundTaskGivesAnErrorNotice() async {
        let (controller, session, log) = await liveController()
        session.emit(.turnStarted(.user))
        session.emit(backgroundTask("t1", "Build"))
        session.emit(finished(.completed))
        session.emit(.ended(exitCode: 1))
        await waitFor { log.notices.count == 2 }
        #expect(log.notices == [.replyFinished(failed: false, followsTask: false),
                                .replyFinished(failed: true, followsTask: false)])
        await controller.close()
    }

    @Test func aMessageThatNeverReachesTheAgentGivesAnErrorNotice() async {
        let engine = SuspendFakeEngine(openError: { _ in CocoaError(.fileNoSuchFile) })
        let unopened = SessionController(engine: engine, request: SessionRequest(folder: suspendFolder))
        let log = NoticeLog()
        unopened.onNotice = { log.notices.append($0) }
        await unopened.send("Hello")
        await waitFor { !log.notices.isEmpty }
        #expect(log.notices == [.replyFinished(failed: true, followsTask: false)])

        let refusing = SuspendFakeEngine { _ in
            SuspendFakeSession(emitting: [.sessionStarted(id: "s1", model: nil)],
                               sendError: CocoaError(.fileNoSuchFile))
        }
        let rejected = SessionController(engine: refusing, request: SessionRequest(folder: suspendFolder))
        let second = NoticeLog()
        rejected.onNotice = { second.notices.append($0) }
        await rejected.start()
        await rejected.send("Hello")
        await waitFor { !second.notices.isEmpty }
        #expect(second.notices == [.replyFinished(failed: true, followsTask: false)])
        await rejected.close()
    }

    @Test func anOpenThatFailsWithoutAMessageGivesNoNotice() async {
        let engine = SuspendFakeEngine(openError: { _ in CocoaError(.fileNoSuchFile) })
        let controller = SessionController(engine: engine, request: SessionRequest(folder: suspendFolder))
        let log = NoticeLog()
        controller.onNotice = { log.notices.append($0) }
        await controller.start()
        #expect(controller.model.lastError != nil)
        #expect(log.notices.isEmpty)
    }

    @Test func aCloseMidReplyGivesNoNotice() async {
        let (controller, session, log) = await liveController()
        session.emit(.turnStarted(.user))
        await waitFor { controller.model.isTurnRunning }
        await controller.close()
        await waitFor { !controller.model.isTurnRunning }
        #expect(!controller.model.isTurnRunning)
        #expect(log.notices.isEmpty)
    }

    @Test func aReportedFailureThenAnExitNotifiesOnce() async {
        let (controller, session, log) = await liveController()
        session.emit(.turnStarted(.user))
        session.emit(finished(.failed(message: "Overloaded")))
        session.emit(.ended(exitCode: 1))
        await waitFor { controller.model.hasEnded }
        #expect(log.notices == [.replyFinished(failed: true, followsTask: false)])
        await controller.close()
    }

    @Test func turnStartedIsReportedOncePerTurn() async {
        let (controller, session, _) = await liveController()
        var starts = 0
        controller.onTurnStarted = { starts += 1 }
        session.emit(.turnStarted(.user))
        session.emit(.assistantText(messageID: "m1", text: "Hi"))
        session.emit(finished(.completed))
        session.emit(.turnStarted(.agent))
        session.emit(finished(.completed))
        await waitFor { controller.model.turns.count == 2 && !controller.model.isTurnRunning }
        #expect(starts == 2)
        await controller.close()
    }

    @Test func historyLoadGivesNoNotices() async {
        let history: [HistoryEntry] = [
            .userMessage(UserMessage(id: UUID(), text: "hi", attachments: [], isCommand: false)),
            .event(.turnStarted(.user)),
            .event(.approvalRequested(tool("a1"))),
            .event(backgroundTask("t1", "Build")),
            .event(.taskFinished(id: "t1", status: .completed, outputFile: nil, summary: nil)),
            .event(finished(.completed)),
        ]
        let engine = SuspendFakeEngine(history: history)
        let controller = SessionController(engine: engine,
                                           request: SessionRequest(folder: suspendFolder, resumeSessionID: "s1"))
        let log = NoticeLog()
        controller.onNotice = { log.notices.append($0) }
        await controller.loadHistory()
        #expect(controller.model.turns.count == 1)
        #expect(log.notices.isEmpty)
    }

    @Test func planUsageIsForwarded() async {
        let (controller, session, _) = await liveController()
        var readings: [PlanUsage] = []
        controller.onPlanUsage = { readings.append($0) }
        let usage = PlanUsage(planName: "Max", windows: [
            UsageWindow(key: "five_hour", title: "5-hour limit", fraction: 0.4, resetsAt: nil, severity: .normal),
        ], readAt: Date(timeIntervalSince1970: 100), isComplete: true)
        session.emit(.planUsage(usage))
        await waitFor { !readings.isEmpty }
        #expect(readings == [usage])
        await controller.close()
    }

    @Test func tasksChangedFires() async {
        let (controller, session, _) = await liveController()
        var changes = 0
        controller.onTasksChanged = { changes += 1 }
        session.emit(.turnStarted(.user))
        session.emit(.assistantText(messageID: "m1", text: "a"))
        session.emit(.assistantText(messageID: "m1", text: "ab"))
        await waitFor { !controller.model.items.isEmpty && !controller.hasHeldEvents }
        #expect(changes == 0)

        session.emit(backgroundTask("t1", "Build"))
        await waitFor { changes == 1 }
        session.emit(.taskProgress(TaskProgress(id: "t1", activity: "Compiling", output: nil)))
        await waitFor { changes == 2 }
        session.emit(.taskProgress(TaskProgress(id: "t1", activity: "Compiling", output: nil)))
        session.emit(.taskFinished(id: "t1", status: .completed, outputFile: nil, summary: nil))
        await waitFor { changes == 3 }
        try? await Task.sleep(for: .milliseconds(20))
        #expect(changes == 3)
        await controller.close()
    }

    @Test func readOnlyControllerShowsEntriesAndCannotSend() async {
        let change = FileChange(path: "/tmp/a.txt", isNewFile: true, hunks: [])
        let message = UserMessage(id: UUID(), text: "look", attachments: [], isCommand: false)
        let entries: [HistoryEntry] = [
            .userMessage(message),
            .event(.turnStarted(.user)),
            .event(.userMessage(id: message.id, delivery: .started)),
            .event(.toolCall(ToolCall(id: "c1", name: "Write", kind: .edit, summary: "a.txt"))),
            .event(.toolResult(ToolResult(toolCallID: "c1", isError: false, fileChange: change))),
            .event(.assistantText(messageID: "m1", text: "done")),
            .event(finished(.completed)),
        ]
        let engine = SuspendFakeEngine()
        let controller = SessionController.readOnly(engine: engine, folder: suspendFolder, entries: entries)
        #expect(controller.isReadOnly)
        #expect(controller.model.items.count == 3)
        #expect(controller.model.turns.count == 1)
        #expect(!controller.canSend)
        #expect(!controller.mayHaveProcess)
        #expect(controller.undoAvailability(turnID: "turn-1") == nil)
        #expect(!controller.canSuspend)

        await controller.send("more")
        #expect(engine.requests.isEmpty)
        await controller.start()
        #expect(engine.requests.isEmpty)

        let normal = SessionController(engine: engine, request: SessionRequest(folder: suspendFolder))
        #expect(!normal.isReadOnly)
    }
}

@MainActor
final class NoticeLog {
    var notices: [SessionNotice] = []
}
