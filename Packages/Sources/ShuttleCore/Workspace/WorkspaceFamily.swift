import Foundation

// See docs/notes/implementation-notes.md#sub-sessions
/// What the workspace keeps about families while it runs, by session id.
@MainActor
final class FamilyWork {
    struct RequestKey: Hashable {
        let controller: ObjectIdentifier
        let id: String
    }

    /// Requests without an answer yet, with the controller's open they came from.
    var requests: [RequestKey: Int] = [:]
    /// Sub-sessions whose start hasn't been answered.
    var starting: Set<String> = []
    /// By the request that started them, until it is answered.
    var startedBy: [RequestKey: SessionRef] = [:]
    /// Another session's words arrived and their turn hasn't begun.
    var incoming: Set<String> = []
    /// Of these, the ones another session than the parent wrote to.
    var asides: Set<String> = []
    /// They sent their parent a message in the latest turn.
    var toldParent: Set<String> = []
    /// Their turn is over, but the report waits for background tasks.
    var awaitsTasks: Set<String> = []
    /// What they answered before that wait; no entry when they told the parent themselves.
    var repliesKept: [String: String] = [:]
    /// Tasks a report named as still running.
    var toldTasks: [String: Set<String>] = [:]
    var stoppedByBrake: Set<String> = []
    var brakes: [String: FamilyBrake] = [:]
    var pauseLines: [String: SessionLine] = [:]
    /// Parents a handover is under way to.
    var delivering: Set<String> = []
    var holdsNextNotice: Set<String> = []
    /// Finished notices that go once the parent has the report.
    var heldNotices: [String: SessionNoticeEvent] = [:]
    /// The names their processes have.
    var names: [String: String] = [:]

    func forget(_ id: String) {
        starting.remove(id)
        incoming.remove(id)
        asides.remove(id)
        toldParent.remove(id)
        awaitsTasks.remove(id)
        repliesKept[id] = nil
        toldTasks[id] = nil
        stoppedByBrake.remove(id)
        brakes[id] = nil
        pauseLines[id] = nil
        holdsNextNotice.remove(id)
        heldNotices[id] = nil
        names[id] = nil
    }
}

// See docs/notes/implementation-notes.md#sub-sessions
extension Workspace {
    private struct Call {
        let request: FamilyRequest
        let ref: SessionRef
        let controller: SessionController
        let open: Int

        @MainActor var key: FamilyWork.RequestKey {
            FamilyWork.RequestKey(controller: ObjectIdentifier(controller), id: request.id)
        }
        var cardID: String { "family-" + request.id }
    }

    static let mostWorkingChildren = 4

    // MARK: - The family

    /// Who Shuttle started it for; nil for any other session.
    func starter(of ref: SessionRef) -> SessionRef? {
        guard let link = links[ref.sessionID], !link.isSideChat else { return nil }
        return SessionRef(engine: ref.engine, sessionID: shuttleSessionID(for: link.parentID),
                          projectID: ref.projectID)
    }

    private func familyParent(of ref: SessionRef) -> SessionRef? {
        isSideChat(ref) ? nil : starter(of: ref) ?? parent(of: ref)
    }

    func familyTop(of ref: SessionRef) -> SessionRef {
        var chain = [ref]
        while let parent = familyParent(of: chain[chain.count - 1]), !chain.contains(parent) { chain.append(parent) }
        return chain[chain.count - 1]
    }

    /// From the top, each session before those it started.
    private func familyMembers(of ref: SessionRef) -> [SessionRef] {
        var members = [familyTop(of: ref)]
        var next = 0
        while next < members.count {
            for child in children(of: members[next]) where !members.contains(child) { members.append(child) }
            next += 1
        }
        return members
    }

    private func isInFamily(_ ref: SessionRef) -> Bool {
        familyParent(of: ref) != nil || !children(of: ref).isEmpty
    }

    func agentID(ofShuttle sessionID: String) -> String {
        agentSessionID(of: SessionRef(engine: EngineID(rawValue: ""), sessionID: sessionID,
                                      projectID: Project.noFolderID))
    }

    // MARK: - Hooks

    func observeFamily(_ controller: SessionController, ref: SessionRef) {
        controller.family = { [weak self] in
            guard let self, engines[ref.engine]?.descriptor.capabilities.hasSubSessions == true else {
                return (nil, nil)
            }
            let name = isInFamily(ref) ? nameForOthers(of: ref) : nil
            familyWork.names[ref.sessionID] = name
            return (familyParent(of: ref) == nil ? .parent : .child, name)
        }
        controller.onFamilyRequest = { [weak self, weak controller] request in
            guard let self, let controller, !isTerminating, hosts(controller, as: ref) else { return }
            requested(Call(request: request, ref: ref, controller: controller, open: controller.openCount))
        }
        controller.onFamilyRequestWithdrawn = { [weak self, weak controller] id in
            guard let self, let controller else { return }
            let call = Call(request: FamilyRequest(id: id, toolCallID: nil, kind: .family(wake: nil)), ref: ref,
                            controller: controller, open: controller.openCount)
            familyWork.requests[call.key] = nil
            controller.withdrawOwnCard(call.cardID)
            if let child = familyWork.startedBy.removeValue(forKey: call.key),
               let started = hostedController(for: child) { dropStart(of: child, started) }
        }
        controller.onSessionLine = { [weak self, weak controller] line in
            guard let self, let controller, !isTerminating, hosts(controller, as: ref) else { return }
            noteLine(line, in: controller, of: ref)
        }
        controller.onUserMessage = { [weak self, weak controller] in
            guard let self, let controller, hosts(controller, as: ref) else { return }
            releaseBrake(of: ref)
        }
        controller.onSessionEnded = { [weak self, weak controller] in
            guard let self, let controller else { return }
            familySessionEnded(controller, of: ref)
        }
        controller.waitingReports = { [weak self, weak controller] in
            guard let self, let controller, hosts(controller, as: ref) else { return [] }
            return waitingReports[ref.sessionID] ?? []
        }
        controller.onReportsDelivered = { [weak self] reports in self?.reportsDelivered(reports, to: ref) }
    }

    private func noteLine(_ line: SessionLine, in controller: SessionController, of ref: SessionRef) {
        switch line.kind {
        case .received:
            guard isInFamily(ref) else { return }
            let isFromParent = starter(of: ref).map { names(line, $0) } ?? false
            if !controller.model.isTurnRunning {
                familyWork.incoming.insert(ref.sessionID)
                if !isFromParent { familyWork.asides.insert(ref.sessionID) }
            }
            if isFromParent {
                familyWork.asides.remove(ref.sessionID)
                owe(ref)
            }
        case .sent(failure: nil):
            if let parent = starter(of: ref), names(line, parent) { familyWork.toldParent.insert(ref.sessionID) }
        case .sent, .started, .brief, .finished, .failed, .held, .paused:
            break
        }
    }

    private func names(_ line: SessionLine, _ parent: SessionRef) -> Bool {
        if let id = line.sessionID { return id == agentSessionID(of: parent) }
        return [familyWork.names[parent.sessionID], title(of: parent)].contains(line.name)
    }

    func familyTurnStarted(in controller: SessionController, of ref: SessionRef) {
        familyWork.toldParent.remove(ref.sessionID)
        familyWork.holdsNextNotice.remove(ref.sessionID)
        guard familyWork.incoming.remove(ref.sessionID) != nil, !isTerminating,
              controller.model.turns.last?.origin == .agent else { return }
        brakeTurnBegan(in: controller, of: ref)
    }

    /// Before its links go: `ref` is deleted or never was saved.
    func forgetFamilyWork(of ref: SessionRef) {
        let ids = [ref.sessionID, agentSessionID(of: ref)]
        for (child, link) in links where ids.contains(link.parentID) {
            postHeldNotice(of: child)
            owedReports.remove(child)
            familyWork.awaitsTasks.remove(child)
        }
        waitingReports[ref.sessionID] = nil
        owedReports.remove(ref.sessionID)
        pausedFamilies.remove(ref.sessionID)
        familyWork.forget(ref.sessionID)
    }

    // MARK: - Names

    // See docs/notes/implementation-notes.md#names-in-a-family
    private func nameForOthers(of ref: SessionRef) -> String? {
        let agentID = agentSessionID(of: ref)
        let listed = summaries[ListingKey(project: ref.projectID, engine: ref.engine)]?.first { $0.id == agentID }
        if titles[ref.sessionID] != nil || generatedTitles[ref.sessionID] != nil || listed?.hasTitle == true {
            return name(of: ref.sessionID, listedAs: listed)
        }
        return titlesGivenUp.contains(ref.sessionID) ? title(of: ref) : nil
    }

    /// Tells each running session of a family the title it has now.
    func passNamesOn() {
        guard !isTerminating, !links.isEmpty || records.values.contains(where: { !$0.links.isEmpty }) else { return }
        for ref in hostedRefs {
            guard let controller = hostedController(for: ref), controller.hasLiveSession,
                  engines[ref.engine]?.descriptor.capabilities.hasSubSessions == true, isInFamily(ref),
                  let name = nameForOthers(of: ref), familyWork.names[ref.sessionID] != name else { continue }
            familyWork.names[ref.sessionID] = name
            Task { await controller.setName(name) }
        }
    }

    /// With a number when another session of the folder has it.
    private func freeTitle(_ title: String, in projectID: UUID) -> String {
        let taken = Set((sessions[projectID] ?? []).map { $0.title.lowercased() })
        guard taken.contains(title.lowercased()) else { return title }
        var number = 2
        while taken.contains("\(title) \(number)".lowercased()) { number += 1 }
        return "\(title) \(number)"
    }

    // MARK: - Requests

    /// Whoever takes the request out of the table answers it, so nobody else can.
    private func answer(_ call: Call, _ text: String, isError: Bool = false) {
        guard isOpen(call) else { return }
        familyWork.requests[call.key] = nil
        Task { await call.controller.answer(call.request.id, with: FamilyAnswer(text: text, isError: isError)) }
    }

    /// False once it was answered or withdrawn, or its session went.
    private func isOpen(_ call: Call) -> Bool {
        !isTerminating && familyWork.requests[call.key] == call.open && call.controller.openCount == call.open
            && hosts(call.controller, as: call.ref)
    }

    private func requested(_ call: Call) {
        guard familyWork.requests[call.key] != call.open else { return }
        familyWork.requests[call.key] = call.open
        switch call.request.kind {
        case .start(let title, let brief, let model, let isAskedFor):
            let title = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if let refusal = refusal(of: call, title: title, brief: brief) {
                return answer(call, refusal, isError: true)
            }
            let asksNever = engines[call.ref.engine]?.descriptor.capabilities.modesWithoutAsking ?? []
            // The agent's word for it counts only in a turn the user began.
            let isAskedFor = isAskedFor && call.controller.model.turns.last?.origin != .agent
            if isAskedFor || call.controller.permissionMode.map(asksNever.contains) == true {
                Task { await start(call, title: title, brief: brief, model: model) }
            } else {
                showCard(for: call, title: title, brief: brief, model: model)
            }
        case .family(let wake):
            Task { await showFamily(call, waking: wake) }
        }
    }

    private func refusal(of call: Call, title: String, brief: String) -> String? {
        if call.controller.request.hasNoFolder { return "A session without a folder can't start sub-sessions." }
        if familyParent(of: call.ref) != nil { return "A sub-session can't start sub-sessions of its own." }
        if title.isEmpty || !brief.contains(where: { !$0.isWhitespace }) {
            return "A sub-session needs a title and a brief."
        }
        let working = children(of: call.ref).filter(isWorking)
        guard working.count >= Self.mostWorkingChildren else { return nil }
        let names = working.map { "\"\(self.title(of: $0))\"" }.joined(separator: ", ")
        return "\(working.count) sub-sessions are working already: \(names). No more than "
            + "\(Self.mostWorkingChildren) can at once. Wait for a report, or do this yourself."
    }

    /// A task that a report named as still running doesn't count.
    private func isWorking(_ child: SessionRef) -> Bool {
        if owedReports.contains(child.sessionID) { return true }
        guard let model = hostedController(for: child)?.model else { return false }
        return model.isTurnRunning || !model.pendingApprovals.isEmpty || !tasksToAwait(model, of: child).isEmpty
    }

    // MARK: - Starting

    private func showCard(for call: Call, title: String, brief: String, model: String?) {
        let card = ApprovalRequest(id: call.cardID, toolCallID: call.request.toolCallID,
                                   kind: .subSession(title: title, brief: brief, model: model))
        call.controller.ask(card) { [weak self] decision in
            guard let self, isOpen(call) else { return }
            guard case .deny(let message, let interrupt) = decision else {
                Task { await self.start(call, title: title, brief: brief, model: model) }
                return
            }
            let note = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            answer(call, "The user chose not to start this sub-session now."
                + (note.isEmpty ? " Go on without it." : " They said: \(note)"))
            if interrupt { Task { await call.controller.interrupt() } }
        }
    }

    private func start(_ call: Call, title: String, brief: String, model: String?) async {
        guard isOpen(call) else { return }
        if let refusal = refusal(of: call, title: title, brief: brief) { return answer(call, refusal, isError: true) }
        let parent = call.ref
        let title = freeTitle(title, in: parent.projectID)
        let child = startSubSession(of: parent, title: title, model: model)
        familyWork.starting.insert(child.sessionID)
        familyWork.startedBy[call.key] = child
        defer { familyWork.startedBy[call.key] = nil }
        passNamesOn()
        guard let controller = hostedController(for: child) else {
            return answer(call, "The sub-session couldn't start.", isError: true)
        }
        let isUp = await controller.wake()
        guard isOpen(call) else { return dropStart(of: child, controller) }
        let parentTitle = nameForOthers(of: parent) ?? self.title(of: parent)
        let isDelivered = isUp
            ? await controller.deliver(brief: brief, from: agentSessionID(of: parent), titled: parentTitle) : false
        guard isDelivered else {
            let reason = controller.model.lastError ?? "It ended at once."
            dropStart(of: child, controller)
            return answer(call, "The sub-session couldn't start: \(reason)", isError: true)
        }
        // Withdrawn while the brief was on its way.
        guard isOpen(call) else { return dropStart(of: child, controller) }
        familyWork.starting.remove(child.sessionID)
        // See docs/notes/implementation-notes.md#sub-sessions
        answer(call, "Started session \"\(title)\" (session_id: \(agentSessionID(of: child))). "
            + "Message it by exactly that name. "
            + "You get a report by itself when its turn ends, so don't wait for it.")
        // It can be over before this resumes, and nobody looked while it was starting.
        if !controller.hasLiveSession {
            familySessionEnded(controller, of: child)
        } else if controller.model.turns.last?.outcome != nil {
            familyTurnEnded(in: controller, of: child)
        }
    }

    /// Leaves no row behind, and nothing that a closing process would still begin, unless the user wrote there.
    private func dropStart(of child: SessionRef, _ controller: SessionController) {
        guard !isTerminating, hosts(controller, as: child) else { return }
        // The user wrote there meanwhile, so it is theirs now.
        if controller.model.items.contains(where: { if case .user = $0 { true } else { false } }) {
            familyWork.starting.remove(child.sessionID)
            settle(child)
            return
        }
        controller.terminateNow()
        forgetUnsaved(child)
    }

    // MARK: - Waking

    // See docs/notes/implementation-notes.md#a-session-that-runs-elsewhere
    /// The session's controller with a process in it; nil when it can't have one, or another app runs it.
    func awake(_ ref: SessionRef) async -> SessionController? {
        for _ in 0..<3 {
            guard !isTerminating, !isDeleting(ref), isHostedOrListed(ref) else { return nil }
            let earlier = hostedController(for: ref)
            let controller = await controller(for: ref)
            if let earlier, earlier !== controller, ref == selection { controllerChanges += 1 }
            guard hosts(controller, as: ref) else {
                // Made for another project's folder, or dropped while its history loaded.
                if hostedController(for: ref) != nil { return nil }
                continue
            }
            if !controller.mayHaveProcess, await isRunningElsewhere(ref) { return nil }
            guard !isTerminating else { return nil }
            if await controller.wake() { return controller }
            if hosts(controller, as: ref) { return nil }
        }
        return nil
    }

    /// Only for a session without a process here: the engine can't tell whose it is.
    private func isRunningElsewhere(_ ref: SessionRef) async -> Bool {
        await engines[ref.engine]?.hasProcess(for: agentSessionID(of: ref)) == true
    }

    private func showFamily(_ call: Call, waking name: String?) async {
        let members = familyMembers(of: call.ref)
        guard let name else { return answer(call, await familyList(members, for: call.ref)) }
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let others = members.filter { $0 != call.ref }
        let found = others.filter {
            title(of: $0).caseInsensitiveCompare(wanted) == .orderedSame || agentSessionID(of: $0) == wanted
        }
        guard let target = found.first else {
            let list = await familyList(members, for: call.ref)
            return answer(call, "No other session of this family is called \"\(wanted)\".\n\n" + list, isError: true)
        }
        guard found.count == 1 else {
            let list = await familyList(members, for: call.ref)
            return answer(call, "Several sessions are called \"\(wanted)\". Name one by its id.\n\n" + list, isError: true)
        }
        let shown = title(of: target)
        if hostedController(for: target)?.hasLiveSession != true {
            if hostedController(for: target)?.mayHaveProcess != true, await isRunningElsewhere(target) {
                return answer(call, "\"\(shown)\" is open in another app, so it can be messaged as it is.")
            }
            guard isOpen(call) else { return }
            guard await awake(target) != nil else {
                let reason = hostedController(for: target)?.model.lastError.map { ": \($0)" } ?? "."
                return answer(call, "\"\(shown)\" couldn't be woken\(reason)", isError: true)
            }
        }
        guard await isReachable(target), hostedController(for: target)?.hasLiveSession == true else {
            return answer(call, "\"\(shown)\" is awake but can't be reached yet. Try again in a moment.", isError: true)
        }
        answer(call, "\"\(shown)\" is awake and can be messaged now.")
    }

    /// Waits up to ten seconds for an engine that can tell; true for one that can't.
    private func isReachable(_ ref: SessionRef) async -> Bool {
        guard let engine = engines[ref.engine] else { return false }
        for _ in 0..<40 {
            guard await engine.hasProcess(for: agentSessionID(of: ref)) == false else { return true }
            do { try await sleep(.milliseconds(250)) } catch { return false }
        }
        return false
    }

    private func familyList(_ members: [SessionRef], for asking: SessionRef) async -> String {
        guard members.count > 1 else { return "This session has no family: it started no sub-sessions." }
        let top = members[0]
        let titles = members.map { title(of: $0).lowercased() }
        var lines = ["The sessions of this family:"]
        for (index, member) in members.enumerated() {
            var line = "- \"\(title(of: member))\""
            if titles.filter({ $0 == titles[index] }).count > 1 { line += " (id \(agentSessionID(of: member)))" }
            if member == asking {
                line += ", this session"
            } else {
                if member == top { line += ", which started the others" }
                line += ": " + (await standing(of: member))
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    private func standing(of ref: SessionRef) async -> String {
        let status = switch status(of: ref) {
        case .approval, .question: "waiting for the user"
        case .failed: "stopped with an error"
        case .working: "working"
        case .finished, .idle: "not working"
        }
        if hostedController(for: ref)?.mayHaveProcess == true { return status }
        return await isRunningElsewhere(ref) ? "open in another app" : status + ", asleep"
    }
}
