import Foundation

// See docs/notes/implementation-notes.md#reports-to-the-parent
extension Workspace {
    // MARK: - Who owes one

    /// A parent that waits for a report stays awake.
    func awaitsReports(_ ref: SessionRef) -> Bool {
        if familyWork.delivering.contains(ref.sessionID) { return true }
        let agentID = agentSessionID(of: ref)
        return owedReports.contains { links[$0]?.parentID == agentID }
    }

    func owe(_ child: SessionRef) {
        familyWork.awaitsTasks.remove(child.sessionID)
        familyWork.repliesKept[child.sessionID] = nil
        guard owedReports.insert(child.sessionID).inserted else { return }
        save()
    }

    func settle(_ child: SessionRef, with report: (SessionReport, to: SessionRef)? = nil) {
        familyWork.awaitsTasks.remove(child.sessionID)
        familyWork.repliesKept[child.sessionID] = nil
        if let report { waitingReports[report.to.sessionID, default: []].append(report.0) }
        // One save, so the report is never in neither place.
        guard owedReports.remove(child.sessionID) != nil || report != nil else { return }
        save()
    }

    /// Nothing is sent: what was cut off goes along with the parent's next message.
    func restoreReports(from state: WorkspaceState) {
        waitingReports = state.waitingReports
        guard !state.owedReports.isEmpty else { return }
        for child in state.owedReports.sorted() {
            guard let link = links[child] else { continue }
            let title = titles[child] ?? generatedTitles[child] ?? "A sub-session"
            let report = SessionReport(sessionID: agentID(ofShuttle: child), title: title, outcome: .cutOff,
                                       text: "Shuttle quit while it was working.")
            waitingReports[shuttleSessionID(for: link.parentID), default: []].append(report)
        }
        save()
    }

    // MARK: - The end of a turn

    func familyTurnEnded(in controller: SessionController, of ref: SessionRef) {
        guard !isTerminating, hosts(controller, as: ref) else { return }
        let wasStoppedByBrake = familyWork.stoppedByBrake.remove(ref.sessionID) != nil
        let isAside = familyWork.asides.remove(ref.sessionID) != nil
        guard let turn = controller.model.turns.last else { return }
        if owedReports.contains(ref.sessionID), !familyWork.starting.contains(ref.sessionID) {
            childTurnEnded(turn, in: controller, of: ref, wasStoppedByBrake: wasStoppedByBrake,
                           isAside: isAside)
        }
        switch turn.outcome {
        case .completed, .failed: deliverReports(to: ref)
        case .interrupted, nil: postHeldNotices(ofReportsTo: ref)
        }
    }

    private func childTurnEnded(_ turn: TurnRecord, in controller: SessionController, of child: SessionRef,
                                wasStoppedByBrake: Bool, isAside: Bool) {
        let model = controller.model
        // What the user or a sibling asked while tasks run says nothing about them.
        if familyWork.awaitsTasks.contains(child.sessionID), turn.origin == .user || isAside { return }
        // The notice of this turn takes its place.
        if turn.outcome != .interrupted { familyWork.heldNotices[child.sessionID] = nil }
        switch turn.outcome {
        case .completed:
            if !tasksToAwait(model, of: child).isEmpty {
                familyWork.awaitsTasks.insert(child.sessionID)
                familyWork.repliesKept[child.sessionID] = familyWork.toldParent.contains(child.sessionID)
                    ? nil : Self.lastReply(in: model)
                if turn.origin == .agent { familyWork.holdsNextNotice.insert(child.sessionID) }
            } else {
                reportLastReply(of: child, in: model)
            }
        case .failed(let message):
            report(.failed, message, from: child)
        case .interrupted where wasStoppedByBrake:
            report(.failed, "Shuttle paused these sessions and stopped this turn. Send the message again if it "
                + "still matters.", from: child)
        case .interrupted:
            settle(child)
            postHeldNotice(of: child.sessionID)
        case nil:
            reportEnd(of: child, in: model)
        }
    }

    /// The process is gone, and no message will bring this controller back.
    func familySessionEnded(_ controller: SessionController, of ref: SessionRef) {
        familyWork.requests = familyWork.requests.filter { $0.key.controller != ObjectIdentifier(controller) }
        guard !isTerminating, hosts(controller, as: ref) else { return }
        familyWork.incoming.remove(ref.sessionID)
        familyWork.stoppedByBrake.remove(ref.sessionID)
        if owedReports.contains(ref.sessionID), !familyWork.starting.contains(ref.sessionID) {
            let wasAwaitingTasks = familyWork.awaitsTasks.contains(ref.sessionID)
            reportEnd(of: ref, in: controller.model)
            // Nothing else says so when no turn had begun.
            if !wasAwaitingTasks, !controller.model.isUserCloseRequested { noteReplyFinished(in: ref, failed: true) }
        }
        postHeldNotices(ofReportsTo: ref)
    }

    private func reportEnd(of child: SessionRef, in model: SessionModel) {
        guard !model.isUserCloseRequested else { return settle(child) }
        report(.failed, model.lastError ?? "It ended before it had answered.", from: child)
    }

    /// False when the parent gets none.
    @discardableResult
    private func reportLastReply(of child: SessionRef, in model: SessionModel) -> Bool {
        guard !familyWork.toldParent.contains(child.sessionID) else {
            settle(child)
            return false
        }
        return report(.finished, Self.lastReply(in: model), from: child)
    }

    /// False when the parent gets none.
    private func reportKeptReply(of child: SessionRef, stillRunning: [String]) -> Bool {
        guard let reply = familyWork.repliesKept[child.sessionID] else {
            settle(child)
            return false
        }
        return report(.finished, reply, stillRunning: stillRunning, from: child)
    }

    @discardableResult
    private func report(_ outcome: SessionReport.Outcome, _ text: String, stillRunning: [String] = [],
                        from child: SessionRef) -> Bool {
        guard let parent = starter(of: child), isHostedOrListed(parent) || !isListedProject(of: parent) else {
            settle(child)
            return false
        }
        settle(child, with: (SessionReport(
            sessionID: agentSessionID(of: child), title: title(of: child), outcome: outcome, text: Self.clipped(text),
            stillRunning: stillRunning), to: parent))
        if !isFamilyPaused(parent) { familyWork.holdsNextNotice.insert(child.sessionID) }
        deliverReports(to: parent)
        return true
    }

    /// Until then nobody can say that a session is gone.
    private func isListedProject(of ref: SessionRef) -> Bool {
        summaries[ListingKey(project: ref.projectID, engine: ref.engine)] != nil
    }

    private static func lastReply(in model: SessionModel) -> String {
        guard let turn = model.turns.last else { return "It ended without a reply." }
        for case .assistant(_, let text) in model.items(of: turn).reversed()
        where text.contains(where: { !$0.isWhitespace }) {
            return text
        }
        return "It ended without a reply."
    }

    private static func clipped(_ text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count > SessionReport.longestText ? "…" + text.suffix(SessionReport.longestText - 1) : text
    }

    // MARK: - Work that goes on

    /// Without those an earlier report named as still running.
    func tasksToAwait(_ model: SessionModel, of child: SessionRef) -> [TaskItem] {
        let told = familyWork.toldTasks[child.sessionID] ?? []
        return model.runningTasks.filter { $0.isBackground && !told.contains($0.id) }
    }

    /// Of sub-sessions that have been quiet for too long; the idle check asks.
    func sendOverdueReports() {
        let now = now()
        for child in hostedRefs where owedReports.contains(child.sessionID) {
            guard let controller = hostedController(for: child), !familyWork.starting.contains(child.sessionID),
                  !controller.model.isTurnRunning, controller.model.pendingApprovals.isEmpty else { continue }
            let quiet = now.timeIntervalSince(controller.lastActivityAt)
            let awaitsTasks = familyWork.awaitsTasks.contains(child.sessionID)
            let running = tasksToAwait(controller.model, of: child)
            guard quiet >= (awaitsTasks && running.isEmpty ? Self.followUpLimit : Self.quietLimit) else { continue }
            if awaitsTasks {
                familyWork.toldTasks[child.sessionID, default: []].formUnion(running.map(\.id))
                let names = running.map { $0.description.isEmpty ? "a task" : $0.description }
                if !reportKeptReply(of: child, stillRunning: names) {
                    postHeldNotice(of: child.sessionID)
                }
            } else {
                report(.failed, "It got the message but hasn't started on it.", from: child)
            }
            // No notice comes with this report.
            familyWork.holdsNextNotice.remove(child.sessionID)
        }
    }

    private static let quietLimit: TimeInterval = 600
    /// Once no task runs, for the turn that answers the last one.
    private static let followUpLimit: TimeInterval = 60

    // MARK: - Handing over

    private enum Handover {
        case delivered, parentIsBusy, impossible
    }

    /// All that wait, together, once the parent's turn is over.
    func deliverReports(to parent: SessionRef) {
        let id = parent.sessionID
        guard !isTerminating, waitingReports[id]?.isEmpty == false else { return }
        guard !isFamilyPaused(parent) else { return postHeldNotices(ofReportsTo: parent) }
        // Its turn's end calls again, unless the user stopped it.
        if let controller = hostedController(for: parent), controller.hasLiveSession, !controller.takesReports { return }
        guard familyWork.delivering.insert(id).inserted else { return }
        Task { [weak self] in
            guard let result = await self?.handReports(to: parent), let self else { return }
            familyWork.delivering.remove(id)
            if result == .impossible {
                postHeldNotices(ofReportsTo: parent)
            } else if hostedController(for: parent)?.takesReports == true {
                // Its turn ended, or a report came, while this one was on its way.
                deliverReports(to: parent)
            }
        }
    }

    private func handReports(to parent: SessionRef) async -> Handover {
        guard let controller = await awake(parent), !isTerminating, !isFamilyPaused(parent) else { return .impossible }
        guard controller.takesReports else { return .parentIsBusy }
        guard let reports = waitingReports[parent.sessionID], !reports.isEmpty else { return .delivered }
        familyWork.incoming.insert(parent.sessionID)
        if await controller.deliver(reports) { return .delivered }
        familyWork.incoming.remove(parent.sessionID)
        return .impossible
    }

    func reportsDelivered(_ reports: [SessionReport], to parent: SessionRef) {
        var waiting = waitingReports[parent.sessionID] ?? []
        for report in reports {
            if let index = waiting.firstIndex(of: report) { waiting.remove(at: index) }
            familyWork.heldNotices[shuttleSessionID(for: report.sessionID)] = nil
        }
        waitingReports[parent.sessionID] = waiting.isEmpty ? nil : waiting
        save()
    }

    // MARK: - Notices

    // See docs/notes/implementation-notes.md#reports-to-the-parent
    func holdsNotice(_ event: SessionNoticeEvent) -> Bool {
        guard !isTerminating else { return true }
        let id = event.ref.sessionID
        switch event.notice {
        case .replyFinished(failed: true, _):
            familyWork.holdsNextNotice.remove(id)
            // The tool's answer says it.
            return familyWork.starting.contains(id)
        case .replyFinished(failed: false, _):
            guard familyWork.holdsNextNotice.remove(id) != nil else { return false }
            familyWork.heldNotices[id] = event
            return true
        case .taskFinished, .waiting:
            return false
        }
    }

    func postHeldNotices(ofReportsTo parent: SessionRef) {
        for report in waitingReports[parent.sessionID] ?? [] {
            postHeldNotice(of: shuttleSessionID(for: report.sessionID))
        }
    }

    func postHeldNotice(of sessionID: String) {
        guard let event = familyWork.heldNotices.removeValue(forKey: sessionID), !isTerminating else { return }
        onNotice?(event)
    }
}
