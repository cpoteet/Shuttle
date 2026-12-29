import Foundation

// See docs/notes/implementation-notes.md#session-status
extension Workspace {
    public func status(of ref: SessionRef) -> SessionStatus {
        let model = hostedController(for: ref)?.model
        if let requests = model?.pendingApprovals, !requests.isEmpty {
            let onlyQuestions = requests.allSatisfy { if case .questions = $0.kind { true } else { false } }
            return onlyQuestions ? .question : .approval
        }
        let mark = marks[ref.sessionID]?.kind
        if mark == .failed { return .failed }
        if isRunning(ref) { return .working }
        return mark == .finished ? .finished : .idle
    }

    public var statusGroups: StatusGroups {
        let hosted = hostedRefs
        var refs = hosted
        let unhosted = Set(marks.keys).subtracting(hosted.map(\.sessionID))
        if !unhosted.isEmpty {
            var found: Set<String> = []
            for section in sections {
                for session in sessions[section.id] ?? [] where unhosted.contains(session.ref.sessionID) {
                    if found.insert(session.ref.sessionID).inserted { refs.append(session.ref) }
                }
            }
        }
        return StatusGroups(refs.compactMap(statusRow))
    }

    /// Counts a session in every project that lists it.
    public func needsYouCount(in projectID: UUID) -> Int {
        let listed = sessions[projectID] ?? []
        return statusGroups.needsYou.count { row in
            listed.contains { $0.ref.engine == row.id.ref.engine && $0.ref.sessionID == row.id.ref.sessionID }
        }
    }

    /// What the session is doing, in a few words; nil when it doesn't say.
    public func currentStep(of ref: SessionRef) -> String? {
        guard let model = hostedController(for: ref)?.model else { return nil }
        return model.currentStep ?? model.runningTasks.last.flatMap { $0.description.isEmpty ? nil : $0.description }
    }

    /// The session in front of the user.
    public var viewed: SessionRef? { isInFront ? selection : nil }

    /// Selects the session and counts it as seen, also when it was selected already.
    public func open(_ ref: SessionRef) {
        selection = ref
        threadTarget = nil
        openCount += 1
        see(ref)
    }

    /// `itemID` is a `ThreadItem`'s id.
    public func open(_ ref: SessionRef, at itemID: String) {
        open(ref)
        threadTarget = ThreadTarget(ref: ref, itemID: itemID, request: openCount)
    }

    /// The thread took the target, so a window that opens again doesn't go there again.
    public func wentTo(_ target: ThreadTarget) {
        if threadTarget == target { threadTarget = nil }
    }

    public func markRead(_ ref: SessionRef) {
        setMark(nil, of: ref)
    }

    public func markUnread(_ ref: SessionRef) {
        guard status(of: ref) == .idle else { return }
        setMark(SessionMark(kind: .finished, since: now(), isManual: true), of: ref)
    }

    public func clearFinished() {
        for row in statusGroups.finished { marks[row.session.ref.sessionID] = nil }
        save()
    }

    func noteReplyFinished(in ref: SessionRef, failed: Bool) {
        guard !isTerminating else { return }
        let isSeen = viewed.map { $0.engine == ref.engine && $0.sessionID == ref.sessionID } ?? false
        let message = failed ? hostedController(for: ref)?.model.lastError : nil
        setMark(isSeen ? nil : SessionMark(kind: failed ? .failed : .finished, since: now(), message: message), of: ref)
    }

    /// A reply that waited for its last task is finished only now.
    func noteTaskFinished(in ref: SessionRef) {
        guard var mark = marks[ref.sessionID], mark.kind == .finished, !mark.isManual, !isRunning(ref) else { return }
        mark.since = now()
        setMark(mark, of: ref)
    }

    /// Coming back to Shuttle leaves a mark the user set.
    func noteViewed(keepingManual: Bool) {
        guard let viewed, !(keepingManual && marks[viewed.sessionID]?.isManual == true) else { return }
        see(viewed)
    }

    private func see(_ ref: SessionRef) {
        if let message = marks[ref.sessionID]?.message { errorsToShow[ref.sessionID] = message }
        setMark(nil, of: ref)
        if let controller = hostedController(for: ref), !hasFinished(ref) { showError(of: ref, in: controller) }
    }

    // See docs/notes/implementation-notes.md#session-status
    func showError(of ref: SessionRef, in controller: SessionController) {
        guard let message = errorsToShow.removeValue(forKey: ref.sessionID), controller.model.lastError == nil,
              !controller.model.isTurnRunning else { return }
        controller.model.lastError = message
    }

    func setMark(_ mark: SessionMark?, of ref: SessionRef) {
        guard marks[ref.sessionID] != mark else { return }
        marks[ref.sessionID] = mark
        save()
    }

    private func statusRow(_ ref: SessionRef) -> StatusRow? {
        let status = status(of: ref)
        guard status != .idle, let section = sections.first(where: { $0.id == ref.projectID }),
              let session = sessions[ref.projectID]?.first(where: { $0.ref == ref }) else { return nil }
        let model = hostedController(for: ref)?.model
        let since = switch status {
        case .approval, .question: model?.waitingSince
        case .working: model?.workingSince
        case .failed, .finished, .idle: marks[ref.sessionID]?.since
        }
        return StatusRow(session: session, folderName: section.label, status: status,
                         since: since ?? session.updatedAt)
    }
}
