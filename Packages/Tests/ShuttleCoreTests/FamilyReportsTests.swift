import Foundation
import Testing
@testable import ShuttleCore

@MainActor
struct FamilyReportsTests {
    let bench = FamilyBench()
    var workspace: Workspace { bench.workspace }

    private func turn(_ text: String, _ outcome: TurnOutcome = .completed, origin: TurnOrigin = .agent)
        -> [EngineEvent] {
        [.turnStarted(origin), bench.text(text), finished(outcome)]
    }

    private func family() async -> (parent: SessionRef, child: SessionRef) {
        let parent = await bench.parent()
        let child = await bench.child(of: parent)
        await bench.until { bench.model(child)?.isLive == true }
        return (parent, child)
    }

    // MARK: - What is reported

    @Test func aFinishedTurnIsReportedAndPostsNoNotice() async throws {
        let (parent, child) = await family()
        #expect(workspace.awaitsReports(parent))
        bench.play(child, turn("All read"))
        await bench.until { !bench.reports(parent).isEmpty }
        #expect(bench.reports(parent) == [["Child: All read"]])
        #expect(bench.session(parent)?.messagesSent.last?.isFromUser == false)
        await bench.until { bench.saved.waitingReports.isEmpty }
        #expect(bench.saved.owedReports.isEmpty && bench.saved.waitingReports.isEmpty)
        await bench.until { !workspace.awaitsReports(parent) }
        #expect(!workspace.awaitsReports(parent))
        guard case .session(let line)? = bench.model(parent)?.items.last else { return #expect(Bool(false)) }
        #expect(line.kind == .finished && line.sessionID == child.sessionID && line.name == "Child")
        await bench.settle()
        #expect(bench.finishedNotices(child) == 0)
        #expect(workspace.marks[child.sessionID]?.kind == .finished)
        workspace.terminateAllNow()
    }

    @Test func theReportCarriesTheEndOfALongReply() async throws {
        let (parent, child) = await family()
        bench.play(child, turn(String(repeating: "a", count: 3000) + "the end"))
        await bench.until { !bench.reports(parent).isEmpty }
        let report = try #require(bench.reports(parent).first?.first)
        #expect(report.hasSuffix("the end"))
        #expect(report.count == "Child: ".count + SessionReport.longestText)
        workspace.terminateAllNow()
    }

    @Test func aFailedTurnIsReportedAndStillPosts() async {
        let (parent, child) = await family()
        bench.play(child, turn("Half", .failed(message: "Overloaded")))
        await bench.until { !bench.reports(parent).isEmpty }
        #expect(bench.reports(parent) == [["Child: Overloaded"]])
        #expect(bench.notices.map(\.notice) == [.replyFinished(failed: true, followsTask: false)])
        workspace.terminateAllNow()
    }

    @Test(arguments: [true, false]) func anAgentThatDiesIsReported(duringATurn: Bool) async {
        let (parent, child) = await family()
        bench.play(child, (duringATurn ? [.turnStarted(.agent)] : []) + [.ended(exitCode: 3)])
        await bench.until { !bench.reports(parent).isEmpty }
        #expect(bench.reports(parent) == [["Child: The agent exited with code 3."]])
        #expect(workspace.status(of: child) == .failed)
        await bench.settle()
        #expect(bench.reports(parent).count == 1)
        workspace.terminateAllNow()
    }

    @Test func aTurnTheUserStoppedOrAloneBeganIsNot() async {
        let (parent, child) = await family()
        bench.play(child, turn("Half", .interrupted))
        #expect(!workspace.awaitsReports(parent))
        bench.play(child, turn("For you", origin: .user))
        await bench.settle()
        #expect(bench.reports(parent).isEmpty)
        #expect(bench.finishedNotices(child) == 1)
        workspace.terminateAllNow()
    }

    @Test func aTurnTheUserJoinedIsReportedOnce() async {
        let (parent, child) = await family()
        bench.play(child, turn("Brief done"))
        await bench.until { bench.reports(parent).count == 1 }
        bench.play(parent, turn("Thanks"))

        let message = UUID()
        bench.play(child, [bench.received(from: parent), .turnStarted(.agent)])
        await workspace.hostedController(for: child)?.send("And me")
        bench.play(child, [.userMessage(id: message, delivery: .started), bench.text("Both done"),
                           finished(.completed)])
        bench.play(child, turn("Only yours", origin: .user))
        await bench.until { bench.reports(parent).count == 2 }
        await bench.settle()
        #expect(bench.reports(parent) == [["Child: Brief done"], ["Child: Both done"]])
        workspace.terminateAllNow()
    }

    @Test func aParentsMessageThatJoinsTheUsersTurnIsReported() async {
        let (parent, child) = await family()
        bench.play(child, turn("Brief done"))
        await bench.until { bench.reports(parent).count == 1 }
        bench.play(parent, turn("Thanks"))
        bench.play(child, [.turnStarted(.user), bench.received(from: parent), bench.text("Both"), finished(.completed)])
        await bench.until { bench.reports(parent).count == 2 }
        #expect(bench.reports(parent).last == ["Child: Both"])
        workspace.terminateAllNow()
    }

    @Test func aMessageFromAnotherSessionOwesNothing() async {
        let (parent, child) = await family()
        let other = await bench.child(of: parent, titled: "Other")
        bench.play(child, turn("Brief done"))
        await bench.until { bench.reports(parent).count == 1 }
        bench.play(parent, turn("Thanks"))
        bench.play(child, [bench.received(from: other)] + turn("Answer"))
        await bench.settle()
        #expect(bench.reports(parent).count == 1)
        #expect(bench.finishedNotices(child) == 1)
        workspace.terminateAllNow()
    }

    @Test func aTurnThatToldTheParentIsNotReported() async {
        let (parent, child) = await family()
        bench.play(child, [.turnStarted(.agent), bench.sent(to: parent, failure: "Nobody"), finished(.completed)])
        await bench.until { bench.reports(parent).count == 1 }
        bench.play(parent, turn("Thanks"))
        bench.play(child, [bench.received(from: parent), .turnStarted(.agent), bench.sent(to: parent),
                           finished(.completed)])
        await bench.settle()
        #expect(bench.reports(parent).count == 1)
        #expect(workspace.owedReports.isEmpty)
        #expect(bench.finishedNotices(child) == 1)
        workspace.terminateAllNow()
    }

    @Test func aWaitingApprovalSendsNoReport() async {
        let (parent, child) = await family()
        let request = ApprovalRequest(id: "a", toolCallID: nil,
                                      kind: .tool(name: "Run", summary: "ls", detail: nil, sessionRule: nil,
                                                  switchMode: nil))
        bench.play(child, [.turnStarted(.agent), .approvalRequested(request)])
        bench.clock.advance(3600)
        workspace.sendOverdueReports()
        await bench.settle()
        #expect(bench.reports(parent).isEmpty)
        #expect(bench.notices.map(\.notice) == [.waiting(request)])
        workspace.terminateAllNow()
    }

    // MARK: - Background tasks

    @Test func aReportWaitsForTheTurnThatAnswersTheTasks() async {
        let (parent, child) = await family()
        bench.play(child, [.turnStarted(.agent), backgroundTask("t", "Build"), bench.text("Building"),
                           finished(.completed)])
        await bench.settle()
        #expect(bench.reports(parent).isEmpty)
        #expect(workspace.awaitsReports(parent))
        #expect(bench.finishedNotices(child) == 0)
        bench.play(child, [.taskFinished(id: "t", status: .completed, outputFile: nil, summary: nil)]
            + turn("Built"))
        await bench.until { !bench.reports(parent).isEmpty }
        #expect(bench.reports(parent) == [["Child: Built"]])
        await bench.settle()
        #expect(bench.finishedNotices(child) == 0)
        workspace.terminateAllNow()
    }

    @Test func aQuietTaskIsReportedAfterTenMinutesAndCountsNoMore() async {
        let (parent, child) = await family()
        bench.play(child, [.turnStarted(.agent), backgroundTask("t", "Server"), bench.text("Serving"),
                           finished(.completed)])
        bench.clock.advance(500)
        bench.play(child, [.taskProgress(TaskProgress(id: "t", activity: "Listening", output: nil))])
        bench.clock.advance(500)
        workspace.sendOverdueReports()
        await bench.settle()
        #expect(bench.reports(parent).isEmpty)
        bench.clock.advance(101)
        workspace.sendOverdueReports()
        await bench.until { !bench.reports(parent).isEmpty }
        #expect(bench.reports(parent) == [["Child: Serving\n\nStill running there: Server"]])
        await bench.until { !workspace.awaitsReports(parent) }
        #expect(!workspace.awaitsReports(parent))
        bench.play(parent, turn("Fine", origin: .user))

        for number in 1...4 {
            let id = bench.ask(parent, title: "More \(number)")
            await bench.until { !bench.answers(parent, id).isEmpty }
            #expect(bench.answers(parent, id).first?.isError == false)
        }
        bench.play(child, [bench.received(from: parent)] + turn("Yes"))
        await bench.until { bench.reports(parent).count == 2 }
        #expect(bench.reports(parent).last == ["Child: Yes"])
        workspace.terminateAllNow()
    }

    /// The turn's notice waited for a report that then isn't sent.
    @Test(arguments: [true, false]) func aNoticeWithoutItsReportIsPosted(tellsTheParent: Bool) async {
        let (parent, child) = await family()
        bench.play(child, [.turnStarted(.agent), backgroundTask("t", "Build")]
            + (tellsTheParent ? [bench.sent(to: parent)] : []) + [finished(.completed)])
        #expect(bench.finishedNotices(child) == 0)
        if tellsTheParent {
            bench.clock.advance(601)
            workspace.sendOverdueReports()
        } else {
            bench.play(child, turn("Half", .interrupted))
        }
        #expect(bench.finishedNotices(child) == 1)
        #expect(workspace.owedReports.isEmpty)
        await bench.settle()
        #expect(bench.reports(parent).isEmpty)
        workspace.terminateAllNow()
    }

    @Test func whatASiblingAskedMeanwhileIsNotReported() async {
        let (parent, child) = await family()
        let sibling = await bench.child(of: parent, titled: "Sibling")
        bench.play(child, [.turnStarted(.agent), backgroundTask("t", "Build"), bench.text("Building"),
                           finished(.completed)])
        bench.play(child, [bench.received(from: sibling)] + turn("Only for the sibling"))
        await bench.settle()
        #expect(bench.reports(parent).isEmpty)
        bench.play(child, [.taskFinished(id: "t", status: .completed, outputFile: nil, summary: nil)]
            + turn("Built"))
        await bench.until { !bench.reports(parent).isEmpty }
        #expect(bench.reports(parent) == [["Child: Built"]])
        workspace.terminateAllNow()
    }

    @Test func whatOnlyTheUserAskedMeanwhileIsNotReported() async {
        let (parent, child) = await family()
        bench.play(child, [.turnStarted(.agent), backgroundTask("t", "Build"), bench.text("Building"),
                           finished(.completed)])
        bench.play(child, turn("Only for the user", origin: .user))
        bench.clock.advance(601)
        workspace.sendOverdueReports()
        await bench.until { !bench.reports(parent).isEmpty }
        #expect(bench.reports(parent) == [["Child: Building\n\nStill running there: Build"]])
        workspace.terminateAllNow()
    }

    @Test func aTaskNobodyAnswersIsReportedSoon() async {
        let (parent, child) = await family()
        bench.play(child, [.turnStarted(.agent), backgroundTask("t", "Build"), bench.text("Building"),
                           finished(.completed),
                           .taskFinished(id: "t", status: .stopped, outputFile: nil, summary: nil)])
        workspace.sendOverdueReports()
        #expect(workspace.awaitsReports(parent))
        bench.clock.advance(61)
        workspace.sendOverdueReports()
        await bench.until { !bench.reports(parent).isEmpty }
        #expect(bench.reports(parent) == [["Child: Building"]])
        workspace.terminateAllNow()
    }

    // MARK: - The parent

    @Test func reportsWaitForABusyParentAndGoTogether() async {
        let (parent, child) = await family()
        let other = await bench.child(of: parent, titled: "Other")
        bench.play(parent, [.turnStarted(.user)])
        bench.play(child, turn("One"))
        bench.play(other, turn("Two"))
        await bench.settle()
        #expect(bench.reports(parent).isEmpty)
        #expect(bench.saved.waitingReports[parent.sessionID]?.count == 2)
        #expect(bench.finishedNotices(child) == 0)
        bench.play(parent, [finished(.completed)])
        await bench.until { !bench.reports(parent).isEmpty }
        await bench.settle()
        #expect(bench.reports(parent) == [["Child: One", "Other: Two"]])
        #expect(bench.finishedNotices(child) + bench.finishedNotices(other) == 0)
        workspace.terminateAllNow()
    }

    @Test func reportsAtTheSameMomentStartOneTurn() async {
        let (parent, child) = await family()
        let other = await bench.child(of: parent, titled: "Other")
        bench.play(child, turn("One"))
        bench.play(other, turn("Two"))
        await bench.until { !bench.reports(parent).isEmpty }
        await bench.settle()
        #expect(bench.reports(parent) == [["Child: One", "Other: Two"]])
        workspace.terminateAllNow()
    }

    @Test func aSleepingParentWakesForOneTurn() async {
        let (parent, child) = await family()
        let other = await bench.child(of: parent, titled: "Other")
        #expect(await workspace.hostedController(for: parent)?.suspend() == true)
        bench.engine.openGate.hold()
        let opens = bench.engine.requests.count
        bench.play(child, turn("One"))
        await bench.until { bench.engine.requests.count == opens + 1 }
        bench.play(other, turn("Two"))
        bench.engine.openGate.release()
        await bench.until { !bench.reports(parent).isEmpty }
        await bench.settle()
        #expect(bench.engine.requests.count == opens + 1)
        #expect(bench.reports(parent) == [["Child: One", "Other: Two"]])
        workspace.terminateAllNow()
    }

    @Test func theIdleCheckLetsAWaitingParentStay() async {
        let (parent, child) = await family()
        bench.play(parent, turn("Started one", origin: .user))
        bench.play(child, [.turnStarted(.agent)])
        bench.clock.advance(7200)
        workspace.startIdleShutdown(after: .seconds(1200), checkEvery: .milliseconds(1))
        await bench.settle()
        #expect(workspace.hostedController(for: parent)?.hasLiveSession == true)
        workspace.stopIdleShutdown()
        workspace.terminateAllNow()
    }

    @Test func aParentAnotherAppRunsKeepsItsReportsWaiting() async {
        let (parent, child) = await family()
        #expect(await workspace.hostedController(for: parent)?.suspend() == true)
        bench.engine.runElsewhere([parent.sessionID])
        let opens = bench.engine.requests.count
        bench.play(child, turn("One"))
        await bench.until { bench.finishedNotices(child) == 1 }
        #expect(bench.finishedNotices(child) == 1)
        #expect(bench.engine.requests.count == opens)
        #expect(bench.saved.waitingReports[parent.sessionID]?.map(\.text) == ["One"])
        workspace.terminateAllNow()
    }

    @Test func aStoppedParentIsNotStartedAgainByWhatWaited() async {
        let (parent, child) = await family()
        bench.play(parent, [.turnStarted(.user)])
        bench.play(child, turn("One"))
        bench.play(parent, [finished(.interrupted)])
        await bench.settle()
        #expect(bench.reports(parent).isEmpty)
        #expect(bench.finishedNotices(child) == 1)

        await workspace.hostedController(for: parent)?.send("Go on")
        await bench.until { !bench.reports(parent).isEmpty }
        #expect(bench.reports(parent) == [["Child: One"]])
        #expect(bench.session(parent)?.sent.last?.hasSuffix("\n\nGo on") == true)
        workspace.terminateAllNow()
    }

    @Test func aParentThatDiesLeavesTheNoticeToTheUser() async {
        let (parent, child) = await family()
        bench.play(parent, [.turnStarted(.user)])
        bench.play(child, turn("One"))
        await bench.settle()
        #expect(bench.finishedNotices(child) == 0)
        bench.play(parent, [.ended(exitCode: 1)])
        #expect(bench.finishedNotices(child) == 1)
        #expect(bench.saved.waitingReports[parent.sessionID]?.count == 1)
        await bench.settle()
        #expect(bench.engine.requests.count == 2)
        workspace.terminateAllNow()
    }

    @Test func idsTheAgentAssignedAreFollowed() async {
        let bench = FamilyBench(assignedIDs: ["agent-parent", "agent-child"])
        let workspace = bench.workspace
        let parent = await bench.parent()
        await bench.until { workspace.agentSessionID(of: parent) == "agent-parent" }
        let child = await bench.child(of: parent)
        await bench.until { workspace.agentSessionID(of: child) == "agent-child" }
        #expect(workspace.links[child.sessionID]?.parentID == "agent-parent")
        #expect(workspace.awaitsReports(parent))
        bench.play(child, turn("One"))
        await bench.until { !bench.reports(parent).isEmpty }
        #expect(bench.reports(parent) == [["Child: One"]])
        await bench.settle()
        #expect(bench.finishedNotices(child) == 0)
        #expect(bench.saved.waitingReports.isEmpty)
        workspace.terminateAllNow()
    }

    @Test func aReportThatDidNotArriveWaits() async {
        let (parent, child) = await family()
        bench.session(parent)?.failSends()
        bench.play(child, turn("One"))
        await bench.until { bench.finishedNotices(child) == 1 }
        #expect(bench.finishedNotices(child) == 1)
        #expect(bench.saved.waitingReports[parent.sessionID]?.count == 1)
        bench.session(parent)?.failSends(false)
        await workspace.hostedController(for: parent)?.send("Hello")
        await bench.until { !bench.reports(parent).isEmpty }
        #expect(bench.reports(parent) == [["Child: One"]])
        #expect(bench.saved.waitingReports.isEmpty)
        workspace.terminateAllNow()
    }

    @Test func aFamilyShuttleDidNotStartGetsNoReports() async {
        for id in ["p", "c"] { bench.engine.list(id, in: bench.folder) }
        bench.engine.setRecords(CompanionRecords(links: ["c": SessionLink(parentID: "p")]))
        await workspace.refresh()
        await workspace.companionRecordsRead()
        let child = SessionRef(engine: .fake, sessionID: "c", projectID: bench.project.id)
        let parent = SessionRef(engine: .fake, sessionID: "p", projectID: bench.project.id)
        let controller = await workspace.controller(for: child)
        await controller.send("Hi")
        #expect(bench.engine.requests.last?.familyRole == .child)
        bench.play(child, [finished(.completed), bench.received(from: parent)] + turn("Done"))
        await bench.settle()
        #expect(bench.engine.requests.count == 1)
        #expect(bench.saved.waitingReports.isEmpty)
        #expect(bench.finishedNotices(child) == 1)
        workspace.terminateAllNow()
    }

    // MARK: - Quitting

    @Test func quittingReportsTheCutOffWithTheNextMessage() async throws {
        let (parent, child) = await family()
        let other = await bench.child(of: parent, titled: "Other")
        bench.play(parent, [.turnStarted(.user)])
        bench.play(other, turn("Done before"))
        bench.play(child, [.turnStarted(.agent)])
        workspace.terminateAllNow()
        bench.play(child, [.ended(exitCode: 143)])
        bench.play(parent, [.ended(exitCode: 143)])
        await bench.settle()
        #expect(bench.notices.isEmpty)
        #expect(bench.saved.marks[child.sessionID] == nil)

        for ref in [parent, child, other] { bench.engine.list(ref.sessionID, in: bench.folder) }
        let opens = bench.engine.requests.count
        bench.relaunch()
        await workspace.refresh()
        let controller = await workspace.controller(for: parent)
        await bench.settle()
        #expect(bench.engine.requests.count == opens)
        #expect(bench.saved.owedReports.isEmpty)

        await controller.send("How is it going?")
        await bench.until { !bench.reports(parent).isEmpty }
        #expect(bench.reports(parent) == [["Other: Done before", "Child: Shuttle quit while it was working."]])
        #expect(bench.session(parent)?.sent.last?.hasSuffix("\n\nHow is it going?") == true)
        #expect(bench.saved.waitingReports.isEmpty)
        let items = try #require(bench.model(parent)?.items)
        #expect(items.map { if case .session(let line) = $0 { line.name } else { "You" } } == ["Other", "Child", "You"])
        workspace.terminateAllNow()
    }

    @Test func waitingReportsOutliveSeveralLaunches() async {
        let (parent, child) = await family()
        workspace.selection = parent
        bench.play(parent, [.turnStarted(.user)])
        bench.play(child, turn("Done"))
        workspace.terminateAllNow()
        for ref in [parent, child] { bench.engine.list(ref.sessionID, in: bench.folder) }
        for _ in 1...2 {
            bench.relaunch()
            #expect(bench.saved.waitingReports[parent.sessionID]?.map(\.text) == ["Done"])
        }
    }

    @Test func aCommandGoesWithoutReports() async {
        let (parent, child) = await family()
        bench.play(parent, [.turnStarted(.user)])
        bench.play(child, turn("One"))
        bench.play(parent, [finished(.interrupted)])
        await workspace.hostedController(for: parent)?.send("/compact")
        #expect(bench.session(parent)?.sent == ["/compact"])
        bench.play(parent, turn("Compacted", origin: .user))
        await bench.until { !bench.reports(parent).isEmpty }
        #expect(bench.reports(parent) == [["Child: One"]])
        workspace.terminateAllNow()
    }

    // MARK: - The brake

    /// The parent's turn that a report began, over and over.
    private func loop(_ turns: Int, _ parent: SessionRef, _ child: SessionRef, every seconds: TimeInterval = 1) async {
        for _ in 0..<turns {
            bench.clock.advance(seconds)
            let before = bench.reports(parent).count
            bench.play(child, [bench.received(from: parent)] + turn("Again"))
            await bench.until { bench.reports(parent).count == before + 1 && workspace.waitingReports.isEmpty }
            bench.play(parent, turn("And again"))
        }
    }

    private func pausedLines(_ ref: SessionRef) -> Int {
        (bench.model(ref)?.items ?? []).count { if case .session(let line) = $0 { line.kind == .paused } else { false } }
    }

    @Test func aLoopIsPausedAndContinued() async {
        let (parent, child) = await family()
        await loop(5, parent, child)
        #expect(!workspace.isFamilyPaused(parent))
        bench.play(child, [bench.received(from: parent)] + turn("Last"))
        #expect(workspace.isFamilyPaused(child))
        #expect(pausedLines(parent) == 1)
        await bench.until { bench.finishedNotices(child) == 1 }
        #expect(bench.reports(parent).count == 5)
        #expect(bench.finishedNotices(child) == 1)

        bench.play(child, [bench.received(from: parent), .turnStarted(.agent)])
        await bench.until { bench.session(child)?.controls.contains(.interrupt) == true }
        #expect(bench.session(child)?.controls.contains(.interrupt) == true)
        bench.play(child, [finished(.interrupted)])

        workspace.continueFamily(of: parent)
        await bench.until { bench.reports(parent).count == 6 }
        #expect(bench.reports(parent).last?.count == 2)
        workspace.continueFamily(of: child)
        await bench.settle()
        #expect(bench.reports(parent).count == 6)
        #expect(!workspace.isFamilyPaused(parent))
        workspace.terminateAllNow()
    }

    @Test func slowWorkIsNotPaused() async {
        let (parent, child) = await family()
        await loop(12, parent, child, every: 130)
        #expect(!workspace.isFamilyPaused(parent))
        workspace.terminateAllNow()
    }

    @Test func aWordFromTheUserAnywhereLiftsIt() async {
        let (parent, child) = await family()
        await loop(4, parent, child)
        await workspace.hostedController(for: child)?.send("Looks good")
        bench.play(child, turn("Thanks", origin: .user))
        await loop(4, parent, child)
        #expect(!workspace.isFamilyPaused(parent))
        await loop(1, parent, child)
        bench.play(child, [bench.received(from: parent)] + turn("Last"))
        #expect(workspace.isFamilyPaused(parent))
        await workspace.hostedController(for: child)?.send("Carry on")
        #expect(!workspace.isFamilyPaused(parent))
        await bench.until { bench.reports(parent).count == 10 }
        #expect(bench.reports(parent).count == 10)
        workspace.terminateAllNow()
    }

    @Test func writingInThePausedParentTakesTheReportsAlong() async {
        let (parent, child) = await family()
        await loop(5, parent, child)
        bench.play(child, [bench.received(from: parent)] + turn("Last"))
        #expect(workspace.isFamilyPaused(parent))
        await workspace.hostedController(for: parent)?.send("What now?")
        await bench.settle()
        #expect(bench.reports(parent).count == 6)
        #expect(bench.session(parent)?.messagesSent.last?.isFromUser == true)
        #expect(bench.reports(parent).last == ["Child: Last"])
        workspace.terminateAllNow()
    }

    @Test func directMessagesAloneTripIt() async {
        let (parent, child) = await family()
        for number in 0..<11 {
            let (from, to) = number.isMultiple(of: 2) ? (child, parent) : (parent, child)
            bench.play(to, [bench.received(from: from), .turnStarted(.agent), bench.sent(to: from),
                            finished(.completed)])
        }
        #expect(workspace.isFamilyPaused(parent))
        #expect(pausedLines(parent) == 1)
        workspace.terminateAllNow()
    }
}

struct FamilyBrakeTests {
    @Test func theEleventhTurnInTenMinutesIsOneTooMany() {
        var brake = FamilyBrake()
        let start = Date(timeIntervalSince1970: 0)
        for minute in 0..<10 {
            let isTooMany = brake.turnBegan(at: start.addingTimeInterval(Double(minute) * 60))
            #expect(!isTooMany)
        }
        var later = brake
        let isTooMany = brake.turnBegan(at: start.addingTimeInterval(600))
        let isTooManyLater = later.turnBegan(at: start.addingTimeInterval(601))
        #expect(isTooMany)
        #expect(!isTooManyLater)
    }
}
