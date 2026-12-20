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
            .replyFinished(failed: false),
            .replyFinished(failed: true),
            .taskFinished(title: "Build the app", failed: false),
            .taskFinished(title: "Run the linter", failed: true),
            .waiting(isQuestion: false),
            .waiting(isQuestion: true),
            .waiting(isQuestion: false),
        ])
        await controller.close()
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
